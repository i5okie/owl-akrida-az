# Akrida Azure ACI Deployment - Design Document

## Overview

This design document describes the architecture and implementation of owl-akrida load testing deployment on Azure Container Instances (ACI) with private networking.

**Purpose**: Enable load testing of DIDComm-based digital identity infrastructure (mediators, issuers, verifiers) using owl-akrida framework in a private, secure Azure environment.

**Status**: Initial implementation complete (Phase 1)

## Architecture

### High-Level Architecture

```
┌───────────────────────────────────────────────────────────────────┐
│ Operator Workstation                                              │
│  - Configuration: .env file                                       │
│  - CLI scripts: bootstrap.sh, run.sh, monitor.sh, cleanup.sh      │
└────────────┬──────────────────────────────────────────────────────┘
             │
             │ Azure CLI commands
             ▼
┌────────────────────────────────────────────────────────────────────┐
│ Azure Subscription                                                 │
│                                                                    │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ Resource Group: {deployment-name}-{env}-akrida               │  │
│  │                                                              │  │
│  │  ┌────────────────────────────────────────────────────────┐  │  │
│  │  │ Storage Account: akrida{subscription-id}               │  │  │
│  │  │  - Azure Files:                                        │  │  │
│  │  │    • akrida-results (CSV/HTML reports)                 │  │  │
│  │  │  - Network rules: Allow akrida subnet                  │  │  │
│  │  └────────────────────────────────────────────────────────┘  │  │
│  │                                                              │  │
│  │  ┌────────────────────────────────────────────────────────┐  │  │
│  │  │ ACI: {deployment-name}-{env}-akrida-aci                │  │  │
│  │  │                                                        │  │  │
│  │  │  Container: Pre-built owl-akrida image                 │  │  │
│  │  │  - Test scenarios included in image                    │  │  │
│  │  │  - Located at: /load-agent/locust-files/               │  │  │
│  │  │                                                        │  │  │
│  │  │  Volume:                                               │  │  │
│  │  │    /mnt/results ← akrida-results                       │  │  │
│  │  │                                                        │  │  │
│  │  │  Network: Private subnet (no public IP)                │  │  │
│  │  │  VNet: your-vnet                                       │  │  │
│  │  │  Subnet: aci-subnet (delegated)                        │  │  │
│  │  └────────────────────────────────────────────────────────┘  │  │
│  └──────────────────────────────────────────────────────────────┘  │
│                                                                    │
│  ┌──────────────────────────────────────────────────────────────┐  │
│  │ Networking Resource Group                                    │  │
│  │  - VNet: your-vnet                                           │  │
│  │  - Subnet: aci-subnet                                        │  │
│  │    Delegation: Microsoft.ContainerInstance/containerGroups   │  │
│  └──────────────────────────────────────────────────────────────┘  │
└────────────────────────────────────────────────────────────────────┘

Test traffic flows from ACI container to target services:
  ACI → Mediator/Issuer/Verifier endpoints
```

### Component Details

#### 1. Storage Account

**Purpose**: Persistent storage for test results

**Configuration**:
- Name: `akrida{subscription-id-first-8-chars}`
- SKU: Standard_LRS
- TLS: 1.2 minimum
- Public access: Disabled
- Network rules: Allow specific VNet subnet

**File Share**:

1. `akrida-results` (50 GB quota)
   - Stores test output: CSV stats, HTML reports, logs
   - Mounted read-write in ACI: `/mnt/results`
   - Downloaded by `run.sh read` command

**Note**: Test scenarios are included in the pre-built owl-akrida container image, not stored in Azure Files.

#### 2. Azure Container Instance (ACI)

**Purpose**: Execute owl-akrida load tests in isolated container

**Specifications**:
- OS: Linux
- Size: Configurable (small/medium/large/custom)
  - Small: 1 vCPU, 2 GB RAM
  - Medium: 2 vCPU, 4 GB RAM (default)
  - Large: 4 vCPU, 8 GB RAM
- Restart Policy: Never (one-shot execution) or Always (development)
- Network: VNet-injected, no public IP

**Container Image**:

**Current Implementation**: Pre-built owl-akrida image

