# Deploying to the robot with `deploy.sh`

`deploy.sh` (in the repo root) pushes this developed repo from your PC to a Unitree
robot's onboard computer over SSH and restarts the dashboard (`webapp.py`, served on
`:8080`). Use it while developing on a PC; on the robot itself you just run `./start.sh`.

## Quick start

```bash
./deploy.sh                                   # DRY RUN (default) — changes nothing
ROBOT=root@192.168.123.161 ./deploy.sh --run  # wired / internal interface
ROBOT=root@192.168.12.1   ./deploy.sh --run   # robot's own WiFi AP (e.g. Go2 Air)
./deploy.sh --restart-only                    # restart the service, no copy
./deploy.sh --help
```

## Modes

| Mode             | What it does                                                        |
|------------------|---------------------------------------------------------------------|
| *(none)*         | **Dry run.** Prints the `rsync --dry-run` diff and the exact restart script that *would* run. Nothing on the robot changes. |
| `--run`          | Checks reachability, rsyncs the repo, then restarts the dashboard.  |
| `--restart-only` | Skips the copy; just restarts the dashboard.                        |
| `-h`/`--help`    | Usage.                                                              |

## Configuration (environment variables)

| Var         | Default                                   | Meaning                          |
|-------------|-------------------------------------------|----------------------------------|
| `ROBOT`     | `root@192.168.123.161`                    | SSH target (`user@host`)         |
| `ROBOT_DIR` | `/unitree/dev/unitree_firmware_tools`     | Install path on the robot        |
| `ROBOT_PASS`| *(unset)*                                 | Root SSH password (optional)     |
| `SERVICE`   | `unitree-fwtools-web`                     | systemd unit name                |
| `SSH_PORT`  | `22`                                      | SSH port                         |

## Authentication

- **Preferred: SSH key auth.** Run `ssh-copy-id root@<robot>` once; then `deploy.sh`
  needs no password.
- **Password auth:** set `ROBOT_PASS` in your environment
  (e.g. `ROBOT_PASS=unleash ./deploy.sh --run`). It is handed to `sshpass` via the
  `SSHPASS` env var only, and only if `sshpass` is installed. The password is **never**
  written into the script or shown on a command line. If `sshpass` is missing, the
  script falls back to key auth / an interactive prompt and tells you.

## What gets copied

The whole repo is rsynced (`rsync -avz`). Excluded: `.git/`, `.gitignore`,
`node_modules/`, `__pycache__/`, `*.pyc`/`*.pyo`, `log/`, editor junk (`*.swp`,
`.DS_Store`), virtualenvs, the local-only notes `ideas.txt`/`re.txt`, `deploy.sh`
itself, and this doc. The built UI under **`assets/web/control-ui/` is included.**

### No `--delete`

`deploy.sh` intentionally does **not** pass `rsync --delete`. The robot may hold
backups, staged partition images, logs and runtime state that don't exist in this
repo, and a mirror-delete would wipe them. Deploys only add/update files. If you
truly need an exact mirror, add `--delete` yourself after checking the robot side.

## Restart strategy (runtime-detected)

The script can't inspect the robot in advance, so the remote restart script detects
and degrades gracefully:

1. If `systemctl` exists **and** the `unitree-fwtools-web` unit is installed →
   `systemctl restart unitree-fwtools-web`. The unit uses `KillMode=process`, so only
   the web server is bounced (Wi-Fi/DDS and UI-started services survive).
2. Otherwise → fall back to `start.sh`: kill any stray `webapp.py` started outside
   systemd, then `nohup ./start.sh` (log at `/tmp/unitree-fwtools-web.boot.log`).
   `start.sh` itself (re)installs and starts the service when systemd is present.

## Safety

- `--run` and `--restart-only` first verify the robot answers over SSH
  (`ping` is informational; the SSH probe is authoritative). If unreachable, the
  script refuses and exits non-zero.
- Restarting the dashboard briefly stops the web UI. **Low-level control / motor
  state is the owner's responsibility** — put the robot in a safe state first.
