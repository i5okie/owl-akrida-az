#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091
set -euo pipefail

# Akrida ACI Bootstrap Script
# Creates Azure infrastructure for owl-akrida load testing in private networking
# - Dedicated resource group and storage account
# - Azure Files for test results (scenarios are baked into the owl-akrida image)
# - ACI with VNet injection (no public IP)
# - Uses pre-built owl-akrida container image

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
: "${LOCATION:?LOCATION not set}"
: "${HUB_VNET_RG:?HUB_VNET_RG not set}"
: "${HUB_VNET_NAME:?HUB_VNET_NAME not set}"
: "${AKRIDA_SUBNET_NAME:?AKRIDA_SUBNET_NAME not set}"
: "${AKRIDA_SUBNET_PREFIX:?AKRIDA_SUBNET_PREFIX not set}"

# Derived variables
AKRIDA_RG="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida"
AKRIDA_ACI_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-aci"
STORAGE_ACCOUNT_NAME="${STORAGE_ACCOUNT_NAME:-akrida${SUBSCRIPTION_ID:0:8}}"
STORAGE_RG="${STORAGE_RG:-${AKRIDA_RG}}"
SCENARIOS_SHARE="${SCENARIOS_SHARE:-akrida-scenarios}"
RESULTS_SHARE="${RESULTS_SHARE:-akrida-results}"

# ACI sizing
ACI_SIZE="${ACI_SIZE:-medium}"
case "$ACI_SIZE" in
  small)
    ACI_CPU=1
    ACI_MEMORY=2
    ;;
  medium)
    ACI_CPU=2
    ACI_MEMORY=4
    ;;
  large)
    ACI_CPU=4
    ACI_MEMORY=8
    ;;
  custom)
    ACI_CPU="${ACI_CPU:-2}"
    ACI_MEMORY="${ACI_MEMORY:-4}"
    ;;
  *)
    echo "ERROR: Invalid ACI_SIZE='$ACI_SIZE'. Must be: small|medium|large|custom" >&2
    exit 1
    ;;
esac

# Container image
USE_CUSTOM_IMAGE="${USE_CUSTOM_IMAGE:-false}"
BASE_IMAGE="${BASE_IMAGE:-locustio/locust:latest}"
CONTAINER_IMAGE="${BASE_IMAGE}"

if [[ "$USE_CUSTOM_IMAGE" == "true" ]]; then
  if [[ -z "${CUSTOM_IMAGE_URL:-}" ]]; then
    echo "ERROR: USE_CUSTOM_IMAGE=true but CUSTOM_IMAGE_URL is not set" >&2
    exit 1
  fi
  CONTAINER_IMAGE="$CUSTOM_IMAGE_URL"
fi

# Tags
IFS=' ' read -r -a TAG_ARRAY <<< "${TAGS:-created-by=ministry-gitops-ditp env=${ENVIRONMENT} role=load-testing}"

# Helper functions
_print_cmd() {
  echo "+ $*"
}

_run() {
  if [[ "${DRY_RUN:-0}" == "1" ]]; then
    _print_cmd "$@"
  else
    "$@"
  fi
}

azr() {
  _run az "$@" --only-show-errors
}

azq() {
  if [[ "${DRY_RUN:-0}" == "1" ]]; then
    echo "[dry-run] Would query: az $*" >&2
    return 1
  fi
  az "$@" --only-show-errors
}

echo "=================================================="
echo "Akrida ACI Bootstrap"
echo "=================================================="
echo "Deployment:      ${DEPLOYMENT_NAME}"
echo "Environment:     ${ENVIRONMENT}"
echo "Resource Group:  ${AKRIDA_RG}"
echo "ACI Name:        ${AKRIDA_ACI_NAME}"
echo "ACI Size:        ${ACI_SIZE} (${ACI_CPU} vCPU, ${ACI_MEMORY} GB)"
echo "Container Image: ${CONTAINER_IMAGE}"
echo "Storage Account: ${STORAGE_ACCOUNT_NAME}"
echo "VNet:            ${HUB_VNET_NAME}"
echo "Subnet:          ${AKRIDA_SUBNET_NAME}"
echo "=================================================="

if [[ "${DRY_RUN:-0}" == "1" ]]; then
  echo "[DRY RUN MODE] No resources will be created"
  echo "=================================================="
fi

# Set Azure subscription context
echo "Setting Azure subscription context..."
azr account set --subscription "$SUBSCRIPTION_ID"

