#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091
set -euo pipefail

# Akrida ACI Run Script
# CLI tool for managing akrida test execution and results
#
# Usage:
#   ./run.sh read [result-name]              - Download test results
#   ./run.sh test run <scenario> [options]   - Run a test scenario
#   ./run.sh test list                       - List available test scenarios
#   ./run.sh test stop                       - Stop running test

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

# Helper functions (define before using them)
azr() {
  az "$@" --only-show-errors
}

azq() {
  az "$@" --only-show-errors 2> /dev/null || return 1
}

# Derived variables
AKRIDA_RG="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida"
AKRIDA_MASTER_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-master"
AKRIDA_ACI_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-aci"
STORAGE_ACCOUNT_NAME="${STORAGE_ACCOUNT_NAME:-akrida${SUBSCRIPTION_ID:0:8}}"
STORAGE_RG="${STORAGE_RG:-${AKRIDA_RG}}"
SCENARIOS_SHARE="${SCENARIOS_SHARE:-akrida-scenarios}"
RESULTS_SHARE="${RESULTS_SHARE:-akrida-results}"

# Detect clustering mode (check if master container exists)
CLUSTER_MODE=false
CONTAINER_NAME="$AKRIDA_ACI_NAME"
ACTUAL_WORKER_COUNT=0
if azq container show -g "$AKRIDA_RG" -n "$AKRIDA_MASTER_NAME" -o none 2>/dev/null; then
  CLUSTER_MODE=true
  CONTAINER_NAME="$AKRIDA_MASTER_NAME"

  # Count actual worker containers deployed
  ACTUAL_WORKER_COUNT=$(azq container list -g "$AKRIDA_RG" \
    --query "[?starts_with(name, '${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-worker-')]|length(@)" -o tsv 2>/dev/null || echo "0")

  echo "[INFO] Detected cluster mode with ${ACTUAL_WORKER_COUNT} worker(s)" >&2
fi

show_usage() {
  cat << EOF
Akrida ACI Management CLI

Usage:
  $0 read [result-name]                  - Download test results from Azure Files
  $0 test run <scenario> [options]       - Run a test scenario
  $0 test list                           - List available test scenarios
  $0 test stop                           - Stop running test
  $0 test status                         - Show cluster status (if clustering enabled)

Examples:
  $0 test list
  $0 test run locustMediatorMsg.py --users 100 --spawn-rate 10 --duration 5m
  $0 read
  $0 read test-20250107-143022
  $0 test stop
  $0 test status

Test run options:
  --users <N>         Number of concurrent users (default: ${DEFAULT_USERS:-10})
  --spawn-rate <N>    Users spawned per second (default: ${DEFAULT_SPAWN_RATE:-2})
  --duration <time>   Test duration e.g., 5m, 1h, 300s (default: ${DEFAULT_RUN_TIME:-5m})
  --headless          Run in headless mode (always enabled in ACI)

Available scenarios:
  - locustFractionMediatorIssueVerify.py
  - locustLiveness.py
  - locustMediatorIssue.py
  - locustMediatorIssueRevoke.py
  - locustMediatorMsg.py
  - locustMediatorPing.py
  - locustMediatorPresentProof.py
  - locustMediatorPresentProofExisting.py

EOF
  exit 1
}

