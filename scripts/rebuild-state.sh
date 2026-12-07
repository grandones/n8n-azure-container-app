#!/usr/bin/env bash
# Rebuilds the Terraform state for the existing n8n deployment, after the
# original local terraform.tfstate was lost (Dec 2026).
#
# Run from the repo root in Azure Cloud Shell (bash), signed in to the tenant
# that holds the resource group. It only:
#   1. creates a storage account + container for remote state (if missing),
#   2. writes terraform.tfvars (gitignored),
#   3. runs `terraform init` against that backend,
#   4. runs `terraform import` for every existing resource.
# `terraform import` writes to the state only; nothing in Azure changes.
# Afterwards run `terraform plan` and review it before any apply.
set -euo pipefail

R="RG-AuxilityChatApp-001"
SA="${TFSTATE_ACCOUNT:-sttfstaten8ngt9l}"
SUB="$(az account show --query id -o tsv)"
LOC="$(az group show -n "$R" --query location -o tsv)"
S="/subscriptions/$SUB/resourceGroups/$R/providers"

echo "== 1. state storage ($SA in $R, $LOC)"
if ! az storage account show -g "$R" -n "$SA" -o none 2>/dev/null; then
  az storage account create -g "$R" -n "$SA" -l "$LOC" --sku Standard_LRS --kind StorageV2 \
    --min-tls-version TLS1_2 --allow-blob-public-access false -o none
  az storage account blob-service-properties update -g "$R" -n "$SA" \
    --enable-versioning true --enable-delete-retention true --delete-retention-days 30 -o none
fi
KEY="$(az storage account keys list -g "$R" -n "$SA" --query '[0].value' -o tsv)"
az storage container create --account-name "$SA" --account-key "$KEY" -n tfstate -o none

echo "== 2. terraform.tfvars"
cat > terraform.tfvars <<EOF
subscription_id     = "$SUB"
resource_group_name = "$R"
deploy_mcp          = true
postgres_zone       = "3"
EOF

echo "== 3. terraform init"
terraform init -input=false -reconfigure \
  -backend-config="resource_group_name=$R" \
  -backend-config="storage_account_name=$SA" \
  -backend-config="container_name=tfstate" \
  -backend-config="key=n8n.tfstate"

echo "== 4. terraform import"
in_state() { terraform state list 2>/dev/null | grep -qxF "$1"; }
imp() {
  local addr="$1" id="$2"
  if in_state "$addr"; then echo "skip  $addr (already in state)"; return; fi
  if [ -z "$id" ]; then echo "MISSING ID for $addr" >&2; exit 1; fi
  echo "import $addr"
  terraform import -input=false -no-color "$addr" "$id" >/dev/null
}

ME="$(az ad signed-in-user show --query id -o tsv)"
UAI_PRINCIPAL="$(az identity show -g "$R" -n uai-gt9l --query principalId -o tsv)"
KV_ID="$S/Microsoft.KeyVault/vaults/kv-gt9l"
ra() { az role assignment list --scope "$KV_ID" --role "$1" --assignee "$2" --query "[?scope=='$KV_ID'].id | [0]" -o tsv; }

imp 'azurerm_user_assigned_identity.this' "$S/Microsoft.ManagedIdentity/userAssignedIdentities/uai-gt9l"
imp 'azurerm_container_app_environment.this' "$S/Microsoft.App/managedEnvironments/cae-gt9l"
imp 'azurerm_container_app_environment_storage.this' "$S/Microsoft.App/managedEnvironments/cae-gt9l/storages/n8nconfig"
# The password is read from Key Vault straight into the import; it is never printed.
imp 'random_password.myadminpassword' "$(az keyvault secret show --vault-name kv-gt9l -n psqladmin-password --query value -o tsv)"

imp 'module.key_vault.azurerm_key_vault.this' "$KV_ID"
imp 'module.key_vault.azurerm_role_assignment.this["deployment_user_kv_admin"]' "$(ra 'Key Vault Administrator' "$ME")"
imp 'module.key_vault.azurerm_role_assignment.this["container_app_kv_user"]' "$(ra 'Key Vault Secrets User' "$UAI_PRINCIPAL")"
imp 'module.key_vault.module.secrets["openai-key"].azurerm_key_vault_secret.this' "$(az keyvault secret show --vault-name kv-gt9l -n openai-key --query id -o tsv)"
imp 'module.key_vault.module.secrets["psqladmin-password"].azurerm_key_vault_secret.this' "$(az keyvault secret show --vault-name kv-gt9l -n psqladmin-password --query id -o tsv)"

imp 'module.openai.azurerm_cognitive_account.this[0]' "$S/Microsoft.CognitiveServices/accounts/cog-gt9l"
imp 'module.openai.azurerm_cognitive_deployment.this["gpt-4.1"]' "$S/Microsoft.CognitiveServices/accounts/cog-gt9l/deployments/gpt-4.1"

imp 'module.postgresql.azurerm_postgresql_flexible_server.this' "$S/Microsoft.DBforPostgreSQL/flexibleServers/psql-gt9l"
imp 'module.postgresql.azurerm_postgresql_flexible_server_database.this["n8n"]' "$S/Microsoft.DBforPostgreSQL/flexibleServers/psql-gt9l/databases/n8n"
imp 'module.postgresql.azurerm_postgresql_flexible_server_firewall_rule.this["azure_access"]' "$S/Microsoft.DBforPostgreSQL/flexibleServers/psql-gt9l/firewallRules/azure_access"

imp 'module.storage.azurerm_storage_account.this' "$S/Microsoft.Storage/storageAccounts/stgt9l"
imp 'module.storage.azapi_resource.share["n8nconfig"]' "$S/Microsoft.Storage/storageAccounts/stgt9l/fileServices/default/shares/n8nconfig"

imp 'module.container_app_n8n.azurerm_container_app.this' "$S/Microsoft.App/containerApps/ca-gt9l-n8n"
imp 'module.container_app_mcp[0].azurerm_container_app.this' "$S/Microsoft.App/containerApps/ca-gt9l-mcp"

echo "== done: $(terraform state list | wc -l) resources in state"
