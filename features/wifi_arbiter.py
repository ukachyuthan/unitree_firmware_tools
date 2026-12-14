"""
wifi_arbiter.py — install/remove/configure the unitree-wifi-arbiter service.

Arbiter = a systemd service that keeps the robot on your home WiFi (STA) when it's
in range and falls back to its own access point (AP) when it isn't. It cooperates
with the guardian (which keeps the chosen mode alive). See
assets/supervisor/unitree-wifi-arbiter.sh.

Config lives in /unitree/etc/wifi/arbiter.conf (0600 — it holds WiFi passwords).
"""
import os
import shlex
import subprocess

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(REPO, "assets", "supervisor")

SCRIPT_SRC = os.path.join(ASSETS, "unitree-wifi-arbiter.sh")
UNIT_SRC = os.path.join(ASSETS, "unitree-wifi-arbiter.service")
SCRIPT_DST = "/usr/local/sbin/unitree-wifi-arbiter.sh"
UNIT_DST = "/etc/systemd/system/unitree-wifi-arbiter.service"
CONF_PATH = "/unitree/etc/wifi/arbiter.conf"

# Keys we persist, with safe defaults. Passwords may be empty.
_FIELDS = {
    "ENABLED": "1",
    "HOME_SSID": "",
    "HOME_PASS": "",
    "AP_SSID": "Go2-Direct",
    "AP_PASS": "",
    "AP_BAND": "2.4",
    "AP_CHAN": "0",
}
_SECRET = {"HOME_PASS", "AP_PASS"}


def _run(cmd):
    return subprocess.run(cmd, shell=True, capture_output=True, text=True)


def is_installed():
    return os.path.isfile(SCRIPT_DST) and os.path.isfile(UNIT_DST)


def get_config(root=""):
    """Read arbiter.conf. Secrets are returned as a boolean 'set' flag, not the value."""
    cfg = dict(_FIELDS)
    path = root + CONF_PATH
    if os.path.isfile(path):
        try:
            for line in open(path):
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                k = k.strip()
                if k in cfg:
                    cfg[k] = v.strip().strip('"').strip("'")
        except OSError:
            pass
    out = {k: (v if k not in _SECRET else bool(v)) for k, v in cfg.items()}
    return out


def set_config(body, root=""):
    """Write arbiter.conf from a dict. Empty/absent secret fields are left unchanged
    so you don't have to retype passwords to flip a toggle."""
    existing = {}
    path = root + CONF_PATH
    if os.path.isfile(path):
        try:
            for line in open(path):
                if "=" in line and not line.strip().startswith("#"):
                    k, v = line.split("=", 1)
                    existing[k.strip()] = v.strip().strip('"').strip("'")
        except OSError:
            pass

    cfg = dict(_FIELDS)
    cfg.update({k: existing.get(k, cfg[k]) for k in cfg})
    for k in _FIELDS:
        if k in body and body[k] is not None:
            val = str(body[k])
            if k in _SECRET and val == "":
                continue  # keep the stored secret
            cfg[k] = val

    # basic validation
    if cfg["AP_SSID"] and not (1 <= len(cfg["AP_SSID"]) <= 32):
        return {"ok": False, "error": "AP SSID must be 1-32 chars"}
    for pw_key, label in (("AP_PASS", "AP"), ("HOME_PASS", "home WiFi")):
        pw = cfg[pw_key]
        if pw and not (8 <= len(pw) <= 63):
            return {"ok": False, "error": f"{label} password must be 8-63 chars"}

    os.makedirs(os.path.dirname(path), exist_ok=True)
    lines = ["# written by unitree_firmware_tools (wifi arbiter); holds WiFi passwords\n"]
    for k in _FIELDS:
        lines.append(f"{k}={shlex.quote(cfg[k])}\n")
    with open(path, "w") as f:
        f.writelines(lines)
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass
    _run("systemctl restart unitree-wifi-arbiter 2>/dev/null")
    return {"ok": True, "config": get_config(root)}


def status(root=""):
    st = {"installed": is_installed(), "enabled": False, "active": False,
          "config": get_config(root)}
    if st["installed"]:
        en = _run("systemctl is-enabled unitree-wifi-arbiter 2>/dev/null").stdout.strip()
        ac = _run("systemctl is-active unitree-wifi-arbiter 2>/dev/null").stdout.strip()
        st.update(enabled=en == "enabled", active=ac == "active",
                  enabled_raw=en, active_raw=ac)
    return st


def install(log=print):
    import shutil
    if not os.path.isfile(SCRIPT_SRC) or not os.path.isfile(UNIT_SRC):
        raise FileNotFoundError("wifi-arbiter assets missing from the tool")
    os.makedirs(os.path.dirname(SCRIPT_DST), exist_ok=True)
    shutil.copyfile(SCRIPT_SRC, SCRIPT_DST); os.chmod(SCRIPT_DST, 0o755)
    shutil.copyfile(UNIT_SRC, UNIT_DST); os.chmod(UNIT_DST, 0o644)
    log("  ✓ installed wifi-arbiter script + unit")
    for cmd in ("systemctl daemon-reload",
                "systemctl enable unitree-wifi-arbiter",
                "systemctl start unitree-wifi-arbiter"):
        r = _run(cmd)
        if r.returncode != 0 and r.stderr.strip():
            log(f"  ! {cmd}: {r.stderr.strip()}")
    st = status()
    log(f"  wifi-arbiter: enabled={st['enabled']} active={st['active']}")
    return st


def uninstall(log=print):
    _run("systemctl disable --now unitree-wifi-arbiter")
    for p in (UNIT_DST, SCRIPT_DST):
        try:
            os.remove(p)
        except FileNotFoundError:
            pass
    _run("systemctl daemon-reload")
    log("  ✓ wifi-arbiter removed (arbiter.conf kept)")
    return True