- Image: Official owl-akrida container from [openwallet-foundation/owl-akrida](https://github.com/openwallet-foundation/owl-akrida)
- Test scenarios: Included in image at `/load-agent/locust-files/`
- Available scenarios:
  - locustMediatorMsg.py
  - locustMediatorIssue.py
  - locustMediatorPing.py
  - locustMediatorPresentProof.py
  - locustMediatorPresentProofExisting.py
  - locustMediatorIssueRevoke.py
  - locustFractionMediatorIssueVerify.py
  - locustLiveness.py
- Pros: Fast startup, all dependencies included, versioned releases
- Cons: Custom scenarios require building custom image

**Alternative**: Custom Image (for custom scenarios)

- Fork owl-akrida repository and add custom scenarios
- Build and push to Azure Container Registry
- Set `USE_CUSTOM_IMAGE=true` and `CUSTOM_IMAGE_URL` in `.env`

**Environment Variables**:
All configuration from `.env` file is passed as environment variables:
- Test config: `LOCUST_MIN_WAIT`, `LOCUST_MAX_WAIT`
- Service endpoints: `MEDIATION_URL`, `ISSUER_URL`, `VERIFIER_URL`
- Credentials: `ISSUER_HEADERS`, `VERIFIER_HEADERS`
- Ledger: `LEDGER`, `CRED_DEF`, `SCHEMA`
- Agent: `AGENT_IP`, `CONNECTIONS_PER_AGENT`

#### 3. Networking

**VNet Integration**:
- ACI is injected into existing VNet subnet (no public IP)
- Subnet must be delegated to `Microsoft.ContainerInstance/containerGroups`
- Can use existing container subnet or dedicated subnet for akrida

**Network Flow**:
1. Bootstrap script adds VNet rule to storage account
2. ACI can access storage via private network
3. ACI reaches target services via private or public routes (depending on service deployment)
4. Operator accesses ACI via `az container logs` and `az container exec` commands

**Security**:
- No public IP on ACI (cannot be accessed from internet)
- Storage account blocks public access
- Only VNet-injected resources can access storage
- Authentication to target services via Bearer tokens in headers

## Directory Structure

```
akrida/
  ├── scripts/                 # Management scripts
  │   ├── bootstrap.sh         # Create infrastructure
  │   ├── cleanup.sh           # Delete resources
  │   ├── monitor.sh           # Stream container logs
  │   └── run.sh               # CLI tool (read/test run/test list/test stop)
  │
  ├── results/                 # Local download location (gitignored)
  │   └── *.csv, *.html        # Downloaded test results
  │
  ├── .env.example             # Configuration template
  ├── .env                     # User configuration (gitignored)
  ├── README.md                # User guide
  └── design-doc.md            # This document

Note: Test scenarios are included in the pre-built owl-akrida container image,
not stored locally in this repository.
```

## Configuration Model

### Input Parameters

Configuration is stored in `.env` file with the following categories:

**1. Deployment Identity**
- `DEPLOYMENT_NAME`: Unique name for this deployment (e.g., "candy", "mediator-perf")
- `ENVIRONMENT`: dev/test/prod
- `SUBSCRIPTION_ID`, `LOCATION`: Azure basics

**2. ACI Sizing**
- `ACI_SIZE`: small | medium | large | custom
- `ACI_CPU`, `ACI_MEMORY`: Used when `ACI_SIZE=custom`

**3. Container Image**
- `USE_CUSTOM_IMAGE`: true | false
- `CUSTOM_IMAGE_URL`: URL if using custom image
- `BUILD_IN_ACR`: true | false (future: build in ACR)
- `BASE_IMAGE`: Default base image (locustio/locust:latest)

**4. Networking**
- `HUB_VNET_RG`, `HUB_VNET_NAME`: Existing VNet for injection
- `AKRIDA_SUBNET_NAME`: Subnet for ACI (must be delegated)

**5. Test Configuration**
- `DEFAULT_USERS`, `DEFAULT_SPAWN_RATE`, `DEFAULT_RUN_TIME`: Test defaults
- `MEDIATION_URL`, `ISSUER_URL`, `VERIFIER_URL`: Service endpoints
- `ISSUER_HEADERS`, `VERIFIER_HEADERS`: Authentication
- `LEDGER`, `CRED_DEF`, `SCHEMA`, `CRED_ATTR`: Credential configuration
- All owl-akrida environment variables (25+ options)

### Derived Variables

Scripts automatically derive:
- `AKRIDA_RG`: `{DEPLOYMENT_NAME}-{ENVIRONMENT}-akrida`
- `AKRIDA_ACI_NAME`: `{DEPLOYMENT_NAME}-{ENVIRONMENT}-akrida-aci`
- `STORAGE_ACCOUNT_NAME`: `akrida{SUBSCRIPTION_ID:0:8}`

## Script Responsibilities

### bootstrap.sh

**Purpose**: Create all infrastructure needed for akrida deployment

**Steps**:

1. Validate configuration from `.env`
2. Set Azure subscription context
3. Create resource group (idempotent)
4. Create storage account with results file share (idempotent)
5. Validate VNet and subnet (delegation check, create if needed)
6. Create Network Security Group for subnet (if needed)
7. Configure storage network rules (allow subnet)
8. Deploy ACI container with pre-built owl-akrida image (with prompt if exists)

**Output**:

- Resource group created/validated
- Storage account with results share ready
- VNet subnet configured with ACI delegation
- ACI container running and ready for test execution
- Instructions for next steps

**Idempotency**: Can be run multiple times safely; checks existence before creation

### cleanup.sh

**Purpose**: Remove akrida resources

**Steps**:
1. Delete ACI container (with confirmation)
2. Optionally delete storage account (prompts user, warns about data loss)
3. Optionally delete resource group (prompts user)

**Safety Features**:
- Interactive prompts for destructive operations
- Option to preserve storage (keep test results)
  - *It is important to note that storage account in Azure must have a globally unique name.
    For this reasom, deleting the storage account moves it into soft-delete state for 14 days.
    According to Azure documentation, "After the retention period, the storage account and its data are permanently deleted and cannot be recovered." and "During the retention period, you can recover the deleted storage account with the same name." However, recovery is NOT guaranteed.*
- Non-interactive mode via environment variables:
  - `AUTO_YES=1`: Skip confirmations
  - `DELETE_STORAGE=true`: Delete storage
  - `DELETE_RG=true`: Delete resource group

### monitor.sh

**Purpose**: Stream real-time logs from ACI container

**Features**:
- Shows container state before streaming
- Follows logs with `--follow` flag
- Supports tail mode (last N lines)
- Ctrl+C to exit

**Usage**:
```bash
./scripts/monitor.sh           # Stream logs
FOLLOW=false TAIL=50 ./scripts/monitor.sh  # Last 50 lines
```

### run.sh

**Purpose**: CLI tool for managing test execution and results

**Subcommands**:

1. **`read [result-name]`**
   - Lists available results in Azure Files
   - Downloads specific result set or all results
   - Saves to local `akrida/results/` directory
   - Downloads all related files: `*_stats.csv`, `*_failures.csv`, `*.html`

2. **`test list`**
   - Shows available test scenarios from owl-akrida image
   - Lists all 8 built-in scenarios with descriptions

3. **`test run <scenario> [options]`**
   - Executes test scenario in ACI container
   - Options: `--users`, `--spawn-rate`, `--duration`
   - Generates timestamped result files
   - Uses `az container exec` to run locust in headless mode
   - Reports result prefix for later download

4. **`test stop`**
   - Restarts ACI container to interrupt running test
   - Use with restart policy "Always"

## Operational Workflows

### Initial Setup (One-time)

```bash
# 1. Copy and configure environment
cd akrida
cp .env.example .env
vim .env  # Configure all variables

# 2. Bootstrap infrastructure
./scripts/bootstrap.sh

# 3. Verify container is ready
./scripts/monitor.sh
```

### Run a Load Test

```bash
# 1. List available tests
./scripts/run.sh test list

# 2. Run test
./scripts/run.sh test run locustMediatorMsg.py \
  --users 100 \
  --spawn-rate 10 \
  --duration 5m

# 3. Monitor execution
./scripts/monitor.sh

# 4. Download results
./scripts/run.sh read test-20250107-143022

# 5. Review results locally
open akrida/results/test-20250107-143022_stats.csv
open akrida/results/test-20250107-143022.html
```

### Cleanup After Testing

```bash
# Delete ACI only (keep storage)
./scripts/cleanup.sh

# Delete everything
DELETE_STORAGE=true DELETE_RG=true ./scripts/cleanup.sh
```

## Technical Decisions & Rationale

### 1. Pre-built owl-akrida Image vs Base Image + Runtime Install

**Decision**: Use pre-built owl-akrida container image

**Rationale**:

- Fast startup (no installation needed)
- All test scenarios included and ready to use
- Versioned releases from owl-akrida project
- Production-ready and well-tested
- No internet access required for dependencies
- Simplified deployment (single image reference)

**Trade-offs**:

- Custom scenarios require building custom image (fork + build)
- Tied to owl-akrida release cycle for scenario updates

**Alternative**: For custom scenarios:

- Fork owl-akrida repository
- Add custom scenarios to `locust-files/` directory
- Build and push to Azure Container Registry
- Configure `.env` with `USE_CUSTOM_IMAGE=true`

### 2. Shared Runner Subnet vs Dedicated Subnet

**Decision**: Use existing `gh-runner-{env}-subnet` by default

**Rationale**:
- Subnet already exists and has proper delegation
- Simplifies networking (no new subnet creation)
- Cost-effective (no wasted IP space)
- Aligns with existing infrastructure patterns

**Alternative**: Dedicated `akrida-{env}-subnet` if:
- Need different NSG rules
- Want complete isolation from runners
- Runner subnet too small

### 3. Storage Account per Deployment vs Shared

**Decision**: One storage account per subscription (shared across deployments)

**Rationale**:
- Simplified naming: `akrida{subscription-id}`
- Cost-effective (minimize storage accounts)
- File shares separate by deployment anyway
- Easier cleanup (no orphaned storage accounts)

**Trade-offs**:
- Must clean up file shares manually between deployments
- Slightly higher blast radius

### 4. Azure Files vs Blob Storage

**Decision**: Use Azure Files for both scenarios and results

**Rationale**:
- ACI native support for Azure Files volume mounts
- Direct read/write during test execution
- No post-processing needed (results written in real-time)
- Standard file system semantics (easier debugging)

**Alternative Considered**: Blob storage
- Requires application code changes
- Less ergonomic for container mounts

### 5. Restart Policy: Never vs Always

**Decision**: Default to "Never" (one-shot), configurable

**Rationale**:
- Most load tests are bounded (run and finish)
- Prevents runaway containers
- Clear lifecycle (container stops when test completes)
- Can override to "Always" for development/debugging

### 6. VNet Injection vs Public IP

**Decision**: Always use VNet injection, never public IP

**Rationale**:
- Aligns with repository policy (private networking)
- Security best practice (no internet exposure)
- Consistent with runner infrastructure
- Access via `az container logs` and `az container exec` (no SSH needed)

## Limitations & Constraints

### Current Limitations

1. **No Managed Identity for Storage**: Azure Files mount requires storage account key
   - **Impact**: Keys stored in ACI environment (secure but not ideal)
   - **Future**: Investigate Azure Files SMB with managed identity

2. **No Distributed Testing**: Current implementation single ACI container
   - **Future Enhancement**: Master + worker ACI containers for large-scale testing

3. **Manual Test Execution**: Tests triggered via `run.sh` command
   - **Future Enhancement**: GitHub Actions workflow for scheduled/automated tests

4. **No Built-in Metrics**: Results stored as files, no dashboarding
   - **Future Enhancement**: Integrate with Azure Monitor, Grafana

5. **Built-in Scenarios Only**: Using pre-built owl-akrida image
   - **Impact**: Custom scenarios require building custom image
   - **Workaround**: Fork owl-akrida, add scenarios, build custom image

### Azure Constraints

1. **ACI Size Limits**: >4 vCPU or >16 GB requires quota request
2. **Subnet Delegation**: Once delegated to ACI, cannot be used for VMs
3. **Region Availability**: ACI availability varies by region

## Future Enhancements

### Phase 2: Production Hardening

1. **ARM Template Deployment**
   - Replace CLI commands with declarative ARM/Bicep
   - Simplified updates and rollbacks
   - Infrastructure as Code benefits

2. **Managed Identity for Storage**
   - Investigate Azure Files auth with MI
   - Remove dependency on storage keys

3. **Container Image Versioning**
   - Pin to specific owl-akrida version tags
   - Automated image updates via Dependabot
   - Custom image registry for forks

### Phase 3: Automation & Integration

1. **GitHub Actions Workflow**
   - Scheduled test execution (nightly/weekly)
   - Automated result collection and analysis
   - Slack/Teams notifications on completion

2. **Distributed Testing**
   - Master ACI + worker ACIs for massive scale
   - Automatic scaling based on test parameters

3. **Results Visualization**
   - Parse CSV results into Azure Monitor metrics
   - Grafana dashboards for trend analysis
   - Alerts on performance degradation

### Phase 4: Azure CLI Extension

Long-term vision: Package as Azure CLI extension

```bash
# Install extension
az extension add --name akrida

# Bootstrap
az akrida bootstrap --name candy --environment dev --size medium

# Run test
az akrida test run --scenario test-one.py --users 100 --duration 5m

# Get results
az akrida results download --name test-20250107-143022

# Cleanup
az akrida cleanup --delete-storage
```

**Benefits**:
- Professional UX with --help, tab completion, parameter validation
- Integration with Azure authentication and RBAC
- Discovery via `az extension list-available`
- Version management and auto-updates

## Security Considerations

### Authentication & Authorization

1. **Azure Access**: Operator must have Azure RBAC permissions
   - Contributor on resource group (create/delete resources)
   - Storage Account Contributor (manage file shares)
   - Network Contributor (validate subnets)

2. **Target Service Auth**: Bearer tokens in ISSUER_HEADERS, VERIFIER_HEADERS
   - Stored in `.env` file (gitignored)
   - Passed as environment variables to ACI (encrypted at rest)

3. **Storage Access**: Account keys used for Azure Files mounts
   - Keys retrieved just-in-time during bootstrap
   - Passed to ACI via secure parameters

### Network Security

1. **No Public IP**: ACI has no internet-facing endpoint
2. **VNet Injection**: ACI uses private subnet with NSG rules
3. **Storage Network Rules**: Only allowed subnets can access storage
4. **TLS**: All connections use TLS 1.2+

### Data Protection

1. **Results in Storage**: Encrypted at rest (Azure Storage encryption)
2. **Credentials in Environment**: Encrypted at rest (ACI platform)
3. **Local Configuration**: `.env` file gitignored, not committed

## Troubleshooting Guide

### Common Issues

**Issue**: ACI fails to start - "Subnet not delegated"
**Solution**: Run delegation command:
```bash
az network vnet subnet update \
  --name <your-subnet-name> \
  --vnet-name <your-vnet-name> \
  --resource-group <your-networking-rg> \
  --delegations Microsoft.ContainerInstance/containerGroups
```

**Issue**: Storage mount fails - "Network rules"
**Solution**: Check VNet rule exists:
```bash
az storage account network-rule list \
  --account-name akrida... \
  --resource-group ... \
  --query "virtualNetworkRules[].{subnet:subnet.id}"
```

**Issue**: Test hangs or times out
**Solution**:
1. Check container logs: `./scripts/monitor.sh`
2. Verify service endpoints are reachable from VNet
3. Check authentication headers are correct

**Issue**: Cannot download results - "File not found"
**Solution**:
1. List files: `./scripts/run.sh read` (shows available results)
2. Check test actually ran and completed
3. Verify timestamp matches

## Appendix

### Locust Headless Mode

Owl-akrida uses Locust as test execution engine. In headless mode:

**Command Structure**:
```bash
locust --headless \
  -f /path/to/locustfile.py \
  --csv /path/to/results \
  --html /path/to/results.html \
  -u <users> \
  -r <spawn-rate> \
  -t <duration>
```

**Output Files**:
- `{prefix}_stats.csv`: Aggregate statistics per endpoint
- `{prefix}_stats_history.csv`: Time-series data
- `{prefix}_failures.csv`: Failed requests
- `{prefix}_exceptions.csv`: Python exceptions
- `{prefix}.html`: HTML report with charts

**Exit Codes**:
- 0: Success (no failures)
- 1: Test had failures (configurable threshold)

### Azure Files Volume Mount

**Authentication**: Storage account key required
**Protocol**: SMB 3.0
**Mount Options**: Automatically configured by Azure CLI
**Permissions**: Container runs as root to mount CIFS

**Limitations**:

- Windows containers not supported
- Must use root user

**Note**: Current implementation only needs single volume mount for results, simplifying the deployment.

## Change Log

- **2025-11-10**: Updated to use pre-built owl-akrida image
  - Switched from base image + runtime install to pre-built owl-akrida container
  - Removed test-scenarios directory (scenarios now in image)
  - Simplified storage to single file share (results only)
  - Updated all documentation to reflect image-based approach
  - Added subnet auto-creation and NSG configuration

- **2025-01-07**: Initial design and implementation (Phase 1)
  - Basic bootstrap/cleanup scripts
  - Single ACI deployment
  - Base image + runtime install approach
  - Azure Files for scenarios and results
  - CLI tool (run.sh) for test management
