#!/bin/sh
# unitree-posture — "stay down on power-on" + front-LED status indicator
# (installed by unitree_firmware_tools, modelled on unitree-guardian).
#
# Two jobs, both running as an independent systemd service so they work even if
# the robot stack is unhealthy:
#
#   1. NO STANDING ON BOOT. The motion controller (mcf) stands the robot the
#      moment it starts. Unless the "allow motion" flag exists, this service
#      watches for mcf coming up and *gently* puts the robot back down —
#      StandDown (crouch) first, then `mscli stopservice mcf` (which also clears
#      mcf's enable flag, so master_service won't relaunch it). Result: the robot
#      stays crouched/lying as placed. It never edits master_service's own config
#      files (those trip master's integrity gate — see the guardian).
#
#   2. FRONT-LED STATUS. red = still coming up / not ready, green = ready for a
#      connection. Once a motion mode is engaged (app connected / driving), the
#      robot's own vui_service FSM owns the face LED (it shows green and
#      continuously re-asserts it), so this service stops writing the LED then
#      rather than flicker-fighting the firmware.
#
# The app, when you connect to drive, does:  touch $ALLOW_FLAG; mscli startservice mcf
# and on disconnect:  rm $ALLOW_FLAG; mscli stopservice mcf
set -u

ALLOW_FLAG=${POSTURE_ALLOW_FLAG:-/run/unitree_allow_mcf}  # /run = tmpfs, cleared every boot
POLICY_FLAG=${POSTURE_POLICY_FLAG:-/run/go2-policy-owns}  # set by go2-policy.service from takeover to give-back
DDS=${POSTURE_DDS_HELPER:-/usr/local/sbin/unitree-dds.py}
PY=${POSTURE_PY:-/usr/bin/python3}
MSCLI=${POSTURE_MSCLI:-/unitree/sbin/mscli}
TSCLI=${POSTURE_TSCLI:-/unitree/sbin/tscli}
LOG=/var/log/unitree-posture.log

POLL=${POSTURE_POLL:-2}              # steady-state loop period (s)
BOOT_FAST=${POSTURE_BOOT_FAST:-1}    # loop period during the boot window (s) — catch mcf early
BOOT_WINDOW=${POSTURE_BOOT_WINDOW:-90}
LED_REASSERT=${POSTURE_LED_REASSERT:-6}      # re-send the current colour at least this often (s)
SILENT_REASSERT=${POSTURE_SILENT_REASSERT:-30}  # re-check motion_switcher silent this often (s)
SPORT_STANDDOWN=1005

log() { echo "$(date '+%F %T') $*" >>"$LOG" 2>/dev/null; }
led() { [ -f "$DDS" ] && "$PY" "$DDS" led "$1" >/dev/null 2>&1; }
sport() { [ -f "$DDS" ] && "$PY" "$DDS" sport "$1" >/dev/null 2>&1; }

mcf_running() { "$MSCLI" getservice mcf 2>/dev/null | grep -q "status:0"; }

# Primary no-stand mechanism: keep motion_switcher "silent" so it never auto-selects
# the default motion mode (mcf) at boot -> the robot stays lying/crouched, zero standing.
# This is Unitree's own supported setting (persists to /unitree/etc/motion_switcher/silent);
# we re-assert it in case an OTA clears the file. tscli may fail very early in boot before
# motion_switcher is up — harmless, the persisted file still holds, and we retry.
ensure_silent() {
    s=$("$TSCLI" getsilent 2>/dev/null | grep -oE "silent:[01]" | cut -d: -f2)
    if [ "$s" = "0" ]; then
        "$TSCLI" setsilent 1 >/dev/null 2>&1 && log "re-asserted motion_switcher silent=1"
    fi
}

# Gently put the robot down, then stop the motion controller so it stays down.
settle_down() {
    log "mcf up without allow-flag -> crouch + stop (stay down)"
    sport "$SPORT_STANDDOWN"     # ask mcf to crouch while it can still execute
    sleep 2
    "$MSCLI" stopservice mcf >/dev/null 2>&1
    sleep 1
    mcf_running && { "$MSCLI" stopservice mcf >/dev/null 2>&1; }  # once more if needed
}

# "ready" = reachable for a control connection: wifi link (STA) or AP up, and the
# webrtc bridge process alive.
ready() {
    { [ "$(cat /sys/class/net/wlan0/carrier 2>/dev/null)" = "1" ] \
        || pgrep -x hostapd >/dev/null 2>&1; } || return 1
    pgrep -f webrtc_bridge >/dev/null 2>&1 || return 1
    return 0
}

log "posture start (boot_window=${BOOT_WINDOW}s)"
led red
last_led=red
last_led_t=0
last_silent_t=-9999

while :; do
    up=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
    now="$up"

    if [ -e "$ALLOW_FLAG" ]; then
        # App is connected / driving. Do NOT touch mcf, and do NOT drive the LED:
        # while a motion mode is engaged, vui_service's own FSM lights the face
        # (green = active) and continuously re-asserts it, so any colour we send
        # just flickers. We let the firmware own the LED here (user's choice:
        # red->green indicator only). want="" means "leave the LED alone".
        want=""
    else
        # Keep the robot down. Primary mechanism: motion_switcher silent (re-assert
        # periodically in case an OTA cleared it). Backup: if mcf ever comes up on
        # its own, gently crouch + stop it.
        if [ $((now - last_silent_t)) -ge "$SILENT_REASSERT" ]; then
            ensure_silent; last_silent_t="$now"
        fi
        if mcf_running; then
            settle_down
        fi
        # our walking policy drives the robot with mcf off: the colour picked in the app stays
        if [ -e "$POLICY_FLAG" ]; then want=""
        elif ready; then want=green; else want=red; fi
    fi

    # drive the LED: immediately on change, otherwise re-assert periodically.
    # Skip entirely when want="" (firmware owns the LED).
    if [ -n "$want" ]; then
        if [ "$want" != "$last_led" ]; then
            led "$want"; last_led="$want"; last_led_t="$now"; log "led -> $want"
        elif [ $((now - last_led_t)) -ge "$LED_REASSERT" ]; then
            led "$want"; last_led_t="$now"
        fi
    else
        last_led=""   # so the next real colour is re-sent on change
    fi

    if [ "$up" -lt "$BOOT_WINDOW" ] && [ ! -e "$ALLOW_FLAG" ]; then
        sleep "$BOOT_FAST"
    else
        sleep "$POLL"
    fi
done
