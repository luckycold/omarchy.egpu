#!/usr/bin/env bash
# Behavior tests for egpu holder classification and reattach.
# Fake /proc fdinfo, fake sysfs, and stubs for lspci, boltctl, udevadm,
# hyprctl, pgrep, sudo (the root helper), and notifications.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
EGPU_BIN=$PWD/bin/egpu
ORIG_PATH=$PATH
suite_fails=0
case_fails=0

begin() {
  case_fails=0
  echo "== $1"
}

expect() {
  local desc=$1
  shift
  if "$@"; then
    return 0
  fi
  echo "  FAIL: $desc" >&2
  case_fails=$((case_fails + 1))
}

has() { [[ ${output:-} == *"$1"* ]]; }
lacks() { [[ ${output:-} != *"$1"* ]]; }
not_in() { [[ $1 != *"$2"* ]]; }
file_has() { grep -qF -- "$2" "$1"; }
file_lacks() { ! grep -qF -- "$2" "$1"; }
empty_file() { [[ ! -s $1 ]]; }

end_case() {
  if ((case_fails)); then
    echo "  --- output (status ${status:-?}) ---" >&2
    printf '%s\n' "${output:-}" >&2
    echo "  --- helper ---" >&2
    cat "${EGPU_HELPER_LOG:-/dev/null}" >&2 || true
    echo "  --- kill ---" >&2
    cat "${EGPU_KILL_LOG:-/dev/null}" >&2 || true
    echo "  --- notify ---" >&2
    cat "${EGPU_NOTIFY_LOG:-/dev/null}" >&2 || true
    echo "  --- trace ---" >&2
    cat "${EGPU_TRACE:-/dev/null}" >&2 || true
    echo "FAIL"
    suite_fails=$((suite_fails + 1))
  else
    echo "PASS"
  fi
  teardown
}

teardown() {
  [[ -n ${FIX:-} && -d ${FIX:-} ]] && rm -rf "$FIX"
  FIX=
  unset EGPU_PROC EGPU_SYS EGPU_DEV EGPU_KILL_LOG EGPU_HELPER_LOG EGPU_NOTIFY_LOG
  unset EGPU_BOLT_LOG EGPU_UDEV_LOG EGPU_MENU_LOG EGPU_PGREP_LOG EGPU_HYPRCTL_LOG
  unset EGPU_TRACE EGPU_HYPR_PID EGPU_SEAT EGPU_ON_RESCAN EGPU_RESCAN_FAIL
  unset EGPU_BOLT_FAIL EGPU_MENU_CHOICE EGPU_CLI EGPU_CLI_LOG EGPU_STATUS_TEXT
  unset EGPU_NOTIFY_ACTION WAYLAND_DISPLAY
  PATH=$ORIG_PATH
  hash -r
}

setup() {
  teardown
  FIX=$(mktemp -d)
  export EGPU_PROC=$FIX/proc
  export EGPU_SYS=$FIX/sys
  export EGPU_DEV=$FIX/dev
  export XDG_RUNTIME_DIR=$FIX/run
  export EGPU_KILL_LOG=$FIX/log/kill
  export EGPU_HELPER_LOG=$FIX/log/helper
  export EGPU_NOTIFY_LOG=$FIX/log/notify
  export EGPU_BOLT_LOG=$FIX/log/bolt
  export EGPU_UDEV_LOG=$FIX/log/udev
  export EGPU_MENU_LOG=$FIX/log/menu
  export EGPU_PGREP_LOG=$FIX/log/pgrep
  export EGPU_HYPRCTL_LOG=$FIX/log/hyprctl
  export EGPU_TRACE=$FIX/log/trace
  export EGPU_CLI_LOG=$FIX/log/cli
  export EGPU_WAIT_SECS=1
  export EGPU_WAIT_INTERVAL=0.05
  export EGPU_AUTH_SETTLE=0
  export EGPU_CLOSE_POLLS=2
  export EGPU_CLOSE_SLEEP=0.01
  mkdir -p "$EGPU_PROC" "$EGPU_SYS/class/drm" "$EGPU_DEV/dri/by-path" \
    "$XDG_RUNTIME_DIR" "$FIX/log" "$FIX/bin"
  : >"$EGPU_KILL_LOG"
  : >"$EGPU_HELPER_LOG"
  : >"$EGPU_NOTIFY_LOG"
  : >"$EGPU_BOLT_LOG"
  : >"$EGPU_UDEV_LOG"
  : >"$EGPU_MENU_LOG"
  : >"$EGPU_PGREP_LOG"
  : >"$EGPU_HYPRCTL_LOG"
  : >"$EGPU_CLI_LOG"
  : >"$EGPU_TRACE"
  write_stubs
  PATH=$FIX/bin:$ORIG_PATH
  hash -r
  unset WAYLAND_DISPLAY
}

write_stubs() {
  cat >"$FIX/bin/sudo" <<'EOF'
#!/bin/bash
{
  echo "BEGIN sudo"
  printf '  %s\n' "$@"
  echo "END"
} >>"${EGPU_HELPER_LOG:?}"
args=("$@")
[[ ${args[0]:-} == -n ]] && args=("${args[@]:1}")
op=
for a in "${args[@]}"; do
  case $a in
    status|remove|rescan) op=$a ;;
  esac
