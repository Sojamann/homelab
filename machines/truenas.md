# TrueNAS (manual)

The NAS. Done by hand in the UI and stays that way. Build it before the
Proxmox nodes: where guest disks live is baked in at node install.

How it is used and restored: [TrueNAS](../docs/src/platform/truenas.md),
[Storage](../docs/src/storage.md), [Backups](../docs/src/backups.md).

## Hardware

`UGREEN NASync DXP4800 GT`, 4-bay, running TrueNAS instead of UGOS.

- 4 bays, 2 populated -- 2x 4TB HDD, one mirror vdev, 4TB usable
- 2 M.2 NVMe slots, both populated -- 2x 1TB, one mirror vdev, ~950GB usable
- onboard 64GB eMMC (`mmcblk0`) -- TrueNAS boot pool, replaces UGOS. Its
  hardware boot partitions `mmcblk0boot0/1` (4 MiB each, read-only) show up
  as 2 unassigned SSDs -- expected, never add them to a pool
- 2x 10GbE, **both in use** -- one per VLAN, not bonded: different networks,
  not more bandwidth, so no LACP
- Static `10.212.2.150` on Trusted, below the physical range `.151-.159` and
  above the DHCP pool which stops at `.149`
- Static `10.212.4.150` on k8s (VLAN 40) -- the storage interface. NVMe/TCP and
  the TrueNAS API both arrive here, so neither crosses the router

**Disable the watchdog in the BIOS first** (`CTRL+F12`). UGOS pets it from
userspace, TrueNAS does not -- the box reboots every few minutes, installer
included.

## First Setup

0. install TrueNAS with the installer
1. login to the web ui on the DHCP address (https!)
2. set the initial password for `truenas_admin`
3. run updates
4. *Network* -> *Interfaces* -> first interface: DHCP off, alias
   `10.212.2.150/24`, gateway `10.212.2.1`, nameserver `10.212.2.1`
   - **Test Changes** -> reconnect on `https://10.212.2.150` -> **Save Changes**
     there, within 60s, or it rolls back
   - if it comes up in `10.212.0.x`, the switch port is not in Trusted --
     fix the port profile (untagged VLAN 20) first
5. login to the web ui on the new ip
6. second interface: DHCP off, alias `10.212.4.150/24`, **no gateway and no
   nameserver** -- TrueNAS has one default route and it stays on Trusted;
   everything using this interface is on the same `/24`
   - switch port untagged VLAN 40
   - Test Changes and Save from the Trusted address. Doing this one second is
     what keeps it from locking you out
