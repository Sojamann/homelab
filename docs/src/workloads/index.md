# Workloads

The services the household uses. Everything in the cluster sits behind the
gateway: LAN and tailnet only, never public (see
[Networking](../networking.md)). Home Assistant runs outside the cluster.

| Workload | What it's for | Reachability | Where it runs |
|--|--|--|--|
| [Vaultwarden](vaultwarden.md) | password manager | LAN + tailnet, `passwords.<app_domain>` | ns `vaultwarden` |
| [Memos](memos.md) | notes, on trial | LAN + tailnet, `notes.<app_domain>` | ns `memos` |
| [ExcaliDash](excalidash.md) | whiteboards and diagrams (Excalidraw) | LAN + tailnet, `draw.<app_domain>` | ns `excalidash` |
| [Forgejo](forgejo.md) | issues, project boards, agent work queue; GitHub pull mirrors | LAN + tailnet, `git.<app_domain>` | ns `forgejo` |
| [Nextcloud](nextcloud.md) | files: web UI, share links, desktop/mobile sync | LAN + tailnet, `files.<app_domain>` | ns `nextcloud` |
| [Immich](immich.md) | photos: phone backup, timeline, faces, search | LAN + tailnet, `photos.<app_domain>` | ns `immich` |
| [Mealie](mealie.md) | recipes, meal plan, shopping list | LAN + tailnet, `recipes.<app_domain>` | ns `mealie` |
| [Household ledger](household-ledger.md) | shared household expenses and balances | LAN + tailnet, `ledger.<app_domain>` | ns `household-ledger` |
| [Kassenbuch](kassenbuch.md) | the Verein's cash book | LAN + tailnet, `kassenbuch.<app_domain>` | ns `kassenbuch` |
| [Supplement tracker](supplement-tracker.md) | household supplement plan and daily ticks | LAN + tailnet, `supplements.<app_domain>` | ns `supplement-tracker` |
| [Glance](glance.md) | lab start page, release tracking | LAN + tailnet, `dash.<app_domain>` | ns `glance` |
| [Home Assistant](home-assistant.md) | home automation appliance | LAN + tailnet, `ha.<lab_domain>:8123`, not via the gateway | VM 161 on titan |

Not a workload: [DHS](dhs.md), a public service outside the lab -- the lab
only backs up its database and monitors the box.

Backups per workload: the [coverage matrix](../backups.md#coverage-matrix).
