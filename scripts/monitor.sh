#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091
set -euo pipefail

# Akrida ACI Monitor Script
# Streams logs from the ACI container for real-time monitoring
#
# Usage:
#   ./monitor.sh              - Monitor master (or standalone container)
#   ./monitor.sh worker-1     - Monitor worker-1
#   ./monitor.sh worker-2     - Monitor worker-2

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

# Helper function (define before using it)
azq() {
  az "$@" --only-show-errors 2> /dev/null || return 1
}

# Derived variables
AKRIDA_RG="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida"
AKRIDA_MASTER_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-master"
AKRIDA_ACI_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-aci"

# Detect clustering mode and determine target container
MONITOR_TARGET="${1:-master}"  # master (default) | worker-1 | worker-2 | ...
CLUSTER_MODE=false
CONTAINER_NAME="$AKRIDA_ACI_NAME"

# Check if master container exists (cluster mode)
if azq container show -g "$AKRIDA_RG" -n "$AKRIDA_MASTER_NAME" -o none 2>/dev/null; then
  CLUSTER_MODE=true

  # Determine which container to monitor
  if [[ "$MONITOR_TARGET" == "master" ]]; then
    CONTAINER_NAME="$AKRIDA_MASTER_NAME"
  else
    # Monitoring a specific worker (e.g., worker-1, worker-2)
    CONTAINER_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-${MONITOR_TARGET}"
  fi
fi

# Options
FOLLOW="${FOLLOW:-true}"
TAIL="${TAIL:-100}"

echo "=================================================="
echo "Akrida ACI Monitor"
echo "=================================================="
echo "Deployment:     ${DEPLOYMENT_NAME}"
echo "Environment:    ${ENVIRONMENT}"
if [[ "$CLUSTER_MODE" == "true" ]]; then
  echo "Mode:           Cluster"
  echo "Monitoring:     ${MONITOR_TARGET}"
else
  echo "Mode:           Single instance"
fi
echo "Container:      ${CONTAINER_NAME}"
echo "=================================================="
echo ""

# Set Azure subscription context
az account set --subscription "$SUBSCRIPTION_ID" --only-show-errors

# Check if container exists
if ! azq container show -g "$AKRIDA_RG" -n "$CONTAINER_NAME" -o none; then
  echo "ERROR: ACI container '${CONTAINER_NAME}' not found in resource group '${AKRIDA_RG}'" >&2

  if [[ "$CLUSTER_MODE" == "true" ]]; then
    echo ""
    echo "Available containers:"
    azq container list -g "$AKRIDA_RG" \
      --query "[?starts_with(name, '${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-')].name" -o tsv 2>/dev/null | sed 's/^/  - /'
    echo ""
    echo "Usage:"
    echo "  ./scripts/monitor.sh              # Monitor master"
    echo "  ./scripts/monitor.sh worker-1     # Monitor worker-1"
    echo "  ./scripts/monitor.sh worker-2     # Monitor worker-2"
  else
    echo "Run ./scripts/bootstrap.sh to create the container." >&2
  fi
  exit 1
fi

# Get container state
STATE=$(azq container show -g "$AKRIDA_RG" -n "$CONTAINER_NAME" --query "instanceView.state" -o tsv || echo "Unknown")
echo "Container state: ${STATE}"
echo ""

# Show helpful hints for cluster mode
if [[ "$CLUSTER_MODE" == "true" ]]; then
  echo "Tip: To monitor other containers, use:"
  echo "  ./scripts/monitor.sh master"
  echo "  ./scripts/monitor.sh worker-1"
  echo "  ./scripts/monitor.sh worker-2"
  echo ""
fi

# Stream logs
echo "Streaming logs (Ctrl+C to exit)..."
echo "---"

if [[ "$FOLLOW" == "true" ]]; then
  # Follow mode (streaming)
  az container logs \
    --resource-group "$AKRIDA_RG" \
    --name "$CONTAINER_NAME" \
    --follow \
    --only-show-errors
else
  # Tail mode (last N lines)
  az container logs \
    --resource-group "$AKRIDA_RG" \
    --name "$CONTAINER_NAME" \
    --only-show-errors |
    tail -n "$TAIL"
fi