done
echo "helper:$op" >>"${EGPU_TRACE:?}"
case $op in
  status)
    echo "gpu=0000:07:00.0"
    echo "top=${EGPU_FAKE_TOP:-0000:01:00.0}"
    ;;
  remove) exit 0 ;;
  rescan)
    if [[ ${EGPU_RESCAN_FAIL:-0} == 1 ]]; then
      echo "rescan failed" >&2
      exit 1
    fi
    if [[ -n ${EGPU_ON_RESCAN:-} && -x $EGPU_ON_RESCAN ]]; then
      "$EGPU_ON_RESCAN"
    fi
    ;;
  *) echo "sudo stub: $*" >&2; exit 2 ;;
esac
EOF
  cat >"$FIX/bin/lspci" <<'EOF'
#!/bin/bash
echo "07:00.0 VGA compatible controller: Advanced Micro Devices, Inc. [AMD/ATI] Navi 23 [Radeon RX 6600/6600 XT/6600M] (rev c1)"
EOF
  cat >"$FIX/bin/boltctl" <<'EOF'
#!/bin/bash
{
  echo "BEGIN boltctl"
  printf '  %s\n' "$@"
  echo "END"
} >>"${EGPU_BOLT_LOG:?}"
echo "bolt:$*" >>"${EGPU_TRACE:?}"
[[ ${EGPU_BOLT_FAIL:-0} == 1 ]] && exit 1
exit 0
EOF
  cat >"$FIX/bin/udevadm" <<'EOF'
#!/bin/bash
{
  echo "BEGIN udevadm"
  printf '  %s\n' "$@"
  echo "END"
} >>"${EGPU_UDEV_LOG:?}"
if [[ ${1:-} == info ]]; then
  echo "DEVNAME=stub"
  if [[ -n ${EGPU_SEAT+x} ]]; then
    [[ -n $EGPU_SEAT ]] && echo "ID_SEAT=$EGPU_SEAT"
  else
    echo "ID_SEAT=seat-egpu"
  fi
  exit 0
fi
exit 0
EOF
  cat >"$FIX/bin/pgrep" <<'EOF'
#!/bin/bash
if [[ ${1:-} == -x && ${2:-} == Hyprland && -n ${EGPU_HYPR_PID:-} ]]; then
  printf '%s\n' "$EGPU_HYPR_PID"
  exit 0
fi
exit 1
EOF
  cat >"$FIX/bin/hyprctl" <<'EOF'
#!/bin/bash
{
  echo "BEGIN hyprctl"
  printf '  %s\n' "$@"
  echo "END"
} >>"${EGPU_HYPRCTL_LOG:?}"
exit 0
EOF
  cat >"$FIX/bin/omarchy-notification-send" <<'EOF'
#!/bin/bash
{
  echo "BEGIN omarchy-notification-send"
  printf '  %s\n' "$@"
  echo "END"
} >>"${EGPU_NOTIFY_LOG:?}"
exit 0
EOF
  cat >"$FIX/bin/notify-send" <<'EOF'
#!/bin/bash
{
  echo "BEGIN notify-send"
  printf '  %s\n' "$@"
  echo "END"
} >>"${EGPU_NOTIFY_LOG:?}"
if [[ -n ${EGPU_NOTIFY_ACTION:-} ]]; then
  printf '%s\n' "$EGPU_NOTIFY_ACTION"
fi
exit 0
EOF
  cat >"$FIX/bin/omarchy-menu-select" <<'EOF'
#!/bin/bash
{
  echo "BEGIN omarchy-menu-select"
  printf '  %s\n' "$@"
  echo "END"
} >>"${EGPU_MENU_LOG:?}"
if [[ ${EGPU_MENU_CHOICE:-} == __fail__ ]]; then
  exit 1
fi
printf '%s\n' "${EGPU_MENU_CHOICE:-Cancel}"
EOF
  chmod +x "$FIX/bin/"*
}

add_gpu() {
  local pci=$EGPU_SYS/devices/pci0000:00/0000:00:01.0/0000:07:00.0
  mkdir -p "$pci" "$EGPU_SYS/class/drm/card0" "$EGPU_DEV/dri/by-path"
  printf '%s\n' removable >"$pci/removable"
  printf '%s\n' 0x030000 >"$pci/class"
  printf '%s\n' 0x1002 >"$pci/vendor"
  printf '%s\n' 0x73ff >"$pci/device"
  ln -sfn "../../../devices/pci0000:00/0000:00:01.0/0000:07:00.0" \
    "$EGPU_SYS/class/drm/card0/device"
  : >"$EGPU_DEV/dri/card0"
  : >"$EGPU_DEV/dri/renderD129"
  ln -sfn ../renderD129 "$EGPU_DEV/dri/by-path/pci-0000:07:00.0-render"
  CARD_NODE=$EGPU_DEV/dri/card0
  RENDER_NODE=$(readlink -f "$EGPU_DEV/dri/by-path/pci-0000:07:00.0-render")
}

write_fdinfo() {
  local kind=$1 dest=$2
  case $kind in
    idle)
      cat >"$dest" <<'EOF'
drm-driver:	amdgpu
drm-memory-vram:	12 KiB
drm-memory-gtt:	0 KiB
drm-engine-gfx:	0 ns
drm-engine-compute:	0 ns
drm-engine-dma:	0 ns
EOF
      ;;
    engine)
      cat >"$dest" <<'EOF'
drm-driver:	amdgpu
drm-memory-vram:	12 KiB
drm-engine-gfx:	0 ns
drm-engine-compute:	1500 ns
EOF
      ;;
    vram)
      cat >"$dest" <<'EOF'
drm-memory-vram:	2048 KiB
drm-engine-gfx:	0 ns
EOF
      ;;
    boundary)
      cat >"$dest" <<'EOF'
drm-memory-vram:	1024 KiB
drm-engine-gfx:	0 ns
EOF
      ;;
    justover)
      cat >"$dest" <<'EOF'