# Subcommand: read
cmd_read() {
  local result_name="${1:-}"

  echo "=================================================="
  echo "Download Test Results"
  echo "=================================================="

  # Set Azure subscription context
  azr account set --subscription "$SUBSCRIPTION_ID"

  # Get storage account key
  echo "Retrieving storage account key..."
  STORAGE_KEY=$(azq storage account keys list \
    --account-name "$STORAGE_ACCOUNT_NAME" \
    --resource-group "$STORAGE_RG" \
    --query "[0].value" -o tsv)

  if [[ -z "$STORAGE_KEY" ]]; then
    echo "ERROR: Failed to retrieve storage account key" >&2
    echo "Ensure storage account exists and you have access." >&2
    exit 1
  fi

  # List available results
  echo ""
  echo "Available results:"
  azr storage file list \
    --account-name "$STORAGE_ACCOUNT_NAME" \
    --account-key "$STORAGE_KEY" \
    --share-name "$RESULTS_SHARE" \
    --query "[].name" -o tsv | sort -r | head -20

  echo ""

  if [[ -z "$result_name" ]]; then
    read -rp "Enter result name to download (or 'all' for everything): " result_name
    if [[ -z "$result_name" ]]; then
      echo "No result name provided. Exiting."
      exit 0
    fi
  fi

  # Create local results directory
  LOCAL_RESULTS_DIR="${AKRIDA_ROOT}/results"
  mkdir -p "$LOCAL_RESULTS_DIR"

  if [[ "$result_name" == "all" ]]; then
    echo "Downloading all results to ${LOCAL_RESULTS_DIR}..."
    azr storage file download-batch \
      --account-name "$STORAGE_ACCOUNT_NAME" \
      --account-key "$STORAGE_KEY" \
      --source "$RESULTS_SHARE" \
      --destination "$LOCAL_RESULTS_DIR"
    echo "✓ Downloaded all results to: ${LOCAL_RESULTS_DIR}"
  else
    # Download specific result files (CSV, HTML, etc.)
    echo "Downloading results for: ${result_name}"

    # Try to download all files matching the pattern
    DOWNLOADED=0
    for ext in "stats.csv" "stats_history.csv" "failures.csv" "exceptions.csv" ".html"; do
      FILE="${result_name}${ext}"
      if azq storage file exists \
        --account-name "$STORAGE_ACCOUNT_NAME" \
        --account-key "$STORAGE_KEY" \
        --share-name "$RESULTS_SHARE" \
        --path "$FILE" \
        --query "exists" -o tsv | grep -q "true"; then

        echo "  Downloading: ${FILE}"
        azr storage file download \
          --account-name "$STORAGE_ACCOUNT_NAME" \
          --account-key "$STORAGE_KEY" \
          --share-name "$RESULTS_SHARE" \
          --path "$FILE" \
          --dest "${LOCAL_RESULTS_DIR}/${FILE}"
        DOWNLOADED=$((DOWNLOADED + 1))
      fi
    done

    if [[ $DOWNLOADED -eq 0 ]]; then
      echo "WARNING: No files found matching '${result_name}*'" >&2
      echo "Available files:"
      azr storage file list \
        --account-name "$STORAGE_ACCOUNT_NAME" \
        --account-key "$STORAGE_KEY" \
        --share-name "$RESULTS_SHARE" \
        --query "[].name" -o tsv
      exit 1
    fi

    echo "✓ Downloaded ${DOWNLOADED} file(s) to: ${LOCAL_RESULTS_DIR}"
  fi

  echo ""
  echo "Results location: ${LOCAL_RESULTS_DIR}"
  echo ""
  echo "Recent files:"
  find "$LOCAL_RESULTS_DIR" -maxdepth 1 -type f 2>/dev/null |
    while IFS= read -r file; do
      basename "$file"
    done |
    sort -r |
    head -10 |
    sed 's/^/  - /'
}

# Subcommand: test list
cmd_test_list() {
  echo "=================================================="
  echo "Available Test Scenarios"
  echo "=================================================="

  echo ""
  echo "owl-akrida test scenarios (from container image):"
  echo "  - locustFractionMediatorIssueVerify.py"
  echo "  - locustLiveness.py"
  echo "  - locustMediatorIssue.py"
  echo "  - locustMediatorIssueRevoke.py"
  echo "  - locustMediatorMsg.py"
  echo "  - locustMediatorPing.py"
  echo "  - locustMediatorPresentProof.py"
  echo "  - locustMediatorPresentProofExisting.py"
  echo ""
  echo "Note: Scenarios are baked into the owl-akrida container image."
  echo "      See https://github.com/openwallet-foundation/owl-akrida for details."

  echo ""
  echo "To run a test:"
  echo "  ./run.sh test run <scenario-name> --users 100 --spawn-rate 10 --duration 5m"
  echo ""
  echo "Example:"
  echo "  ./run.sh test run locustMediatorMsg.py --users 50 --spawn-rate 5 --duration 2m"
}

