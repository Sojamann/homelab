variable "lab_domain" {
  description = "Domain holding infrastructure records -- hosts and VMs"
  type        = string
}

variable "app_domain" {
  description = "Domain holding hosted services -- what the gateway serves"
  type        = string
}

variable "acme_email" {
  description = "Let's Encrypt account contact -- shared with Proxmox's own ACME"
  type        = string
}

variable "cloudflare_api_token" {
  description = "Zone DNS:Edit + Zone:Read, for cert-manager's DNS-01 solver"
  type        = string
  sensitive   = true
}

variable "terraform_state_passphrase" {
  description = "Passphrase for this layer's encrypted, committed state"
  type        = string
  sensitive   = true
}

variable "truenas_api_key" {
  description = "TrueNAS API key for the democratic-csi user -- see machines/truenas.md"
  type        = string
  sensitive   = true
}

variable "telegram_bot_token" {
  description = "Telegram bot Alertmanager posts alerts as"
  type        = string
  sensitive   = true
}

variable "telegram_chat_id" {
  description = "Telegram group the bot posts into -- negative for a group"
  type        = string
}

variable "heartbeat_url" {
  description = "Heartbeat URL the `Watchdog` alert pings -- whoever hosts it"
  type        = string
  sensitive   = true
}

variable "kassenbuch_password_hash" {
  description = "Kassenbuch login, base64 argon2id hash from scripts/hash-password.js"
  type        = string
  sensitive   = true
}

variable "vaultwarden_admin_token_hash" {
  description = "Vaultwarden /admin token, argon2id PHC string from `vaultwarden hash`"
  type        = string
  sensitive   = true
}

variable "garage_metrics_token" {
  description = "Bearer token for Garage's /metrics on the NAS"
  type        = string
  sensitive   = true
}

variable "grafana_oidc_client_id" {
  description = "Grafana's client id in Pocket ID"
  type        = string
}

variable "grafana_oidc_client_secret" {
  description = "Grafana's client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}

variable "oauth2_proxy_oidc_client_id" {
  description = "oauth2-proxy's client id in Pocket ID (VMUI, VictoriaLogs, Alertmanager)"
  type        = string
}

variable "oauth2_proxy_oidc_client_secret" {
  description = "oauth2-proxy's client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}

variable "memos_oidc_client_id" {
  description = "Memos' client id in Pocket ID"
  type        = string
}

variable "memos_oidc_client_secret" {
  description = "Memos' client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}

variable "mealie_oidc_client_id" {
  description = "Mealie's client id in Pocket ID"
  type        = string
}

variable "mealie_oidc_client_secret" {
  description = "Mealie's client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}

variable "nextcloud_oidc_client_id" {
  description = "Nextcloud's client id in Pocket ID"
  type        = string
}

variable "nextcloud_oidc_client_secret" {
  description = "Nextcloud's client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}

variable "immich_oidc_client_id" {
  description = "Immich's client id in Pocket ID"
  type        = string
}

variable "immich_oidc_client_secret" {
  description = "Immich's client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}

variable "excalidash_oidc_client_id" {
  description = "ExcaliDash's client id in Pocket ID"
  type        = string
}

variable "excalidash_oidc_client_secret" {
  description = "ExcaliDash's client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}

variable "household_ledger_oidc_client_id" {
  description = "The household ledger's client id in Pocket ID"
  type        = string
}

variable "household_ledger_oidc_client_secret" {
  description = "The household ledger's client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}

variable "bao_oidc_client_id" {
  description = "OpenBao's client id in Pocket ID"
  type        = string
}

variable "bao_oidc_client_secret" {
  description = "OpenBao's client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}

variable "tailnet_domain" {
  description = "The tailnet's MagicDNS suffix, `<tailnet>.ts.net`"
  type        = string
}

variable "dhs_backup_user" {
  description = "The read-only postgres role on the DHS box that the cluster dumps with"
  type        = string
}

variable "dhs_backup_password" {
  description = "Its password"
  type        = string
  sensitive   = true
}

variable "tailscale_operator_client_id" {
  description = "The tailscale operator's OAuth client id"
  type        = string
}

variable "tailscale_operator_client_secret" {
  description = "The tailscale operator's OAuth client secret -- shown once, at creation"
  type        = string
  sensitive   = true
}

variable "forgejo_oidc_client_id" {
  description = "Forgejo's client id in Pocket ID"
  type        = string
}

variable "forgejo_oidc_client_secret" {
  description = "Forgejo's client secret in Pocket ID -- shown once, at registration"
  type        = string
  sensitive   = true
}
