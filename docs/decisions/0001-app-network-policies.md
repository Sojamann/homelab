# 0001. Fail-closed network policies for the apps tier

Date: 2026-12-11

## Context

Third-party apps (mealie, memos, nextcloud, trials left running) could reach
everything: other namespaces, OpenBao, the LAN (NAS, Proxmox, router) and the
internet. One compromised image, through its supply chain or a forgotten trial
app, was a foothold on the whole lab. Only three apps shipped a policy, and
nothing made the cluster fail closed when one was missing or wrong.

## Decision

- **One `CiliumNetworkPolicy` per app**, in the app's folder in homelab-apps,
  default-deny both ways, listing exactly what the app needs. It is added,
  changed and removed with the app. Pocket ID and zot get a policy on their
  pod too, but no namespace-wide deny.
- **A cluster-wide floor for the apps tier.** `apps-baseline`
  (`flux/infrastructure/configs/network/`) selects every pod in a namespace
  labelled `lab.network/default-deny: "true"`. It has empty `ingress`/`egress`
  sections and no allow rules, so a pod no app policy allows can do nothing,
  DNS included. Cilium only default-denies a direction when a selecting rule
  has a section for it, which is why the empty sections are there.
- **The label is stamped, not remembered.** A patch in
  `flux/apps/kustomization.yaml` sets it via `commonMetadata` on every app
  Kustomization, so a new app lands fail-closed. Infrastructure, platform and
  kube-system never carry it.
- **Hard LAN deny.** The floor also carries `egressDeny` to 10/8, 172.16/12,
  192.168/16 and 100.64/10. Deny beats allow, so a sloppy app policy still
  can't reach the NAS. A real LAN need becomes a visible carve-out in this
  policy.
- **Internet by name by default.** An app that needs arbitrary hosts (mealie
  for recipe import, memos for link previews) gets `0.0.0.0/0` minus the
  private ranges, TCP 80/443 only. Everything else lists FQDNs or has no
  internet at all.
- **Hubble relay + CLI, no UI**, to profile apps and prove drops.
- The floor lives in `infrastructure-configs`, not the apps tier, so pruning
  an app or the whole apps Kustomization can never take it away.

## Alternatives rejected

- One policy tier for all apps, no per-app files: too coarse; every app's
  needs differ, and a shared allow-list grows to the union of all of them.
- Hardening only OpenBao: leaves the LAN, other apps and the internet open.
- A CI check that each app has a policy file: presence says nothing about
  tightness and misses manual applies; the cluster has to fail closed itself.
- A hand-set namespace label: fails open the day someone forgets it.
- Default-deny everywhere with opt-outs: infrastructure (CSI, Flux, cert-manager,
  operators) has relationships too easy to break for little gain.
- `toEntities: world` for internet apps: in Cilium `world` includes the LAN.
- No open internet at all: breaks mealie's URL import and memos' previews.
- Relying on allow-lists alone for "never the NAS": one careless rule undoes it.
- Hubble UI now: one more exposed route and its auth for little gain; can be
  added later.
- Vaultwarden fetching icons itself (`ICON_SERVICE=internal`): needs open
  internet from the vault server. It uses `duckduckgo` instead: the browser
  loads icons, and DuckDuckGo sees the item domains, which is accepted.
- Nextcloud on open internet: it runs more third-party code than any other
  app. It reaches `*.nextcloud.com`, `github.com` and `*.githubusercontent.com`
  by name; all of GitHub being reachable is accepted, because release downloads
  have no narrower stable host.

## Consequences

- Adding an app means writing its policy in the same change; without one the
  app can't even resolve DNS. Profile it with Hubble while using it.
- A feature that silently needs a new peer (a new widget, a webhook, an app
  store outside GitHub) breaks until its rule is added. Hubble's DROPPED flows
  show what's missing.
- An app calling another app or Pocket ID through its public name needs an
  egress rule to that app's **pod**, not the Gateway: Cilium's Envoy checks the
  caller's egress against the route's backend (cilium#47617). Missing rule =
  HTTP 403 from the Gateway.
- CIDR rules don't match pods, nodes or the API server
  (`policy-cidr-match-mode` unset), so the LAN deny leaves the pod CIDR and the
  Gateway VIP (inside 10/8) alone. Changing that Cilium setting would break
  every app.
- Pocket ID's admin update check and Vaultwarden's `/admin` update check are
  blocked; Renovate covers updates.
- Still open: victoria-metrics, the tailscale operator and other infrastructure
  have no policies; Hubble flow metrics and drop alerts don't exist yet.

## Links

- How it works and the per-app building blocks:
  [Networking, *App network policies*](../src/networking.md#app-network-policies)
- What each app is allowed: its `docs/src/workloads/<app>.md` page;
  Pocket ID and zot in `docs/src/platform/`.
- Manifests: `flux/apps/<app>/networkpolicy.yaml`,
  `flux/infrastructure/configs/network/apps-baseline.yaml`,
  `flux/apps/kustomization.yaml` (label patch).
- Cilium issue on Envoy and egress: https://github.com/cilium/cilium/issues/47617
