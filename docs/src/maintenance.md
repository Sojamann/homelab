# Maintenance

What to check, how updates arrive, and how to upgrade the pieces that do not
update themselves. Most of the lab tells you when something is wrong
([Monitoring](monitoring.md)); the items here are what nothing alerts on.

## Updates: Renovate {#renovate}

[Renovate](https://docs.renovatebot.com) opens a PR per available update, both
in this repo and in `flux/` -- each repo has its own `renovate.json`. The PR
is the notification; the "Dependency Dashboard" issue lists everything
outstanding.

| Repo | Merging means |
|--|--|
| homelab (this one) | the pin changes only -- applying it is still `mise run <layer>` |
| homelab-apps (`flux/`) | deploying: Flux reconciles `main` |

- A release is proposed once it is **3 days old** (immediately where the
  registry has no release date, as with ghcr.io charts).
- The **`flux` submodule pointer** is the exception: Renovate commits it
  straight to `main` whenever homelab-apps moves, since Flux reads that repo
  directly and the pointer is only a record. Its branch is rebased whenever
  `main` moves, so a stale bump cannot rewind a pointer set by hand. The
  `secrets` pointer is never touched -- it moves only through `mise run save`.
- **Tofu providers and modules** are batched into one `terraform` PR, opened
  Monday mornings.
- **Talos and Kubernetes** get one PR per minor, since they upgrade one minor
  at a time (see below).
- **Nextcloud** gets one PR per major: it cannot skip one. Merge them in
  order, one at a time -- see [Nextcloud](workloads/nextcloud.md#admin).
- **Immich**'s server and ML images bump together in one PR; they must match.
  Read the release notes first -- see [Immich](workloads/immich.md#admin).
- **ExcaliDash**'s backend and frontend bump together in one PR: one
  release, one tag. The backend's tag is in two lines (init container and
  main) -- see [ExcaliDash](workloads/excalidash.md#gotchas).
- **Forgejo** stays on its LTS line; its tag is in two lines (init
  container and main) -- see [Forgejo](workloads/forgejo.md#admin).
- **Images in our own Zot registry** are skipped; `mise run image` pushes and
  bumps those (see [Zot](platform/zot.md)).

Versions held in tofu `locals` are invisible to Renovate unless annotated on
the line above:

```hcl
# renovate: datasource=helm depName=cilium registryUrl=https://helm.cilium.io/
cilium_version = "1.20.3"
```

The same comment pins Grafana plugins in `flux/` chart values, above a
`- <plugin-id>@<version>` line, with `datasource=custom.grafana-plugins
depName=<plugin-id>` (`flux/renovate.json`). It reads the grafana.com catalog,
which Grafana installs from; GitHub releases reach it days later, and a pin
ahead of the catalog stops Grafana from starting.

And it pins GitHub raw URLs (the chart rules victoria-metrics-k8s-stack
fetches), above a `url: https://raw.githubusercontent.com/<owner>/<repo>/<tag>/...`
line, with `datasource=github-tags depName=<owner>/<repo>`.

Datasources in use: `helm`, `docker` (OCI charts), `github-releases`,
`github-tags`, `custom.grafana-plugins`. A CNPG `Cluster`'s `imageName:` is picked up by a
regex manager in `flux/renovate.json`. Add
`extractVersion=^v(?<version>.+)$` when upstream tags carry a `v` the pin does
not.

GitHub Actions are pinned by commit SHA with the tag in a comment; Renovate
bumps both. A push to `main` (a merged PR, a flux pointer bump) rebuilds this
site via `.github/workflows/docs.yml`; a broken link fails it.

Not covered by Renovate: TrueNAS itself, OS packages on Proxmox, PBS and the
routers ([`mise run update`](#patches)), Home Assistant (updates itself from
its UI).

## Checklist

### NAS {#nas}

- check for updates
- check on storage health (scrub + SMART results -- SMART tests are not set up
  yet, see [Storage](storage.md#admin))
- check on growth of datasets (`NasPoolFull` warns at 80%)
- check snapshot tasks ran (*Data Protection* -> *Periodic Snapshot Tasks*),
  occasionally test-restore a file ([ZFS snapshots](backups.md#zfs-snapshots))
- apps (`machines/truenas/apps/`): after merging a Renovate bump, edit the app
  in TrueNAS and set the new tag -- nothing applies it automatically
- `machines/truenas/offsite.sh`: after a Renovate bump of its restic image or
  any edit, copy it to `/mnt/slow/offsite/` again

### Backups {#backups}

- `fast` snapshots and replica: `NasSnapshotStale` is the check, pushed; by
  hand see [ZFS snapshots](backups.md#zfs-snapshots), *Health check*
- PBS: PBS -> *Datastore* -> `proxmox-backups` -> *Content*: last snapshot per
  VM from last night, verify state OK. Nothing alerts on a failed job.
- Home Assistant: *Settings* -> *System* -> *Backups* shows a recent one.
- off-site: `NasOffsiteStale` is the check; now and then `mise run offsite
  check` and a test restore of one zvol ([Off-site](backups.md#off-site), *Restore*)
- `git -C secrets status -sb` -- nothing "ahead" (not pushed is not backed up)
- after removing an app for good, destroy its replicas on `slow/fast-replica`
  -- see [ZFS snapshots, *Removing an app*](backups.md#zfs-snapshots)

### Proxmox {#proxmox}

- monthly: [`mise run update`](#patches) -- Proxmox, PBS, `vpn`, `pi`
- check backup jobs succeeded

### Certificates

Nothing watches renewals. Once in a while:

```sh
kubectl -n gateway get certificate wildcard-app      # the app. wildcard
```

and check the expiry in a browser on the Proxmox, PBS and TrueNAS UIs. See
[Networking, *cert-manager*](networking.md#cert-manager).

### Yearly: re-drill restores {#drill}

Once a year, actually restore something per route on
[Backups & restore](backups.md):

- [ZFS snapshots](backups.md#zfs-snapshots) -- the drill in a throwaway
  namespace (`fast` and `bulk`, in place and from the replica), or one real
  app into a scratch PVC
- [PBS](backups.md#pbs) -- restore a VM to a spare id, boot it, delete it
- [Home Assistant's own backups](backups.md#ha-backups) -- the key still
  decrypts the newest one
- [Secrets repo](backups.md#secrets-repo) -- a fresh clone with only
  `.vault-pass` gets to `mise run cluster plan`
- [etcd snapshots](backups.md#etcd-snapshots) -- at least that one can be
  taken
- [Recover from zero](recover-from-zero.md) -- reread it against what the lab
  is now

Every route whose date says *never* is the first in line.

## Host patches {#patches}

`machine-config/update.yml` patches every host in the inventory with
`apt dist-upgrade`, in this order:

1. **PBS** -- waits until no PBS task runs, patches, reboots if needed.
2. **Routers**, one at a time: `vpn`, then `pi`. Each reboots if needed and
   must report tailscale `Running` before the next goes down, so the tailnet
   always has a way in.
3. **Proxmox** -- patches and re-applies the subscription-nag patch. A reboot
   takes every guest down, so it is **opt-in**: with `reboot_ok`, the run
   first asserts `pi` is up, then waits for every on-boot guest to run again.

```sh
mise run update -- --check              # pending packages + reboots, no changes
mise run update                         # patch; Proxmox reboot deferred
mise run update -- -e reboot_ok=true    # ...and reboot titan if a kernel waits
mise run update -- -e upgrade_reboot=false   # patch all, reboot nothing
```

With `upgrade_reboot=false` each host that wants a reboot says so instead; a
later plain run takes them, routers one at a time. Patching without a reboot
still restarts upgraded services -- a `tailscale` update blips that router.

"Needs a reboot" is `/var/run/reboot-required` or a newer installed kernel of
the running flavour -- Debian does not always write the file.

**A stuck apt fails the run**: the cache refresh after 5 minutes, the upgrade
after 30 (`upgrade_cache_timeout`, `upgrade_timeout`). The usual cause is the
host's DNS -- check `/etc/resolv.conf`. Ansible gives up but the process on the
host may keep the apt lock; `ps -o pid,args -C apt-get,python3` finds it, and
killing it is safe while it is only `apt update` (no `dpkg` running).

**Patches only.** Each host's release is pinned (`os_release` in the
inventory); a run on a host whose release moved fails. A major (PVE 9 -> 10,
PBS, Ubuntu 24.04 -> 26.04, Raspberry Pi OS) is by hand: read the release
notes, run the vendor's pre-check (`pve9to10` and the like), switch repos,
upgrade, then bump `os_release`. Routers one at a time, Proxmox last.

## Talos upgrades {#talos}

- check GitHub releases for breaking/relevant changes
- minor versions: upgrade only to the next adjacent one (patches are fine)
- control-plane nodes first, one at a time, then workers
- Kubernetes is upgraded separately, check the support matrix first
- bump `talos_version` in the guests layer too (no changes are expected, it
  only swaps the downloaded image -- just drag it along)
- bump `talosctl` in `mise.toml` to the new minor -- an older client rejects a
  newer node

**`--preserve` is mandatory on a single control plane.** Without it the
upgrade wipes `EPHEMERAL` and removes the node from etcd -- which on one node
is the whole cluster. See [Talos / Kubernetes](platform/talos.md).

```sh
# 1. etcd snapshot beforehand (plaintext of every Secret: keep it out of git;
#    the repo-root ./db.snapshot is gitignored)
talosctl -n talos-cp-1.<lab_domain> etcd snapshot ./db.snapshot

# 2. select node to update
NODE='talos-cp-1.<lab_domain>'

# 3. get current server version
talosctl -n "$NODE" version --short

# 4. verify schematic ids of the stages match and grab it,
#    since the new version must be deployed with the same one
SCHEMATIC="$(mise run cluster output -raw talos_schematic_id)"
[ "$SCHEMATIC" = "$(mise run guests output -raw talos_schematic_id)" ] \
    && echo match || echo MISMATCH

# 5. upgrade (in this example 1.13.11); --drain=false: see Talos gotchas
talosctl -n "$NODE" upgrade --preserve --drain=false \
    --image factory.talos.dev/nocloud-installer/"$SCHEMATIC":v1.13.11

# 6. verify before moving to the next node
talosctl -n "$NODE" health
kubectl get node   # SchedulingDisabled after a failed drain: kubectl uncordon
talosctl -n "$NODE" version --short

# 7. once all nodes are done: kubernetes upgrade (below)

# 8. only now record it: merge the Renovate PRs (cluster + guests), then
#    apply -- the plan should show the installer image and nothing that rolls
mise run cluster plan
```

## Kubernetes upgrades {#kubernetes}

- check the Talos support matrix -- the running Talos version must support the
  target Kubernetes
- read the Kubernetes changelog "Urgent Upgrade Notes" + removed/deprecated
  APIs
- check deprecated API usage before upgrading
  (`kubectl get --raw /metrics | grep apiserver_requested_deprecated_apis`)
- check Helm charts/controllers (Cilium, Flux, CSI drivers, etc.) support the
  new version
- minor versions: one at a time (no skipping), patches are fine
- after the upgrade: bump `kubernetes_version` in `cluster/cluster_nodes.tf`
  and `kubectl` in `mise.toml` (kubectl supports +/-1 minor skew), then
  `mise run cluster plan` -- should be a no-op on the nodes

```sh
# 1. etcd snapshot beforehand
talosctl -n talos-cp-1.<lab_domain> etcd snapshot ./db.snapshot

# 2. pick any one control-plane node -- unlike the Talos upgrade this is
#    cluster-wide, the node is only the entry point, run it once
NODE='talos-cp-1.<lab_domain>'

# 3. dry run shows what changes (images, removed APIs)
talosctl -n "$NODE" upgrade-k8s --to <version> --dry-run

# 4. upgrade (rolls control plane, then kubelets on all nodes)
talosctl -n "$NODE" upgrade-k8s --to <version>

# 5. verify
kubectl get nodes -o wide
talosctl -n "$NODE" health
```

## Other upgrades

- **Flux** is pinned twice: the flux-operator chart and
  `distribution.version` in the FluxInstance. Bump both together, then
  `mise run platform apply`. See [Flux](platform/flux.md).
- **Gateway API CRDs and Cilium** are pinned against each other -- see
  [Talos / Kubernetes](platform/talos.md).
- **DHS's `pg_dump` image** tracks the DHS server's postgres major. Bump both
  together -- see [DHS](workloads/dhs.md).
- **Nextcloud's Postgres** is the CNPG image of its `Cluster`. A major is an
  in-place CNPG upgrade -- see [Nextcloud](workloads/nextcloud.md#admin).
- **Immich's Postgres** is `<postgres>-<vectorchord>` in its `Cluster`.
  Immich updates the extension itself; a Postgres major is an in-place CNPG
  upgrade -- see [Immich](workloads/immich.md#admin).
- **App images with migrations** (Vaultwarden, Pocket ID, ...) are not undone
  by reverting the tag; the way back is a restore. Check the app's page before
  merging a major.