# Step 1: Create resource group
echo ""
echo "[1/7] Creating resource group..."
if azq group show -n "$AKRIDA_RG" -o none 2> /dev/null; then
  echo "Resource group '${AKRIDA_RG}' already exists"
else
  echo "Creating resource group '${AKRIDA_RG}' in ${LOCATION}..."
  azr group create -n "$AKRIDA_RG" -l "$LOCATION" -o none
fi

# Step 2: Create storage account
echo ""
echo "[2/7] Creating storage account..."
if azq storage account show -n "$STORAGE_ACCOUNT_NAME" -g "$STORAGE_RG" -o none 2> /dev/null; then
  echo "Storage account '${STORAGE_ACCOUNT_NAME}' already exists"
else
  echo "Creating storage account '${STORAGE_ACCOUNT_NAME}'..."
  azr storage account create \
    --name "$STORAGE_ACCOUNT_NAME" \
    --resource-group "$STORAGE_RG" \
    --location "$LOCATION" \
    --sku Standard_LRS \
    --kind StorageV2 \
    --https-only true \
    --allow-blob-public-access false \
    --min-tls-version TLS1_2 \
    -o none

  # Apply tags
  azr storage account update \
    --name "$STORAGE_ACCOUNT_NAME" \
    --resource-group "$STORAGE_RG" \
    --tags "${TAG_ARRAY[@]}" \
    -o none
fi

# Get storage account key
echo "Retrieving storage account key..."
STORAGE_KEY=$(azq storage account keys list \
  --account-name "$STORAGE_ACCOUNT_NAME" \
  --resource-group "$STORAGE_RG" \
  --query "[0].value" -o tsv)

if [[ -z "$STORAGE_KEY" ]]; then
  echo "ERROR: Failed to retrieve storage account key" >&2
  exit 1
fi

# Step 3: Create file shares
echo ""
echo "[3/6] Creating Azure Files shares..."

# Results share only (scenarios are baked into the owl-akrida image)
if azq storage share show --name "$RESULTS_SHARE" --account-name "$STORAGE_ACCOUNT_NAME" --account-key "$STORAGE_KEY" -o none 2> /dev/null; then
  echo "File share '${RESULTS_SHARE}' already exists"
else
  echo "Creating file share '${RESULTS_SHARE}'..."
  azr storage share create \
    --name "$RESULTS_SHARE" \
    --account-name "$STORAGE_ACCOUNT_NAME" \
    --account-key "$STORAGE_KEY" \
    --quota 50 \
    -o none
fi

# Step 4: Validate VNet and create/configure subnet
echo ""
echo "[4/6] Validating VNet and configuring subnet..."
if ! azq network vnet show -g "$HUB_VNET_RG" -n "$HUB_VNET_NAME" -o none 2> /dev/null; then
  echo "ERROR: VNet '${HUB_VNET_NAME}' not found in resource group '${HUB_VNET_RG}'" >&2
  exit 1
fi

# Create Network Security Group if needed
NSG_NAME="${AKRIDA_SUBNET_NAME}-nsg"
if ! azq network nsg show -g "$HUB_VNET_RG" -n "$NSG_NAME" -o none 2> /dev/null; then
  echo "Creating Network Security Group '${NSG_NAME}'..."
  azr network nsg create \
    --resource-group "$HUB_VNET_RG" \
    --name "$NSG_NAME" \
    --location "$LOCATION" \
    -o none
  echo "✓ Created NSG '${NSG_NAME}'"
else
  echo "NSG '${NSG_NAME}' already exists"
fi

# Create subnet if it doesn't exist
if ! azq network vnet subnet show -g "$HUB_VNET_RG" --vnet-name "$HUB_VNET_NAME" -n "$AKRIDA_SUBNET_NAME" -o none 2> /dev/null; then
  echo "Subnet '${AKRIDA_SUBNET_NAME}' not found, creating..."
  echo "  CIDR: ${AKRIDA_SUBNET_PREFIX}"
  azr network vnet subnet create \
    --resource-group "$HUB_VNET_RG" \
    --vnet-name "$HUB_VNET_NAME" \
    --name "$AKRIDA_SUBNET_NAME" \
    --address-prefixes "$AKRIDA_SUBNET_PREFIX" \
    --delegations "Microsoft.ContainerInstance/containerGroups" \
    --network-security-group "$NSG_NAME" \
    --service-endpoints "Microsoft.Storage" \
    -o none
  echo "✓ Created subnet '${AKRIDA_SUBNET_NAME}' with ACI delegation, NSG, and Storage service endpoint"
