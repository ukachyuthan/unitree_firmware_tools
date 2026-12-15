#!/usr/bin/env bash
#
# deploy.sh — push this developed repo from your PC to a Unitree robot and
#             restart the dashboard service.
#
# This repo is meant to run ON the robot's onboard computer (served on :8080 by
# webapp.py, installed as the `unitree-fwtools-web` systemd service by start.sh).
# You develop here on your PC, then rsync the whole tree to the robot over SSH
# and restart the web UI so the new code runs.
#
# Quick start:
#   ./deploy.sh                                  # DRY RUN (default) — changes nothing
#   ROBOT=root@192.168.123.161 ./deploy.sh --run # really copy + restart
#   ROBOT=root@192.168.12.1   ./deploy.sh --run  # robot's own WiFi AP address
#   ./deploy.sh --restart-only                   # just restart, no copy
#
# Config (env vars, all optional — defaults shown):
#   ROBOT      SSH target               (default: root@192.168.123.161)
#   ROBOT_DIR  install path on robot    (default: /unitree/dev/unitree_firmware_tools)
#   ROBOT_PASS root SSH password        (default: unset -> use SSH key / interactive prompt)
#   SERVICE    systemd unit name        (default: unitree-fwtools-web)
#   SSH_PORT   SSH port                 (default: unset -> 22)
#
# The password is NEVER written into this script. If you must use password auth,
# set ROBOT_PASS in your environment (e.g. `ROBOT_PASS=unleash ./deploy.sh --run`);
# we hand it to sshpass via the SSHPASS env var only, and only if sshpass exists.
# Prefer SSH key auth (ssh-copy-id root@<robot>) so no password is needed at all.

set -euo pipefail

# ---------------------------------------------------------------------------
# Config & defaults
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ROBOT="${ROBOT:-root@192.168.123.161}"
ROBOT_DIR="${ROBOT_DIR:-/unitree/dev/unitree_firmware_tools}"
ROBOT_PASS="${ROBOT_PASS:-}"
SERVICE="${SERVICE:-unitree-fwtools-web}"
SSH_PORT="${SSH_PORT:-}"

MODE="dry"   # dry | run | restart-only

# ---------------------------------------------------------------------------
# Pretty output
# ---------------------------------------------------------------------------
if [ -t 1 ]; then
  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'
  C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_BLU=$'\033[36m'
else
  C_RESET=""; C_BOLD=""; C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""
fi
info()  { printf '%s[deploy]%s %s\n'      "$C_BLU" "$C_RESET" "$*"; }
ok()    { printf '%s[deploy]%s %s\n'      "$C_GRN" "$C_RESET" "$*"; }
warn()  { printf '%s[deploy]%s %s\n'      "$C_YEL" "$C_RESET" "$*" >&2; }
err()   { printf '%s[deploy] ERROR:%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
hr()    { printf '%s--------------------------------------------------------------%s\n' "$C_BOLD" "$C_RESET"; }

# ---------------------------------------------------------------------------
# Usage
# ---------------------------------------------------------------------------
usage() {
  cat <<USAGE
${C_BOLD}deploy.sh${C_RESET} — push this repo to a Unitree robot and restart the dashboard.

${C_BOLD}USAGE${C_RESET}
  ./deploy.sh [MODE]

${C_BOLD}MODES${C_RESET}
  (none)           DRY RUN (default). Shows exactly what rsync WOULD copy and the
                   restart commands that WOULD run. Changes NOTHING on the robot.
  --run            Really rsync the repo to the robot, then restart the service.
  --restart-only   Skip the copy; just restart the dashboard service on the robot.
  -h, --help       Show this help.

${C_BOLD}CONFIG (env vars)${C_RESET}
  ROBOT=$ROBOT
  ROBOT_DIR=$ROBOT_DIR
  ROBOT_PASS=${ROBOT_PASS:+<set>}${ROBOT_PASS:-<unset — SSH key / prompt>}
  SERVICE=$SERVICE
  SSH_PORT=${SSH_PORT:-22}

${C_BOLD}EXAMPLES${C_RESET}
  ./deploy.sh                                   # safe dry run
  ROBOT=root@192.168.123.161 ./deploy.sh --run  # wired/internal interface
  ROBOT=root@192.168.12.1   ./deploy.sh --run   # robot's own WiFi AP (Go2 Air)
  ROBOT_PASS=unleash ./deploy.sh --run          # password auth (needs sshpass)
  ./deploy.sh --restart-only

The root password is read from \$ROBOT_PASS and is never stored in this script.
USAGE
}

# ---------------------------------------------------------------------------
# Arg parsing
# ---------------------------------------------------------------------------
while [ $# -gt 0 ]; do
  case "$1" in
    --run)          MODE="run" ;;
    --restart-only) MODE="restart-only" ;;
    -h|--help)      usage; exit 0 ;;
    *) err "unknown argument: $1"; echo; usage; exit 2 ;;
  esac
  shift
