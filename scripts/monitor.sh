#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091
set -euo pipefail

# Akrida ACI Monitor Script
# Streams logs from the ACI container for real-time monitoring

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AKRIDA_ROOT="$(dirname "$SCRIPT_DIR")"

# Load configuration
ENV_FILE="${ENV_FILE:-${AKRIDA_ROOT}/.env}"
if [[ ! -f "$ENV_FILE" ]]; then
  echo "ERROR: Configuration file not found: $ENV_FILE" >&2
  echo "Copy .env.example to .env and configure for your environment." >&2
  exit 1
fi

# shellcheck disable=SC1090
source "$ENV_FILE"

# Validate required variables
: "${DEPLOYMENT_NAME:?DEPLOYMENT_NAME not set}"
: "${ENVIRONMENT:?ENVIRONMENT not set}"
: "${SUBSCRIPTION_ID:?SUBSCRIPTION_ID not set}"

# Derived variables
AKRIDA_RG="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida"
AKRIDA_ACI_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-aci"

# Options
FOLLOW="${FOLLOW:-true}"
TAIL="${TAIL:-100}"

# Helper function
azq() {
  az "$@" --only-show-errors 2> /dev/null || return 1
}

echo "=================================================="
echo "Akrida ACI Monitor"
echo "=================================================="
echo "Deployment:     ${DEPLOYMENT_NAME}"
echo "Environment:    ${ENVIRONMENT}"
echo "ACI Name:       ${AKRIDA_ACI_NAME}"
echo "=================================================="
echo ""

# Set Azure subscription context
az account set --subscription "$SUBSCRIPTION_ID" --only-show-errors

# Check if container exists
if ! azq container show -g "$AKRIDA_RG" -n "$AKRIDA_ACI_NAME" -o none; then
  echo "ERROR: ACI container '${AKRIDA_ACI_NAME}' not found in resource group '${AKRIDA_RG}'" >&2
  echo "Run ./scripts/bootstrap.sh to create the container." >&2
  exit 1
fi

# Get container state
STATE=$(azq container show -g "$AKRIDA_RG" -n "$AKRIDA_ACI_NAME" --query "instanceView.state" -o tsv || echo "Unknown")
echo "Container state: ${STATE}"
echo ""

# Stream logs
echo "Streaming logs (Ctrl+C to exit)..."
echo "---"

if [[ "$FOLLOW" == "true" ]]; then
  # Follow mode (streaming)
  az container logs \
    --resource-group "$AKRIDA_RG" \
    --name "$AKRIDA_ACI_NAME" \
    --follow \
    --only-show-errors
else
  # Tail mode (last N lines)
  az container logs \
    --resource-group "$AKRIDA_RG" \
    --name "$AKRIDA_ACI_NAME" \
    --only-show-errors |
    tail -n "$TAIL"
fi