drm-memory-vram:	1025 KiB
drm-engine-gfx:	0 ns
EOF
      ;;
    resident-idle)
      cat >"$dest" <<'EOF'
drm-total-vram:	8192 KiB
drm-shared-vram:	0 KiB
drm-resident-vram:	12 KiB
drm-engine-gfx:	0 ns
drm-engine-compute:	0 ns
EOF
      ;;
    total-only)
      cat >"$dest" <<'EOF'
drm-total-vram:	2048 KiB
drm-engine-gfx:	0 ns
EOF
      ;;
    one-mib)
      cat >"$dest" <<'EOF'
drm-memory-vram:	1 MiB
drm-engine-gfx:	0 ns
EOF
      ;;
    two-mib)
      cat >"$dest" <<'EOF'
drm-resident-vram:	2 MiB
drm-engine-gfx:	0 ns
EOF
      ;;
    missing) rm -f "$dest" ;;
    unreadable)
      printf '%s\n' 'drm-memory-vram:	12 KiB' >"$dest"
      chmod 000 "$dest"
      ;;
    *) echo "unknown fdinfo kind $kind" >&2; return 1 ;;
  esac
}

add_holder() {
  local pid=$1 comm=$2 fdn=$3 target=$4 kind=$5
  mkdir -p "$EGPU_PROC/$pid/fd" "$EGPU_PROC/$pid/fdinfo"
  printf '%s\n' "$comm" >"$EGPU_PROC/$pid/comm"
  ln -sfn "$target" "$EGPU_PROC/$pid/fd/$fdn"
  write_fdinfo "$kind" "$EGPU_PROC/$pid/fdinfo/$fdn"
}

add_idle_set() {
  add_holder 900001 brave 3 "$RENDER_NODE" idle
  add_holder 900002 beepertexts 4 "$RENDER_NODE" idle
  add_holder 900003 t3 5 "$RENDER_NODE" idle
}

run_cmd() {
  status=0
  output=$("$@" 2>&1) || status=$?
}

section() {
  # $1 is the heading prefix; print lines until the next heading-like line.
  awk -v h="$1" '
    index($0, h) == 1 { on = 1; next }
    on && /^(Active|Idle|No )/ { on = 0 }
    on { print }
  ' <<<"$output"
}

write_on_rescan() {
  local mode=$1
  cat >"$FIX/on-rescan.sh" <<EOF
#!/bin/bash
set -euo pipefail
SYS=$EGPU_SYS
DEV=$EGPU_DEV
pci=\$SYS/devices/pci0000:00/0000:00:01.0/0000:07:00.0
mkdir -p "\$pci" "\$SYS/class/drm/card0" "\$DEV/dri/by-path"
printf '%s\n' removable >"\$pci/removable"
printf '%s\n' 0x030000 >"\$pci/class"
printf '%s\n' 0x1002 >"\$pci/vendor"
printf '%s\n' 0x73ff >"\$pci/device"
ln -sfn "../../../devices/pci0000:00/0000:00:01.0/0000:07:00.0" "\$SYS/class/drm/card0/device"
: >"\$DEV/dri/card0"
if [[ $mode == full ]]; then
  : >"\$DEV/dri/renderD129"
  ln -sfn ../renderD129 "\$DEV/dri/by-path/pci-0000:07:00.0-render"
fi
EOF
  chmod +x "$FIX/on-rescan.sh"
  export EGPU_ON_RESCAN=$FIX/on-rescan.sh
}

add_tb() {
  local id=$1 name=$2 auth=$3 uuid=$4
  local d=$EGPU_SYS/bus/thunderbolt/devices/$id
  mkdir -p "$d"
  printf '%s\n' "$name" >"$d/device_name"
  printf '%s\n' "$auth" >"$d/authorized"
  printf '%s\n' "$uuid" >"$d/unique_id"
}

mark_ejected() {
  printf '%s\n' "$EGPU_SYS/bus/thunderbolt/devices/0-1" >"$XDG_RUNTIME_DIR/egpu-ejected"
}

# --- eject / holders -------------------------------------------------------

test_all_idle_proceeds_without_prompt() {
  begin "all-idle eject proceeds without the in-use prompt"
  setup
  add_gpu
  add_idle_set
  run_cmd "$EGPU_BIN" eject </dev/null
  expect "exit 0" test "$status" -eq 0
  expect "names the gpu" has "Radeon RX 6600/6600 XT/6600M"
  expect "no active holders" has "No active holders."
  expect "idle count" has "Idle holders: 3"
  expect "points at holders for names" has "egpu holders"
  expect "does not list brave inline" lacks "brave"
  expect "no eject-anyway prompt" lacks "Eject anyway"
  expect "no close prompt" lacks "Close active"
  expect "no re-run message" lacks "Re-run with"
  expect "no choice prompt" lacks "Choice"
  expect "success" has "Safe to unplug."
  expect "removed the subtree" file_has "$EGPU_HELPER_LOG" "  remove"
  expect "did not signal anyone" empty_file "$EGPU_KILL_LOG"
  expect "notified" file_has "$EGPU_NOTIFY_LOG" "Safe to unplug."
  expect "menu not used" empty_file "$EGPU_MENU_LOG"
  end_case
}

