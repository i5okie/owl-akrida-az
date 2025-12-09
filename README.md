# Akrida Load Testing on Azure

Load testing framework for DIDComm-based digital identity infrastructure using [owl-akrida](https://github.com/openwallet-foundation/owl-akrida) on Azure Container Instances.

## What is This?

This toolkit enables you to:

- **Deploy** owl-akrida load testing infrastructure on Azure with private networking
- **Execute** performance tests against mediators, issuers, and verifiers
- **Monitor** test execution in real-time
- **Collect** detailed test results (CSV, HTML reports)
- **Cleanup** resources after testing

All infrastructure runs in **private Azure VNets** with no public IP addresses, following security best practices.

## Quick Start

### Prerequisites

- Azure CLI installed and authenticated
- Azure subscription with:
  - Existing VNet (subnet will be created automatically)
  - Contributor/Network Contributor permissions
- Test target endpoints (mediator, issuer, verifier URLs)

### 1. Configure Environment

```bash
cd akrida
cp .env.example .env
vim .env  # Configure all required variables
```

Key variables to configure:

- `DEPLOYMENT_NAME`: Unique name (e.g., "candy", "mediator-perf")
- `ENVIRONMENT`: dev/test/prod
- `SUBSCRIPTION_ID`, `LOCATION`: Azure basics
- `MEDIATION_URL`, `ISSUER_URL`, `VERIFIER_URL`: Test targets
- `ISSUER_HEADERS`, `VERIFIER_HEADERS`: Authentication tokens

See [.env.example](.env.example) for complete configuration reference.

### 2. Bootstrap Infrastructure

```bash
./scripts/bootstrap.sh
```

This creates:

- Resource group: `{deployment-name}-{env}-akrida`
- Dedicated subnet (delegated to ACI, no public IP)
- Storage account with Azure Files (for test results)
- ACI container in private subnet running pre-built owl-akrida image

### 3. Run a Load Test

```bash
# List available test scenarios (from owl-akrida image)
./scripts/run.sh test list

# Run a test
./scripts/run.sh test run locustMediatorMsg.py \
  --users 100 \
  --spawn-rate 10 \
  --duration 5m
```

### 4. Monitor Execution

```bash
# Stream real-time logs
./scripts/monitor.sh
```

### 5. Download Results

```bash
# List available results
./scripts/run.sh read

# Download specific result
./scripts/run.sh read test-20250107-143022

# Results saved to: akrida/results/
```

### 6. Cleanup

```bash
# Delete ACI only (keep storage)
./scripts/cleanup.sh

# Delete everything (WARNING: loses all results)
DELETE_STORAGE=true DELETE_RG=true ./scripts/cleanup.sh
```

## Architecture

```
Operator → Azure CLI → ACI (private subnet) → Test Targets
                       ↓
                   Azure Files (results only)
```

**Key Features:**

- **Private networking**: No public IPs, VNet-injected
- **Pre-built image**: Uses owl-akrida container image with scenarios included
- **Persistent storage**: Azure Files for test results
- **Headless operation**: Locust runs without web UI
- **Secure**: Bearer token auth, TLS 1.2+, encrypted storage

See [design-doc.md](design-doc.md) for detailed architecture.

## Available Commands

### bootstrap.sh

Create all infrastructure for akrida deployment.

```bash
./scripts/bootstrap.sh
```

**What it does:**

1. Creates resource group and storage account
2. Creates Azure Files share for test results
3. Configures VNet subnet with ACI delegation
4. Configures storage network rules
5. Deploys ACI container with pre-built owl-akrida image

### cleanup.sh

Remove akrida resources.

```bash
./scripts/cleanup.sh
```

**Options:**

- `AUTO_YES=1`: Skip confirmation prompts
- `DELETE_STORAGE=true`: Delete storage account (loses results)
- `DELETE_RG=true`: Delete entire resource group

**Interactive mode:** Prompts for each destructive operation

### monitor.sh

Stream real-time container logs.

```bash
./scripts/monitor.sh              # Follow logs (Ctrl+C to exit)
```

Print last 50 lines without following:

```bash
FOLLOW=false TAIL=50 ./scripts/monitor.sh  # Last 50 lines
```

### run.sh

CLI tool for test execution and results management.

**Subcommands:**

```bash
# List test scenarios
./scripts/run.sh test list

# Run a test
# This heavily relies on completed .env configuration with required variables.
# Please refer to owl-akrida documentation for details on each scenario. https://github.com/openwallet-foundation/owl-akrida/blob/main/docs/RUNNING.md
./scripts/run.sh test run <scenario> [options]
  --users <N>         # Concurrent users (default: 10)
  --spawn-rate <N>    # Users/second (default: 2)
  --duration <time>   # Test duration: 5m, 1h, 300s (default: 5m)

# Stop running test
./scripts/run.sh test stop

# Download results
./scripts/run.sh read [result-name]
```

**Examples:**

```bash
# Run light test (10 users)
./scripts/run.sh test run locustMediatorMsg.py

# Run heavy test (500 users, 5 minutes)
./scripts/run.sh test run locustMediatorIssue.py \
  --users 500 \
  --spawn-rate 20 \
  --duration 5m

# Download all results
./scripts/run.sh read all

# Download specific result
./scripts/run.sh read test-20250107-143022
```

## Test Scenarios

Test scenarios are included in the pre-built [owl-akrida](https://github.com/openwallet-foundation/owl-akrida) container image. The scenarios are located in the `/load-agent/locust-files/` directory inside the container.

**Available scenarios:**

- **locustMediatorMsg.py**: Mediator message load test
- **locustMediatorIssue.py**: Issue credentials through mediator
- **locustMediatorPing.py**: Ping test through mediator
- **locustMediatorPresentProof.py**: Present proof protocol test
- **locustMediatorPresentProofExisting.py**: Present proof with existing connections
- **locustMediatorIssueRevoke.py**: Issue and revoke credentials
- **locustFractionMediatorIssueVerify.py**: Fraction of users issuing and verifying
- **locustLiveness.py**: Liveness/health check test

For more details about these scenarios and the owl-akrida framework, see the [owl-akrida GitHub repository](https://github.com/openwallet-foundation/owl-akrida).

## Configuration Guide

### Required Variables

**Azure Infrastructure:**

```bash
DEPLOYMENT_NAME="load-test"       # Unique deployment name
ENVIRONMENT="dev"                 # dev/test/prod
SUBSCRIPTION_ID="..."             # Azure subscription ID
LOCATION="canadacentral"          # Azure region

# Networking (existing VNet, subnet created automatically)
HUB_VNET_RG="my-networking-rg"       # Resource group containing your VNet
HUB_VNET_NAME="my-vnet"              # Your existing VNet name
AKRIDA_SUBNET_NAME="akrida-subnet"   # Subnet name (created if doesn't exist)
AKRIDA_SUBNET_PREFIX="10.0.4.0/28"   # CIDR for subnet (e.g., /28 = 16 IPs)
```

**ACI Sizing:**

```bash
ACI_CPU="2"        # vCPU count (1-31)
ACI_MEMORY="4"     # Memory in GB (1-240)
# Guidelines: Light testing ~1/2, Moderate ~2/4, Heavy ~4/8
```

**Test Configuration:**

```bash
# Service endpoints
MEDIATION_URL="https://mediator.example.com"
ISSUER_URL="https://issuer.example.com"
VERIFIER_URL="https://verifier.example.com"

# Authentication (Bearer tokens)
ISSUER_HEADERS='{"Authorization": "Bearer YOUR_TOKEN"}'
VERIFIER_HEADERS='{"Authorization": "Bearer YOUR_TOKEN"}'

# Ledger configuration
LEDGER="candy"  # bcovrin | candy | sovrin-staging
CRED_DEF="..."  # Credential definition ID
SCHEMA="..."    # Schema ID

# Test defaults
DEFAULT_USERS="10"
DEFAULT_SPAWN_RATE="2"
DEFAULT_RUN_TIME="5m"
```

See [.env.example](.env.example) for complete reference.

### Optional Variables

**Container Image:**

```bash
USE_CUSTOM_IMAGE="false"          # Use custom pre-built image?
CUSTOM_IMAGE_URL="myacr.azurecr.io/owl-akrida:v1.0"
BASE_IMAGE="locustio/locust:latest"
```

**Storage:**

```bash
STORAGE_ACCOUNT_NAME="akrida..."  # Auto-generated if not set
RESULTS_SHARE="akrida-results"     # Azure Files share for test results
```

**Restart Policy:**

```bash
RESTART_POLICY="Never"  # Never | OnFailure | Always
# - Never: One-shot test (recommended for automation)
# - Always: Keep running (for development/debugging)
```

## Troubleshooting

### ACI fails to start - "Subnet delegation error"

**Cause:** Subnet lacks proper delegation to `Microsoft.ContainerInstance/containerGroups`

**Note:** The bootstrap script automatically creates and delegates the subnet, so this error should be rare. It may occur if:
- The subnet was manually created without delegation
- Delegation was manually removed after bootstrap

**Solution:**

The bootstrap script will automatically add delegation if missing. Simply re-run:

```bash
./scripts/bootstrap.sh
```

**Manual fix (if needed):**

```bash
az network vnet subnet update \
  --name <your-subnet-name> \
  --vnet-name <your-vnet-name> \
  --resource-group <your-networking-rg> \
  --delegations Microsoft.ContainerInstance/containerGroups
```

### Storage mount fails - "Network rules"

**Cause:** VNet rule missing from storage account

**Solution:**

```bash
# Check existing rules
az storage account network-rule list \
  --account-name <storage-account> \
  --resource-group <rg> \
  --query "virtualNetworkRules"

# Re-run bootstrap to add rule
./scripts/bootstrap.sh
```

### Test hangs or times out

**Debugging steps:**

1. Check container logs:

   ```bash
   ./scripts/monitor.sh
   ```

2. Verify service endpoints are reachable from VNet
3. Check authentication headers are correct
4. Verify owl-akrida installed successfully (check startup logs)

### Cannot download results - "File not found"

**Debugging steps:**

1. List available results:

   ```bash
   ./scripts/run.sh read
   ```

2. Check test actually ran and completed (monitor logs)
3. Verify timestamp matches result name

### Slow container startup

**Cause:** ACI pulling the container image from the registry

**Solutions:**

1. **First deployment**: Initial image pull may take 1-2 minutes (normal)
2. **Subsequent deployments**: Image is cached and startup is faster (~30 seconds)
3. **Custom images**: If using a custom image, ensure it's in a nearby Azure Container Registry for faster pulls

## Understanding Results

Test execution generates multiple output files:

**CSV Files:**

- `{prefix}_stats.csv`: Aggregate statistics per endpoint
  - Request counts, response times (min/max/median/p95/p99)
  - Requests/second, failures
- `{prefix}_stats_history.csv`: Time-series data (every 2 seconds)
- `{prefix}_failures.csv`: Failed requests with error messages
- `{prefix}_exceptions.csv`: Python exceptions during test

**HTML Report:**

- `{prefix}.html`: Visual dashboard with charts
  - Response time graphs
  - RPS over time
  - Failure/exception details

**Opening results:**

```bash
cd akrida/results

# CSV analysis
open test-20250107-143022_stats.csv

# HTML dashboard
open test-20250107-143022.html
```

## Distributed Load Testing (Clustering)

For large-scale load testing beyond single container capacity, akrida supports distributed testing with multiple worker containers.

### Why Use Clustering?

- **Scale beyond limits:** Test with 5000+ concurrent users
- **Distribute load:** Multiple workers generate load in parallel
- **Cost-efficient:** Only use when needed, scale down after testing

### Quick Start with Clustering

**1. Enable in configuration:**

```bash
# Edit .env
ENABLE_CLUSTERING="true"
WORKER_COUNT="3"           # Deploy 3 workers
WORKER_CPU="2"             # Each worker: 2 vCPU
WORKER_MEMORY="4"          # Each worker: 4 GB
```

**2. Bootstrap cluster:**

```bash
./scripts/bootstrap.sh
```

Creates:
- 1 master container (orchestration)
- 3 worker containers (load generation)
- All in same private subnet

**3. Run tests (same as before):**

```bash
./scripts/run.sh test run locustMediatorMsg.py \
  --users 1000 \
  --spawn-rate 50 \
  --duration 5m
```

Master automatically distributes load across workers!

### How It Works

**Architecture:**
```
Master (10.0.4.4) ← Worker 1 (10.0.4.5)
      ↑           ← Worker 2 (10.0.4.6)
      ↑           ← Worker 3 (10.0.4.7)
```

- **Master:** Orchestrates test, aggregates results
- **Workers:** Generate load, report to master
- **Communication:** Private IPs over TCP port 5557
- **Results:** Master writes to Azure Files (single result set)

### Sizing Recommendations

| Target Users | Worker Count | Worker Size | Total Cost/hr |
|--------------|--------------|-------------|---------------|
| 100-500 | 2 | small | ~$0.36 |
| 500-2000 | 3 | medium | ~$0.96 |
| 2000-5000 | 5 | medium | ~$1.44 |
| 5000+ | 8-10 | large | ~$4.00+ |

**Tip:** Master can be smaller (doesn't generate load). Example:
```bash
ACI_CPU="1"                # Master: 1 vCPU
ACI_MEMORY="2"             # Master: 2 GB
WORKER_CPU="2"             # Workers: 2 vCPU each
WORKER_MEMORY="4"          # Workers: 4 GB each
```

### Advanced Configuration

#### LOCUST_EXPECT_WORKERS (Auto-configured)

⚠️ **IMPORTANT:** Do NOT set `LOCUST_EXPECT_WORKERS` manually in your `.env` file!

The bootstrap script automatically configures this variable:

- When `ENABLE_CLUSTERING="true"`: Sets to `WORKER_COUNT` (e.g., "2")
- When `ENABLE_CLUSTERING="false"`: Sets to empty (standalone mode)

#### Why this matters

- Setting it manually to an empty string causes locust to fail with: `error: argument --expect-workers: invalid int value: ''`
- The bootstrap script ensures it's only set when needed and with the correct value

#### Other Auto-configured Variables

- `LOCUST_MODE`: Set to "master", "worker", or "standalone" by bootstrap
- `MASTER_HOST`: Auto-discovered master IP for worker containers
- `LOCUST_MASTER_BIND_HOST`: Master bind address (default: 0.0.0.0)
- `LOCUST_MASTER_BIND_PORT`: Master-worker communication port (default: 5557)

Leave these at their defaults in `.env` unless you have specific networking requirements.

### Monitoring Cluster

```bash
# Monitor master (aggregated stats)
./scripts/monitor.sh

# Monitor specific worker
./scripts/monitor.sh worker-1
./scripts/monitor.sh worker-2
./scripts/monitor.sh worker-3
```

**Master logs show:**
- Worker connections: "Worker worker-1 connected"
- Aggregated statistics
- Test progress

**Worker logs show:**
- Connection status
- Individual load generation
- Local errors

### Managing Clusters

**Check status:**
```bash
# List all containers
az container list -g {deployment}-{env}-akrida -o table

# Get master IP
az container show -g {rg} -n {deployment}-{env}-akrida-master \
  --query "ipAddress.ip" -o tsv
```

**Cleanup:**
```bash
./scripts/cleanup.sh
```

Automatically detects and removes all cluster containers (master + all workers).

### Troubleshooting

**Issue: Workers not connecting**

Check master logs for worker connections:
```bash
az container logs -g {rg} -n {deployment}-{env}-akrida-master | grep -i worker
```

Should see: "Worker worker-1 connected", "Worker worker-2 connected", etc.

**Issue: Lower than expected throughput**

1. Verify all workers connected (check master logs)
2. Check worker CPU/memory usage
3. Ensure workers have adequate sizing
4. Increase worker count

**See [clustering-plan.md](clustering-plan.md) for detailed troubleshooting.**

### Disabling Clustering

To return to single instance mode:

```bash
# Edit .env
ENABLE_CLUSTERING="false"

# Cleanup existing cluster
./scripts/cleanup.sh

# Deploy single instance
./scripts/bootstrap.sh
```

## Advanced Usage

### Custom Test Scenarios

To use custom test scenarios, you have two options:

**Option 1: Build a custom container image** (Recommended)

1. Fork or extend the [owl-akrida](https://github.com/openwallet-foundation/owl-akrida) repository
2. Add your custom scenarios to the `locust-files/` directory
3. Build and push to Azure Container Registry:

   ```bash
   docker build -t myacr.azurecr.io/owl-akrida-custom:v1.0 .
   docker push myacr.azurecr.io/owl-akrida-custom:v1.0
   ```

4. Update your `.env` file:

   ```bash
   USE_CUSTOM_IMAGE=true
   CUSTOM_IMAGE_URL=myacr.azurecr.io/owl-akrida-custom:v1.0
   ```

5. Re-run bootstrap to deploy with custom image

**Option 2: Use container exec** (For testing)

You can copy scenario files directly into the running container for quick testing:

```bash
# Copy scenario into container
az container exec \
  --resource-group <rg> \
  --name <aci-name> \
  --exec-command "bash -c 'cat > /load-agent/locust-files/my-test.py << EOF
# Your Python code here
EOF'"
```

For production use, always use Option 1 with a custom image.

### Non-Interactive Cleanup

For CI/CD or scripted cleanup:

```bash
# Delete everything without prompts
AUTO_YES=1 DELETE_STORAGE=true DELETE_RG=true ./scripts/cleanup.sh
```

### Multiple Deployments

Run multiple independent deployments:

```bash
# Deployment 1: mediator testing
cp .env .env.mediator
vim .env.mediator  # Set DEPLOYMENT_NAME="mediator-perf"
ENV_FILE=.env.mediator ./scripts/bootstrap.sh

# Deployment 2: issuer testing
cp .env .env.issuer
vim .env.issuer  # Set DEPLOYMENT_NAME="issuer-perf"
ENV_FILE=.env.issuer ./scripts/bootstrap.sh
```

## Security Considerations

### Network Security

- **No public IP**: ACI has no internet-facing endpoint
- **Private VNet**: Traffic flows through private subnet
- **Storage network rules**: Only allowed subnets can access
- **TLS encryption**: All connections use TLS 1.2+

### Authentication

- **Bearer tokens**: Stored in `.env` file (gitignored)
- **Azure RBAC**: Operator needs Contributor permissions
- **Storage keys**: Retrieved just-in-time, passed securely to ACI

### Data Protection

- **Results encrypted at rest**: Azure Storage encryption
- **Credentials in environment**: Encrypted at rest in ACI platform
- **.env not committed**: Add to .gitignore

## Performance Guidelines

### ACI Sizing Recommendations

| Workload | Users | ACI Size | CPU/Memory |
|----------|-------|----------|------------|
| Light testing | 1-50 | small | 1 vCPU, 2 GB |
| Development | 50-200 | medium | 2 vCPU, 4 GB |
| Performance testing | 200-1000 | large | 4 vCPU, 8 GB |
| Load testing | 1000+ | custom | 8+ vCPU, 16+ GB* |

*Requires Azure quota increase for >4 vCPU or >16 GB

### Test Duration Recommendations

- **Smoke test**: 1-2 minutes (verify connectivity)
- **Performance test**: 5-10 minutes (measure steady-state)
- **Soak test**: 30-60 minutes (detect memory leaks)
- **Stress test**: 10-20 minutes (find breaking point)

### Cost Optimization

**ACI Pricing:** ~$0.50-2.00 per hour (depending on size)

**Tips:**

1. Use `RESTART_POLICY="Never"` for automated tests (container stops after completion)
2. Delete ACI after test: `./scripts/cleanup.sh` (keep storage)
3. Use "small" size for development, "medium/large" for actual testing
4. Share storage account across deployments (already default behavior)

## Support & Contributing

### Reporting Issues

Issues related to this deployment toolkit:

- Open issue in this repository
- Include: error logs, configuration (redact secrets), steps to reproduce

Issues related to owl-akrida itself:

- Report to: https://github.com/openwallet-foundation/owl-akrida/issues

### Documentation

- **User guide**: This README
- **Architecture**: [design-doc.md](design-doc.md)
- **Test scenarios**: Built into [owl-akrida](https://github.com/openwallet-foundation/owl-akrida) image
- **Configuration reference**: [.env.example](.env.example)

### Related Projects

- [owl-akrida](https://github.com/openwallet-foundation/owl-akrida) - Load testing framework
- [Locust](https://locust.io/) - Python load testing tool
- [Hyperledger Aries](https://www.hyperledger.org/projects/aries) - DIDComm protocols

## License

This deployment toolkit follows the license of the parent repository.

owl-akrida is licensed under Apache 2.0.

## Changelog

See [design-doc.md](design-doc.md) for implementation history and roadmap.
