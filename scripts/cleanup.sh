#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091
set -euo pipefail

# Akrida ACI Cleanup Script
# Removes akrida ACI container and optionally storage/resource group

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AKRIDA_ROOT="$(dirname "$SCRIPT_DIR")"

# Load configuration
ENV_FILE="${ENV_FILE:-${AKRIDA_ROOT}/.env}"
if [[ ! -f "$ENV_FILE" ]]; then
  echo "ERROR: Configuration file not found: $ENV_FILE" >&2
  echo "Copy .env.example to .env and configure for your environment." >&2
  exit 1
fi

echo "Loading configuration from: $ENV_FILE"
# shellcheck disable=SC1090
source "$ENV_FILE"

# Validate required variables
: "${DEPLOYMENT_NAME:?DEPLOYMENT_NAME not set}"
: "${ENVIRONMENT:?ENVIRONMENT not set}"
: "${SUBSCRIPTION_ID:?SUBSCRIPTION_ID not set}"

# Derived variables
AKRIDA_RG="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida"
AKRIDA_ACI_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-aci"
STORAGE_ACCOUNT_NAME="${STORAGE_ACCOUNT_NAME:-akrida${SUBSCRIPTION_ID:0:8}}"
STORAGE_RG="${STORAGE_RG:-${AKRIDA_RG}}"

# Options
AUTO_YES="${AUTO_YES:-0}"
DELETE_STORAGE="${DELETE_STORAGE:-}"
DELETE_SUBNET="${DELETE_SUBNET:-}"
DELETE_RG="${DELETE_RG:-}"

# Helper functions
azr() {
  az "$@" --only-show-errors
}

azq() {
  az "$@" --only-show-errors 2> /dev/null || return 1
}

