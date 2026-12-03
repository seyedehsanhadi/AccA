#!/bin/sh
set -u
cd "$(dirname "$0")/.."
RAW=${DJS_BUNDLE:-app/src/main/res/raw/djs_bundle}
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); echo "ok  $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
cp "$RAW" "$T/b.tgz"; ( cd "$T" && tar -xzf b.tgz )
D=$(find "$T" -maxdepth 1 -type d -name 'djs_*')

for f in service.sh djs-boot.sh post-fs-data.sh djs.sh; do
  if [ -f "$D/djs/$f" ] && sh -n "$D/djs/$f" 2>/dev/null; then ok "syntax $f"; else bad "syntax/missing $f"; fi
done
sh -n "$D/install.sh" 2>/dev/null && ok "syntax install.sh" || bad "syntax install.sh"

grep -q 'in inner)' "$D/install.sh" && ok "install.sh cleanup detached" || bad "install.sh cleanup inline"
grep -q 'realMagisk' "$D/install.sh" && ok "install.sh symlink farm gated on real Magisk" || bad "install.sh symlink farm ungated"
grep -q 'skip_mount' "$D/install.sh" && ok "install.sh writes skip_mount off Magisk" || bad "install.sh no skip_mount"
grep -q '/data/adb/magisk' "$D/djs/djs.sh" && ok "djs.sh /sbin magisk gate" || bad "djs.sh /sbin gate missing"
grep -q 'sleep' "$D/djs/service.sh" && bad "service.sh still waits inline" || ok "service.sh has no inline wait"
VC=$(sed -n 's/^versionCode=//p' "$D/module.prop")
KV=$(sed -n 's/.*const val bundledVersion = \([0-9]*\).*/\1/p' app/src/main/java/mattecarra/accapp/djs/Djs.kt)
[ -n "$VC" ] && [ "$VC" = "$KV" ] && ok "module.prop versionCode $VC matches Djs.bundledVersion" || bad "module.prop $VC != Djs.bundledVersion $KV"
[ "$VC" -gt 202607221 ] 2>/dev/null && ok "bundle newer than the 202607221 testers run" || bad "bundle not bumped past 202607221"
[ "$(basename "$D")" = "djs_$(sed -n 's/^version=//p' "$D/module.prop")_($VC)" ] && ok "bundle folder named after its version" || bad "bundle folder $(basename "$D") does not match module.prop"
grep -q 'sed s/\$\$//' "$D/djs/djs.sh" && bad "djs.sh pid filter is a substring sed" || ok "djs.sh pid filter is not a substring sed"
grep -q 'grep -vx \$\$' "$D/djs/djs.sh" && ok "djs.sh drops only its own pid" || bad "djs.sh own-pid filter missing"
[ "$(printf '1234\n123\n' | grep -vx 123)" = 1234 ] && ok "grep -vx keeps a pid that contains ours" || bad "grep -vx semantics"
grep -q 'data/media/0/Android' "$D/djs/djs-boot.sh" && ok "gate oracle is ns-independent backing store" || bad "gate oracle still FUSE path"
grep -q 'djs-start.log' "$D/djs/djs-boot.sh" && ok "djs.sh start is logged, not /dev/null" || bad "djs.sh start swallowed"

R="$T/rig"
mkdir -p "$R/bin" "$R/data/logs" "$R/mod" "$R/home" "$R/media/Android" "$R/fuse/Android" "$R/magisk" "$R/dev"
cat > "$R/bin/getprop" <<'EOF'
#!/bin/sh
case "$1" in
  sys.boot_completed) echo "${GETPROP_BOOT:-1}";;
  sys.shutdown.requested) echo "${GETPROP_SHUT:-}";;
  sys.powerctl) echo "${GETPROP_PCTL:-}";;
  *) echo;;
esac
EOF
cat > "$R/home/djs.sh" <<EOF
#!/bin/sh
touch "$R/started"
mkdir -p "$R/dev"
touch "$R/dev/djsc"
EOF
cat > "$R/home/djs-stop.sh" <<EOF
#!/bin/sh
touch "$R/stopped"
EOF
cat > "$R/bin/pgrep" <<EOF
#!/bin/sh
[ -f "$R/running" ]
EOF
chmod +x "$R/bin/getprop" "$R/bin/pgrep" "$R/home/djs.sh" "$R/home/djs-stop.sh"