done

HOST="${ROBOT#*@}"   # strip user@ to get the bare host/IP

# ---------------------------------------------------------------------------
# SSH / sshpass plumbing
#
# Auth order of preference:
#   1. SSH key auth (nothing extra needed — just works if your key is installed).
#   2. Password via sshpass, ONLY if ROBOT_PASS is set AND sshpass is installed.
#      The password is passed through the SSHPASS env var, never on the cmdline.
#   3. Interactive prompt (ssh asks you), if neither of the above applies.
# ---------------------------------------------------------------------------
SSH_OPTS=(-o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new)
[ -n "$SSH_PORT" ] && SSH_OPTS+=(-p "$SSH_PORT")

USE_SSHPASS=0
if [ -n "$ROBOT_PASS" ]; then
  if command -v sshpass >/dev/null 2>&1; then
    USE_SSHPASS=1
    export SSHPASS="$ROBOT_PASS"   # sshpass -e reads the password from here
  else
    warn "ROBOT_PASS is set but 'sshpass' is not installed."
    warn "Falling back to SSH key auth / interactive prompt."
    warn "Install sshpass (e.g. 'sudo apt install sshpass') or use ssh-copy-id for key auth."
  fi
fi

# Run a command on the robot. Extra args are passed to ssh as the remote command.
ssh_exec() {
  if [ "$USE_SSHPASS" -eq 1 ]; then
    sshpass -e ssh "${SSH_OPTS[@]}" "$ROBOT" "$@"
  else
    ssh "${SSH_OPTS[@]}" "$ROBOT" "$@"
  fi
}

# Pipe a script to `bash -s` on the robot.
ssh_exec_script() {
  local script="$1"
  if [ "$USE_SSHPASS" -eq 1 ]; then
    printf '%s' "$script" | sshpass -e ssh "${SSH_OPTS[@]}" "$ROBOT" bash -s
  else
    printf '%s' "$script" | ssh "${SSH_OPTS[@]}" "$ROBOT" bash -s
  fi
}

# rsync's remote-shell string (so it uses the same ssh options / port).
rsh_string() {
  local s="ssh"
  local o
  for o in "${SSH_OPTS[@]}"; do s="$s $o"; done
  printf '%s' "$s"
}

# ---------------------------------------------------------------------------
# What to copy / what to skip
#
# We copy the WHOLE repo tree and only exclude VCS metadata, build caches and
# local-only cruft. The freshly-built UI under assets/web/control-ui/ is NOT
# excluded, so it is always included.
#
# We deliberately DO NOT pass --delete. The robot side may hold backups, staged
# partition images, logs and runtime state that do not exist in this repo; a
# mirror-delete would wipe them. We only add/update files. If you ever truly
# want an exact mirror, add --delete yourself after checking what is on the robot.
# ---------------------------------------------------------------------------
RSYNC_EXCLUDES=(
  --exclude='.git/'
  --exclude='.gitignore'
  --exclude='node_modules/'
  --exclude='__pycache__/'
  --exclude='*.pyc'
  --exclude='*.pyo'
  --exclude='log/'          # runtime logs (local or robot-side)
  --exclude='*.swp'         # editor junk
  --exclude='.DS_Store'
  --exclude='.venv/'
  --exclude='venv/'
  --exclude='ideas.txt'     # local-only notes (see .gitignore)
  --exclude='re.txt'        # local-only notes (see .gitignore)
  --exclude='deploy.sh'     # this script itself stays on the PC
  --exclude='docs/DEPLOY.md'
)

# The same exclusions, as tar patterns (no trailing slashes; tar's exclude
# patterns are unanchored so a bare name matches it anywhere in the tree).
# Used by the tar-over-ssh fallback when the robot has no rsync.
TAR_EXCLUDES=(
  '.git'
  '.gitignore'
  'node_modules'
  '__pycache__'
  '*.pyc'
  '*.pyo'
  'log'
  '*.swp'
  '.DS_Store'
  '.venv'
  'venv'
  'ideas.txt'
  're.txt'
  'deploy.sh'
  'docs/DEPLOY.md'
)

SRC="$SCRIPT_DIR/"
DEST="$ROBOT:$ROBOT_DIR/"

