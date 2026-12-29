# Beanie

## What it's for

How many coffees are left in the bean container: every coffee subtracts a
dose, weighing the container sets the amount straight. Built in the private
repo `beanie`.

## Access

- **URL:** `https://beanie.<app_domain>`
- **Reachability:** LAN and tailnet, like everything behind the gateway. Not
  public. See [Networking](../networking.md).
- **Login:** none. Reachability is the only guard, for the booking endpoint
  `POST /api/coffee` too.

## Where it runs

Namespace `beanie`, one Deployment, Flux Kustomization `beanie`. Image
`registry.<app_domain>/beanie` from [Zot](../platform/zot.md).
Wiring: [Build guide: Beanie](../build/flux/docs/beanie.md).

**Network policy.** One `CiliumNetworkPolicy`:

| In | Out |
|--|--|
| Gateway (`ingress` entity) on 3000 | kube-dns 53 |

Nothing else: no SSO, no internet, no LAN. Background:
[Networking, *App network policies*](../networking.md#app-network-policies).

## Data

One `bulk` PVC, `beanie-data` (1Gi, a label -- NFS directory, not enforced),
mounted at `/data`. It holds only `beanie.db` (+ `-wal`, SQLite, WAL): the
settings and the log of coffees and weighings. **State.** Deleting an entry in
the app hides it; the row stays, marked `deleted_at`.

Not state: the manifests. No secrets.

## Backup & restore

Covered by [ZFS snapshots](../backups.md#zfs-snapshots) on `slow/k8s-csi`:
24 hourly + 30 daily, and [off-site](../backups.md#off-site). The app has no
export, so these are the only backups. A ZFS snapshot is atomic, so db and
`-wal` are caught together.

**Restore.** The generic [ZFS restore](../backups.md#zfs-snapshots) of a
`bulk` PVC. Find its directory:

```sh
kubectl get pv $(kubectl -n beanie get pvc beanie-data -o jsonpath='{.spec.volumeName}') \
  -o jsonpath='{.spec.csi.volumeAttributes.share}'
```

Then:

```sh
flux suspend kustomization beanie
kubectl -n beanie scale deploy/beanie --replicas=0
# on the NAS: copy from .zfs/snapshot/<snap>/<pvc-dir>/ back into /mnt/slow/k8s-csi/<pvc-dir>/
flux resume kustomization beanie
```

**Verify.**

```sh
kubectl -n beanie rollout status deploy/beanie   # /healthz runs a query
```

Then open the page: the history ends with the coffees you expect. If the
count is off, weigh the container.

## Admin

**Config.** Only `ORIGIN`, the public URL that form actions are CSRF-checked
against. No secrets, so no ExternalSecret.

**Updates.** The tag is pinned. A release is a `v*` tag in the app repo,
`mise run release` there, then `mise run image beanie <version>` here, which
pushes it to Zot and bumps `image:` in `apps/beanie/server.yaml`. Migrations
run on start, so a bump is not undone by reverting the tag -- the way back is
a [restore](#backup--restore). Zot allows anonymous pulls, so there is no pull
secret.

## Gotchas

- **Never scale past one replica.** SQLite on NFS holds only because there is
  one pod on one node over NFSv4.1 with its own locking. `Recreate` for the
  same reason.
- **`ORIGIN` must match the URL**, or every form post fails the CSRF check.
- **Don't override the image's command.** It starts `server.js`; with
  `node build`, a booking without an `Origin` header (Home Assistant, `curl`)
  answers 403.
- **`/` redirects to `/start`** until the first weighing, and booking answers
  409 until then.
