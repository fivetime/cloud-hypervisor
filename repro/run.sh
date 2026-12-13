#!/bin/bash
# One live migration between two "hosts" on one machine. Each host maps the same
# storage through its own loop device, so each has its own page cache, as two
# machines mapping one network block device do.
# Usage: run.sh <cloud-hypervisor> <ch-remote> <on|off: disk direct> <tcp|memfds> <log dir>
set -euo pipefail
ch=$1 remote=$2 direct=$3 mode=$4 out=$5
W=$(mktemp -d /mnt/repro.XXXX); mkdir -p "$out" "$W/a" "$W/b" /run/host
truncate -s 64M "$W/storage"; dd if=/dev/zero of="$W/storage" bs=1M count=64 conv=notrunc,fsync status=none
la=$(losetup -f --show --direct-io=on "$W/storage"); lb=$(losetup -f --show --direct-io=on "$W/storage")
losetup -l -O NAME,DIO,BACK-FILE "$la" | tail -1; losetup -l -O NAME,DIO,BACK-FILE "$lb" | tail -1
[ "$la" != "$lb" ]
pids=()
cleanup() { kill "${pids[@]}" 2>/dev/null || true; wait 2>/dev/null || true; losetup -d "$la" || echo "detach $la failed"; losetup -d "$lb" || echo "detach $lb failed"; cp "$W"/a/*.log "$out/" 2>/dev/null || true; rm -rf "$W"; }
trap cleanup EXIT
ln -s "$la" "$W/a/disk"; ln -s "$lb" "$W/b/disk"
host() { local h=$1; shift; unshare -m bash -c 'mount --bind "$0" /run/host; exec "$@"' "$W/$h" "$@"; }

host b "$ch" --api-socket "$W/b.sock" --event-monitor path="$W/b.events" </dev/null >"$out/dst.log" 2>&1 & pids+=($!)
host a "$ch" --api-socket "$W/a.sock" --kernel "$KERNEL" --initramfs "$INITRD" \
  --cmdline "console=ttyS0 quiet panic=-1" --cpus boot=1 --memory size=256M,shared=on \
  --disk path=/run/host/disk,image_type=raw,direct="$direct" \
  --serial file=/run/host/serial.log --console off </dev/null >"$out/src.log" 2>&1 & pids+=($!); src=$!
for _ in $(seq 100); do grep -q 'SCAN 3 ' "$W/a/serial.log" 2>/dev/null && break; sleep 0.1; done
grep -q 'SCAN 3 ' "$W/a/serial.log" || { echo "guest did not start"; cat "$out/src.log"; tail -5 "$W/a/serial.log"; exit 2; }

if [ "$mode" = tcp ]; then rx=tcp:127.0.0.1:6000 opt=; else rx=unix:$W/mig.sock opt=,memory_mode=memfds; fi
"$remote" --api-socket "$W/b.sock" receive-migration receiver_url="$rx" >"$out/recv.log" 2>&1 & pids+=($!)
sleep 0.5
"$remote" --api-socket "$W/a.sock" send-migration destination_url="$rx$opt" >"$out/send.log" 2>&1
for _ in $(seq 100); do kill -0 "$src" 2>/dev/null || break; sleep 0.1; done
sleep 2
cp "$W/a/serial.log" "$out/serial-src.log"; cp "$W/b/serial.log" "$out/serial-dst.log" 2>/dev/null || true
grep -q SCAN "$out/serial-dst.log" 2>/dev/null || { echo "no output after migration"; tail -5 "$out"/*.log; exit 3; }
echo "before: $(grep -a '^SCAN' "$out/serial-src.log" | tail -1)"
echo "after:  $(grep -a '^SCAN' "$out/serial-dst.log" | sed -n 2p)"
if grep -aqE '_stale=[1-9]' "$out/serial-src.log"; then echo "STALE BEFORE MIGRATION"; exit 4; fi
if grep -aqE '_stale=[1-9]' "$out/serial-dst.log"; then echo "RESULT STALE"; else echo "RESULT OK"; fi
