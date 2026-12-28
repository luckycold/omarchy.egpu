#!/usr/bin/env bash
# Drive egpu in a real terminal and save before/after screenshots.
# Requires DISPLAY, xfce4-terminal, tmux, xdotool, and ImageMagick's import.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-/tmp/egpu-visual-shots}
mkdir -p "$out"
EGPU=$root/bin/egpu

sock=egpu-visual
conf=$(mktemp)
cat >"$conf" <<'EOF'
set -g status off
set -g mouse off
set -g default-terminal "tmux-256color"
setw -g aggressive-resize on
EOF

cleanup() {
  tmux -L "$sock" kill-server >/dev/null 2>&1 || true
  if [[ -n ${term_pid:-} ]]; then
    kill "$term_pid" >/dev/null 2>&1 || true
  fi
  rm -f "$conf"
}
trap cleanup EXIT

shot() {
  local title=$1 dest=$2 id="" n=0
  while (( n < 40 )); do
    n=$((n + 1))
    id=$(xdotool search --name "$title" 2>/dev/null | head -1 || true)
    [[ -n $id ]] && break
    sleep 0.15
  done
  [[ -n $id ]] || { echo "no window titled $title" >&2; return 1; }
  xdotool windowactivate --sync "$id"
  sleep 0.35
  import -window "$id" -pause 0 "$dest"
  echo "saved $dest"
}

open_term() {
  local title=$1 session=$2
  xfce4-terminal --disable-server \
    --hide-menubar --hide-scrollbar --hide-toolbar \
    --dynamic-title-mode=none \
    --title="$title" --initial-title="$title" \
    --geometry=108x36+60+40 \
    --font="DejaVu Sans Mono 13" \
    --color-bg="#1b1d1e" --color-text="#e8e6e3" \
    --command="tmux -L $sock -f $conf attach -t $session" &
  term_pid=$!
}

wait_pane() {
  local session=$1 needle=$2 timeout=${3:-20}
  local start now
  start=$(date +%s)
  while true; do
    if grep -qF "$needle" <<<"$(tmux -L "$sock" capture-pane -p -t "$session")"; then
      return 0
    fi
    now=$(date +%s)
    if (( now - start > timeout )); then
      echo "timed out waiting for: $needle" >&2
      tmux -L "$sock" capture-pane -p -t "$session" >&2 || true
      return 1
    fi
    sleep 0.15
  done
}

new_fix() {
  FIX=$(mktemp -d /tmp/egpu-demo.XXXX)
  export EGPU_PROC=$FIX/proc EGPU_SYS=$FIX/sys EGPU_DEV=$FIX/dev
  export XDG_RUNTIME_DIR=$FIX/run
  export EGPU_KILL_LOG=$FIX/kill EGPU_HELPER_LOG=$FIX/helper
  export EGPU_NOTIFY_LOG=$FIX/notify EGPU_BOLT_LOG=$FIX/bolt EGPU_UDEV_LOG=$FIX/udev
  export EGPU_WAIT_SECS=8 EGPU_WAIT_INTERVAL=0.1 EGPU_AUTH_SETTLE=0
  export EGPU_CLOSE_POLLS=1 EGPU_CLOSE_SLEEP=0
  export EGPU_SEAT=seat-egpu
  mkdir -p "$EGPU_PROC" "$EGPU_SYS/class/drm" "$EGPU_DEV/dri/by-path" "$XDG_RUNTIME_DIR"
  : >"$EGPU_KILL_LOG"
  STUB=$FIX/bin
  mkdir -p "$STUB"
  cat >"$STUB/sudo" <<'EOF'
#!/bin/bash
args=("$@")
[[ ${args[0]:-} == -n ]] && args=("${args[@]:1}")
op=
for a in "${args[@]}"; do
  case $a in
    status|remove|rescan) op=$a ;;
  esac
done
case $op in
  status) echo "gpu=0000:07:00.0"; echo "top=0000:01:00.0" ;;
  remove) exit 0 ;;
  rescan)
    if [[ -n ${EGPU_ON_RESCAN:-} ]]; then "$EGPU_ON_RESCAN"; fi
    ;;
  *) exit 2 ;;
esac
EOF
  cat >"$STUB/lspci" <<'EOF'
#!/bin/bash
echo "07:00.0 VGA compatible controller: Advanced Micro Devices, Inc. [AMD/ATI] Navi 23 [Radeon RX 6600/6600 XT/6600M] (rev c1)"
EOF
  cat >"$STUB/boltctl" <<'EOF'
