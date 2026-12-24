# foundry-ops

Self-hosting tooling for [Foundry Virtual Tabletop](https://foundryvtt.com/) on Proxmox VE.
A [community-scripts](https://community-scripts.org/)-style LXC installer and updater, with
backup, restore, rollback and import. Staging clones are next (see [Roadmap](#roadmap)).

> [!IMPORTANT]
> **Foundry VTT is licensed software and is never part of this repo.** Nothing here contains,
> caches or redistributes it. The installer and the updater ask for the **Timed URL** from your
> own [Purchased Licenses](https://foundryvtt.com/me/licenses) page and download your copy
> directly into your container. You need a Foundry license to use this.

> [!WARNING]
> Early and lightly tested: Foundry 14.368 (Linux package) on Proxmox VE 9 so far. Back up
> before pointing it at a server you care about.

## Install (Proxmox VE host shell)

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/thekannen/foundry-ops/main/ct/foundryvtt.sh)"
```

The script creates the container (defaults: Debian 13, unprivileged, 2 cores, 4 GB RAM,
20 GB disk) and then, inside it:

1. Installs `unzip` and `jq`, and asks whether Foundry sits behind an HTTPS reverse proxy.
2. Asks for the **Timed URL** (foundryvtt.com → Purchased Licenses → **Node.js** package →
   Timed URL). It downloads immediately; the URL is valid for 5 minutes. A path to a zip
   already inside the container works too.
3. Reads the Foundry version from the zip and installs the Node.js it asks for
   (`release.node_version`; otherwise v14: 24, v13: 22, older: 20). The Linux package works
   too; the Node.js package leaves out the desktop (Electron) files.
4. Installs to `/opt/foundryvtt/app`, user data to `/var/lib/foundryvtt`, and runs it as the
   `foundry` system user under `foundryvtt.service`.
5. Sets `options.json`: UPnP off; behind a proxy, `proxySSL`, `proxyPort: 443` and your
   hostname.

Open `http://<container-ip>:30000` and enter your license key.

### Without prompts (Ansible, scripts)

Every question has an environment variable, and the community-scripts engine takes
`mode=default` plus `var_*` settings (`var_ctid`, `var_hostname`, `var_container_storage`,
`var_vlan`, …):

| Variable | Meaning |
|---|---|
| `FOUNDRY_SOURCE` | Timed URL, or path to a Foundry zip **inside the container**. Required without a terminal. |
| `FOUNDRY_PROXY` | `yes` / `no` (default `no` without a terminal) |
| `FOUNDRY_HOSTNAME` | Hostname for invite links, behind a proxy |
| `FOUNDRY_BACKUP` | Updates only: `yes` / `no` to archive user data first (default `yes`) |

```bash
TERM=xterm mode=default var_ctid=150 var_hostname=foundry \
  FOUNDRY_SOURCE='<timed url>' FOUNDRY_PROXY=no \
  bash -c "$(curl -fsSL https://raw.githubusercontent.com/thekannen/foundry-ops/main/ct/foundryvtt.sh)"
```

A Timed URL lives 5 minutes and is used after the container is created and updated, so
fetch it right before running.

## Update

Inside the container, run `update`. It asks for a new Timed URL, backs up `Data/` and
`Config/` (unless you say no), swaps the app, matches Node.js and starts it. If the new
version does not start, it goes back to the old one by itself.

Before a major version, see what is not ready for it: `foundry-ops check 14` lists installed
systems and modules that do not declare support, and which worlds use them. `update` shows
the same list and asks before it changes anything.

Back up the container (vzdump/PBS) first as well: these backups live inside it by default.

## Back up, restore, roll back

`foundry-ops` runs inside the container. Containers installed before it existed get it with
their next `update`.

| Command | What it does |
|---|---|
| `foundry-ops status` | Versions, service state, backups |
| `foundry-ops backup [--keep N]` | Archives user data to `/var/backups/foundryvtt`; `--keep` deletes all but the newest N |
| `foundry-ops list` | Lists backups |
| `foundry-ops restore <file>` | Replaces user data with a backup |
| `foundry-ops check [version]` | Systems and modules that do not declare support for a Foundry version |
| `foundry-ops import <path>` | Brings user data over from another server |
| `foundry-ops rollback` | Returns to the version before the last update, with the Node.js it ran on |

- **Foundry stops during a backup**, so its databases are consistent. Schedule it for when
  nobody plays, for example in root's crontab: `0 5 * * * /usr/local/bin/foundry-ops backup --keep 7`
- **Going back a major version needs a data choice.** A newer Foundry migrates worlds when it
  opens them, and older versions cannot read the result. `rollback --with-data` restores the
  backup the update made; `--keep-data` is for when no world was opened since.
- **Nothing is overwritten.** Data replaced by a restore or rollback stays in
  `/var/lib/foundryvtt/replaced-<date>` until you delete it.
- **Backups contain your license key and admin password hash**, and are readable by root only.
  Copy them off the container: set `FOUNDRY_BACKUP_DIR` to a mounted share, or fetch them.
- `restore` and `rollback` ask first; add `--yes` in scripts.

## Layout

| Path | What |
|---|---|
| `/opt/foundryvtt/app` | Foundry itself (owned by `foundry`, so the in-app updater works) |
| `/opt/foundryvtt/run.sh` | Launcher; finds `main.js` at run time (its path moved between versions) |
| `/opt/foundryvtt/app.prev`, `node.prev` | The previous version and its Node.js, for `rollback` |
| `/opt/foundryvtt/node` | Only when Foundry needs another Node.js than the system one, after a rollback |
| `/opt/foundryvtt/version` | Version installed by these scripts |
| `/var/lib/foundryvtt` | `--dataPath`: `Data/`, `Config/`, `Logs/` |
| `/var/backups/foundryvtt` | Backups |
| `/usr/local/bin/foundry-ops` | Backup, restore and rollback |
| `foundryvtt.service` | systemd unit (replaces the wiki's pm2) |

## Moving from another server

For a pm2 install from the [wiki guide](https://foundryvtt.wiki/en/setup/linux-installation),
a Docker volume, or the desktop app. Install fresh here with the same or a newer Foundry
version, then:

1. **Stop the old server.** Copying a running one can damage worlds.
2. Copy its user data folder (the one with `Data/` and `Config/` in it), or a `.tar.gz` or
   `.zip` of it, into the container. For a file on the Proxmox host:
   `pct push <ctid> foundry.tar.gz /root/foundry.tar.gz`
3. In the container: `foundry-ops import /root/foundry.tar.gz`

It brings worlds, systems, modules, assets and the admin password, and keeps this server's
port, proxy and UPnP settings. It refuses worlds last opened with a newer Foundry than the
one installed. What was here before is set aside, not deleted.

## Roadmap

- Clone to a staging container, to try an upgrade on a copy of your worlds. Foundry's
  license allows one instance that others can reach, so the clone must stay private to you.
- Optional Caddy in the container for setups without a reverse proxy (wiki section C13+).
- Test matrix: v12, v13, v14 Node packages; fresh install and update.
- Decide on contributing upstream to community-scripts.

See [docs/design.md](docs/design.md) for the decisions behind this.

## Contributing and security

Issues and pull requests are welcome. Never attach Foundry files or download links to them;
CI rejects both. Report security problems privately: see [SECURITY.md](SECURITY.md).

## License

MIT for the scripts in this repo. Foundry VTT itself is © Foundry Gaming LLC and is covered by
its own license; this project is not affiliated with or endorsed by Foundry Gaming.