# ---------------------------------------------------------------------------
# Remote restart script
#
# We can't inspect the robot from here, so we detect at runtime and degrade
# gracefully:
#   1. If systemd is present AND the unit exists -> `systemctl restart <unit>`.
#      This is the normal path: start.sh installs the `unitree-fwtools-web`
#      service, and its unit uses KillMode=process so only the web server is
#      bounced (Wi-Fi / DDS / UI-started services survive).
#   2. Otherwise fall back to start.sh: kill any stray webapp.py started outside
#      systemd, then relaunch via `nohup ./start.sh` (which itself (re)installs
#      and starts the service when systemd is available).
# ---------------------------------------------------------------------------
build_remote_restart() {
  cat <<EOF
set -u
DIR='$ROBOT_DIR'
SVC='$SERVICE'
echo "[robot] restart: begin"
restarted=0
if command -v systemctl >/dev/null 2>&1; then
  if systemctl list-unit-files 2>/dev/null | grep -q "^\${SVC}\.service" \
     || systemctl status "\$SVC" >/dev/null 2>&1; then
    echo "[robot] systemctl restart \$SVC"
    if systemctl restart "\$SVC"; then
      restarted=1
      systemctl --no-pager --lines=0 status "\$SVC" 2>/dev/null | head -n 3 || true
    fi
  else
    echo "[robot] systemd present but unit '\$SVC' not installed yet; using start.sh"
  fi
else
  echo "[robot] no systemd found; using start.sh"
fi
if [ "\$restarted" -ne 1 ]; then
  if [ ! -d "\$DIR" ]; then
    echo "[robot] ERROR: install dir \$DIR does not exist" >&2
    exit 1
  fi
  echo "[robot] stopping any webapp.py started outside systemd"
  pkill -f 'python3 .*webapp.py' 2>/dev/null || true
  sleep 1
  cd "\$DIR" || exit 1
  if [ ! -x ./start.sh ]; then chmod +x ./start.sh 2>/dev/null || true; fi
  echo "[robot] launching ./start.sh (log: /tmp/unitree-fwtools-web.boot.log)"
  nohup ./start.sh >/tmp/unitree-fwtools-web.boot.log 2>&1 &
  sleep 2
fi
echo "[robot] restart: done"
EOF
}