#!/bin/bash
exit 0
EOF
  cat >"$STUB/udevadm" <<'EOF'
#!/bin/bash
echo "ID_SEAT=${EGPU_SEAT:-seat-egpu}"
EOF
  cat >"$STUB/pgrep" <<'EOF'
#!/bin/bash
exit 1
EOF
  cat >"$STUB/hyprctl" <<'EOF'
#!/bin/bash
exit 0
EOF
  cat >"$STUB/omarchy-notification-send" <<'EOF'
#!/bin/bash
exit 0
EOF
  cat >"$STUB/notify-send" <<'EOF'
#!/bin/bash
exit 0
EOF
  chmod +x "$STUB"/*
  export PATH="$STUB:$PATH"
}

add_gpu() {
  local pci=$EGPU_SYS/devices/pci0000:00/0000:00:01.0/0000:07:00.0
  mkdir -p "$pci" "$EGPU_SYS/class/drm/card0"
  printf '%s\n' removable >"$pci/removable"
  printf '%s\n' 0x030000 >"$pci/class"
  printf '%s\n' 0x1002 >"$pci/vendor"
  printf '%s\n' 0x73ff >"$pci/device"
  ln -sfn "../../../devices/pci0000:00/0000:00:01.0/0000:07:00.0" \
    "$EGPU_SYS/class/drm/card0/device"
  : >"$EGPU_DEV/dri/card0"
  : >"$EGPU_DEV/dri/renderD129"
  ln -sfn ../renderD129 "$EGPU_DEV/dri/by-path/pci-0000:07:00.0-render"
  RENDER_NODE=$(readlink -f "$EGPU_DEV/dri/by-path/pci-0000:07:00.0-render")
}

add_holder() {
  local pid=$1 comm=$2 kind=$3
  local dest=$EGPU_PROC/$pid/fdinfo/3
  mkdir -p "$EGPU_PROC/$pid/fd" "$EGPU_PROC/$pid/fdinfo"
  printf '%s\n' "$comm" >"$EGPU_PROC/$pid/comm"
  ln -sfn "$RENDER_NODE" "$EGPU_PROC/$pid/fd/3"
  case $kind in
    idle)
      printf 'drm-memory-vram:\t12 KiB\ndrm-engine-gfx:\t0 ns\ndrm-engine-compute:\t0 ns\n' >"$dest"
      ;;
    active)
      printf 'drm-memory-vram:\t12 KiB\ndrm-engine-gfx:\t0 ns\ndrm-engine-compute:\t1500 ns\n' >"$dest"
      ;;
  esac
}

add_idle_crowd() {
  add_holder 900001 brave idle
  add_holder 900002 beepertexts idle
  add_holder 900003 t3 idle
  add_holder 900004 t3code idle
  add_holder 900005 grok-bot idle
}

write_env() {
  local file=$1
  cat >"$file" <<EOF
export EGPU_PROC=$EGPU_PROC EGPU_SYS=$EGPU_SYS EGPU_DEV=$EGPU_DEV
export XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR
export EGPU_KILL_LOG=$EGPU_KILL_LOG EGPU_HELPER_LOG=$EGPU_HELPER_LOG
export EGPU_NOTIFY_LOG=$EGPU_NOTIFY_LOG EGPU_BOLT_LOG=$EGPU_BOLT_LOG
export EGPU_UDEV_LOG=$EGPU_UDEV_LOG
export EGPU_WAIT_SECS=${EGPU_WAIT_SECS} EGPU_WAIT_INTERVAL=${EGPU_WAIT_INTERVAL}
export EGPU_AUTH_SETTLE=${EGPU_AUTH_SETTLE}
export EGPU_CLOSE_POLLS=${EGPU_CLOSE_POLLS} EGPU_CLOSE_SLEEP=${EGPU_CLOSE_SLEEP}
export EGPU_SEAT=${EGPU_SEAT}
export EGPU_ON_RESCAN=${EGPU_ON_RESCAN:-}
export PATH=$STUB:\$PATH
EOF
}

run_session() {
  local session=$1 script=$2 title=$3
  tmux -L "$sock" -f "$conf" new-session -d -s "$session" -x 108 -y 36 \
    "bash --noprofile --norc $script"
  open_term "$title" "$session"
}

finish_session() {
  local session=$1
  tmux -L "$sock" kill-session -t "$session" >/dev/null 2>&1 || true
  if [[ -n ${term_pid:-} ]]; then
    kill "$term_pid" >/dev/null 2>&1 || true
    wait "$term_pid" >/dev/null 2>&1 || true
    term_pid=
  fi
  sleep 0.3
}

# --- mixed eject -----------------------------------------------------------
new_fix
add_gpu
add_idle_crowd
add_holder 900010 mpv active
write_env "$FIX/env.sh"
cat >"$FIX/mixed.sh" <<EOF
#!/bin/bash
set -uo pipefail
source "$FIX/env.sh"
"$EGPU" eject
echo
if [[ -s \$EGPU_KILL_LOG ]]; then
  echo "Signals sent:"
  cat "\$EGPU_KILL_LOG"
else
  echo "Signals sent: none (idle holders were not closed)"
fi
sleep 60
EOF
chmod +x "$FIX/mixed.sh"
run_session mixed "$FIX/mixed.sh" "egpu eject mixed"
wait_pane mixed "Choice [q]:"
shot "egpu eject mixed" "$out/eject-mixed-before.png"
tmux -L "$sock" send-keys -t mixed i C-m
wait_pane mixed "beepertexts"
tmux -L "$sock" send-keys -t mixed e C-m
wait_pane mixed "Signals sent: none"
sleep 0.4
shot "egpu eject mixed" "$out/eject-mixed-after.png"
finish_session mixed

# --- all idle --------------------------------------------------------------
new_fix
add_gpu
add_idle_crowd
write_env "$FIX/env.sh"
cat >"$FIX/idle.sh" <<EOF
#!/bin/bash
set -uo pipefail
source "$FIX/env.sh"
"$EGPU" holders
echo
echo "These idle holders used to force the in-use prompt."
echo "Press enter to eject."
read -r
"$EGPU" eject
echo
if [[ -s \$EGPU_KILL_LOG ]]; then
  echo "Signals sent:"
  cat "\$EGPU_KILL_LOG"
else
  echo "Signals sent: none"
fi
sleep 60
EOF
chmod +x "$FIX/idle.sh"
run_session idle "$FIX/idle.sh" "egpu eject idle"
wait_pane idle "Press enter to eject."
shot "egpu eject idle" "$out/eject-idle-before.png"
tmux -L "$sock" send-keys -t idle C-m
wait_pane idle "Signals sent: none"
sleep 0.4
shot "egpu eject idle" "$out/eject-idle-after.png"
finish_session idle

# --- reattach --------------------------------------------------------------
new_fix
tb=$EGPU_SYS/bus/thunderbolt/devices/0-1
mkdir -p "$tb"
printf '%s\n' "TREBLEET eGPU" >"$tb/device_name"
printf '%s\n' 0 >"$tb/authorized"
printf '%s\n' "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" >"$tb/unique_id"
printf '%s\n' "$tb" >"$XDG_RUNTIME_DIR/egpu-ejected"
cat >"$FIX/on-rescan.sh" <<EOF
#!/bin/bash
# Appear after reattach has printed "Waiting", so that line stays on screen.
nohup bash -c '
  sleep 2
  pci=$EGPU_SYS/devices/pci0000:00/0000:00:01.0/0000:07:00.0
  mkdir -p "\$pci" "$EGPU_SYS/class/drm/card0" "$EGPU_DEV/dri/by-path"
  printf "%s\n" removable >"\$pci/removable"
  printf "%s\n" 0x030000 >"\$pci/class"
  printf "%s\n" 0x1002 >"\$pci/vendor"
  printf "%s\n" 0x73ff >"\$pci/device"
  ln -sfn "../../../devices/pci0000:00/0000:00:01.0/0000:07:00.0" "$EGPU_SYS/class/drm/card0/device"
  : >"$EGPU_DEV/dri/card0"
  : >"$EGPU_DEV/dri/renderD129"
  ln -sfn ../renderD129 "$EGPU_DEV/dri/by-path/pci-0000:07:00.0-render"
' >/dev/null 2>&1 &
EOF
chmod +x "$FIX/on-rescan.sh"
export EGPU_ON_RESCAN=$FIX/on-rescan.sh
write_env "$FIX/env.sh"
cat >"$FIX/reattach.sh" <<EOF
#!/bin/bash
set -uo pipefail
source "$FIX/env.sh"
"$EGPU" reattach
sleep 60
EOF
chmod +x "$FIX/reattach.sh"
run_session reattach "$FIX/reattach.sh" "egpu reattach"
wait_pane reattach "Waiting for the eGPU card and render nodes..."
sleep 0.3
shot "egpu reattach" "$out/reattach-before.png"
wait_pane reattach "is back" 12
sleep 0.4
shot "egpu reattach" "$out/reattach-after.png"
finish_session reattach

echo "screenshots in $out"
ls -l "$out"