# Subcommand: test run
cmd_test_run() {
  local scenario="${1:-}"
  shift || true

  if [[ -z "$scenario" ]]; then
    echo "ERROR: No test scenario specified" >&2
    echo "Usage: $0 test run <scenario> [options]" >&2
    echo ""
    cmd_test_list
    exit 1
  fi

  # Parse options
  USERS="${DEFAULT_USERS:-10}"
  SPAWN_RATE="${DEFAULT_SPAWN_RATE:-2}"
  RUN_TIME="${DEFAULT_RUN_TIME:-5m}"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --users)
        USERS="$2"
        shift 2
        ;;
      --spawn-rate)
        SPAWN_RATE="$2"
        shift 2
        ;;
      --duration)
        RUN_TIME="$2"
        shift 2
        ;;
      --headless)
        # Always headless in ACI, ignore
        shift
        ;;
      *)
        echo "ERROR: Unknown option: $1" >&2
        exit 1
        ;;
    esac
  done

  echo "=================================================="
  echo "Run Load Test"
  echo "=================================================="
  echo "Scenario:       ${scenario}"
  echo "Users:          ${USERS}"
  echo "Spawn rate:     ${SPAWN_RATE} users/sec"
  echo "Duration:       ${RUN_TIME}"
  if [[ "$CLUSTER_MODE" == "true" ]]; then
    echo "Mode:           Cluster (master + workers)"
  else
    echo "Mode:           Single instance"
  fi
  echo "=================================================="

  # Set Azure subscription context
  azr account set --subscription "$SUBSCRIPTION_ID"

  # Check if container exists
  if ! azq container show -g "$AKRIDA_RG" -n "$CONTAINER_NAME" -o none; then
    echo "ERROR: ACI container not found. Run ./scripts/bootstrap.sh first." >&2
    exit 1
  fi

  # Generate result filename with timestamp
  TIMESTAMP=$(date +%Y%m%d-%H%M%S)
  RESULT_PREFIX="test-${TIMESTAMP}"

  # Build locust command for owl-akrida
  # owl-akrida runs from /load-agent directory with scenarios in locust-files/
  # Azure CLI handles quote escaping, so just build the command normally
  LOCUST_CMD="locust --headless"

  # Add --master flag in cluster mode so workers can connect
  if [[ "$CLUSTER_MODE" == "true" ]]; then
    LOCUST_CMD+=" --master"
    LOCUST_CMD+=" --master-bind-host 0.0.0.0"
    LOCUST_CMD+=" --master-bind-port 5557"
    # Use actual deployed worker count
    if [[ "$ACTUAL_WORKER_COUNT" -gt 0 ]]; then
      LOCUST_CMD+=" --expect-workers ${ACTUAL_WORKER_COUNT}"
    fi
  fi

  LOCUST_CMD+=" -f locust-files/${scenario}"
  LOCUST_CMD+=" --csv /mnt/results/${RESULT_PREFIX}"
  LOCUST_CMD+=" --html /mnt/results/${RESULT_PREFIX}.html"
  LOCUST_CMD+=" -u ${USERS}"
  LOCUST_CMD+=" -r ${SPAWN_RATE}"
  LOCUST_CMD+=" -t ${RUN_TIME}"

  # Add environment-specific configuration
  [[ -n "${MEDIATION_URL:-}" ]] && LOCUST_CMD+=" --host ${MEDIATION_URL}"

  echo ""
  echo "Command: locust --headless -f locust-files/${scenario} -u ${USERS} -r ${SPAWN_RATE} -t ${RUN_TIME}"
  echo ""

  if [[ "$CLUSTER_MODE" == "true" ]]; then
    echo "Starting master container (will wait for workers)..."

    # Get master IP for worker connections
    MASTER_IP=$(azq container show -g "$AKRIDA_RG" -n "$CONTAINER_NAME" --query "ipAddress.ip" -o tsv)
    echo "Master IP: ${MASTER_IP}"

    # Start master in background - it will wait for workers to connect
    azr container exec \
      --resource-group "$AKRIDA_RG" \
      --name "$CONTAINER_NAME" \
      --exec-command "$LOCUST_CMD" &
    MASTER_PID=$!

    # Wait for master to bind to port 5557
    echo "Waiting 10 seconds for master to start listening..."
    sleep 10

    echo ""
    echo "Starting workers..."

    # Start workers in parallel using the wrapper script created at bootstrap
    WORKER_PIDS=()
    for i in $(seq 1 "$ACTUAL_WORKER_COUNT"); do
      WORKER_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-worker-${i}"
      # Call the script directly - az container exec doesn't handle nested bash well
      WORKER_CMD="/tmp/start-worker.sh ${MASTER_IP} 5557 ${scenario}"

      echo "  Starting worker ${i}/${ACTUAL_WORKER_COUNT}: ${WORKER_NAME}"
      azr container exec \
        --resource-group "$AKRIDA_RG" \
        --name "$WORKER_NAME" \
        --exec-command "$WORKER_CMD" &
      WORKER_PIDS+=($!)

      # Small delay to avoid Azure CLI threading issues when starting multiple execs in parallel
      sleep 0.5
    done

    # Wait for all worker start commands to complete (not the master)
    for pid in "${WORKER_PIDS[@]}"; do
      wait "$pid" 2>/dev/null || true
    done

    echo ""
    echo "Workers started. Waiting 5 seconds for connections..."
    sleep 5

    echo ""
    echo "Verifying worker processes..."
    for i in $(seq 1 "$ACTUAL_WORKER_COUNT"); do
      WORKER_NAME="${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-worker-${i}"
      # Check if worker log file was created (indicates worker started)
      if azq container exec -g "$AKRIDA_RG" -n "$WORKER_NAME" --exec-command "test -f /tmp/worker.log" >/dev/null 2>&1; then
        echo "  ✓ Worker ${i} started (log file exists)"
      else
        echo "  ✗ Worker ${i} may not have started (no log file)"
      fi
    done

    echo ""
    echo "Test running on master with workers. Waiting for completion..."

    # Wait for master to complete the test
    wait "$MASTER_PID" 2>/dev/null || true
  else
    echo "Executing test in ACI container..."
    # Execute command in container (standalone mode)
    azr container exec \
      --resource-group "$AKRIDA_RG" \
      --name "$CONTAINER_NAME" \
      --exec-command "$LOCUST_CMD"
  fi

  echo ""
  echo "=================================================="
  echo "Test Execution Complete"
  echo "=================================================="
  echo "Result prefix: ${RESULT_PREFIX}"
  echo ""
  echo "Download results:"
  echo "  ./run.sh read ${RESULT_PREFIX}"
  echo ""
  echo "View logs:"
  echo "  ./scripts/monitor.sh"
}