test_all_idle_graphical_skips_menu() {
  begin "all-idle graphical (bar click) skips the menu"
  setup
  add_gpu
  add_idle_set
  export WAYLAND_DISPLAY=wayland-test
  run_cmd "$EGPU_BIN" eject </dev/null
  expect "exit 0" test "$status" -eq 0
  expect "success" has "Safe to unplug."
  expect "menu not used" empty_file "$EGPU_MENU_LOG"
  expect "did not signal anyone" empty_file "$EGPU_KILL_LOG"
  expect "removed" file_has "$EGPU_HELPER_LOG" "  remove"
  end_case
}

test_all_idle_dry_run() {
  begin "all-idle --dry-run changes nothing"
  setup
  add_gpu
  add_idle_set
  run_cmd timeout 2 "$EGPU_BIN" eject --dry-run </dev/zero
  expect "exit 0" test "$status" -eq 0
  expect "dry run" has "dry run: nothing changed"
  expect "idle count" has "Idle holders: 3"
  expect "no success notify text" lacks "Safe to unplug."
  expect "did not remove" file_lacks "$EGPU_HELPER_LOG" "  remove"
  expect "no notify" empty_file "$EGPU_NOTIFY_LOG"
  expect "did not signal" empty_file "$EGPU_KILL_LOG"
  end_case
}

test_mixed_nontty_refuses() {
  begin "mixed holders, non-tty, no --yes: refuse without killing"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" engine
  run_cmd "$EGPU_BIN" eject </dev/null
  expect "exit 1" test "$status" -eq 1
  expect "names the active app" has "mpv"
  expect "idle count" has "Idle holders: 3"
  expect "tells you how to proceed" has "Re-run with --yes"
  expect "offers close-apps flag" has "--close-apps"
  expect "does not list idle names" lacks "brave"
  expect "did not remove" file_lacks "$EGPU_HELPER_LOG" "  remove"
  expect "did not signal" empty_file "$EGPU_KILL_LOG"
  expect "menu not used" empty_file "$EGPU_MENU_LOG"
  end_case
}

test_mixed_yes_does_not_kill() {
  begin "mixed --yes ejects without signalling holders"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" engine
  run_cmd "$EGPU_BIN" eject --yes </dev/null
  expect "exit 0" test "$status" -eq 0
  expect "success" has "Safe to unplug."
  expect "no choice prompt" lacks "Choice"
  expect "removed" file_has "$EGPU_HELPER_LOG" "  remove"
  expect "did not signal" empty_file "$EGPU_KILL_LOG"
  end_case
}

test_mixed_close_apps_kills_only_active() {
  begin "mixed --close-apps signals only the active pid"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" vram
  run_cmd "$EGPU_BIN" eject --close-apps </dev/null
  expect "exit 0" test "$status" -eq 0
  expect "success" has "Safe to unplug."
  expect "signalled mpv" file_has "$EGPU_KILL_LOG" "900010"
  expect "did not signal brave" file_lacks "$EGPU_KILL_LOG" "900001"
  expect "did not signal beeper" file_lacks "$EGPU_KILL_LOG" "900002"
  expect "did not signal t3" file_lacks "$EGPU_KILL_LOG" "900003"
  expect "removed" file_has "$EGPU_HELPER_LOG" "  remove"
  end_case
}

test_mixed_dry_run() {
  begin "mixed --dry-run lists active holders and does not prompt"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" engine
  run_cmd timeout 2 "$EGPU_BIN" eject --dry-run </dev/zero
  expect "exit 0" test "$status" -eq 0
  expect "shows mpv" has "mpv"
  expect "idle count" has "Idle holders: 3"
  expect "dry run" has "dry run: nothing changed"
  expect "no choice" lacks "Choice"
  expect "did not remove" file_lacks "$EGPU_HELPER_LOG" "  remove"
  expect "did not signal" empty_file "$EGPU_KILL_LOG"
  end_case
}

test_mixed_graphical_menu_closes_active_only() {
  begin "graphical menu closes active holders only"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" engine
  export WAYLAND_DISPLAY=wayland-test
  export EGPU_MENU_CHOICE=$'icon\tClose active apps, then eject\tapps'
  run_cmd "$EGPU_BIN" eject </dev/null
  expect "exit 0" test "$status" -eq 0
  expect "menu saw mpv" file_has "$EGPU_MENU_LOG" "mpv"
  expect "menu saw idle count" file_has "$EGPU_MENU_LOG" "3 idle"
  expect "menu did not name brave" file_lacks "$EGPU_MENU_LOG" "brave"
  expect "menu offers closing active apps" file_has "$EGPU_MENU_LOG" "Close active apps"
  expect "signalled mpv" file_has "$EGPU_KILL_LOG" "900010"
  expect "did not signal brave" file_lacks "$EGPU_KILL_LOG" "900001"
  expect "removed" file_has "$EGPU_HELPER_LOG" "  remove"
  end_case
}

test_mixed_graphical_cancel() {
  begin "graphical cancel does not remove or signal"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" engine
  export WAYLAND_DISPLAY=wayland-test
  export EGPU_MENU_CHOICE=__fail__
  run_cmd "$EGPU_BIN" eject </dev/null
  expect "exit 0" test "$status" -eq 0
  expect "did not remove" file_lacks "$EGPU_HELPER_LOG" "  remove"
  expect "did not signal" empty_file "$EGPU_KILL_LOG"
  end_case
}