env_common() {
  DJS_DATA_DIR="$R/data" DJS_MOD_DIR="$R/mod" DJS_HOME="$R/home" \
  DJS_STORAGE="$R/media/Android" DJS_STORAGE_WATCH="$R/fuse/Android" \
  DJS_MAGISK_DIR="$R/magisk" DJS_DEV_DIR="$R/dev" \
  DJS_START_WAIT=1 DJS_SETTLE=0 \
  PATH="$R/bin:$PATH" "$@"
}
MK="$R/data/.boot-attempt"
now() { read -r u _ < /proc/uptime; echo "${u%%.*}"; }

rm -f "$MK" "$R/mod/disable"
env_common env DJS_BOOT_ID=boot-1 sh "$D/djs/post-fs-data.sh"
[ "$(cat "$MK" 2>/dev/null)" = boot-1 ] && [ ! -f "$R/mod/disable" ] && ok "pfd watchdog arms marker with boot id" || bad "pfd arm"

env_common env DJS_BOOT_ID=boot-2 sh "$D/djs/post-fs-data.sh"
[ -f "$R/mod/disable" ] && [ ! -f "$MK" ] && ok "pfd watchdog trips on foreign boot id" || bad "pfd trip"

rm -f "$R/mod/disable" "$R/started" "$R/dev/djsc"
echo boot-2 > "$MK"
env_common env DJS_BOOT_ID=boot-3 DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/service.sh"
sleep 1
[ -f "$R/mod/disable" ] && [ ! -f "$R/started" ] && ok "service watchdog trips on foreign boot id, gate not spawned" || bad "service trip"

rm -f "$R/mod/disable" "$R/started" "$R/dev/djsc"
rm -rf "$R/data/.gate-"*
echo boot-3 > "$MK"
S0=$(date +%s)
env_common env DJS_BOOT_ID=boot-3 DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/service.sh"
S1=$(date +%s)
[ $((S1-S0)) -le 2 ] && ok "service.sh returns instantly" || bad "service.sh blocked $((S1-S0))s"
n=0; while [ ! -f "$R/started" ] && [ $n -lt 50 ]; do sleep 0.2; n=$((n+1)); done
[ -f "$R/started" ] && [ ! -f "$R/mod/disable" ] && ok "same-boot marker: no trip, gate starts djsd (magisk path)" || bad "same-boot marker handling"
n=0; while [ -f "$MK" ] && [ $n -lt 50 ]; do sleep 0.2; n=$((n+1)); done
[ ! -f "$MK" ] && ok "gate clears watchdog marker" || bad "marker not cleared"
sleep 1
grep -q "djsd started" "$R/data/logs/boot.log" && ok "daemon verified via runtime link" || bad "daemon verify positive"
[ -f "$R/data/.gate-boot-3/done" ] && ok "the boot's starter marks its start finished" || bad "no done mark after the boot start"

touch "$R/running"
env_common env DJS_BOOT_ID=boot-3 DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/service.sh"
sleep 1
rm -f "$R/running"
[ ! -f "$MK" ] && ok "a late service.sh after the gate does not re-arm the marker" || bad "late service.sh re-armed the marker, next boot self-disables"
env_common env DJS_BOOT_ID=boot-3b sh "$D/djs/post-fs-data.sh"
[ ! -f "$R/mod/disable" ] && ok "next boot after a late service.sh does not self-disable" || bad "next boot self-disabled after a late service.sh"
rm -f "$MK" "$R/mod/disable"

rm -f "$R/started" "$R/dev/djsc"
rm -rf "$R/data/.gate-"*
touch "$R/mod/disable"
env_common env DJS_BOOT_ID=boot-6 DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/service.sh"
sleep 1
[ ! -f "$MK" ] && [ ! -f "$R/started" ] && ! ls -d "$R/data/.gate-boot-6" >/dev/null 2>&1 && ok "disabled module: service.sh starts nothing and arms no marker" || bad "disabled module still started or armed"
rm -f "$R/mod/disable" "$MK"
rm -rf "$R/data/.gate-"*; mkdir -p "$R/data/.gate-boot-3"; now > "$R/data/.gate-boot-3/at"