else
  echo "Subnet '${AKRIDA_SUBNET_NAME}' already exists"

  # Check and add delegation if missing
  DELEGATION=$(azq network vnet subnet show \
    -g "$HUB_VNET_RG" \
    --vnet-name "$HUB_VNET_NAME" \
    -n "$AKRIDA_SUBNET_NAME" \
    --query "delegations[?serviceName=='Microsoft.ContainerInstance/containerGroups'].serviceName" -o tsv 2> /dev/null || echo "")

  if [[ -z "$DELEGATION" ]]; then
    echo "Adding ACI delegation to subnet..."
    azr network vnet subnet update \
      --resource-group "$HUB_VNET_RG" \
      --vnet-name "$HUB_VNET_NAME" \
      --name "$AKRIDA_SUBNET_NAME" \
      --delegations "Microsoft.ContainerInstance/containerGroups" \
      -o none
    echo "✓ Added ACI delegation to subnet '${AKRIDA_SUBNET_NAME}'"
  else
    echo "✓ Subnet already has ACI delegation"
  fi

  # Check and add service endpoint if missing
  SERVICE_ENDPOINT=$(azq network vnet subnet show \
    -g "$HUB_VNET_RG" \
    --vnet-name "$HUB_VNET_NAME" \
    -n "$AKRIDA_SUBNET_NAME" \
    --query "serviceEndpoints[?service=='Microsoft.Storage'].service" -o tsv 2> /dev/null || echo "")

  if [[ -z "$SERVICE_ENDPOINT" ]]; then
    echo "Adding Microsoft.Storage service endpoint to subnet..."
    azr network vnet subnet update \
      --resource-group "$HUB_VNET_RG" \
      --vnet-name "$HUB_VNET_NAME" \
      --name "$AKRIDA_SUBNET_NAME" \
      --service-endpoints "Microsoft.Storage" \
      -o none
    echo "✓ Added Storage service endpoint to subnet '${AKRIDA_SUBNET_NAME}'"
  else
    echo "✓ Subnet already has Storage service endpoint"
  fi
fi

SUBNET_ID="/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${HUB_VNET_RG}/providers/Microsoft.Network/virtualNetworks/${HUB_VNET_NAME}/subnets/${AKRIDA_SUBNET_NAME}"

# Step 5: Configure storage network rules
echo ""
echo "[5/6] Configuring storage account network rules..."
EXISTING_RULE=$(azq storage account network-rule list \
  -g "$STORAGE_RG" \
  -n "$STORAGE_ACCOUNT_NAME" \
  --query "virtualNetworkRules[?subnet.id=='${SUBNET_ID}']|length(@)" -o tsv 2> /dev/null || echo 0)

if [[ "$EXISTING_RULE" == "0" ]]; then
  echo "Adding VNet rule for subnet '${AKRIDA_SUBNET_NAME}'..."
  azr storage account network-rule add \
    -g "$STORAGE_RG" \
    --account-name "$STORAGE_ACCOUNT_NAME" \
    --subnet "$SUBNET_ID" \
    -o none
else
  echo "VNet rule already exists for subnet '${AKRIDA_SUBNET_NAME}'"
fi

# Step 6: Deploy ACI
echo ""
echo "[6/6] Deploying ACI container..."

# Check if ACI already exists
if azq container show -g "$AKRIDA_RG" -n "$AKRIDA_ACI_NAME" -o none 2> /dev/null; then
  echo "Container '${AKRIDA_ACI_NAME}' already exists."
  if [[ "${REDEPLOY:-0}" == "1" ]]; then
    echo "REDEPLOY=1 set, deleting existing container..."
    azr container delete -g "$AKRIDA_RG" -n "$AKRIDA_ACI_NAME" --yes -o none
    echo "Waiting 15 seconds for deletion..."
    sleep 15
  else
    read -p "Delete and recreate? (y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
      echo "Deleting existing container..."
      azr container delete -g "$AKRIDA_RG" -n "$AKRIDA_ACI_NAME" --yes -o none
      echo "Waiting 15 seconds for deletion..."
      sleep 15
    else
      echo "Keeping existing container. Exiting."
      exit 0
    fi
  fi
fi

# Build container command
# owl-akrida image starts in /load-agent directory with locust-files/ subdirectory
CONTAINER_CMD="/bin/bash -c 'echo \"owl-akrida ready for test execution\" && tail -f /dev/null'"

