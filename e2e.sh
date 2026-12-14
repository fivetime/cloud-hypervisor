#!/bin/bash
# usage: e2e.sh <containerd bin dir> <label>; runs an isolated containerd and attaches without stdin
set -uo pipefail
bin=$1 label=$2; W=$(mktemp -d /mnt/e2e.XXXX); S=$W/containerd.sock
export PATH=$bin:$PATH
containerd config default > $W/full.toml
cat > $W/config.toml <<C
version = 3
root = "$W/root"
state = "$W/state"
[grpc]
  address = "$S"
[ttrpc]
  address = "$S.ttrpc"
C
containerd -c $W/config.toml >$W/log 2>&1 & pid=$!
echo "runtime-endpoint: unix://$S" > /etc/crictl.yaml
C="crictl --timeout 60s -r unix://$S -i unix://$S"
for i in $(seq 30); do [ -S "$S" ] && break; sleep 1; done; sleep 3
timeout 20 crictl --timeout 10s -r unix://$S -i unix://$S version || { echo "containerd not serving CRI"; kill -0 $pid && echo alive; tail -40 $W/log | cut -c1-400; kill -9 $pid; exit 1; }
 $C pull docker.io/library/busybox:latest >/dev/null || $C pull mirror.gcr.io/library/busybox:latest
img=$($C images -q | head -1)
printf '{"metadata":{"name":"p","namespace":"d","uid":"u%s"},"log_directory":"%s/logs","linux":{"security_context":{"namespace_options":{"network":2}}}}' "$label" $W > $W/pod.json
mkdir -p $W/logs; pod=$($C runp $W/pod.json)
mk() { printf '{"metadata":{"name":"%s"},"image":{"image":"%s"},"command":["sh","-c","%s"],"stdin":true,"stdin_once":%s,"log_path":"%s.log","linux":{}}' "$1" "$img" "$2" "$3" "$1" > $W/$1.json; id=$($C create $pod $W/$1.json $W/pod.json); $C start $id >/dev/null; echo $id; }
t=$(mk tick 'while :; do echo tick; sleep 1; done' false)
for tr in spdy websocket; do
  n=$(timeout -s KILL 6 $C attach --transport $tr $t 2>$W/err </dev/null | grep -c tick); echo "RESULT $label attach-without-stdin $tr: $n ticks in 6s $(grep -v level=warning $W/err | head -c 200)"
done
for tr in spdy websocket; do
  o=$(mk once-$tr 'cat >/dev/null; echo STDIN-CLOSED; sleep 600' true)
  timeout -s KILL 4 $C attach --transport $tr $o >/dev/null 2>&1 </dev/null; sleep 1
  grep -q STDIN-CLOSED $W/logs/once-$tr.log && r=closed || r=open
  echo "RESULT $label stdinOnce container after an attach without stdin, $tr: stdin $r"
done
for tr in spdy websocket; do echo "RESULT $label exec without stdin $tr: $(timeout -s KILL 20 $C exec --transport $tr $t head -c 2000000 /dev/zero 2>/dev/null | wc -c) of 2000000 bytes"; done
for tr in spdy websocket; do echo "RESULT $label exec with stdin $tr: $(echo hi | timeout -s KILL 10 $C exec -i --transport $tr $t head -n1 2>/dev/null | head -c 100)"; done
timeout -s KILL 60 $C rmp -af >/dev/null 2>&1; kill $pid; sleep 2; kill -9 $pid 2>/dev/null; tail -3 $W/log | cut -c1-300