# ---------------------------------------------------------------------------
# Reachability guard (used before any real action)
# ---------------------------------------------------------------------------
require_reachable() {
  info "Checking the robot is reachable at ${C_BOLD}${HOST}${C_RESET} ..."
  # A quick ping is informational only — many robots firewall ICMP, so a failed
  # ping is just a warning. The SSH probe below is authoritative.
  if ping -c 1 -W 3 "$HOST" >/dev/null 2>&1; then
    info "ping OK"
  else
    warn "ping did not answer (may be firewalled); trying SSH anyway"
  fi
  if ssh_exec true >/dev/null 2>&1; then
    ok "SSH to $ROBOT OK"
  else
    err "Cannot SSH to $ROBOT (ConnectTimeout reached or auth failed)."
    err "Fix: check ROBOT=<user@ip>, that the robot is powered and on the network,"
    err "and that your SSH key is installed or ROBOT_PASS is set (with sshpass)."
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------
preflight_warning() {
  hr
  warn "Heads up: restarting the dashboard briefly stops the web UI on the robot."
  warn "Low-level control / motor state is YOUR responsibility — make sure the"
  warn "robot is in a safe state (laid down / on its hoist) before you proceed."
  hr
}

check_control_ui() {
  if [ -d "${SCRIPT_DIR}/assets/web/control-ui" ]; then
    ok "Found assets/web/control-ui/ — it will be included in the copy."
  else
    warn "assets/web/control-ui/ is MISSING locally. If the built UI is supposed"
    warn "to be there, build it before deploying or it will not reach the robot."
  fi
}

# ---------------------------------------------------------------------------
# Transport selection
#
# rsync is preferred (incremental, shows a diff), but the robot's onboard OS
# often ships without it and has no internet to apt-install it. So we detect
# whether BOTH ends have rsync; if the robot does not, we fall back to a
# tar-over-ssh stream, which only needs tar+gzip (universally present) and has
# the same "add/update, never delete" semantics as our no-delete rsync.
# ---------------------------------------------------------------------------
REMOTE_RSYNC=""   # cache: "" unknown, "yes", "no"
remote_has_rsync() {
  if [ -z "$REMOTE_RSYNC" ]; then
    if ssh_exec 'command -v rsync >/dev/null 2>&1'; then
      REMOTE_RSYNC="yes"
    else
      REMOTE_RSYNC="no"
    fi
  fi
  [ "$REMOTE_RSYNC" = "yes" ]
}

use_rsync() {
  command -v rsync >/dev/null 2>&1 && remote_has_rsync
}

do_rsync() {
  local dry="$1"   # "yes" or "no"
  local -a cmd=(rsync -avz --human-readable "${RSYNC_EXCLUDES[@]}" -e "$(rsh_string)")
  if [ "$dry" = "yes" ]; then
    cmd+=(--dry-run --itemize-changes)
  fi
  cmd+=("$SRC" "$DEST")

  info "rsync command:"
  if [ "$USE_SSHPASS" -eq 1 ]; then
    printf '    sshpass -e %s\n' "${cmd[*]}"
    sshpass -e "${cmd[@]}"
  else
    printf '    %s\n' "${cmd[*]}"
    "${cmd[@]}"
  fi
}

do_tar() {
  local dry="$1"   # "yes" or "no"
  local -a tarex=()
  local p
  for p in "${TAR_EXCLUDES[@]}"; do tarex+=(--exclude="$p"); done

  if [ "$dry" = "yes" ]; then
    info "tar preview — files that WOULD be sent (full list, not a diff):"
    tar -C "$SRC" "${tarex[@]}" -cf /dev/null -v . 2>&1 | sed 's,^\./,    ,' | head -n 300
    return 0
  fi

  info "tar-over-ssh:"
  printf '    tar -C %s [excludes] -czf - . | ssh %s "tar -C %s -xzf -"\n' "$SRC" "$ROBOT" "$ROBOT_DIR"
  ssh_exec "mkdir -p '$ROBOT_DIR'"
  if [ "$USE_SSHPASS" -eq 1 ]; then
    tar -C "$SRC" "${tarex[@]}" -czf - . \
      | sshpass -e ssh "${SSH_OPTS[@]}" "$ROBOT" "tar -C '$ROBOT_DIR' -xzf -"
  else
    tar -C "$SRC" "${tarex[@]}" -czf - . \
      | ssh "${SSH_OPTS[@]}" "$ROBOT" "tar -C '$ROBOT_DIR' -xzf -"
  fi
}

# Copy the repo to the robot using whichever transport is available.
do_copy() {
  local dry="$1"
  if use_rsync; then
    info "transport: rsync (both ends have it)"
    do_rsync "$dry"
  else
    if command -v rsync >/dev/null 2>&1 && [ "$REMOTE_RSYNC" = "no" ]; then
      warn "robot has no rsync — using tar-over-ssh fallback."
    fi
    do_tar "$dry"
  fi
}

print_summary() {
  hr
  info "${C_BOLD}Deploy plan${C_RESET}"
  info "  mode        : $MODE"
  info "  robot       : $ROBOT"
  info "  install dir : $ROBOT_DIR"
  info "  service     : $SERVICE"
  info "  ssh port    : ${SSH_PORT:-22}"
  info "  auth        : $([ "$USE_SSHPASS" -eq 1 ] && echo 'password via sshpass' || echo 'SSH key / interactive')"
  info "  source      : $SRC"
  info "  delete?     : NO (--delete is intentionally not used)"
  hr
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
print_summary

case "$MODE" in
  dry)
    warn "${C_BOLD}DRY RUN — nothing on the robot will be changed.${C_RESET}"
    warn "Re-run with ${C_BOLD}--run${C_RESET} to actually deploy."
    echo
    check_control_ui
    info "copy preview (no changes are made):"
    echo
    # Show what WOULD be copied. rsync talks to the robot to compute a diff; the
    # tar fallback just lists local files. Either way nothing is written.
    if ! do_copy yes; then
      warn "copy preview could not reach $ROBOT (expected if the robot is offline)."
    fi
    echo
    info "Restart commands that WOULD run on the robot (--run):"
    echo "----- begin remote restart script -----"
    build_remote_restart
    echo "----- end remote restart script -----"
    echo
    ok "Dry run complete. No changes were made."
    ;;

  run)
    preflight_warning
    check_control_ui
    require_reachable
    echo
    info "Copying repo to $DEST ..."
    do_copy no
    ok "Copy complete."
    echo
    info "Restarting the dashboard on the robot ..."
    ssh_exec_script "$(build_remote_restart)"
    echo
    ok "${C_BOLD}Deploy finished.${C_RESET} Open http://${HOST}:8080/ to check the dashboard."
    ;;

  restart-only)
    preflight_warning
    require_reachable
    echo
    info "Restarting the dashboard on the robot (no copy) ..."
    ssh_exec_script "$(build_remote_restart)"
    echo
    ok "${C_BOLD}Restart finished.${C_RESET} Open http://${HOST}:8080/ to check the dashboard."
    ;;
esac
