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
WS="$bin/wsclient $S"
n=$(timeout -s KILL 6 $C attach $t 2>/dev/null </dev/null | grep -c tick); echo "RESULT $label attach no-stdin to a stdin:true container, spdy: $n ticks in 6s"
n=$($WS attach $t false 6 2>$W/err | grep -c tick); echo "RESULT $label attach no-stdin to a stdin:true container, websocket: $n ticks in 6s ($(cat $W/err))"
n=$($WS attach $t true 6 2>$W/err | grep -c tick); echo "RESULT $label attach WITH stdin (control), websocket: $n ticks in 6s ($(cat $W/err))"
for tr in spdy websocket; do
  o=$(mk once-$tr 'cat >/dev/null; echo STDIN-CLOSED; sleep 600' true); sleep 1
  grep -q STDIN-CLOSED $W/logs/once-$tr.log && b=closed || b=open
  if [ $tr = spdy ]; then timeout -s KILL 4 $C attach $o >/dev/null 2>&1 </dev/null; else $WS attach $o false 4 >/dev/null 2>&1; fi; sleep 1
  grep -q STDIN-CLOSED $W/logs/once-$tr.log && r=closed || r=open
  echo "RESULT $label stdinOnce container, attach no-stdin over $tr: container stdin before=$b after=$r"
done
echo "RESULT $label exec no-stdin spdy: $(timeout -s KILL 20 $C exec $t head -c 2000000 /dev/zero 2>/dev/null | wc -c) of 2000000 bytes"
echo "RESULT $label exec no-stdin websocket: $($WS exec $t false 20 head -c 2000000 /dev/zero 2>$W/err | wc -c) of 2000000 bytes"
echo "RESULT $label exec WITH stdin (control) websocket: $($WS exec $t true 5 head -n1 2>/dev/null)"
timeout -s KILL 60 $C rmp -af >/dev/null 2>&1; kill $pid; sleep 2; kill -9 $pid 2>/dev/null; tail -3 $W/log | cut -c1-300
