#!/bin/sh
# unitree-wifi-arbiter — STA-preferred WiFi with AP fallback (unitree_firmware_tools).
#
# Runs as an independent systemd service alongside unitree-guardian. Every cycle it:
#   1. scans wlan0 for your home SSID,
#   2. home network in range  -> ensure STA (join it; verify it got an IP),
#      home network not found  -> ensure AP with your fixed creds,
#   3. writes WIFI_MODE and drives the robot's own ap_connect.sh / wpa_connect.sh,
#      so the guardian's "keep last-known-good alive" stays in sync with us.
#
# It is deliberately conservative: it only switches after the desired mode has been
# stable for several cycles (hysteresis), so it never flaps and rarely disturbs an
# active session. AP is the guaranteed fallback, so you can never be locked out.
#
# Config: /unitree/etc/wifi/arbiter.conf (written by the dashboard; may hold
# passwords, so it is mode 0600). Touch /unitree/etc/wifi/arbiter.hold to pause
# switching (e.g. while driving); remove it to resume.
set -u

CONF=/unitree/etc/wifi/arbiter.conf
HOLD=/unitree/etc/wifi/arbiter.hold
WIFI_MODE_FILE=/unitree/etc/wifi/WIFI_MODE
LOG=/var/log/unitree-wifi-arbiter.log
IFACE=wlan0

log() { echo "$(date '+%F %T') $*" >>"$LOG" 2>/dev/null; }

# Defaults; arbiter.conf overrides these.
ENABLED=1
HOME_SSID=""
HOME_PASS=""
AP_SSID="Go2-Direct"
AP_PASS=""
AP_BAND="2.4"
AP_CHAN="0"
POLL=${ARBITER_POLL:-20}            # seconds between cycles
BOOT_GRACE=${ARBITER_BOOT_GRACE:-45}
SWITCH_CONFIRM=${ARBITER_CONFIRM:-3}   # cycles the desired mode must persist before we switch
STA_IP_WAIT=${ARBITER_STA_IP_WAIT:-25} # seconds to wait for a DHCP lease after joining

load_conf() { [ -f "$CONF" ] && . "$CONF" 2>/dev/null || true; }

# network_manager layout: 2.x = <nm>/upper_bluetooth, older = <nm>/<ver>/upper_bluetooth
nm_script() {
    ls /unitree/module/network_manager/upper_bluetooth/"$1" \
       /unitree/module/network_manager/*/upper_bluetooth/"$1" 2>/dev/null | head -1
}
wifi_mode() { head -n1 "$WIFI_MODE_FILE" 2>/dev/null | tr -d '[:space:]'; }

sta_has_ip() {
    [ "$(cat /sys/class/net/$IFACE/carrier 2>/dev/null)" = "1" ] || return 1
    ip -4 addr show "$IFACE" 2>/dev/null | grep -q "inet "
}

# Is HOME_SSID visible on wlan0? Scans even while AP runs on wlan1.
home_in_range() {
    [ -n "$HOME_SSID" ] || return 1
    ip link set "$IFACE" up 2>/dev/null
    if command -v iw >/dev/null 2>&1; then
        iw dev "$IFACE" scan 2>/dev/null | grep -aF "SSID: $HOME_SSID" >/dev/null 2>&1 && return 0
    fi
    # fallback: wpa_cli
    if command -v wpa_cli >/dev/null 2>&1; then
        wpa_cli -i "$IFACE" scan >/dev/null 2>&1
        sleep 3
        wpa_cli -i "$IFACE" scan_results 2>/dev/null | grep -aF "	$HOME_SSID" >/dev/null 2>&1 && return 0
    fi
    return 1
}

apply_sta() {
    wp=$(nm_script wpa_connect/wpa_connect.sh)
    [ -n "$wp" ] || { log "wpa_connect.sh not found; cannot STA"; return 1; }
    log "switching to STA ($HOME_SSID)"
    if [ -n "$HOME_PASS" ]; then
        bash "$wp" -i "$IFACE" -s "$HOME_SSID" -p "$HOME_PASS" >/dev/null 2>&1
    else
        bash "$wp" -i "$IFACE" -s "$HOME_SSID" >/dev/null 2>&1
    fi
    echo STA > "$WIFI_MODE_FILE" 2>/dev/null
    # wait for a lease
    waited=0
    while [ "$waited" -lt "$STA_IP_WAIT" ]; do
        sta_has_ip && { log "STA up with IP $(ip -4 addr show $IFACE | awk '/inet /{print $2}' | head -1)"; return 0; }
        sleep 2; waited=$((waited + 2))
    done
    log "STA joined but no IP after ${STA_IP_WAIT}s"
    return 1
}

apply_ap() {
    ap=$(nm_script ap_connect/ap_connect.sh)
    [ -n "$ap" ] || { log "ap_connect.sh not found; cannot AP"; return 1; }
    [ -n "$AP_PASS" ] || { log "AP_PASS empty; refusing to start an open AP"; return 1; }
    log "switching to AP ($AP_SSID, band $AP_BAND ch $AP_CHAN)"
    sh "$ap" -s "$AP_SSID" -p "$AP_PASS" -b "$AP_BAND" -c "$AP_CHAN" >/dev/null 2>&1
    echo AP > "$WIFI_MODE_FILE" 2>/dev/null
}

desired_streak=0
last_desired=""
log "wifi-arbiter start (poll=${POLL}s grace=${BOOT_GRACE}s confirm=${SWITCH_CONFIRM})"

# let the robot's own boot bring-up settle before we judge anything
sleep "$BOOT_GRACE"

while :; do
    load_conf
    if [ "${ENABLED:-1}" != "1" ] || [ -z "$HOME_SSID" ]; then
        sleep "$POLL"; continue
    fi
    if [ -f "$HOLD" ]; then
        log "hold file present -> not switching"; sleep "$POLL"; continue
    fi

    cur=$(wifi_mode)
    if home_in_range; then desired=STA; else desired=AP; fi

    # already in the desired mode and healthy? just keep steady.
    if [ "$desired" = "STA" ] && [ "$cur" = "STA" ] && sta_has_ip; then
        desired_streak=0; last_desired="$desired"; sleep "$POLL"; continue
    fi
    if [ "$desired" = "AP" ] && [ "$cur" = "AP" ] && pgrep -x hostapd >/dev/null 2>&1; then
        desired_streak=0; last_desired="$desired"; sleep "$POLL"; continue
    fi

    # hysteresis: require the desired mode to persist before switching
    if [ "$desired" = "$last_desired" ]; then
        desired_streak=$((desired_streak + 1))
    else
        desired_streak=1; last_desired="$desired"
    fi

    if [ "$desired_streak" -ge "$SWITCH_CONFIRM" ]; then
        if [ "$desired" = "STA" ]; then
            apply_sta || { log "STA failed -> falling back to AP"; apply_ap; }
        else
            apply_ap
        fi
        desired_streak=0
    else
        log "want $desired (cur=$cur), streak $desired_streak/$SWITCH_CONFIRM — waiting"
    fi
    sleep "$POLL"
done
