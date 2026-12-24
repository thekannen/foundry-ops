# foundry-ops

Proxmox tooling for self-hosting Foundry VTT. Public repo: everything committed is published.

## Hard rule

Never add Foundry VTT itself to this repo, in any form: no zips, no extracted app files, no
mirrors or cached download links, no Timed URLs (in code, docs, tests or logs). Scripts take
the user's own Timed URL at run time and delete the download after installing.

## Conventions

- `ct/foundryvtt.sh` (runs on the PVE host; `update_script` runs inside the CT) and
  `install/foundryvtt-install.sh` (runs inside the new CT) follow community-scripts style and
  source `community-scripts/core`. Each is fetched on its own, so the shared functions
  (`fetch_foundry`, `stage_foundry`, `node_for_generation`, `install_foundry_ops`) are
  duplicated between them: change both together (`tests/run.sh` compares them).
- `bin/foundry-ops` runs inside the CT without the engine: backup, restore, rollback, and the
  app swap for `update_script`. Run `tests/run.sh` after changing it.
- Layout in the container: app `/opt/foundryvtt/app`, data `/var/lib/foundryvtt`, service
  `foundryvtt`, user `foundry`.
- Test on a throwaway CT on a Proxmox node before merging; record which Foundry versions
  were tested in the PR.
- Never commit homelab specifics (IPs, tailnet names, hostnames, VM IDs); keep them in the
  owner's private repos.