RESTART_POLICY="${RESTART_POLICY:-Never}"

if [[ "${DRY_RUN:-0}" == "1" ]]; then
  echo "Would create ACI container: ${AKRIDA_ACI_NAME}"
  echo "  Image: ${CONTAINER_IMAGE}"
  echo "  CPU: ${ACI_CPU}, Memory: ${ACI_MEMORY}GB"
  echo "  Command: ${CONTAINER_CMD}"
  exit 0
fi

echo "Creating ACI container '${AKRIDA_ACI_NAME}'..."
azr container create \
  --name "$AKRIDA_ACI_NAME" \
  --resource-group "$AKRIDA_RG" \
  --location "$LOCATION" \
  --image "$CONTAINER_IMAGE" \
  --os-type Linux \
  --cpu "$ACI_CPU" \
  --memory "$ACI_MEMORY" \
  --restart-policy "$RESTART_POLICY" \
  --command-line "$CONTAINER_CMD" \
  --subnet "$SUBNET_ID" \
  --azure-file-volume-account-name "$STORAGE_ACCOUNT_NAME" \
  --azure-file-volume-account-key "$STORAGE_KEY" \
  --azure-file-volume-share-name "$RESULTS_SHARE" \
  --azure-file-volume-mount-path "/mnt/results" \
  --environment-variables \
    MEDIATION_URL="${MEDIATION_URL:-}" \
    ISSUER_URL="${ISSUER_URL:-}" \
    VERIFIER_URL="${VERIFIER_URL:-}" \
    ISSUER_HEADERS="${ISSUER_HEADERS:-}" \
    VERIFIER_HEADERS="${VERIFIER_HEADERS:-}" \
    WITH_MEDIATION="${WITH_MEDIATION:-true}" \
    PICKUP_STRATEGY="${PICKUP_STRATEGY:-Implicit}" \
    IS_ANONCREDS="${IS_ANONCREDS:-true}" \
    LEDGER="${LEDGER:-candy}" \
    CRED_DEF="${CRED_DEF:-}" \
    SCHEMA="${SCHEMA:-}" \
    CRED_ATTR="${CRED_ATTR:-}" \
    AGENT_IP="${AGENT_IP:-0.0.0.0}" \
    START_PORT="${START_PORT:-10000}" \
    END_PORT="${END_PORT:-10500}" \
    CONNECTIONS_PER_AGENT="${CONNECTIONS_PER_AGENT:-1}" \
    AGENT_LOGGING_LEVEL="${AGENT_LOGGING_LEVEL:-WARNING}" \
    AGENT_TYPE="${AGENT_TYPE:-ACA_PY}" \
    LOCUST_MIN_WAIT="${LOCUST_MIN_WAIT:-100}" \
    LOCUST_MAX_WAIT="${LOCUST_MAX_WAIT:-3000}" \
    LOCUST_FILES="${LOCUST_FILES:-}" \
    LOCUST_MODE="${LOCUST_MODE:-standalone}" \
    MASTER_HOST="${MASTER_HOST:-}" \
    MASTER_PORT="${MASTER_PORT:-5557}" \
  -o none

# Apply tags
CONTAINER_ID="/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${AKRIDA_RG}/providers/Microsoft.ContainerInstance/containerGroups/${AKRIDA_ACI_NAME}"
azr resource tag --ids "$CONTAINER_ID" --tags "${TAG_ARRAY[@]}" -o none || echo "[warn] Failed to apply tags (non-fatal)" >&2

# Get provisioning state
STATE=$(azq container show -g "$AKRIDA_RG" -n "$AKRIDA_ACI_NAME" --query "instanceView.state" -o tsv 2> /dev/null || echo "Unknown")

echo ""
echo "=================================================="
echo "Akrida ACI Bootstrap Complete!"
echo "=================================================="
echo "Resource Group:  ${AKRIDA_RG}"
echo "ACI Name:        ${AKRIDA_ACI_NAME}"
echo "State:           ${STATE}"
echo "Storage Account: ${STORAGE_ACCOUNT_NAME}"
echo "Results Share:   ${RESULTS_SHARE}"
echo ""
echo "Next steps:"
echo "  Monitor logs:  ./scripts/monitor.sh"
echo "  Run test:      ./scripts/run.sh test run <scenario-name>"
echo "  Get results:   ./scripts/run.sh read"
echo "  Cleanup:       ./scripts/cleanup.sh"
echo "=================================================="