# Subcommand: test stop
cmd_test_stop() {
  echo "=================================================="
  echo "Stop Running Test"
  echo "=================================================="

  # Set Azure subscription context
  azr account set --subscription "$SUBSCRIPTION_ID"

  # Check if container exists
  if ! azq container show -g "$AKRIDA_RG" -n "$CONTAINER_NAME" -o none; then
    echo "ERROR: ACI container not found" >&2
    exit 1
  fi

  if [[ "$CLUSTER_MODE" == "true" ]]; then
    echo "Stopping test by restarting master container..."
  else
    echo "Stopping test by restarting container..."
  fi

  azr container restart \
    --resource-group "$AKRIDA_RG" \
    --name "$CONTAINER_NAME" \
    -o none

  echo "✓ Container restarted"
  echo ""
  echo "Note: The container will restart with the default startup command."
  echo "Any running test has been interrupted."
}

# Subcommand: test status
cmd_test_status() {
  echo "=================================================="
  echo "Cluster Status"
  echo "=================================================="

  # Set Azure subscription context
  azr account set --subscription "$SUBSCRIPTION_ID"

  if [[ "$CLUSTER_MODE" != "true" ]]; then
    echo "Not running in cluster mode"
    echo ""
    echo "Single instance container:"
    azr container show -g "$AKRIDA_RG" -n "$AKRIDA_ACI_NAME" \
      --query "{Name:name, State:instanceView.state, IP:ipAddress.ip}" -o table
    return 0
  fi

  echo ""
  echo "Master Container:"
  azr container show -g "$AKRIDA_RG" -n "$AKRIDA_MASTER_NAME" \
    --query "{Name:name, State:instanceView.state, IP:ipAddress.ip}" -o table

  echo ""
  echo "Worker Containers:"
  # List all worker containers matching the pattern
  WORKERS=$(azr container list -g "$AKRIDA_RG" \
    --query "[?starts_with(name, '${DEPLOYMENT_NAME}-${ENVIRONMENT}-akrida-worker-')].{Name:name, State:instanceView.state, IP:ipAddress.ip}" -o table)

  if [[ -z "$WORKERS" || "$WORKERS" == "[]" ]]; then
    echo "  No workers found"
  else
    echo "$WORKERS"
  fi

  echo ""
  echo "To view master logs:"
  echo "  ./scripts/monitor.sh"
  echo ""
  echo "To view worker logs:"
  echo "  ./scripts/monitor.sh worker-1"
  echo "  ./scripts/monitor.sh worker-2"
}

# Main command router
COMMAND="${1:-}"
shift || true

case "$COMMAND" in
  read)
    cmd_read "$@"
    ;;
  test)
    SUBCOMMAND="${1:-}"
    shift || true
    case "$SUBCOMMAND" in
      run)
        cmd_test_run "$@"
        ;;
      list)
        cmd_test_list
        ;;
      stop)
        cmd_test_stop
        ;;
      status)
        cmd_test_status
        ;;
      *)
        show_usage
        ;;
    esac
    ;;
  *)
    show_usage
    ;;
esac