confirm() {
  local prompt="$1"

  if [[ "$AUTO_YES" == "1" ]]; then
    return 0
  fi

  read -r -p "${prompt} [y/N]: " ans
  [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
}

echo "=================================================="
echo "Akrida ACI Cleanup"
echo "=================================================="
echo "Deployment:      ${DEPLOYMENT_NAME}"
echo "Environment:     ${ENVIRONMENT}"
echo "Resource Group:  ${AKRIDA_RG}"
echo "ACI Name:        ${AKRIDA_ACI_NAME}"
echo "Storage Account: ${STORAGE_ACCOUNT_NAME}"
echo "=================================================="
echo ""

# Set Azure subscription context
echo "Setting Azure subscription context..."
azr account set --subscription "$SUBSCRIPTION_ID"

# Step 1: Delete ACI container(s)
echo ""
echo "[1/4] Cleaning up ACI container(s)..."

# Find all akrida containers (handles both single instance and cluster mode)
CONTAINERS=$(azq container list -g "$AKRIDA_RG" \
  --query "[?starts_with(name, '${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-')].name" -o tsv 2>/dev/null || echo "")

if [[ -z "$CONTAINERS" ]]; then
  echo "✓ No akrida containers found (already deleted or never created)"
else
  CONTAINER_COUNT=$(echo "$CONTAINERS" | wc -l | tr -d ' ')
  echo "Found ${CONTAINER_COUNT} container(s):"
  echo "$CONTAINERS" | sed 's/^/  - /'
  echo ""

  # Detect if this is a cluster deployment
  if echo "$CONTAINERS" | grep -q "${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-master"; then
    echo "Detected cluster deployment (master + workers)"
  else
    echo "Detected single instance deployment"
  fi

  if confirm "Delete all ${CONTAINER_COUNT} container(s)?"; then
    echo "Deleting containers..."
    while IFS= read -r container; do
      if [[ -n "$container" ]]; then
        echo "  Deleting: ${container}"
        azr container delete -g "$AKRIDA_RG" -n "$container" --yes -o none
      fi
    done <<< "$CONTAINERS"

    echo "✓ Deleted ${CONTAINER_COUNT} container(s)"
    echo "Waiting 10 seconds for cleanup..."
    sleep 10
  else
    echo "Keeping containers. Exiting."
    exit 0
  fi
fi

# Step 2: Delete storage account (optional)
echo ""
echo "[2/4] Storage account cleanup..."
if azq storage account show -n "$STORAGE_ACCOUNT_NAME" -g "$STORAGE_RG" -o none; then
  if [[ -n "$DELETE_STORAGE" ]]; then
    # Non-interactive mode
    if [[ "$DELETE_STORAGE" == "true" || "$DELETE_STORAGE" == "1" ]]; then
      echo "DELETE_STORAGE=${DELETE_STORAGE}, deleting storage account..."
      azr storage account delete -n "$STORAGE_ACCOUNT_NAME" -g "$STORAGE_RG" --yes -o none
      echo "✓ Deleted storage account: ${STORAGE_ACCOUNT_NAME}"
    else
      echo "✓ Keeping storage account: ${STORAGE_ACCOUNT_NAME}"
    fi
  else
    # Interactive mode
    echo "Storage account '${STORAGE_ACCOUNT_NAME}' contains test results and scenarios."
    if confirm "Delete storage account (WARNING: All test results will be lost)?"; then
      azr storage account delete -n "$STORAGE_ACCOUNT_NAME" -g "$STORAGE_RG" --yes -o none
      echo "✓ Deleted storage account: ${STORAGE_ACCOUNT_NAME}"
    else
      echo "✓ Keeping storage account: ${STORAGE_ACCOUNT_NAME}"
    fi
  fi
else
  echo "✓ Storage account not found (already deleted or never created)"
fi

# Step 3: Delete subnet (optional)
echo ""
echo "[3/4] Subnet cleanup..."

# Load networking variables from config
if [[ -z "${HUB_VNET_RG:-}" ]] || [[ -z "${HUB_VNET_NAME:-}" ]] || [[ -z "${AKRIDA_SUBNET_NAME:-}" ]]; then
  echo "⚠ Networking variables not set, skipping subnet cleanup"
else
  if azq network vnet subnet show -g "$HUB_VNET_RG" --vnet-name "$HUB_VNET_NAME" -n "$AKRIDA_SUBNET_NAME" -o none; then
    if [[ -n "$DELETE_SUBNET" ]]; then
      # Non-interactive mode
      if [[ "$DELETE_SUBNET" == "true" || "$DELETE_SUBNET" == "1" ]]; then
        echo "DELETE_SUBNET=${DELETE_SUBNET}, deleting subnet..."
        azr network vnet subnet delete \
          -g "$HUB_VNET_RG" \
          --vnet-name "$HUB_VNET_NAME" \
          -n "$AKRIDA_SUBNET_NAME" \
          -o none
        echo "✓ Deleted subnet: ${AKRIDA_SUBNET_NAME}"
      else
        echo "✓ Keeping subnet: ${AKRIDA_SUBNET_NAME}"
      fi
    else
      # Interactive mode
      echo "Subnet '${AKRIDA_SUBNET_NAME}' was created by bootstrap."
      if confirm "Delete subnet?"; then
        azr network vnet subnet delete \
          -g "$HUB_VNET_RG" \
          --vnet-name "$HUB_VNET_NAME" \
          -n "$AKRIDA_SUBNET_NAME" \
          -o none
        echo "✓ Deleted subnet: ${AKRIDA_SUBNET_NAME}"
      else
        echo "✓ Keeping subnet: ${AKRIDA_SUBNET_NAME}"
      fi
    fi
  else
    echo "✓ Subnet not found (already deleted or never created)"
  fi

  # Delete NSG if subnet was deleted
  NSG_NAME="${AKRIDA_SUBNET_NAME}-nsg"
  if azq network nsg show -g "$HUB_VNET_RG" -n "$NSG_NAME" -o none; then
    # Check if subnet was actually deleted
    if ! azq network vnet subnet show -g "$HUB_VNET_RG" --vnet-name "$HUB_VNET_NAME" -n "$AKRIDA_SUBNET_NAME" -o none; then
      echo "Deleting associated NSG '${NSG_NAME}'..."
      azr network nsg delete -g "$HUB_VNET_RG" -n "$NSG_NAME" -o none
      echo "✓ Deleted NSG: ${NSG_NAME}"
    else
      echo "⚠ Keeping NSG '${NSG_NAME}' (subnet still exists)"
    fi
  fi
fi

# Step 4: Delete resource group (optional)
echo ""
echo "[4/4] Resource group cleanup..."
if azq group show -n "$AKRIDA_RG" -o none; then
  if [[ -n "$DELETE_RG" ]]; then
    # Non-interactive mode
    if [[ "$DELETE_RG" == "true" || "$DELETE_RG" == "1" ]]; then
      echo "DELETE_RG=${DELETE_RG}, deleting resource group..."
      azr group delete -n "$AKRIDA_RG" --yes --no-wait -o none
      echo "✓ Deleting resource group: ${AKRIDA_RG} (async)"
    else
      echo "✓ Keeping resource group: ${AKRIDA_RG}"
    fi
  else
    # Interactive mode
    echo "Resource group '${AKRIDA_RG}' may contain other resources."
    if confirm "Delete entire resource group (WARNING: All resources will be deleted)?"; then
      azr group delete -n "$AKRIDA_RG" --yes --no-wait -o none
      echo "✓ Deleting resource group: ${AKRIDA_RG} (async)"
    else
      echo "✓ Keeping resource group: ${AKRIDA_RG}"
    fi
  fi
else
  echo "✓ Resource group not found (already deleted or never created)"
fi

echo ""
echo "=================================================="
echo "Cleanup Complete!"
echo "=================================================="
echo ""
echo "Summary:"
if [[ -n "$CONTAINERS" ]]; then
  echo "  - Containers deleted:"
  echo "$CONTAINERS" | sed 's/^/      /'
else
  echo "  - No containers to delete"
fi
if azq storage account show -n "$STORAGE_ACCOUNT_NAME" -g "$STORAGE_RG" -o none; then
  echo "  - Storage account preserved: ${STORAGE_ACCOUNT_NAME}"
  echo "    To download results before final cleanup:"
  echo "      ./scripts/run.sh read"
else
  echo "  - Storage account deleted: ${STORAGE_ACCOUNT_NAME}"
fi
if [[ -n "${HUB_VNET_RG:-}" ]] && [[ -n "${HUB_VNET_NAME:-}" ]] && [[ -n "${AKRIDA_SUBNET_NAME:-}" ]]; then
  if azq network vnet subnet show -g "$HUB_VNET_RG" --vnet-name "$HUB_VNET_NAME" -n "$AKRIDA_SUBNET_NAME" -o none; then
    echo "  - Subnet preserved: ${AKRIDA_SUBNET_NAME}"
  else
    echo "  - Subnet deleted: ${AKRIDA_SUBNET_NAME}"
  fi
fi
if azq group show -n "$AKRIDA_RG" -o none; then
  echo "  - Resource group preserved: ${AKRIDA_RG}"
else
  echo "  - Resource group deleted: ${AKRIDA_RG}"
fi
echo ""
echo "To completely remove all resources, run:"
echo "  DELETE_STORAGE=true DELETE_SUBNET=true DELETE_RG=true ./scripts/cleanup.sh"
echo "=================================================="
