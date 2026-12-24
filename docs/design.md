# Design notes

## The rule: never package Foundry

Foundry VTT is paid software. This repo must never contain, cache, mirror or redistribute
any part of it, and the scripts must never write a Timed URL to disk or to logs.

- The user supplies the download: a Timed URL from their own license page (or a zip they
  already have). It is passed to curl on stdin, not argv.
- The zip and the staging directory are deleted as soon as the app is in place.
- `.gitignore` and the `guard` workflow reject archives and Foundry app files in commits.

## Built on the community-scripts engine

`ct/` and `install/` follow the [community-scripts](https://github.com/community-scripts/ProxmoxVE)
layout and source their engine (`community-scripts/core`), which supports third-party script
repos: it finds `install/` next to a local `ct/` (`COMMUNITY_SCRIPTS_ROOT`), or fetches it
from `COMMUNITY_SCRIPTS_URL`. `ct/foundryvtt.sh` sets that URL to this repo, which is also
what the in-container `update` command fetches. That one line is the only change needed if
the script is ever contributed upstream (plus their JSON metadata).

Using the engine gets container creation, storage/network prompts, the `update` entrypoint
and `setup_nodejs` for free, at the cost of running the engine's code as root.

**Pinned engine.** `ct/foundryvtt.sh` sets `COMMUNITY_SCRIPTS_CORE_URL` to a specific
`community-scripts/core` commit, not `main`; the in-container `update` command inherits the
same pin. To bump it: run a fresh install and an `update` on a throwaway CT with the new
commit (`COMMUNITY_SCRIPTS_CORE_URL=https://raw.githubusercontent.com/community-scripts/core/<sha>`),
then change the default in a PR that names the tested commit.

**Attribution.** The engine brands each container as an official community-scripts script
(Proxmox notes with their logo and donate badge, a `community-script` tag, "Provided by:
community-scripts ORG" in the login banner). Right after `description`, the CT script
replaces all three with foundry-ops, so problems are reported here and not to them. Their
banner lookup for an unknown app also prints harmless `curl: (22) ... 404` lines.

## Timed URL lifetime

The URL is valid for 5 minutes. Everything slow (container creation, OS update, base
packages) runs before the prompt; the download starts right after it. Node.js is installed
after the download because the right Node major depends on the Foundry version in the zip.

## Backup, update and rollback

`bin/foundry-ops` is installed into the container by the installer and refreshed by every
`update`, from the same `COMMUNITY_SCRIPTS_URL`. It does not use the engine, so it works
offline and can be tested without Proxmox (`tests/run.sh`, stand-in apps only).

- **Each version keeps its Node.js.** v13 does not run on Node 24 and v14 needs it, and the
  engine purges the old package. So `update` first copies the `node` binary in use to
  `/opt/foundryvtt/node`, which `run.sh` prefers. Until the swap, the old version does not
  depend on the system Node.js; after it, the copy becomes `node.prev` for `rollback`. A
  rolled-back app uses the system Node.js again if the major matches: the copy gets no apt
  updates.
- **Any failure brings Foundry back.** Once the service is stopped, every exit restarts it.
  A new version that does not answer (180 s, `FOUNDRY_START_TIMEOUT`, or 3 crashes) is
  replaced by the old one, and the data restored if a backup was made.
- **Restores unpack beside the live data, then rename**, so a bad archive or full disk
  changes nothing. The replaced data is kept.
- **Backups hold `Data/`, `Config/` and `foundry-ops.json`** (Foundry version, Node.js major,
  date), never the app. The version stops a restore of newer worlds onto an older Foundry.
- **`import` leaves `options.json` behind.** Port, proxy and certificate paths belong to a
  server, and a certificate path that does not exist here can stop Foundry from starting. Only
  `passwordSalt`, if set, comes along with the admin password.
- **`check` reads manifests on disk only**: no network, and it cannot see which modules a
  world has enabled (that is in the world's database).
- **Versions come from the app's `package.json`**: Foundry's in-app updater does not touch
  `/opt/foundryvtt/version`. It also makes no backup and keeps no previous version, so
  `rollback` only undoes an `update`.

## Differences from the wiki guide

| Wiki | Here | Why |
|---|---|---|
| pm2 under a sudo user | systemd unit, `foundry` system user without sudo | Container-native; nothing needs sudo at run time |
| nvm | NodeSource via `setup_nodejs`, version read from the zip's `package.json` | Survives updates; v14 needs 24, earlier versions break on 24 |
| `~/foundry`, `~/foundryuserdata` | `/opt/foundryvtt/app`, `/var/lib/foundryvtt` | Community-scripts convention; data path is easy to mount separately |
| Caddy in the same host | Left to the user's proxy (roadmap: optional Caddy) | Homelabs usually already run NPM/Caddy/Traefik |
| Fixed `main.js` path | Resolved at start by `run.sh` | It moved between v12, v13 and v14.365 |
| UPnP default (on) | Off | A container should not open router ports |

## Package layouts (verified)

FoundryVTT-Linux-14.368.zip, checked 2026-10-03:

- Flat: no wrapper folder. Electron files (`foundryvtt`, `*.pak`, `locales/`) sit beside
  `resources/app/`, which holds `main.js` and `package.json`.
- `package.json` has `release.generation` (14), `release.build` (368) and
  `release.node_version` (24), and `engines.node` `>=24.13.1 <25.0.0`. The scripts use
  `release.node_version` when present and the generation table otherwise.
- The Linux package runs under plain Node.js (`resources/app/main.js`), so either package
  works; the Node.js one leaves out the Electron files (the Linux zip is 563 MB unpacked).

Not yet checked: the v14 Node.js package, and v12/v13 packages (the table and the
`version` fallback cover them).

## Open questions

- Does Foundry's in-app updater keep working under `run.sh` across a `main.js` move? `run.sh`
  is written so it should; needs a real update to confirm.
- Name: "Foundry" is part of Foundry Gaming's marks. Check their guidelines on community
  project names before going public.
