import base64, ctypes, json, os, queue, re, shutil, subprocess, threading, time, urllib.request

REPO, BRANCH = os.environ["FX_REPO"], os.environ["FX_BRANCH"]
TOKEN = open(os.environ["FX_TOKEN_FILE"]).read().strip()
os.unlink(os.environ["FX_TOKEN_FILE"])
ctypes.CDLL(None).mlockall(3)
events, outbox, critical = queue.Queue(), queue.Queue(), threading.Event()
WANT = re.compile(r"oom|out of memory|killed process|memory pressure|shut ?down|stopping|terminat|sigterm|reboot|power|runner|hosted", re.I)


def journal():
    p = subprocess.Popen(["journalctl", "-f", "-n", "0", "-o", "short-iso"], stdout=subprocess.PIPE, text=True, errors="replace")
    for line in p.stdout:
        if "outbound-proxy" not in line and "fxsample" not in line and (critical.is_set() or WANT.search(line)):
            events.put("J " + line.strip()[:400])


def signals():
    t = "/sys/kernel/tracing"
    open(t + "/events/signal/signal_generate/filter", "w").write("sig==15 || sig==9")
    open(t + "/events/signal/signal_generate/enable", "w").write("1")
    for line in open(t + "/trace_pipe", errors="replace"):
        if critical.is_set() or re.search(r"comm=(rustc|cargo|Runner|hosted|provisioner)", line):
            events.put("K " + time.strftime("%H:%M:%S", time.gmtime()) + " " + line.strip()[:300])


def publisher():
    seq = 0
    while True:
        text = outbox.get()
        while not outbox.empty():
            text += outbox.get()
        seq += 1
        body = json.dumps({"message": "sample", "branch": BRANCH, "content": base64.b64encode(text.encode()).decode()}).encode()
        for _ in range(4):
            req = urllib.request.Request(f"https://api.github.com/repos/{REPO}/contents/samples/{seq:04d}.txt", data=body, method="PUT",
                                         headers={"Authorization": "Bearer " + TOKEN, "Accept": "application/vnd.github+json", "User-Agent": "fxsample"})
            try:
                urllib.request.urlopen(req, timeout=20).read()
                break
            except Exception as e:
                events.put(f"E publish {seq} {type(e).__name__} {getattr(e, 'code', '')}")
                time.sleep(3)


def meminfo():
    m = {}
    for line in open("/proc/meminfo"):
        k, v = line.split(":")
        m[k] = int(v.split()[0]) // 1024
    return m


def tops():
    out = []
    for pid in filter(str.isdigit, os.listdir("/proc")):
        try:
            st = open(f"/proc/{pid}/status").read()
            rss = re.search(r"VmRSS:\s+(\d+)", st)
            if not rss or int(rss[1]) < 200_000:
                continue
            args = open(f"/proc/{pid}/cmdline", "rb").read().decode(errors="replace").split("\0")
            name = re.search(r"Name:\s+(\S+)", st)[1]
            if "--crate-name" in args:
                name += ":" + args[args.index("--crate-name") + 1] + (":test" if "--test" in args else "")
            out.append((int(rss[1]) // 1024, name))
        except (FileNotFoundError, ProcessLookupError, TypeError):
            pass
    return " ".join(f"{n}={r}" for r, n in sorted(out, reverse=True)[:4])


threading.Thread(target=journal, daemon=True).start()
threading.Thread(target=signals, daemon=True).start()
threading.Thread(target=publisher, daemon=True).start()
total = meminfo()
log = open("/tmp/fxsample.log", "a", buffering=1)
units = subprocess.run("systemctl list-units --type=service --state=running --no-legend --plain | cut -d' ' -f1 | tr '\\n' ' '", shell=True, capture_output=True, text=True).stdout
buf = [f"UNITS {units}\n", f"START total={total['MemTotal']} swap={total['SwapTotal']} cpu={os.cpu_count()} disk_total={shutil.disk_usage('/').total >> 20}\n"]
used_max = swap_max = disk_max = 0
last_line = last_pub = 0.0
while True:
    m, now = meminfo(), time.time()
    used, swap = m["MemTotal"] - m["MemAvailable"], m["SwapTotal"] - m["SwapFree"]
    disk = shutil.disk_usage("/")
    used_max, swap_max, disk_max = max(used_max, used), max(swap_max, swap), max(disk_max, disk.used >> 20)
    low = m["MemAvailable"] < 1500
    (critical.set if low and m["SwapFree"] < 1000 else critical.clear)()
    while not events.empty():
        buf.append(events.get() + "\n")
    if now - last_line >= (2 if low else 30):
        psi = re.search(r"full avg10=(\S+)", open("/proc/pressure/memory").read())[1]
        buf.append(f"S {time.strftime('%H:%M:%S', time.gmtime(now))} used={used} avail={m['MemAvailable']} swap={swap} disk_used={disk.used >> 20} disk_free={disk.free >> 20} "
                   f"max_used={used_max} max_swap={swap_max} max_disk={disk_max} psi_full10={psi} | {tops()}\n")
        last_line = now
    if buf and now - last_pub >= (2 if critical.is_set() else 10 if low else 60):
        text = "".join(buf)
        log.write(text)
        outbox.put(text)
        buf, last_pub = [], now
    time.sleep(1)
