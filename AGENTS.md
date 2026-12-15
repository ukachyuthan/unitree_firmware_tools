# AGENTS.md — unitree_firmware_tools (fork)

Browser dashboard that runs **on the robot** (as root) and is served at `:8080`.
Python, stdlib-only (`http.server`), no external deps so it works offline on the
robot. Upstream: `legion1581/unitree_firmware_tools`.
Fork: `github.com/ukachyuthan/unitree_firmware_tools` (remote `mine`; `origin` = upstream).

Entry: `webapp.py` (served by the `unitree-fwtools-web` systemd service via
`start.sh`). Single-file UI in `assets/web/index.html` (tabs + `showTab()`).
Feature logic in `features/`.

## This fork's changes (branches off `mine`)
- `feat/control-ui-tab` — embeds the `unitree_ui` WebRTC control app as a **Control
  tab** (iframe → `/control-ui/`), plus the glue that makes it actually connect:
  - `webapp.py` `/control-ui/` static serving (`_serve_control_ui`).
  - `webapp.py` **`/robot-api/` reverse proxy** for WebRTC signaling
    (`_robot_api_proxy`): reads `X-Robot-Host`, forwards to the robot's signaling
    server; restricted to ports `{9991, 8081}` and private/loopback hosts.
    Served **pre-auth** (the control UI it backs is pre-auth). Without it, Connect 404s.
  - `webapp.py` root-absolute asset serving (`_maybe_serve_bundled_asset`) so
    `/icons`, `/sprites`, `/libvoxel.wasm`, `/models` resolve from the bundle.
  - `scripts/build-control-ui.sh` — builds `../unitree_ui` and copies `dist/` into
    `assets/web/control-ui/` (git-ignored; not committed).
  - `deploy.sh` — push this repo to the robot over SSH + restart the service. Has a
    **tar-over-ssh fallback** because the robot's OS has no `rsync` (and no internet
    to install it). Add/update only, never `--delete`. Default is a dry run; `--run`
    to apply, `--restart-only` to just bounce the service.
- `feat/wifi-auto-sta-ap` — Auto-WiFi arbiter: `assets/supervisor/unitree-wifi-arbiter.{sh,service}`
  + `features/wifi_arbiter.py`, with an "Auto WiFi" panel in the Network tab. STA-
  preferred, AP fallback with a **fixed** AP password (config in
  `/unitree/etc/wifi/arbiter.conf`, 0600). Runs as its own systemd service.
- `deploy/live` — **local** integration branch = `feat/control-ui-tab` merged with
  `feat/wifi-auto-sta-ap`. Deploy from here to get everything on the robot.

## The robot (facts discovered on this unit — a Go2 Air, rooted, 2nd-dev unlocked)
- Install path on the robot: **`/root/unitree_dev/uniretee_firmware_tools`** (note the
  typo in the dir name — it's real). Pass it as `ROBOT_DIR` to `deploy.sh`.
- Services (systemd): `unitree-fwtools-web`, `unitree-guardian`, and (ours)
  `unitree-wifi-arbiter`. All auto-start at boot.
- WebRTC bridge: `/unitree/module/webrtc_bridge/src/webrtc_dds_bridge/xfkTon` on
  **:9991** (the UnLeash jailbreak bridge). `con_notify` returns HTTP 200 locally.
- AES key: **`/unitree/etc/key/aes_key.bin`** (16 bytes; `xxd -p` → 32 hex). This is
  the `data2=3` WebRTC key the control UI needs.
- WiFi: `wlan1` = AP (`Go2_18632_...`, `192.168.12.1`), `wlan0` = STA. Same physical
  radio (`phy0`) but AP + STA run **concurrently** — joining home WiFi does NOT drop
  the AP, so no lockout. `wpa_connect.sh`/`ap_connect.sh` live under
  `/unitree/module/network_manager/upper_bluetooth/`.
- No `rsync`, no internet on the robot's own network; `tar`+`gzip` present.

## Deploy (from a laptop, robot reachable)
```
cd unitree_firmware_tools && git checkout deploy/live
bash scripts/build-control-ui.sh                 # if the control UI changed
ROBOT=root@<robot-ip> ROBOT_DIR=/root/unitree_dev/uniretee_firmware_tools ./deploy.sh        # dry run
ROBOT=root@<robot-ip> ROBOT_DIR=/root/unitree_dev/uniretee_firmware_tools ./deploy.sh --run  # apply
```
SSH key auth (`ssh-copy-id root@<robot>`) is set up, so no password is needed.
Deploying restarts only the web service; an **active WebRTC session survives** a
restart (it's browser↔bridge, not via :8080).

## Validate before committing
- `python3 -m py_compile webapp.py features/*.py`
- `bash -n deploy.sh assets/supervisor/*.sh`