7. get a certificate for the domain: *Credentials* -> *Certificates*
   - add ACME DNS credentials
   - add a CSR, e.g. `lab-csr`, with **four names**: `nas.<lab_domain>`,
     `nas-k8s.<lab_domain>`, `s3.<lab_domain>`, `s3-k8s.<lab_domain>`. One
     certificate serves both interfaces and [Garage](#s3-garage). democratic-csi
     verifies `nas-k8s` -- a missing SAN there is a driver that cannot talk to
     the NAS. SANs are fixed per CSR: adding a name means a new CSR and order
   - on the CSR: order certificate
   - *System* -> *General* -> *GUI* -> set it as the UI certificate
8. login to the TrueNAS ui through the dns record
   - the `nas.<lab_domain>` and `nas-k8s.<lab_domain>` A records are written by
     [network](../network/README.md), not by hand
9. bind the services (below) -- everything but the API stays on Trusted
10. create an `admin` user with sudo, use it instead of `truenas_admin`
11. configure alert delivery, and **send a test alert**

## Creating Pools

| Pool   | Media | Layout           | Redundancy | Holds                      |
|--------|-------|------------------|------------|----------------------------|
| `fast` | NVMe  | mirror, 2x 1TB   | 1 disk     | k8s PVCs                   |
| `slow` | HDD   | mirror, 2x 4TB   | 1 disk     | backups, tofu state        |

Per pool, after creation:

```sh
zpool get ashift fast          # must be 12 -- verify, do not assume
zpool set autoexpand=on fast
zfs set atime=off fast
zfs set compression=lz4 fast
```

Infos:
- grow `slow` by adding a **second mirror vdev** (2 free bays, 8TB usable),
  never by widening one
- ~4TB usable on `slow`, stay under 80% -> ~3.2TB
- no reservations; quotas only on `time-machine`, `ha-backups` and `garage`

Scrub tasks -- both pools, *Data Protection* -> *Scrub Tasks*:

- schedule **weekly**, threshold **30 days** -> scrubs monthly, catches up if
  the box was off on the due day

SMART tests -- **not set up yet**. Intended: short weekly, long monthly, all
four drives.

## Creating Users

All local, no directory service. Created and removed by hand.

- `admin` -- daily driver for UI and shell, in `builtin_administrators`
- `ha-backup` -- service account for `slow/ha-backups`, own group, `nologin`,
  no home dataset, not in `builtin_administrators`
- one user per person, each in its **own dedicated group**
- the user, the group, the `slow/users/<name>` dataset and the SMB share are
  one unit -- same name, created together

Rules:

- keep `builtin_administrators` to `admin` + the built-in, nothing else
- do daily work as your own user, not as `admin`

## Creating Datasets

```
slow/
├── k8s-csi/         the NFS share root, one subdirectory per PV
│   ├── memos/       a static PV, made by hand -- see below
│   ├── nextcloud/   likewise
│   └── immich/      likewise
├── garage/          S3, see S3 (Garage)
│   ├── meta         metadata DB
│   └── data         object blocks
├── ha-backups/      Home Assistant's own backups, over SMB
├── node-exporter/   textfile metrics, see Monitoring
├── offsite/         the off-site script, its keys and cache, see Off-site (B2)
├── users/<name>/files/          the SMB share root
└── users/<name>/time-machine/   (optional) one Mac
```

`atime=off` and `compression=lz4` inherit from the pool roots; `sync=standard`
everywhere by leaving it alone. Create structure only -- permissions come after.

Nothing on `fast` is created here. democratic-csi makes its own datasets on the
first PVC and owns them entirely -- see [platform](../platform/README.md). They
inherit the pool-root properties above, which is the only reason those matter
for `fast`. Its snapshots and replica are set up after the first PVC exists:
[Snapshots of `fast`](#fast-snapshots).

`slow/k8s-csi` is created here, and that asymmetry is the second CSI driver:
csi-driver-nfs has no API to the NAS and no concept of a dataset. It mounts one
export and `mkdir`s a directory per PV inside it, so the dataset is made once,
by hand, and every `bulk` volume lives within it.

| Dataset                     | recordsize | compr | Snapshots         | Share / consumer        |
|-----------------------------|------------|-------|-------------------|-------------------------|
| `k8s-csi`                   | 128K       | lz4   | hourly (24h retention) + daily (30d retention), **not** recursive | NFS, the `bulk` StorageClass |
| `garage`                    | --         | lz4   | daily, **7d**, recursive | -- (children only), quota **1T** |
| `garage/meta`               | 16K        | lz4   | via `garage` task | Garage (LMDB)           |
| `garage/data`               | 1M         | lz4   | via `garage` task | Garage (blocks)         |
| `ha-backups`                | 1M         | lz4   | daily, **14d**    | SMB, Home Assistant     |
| `node-exporter`             | 128K       | lz4   | **none**          | node-exporter app (ro)  |
| `offsite`                   | 128K       | lz4   | **none**          | root only, `offsite.sh` |
| `users`                     | 128K       | zstd  | **none**          | -- (children only)      |
| `users/<name>`              | 128K       | zstd  | **none**          | -- (children only)      |
| `users/<name>/files`        | 128K       | zstd  | **none**          | SMB, per person         |
| `users/<name>/time-machine` | 1M         | lz4   | **none**          | SMB, TM preset + quota  |

Why the "none"s and the short one: [ZFS snapshots](../docs/src/backups.md#zfs-snapshots).
Setting them up:

- `garage` -- recursive, so `meta` and `data` stay consistent.
- `node-exporter` -- rewritten every minute, nothing worth keeping.
- `offsite` -- nothing to keep: script in the repo, keys in the vault, cache
  rebuilt from B2. Owner `root:root`, mode 700.
- `ha-backups` -- 1M because a backup is one multi-GB tar written straight
  through, and `lz4` is a near no-op on it.
- `k8s-csi` -- not recursive: the PVs under it are directories, not datasets,
  so one task on the one dataset is already every volume. And `lz4`, not the
  `zstd` the user datasets take -- PDFs and images are compressed already.

`k8s-csi` takes share type **Generic** (POSIX), owner `root:root`, not the SMB
preset -- nothing reaches it over SMB. Nothing below the root is set by hand:
the driver creates each PV directory and `chown`s it itself.

The exceptions are static `Retain` PVs, so no PVC delete can take them. The
driver does not create what it did not provision. Memos' attachments (see
[Memos](../docs/src/workloads/memos.md)):

```sh
mkdir /mnt/slow/k8s-csi/memos && chown 1000:1000 /mnt/slow/k8s-csi/memos
```

Nextcloud's files too (see [Nextcloud](../docs/src/workloads/nextcloud.md)),
owned by `www-data` (33) and not world-readable, or Nextcloud refuses it:

```sh
mkdir -m 0770 /mnt/slow/k8s-csi/nextcloud && chown 33:33 /mnt/slow/k8s-csi/nextcloud
```

Immich's photos too (see [Immich](../docs/src/workloads/immich.md)), as
upstream's rootless uid:

```sh
mkdir /mnt/slow/k8s-csi/immich && chown 1000:1000 /mnt/slow/k8s-csi/immich
```

Personal files live there, not in `users/<name>/files` -- that share stays as
the way to drop something on the NAS by hand. Do not keep the same files in
both.

ACLs -- both `users` levels created with the **SMB preset**:

`slow/users` (owner `root:root`):

| Principal                | Permission   |
|--------------------------|--------------|
| `owner@`                 | Full Control |
| `group@`                 | Traverse     |
| `builtin_administrators` | Full Control |
| `everyone@`              | Traverse     |

`slow/users/<name>` and `.../files` (owner `<name>:<name>`):

| Principal                | Permission   |
|--------------------------|--------------|
| `owner@`                 | Full Control |
| `builtin_administrators` | Full Control |

The parent's `everyone@ Traverse` lets users walk through without `ls`; the
child has no `everyone@` at all, so the walk stops there. A new child dataset
does **not** inherit the parent ACL -- set it on `files` explicitly and verify.

`ha-backups` takes the same shape one level up: SMB preset, owner
`ha-backup:ha-backup`, `owner@` and `builtin_administrators` Full Control, no
`everyone@`. The user, the group, the dataset and the share are one unit here
too -- it is just not a person.

### Snapshots of `fast` {#fast-snapshots}

Needs `fast/k8s-csi/vols`, so after the first `fast` PVC. Why it looks like
this: [ZFS snapshots](../docs/src/backups.md#zfs-snapshots).

1. *Cron Jobs* -> *Add*, user `root`, `5 * * * *` -- **before** the snapshot
   tasks, or the first snapshot blocks every PVC delete:
   ```sh
   zfs get -H -r -t snapshot -s inherited -o name democratic-csi:managed_resource fast/k8s-csi/vols | xargs -r -n50 zfs set democratic-csi:managed_resource=false; zfs get -H -r -s local -o name,value lab:pvc fast/k8s-csi/vols | while read n v; do d=slow/fast-replica/${n##*/}; zfs list "$d" >/dev/null 2>&1 && zfs set lab:pvc="$v" "$d"; done
   ```
2. *Periodic Snapshot Tasks*, both on `fast/k8s-csi/vols`, recursive, no
   excludes, schema `auto-%Y-%m-%d_%H-%M` (same as `k8s-csi`):
   hourly at `:00`, lifetime 1 day; daily at `00:00`, lifetime 30 days.
   Nothing on `fast` itself.
3. *Replication Tasks* -> *Add* -> *Advanced*:
   - transport *Local*, source `fast/k8s-csi/vols` only, recursive
   - destination `slow/fast-replica` -- **not** created by hand; the first run
     creates it, and an existing one fails for lack of a common snapshot
   - periodic snapshot tasks: the two above; *Run Automatically*
   - retention *Same as Source*
   - *Include Dataset Properties* **off**, *Encryption* **on** with *Inherit
     Encryption* -- TrueNAS refuses both together; the cron in step 1 copies
     `lab:pvc` instead
   - *Replication from scratch* **off** -- on a rebuilt `fast` it would wipe the
     replica
4. verify after a run:
   ```sh
   zfs list -r -o name,lab:pvc slow/fast-replica
   zfs get -H encryptionroot slow/fast-replica    # slow, not fast
   ```

## Shares and Services

**Service bind addresses** -- the k8s VLAN is untrusted and this box has an
interface in it, so nothing listens there without a reason. GUI addresses are
in *System* -> *General* -> *GUI*, the rest on each service:

| Service | Binds                                 | Why                          |
|---------|---------------------------------------|------------------------------|
| Web UI  | `10.212.2.150` **and** `10.212.4.150` | the API the CSI driver calls |
| SMB     | `10.212.2.150`                        | people, who are on Trusted   |
| SSH     | `10.212.2.150`                        | same                         |
| NVMe-oF | `10.212.4.150`                        | the cluster, nothing else    |
| NFS     | `10.212.4.150`                        | the cluster, nothing else    |
| Garage S3 `:3900`    | `10.212.2.150` **and** `10.212.4.150` | PBS on Trusted, pods on k8s |
| Garage admin `:3903` | `10.212.2.150`; k8s `/metrics` only   | you; VMAgent |
| node-exporter | `10.212.4.150:9100`             | VMAgent, see [Monitoring](#monitoring) |

The UI is the uncomfortable row: TrueNAS serves it and the API on one listener
and cannot split them, so the login page is reachable from k8s. Taken
knowingly -- the driver already holds a `FULL_ADMIN` key, so the API surface is
not new. What scopes it is the dedicated user and that the key is revocable.

**NVMe-oF** -- service on, one port: transport *TCP*, `10.212.4.150`, port
`4420`.
- **bound to the k8s address only** -- half the access control on a protocol
  with no authentication. The other half is `nvmeof-deny-cross-vlan` in
  [network](../network/README.md): Trusted can still route into the k8s VLAN
  even when the listener does not answer on Trusted
- create **no** subsystems and **no** namespaces; democratic-csi owns them
- ports are the exception -- the driver only attaches to existing port IDs.
  Read the numeric **ID** (not port) and put it in `truenas_nvmeof_port_id` in
  [platform/platform_democratic_csi.tf](../platform/platform_democratic_csi.tf).
- to move the listener later, **edit the port, do not recreate it** -- a `PUT`
  keeps the id, a recreate hands you a new one and the symptom is volumes that
  provision fine and never attach:
  ```
  curl -sX PUT -H "Authorization: Bearer $TRUENAS_API_KEY" \
    -H 'Content-Type: application/json' -d '{"addr_traddr": "10.212.4.150"}' \
    https://nas.<lab_domain>/api/v2.0/nvmet/port/id/1
  ```
  Anything currently attached drops when the address moves.
  ```
  curl -sH "Authorization: Bearer $TRUENAS_API_KEY" \
    https://nas.<lab_domain>/api/v2.0/nvmet/port
  ```
- needs TrueNAS **25.10+**. iSCSI stays **off**.

**SMB** -- one share per `users/<name>/files`, plus `ha-backups`.
- leave the **share ACL at default** -- effective access is the intersection of
  share and filesystem ACL; the dataset stays the single source of truth
- Purpose: **default share parameters**, except `time-machine`, which takes the
  Time Machine preset (macOS needs what it sets)
- Access Based Share Enumeration **on**, Browsable **on**
- Read Only off, Hosts Allow/Deny empty, Apple encoding off, Audit off

**NFS** -- export for the CSI driver
- **NFSv4 on**, v3 ownership model off -- v4 is what the driver mounts
  (`nfsvers=4.1`), and v3 would be a second, weaker way in

| Field                | Value               | Why                            |
|----------------------|---------------------|--------------------------------|
| Path                 | `/mnt/slow/k8s-csi` |                                |
| Networks             | `10.212.4.0/24`     | the k8s VLAN, nothing else     |
| Hosts                | empty               | Networks already scopes it     |
| Maproot User / Group | `root` / `root`     | `no_root_squash` -- see below  |
| Read Only            | off                 |                                |

Maproot root is the uncomfortable field. Two client-side operations run as
root: the driver `chown`ing each PV directory, and the kubelet `chown`ing the
mount root for `fsGroup`. Squashed, both fail as a volume that mounts cleanly
and a pod that cannot write.

So anything that can mount this is root on it, and what scopes that is
reachability -- the same trade as NVMe-oF, one protocol over. The difference is
what is behind it: documents here, VM disks there.

### API key for democratic-csi

A key inherits the privileges of the user it hangs off, so it gets its own.

1. *Credentials* -> *Users*: create `democratic-csi`, own group, no home
   dataset, shell `nologin`, no password. Not `admin` -- a dedicated user keeps
   the blast radius scoped, revocable and auditable.
2. Grant the roles. *Credentials* -> *Groups* -> **Privileges** -> *Add*:
   - Name: `democratic-csi`
   - Local Groups: `democratic-csi`
   - Roles: **`FULL_ADMIN`** (shown as *Full Admin*)
   - Web Shell / ssh access: off

   Full admin is the only option, not a shortcut. TrueNAS gates its REST API --
   the only API democratic-csi speaks -- on a privilege allowlist that only
   `FULL_ADMIN` produces (`middlewared/role.py`: *"Only non-stig FULL_ADMIN
   privilege can access REST endpoints"*). Anything narrower returns `403` on
   every call while looking correct in the UI. What still scopes this key is
   the dedicated user, no shell, no UI access and its own revocation.

3. *Credentials* -> *API Keys* -> **Add**, bound to that user. **Copy it now**
   -- it is shown once and cannot be read back.
4. Store as `truenas_api_key` in `secrets/vault.yml` (`ansible-vault edit`).
5. Verify, which also gets you the port **ID** for `nvmeof.ports`:
   ```
   curl -sH "Authorization: Bearer $TRUENAS_API_KEY" \
     https://nas.<lab_domain>/api/v2.0/nvmet/port
   ```
   `403` means the privilege is not `FULL_ADMIN`

No expiry unless the rotation is tracked somewhere: an expired key surfaces as
PVCs stuck in `Pending`.

Firewall paths from k8s: **none**. The two data paths and the API all land on
`10.212.4.150`, in the cluster's own network, so none of them crosses a zone
pair -- NFS adds a third listener there and still no rule.
`10.212.4.0/24` is default-deny outbound with no exceptions. The one policy
that touches this is `nvmeof-deny-cross-vlan`, keeping the other four networks
away from `10.212.4.150:4420` -- see [network](../network/README.md).

## Monitoring

node-exporter as a custom app, scraped by the cluster's VMAgent -- see
[Monitoring](../docs/src/monitoring.md#truenas). Same VLAN, no firewall rule.

1. *Apps* -> *Configuration* -> *Choose Pool*: `slow` -- never `fast`, which
   democratic-csi owns
2. dataset `slow/node-exporter`, preset **Generic** -- the textfile directory
3. *System* -> *Advanced* -> *Cron Jobs* -> *Add*, user `root`, every minute:
   ```sh
   zpool list -Hp -o name,size,alloc,free | awk '{printf "nas_zpool_size_bytes{pool=\"%s\"} %s\nnas_zpool_allocated_bytes{pool=\"%s\"} %s\nnas_zpool_free_bytes{pool=\"%s\"} %s\n",$1,$2,$1,$3,$1,$4}' > /mnt/slow/node-exporter/zpool.prom.tmp && mv /mnt/slow/node-exporter/zpool.prom.tmp /mnt/slow/node-exporter/zpool.prom
   ```
   node-exporter cannot see pool size; `mv` keeps it from reading half a file
4. *Cron Jobs* -> *Add*, user `root`, `*/10 * * * *` -- newest snapshot per
   watched dataset, for `NasSnapshotStale`:
   ```sh
   for d in fast/k8s-csi/vols slow/fast-replica slow/k8s-csi; do t=$(zfs list -Hp -t snapshot -o creation -s creation -d 1 "$d" | tail -1); [ -n "$t" ] && echo "nas_snapshot_newest_timestamp_seconds{dataset=\"$d\"} $t"; done > /mnt/slow/node-exporter/snapshots.prom.tmp && mv /mnt/slow/node-exporter/snapshots.prom.tmp /mnt/slow/node-exporter/snapshots.prom
   ```
5. *Apps* -> *Discover Apps* -> *Custom App* -> *Install via YAML*: paste
   [apps/node-exporter/compose.yaml](./truenas/apps/node-exporter/compose.yaml)
6. verify from Trusted:
   ```sh
   curl -s http://10.212.4.150:9100/metrics | grep -E '^(nas_zpool|nas_snapshot|node_zfs_zpool_state)'
   ```
   every pool with size, `state="online"` at `1`, one `nas_snapshot` per dataset

Pool state comes from node-exporter itself; SMART is not exported.

## S3 (Garage)

Generic S3 for the lab: one bucket per consumer. Garage plus a Caddy sidecar
for TLS, in [apps/garage/compose.yaml](./truenas/apps/garage/compose.yaml).
Garage listens on loopback only; Caddy owns the ports (table above).

On the NAS, not in k8s: PBS restores the cluster's VMs, so its path must not
need the cluster.

Install:

1. datasets `slow/garage`, `meta`, `data` per [the table](#creating-datasets);
   quota 1T on `slow/garage`; snapshot task daily, recursive, 7d
2. CSR with the `s3` SANs, see [First Setup](#first-setup)
3. *Install via YAML*: paste the compose file, filling `<placeholders>` from
   `secrets/vault.yml` (`garage_*`), `<lab_domain>`, and `<cert>` -- the
   name in `/etc/certificates/`
4. *Cron Jobs*, `root`, weekly -- Caddy does not watch the cert files:
   ```sh
   docker exec ix-garage-caddy-1 caddy reload --force --config /etc/caddy/Caddyfile
   ```
5. layout, once:
   ```sh
   alias garage='docker exec ix-garage-garage-1 /garage'
   garage status                                   # node id
   garage layout assign -z nas -c 1T <node-id>
   garage layout apply --version 1
   ```

A consumer (region `lab`, path-style, `https://s3[-k8s].<lab_domain>:3900`):

```sh
garage bucket create <name>
garage bucket set-quotas <name> --max-size <size>
garage key create <name>                          # shown once
garage bucket allow --read --write <name> --key <name>
```

Never `--owner`. Key into `secrets/vault.yml` as `garage_<name>_key_id` /
`garage_<name>_secret_key`, which is what `mise run s3 <name> <aws s3 args>`
reads; k8s consumers get it via platform at `kv/<ns>/<app>/s3`.

| Bucket | Quota | Consumer |
|--------|-------|----------|
| `proxmox-backups` | 300G | PBS datastore, see [PBS](../docs/src/backups.md#pbs) |

## Off-site (B2) {#off-site}

restic into B2, daily, by a root cron job. Why and what:
[Off-site](../docs/src/backups.md#off-site).

0. B2, once: a private bucket with **Object Lock** on; *Object Lock* ->
   default retention **Compliance, 30 days**; *Lifecycle Settings* -> keep
   prior versions **30 days**; an application key on that bucket only. Keys,
   endpoint, bucket and a new `restic_offsite_password` (`openssl rand -base64
   32`, second copy in the password managers) into `secrets/vault.yml`, then
   from the workstation: `mise run offsite init`.
1. dataset `slow/offsite`, preset **Generic**, per [the table](#creating-datasets);
   then in a root shell:
   ```sh
   chmod 700 /mnt/slow/offsite && mkdir /mnt/slow/offsite/cache
   ```
2. [offsite.sh](./truenas/offsite.sh) to `/mnt/slow/offsite/offsite.sh`, and
   `/mnt/slow/offsite/env`, mode 0600, from `secrets/vault.yml`:
   ```sh
   AWS_ACCESS_KEY_ID='<b2_offsite_key_id>'
   AWS_SECRET_ACCESS_KEY='<b2_offsite_app_key>'
   RESTIC_PASSWORD='<restic_offsite_password>'
   RESTIC_REPOSITORY='s3:https://<b2_offsite_endpoint>/<b2_offsite_bucket>/restic'
   OFFSITE_EXCLUDE='<zot's PV>'
   ```
   Sourced by bash, so single-quoted (unlike the vault). All root-only:
   ```sh
   chown -R root:root /mnt/slow/offsite
   chmod 700 /mnt/slow/offsite/cache /mnt/slow/offsite/offsite.sh
   chmod 600 /mnt/slow/offsite/env
   ```
   `<zot's PV>`: `kubectl -n zot get pvc zot-data -o jsonpath='{.spec.volumeName}'`.
   A recreated Zot PVC gets a new one; until it is updated, Zot is backed up
   too -- fails safe.
3. *Cron Jobs* -> *Add*, user `root`, `0 2 * * *` -- after the 00:00 daily
   snapshots:
   ```sh
   bash /mnt/slow/offsite/offsite.sh
   ```
4. *Run Now* once, then from the workstation:
   ```sh
   mise run offsite snapshots --latest 1
   curl -s http://10.212.4.150:9100/metrics | grep nas_offsite
   ```

After a Renovate bump of the restic image or any change to the script: copy
it to the NAS again.