pty_eject() {
  local keys=$1
  export EGPU_PTY_OUT=$FIX/pty.out
  python3 - "$EGPU_BIN" "$keys" "$EGPU_PTY_OUT" <<'PY'
import os, sys, pty, select, time
bin_path, keys, dest = sys.argv[1:]
master, slave = pty.openpty()
pid = os.fork()
if pid == 0:
    os.setsid()
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(master)
    os.close(slave)
    os.execvpe(bin_path, [bin_path, "eject"], os.environ.copy())
os.close(slave)
buf = b""
phases = []

def pump(timeout):
    global buf
    end = time.time() + timeout
    while time.time() < end:
        r, _, _ = select.select([master], [], [], 0.1)
        if master not in r:
            cpid, _ = os.waitpid(pid, os.WNOHANG)
            if cpid == pid:
                return False
            continue
        try:
            chunk = os.read(master, 4096)
        except OSError:
            return False
        if not chunk:
            return False
        buf += chunk
    return True

def wait_for(token, timeout=5):
    end = time.time() + timeout
    while token not in buf and time.time() < end:
        pump(0.2)
    return token in buf

if not wait_for(b"Choice"):
    phases.append(buf)
else:
    for key in keys.split(","):
        phases.append(buf[:])
        os.write(master, (key + "\n").encode())
        time.sleep(0.2)
        pump(0.4)
pump(1.5)
os.close(master)
try:
    _, status = os.waitpid(pid, 0)
except ChildProcessError:
    status = 0
code = os.waitstatus_to_exitcode(status)
text = buf.decode("utf-8", "replace")
with open(dest, "w", encoding="utf-8") as fh:
    fh.write(text)
phase_dir = dest + ".phases"
os.makedirs(phase_dir, exist_ok=True)
for i, phase in enumerate(phases):
    with open(f"{phase_dir}/{i}", "wb") as fh:
        fh.write(phase)
with open(dest + ".code", "w", encoding="utf-8") as fh:
    fh.write(str(code))
PY
  status=$(<"$EGPU_PTY_OUT.code")
  output=$(<"$EGPU_PTY_OUT")
}

test_tty_show_idle_then_eject() {
  begin "tty prompt shows idle names only on request, then ejects"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" engine
  pty_eject "i,e"
  local phase1
  phase1=$(<"$EGPU_PTY_OUT.phases/0")
  expect "exit 0" test "$status" -eq 0
  expect "prompt appeared before the answer" grep -q Choice <<<"$phase1"
  expect "active app visible before the answer" grep -q mpv <<<"$phase1"
  expect "idle count visible before the answer" grep -q "Idle holders: 3" <<<"$phase1"
  expect "idle names hidden until asked" not_in "$phase1" brave
  expect "names shown after i" has "brave"
  expect "beeper shown after i" has "beepertexts"
  expect "success" has "Safe to unplug."
  expect "did not signal" empty_file "$EGPU_KILL_LOG"
  expect "removed" file_has "$EGPU_HELPER_LOG" "  remove"
  end_case
}

test_tty_close_active_only() {
  begin "tty close-active signals only the active pid"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" engine
  pty_eject "c"
  expect "exit 0" test "$status" -eq 0
  expect "success" has "Safe to unplug."
  expect "signalled mpv" file_has "$EGPU_KILL_LOG" "900010"
  expect "did not signal brave" file_lacks "$EGPU_KILL_LOG" "900001"
  expect "did not signal beeper" file_lacks "$EGPU_KILL_LOG" "900002"
  end_case
}

test_tty_cancel() {
  begin "tty cancel leaves the gpu in place"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" engine
  pty_eject "q"
  expect "exit 0" test "$status" -eq 0
  expect "cancelled" has "cancelled"
  expect "did not remove" file_lacks "$EGPU_HELPER_LOG" "  remove"
  expect "did not signal" empty_file "$EGPU_KILL_LOG"
  end_case
}

test_holders_splits_active_and_idle() {
  begin "egpu holders prints active and idle separately"
  setup
  add_gpu
  add_idle_set
  add_holder 900010 mpv 4 "$RENDER_NODE" engine
  run_cmd "$EGPU_BIN" holders
  expect "exit 0" test "$status" -eq 0
  local active idle
  active=$(section "Active (using the GPU):")
  idle=$(section "Idle (open, not using the GPU):")
  expect "mpv is active" grep -q mpv <<<"$active"
  expect "brave is idle" grep -q brave <<<"$idle"
  expect "beeper is idle" grep -q beepertexts <<<"$idle"
  expect "t3 is idle" grep -q $'\t'"t3"$'\t' <<<"$idle"
  expect "brave is not active" not_in "$active" brave
  expect "mpv is not idle" not_in "$idle" mpv
  end_case
}

test_classification_boundaries() {
  begin "fdinfo boundaries: 1 MiB, engines, resident vs total, unreadable"
  setup
  add_gpu
  add_holder 900101 bound 3 "$RENDER_NODE" boundary
  add_holder 900102 over 3 "$RENDER_NODE" justover
  add_holder 900103 onemib 3 "$RENDER_NODE" one-mib
  add_holder 900104 twomib 3 "$RENDER_NODE" two-mib
  add_holder 900105 resident 3 "$RENDER_NODE" resident-idle
  add_holder 900106 total 3 "$RENDER_NODE" total-only
  add_holder 900107 eng 3 "$RENDER_NODE" engine
  add_holder 900108 missing 3 "$RENDER_NODE" missing
  add_holder 900109 unreadable 3 "$RENDER_NODE" unreadable
  # One pid with an idle fd and an active fd is active, once.
  add_holder 900110 both 3 "$RENDER_NODE" idle
  add_holder 900110 both 4 "$RENDER_NODE" engine
  run_cmd "$EGPU_BIN" holders
  expect "exit 0" test "$status" -eq 0
  local active idle
  active=$(section "Active (using the GPU):")
  idle=$(section "Idle (open, not using the GPU):")
  expect "1024 KiB is idle" grep -q bound <<<"$idle"
  expect "1 MiB unit is idle" grep -q onemib <<<"$idle"
  expect "resident 12 KiB is idle even if total is large" grep -q resident <<<"$idle"
  expect "1025 KiB is active" grep -q over <<<"$active"
  expect "2 MiB is active" grep -q twomib <<<"$active"
  expect "total-only over 1 MiB is active" grep -q total <<<"$active"
  expect "engine time is active" grep -q eng <<<"$active"
  expect "missing fdinfo is active" grep -q missing <<<"$active"
  expect "unreadable fdinfo is active" grep -q unreadable <<<"$active"
  expect "mixed fds collapse to active" grep -q both <<<"$active"
  expect "mixed fds are not also idle" not_in "$idle" both
  local rows
  rows=$(grep -c $'\t'"both"$'\t' <<<"$output" || true)
  expect "mixed fds are a single row" test "$rows" -eq 1
  end_case
}

