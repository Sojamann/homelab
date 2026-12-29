# Backups & restore

Every backup in the lab lands on one box: the NAS's `slow` mirror. What
cannot be rebuilt also goes [off-site](#off-site), daily, to Backblaze B2.

```mermaid
graph LR
  subgraph px["Proxmox (titan)"]
    VMS["VMs 160, 161, 4010"]
    PBSVM["PBS VM 162<br/>not backed up"]
  end
  subgraph k8s["cluster"]
    ETCD["etcd"]
  end
  subgraph nasf["NAS, fast mirror"]
    FASTZ["fast/k8s-csi/vols<br/>fast PVCs, a zvol each"]
  end
  subgraph nas["NAS, slow mirror"]
    GA["Garage S3<br/>slow/garage"]
    HAB["slow/ha-backups"]
    BULK["slow/k8s-csi<br/>bulk PVCs"]
    REPL["slow/fast-replica"]
    ZFS[("ZFS snapshot tasks")]
  end
  LAPTOP["laptop<br/>secrets/ clone"]
  GH["GitHub<br/>homelab-secrets, private"]
  B2["B2 off-site<br/>restic, Object Lock"]

  VMS -->|"23:00 daily"| PBSVM -->|"bucket proxmox-backups"| GA
  FASTZ -->|"hourly, local replication"| REPL
  VMS -.->|"HA's own backups, SMB"| HAB
  ETCD -.->|"talosctl etcd snapshot, by hand"| LAPTOP
  LAPTOP <-->|git push| GH
  ZFS -.-> GA & HAB & BULK & FASTZ
  REPL & BULK & HAB -->|"02:00 daily, restic"| B2
```

## Coverage {#coverage-matrix}

- **`fast` + replica** ([ZFS](#zfs-snapshots)): Vaultwarden, Memos db,
  Nextcloud db + html, Immich db, Mealie, ExcaliDash, DHS dump, Pocket ID, OpenBao, VMSingle,
  Alertmanager, VictoriaLogs
- **`bulk`** ([ZFS](#zfs-snapshots)): Memos attachments, Nextcloud files,
  Immich photos,
  Kassenbuch, Supplement tracker, Household ledger, Beanie, Zot
- **[PBS](#pbs)**: VMs 160 (VPN), 161 (Home Assistant, plus
  [its own backups](#ha-backups)), 4010 (Talos)
- **[Secrets repo](#secrets-repo)**: `vault.yml`, tofu state (CAs, OpenBao
  values + seal key, Pocket ID key)
- **[etcd](#etcd-snapshots)**: by hand only
- **[Off-site](#off-site)**: `slow/fast-replica` (every `fast` PVC but
  VMSingle and VictoriaLogs),
  `slow/k8s-csi` minus Zot, `slow/ha-backups`, `slow/users/*/files`
- **Nothing**: PBS VM 162, TrueNAS config, Proxmox `/etc/pve`, `.vault-pass`,
  `slow/users/*/time-machine`. Off the NAS: PBS's backups (`slow/garage`) and
  Zot -- see [Off-site](#off-site). Glance is stateless.

## Scenario index

| This broke | Go to |
|--|--|
| A file deleted or overwritten on a NAS share | [ZFS snapshots](#zfs-snapshots) |
| A PVC's data wrong, PVC still there | [ZFS snapshots](#zfs-snapshots), *Restore a `fast` PVC* / *a `bulk` PVC* |
| A PVC deleted | [ZFS snapshots](#zfs-snapshots): `fast` from `slow/fast-replica` (the zvol's own snapshots go with it), `bulk` from `slow/k8s-csi` (the driver deletes the directory, the snapshots still hold it) |
| A dead or broken VM | [PBS](#pbs). Home Assistant also: [its own backups](#ha-backups) |
| Dead Proxmox node (titan, the only one) | [PBS](#pbs), *Dead node*: PBS first, then the VMs from it, then tofu |
| One dead `fast` NVMe on the NAS | [TrueNAS, *Replacing a drive*](platform/truenas.md#replace-drive) |
| Both `fast` NVMes dead | [ZFS snapshots](#zfs-snapshots), *Lost `fast` pool* |
| Lost cluster | [Recover from zero](recover-from-zero.md); the Talos VM from [PBS](#pbs), or rebuild and restore each `fast` PVC from its old zvol ([ZFS snapshots](#zfs-snapshots)); [etcd](#etcd-snapshots) only if a snapshot exists |
| Dead NAS | [Off-site](#off-site), *Restore*, within [Recover from zero](recover-from-zero.md) |
| Lost laptop, or lost vault password | [Secrets repo](#secrets-repo) |

## ZFS snapshots {#zfs-snapshots}

**How it works.** Periodic snapshot tasks on the NAS (*Data Protection* ->
*Periodic Snapshot Tasks*). Copy-on-write, same pool: undo for mistakes, no
protection against losing the pool. Built in
[machines/truenas.md](build/machines/truenas.md#creating-datasets).

**Schedule / retention.**

| Dataset | Task | Keeps |
|--|--|--|
| `slow/k8s-csi` | hourly + daily, not recursive (PVs are directories) | 24h + 30d |
| `fast/k8s-csi/vols` | hourly + daily, recursive (a zvol per PV), same minute as `slow/k8s-csi` | 24h + 30d |
| `slow/fast-replica` | local replication of `fast/k8s-csi/vols` after each snapshot | same as source |
| `slow/garage` | daily, recursive (`meta` and `data` stay consistent) | 7d |
| `slow/ha-backups` | daily | 14d |
| `slow/users`, `slow/node-exporter`, `slow/offsite` | none | -- |

Why the gaps:

- `fast` -- only `fast/k8s-csi/vols`, the zvols. democratic-csi refuses to
  delete a zvol whose snapshots carry `democratic-csi:managed_resource=true`,
  which snapshots inherit; a NAS cron flips it to `false` hourly at `:05`
  (until then a PVC delete just waits -- `PersistentVolumeStuckReleased`).
  The same cron copies `lab:pvc` onto the replica, which TrueNAS cannot send
  alongside re-encryption.
- `users` -- `files` is only a drop share, personal files live in
  [Nextcloud](workloads/nextcloud.md). `time-machine` below it: a snapshot
  pins the bands TM deletes; it grows forever.
- `offsite` -- the script is in the repo, the keys in the vault, the cache
  is rebuilt from B2.
- `garage` short -- snapshots pin the blocks PBS GC frees. Kept at all because
  Garage has no object lock: this is what survives a client deleting its own
  bucket.

**`fast` and its replica.** A `fast` PVC is a zvol named after its PV
(`pvc-<uuid>`), tagged `lab:pvc=<namespace>/<pvc>` at creation (see
[Storage](storage.md#fast)). The driver's delete takes the zvol's own
snapshots with it, so `slow/fast-replica` is what survives a deleted PVC and
a lost `fast` pool. It is a non-raw send, re-encrypted under `slow`'s key:
readable with only `slow` unlocked. Replication never restarts from scratch,
so a rebuilt `fast` cannot wipe it. A replica outlives its PVC:
retention only prunes datasets still on `fast`, so a deleted PVC's replica
keeps its last snapshots indefinitely, restorable like any other, and so do
its off-site copies. Remove both by hand once the app is gone for good
(*Removing an app*).

The copies are crash-consistent: SQLite and postgres recover from their
journal/WAL like after a power cut. Anything that does not fsync can lose
what was still in the page cache; the DHS dump is written aside, synced and
renamed for that reason.

**Health check.** `NasSnapshotStale` covers `fast/k8s-csi/vols`,
`slow/fast-replica` and `slow/k8s-csi`, `PersistentVolumeStuckReleased` a
dead fixup cron (see [Monitoring](monitoring.md#alerts)); the rest only
through TrueNAS's own alerts to Telegram (set up in the UI, not in this
repo). In the UI, the task list shows the last run. Or in a NAS shell (UI
*System* -> *Shell*):

```sh
zfs list -t snapshot -o name,creation -s creation slow/k8s-csi | tail -3
zfs list -t snapshot -o name,creation -s creation slow/fast-replica | tail -3
```

**Find a PVC's zvol.** On the NAS, by app -- a deleted PVC's old zvol is
only on the replica, under its old uuid:

```sh
zfs list -H -o name,lab:pvc -r fast/k8s-csi/vols slow/fast-replica | grep '<ns>/<pvc>$'
zfs list -t snapshot -o name,creation -s creation <zvol>
```

The live PVC's zvol is `fast/k8s-csi/vols/` plus
`kubectl -n <ns> get pvc <pvc> -o jsonpath='{.spec.volumeName}'`.

**Restore a `fast` PVC.** Clone the snapshot, `dd` it into the live zvol,
destroy the clone. Never `zfs rollback`: it destroys every newer snapshot and
breaks replication. The workload page gives the values for its app:

```sh
NS=vaultwarden KS=vaultwarden DEPLOY=vaultwarden PVC=vaultwarden-data
```

1. Stop the app so Flux does not scale it back up, which detaches the zvol.
   Pocket ID's Kustomization is `infrastructure`, which suspends every
   controller with it.
   ```sh
   flux suspend kustomization "$KS"
   kubectl -n "$NS" scale deploy/"$DEPLOY" --replicas=0
   ```
   If the PVC is gone: resume instead, let Flux recreate it and the pod bind
   it (`fast` provisions on first use), then suspend and scale to 0.
2. On the NAS, with `<src>` the chosen snapshot (on `fast`, or on
   `slow/fast-replica` for a deleted PVC or a lost pool), the clone in the
   same pool as `<src>`, and `<target>` the live PVC's zvol. The target must be
   at least the snapshot's size:
   ```sh
   zfs clone <src>@<snap> <pool>/restore-tmp
   ls -l /dev/zvol/<pool>/restore-tmp          # appears after a second or two
   dd if=/dev/zvol/<pool>/restore-tmp of=/dev/zvol/<target> bs=1M conv=fsync
   zfs destroy <pool>/restore-tmp
   ```
   A forgotten clone pins its origin and blocks that zvol's delete with
   "dependent clones".
3. Start the app:
   ```sh
   flux resume kustomization "$KS"
   ```

**Restore a `bulk` PVC.** Snapshots are browsable read-only under
`.zfs/snapshot/` in the dataset's mountpoint. A `bulk` PVC is a directory
under `slow/k8s-csi` (`pvc-<uuid>`, or a static one like `nextcloud/`); a
recreated PVC gets a new directory. Scale the app to 0, then on the NAS:

```sh
ls /mnt/slow/k8s-csi/.zfs/snapshot/
# one file or path
cp -a /mnt/slow/k8s-csi/.zfs/snapshot/<snap>/<dir>/<path> /mnt/slow/k8s-csi/<dir>/<path>
# the whole PVC -- both trailing slashes; --delete drops what the snapshot lacks
rsync -a --delete /mnt/slow/k8s-csi/.zfs/snapshot/<snap>/<old-dir>/ /mnt/slow/k8s-csi/<dir>/
```

Rolling a whole dataset back (`zfs rollback -r`) destroys every newer
snapshot. On `slow/garage` it also rolls back every bucket: for one bucket,
`zfs clone` the snapshot and copy out instead.

**Lost `fast` pool.** Replace the NVMes and recreate the pool per
[machines/truenas.md](build/machines/truenas.md#creating-pools), and the
snapshot task, but not the replication task yet -- see
[machines/truenas.md](build/machines/truenas.md#fast-snapshots). Every `fast`
PV now points at nothing: delete the PVCs, let Flux recreate them empty,
then restore each from `slow/fast-replica` as above, matching by `lab:pvc`.
OpenBao can instead be re-initialised per
[platform/README.md](build/platform/README.md#first-install) and refilled by
`mise run platform apply`. Then move the old replica aside
(`zfs rename slow/fast-replica slow/fast-replica-old`) -- the new `fast`
shares no snapshot with it -- recreate the replication task, and destroy
`-old` once the new replica has run.

**Removing an app.** Its zvols on `fast` go with its PVCs; their replicas
stay, on purpose -- they are the undo for a deleted PVC. Once the app is gone
for good:

```sh
zfs list -H -o name,lab:pvc -r slow/fast-replica | grep '<ns>/'
zfs destroy -r slow/fast-replica/pvc-<uuid>
```

To find replicas whose PV is gone (any app), compare the NAS with the cluster:

```sh
# cluster
kubectl get pv -o name | sed 's|.*/||' | sort > live-pv.txt
# NAS shell: copy live-pv.txt over, then
zfs list -H -o name -r -d 1 slow/fast-replica | sed 's|.*/||' | grep '^pvc-' | sort > replicas.txt
comm -23 replicas.txt live-pv.txt   # pvc-* replicas with no live PV
```

Check each hit's `lab:pvc` (command above) before destroying: an
intended undo copy of a just-deleted PVC shows up here too.

Then its [off-site](#off-site) copies, from the lab checkout (prune repacks;
B2 still holds the deleted data hidden until its 30-day lock ends):

```sh
mise run offsite snapshots --tag pvc=<ns>/<pvc> --compact
mise run offsite forget --prune <snapshot-id>...  # by id: a tag alone is no policy
```

## PBS on Garage {#pbs}

**How it works.** A PVE job backs up every VM except PBS (162) to the PBS
VM, whose datastore `proxmox-backups` is S3 in Garage (bucket
`proxmox-backups`, quota 300G) with a local cache disk. Incremental,
deduplicated, per-VM and per-file restore. Built in
[guests/README.md](build/guests/README.md#backups); component:
[Proxmox Backup Server](platform/pbs.md). PBS skips itself (it cannot restore
itself, and would back up its own chunk store), so its config is not backed up.

**Fleecing stays on.** In snapshot mode a guest's write to a block not yet
backed up waits until the old block is saved. Without fleecing that means
until PBS has it, so a busy `slow` pool stalls the guest's disk: etcd times out
and the Kubernetes API goes down shortly after 23:00. Fleecing saves the old
blocks to titan's `local` first; it needs free space there for whatever the
guests overwrite during the backup. A bandwidth limit is no substitute.

**Not client-side encrypted**: `pbs-s3` has no encryption key. Anyone with
the Garage key reads every VM disk.

**Schedule / retention.** In this order: prune must see the backup, GC is the
expensive one. PVE's job keeps all; pruning is PBS's alone.

| Job | Where | Schedule |
|--|--|--|
| Backup | PVE *Datacenter* -> *Backup*, snapshot mode, fleecing on `local`, exclude 162 | `23:00` daily |
| Prune | PBS datastore | `04:00` daily: last 3, d7 w4 m6 |
| GC | PBS datastore | `sun 05:00` |
| Verify | PBS datastore | `sat 22:00`, skip verified |

**Credentials.**

| What | Where |
|--|--|
| PBS -> Garage | `garage_pbs_key_id` / `garage_pbs_secret_key` in `secrets/vault.yml` |
| PVE -> PBS | token `backup@pbs!lab` (DatastoreBackup), stored in `/etc/pve/priv/storage/pbs-s3.pw` |
| PBS UI | Pocket ID; `root@pam` break-glass |

**Health check.** Nothing in VictoriaMetrics; PVE notifies failures to Telegram
(set up in the UI). PBS -> *Datastore* -> `proxmox-backups` -> *Content*
shows last snapshot and verify state per VM. On titan:

```sh
pvesm list pbs-s3 | tail
```

**Restore a VM.** UI: VM -> *Backup* -> pick -> *Restore*. Or on titan:

```sh
pvesm list pbs-s3 --vmid <id>
qm stop <id>                                                  # if it still exists
qmrestore pbs-s3:backup/vm/<id>/<timestamp> <id> --storage local --force 1
```

Single files: *Storage* `pbs-s3` -> *Backups* -> *File Restore*.

**Dead node.** PBS dies with titan; the backups are in Garage.

1. Reinstall the node ([machines/proxmox.md](build/machines/proxmox.md)),
   then `mise run machine-config`.
2. Only the PBS VM: `mise run guests apply -target=proxmox_virtual_environment_vm.pbs`.
   **Not** a full `guests apply` -- that would create the other VMs empty
   under the IDs the restores need.
3. Install PBS and re-add the S3 endpoint and datastore on the existing
   bucket, token, storage entry and jobs per
   [guests/README.md](build/guests/README.md#backups).
4. Restore the VMs as above.
5. `mise run guests plan` -- should now be close to a no-op.

**Restoring the Talos VM** rolls etcd back to 23:00. PVCs live on the NAS:
ones created since are orphans on `fast`, ones deleted since are PVs pointing
at nothing.

## Home Assistant's own backups {#ha-backups}

**How it works.** Home Assistant writes its own backups to the NAS share
`ha-backups` (dataset `slow/ha-backups`, with a quota) over SMB, as the
`ha-backup` service account. Application-level: restores a configuration into
a running Home Assistant, and survives PBS. Scheduled and encrypted inside the
appliance, not in this repo.

**Schedule / retention.** In Home Assistant: *Settings* -> *System* ->
*Backups*. Not recorded here. On top, the ZFS task on `slow/ha-backups` keeps
14 daily snapshots.

**Credentials.** The `ha-backup` SMB password, and Home Assistant's backup
encryption key. Without the key the backups are unreadable.

**Health check.** Nothing alerts. *Settings* -> *System* -> *Backups* shows the
last successful one; the share shows the files.

**Restore.** Into a running instance: *Settings* -> *System* -> *Backups* ->
pick -> *Restore*. Into a fresh one (e.g. a VM rebuilt from the image): copy
the `.tar` off the share, choose *Upload backup* at onboarding, give the key.
App specifics: [Home Assistant](workloads/home-assistant.md).

## Secrets repo {#secrets-repo}

**How it works.** `secrets/` is a submodule backed by the private GitHub repo
`Sojamann/homelab-secrets`. It holds everything the lab is built from that
cannot be public, encrypted:

| File | Committed | Unlocked by |
|--|--|--|
| `vault.yml` | yes, ansible-vault | `.vault-pass` |
| `proxmox-token.yml` | yes, ansible-vault | `.vault-pass` |
| `state/<layer>.tfstate` | yes, OpenTofu state encryption | `terraform_state_passphrase`, inside `vault.yml` |
| `.vault-pass` | **no** | -- |
| `guests-ssh-key`, `talosconfig`, `kubeconfig` | no | regenerated by their tofu layer |

The tofu state is the backup for everything tofu generated: Talos and
Kubernetes CAs, the OpenBao seal key, Pocket ID's encryption key and every
OpenBao value. Git history keeps every earlier version. Details:
[Access & secrets](access.md).

**Schedule / retention.** Every `mise run save`, kept forever. A commit is a
backup only once pushed: `mise run save` commits, `git push` carries the
submodule along.

**Credentials.** The `.vault-pass` file, and a GitHub login with access to
the private repo. **Losing the vault password makes the vault and every
state unreadable**, history included -- the passphrase is inside the vault.

**Health check.**

```sh
git -C secrets status -sb      # "ahead" means not on GitHub yet
git status -sb
```

**Restore** (lost laptop):

```sh
git clone --recurse-submodules git@github.com:Sojamann/homelab.git
cd homelab
# put the vault password at secrets/.vault-pass, mode 0600
mise run cluster plan    # proves vault + state decrypt
# talosconfig/kubeconfig come back with the next `mise run cluster apply`
```

## etcd snapshots {#etcd-snapshots}

**How it works.** By hand, before a Talos or Kubernetes upgrade (see
[Maintenance](maintenance.md)). The file lands wherever you ran the command.
Not scheduled, not kept anywhere in particular. The cluster is mostly
rebuildable without it: tofu state + the apps repo + the NAS snapshots.

```sh
talosctl -n talos-cp-1.<lab_domain> etcd snapshot ./etcd-$(date +%F).snapshot
```

**Credentials.** `secrets/talosconfig`. The snapshot itself contains every
Kubernetes Secret in clear: keep it out of the repo.

**Restore.** Onto a control plane whose etcd is not yet bootstrapped:

```sh
talosctl -n talos-cp-1.<lab_domain> bootstrap --recover-from=./etcd-<date>.snapshot
```

The cluster layer bootstraps etcd itself on apply, so this has to happen
before that resource runs. Untested here; upstream:
[Talos disaster recovery](https://www.talos.dev/latest/advanced/disaster-recovery/).

## Off-site (B2) {#off-site}

**How it works.** A root cron job on the NAS runs
`machines/truenas/offsite.sh`
daily at 02:00: restic, from its container image, into one repo at
`<bucket>/restic` in B2. Built in
[machines/truenas.md](build/machines/truenas.md#off-site).

- **Files** (`k8s-csi`, `ha-backups`, each `users/<name>/files`): from an
  `@offsite` snapshot it takes and destroys, mounted as `/data/<dataset>`
  in the repo.
- **zvols** (`slow/fast-replica/*`): the newest replication snapshot,
  `zfs send` (non-raw) as one file, `/<pvc-uuid>.zfs`, tagged
  `pvc=<ns>/<pvc>` from `lab:pvc`. restic dedups the stream, so a
  daily run uploads only what changed. A new `fast` PVC is picked up by
  itself, unless listed in `SKIP_PVCS`.

**Not off-site, on purpose.** Zot (`OFFSITE_EXCLUDE`): the images are
rebuilt and pushed again. VMSingle and VictoriaLogs (`SKIP_PVCS` in the
script, by `lab:pvc`): history only, and the bulk of the zvols, rewritten
daily -- most of every upload and of the locked storage. PBS's datastore (`slow/garage`): every VM it holds
is rebuilt from tofu, and Home Assistant restores from its own backups,
which are off-site. Time Machine: the Mac is the primary copy.

**Retention.** restic keeps 30 dailies and 12 monthlies per path. It counts
days that have a snapshot, not calendar days, so a deleted PVC's last copies
never age out: forget them by hand (*Removing an app*). The bucket adds a floor: **Object
Lock, Compliance, 30 days** on every upload, and a lifecycle rule deleting
hidden versions after 30 days. Nothing -- a prune, the NAS's key, the B2
account -- removes a version younger than 30 days. Anything uploaded is
billed for at least that long.

**Keys.** `b2_offsite_*` and `restic_offsite_password` in
`secrets/vault.yml`, copied into `/mnt/slow/offsite/env` on the NAS. Without
the restic password the repo is unreadable: second copy in the password
managers.

**Health check.** `NasOffsiteStale` (see [Monitoring](monitoring.md#alerts)):
the script writes its timestamp only when every dataset and zvol made it.
By hand, from the workstation:

```sh
mise run offsite snapshots --latest 1
mise run offsite check
```

**Restore.** On the NAS (rebuilt: install steps 1-3 of
[machines/truenas.md](build/machines/truenas.md#off-site) first), as root:

```sh
set -a; . /mnt/slow/offsite/env; set +a
IMAGE=$(sed -n 's/^IMAGE=//p' /mnt/slow/offsite/offsite.sh)
r() { docker run --rm -i -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e RESTIC_PASSWORD -e RESTIC_REPOSITORY -v /mnt/slow:/mnt/slow "$IMAGE" "$@"; }
r snapshots --latest 1
```

- *A file dataset* -- `latest:<path>` restores the contents, not the
  `/data/...` around them. On a rebuilt NAS straight into the empty dataset;
  otherwise into a scratch directory, then as in
  [ZFS snapshots](#zfs-snapshots), *Restore a `bulk` PVC*, with it as source:
  ```sh
  r restore latest:/data/k8s-csi --path /data/k8s-csi --target /mnt/slow/k8s-csi
  ```
- *A zvol*, back to a zvol with its old name and `lab:pvc`; from there the
  [`fast` restore](#zfs-snapshots) as for a lost pool:
  ```sh
  r snapshots --latest 1 --tag pvc=<ns>/<pvc>  # its /pvc-<uuid>.zfs
  zfs create slow/fast-replica-old             # once
  r dump --path /pvc-<uuid>.zfs latest /pvc-<uuid>.zfs | zfs recv -u slow/fast-replica-old/pvc-<uuid>
  zfs set lab:pvc=<ns>/<pvc> slow/fast-replica-old/pvc-<uuid>
  ```
  `-old`, not `slow/fast-replica`: the replication task recreates that one
  and fails on a dataset it does not share a snapshot with.

Tested: a zvol through B2 back to `zfs recv`, `cmp`-identical to its source.
Drilled 2026-11-30: Vaultwarden's zvol from B2 into a scratch `fast` PVC, app
up on a drill hostname, login and a vault item OK. A drill PVC alive at 02:00
goes off-site and is locked 30 days: tear down same day.