rm -f "$R/started" "$R/dev/djsc"
env_common env DJS_BOOT_ID=boot-3 DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/djs-boot.sh" > "$R/lockout" 2>&1
grep -qi "another starter" "$R/lockout" && [ ! -f "$R/started" ] && ok "per-boot lock: second starter exits without a second daemon" || bad "single-starter lock"

touch "$R/data/.gate-boot-3/done" "$R/running"
env_common env DJS_BOOT_ID=boot-3 DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/djs-boot.sh" > "$R/lockout" 2>&1
grep -qi "another starter" "$R/lockout" && [ ! -f "$R/started" ] && ok "start finished and daemon running: no second daemon" || bad "second daemon while one runs"
rm -f "$R/running" "$MK"; touch "$R/dev/djsc"
env_common env DJS_BOOT_ID=boot-3 DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/service.sh"
n=0; while [ ! -f "$R/started" ] && [ $n -lt 50 ]; do sleep 0.2; n=$((n+1)); done
sleep 1
[ -f "$R/started" ] && [ ! -f "$MK" ] && ok "update or re-enable mid-boot: service.sh restarts a dead daemon, no marker" || bad "dead daemon not restarted after update"
grep -q "starting it again" "$R/data/logs/boot.log" && ok "restart after update is logged" || bad "restart after update not logged"
[ -f "$R/data/.gate-boot-3/done" ] && [ ! -d "$R/data/.gate-boot-3/take" ] && ok "restart releases its takeover lock" || bad "takeover lock left behind"