test_unreadable_close_apps_targets_it() {
  begin "unreadable fdinfo is closed with the active set"
  setup
  add_gpu
  add_holder 900001 brave 3 "$RENDER_NODE" idle
  add_holder 900108 missing 3 "$RENDER_NODE" missing
  run_cmd "$EGPU_BIN" eject --close-apps </dev/null
  expect "exit 0" test "$status" -eq 0
  expect "signalled the unreadable holder" file_has "$EGPU_KILL_LOG" "900108"
  expect "did not signal brave" file_lacks "$EGPU_KILL_LOG" "900001"
  end_case
}

test_compositor_refuses() {
  begin "Hyprland holding the card node refuses eject"
  setup
  add_gpu
  add_idle_set
  add_holder 900020 Hyprland 7 "$CARD_NODE" idle
  export EGPU_HYPR_PID=900020
  run_cmd "$EGPU_BIN" eject --yes </dev/null
  expect "exit 3" test "$status" -eq 3
  expect "refuses" has "REFUSING:"
  expect "mentions Hyprland" has "Hyprland"
  expect "did not remove" file_lacks "$EGPU_HELPER_LOG" "  remove"
  expect "did not signal" empty_file "$EGPU_KILL_LOG"
  expect "critical notify" file_has "$EGPU_NOTIFY_LOG" "can't eject safely"
  run_cmd "$EGPU_BIN" eject --dry-run </dev/null
  expect "dry-run also refuses" test "$status" -eq 3
  expect "dry-run does not notify" file_has "$EGPU_NOTIFY_LOG" "can't eject safely"
  # dry-run must not add a second notification; the log is only the earlier one.
  local n
  n=$(grep -c "can't eject safely" "$EGPU_NOTIFY_LOG" || true)
  expect "dry-run did not notify again" test "$n" -eq 1
  end_case
}

test_compositor_render_node_does_not_refuse() {
  begin "Hyprland holding only the render node does not refuse"
  setup
  add_gpu
  add_holder 900021 Hyprland 7 "$RENDER_NODE" idle
  export EGPU_HYPR_PID=900021
  run_cmd "$EGPU_BIN" eject --dry-run </dev/null
  expect "exit 0" test "$status" -eq 0
  expect "not a refusal" lacks "REFUSING:"
  expect "dry run" has "dry run: nothing changed"
  end_case
}

# --- reattach --------------------------------------------------------------

test_reattach_success() {
  begin "reattach authorizes, rescans, waits, checks seat, notifies"
  setup
  add_tb 0-1 "TREBLEET eGPU" 0 "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
  add_tb 0-2 "CalDigit TS4" 1 "11111111-2222-3333-4444-555555555555"
  mark_ejected
  write_on_rescan full
  run_cmd "$EGPU_BIN" reattach
  expect "exit 0" test "$status" -eq 0
  expect "names the gpu" has "Radeon RX 6600/6600 XT/6600M"
  expect "says it is back" has "is back"
  expect "seat rule ok" has "ID_SEAT=seat-egpu"
  expect "no seat warning" lacks "WARNING:"
  expect "authorized the egpu uuid" file_has "$EGPU_BOLT_LOG" "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
  expect "did not authorize the dock" file_lacks "$EGPU_BOLT_LOG" "11111111-2222-3333-4444-555555555555"
  expect "rescanned" file_has "$EGPU_HELPER_LOG" "  rescan"
  expect "authorize happened before rescan" awk '
    /bolt:authorize aaaaaaaa/ { b = NR }
    /helper:rescan/ { r = NR }
    END { exit !(b && r && b < r) }
  ' "$EGPU_TRACE"
  expect "queried the card node" file_has "$EGPU_UDEV_LOG" "$EGPU_DEV/dri/card0"
  expect "notified success" file_has "$EGPU_NOTIFY_LOG" "eGPU reattached"
  expect "state file cleared" test ! -e "$XDG_RUNTIME_DIR/egpu-ejected"
  end_case
}

test_reattach_timeout() {
  begin "reattach times out when DRM nodes never appear"
  setup
  add_tb 0-1 "TREBLEET eGPU" 1 "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
  mark_ejected
  run_cmd "$EGPU_BIN" reattach
  expect "exit 1" test "$status" -eq 1
  expect "explains the timeout" has "No eGPU found after rescan"
  expect "does not claim success" lacks "is back"
  expect "rescanned" file_has "$EGPU_HELPER_LOG" "  rescan"
  expect "notified the failure" file_has "$EGPU_NOTIFY_LOG" "No eGPU found after rescan"
  expect "keeps the ejected state" test -f "$XDG_RUNTIME_DIR/egpu-ejected"
  end_case
}

