#!/bin/bash
while sleep 45; do
  echo "DIAG ==== $(date -u +%T) load=$(cut -d' ' -f1-3 /proc/loadavg) free=$(df -Pm /tmp | awk 'NR==2{print $4}')"
  for c in $(docker ps -q); do
    P=$(docker inspect -f '{{.State.Pid}}' $c); docker top $c -eo pid,ppid,stat,etime,time,wchan:28,args 2>&1 | cut -c1-230 | sed 's/^/DIAG /'
    nsenter -t $P -n ss -tanp 2>/dev/null | head -20 | sed 's/^/DIAG net /'
    for p in $(docker top $c -eo pid | tail -n +2); do echo "DIAG stk $p $(tr '\0' ' ' </proc/$p/cmdline | cut -c1-50) :: $(head -4 /proc/$p/stack 2>/dev/null | tr '\n' ' ')"; done | tail -12
  done
  ss -xp 2>/dev/null | grep -i proxy.sock | head -8 | sed 's/^/DIAG host /'
  ss -tnp 2>/dev/null | head -12 | sed 's/^/DIAG hosttcp /'
done
