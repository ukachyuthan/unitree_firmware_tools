"""
posture.py — install/remove the unitree-posture service.

unitree-posture = an independent systemd service that (a) keeps the robot
crouched/lying on power-on instead of auto-standing (it gently crouches + stops
the motion controller mcf whenever mcf comes up without the "allow motion" flag),
and (b) drives the front-face status LED (red=coming up, green=ready,
blue=connected/driving).

Like the guardian, it never edits master_service's own config files, so it can't
trip master's integrity gate; it only uses mscli + the robot's DDS bus.
"""
import os
import subprocess

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(REPO, "assets", "supervisor")

SCRIPT_SRC = os.path.join(ASSETS, "unitree-posture.sh")
UNIT_SRC = os.path.join(ASSETS, "unitree-posture.service")
HELPER_SRC = os.path.join(ASSETS, "unitree-dds.py")

SCRIPT_DST = "/usr/local/sbin/unitree-posture.sh"
UNIT_DST = "/etc/systemd/system/unitree-posture.service"
HELPER_DST = "/usr/local/sbin/unitree-dds.py"

ALLOW_FLAG = "/run/unitree_allow_mcf"  # /run = tmpfs, cleared every boot (crash-safe)


def _run(cmd):
    return subprocess.run(cmd, shell=True, capture_output=True, text=True)


def is_installed():
    return os.path.isfile(SCRIPT_DST) and os.path.isfile(UNIT_DST) and os.path.isfile(HELPER_DST)


def status():
    if not is_installed():
        return {"installed": False, "enabled": False, "active": False}
    en = _run("systemctl is-enabled unitree-posture 2>/dev/null").stdout.strip()
    ac = _run("systemctl is-active unitree-posture 2>/dev/null").stdout.strip()
    return {"installed": True, "enabled": en == "enabled", "active": ac == "active",
            "enabled_raw": en, "active_raw": ac}


def install(log=print):
    import shutil
    for src in (SCRIPT_SRC, UNIT_SRC, HELPER_SRC):
        if not os.path.isfile(src):
            raise FileNotFoundError(f"posture asset missing from the tool: {src}")
    os.makedirs(os.path.dirname(SCRIPT_DST), exist_ok=True)
    shutil.copyfile(HELPER_SRC, HELPER_DST); os.chmod(HELPER_DST, 0o755)
    shutil.copyfile(SCRIPT_SRC, SCRIPT_DST); os.chmod(SCRIPT_DST, 0o755)
    shutil.copyfile(UNIT_SRC, UNIT_DST); os.chmod(UNIT_DST, 0o644)
    log("  ✓ installed posture script + dds helper + unit")
    for cmd in ("systemctl daemon-reload",
                "systemctl enable unitree-posture",
                "systemctl start unitree-posture"):
        r = _run(cmd)
        if r.returncode != 0 and r.stderr.strip():
            log(f"  ! {cmd}: {r.stderr.strip()}")
    st = status()
    log(f"  posture: enabled={st['enabled']} active={st['active']}")
    return st


def uninstall(log=print):
    _run("systemctl disable --now unitree-posture")
    # leave the robot in a defined, drivable state: allow motion again so the next
    # boot behaves like stock (posture service gone -> nothing keeps it down).
    try:
        os.remove(ALLOW_FLAG)
    except FileNotFoundError:
        pass
    for p in (UNIT_DST, SCRIPT_DST, HELPER_DST):
        try:
            os.remove(p)
        except FileNotFoundError:
            pass
    _run("systemctl daemon-reload")
    log("  ✓ posture removed")
    return True


# --- helpers the control app / dashboard can call over SSH --------------------
def allow_motion_cmd():
    """Shell the app runs on connect: drop the session flag + select mcf (robot
    becomes drivable and stands). Does NOT clear silent, so a crash can't cause a
    boot-stand — an explicit select engages motion even with silent on."""
    return f"touch {ALLOW_FLAG}; /unitree/sbin/tscli select mcf"


def disallow_motion_cmd():
    """Shell the app runs on disconnect: GENTLY put the robot down — StandDown
    (crouch) then stop mcf (NOT `tscli release 1`, whose zero-position move splays
    the legs) — then re-assert silent and clear the session flag so the next
    power-on stays crouched."""
    return ("[ -f /usr/local/sbin/unitree-dds.py ] && "
            "/usr/bin/python3 /usr/local/sbin/unitree-dds.py sport 1005 2>/dev/null; sleep 3; "
            f"/unitree/sbin/mscli stopservice mcf; /unitree/sbin/tscli setsilent 1; rm -f {ALLOW_FLAG}")
