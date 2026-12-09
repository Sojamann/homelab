# Recover from zero

The order to bring the lab back in, what you need before you start, and when
each backup is restored. The steps themselves live on the linked pages.

Not every disaster is this one. Something narrower broke: the
[scenario index](backups.md#scenario-index). The NAS is gone too: the same
order, with [the NAS lost](#nas-lost) below.

## Have in hand

Without the first three, stop: nothing below works.

| What | Why | If lost |
|--|--|--|
| **The vault password** (`secrets/.vault-pass`) | unlocks `vault.yml`, which holds the state passphrase -- every layer | everything in `secrets/` is unreadable; second copy: the password managers |
| **GitHub login** with access to `Sojamann/homelab` and the private `Sojamann/homelab-secrets` | the code, the vault, the encrypted tofu state | -- |
| **A workstation** with `mise` (and Docker, for hashing tools) | every layer runs from here | [Build guide: Workstation](build/bootstrap/workstation.md) |
| Vendor logins: UniFi controller, Tailscale (via GitHub), Cloudflare | re-adopting gear, re-joining the router, if the zone or tokens are gone | not in the repo |
| Local root/admin passwords: Proxmox and PBS `root@pam`, TrueNAS `admin` / `truenas_admin` | installs, break-glass | the password managers -- see [break-glass](access.md#break-glass) |
| The ZFS pool passphrase | unlocks `fast` and `slow` after a TrueNAS reinstall | the password managers |
| Home Assistant's backup encryption key | without it its own backups are unreadable | the password managers |
| OpenBao recovery keys, Vaultwarden admin token plaintext, Kassenbuch password | admin of those apps | the password managers |
| **The off-site key**: `b2_offsite_*`, `restic_offsite_password` in `secrets/vault.yml`; Backblaze login | with the NAS gone, the only copy of the data | the restic password: second copy in the password managers; without it the off-site repo is unreadable |

Second copies of all of these are kept in several password managers, not
only the lab's Vaultwarden.

## The order

Each stage depends on the ones before. "Restore" in the right column is when
the backup comes back -- earlier fails, later loses data or doubles work.

```mermaid
graph TD
  S0["0 secrets: clone, .vault-pass"] --> S1["1 bootstrap: UniFi, Cloudflare, tailnet"]
  S1 --> S2["2 network: mise run network apply"]
  S2 --> S3["3 NAS: TrueNAS, pools, Garage"]
  S3 --> S4["4 Proxmox: install titan, machine-config"]
  S4 --> S5["5 PBS VM only, re-attach Garage datastore"]
  S5 --> S6["6 restore VMs from PBS<br/>vpn, Home Assistant, Talos"]
  S6 --> S7["7 cluster + platform<br/>only if Talos was not restored"]
  S7 --> S8["8 Flux reconciles, then fast PVCs from the old zvols"]
  S8 --> S9["9 done-checks"]
```

| # | Stage | How | Restore here |
|--|--|--|--|
| 0 | **Secrets** | `git clone --recurse-submodules`, put the vault password at `secrets/.vault-pass` (0600), `mise install` | [Secrets repo](backups.md#secrets-repo): this *is* the restore |
| 1 | **Bootstrap** | only what is gone: gateway adopted, Cloudflare zone + token, tailnet + OAuth client. [Build guide: Bootstrap](build/bootstrap/README.md) | -- |
| 2 | **Network** | `mise run network apply`: VLANs, DNS, firewall, wifi, tailnet policy. [Build guide: Network](build/network/README.md) | -- (state is in `secrets/`) |
| 3 | **NAS** | if it survived: nothing. Boot disk (eMMC) dead, pools intact: reinstall TrueNAS, import both pools, unlock with the passphrase. Else TrueNAS, pools, datasets, shares, Garage, node-exporter -- [Build guide: TrueNAS](build/machines/truenas.md). Garage must answer before stage 5 | a rebuilt NAS has no backups |
| 4 | **Proxmox** | install titan, ssh key, `pvecm create lab`, then `mise run machine-config` -- [Build guide: Proxmox](build/machines/proxmox.md), [machine-config](build/machine-config/README.md) | -- (host config is rebuilt, not restored) |
| 5 | **PBS** | `mise run guests apply -target=proxmox_virtual_environment_vm.pbs` **only**, install PBS, re-add the Garage endpoint and datastore on the existing bucket | [PBS, *Dead node*](backups.md#pbs) |
| 6 | **VMs from PBS** | restore 160 (vpn), 161 (Home Assistant), 4010 (Talos) under their own ids; then `mise run guests plan` -- close to a no-op | [PBS](backups.md#pbs). Home Assistant: if its PBS copy is bad, a fresh VM + [its own backups](backups.md#ha-backups) |
| 7 | **Cluster + platform** | Talos VM restored: skip to 8. Else `mise run guests apply`, `mise run cluster apply`, then the OpenBao two-step from [Build guide: Platform, *First install*](build/platform/README.md#first-install) and `mise run platform apply` | [etcd](backups.md#etcd-snapshots), only if a snapshot exists, *before* the cluster layer bootstraps etcd |
| 8 | **Flux** | the platform layer installs Flux; it reconciles `infrastructure`, `infrastructure-configs`, `apps` in that order -- `flux get kustomizations` | `fast` PVCs from their old zvols, once Flux is Ready -- see below |
| 9 | **Done-checks** | below | -- |

Why this order:

- **PBS before every VM** -- the VMs are restored *from* it, and a full
  `guests apply` would create empty VMs under the ids the restores need.
- **The NAS before Proxmox** -- PBS's datastore and every PVC are on it.
- **Home Assistant from PBS, not its own backups**, when PBS has it: the VM
  comes back whole. Its own backups are for a fresh or broken instance.
- **`fast` restores after Flux has reconciled** -- each writes into the zvol
  of the PVC Flux creates.
- **The Talos VM from PBS** brings etcd back as of 23:00 that day, with every
  PVC still on the NAS. Usually the faster path; see the caveat on
  [PBS](backups.md#pbs).

## Stage 7 and 8 on a fresh cluster

Only when the Talos VM could not be restored.

**OpenBao** starts empty: re-initialise it, put the new root token in
`secrets/vault.yml` as `bao_root_token`, the new recovery keys in the password
managers, then `mise run platform apply` refills every value from the vault and
state. Commit with `mise run save`. See [OpenBao](platform/openbao.md).

**`fast` PVCs** come up empty, as new zvols. The old ones are still on the
NAS under their old uuids, with the same `lab:pvc` -- or, with `fast` lost
too, on `slow/fast-replica`. Restore each with the generic
[`fast` restore](backups.md#zfs-snapshots), values from its page; the source
is the old zvol's newest snapshot (`zfs list -o name,lab:pvc,creation -s
creation -r fast/k8s-csi/vols slow/fast-replica` shows old and new side by
side):

| Order | PVC | Page | Note |
|--|--|--|--|
| 1 | `pocket-id-state` | [Pocket ID](platform/pocket-id.md) | first: SSO for Grafana, OpenBao, Proxmox, PBS, Memos, Mealie, Nextcloud, Immich, ExcaliDash, Household ledger, Forgejo. Its Kustomization is `infrastructure` -- suspending it pauses every controller |
| 2 | `vaultwarden-data` | [Vaultwarden](workloads/vaultwarden.md) | |
| 3 | `memos-data` | [Memos](workloads/memos.md) | the notes |
| 4 | `mealie-data` | [Mealie](workloads/mealie.md) | the recipes |
| 5 | `excalidash-data` | [ExcaliDash](workloads/excalidash.md) | the drawings |
| 5 | `forgejo-data` | [Forgejo](workloads/forgejo.md) | issues and boards; the mirrors re-sync anyway |
| 6 | `nextcloud-html`, `nextcloud-db-1` | [Nextcloud](workloads/nextcloud.md#backup--restore) | config.php's secret; then the files rescan |
| 7 | `immich-db-1` | [Immich](workloads/immich.md#backup--restore) | albums, faces, every photo's path |
| -- | `postgres-dump` | [DHS](workloads/dhs.md) | nothing to restore: a staging copy, its history stays in the old zvol's snapshots |

Do the restores as soon as Flux is Ready, before anyone uses the fresh apps.
Once every app checks out, destroy the old zvols (`zfs destroy -r`) -- their
replicas stay until removed as in
[ZFS snapshots, *Removing an app*](backups.md#zfs-snapshots).

**`bulk` PVCs** (Kassenbuch, Supplement tracker, Household ledger, Zot) are recreated as new,
empty `pvc-<uuid>` directories under `slow/k8s-csi`. The old directories are
still there: scale the app to 0, copy the old directory's contents into the
new one on the NAS, scale up -- as in
[ZFS snapshots, *Restore a `bulk` PVC*](backups.md#zfs-snapshots) with the
old directory as source. Zot can instead be refilled by pushing the images again.
Memos' attachments, Nextcloud's files and Immich's photos are static PVs onto
`slow/k8s-csi/memos`, `slow/k8s-csi/nextcloud` and `slow/k8s-csi/immich` and
need nothing.

**Not restored, rebuilt:** VictoriaMetrics, Alertmanager and VictoriaLogs history (gone),
Grafana (stateless), Glance (stateless), OpenBao (from tofu), the CloudNativePG
operator (from git; Nextcloud's and Immich's databases come back with their zvols, above).

## How to tell you're done

```sh
for l in network guests cluster platform; do mise run $l plan; done   # each: no changes
flux get kustomizations                     # every one Ready
kubectl get pods -A | grep -v -E 'Running|Completed'
kubectl get replicationsource -A            # every LAST SYNC within a day, from tomorrow
pvesm list pbs-s3 | tail                    # tonight's 23:00 run is there tomorrow
```

- Alertmanager shows only `Watchdog`; Cronitor shows pings arriving; a test
  alert reaches Telegram -- see [Monitoring](monitoring.md#backup--restore).
- The Grafana *Lab* dashboard is all green.
- Each workload's *Verify* steps pass:
  [Workloads](workloads/index.md).
- From the tailnet, away from home: `https://passwords.<app_domain>` loads
  ([Networking](networking.md#tailscale)).
- Pocket ID login works on Grafana, OpenBao, Proxmox, PBS, Memos, Mealie,
  Nextcloud, Immich, ExcaliDash, the household ledger and Forgejo.
- `git status` and `git -C secrets status -sb` clean and pushed -- the new
  root token and any regenerated state are backed up.

## The NAS lost {#nas-lost}

Everything on it is gone, PBS's datastore included. From
[Off-site](backups.md#off-site) instead:

- **Stage 3**: rebuild the NAS, then its off-site steps 1-2 (no cron job yet
  -- a run against half-restored datasets would be today's backup). Restore
  `k8s-csi`, `ha-backups` and `users/*/files` into their empty datasets, and
  every zvol into `slow/fast-replica-old`, per *Restore* there. Then the cron
  job.
- **Stages 5-6**: PBS comes back empty. `mise run guests apply` for vpn and
  Talos; Home Assistant as a fresh VM from its
  [own backups](backups.md#ha-backups), now restored on `slow/ha-backups`.
- **Stage 7**: always -- the Talos VM is new.
- **Stage 8**: Zot is empty: push the images again (`mise run image`) before
  the apps that pull from it can start. Then the `fast` restores above, from
  `slow/fast-replica-old`; the `bulk` PVCs from their restored directories.
