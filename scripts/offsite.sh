#!/usr/bin/env bash
# restic against the off-site repo in B2, with the keys from the vault.
#
#   scripts/offsite.sh <restic args...>
#   scripts/offsite.sh snapshots
#
# OFFSITE_PREFIX picks the folder in the bucket (default `restic`), e.g. a
# throwaway `trial` repo.
set -euo pipefail
cd "$(dirname "$0")/.."

# shellcheck source=lib.sh
. scripts/lib.sh

v=secrets/vault.yml
AWS_ACCESS_KEY_ID="$(vault_require $v b2_offsite_key_id)"
AWS_SECRET_ACCESS_KEY="$(vault_require $v b2_offsite_app_key)"
RESTIC_PASSWORD="$(vault_require $v restic_offsite_password)"
RESTIC_REPOSITORY="s3:https://$(vault_require $v b2_offsite_endpoint)/$(vault_require $v b2_offsite_bucket)/${OFFSITE_PREFIX:-restic}"
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY RESTIC_PASSWORD RESTIC_REPOSITORY

# No profile or config from ~/.aws may leak in and override the above.
export AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null

exec restic "$@"