test_reattach_card_without_render_times_out() {
  begin "reattach waits for the render node, not just the card"
  setup
  mark_ejected
  write_on_rescan card-only
  run_cmd "$EGPU_BIN" reattach
  expect "exit 1" test "$status" -eq 1
  expect "timeout" has "No eGPU found after rescan"
  expect "state kept" test -f "$XDG_RUNTIME_DIR/egpu-ejected"
  end_case
}

test_reattach_seat_rule_missing() {
  begin "reattach warns when ID_SEAT is not seat-egpu"
  setup
  mark_ejected
  write_on_rescan full
  export EGPU_SEAT=seat0
  run_cmd "$EGPU_BIN" reattach
  expect "exit 0" test "$status" -eq 0
  expect "gpu came back" has "is back"
  expect "warning" has "WARNING:"
  expect "names the bad seat" has "seat0"
  expect "says what seat is required" has "seat-egpu"
  expect "mentions Hyprland" has "Hyprland"
  expect "critical notify" file_has "$EGPU_NOTIFY_LOG" "seat rule"
  expect "state cleared" test ! -e "$XDG_RUNTIME_DIR/egpu-ejected"
  end_case
}

test_reattach_already_attached_checks_seat_without_rescan() {
  begin "reattach of an already-present gpu does not rescan"
  setup
  add_gpu
  mark_ejected
  export EGPU_SEAT=seat-egpu
  run_cmd "$EGPU_BIN" reattach
  expect "exit 0" test "$status" -eq 0
  expect "already attached" has "already attached"
  expect "did not rescan" file_lacks "$EGPU_HELPER_LOG" "  rescan"
  expect "state cleared" test ! -e "$XDG_RUNTIME_DIR/egpu-ejected"
  end_case
}

test_reattach_rescan_failure() {
  begin "a failed PCI rescan is reported and keeps ejected state"
  setup
  mark_ejected
  export EGPU_RESCAN_FAIL=1
  run_cmd "$EGPU_BIN" reattach
  expect "exit 1" test "$status" -eq 1
  expect "reported failure" has "Reattach failed"
  expect "notified" file_has "$EGPU_NOTIFY_LOG" "Reattach failed"
  expect "state kept" test -f "$XDG_RUNTIME_DIR/egpu-ejected"
  end_case
}

test_reattach_boltctl_failure_still_rescans() {
  begin "boltctl failure warns and still rescans"
  setup
  add_tb 0-1 "TREBLEET eGPU" 0 "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
  mark_ejected
  write_on_rescan full
  export EGPU_BOLT_FAIL=1
  run_cmd "$EGPU_BIN" reattach
  expect "exit 0" test "$status" -eq 0
  expect "warning" has "WARNING:"
  expect "still came back" has "is back"
  expect "rescanned" file_has "$EGPU_HELPER_LOG" "  rescan"
  end_case
}

# --- replug offer and menu -------------------------------------------------

write_cli_stub() {
  cat >"$FIX/bin/egpu-cli" <<'EOF'
#!/bin/bash
{
  echo "BEGIN egpu"
  printf '  %s\n' "$@"
  echo "END"
} >>"${EGPU_CLI_LOG:?}"
case ${1:-} in
  status) printf '%s\n' "${EGPU_STATUS_TEXT:-No eGPU attached}" ;;
  reattach) echo "reattach-invoked" ;;
esac
EOF
  chmod +x "$FIX/bin/egpu-cli"
  export EGPU_CLI=$FIX/bin/egpu-cli
}

test_replug_offer_notifies_without_rescan() {
  begin "replug offer notifies with a Reattach action and does not rescan"
  setup
  write_cli_stub
  export EGPU_REPLUG_SETTLE_SECS=0
  export EGPU_STATUS_TEXT="No eGPU attached"
  local dev=$EGPU_SYS/bus/thunderbolt/devices/0-1
  mkdir -p "$dev"
  printf '%s\n' "TREBLEET eGPU" >"$dev/device_name"
  printf '%s\n' "Advanced Micro Devices" >"$dev/vendor_name"
  run_cmd "$PWD/extras/egpu-replug-offer" "$dev"
  expect "exit 0" test "$status" -eq 0
  expect "uses the omarchy notification" file_has "$EGPU_NOTIFY_LOG" "BEGIN omarchy-notification-send"
  expect "headline" file_has "$EGPU_NOTIFY_LOG" "eGPU plugged in"
  expect "action label" file_has "$EGPU_NOTIFY_LOG" "Reattach"
  expect "action runs reattach" file_has "$EGPU_NOTIFY_LOG" "reattach"
  expect "action targets the cli" file_has "$EGPU_NOTIFY_LOG" "$EGPU_CLI"
  expect "did not invoke reattach itself" file_lacks "$EGPU_CLI_LOG" "  reattach"
  expect "checked status" file_has "$EGPU_CLI_LOG" "  status"
  expect "helper never ran" empty_file "$EGPU_HELPER_LOG"
  end_case
}

test_replug_offer_silent_when_attached() {
  begin "replug offer stays quiet when the gpu is already attached"
  setup
  write_cli_stub
  export EGPU_REPLUG_SETTLE_SECS=0
  export EGPU_STATUS_TEXT="eGPU attached: Radeon RX 6600"
  local dev=$EGPU_SYS/bus/thunderbolt/devices/0-1
  mkdir -p "$dev"
  printf '%s\n' "Radeon eGPU" >"$dev/device_name"
  run_cmd "$PWD/extras/egpu-replug-offer" "$dev"
  expect "exit 0" test "$status" -eq 0
  expect "no notification" empty_file "$EGPU_NOTIFY_LOG"
  expect "helper never ran" empty_file "$EGPU_HELPER_LOG"
  end_case
}