tk() { rm -f "$R/started" "$R/dev/djsc" "$R/running"; rm -rf "$R/data/.gate-"*; mkdir -p "$R/data/.gate-boot-k"; echo "$1" > "$R/data/.gate-boot-k/at"; }
runk() { env_common env DJS_BOOT_ID=boot-k DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/djs-boot.sh" > "$R/lockout" 2>&1; }
tk "$(now)"; runk
[ ! -f "$R/started" ] && ok "owner still mid-start: no takeover" || bad "took over a live owner"
tk 0; runk
[ -f "$R/started" ] && [ -f "$R/data/.gate-boot-k/done" ] && ok "owner killed mid-start: a later call starts djsd" || bad "stopped start leaves djsd dead until reboot"
tk 0; touch "$R/data/.gate-boot-k/done"; mkdir "$R/data/.gate-boot-k/take"; now > "$R/data/.gate-boot-k/take/at"; runk
[ ! -f "$R/started" ] && ok "a running takeover blocks a second one" || bad "two takeovers at once"
tk 0; touch "$R/data/.gate-boot-k/done"; mkdir "$R/data/.gate-boot-k/take"; echo 0 > "$R/data/.gate-boot-k/take/at"; runk
[ -f "$R/started" ] && ok "a stale takeover lock does not block forever" || bad "stale takeover lock blocks restarts"
tk 0; touch "$R/data/.gate-boot-k/done"; mv "$R/bin/pgrep" "$R/pgrep.off"; runk; mv "$R/pgrep.off" "$R/bin/pgrep"
command -v pgrep > /dev/null 2>&1 && ok "pgrep-missing case skipped (host has pgrep)" || { [ ! -f "$R/started" ] && ok "no pgrep: never takes over, so no restart loop" || bad "no pgrep: restarts on every call"; }
rm -rf "$R/data/.gate-"*; mkdir -p "$R/data/.gate-boot-3"; now > "$R/data/.gate-boot-3/at"

rm -f "$R/started" "$R/dev/djsc" "$R/flag"
rm -rf "$R/data/.gate-"*
: > "$R/data/logs/boot.log"
cat > "$R/home/djs.sh" <<EOF
#!/bin/sh
if [ -f "$R/flag" ]; then
  touch "$R/started"
  mkdir -p "$R/dev"
  touch "$R/dev/djsc"
else
  touch "$R/flag"
fi
EOF
chmod +x "$R/home/djs.sh"
env_common env DJS_BOOT_ID=boot-r DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/djs-boot.sh" >> "$R/data/logs/boot.log" 2>&1
grep -q "retry" "$R/data/logs/boot.log" && grep -q "djsd started" "$R/data/logs/boot.log" && [ -f "$R/started" ] && ok "verify-fail retries once then succeeds" || bad "retry path"

rm -f "$R/started" "$R/dev/djsc" "$R/flag"
rm -rf "$R/data/.gate-"*
: > "$R/data/logs/boot.log"
cat > "$R/home/djs.sh" <<'EOF'
#!/bin/sh
:
EOF
chmod +x "$R/home/djs.sh"
env_common env DJS_BOOT_ID=boot-n DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/djs-boot.sh" >> "$R/data/logs/boot.log" 2>&1
grep -q "did not come up" "$R/data/logs/boot.log" && ok "daemon verify negative logged honestly" || bad "daemon verify negative"
cat > "$R/home/djs.sh" <<EOF
#!/bin/sh
touch "$R/started"
mkdir -p "$R/dev"
touch "$R/dev/djsc"
EOF
chmod +x "$R/home/djs.sh"

rm -f "$R/started" "$R/dev/djsc"
rm -rf "$R/data/.gate-"*
echo boot-4 > "$MK"
env_common env DJS_BOOT_ID=boot-4 GETPROP_BOOT=0 DJS_GATE_TRIES=2 DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/djs-boot.sh" >/dev/null 2>&1
[ ! -f "$R/started" ] && [ -f "$MK" ] && ok "no boot_completed: no start, marker kept" || bad "timeout-no-boot"

rm -rf "$R/media/Android"
env_common env DJS_BOOT_ID=boot-4 DJS_GATE_TRIES=2 DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/djs-boot.sh" >/dev/null 2>&1
[ ! -f "$R/started" ] && [ ! -f "$MK" ] && ok "booted but still locked: no start, marker cleared (a completed boot is not a bootloop)" || bad "locked boot kept the marker, next boot self-disables"
env_common env DJS_BOOT_ID=boot-4b sh "$D/djs/post-fs-data.sh"
[ ! -f "$R/mod/disable" ] && ok "reboot before first unlock does not self-disable" || bad "reboot before unlock self-disabled"
rm -f "$R/mod/disable" "$MK"
mkdir -p "$R/media/Android"

N_LN=$(grep -n '^/data/adb/\$domain/\$id/service.sh$' "$D/install.sh" | tail -1 | cut -d: -f1)
C_LN=$(grep -n 'rm -rf /data/adb/\$domain/\${id}-data/.gate-\* /data/adb/\$domain/\${id}-data/.boot-attempt' "$D/install.sh" | tail -1 | cut -d: -f1)
[ -n "$N_LN" ] && [ -n "$C_LN" ] && [ "$C_LN" -lt "$N_LN" ] && ok "install.sh clears the start lock and marker before starting djs" || bad "install.sh keeps an old start lock, update leaves djsd dead"
rm -f "$R/started" "$R/dev/djsc"
rm -rf "$R/data/.gate-"*; mkdir -p "$R/data/.gate-boot-u"; echo boot-u > "$MK"; touch "$R/dev/djsc"
rm -rf "$R/data/.gate-"* "$MK"
env_common env DJS_BOOT_ID=boot-u DJS_GATE_STEP=0 DJS_POST_SLEEP=0 sh "$D/djs/service.sh"
n=0; while [ ! -f "$R/started" ] && [ $n -lt 50 ]; do sleep 0.2; n=$((n+1)); done
sleep 1
[ -f "$R/started" ] && [ ! -f "$MK" ] && ok "update over an old-version start lock: djsd restarts, no marker left" || bad "update over old lock: djsd dead or marker left"
grep -q 'rm -f "\$V/djsc"' "$D/djs/djs-boot.sh" && [ "$(grep -n 'rm -f "\$V/djsc"' "$D/djs/djs-boot.sh" | head -1 | cut -d: -f1)" -lt "$(grep -n '^start_djs$' "$D/djs/djs-boot.sh" | head -1 | cut -d: -f1)" ] && ! grep -q '^  rm -f "\$V/djsc"' "$D/djs/djs-boot.sh" && ok "stale djsc removed before every start, so the start is really verified" || bad "stale djsc can fake a verified start"

rm -f "$R/started" "$R/dev/djsc"
rm -rf "$R/data/.gate-"*
MG2="$R/nomagisk"
DJS_DATA_DIR="$R/data" DJS_MOD_DIR="$R/mod" DJS_HOME="$R/home" \
DJS_STORAGE="$R/media/Android" DJS_STORAGE_WATCH="$R/fuse/Android" \
DJS_MAGISK_DIR="$MG2" DJS_DEV_DIR="$R/dev" DJS_START_WAIT=1 DJS_SETTLE=0 \
DJS_GATE_STEP=0 DJS_POST_SLEEP=0 PATH="$R/bin:/usr/bin" sh "$D/djs/djs-boot.sh" > "$R/nolog" 2>&1
[ ! -f "$R/started" ] && grep -q "fail-safe" "$R/nolog" && ok "no nsenter off-magisk: fail-safe skip" || bad "wrong-namespace fallback possible"

rm -f "$R/started" "$R/stopped" "$R/mod/disable" "$R/dev/djsc"
rm -rf "$R/data/.gate-"*
env_common env DJS_BOOT_ID=boot-5 DJS_GATE_STEP=0 DJS_POST_SLEEP=2 DJS_STORAGE_RECHECK=0 sh "$D/djs/djs-boot.sh" >/dev/null 2>&1 &
J=$!
n=0; while [ ! -f "$R/started" ] && [ $n -lt 30 ]; do sleep 0.1; n=$((n+1)); done
rm -rf "$R/fuse/Android"
wait $J
[ -f "$R/stopped" ] && [ -f "$R/mod/disable" ] && ok "user storage break after start: djsd stopped + self-disabled" || bad "storage-break watchdog"
mkdir -p "$R/fuse/Android"

for sp in "GETPROP_SHUT=0userrequested" "GETPROP_PCTL=reboot,userrequested"; do
  rm -f "$R/started" "$R/stopped" "$R/mod/disable" "$R/dev/djsc"
  rm -rf "$R/data/.gate-"*
  env_common env $sp DJS_BOOT_ID=boot-7 DJS_GATE_STEP=0 DJS_POST_SLEEP=2 DJS_STORAGE_RECHECK=0 sh "$D/djs/djs-boot.sh" >/dev/null 2>&1 &
  J=$!
  n=0; while [ ! -f "$R/started" ] && [ $n -lt 30 ]; do sleep 0.1; n=$((n+1)); done
  rm -rf "$R/fuse/Android"
  wait $J
  [ ! -f "$R/stopped" ] && [ ! -f "$R/mod/disable" ] && ok "storage gone during shutdown ($sp): no self-disable" || bad "shutdown ($sp) self-disabled the module"
  mkdir -p "$R/fuse/Android"
done

rm -f "$R/started" "$R/stopped" "$R/mod/disable" "$R/dev/djsc"
rm -rf "$R/data/.gate-"*
env_common env DJS_BOOT_ID=boot-8 DJS_GATE_STEP=0 DJS_POST_SLEEP=2 DJS_STORAGE_RECHECK=2 sh "$D/djs/djs-boot.sh" >/dev/null 2>&1 &
J=$!
n=0; while [ ! -f "$R/started" ] && [ $n -lt 30 ]; do sleep 0.1; n=$((n+1)); done
rm -rf "$R/fuse/Android"
sleep 3
mkdir -p "$R/fuse/Android"
wait $J
[ ! -f "$R/stopped" ] && [ ! -f "$R/mod/disable" ] && ok "storage back within the recheck: no self-disable" || bad "a brief storage blip self-disabled the module"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ $FAIL -eq 0 ]
