# lucky.egpu: eGPU bar widget, SUPER+SPACE submenu, safe eject

Built 2026-11-18 for philosophia (Framework 13 AMD + TREBLEET TB3 eGPU, RX 6600 XT).

## Pieces
- `BarWidget.qml`: bar icon, shown only while an eGPU is attached or ejected-but-plugged.
  Left click: eject (or reattach). Right click: opens the eGPU submenu. Red/active means
  Hyprland still drives the eGPU, so eject is refused.
- `bin/egpu` (symlinked to `~/.local/bin/egpu`): `status [--json|--notify]`, `run <cmd>`,
  `run-picker`, `holders`, `eject [--dry-run] [--yes|--close-apps]`, `reattach`.
- `extras/egpu-replug-offer` + `extras/73-egpu-replug-offer.rules`: after a Thunderbolt
  peripheral that looks like an eGPU is plugged in, send a notification whose Reattach
  action runs `egpu reattach`. The hook does not rescan on its own.
- `extras/omarchy-menu.jsonc`: the "eGPU" submenu (Eject / Reattach / Status / Run app on eGPU),
  merged between `lucky.egpu-menu-start/end` markers into
  `~/.config/omarchy/extensions/omarchy-menu.jsonc`.
- `extras/egpu-pci-ctl` -> `/usr/local/libexec/egpu-pci-ctl` (root helper: status/remove/rescan,
  no device arguments) + `extras/sudoers-egpu-eject` -> `/etc/sudoers.d/egpu-eject`.
- `extras/72-egpu-offload-only.rules`: sets `ID_SEAT=seat-egpu` and drops `master-of-seat` on the
  eGPU's DRM card, so Aquamarine/logind never give it to Hyprland. Staged in
  `/usr/local/share/egpu/` and copied into `/etc/udev/rules.d/` at the next boot by
  `egpu-offload-only-activate.service` (applying it live would yank the GPU from the running session).

## How eject works
Refuses if Hyprland holds the eGPU's card node. Otherwise it reads each holder's
`/proc/<pid>/fdinfo/<fd>`. A holder is active when any `drm-engine-*` time is greater
than 0, or when its VRAM is more than 1 MiB. The VRAM key is `drm-memory-vram` on older
amdgpu, and `drm-resident-vram` (real usage) or `drm-total-vram` on newer kernels.
Resident wins when both are present, so a client with a large virtual mapping and 12 KiB
resident stays idle. fdinfo that cannot be read counts as active.

The prompt offers to close active holders only. Idle holders are a count (their names are
in `egpu holders`, and the terminal prompt shows them if you ask). They are never
signalled: unplugging fails their next ioctl, and Chromium respawns its GPU process. If
every holder is idle, eject continues without the in-use prompt.

Eject then removes the eGPU's external PCIe subtree (the enclosure's upstream port, e.g.
0000:01:00.0) and notifies "Safe to unplug".

## How reattach works
Authorizes any Thunderbolt device that is still unauthorized (`boltctl authorize`), rescans
PCI, and waits until the eGPU's DRM card and render node both exist. It then checks
`ID_SEAT=seat-egpu` on the card and warns if the offload-only rule did not apply, because
Hyprland would otherwise be able to grab the GPU. Success is printed and sent as a desktop
notification, the same way eject reports "Safe to unplug".

Plugging the enclosure back in runs the replug offer from udev. That notification has a
Reattach action and does not rescan unless you choose it. The eGPU submenu's Reattach
entry is available whenever the GPU is not already attached.

## Install / update / remove
`extras/install.sh` (add), `extras/install.sh --status`, `extras/install.sh --remove` (then reboot to give
the eGPU back to Hyprland).

On an installed Omarchy system, update the git checkout and reload the shell with:

```
omarchy plugin update lucky.egpu --yes
```

`~/.local/bin/egpu` is a symlink into that checkout, so the CLI updates with it. The root
helper, sudoers rule, udev rules, and replug offer live outside the checkout. Refresh them
afterwards with:

```
~/.config/omarchy/plugins/lucky.egpu/extras/install.sh
```