test_replug_offer_ignores_docks() {
  begin "replug offer ignores a non-gpu thunderbolt device"
  setup
  write_cli_stub
  export EGPU_REPLUG_SETTLE_SECS=30
  export EGPU_STATUS_TEXT="No eGPU attached"
  local dev=$EGPU_SYS/bus/thunderbolt/devices/0-3
  mkdir -p "$dev"
  printf '%s\n' "CalDigit TS4" >"$dev/device_name"
  printf '%s\n' "CalDigit" >"$dev/vendor_name"
  printf '%s\n' 0 >"$dev/authorized"
  run_cmd timeout 2 "$PWD/extras/egpu-replug-offer" "$dev"
  expect "exit 0 (did not wait out the settle)" test "$status" -eq 0
  expect "no notification" empty_file "$EGPU_NOTIFY_LOG"
  expect "helper never ran" empty_file "$EGPU_HELPER_LOG"
  end_case
}

test_replug_offer_notify_send_fallback() {
  begin "without omarchy notifications, notify-send action runs reattach"
  setup
  write_cli_stub
  rm -f "$FIX/bin/omarchy-notification-send"
  hash -r
  export EGPU_REPLUG_SETTLE_SECS=0
  export EGPU_STATUS_TEXT="eGPU ejected: safe to unplug"
  export EGPU_NOTIFY_ACTION=reattach
  local dev=$EGPU_SYS/bus/thunderbolt/devices/0-1
  mkdir -p "$dev"
  printf '%s\n' "NVIDIA eGPU" >"$dev/device_name"
  run_cmd "$PWD/extras/egpu-replug-offer" "$dev"
  expect "exit 0" test "$status" -eq 0
  expect "used notify-send" file_has "$EGPU_NOTIFY_LOG" "BEGIN notify-send"
  expect "action id" file_has "$EGPU_NOTIFY_LOG" "reattach=Reattach"
  expect "ran reattach only after the action" file_has "$EGPU_CLI_LOG" "  reattach"
  expect "helper still not called by the offer" empty_file "$EGPU_HELPER_LOG"
  end_case
}

test_replug_offer_dismiss_does_not_reattach() {
  begin "dismissing the fallback notification does not reattach"
  setup
  write_cli_stub
  rm -f "$FIX/bin/omarchy-notification-send"
  hash -r
  export EGPU_REPLUG_SETTLE_SECS=0
  export EGPU_NOTIFY_ACTION=dismiss
  local dev=$EGPU_SYS/bus/thunderbolt/devices/0-1
  mkdir -p "$dev"
  printf '%s\n' "eGPU Enclosure" >"$dev/device_name"
  run_cmd "$PWD/extras/egpu-replug-offer" "$dev"
  expect "exit 0" test "$status" -eq 0
  expect "did not reattach" file_lacks "$EGPU_CLI_LOG" "  reattach"
  end_case
}

test_menu_has_eject_and_reattach() {
  begin "omarchy menu exposes Eject and Reattach"
  setup
  local menu=extras/omarchy-menu.jsonc
  expect "eject entry" grep -q 'egpu.eject' "$menu"
  expect "reattach entry" grep -q 'egpu.reattach' "$menu"
  expect "eject label" grep -q 'Eject eGPU' "$menu"
  expect "reattach label" grep -q 'Reattach eGPU' "$menu"
  expect "reattach is offered whenever the gpu is not attached" \
    grep -qF 'state!=\"attached\"' "$menu"
  expect "udev offer rule exists" test -f extras/73-egpu-replug-offer.rules
  expect "udev rule does not rescan" file_lacks extras/73-egpu-replug-offer.rules "rescan"
  expect "udev rule starts the offer" file_has extras/73-egpu-replug-offer.rules "egpu-replug-offer"
  expect "installer installs the offer" file_has extras/install.sh "egpu-replug-offer"
  expect "installer installs the rule" file_has extras/install.sh "73-egpu-replug-offer.rules"
  expect "installer removes the offer" file_has extras/install.sh "egpu-replug-offer"
  end_case
}

tests=(
  test_all_idle_proceeds_without_prompt
  test_all_idle_graphical_skips_menu
  test_all_idle_dry_run
  test_mixed_nontty_refuses
  test_mixed_yes_does_not_kill
  test_mixed_close_apps_kills_only_active
  test_mixed_dry_run
  test_mixed_graphical_menu_closes_active_only
  test_mixed_graphical_cancel
  test_tty_show_idle_then_eject
  test_tty_close_active_only
  test_tty_cancel
  test_holders_splits_active_and_idle
  test_classification_boundaries
  test_unreadable_close_apps_targets_it
  test_compositor_refuses
  test_compositor_render_node_does_not_refuse
  test_reattach_success
  test_reattach_timeout
  test_reattach_card_without_render_times_out
  test_reattach_seat_rule_missing
  test_reattach_already_attached_checks_seat_without_rescan
  test_reattach_rescan_failure
  test_reattach_boltctl_failure_still_rescans
  test_replug_offer_notifies_without_rescan
  test_replug_offer_silent_when_attached
  test_replug_offer_ignores_docks
  test_replug_offer_notify_send_fallback
  test_replug_offer_dismiss_does_not_reattach
  test_menu_has_eject_and_reattach
)

for t in "${tests[@]}"; do
  "$t" || true
done

echo
if ((suite_fails)); then
  echo "$suite_fails test(s) failed"
  exit 1
fi
echo "all ${#tests[@]} tests passed"
