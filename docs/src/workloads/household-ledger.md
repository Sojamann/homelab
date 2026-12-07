# Household ledger

## What it's for

The household's shared expenses: who paid what, the split, and who owes whom.
Built in the private repo `household-ledger` (same stack as the
[supplement tracker](supplement-tracker.md)).

## Access

- **URL:** `https://ledger.<app_domain>`. LAN and tailnet; not public. See
  [Networking](../networking.md).
- **Login:** Pocket ID only (generic OIDC, code flow + PKCE). Login needs
  `admins` or `household` in the `groups` claim (`OIDC_ALLOWED_GROUPS`);
  `admins` are admins (`OIDC_ADMIN_GROUPS`), recomputed at every login. The
  app keeps its own session (90 days idle).
- **Revoking someone:** removing them from the group takes effect only at
  their next login. For immediate effect, an admin sets them inactive in the
  app.
- **Break-glass:** none. With Pocket ID down there is no way in; the data is
  safe on its volume.

## Where it runs

Namespace `household-ledger` (Pod Security `restricted`, enforced), one
Deployment, Flux Kustomization `household-ledger`. Image
`registry.<app_domain>/household-ledger` from [Zot](../platform/zot.md).
Wiring: [Build guide: Household ledger](../build/flux/docs/household-ledger.md).

**Network policy.** One `CiliumNetworkPolicy`, allow-lists both ways:

| In | Out |
|--|--|
| Gateway (`ingress` entity) on 3000 | kube-dns 53; Pocket ID through the Gateway (rule on the Pocket ID pod, 1411) |

Nothing else: no internet, LAN, NAS or other namespaces. Background:
[Networking, *App network policies*](../networking.md#app-network-policies).

## Data

One `bulk` PVC, `household-ledger-data` (1Gi, a label -- NFS directory, not
enforced), mounted at `/data`. It holds only the SQLite db (+ `-wal`): members,
entries, categories, recurring templates, sessions. **State.**

Not state: the manifests, the Pocket ID client (OpenBao,
`kv/household-ledger/app`).

## Backup & restore

Covered by [ZFS snapshots](../backups.md#zfs-snapshots) on `slow/k8s-csi`:
24 hourly + 30 daily. The CSV export in the app is a convenience, not a
backup -- it cannot be imported.

**Restore.** The generic [ZFS restore](../backups.md#zfs-snapshots) of a
`bulk` PVC. Find its directory:

```sh
kubectl get pv $(kubectl -n household-ledger get pvc household-ledger-data -o jsonpath='{.spec.volumeName}') \
  -o jsonpath='{.spec.csi.volumeAttributes.share}'
```

Then:

```sh
flux suspend kustomization household-ledger
kubectl -n household-ledger scale deploy/household-ledger --replicas=0
# on the NAS: copy from .zfs/snapshot/<snap>/<pvc-dir>/ back into /mnt/slow/k8s-csi/<pvc-dir>/
flux resume kustomization household-ledger
```

**Verify.**

```sh
kubectl -n household-ledger rollout status deploy/household-ledger   # /healthz runs a query
```

Then log in: Verlauf shows the last entries you expect and the balance
matches.

## Admin

**Config.** Env in `apps/household-ledger/server.yaml`: `ORIGIN`,
`OIDC_ISSUER`, `OIDC_ALLOWED_GROUPS`, `OIDC_ADMIN_GROUPS`. The client id and
secret come from the ExternalSecret.

**Updates.** The tag is pinned. A release is a `v*` tag in the app repo
(`npm version <x.y.z>`), `mise run release` there, then
`mise run image household-ledger <version>` here, which pushes it to Zot and
bumps `image:` in `apps/household-ledger/server.yaml`. The app repo's
`CHANGELOG.md` carries the deployment notes per release. Migrations run on
start, so a bump is not undone by reverting the tag -- the way back is a
[restore](#backup--restore).

**Giving someone access.** Add them to `household` in Pocket ID.

## Test after a deploy

1. Through the route:
   ```sh
   curl -s -o /dev/null -w '%{http_code}\n' https://ledger.<app_domain>/healthz   # 200
   ```
   A timeout here, with the pod Ready, points at the ingress rule
   (`fromEntities: [ingress]`).
2. Log in through Pocket ID in a browser. A failure at discovery with a
   `403` is Cilium's Envoy denying egress to the Gateway -- see
   [Networking](../networking.md#app-network-policies).
3. Egress is denied:
   ```sh
   kubectl -n household-ledger exec deploy/household-ledger -- node -e "require('https').get('https://example.com',r=>console.log(r.statusCode)).on('error',e=>console.log('blocked',e.code))"
   ```
   Expect a hang/timeout or `blocked`, never a status code.

## Gotchas

- **Never scale past one replica.** SQLite on NFS holds only with one pod on
  one node over NFSv4.1. `Recreate` for the same reason.
- **Changing the hostname** means changing `ORIGIN` and the Pocket ID
  callback URL (`<ORIGIN>/auth/callback`) together; `ORIGIN` is also the CSRF
  check for every form post.
- **No `groups` claim, no login.** The Pocket ID client must have the groups
  scope available; the app asks for `openid profile email groups`.
