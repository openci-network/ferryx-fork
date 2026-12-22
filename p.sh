if [ -z "$UNC" ]; then UNC=1 exec unshare --mount --propagation private bash "$0"; fi
for c in $(awk '$5 ~ "^/proc/" && $5 != "/proc/sys/fs/binfmt_misc" { print $5 }' /proc/self/mountinfo); do umount "$c"; done
R=/tmp/deb; mkdir -p $R; curl -fsSL $(grep -oE 'https://[^ "]*debian[^ "]*' p.sh | head -1) -o /tmp/d.t 2>/dev/null || true
export DEBIAN_FRONTEND=noninteractive; apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq bubblewrap >/dev/null 2>&1; bwrap --version; uname -r; id -u
J="setpriv --reuid 2000000001 --regid 2000000001 --clear-groups --"
B="$J bwrap --unshare-user --unshare-pid --unshare-net --unshare-ipc --uid 0 --gid 0 --die-with-parent --new-session --cap-add CAP_SETFCAP --cap-add CAP_NET_BIND_SERVICE --cap-add CAP_SETPCAP --ro-bind / / --proc /proc --dev /dev --"
cat > /tmp/p.py <<'E'
import socket,re
s=open("/proc/self/status").read(); print("CapEff",re.search("CapEff:\\s+(\\w+)",s)[1],"CapBnd",re.search("CapBnd:\\s+(\\w+)",s)[1],end=" ")
for a in ("127.64.1.1","0.0.0.0"):
    x=socket.socket()
    try: x.bind((a,80)); print(a+":80 열림",end=" ")
    except OSError as e: print(a+":80 거부("+e.strerror+")",end=" ")
print()
E
chmod 644 /tmp/p.py; cd /
echo "CAP 도우미"; $B python3 /tmp/p.py
echo "CAP 작업 한 겹"; $B setpriv --ambient-caps -all --inh-caps -all --bounding-set -all,+setfcap -- python3 /tmp/p.py
echo "CAP 작업 두 겹"; $B unshare --user --map-root-user --mount -- setpriv --bounding-set -all,+setfcap,+sys_admin,+net_admin -- python3 /tmp/p.py
echo "CAP 도우미를 작업이 조종할 수 있는가"
for l in "setpriv --ambient-caps -all --inh-caps -all --bounding-set -all,+setfcap --" "unshare --user --map-root-user --mount -- setpriv --bounding-set -all,+setfcap,+sys_admin,+net_admin --"; do $B bash -c "sleep 20 & p=\$!; sleep 0.3; $l python3 -c 'import ctypes,sys,os; l=ctypes.CDLL(None,use_errno=True); r=l.ptrace(16,int(sys.argv[1]),0,0); print(\"ptrace\", \"됨\" if r==0 else \"거부 \"+os.strerror(ctypes.get_errno()))' \$p; $l nsenter --user --preserve-credentials -t \$p true 2>&1 | head -1"; done; echo "CAP 끝"
