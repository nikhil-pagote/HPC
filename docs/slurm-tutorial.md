# SLURM Learning Lab — Comprehensive Tutorial

A hands-on guide to understanding and using SLURM through a local containerised cluster running on Pop!_OS via `podman play kube`.

---

## Table of Contents

1. [Overview](#1-overview)
2. [Prerequisites](#2-prerequisites)
3. [Project Structure](#3-project-structure)
4. [Cluster Lifecycle](#4-cluster-lifecycle)
5. [SLURM Fundamentals](#5-slurm-fundamentals)
6. [AI/ML Workload Walkthroughs](#6-aiml-workload-walkthroughs)
7. [Monitoring and Accounting](#7-monitoring-and-accounting)
8. [Troubleshooting](#8-troubleshooting)
9. [Project Slinky — SLURM on Kubernetes](#9-project-slinky--slurm-on-kubernetes)
10. [Apptainer — HPC-Native Containers (Next Step)](#10-apptainer--hpc-native-containers-next-step)

---

## 1. Overview

### What This Lab Is

This is a self-contained SLURM (Simple Linux Utility for Resource Management) cluster running entirely inside Podman containers on your local Pop!_OS machine. It simulates the environment found on real HPC (High-Performance Computing) clusters — the same system used by national supercomputers, university research clusters, and large-scale AI training infrastructure (e.g., NVIDIA DGX SuperPOD, AWS ParallelCluster).

The goal is to practice real SLURM workflows — job submission, multi-node distribution, GPU resource allocation, hyperparameter sweeps, fairshare scheduling — without needing access to actual HPC hardware.

### Architecture: Six Pods

The cluster is made up of six pods deployed via `podman play kube`. Each pod has its own hostname matching its name:

```mermaid
graph TD
    PK[podman play kube slurm-cluster.yaml] --> DNS[aardvark-dns<br/>inter-pod DNS]

    DNS --> MI[munge-init<br/>one-shot: writes munge.key<br/>restartPolicy: Never]
    DNS --> MDB[mariadb<br/>MariaDB 10.11<br/>port 3306]
    DNS --> DDB[slurmdbd<br/>accounting daemon<br/>port 6819]
    DNS --> CTL[slurmctld<br/>scheduler / controller<br/>port 6817]
    DNS --> N1[node01<br/>compute · slurmd<br/>4 CPU · 4 GB · 2× fake_a100<br/>port 6818]
    DNS --> N2[node02<br/>compute · slurmd<br/>4 CPU · 4 GB · 2× fake_a100<br/>port 6818]

    MI -- writes munge.key --> PVC_MK[(munge-key PVC)]
    PVC_MK -- shared auth --> DDB
    PVC_MK -- shared auth --> CTL
    PVC_MK -- shared auth --> N1
    PVC_MK -- shared auth --> N2

    MDB -- accounting data --> DDB
    DDB -- job accounting --> CTL
    CTL -- job dispatch --> N1
    CTL -- job dispatch --> N2
```

| Pod | Role | Key Detail |
|-----|------|------------|
| `munge-init` | Auth key generator | Runs once (`restartPolicy: Never`), writes `/etc/munge/munge.key` to the `munge-key` PVC, then exits |
| `mariadb` | Accounting database | MariaDB 10.11; stores job history, user accounting, fairshare data |
| `slurmdbd` | SLURM accounting daemon | Bridges SLURM to MariaDB; listens on port 6819 |
| `slurmctld` | Scheduler / controller | The brain of the cluster; manages the job queue and resource allocation; port 6817 |
| `node01` | Compute node | Runs `slurmd`; executes jobs; 4 CPUs, 4 GB RAM, 2 fake GPUs (fake_a100) |
| `node02` | Compute node | Same as node01; having two nodes enables multi-node job practice |

### Shared Persistent Volumes (PVCs)

```mermaid
graph LR
    PVC1[(munge-key)] --> DDB[slurmdbd]
    PVC1 --> CTL[slurmctld]
    PVC1 --> N1[node01]
    PVC1 --> N2[node02]

    PVC2[(shared-jobs<br/>/data/slurm-jobs)] --> CTL
    PVC2 --> N1
    PVC2 --> N2

    PVC3[(slurm-logs<br/>/var/log/slurm)] --> CTL
    PVC3 --> DDB
    PVC3 --> N1
    PVC3 --> N2

    PVC4[(slurmctld-state<br/>/var/spool/slurmctld)] --> CTL
    PVC5[(mariadb-data<br/>/var/lib/mysql)] --> MDB[mariadb]
```

### Why `podman play kube` Instead of `podman-compose`

`podman play kube` consumes standard Kubernetes Pod and PVC YAML manifests. Each Pod in the manifest gets its own:

- **Hostname** — `hostname: slurmctld` means the container actually resolves as `slurmctld` on the network, which is exactly what SLURM's config (`SlurmctldHost=slurmctld`, `AccountingStorageHost=slurmdbd`, `StorageHost=mariadb`) expects.
- **DNS entry via aardvark-dns** — Podman's `netavark` network backend with `aardvark-dns` automatically registers each pod's hostname into a DNS server that all other pods can query. This is how `slurmdbd` resolves `mariadb`, how `slurmctld` resolves `slurmdbd`, and how compute nodes resolve `slurmctld`.

With `podman-compose`, all containers would share a single pod and a single hostname, making it impossible to give each container its own resolvable name. `podman play kube` gives you proper per-pod isolation and DNS — the right model for a SLURM cluster where every daemon must reach the others by hostname.

---

## 2. Prerequisites

### System Requirements

- Pop!_OS or Ubuntu-based Linux
- 8 GB+ RAM (16 GB recommended for running multi-node jobs smoothly)
- 20 GB+ free disk space (SLURM is compiled from source; the image is large)
- Podman v4.0+ with the netavark network backend and aardvark-dns

### Install Podman

```bash
# Update package list
sudo apt update

# Install Podman (Pop!_OS ships with a recent version)
sudo apt install -y podman

# Verify version — must be 4.0+
podman --version
```

### Verify netavark + aardvark-dns

These are required for inter-pod DNS. They are the default on Pop!_OS 22.04+ and Ubuntu 22.04+.

```bash
# Check that the network backend is netavark (not CNI)
podman info | grep networkBackend
# Expected:  networkBackend: netavark

# Check that aardvark-dns is installed
which aardvark-dns || dpkg -l | grep aardvark
# Should show: /usr/lib/podman/aardvark-dns  or a dpkg entry
```

If you're on an older system with the CNI backend:

```bash
sudo apt install -y netavark aardvark-dns

# Switch Podman to use netavark
sudo sed -i 's/network_backend = "cni"/network_backend = "netavark"/' /etc/containers/containers.conf
# Or for rootless:
mkdir -p ~/.config/containers
echo '[network]' >> ~/.config/containers/containers.conf
echo 'network_backend = "netavark"' >> ~/.config/containers/containers.conf
```

Without aardvark-dns, pods cannot resolve each other by hostname. `slurmdbd` will fail to contact `mariadb`, `slurmctld` will fail to contact `slurmdbd`, and compute nodes will fail to register with `slurmctld`.

### Enable cgroups v2 (Required for SLURM Resource Enforcement)

SLURM's cgroup plugin (`cgroup.conf`) uses cgroups v2 to enforce CPU, RAM, and swap limits on jobs. Without it, `ConstrainCores`, `ConstrainRAMSpace`, and `ConstrainSwapSpace` will not work.

```bash
# Check current cgroup version
stat -fc %T /sys/fs/cgroup/
# Should return: cgroup2fs
# If it returns 'tmpfs', you are on cgroups v1 — switch to v2:

# Option A: grubby (recommended on Pop!_OS)
sudo grubby --update-kernel=ALL --args="systemd.unified_cgroup_hierarchy=1"
sudo reboot

# Option B: manually edit GRUB
# Add 'systemd.unified_cgroup_hierarchy=1' to GRUB_CMDLINE_LINUX in /etc/default/grub
# Then: sudo update-grub && sudo reboot

# After rebooting, verify:
stat -fc %T /sys/fs/cgroup/
# Now returns: cgroup2fs
```

---

## 3. Project Structure

```
/home/nikhil/Documents/HPC/
├── Dockerfile.slurm          # Container image (RockyLinux 9 + SLURM 24.05.4 compiled from source)
├── slurm-cluster.yaml        # podman play kube manifest: 5 PVCs + 6 Pods
├── build.sh                  # Helper script: up / down / status / logs / setup-accounting
├── config/
│   ├── slurm.conf            # Main SLURM config: cluster identity, scheduling, nodes, partitions
│   ├── slurmdbd.conf         # Accounting daemon config: MariaDB connection details
│   ├── cgroup.conf           # Resource isolation: CPU/RAM/swap enforcement
│   └── gres.conf             # Generic resource definitions: fake_a100 GPU × 2 per node
├── scripts/
│   └── docker-entrypoint.sh  # Container startup script: munge → appropriate slurm daemon
├── jobs/                     # Example job scripts (copy into /data/slurm-jobs/ shared PVC)
│   ├── sklearn_sweep.sh       # Job array: 6-task hyperparameter sweep
│   ├── sklearn_train.py       # RandomForest training; reads SLURM_JOB_ID/SLURMD_NODENAME
│   ├── torch_distributed.sh   # 2-node × 2-task distributed training job
│   ├── torch_distributed.py   # PyTorch simulation; reads SLURM_PROCID/SLURM_NTASKS
│   ├── batch_inference.sh     # 8-shard inference array job
│   └── batch_inference.py     # Sharded inference; reads SLURM_ARRAY_TASK_ID
└── docs/
    └── slurm-tutorial.md     # This file
```

### Config File Details

**`config/slurm.conf`** — The central configuration for the entire cluster. Key settings:

- `ClusterName=locallab` — the cluster's identity in accounting records
- `SlurmctldHost=slurmctld` — the controller hostname (must match the pod's hostname in the YAML)
- `SchedulerType=sched/backfill` — backfill scheduling: lets lower-priority jobs fill gaps around higher-priority jobs
- `SelectType=select/cons_tres` — consumable resources with TRES (Trackable Resources): enables fine-grained GPU scheduling
- `SelectTypeParameters=CR_Core_Memory` — allocate at core + memory granularity (not whole-node)
- `AccountingStorageHost=slurmdbd`, `AccountingStoragePort=6819` — where to send job accounting data
- `NodeName=node01 CPUs=4 RealMemory=4096 Gres=gpu:fake_a100:2` — simulated node hardware
- `GresTypes=gpu` — enables GPU (GRES) scheduling

**`config/slurmdbd.conf`** — Accounting daemon configuration:

- `DbdHost=slurmdbd`, `DbdPort=6819` — the daemon's own address
- `StorageHost=mariadb`, `StoragePort=3306` — MariaDB connection
- `StorageUser=slurm`, `StoragePass=slurmdbpass`, `StorageLoc=slurm_acct_db` — database credentials

**`config/cgroup.conf`** — Enforces resource limits via Linux cgroups v2:

- `CgroupPlugin=autodetect` — automatically selects cgroup v1 or v2
- `ConstrainCores=yes` — jobs cannot use CPUs outside their allocation
- `ConstrainRAMSpace=yes` — jobs are killed if they exceed allocated RAM
- `ConstrainSwapSpace=yes` — limits swap usage to the job's allocation

**`config/gres.conf`** — Defines the fake GPU resources:

```
NodeName=node01 Name=gpu Type=fake_a100 Count=2
NodeName=node02 Name=gpu Type=fake_a100 Count=2
```

Each node advertises two `fake_a100` GPU slots. SLURM will track, allocate, and account for these exactly like real GPUs. No physical GPU or CUDA is required.

**`Dockerfile.slurm`** — Builds the single image used by all SLURM pods (slurmctld, slurmdbd, node01, node02):

- Base: `rockylinux:9` (mirrors what most production HPC clusters run)
- Compiles SLURM 24.05.4 from source at `/usr/schedmd.com/slurm/slurm-24.05.4.tar.bz2`
- Build flags: `--with-mysql_config=/usr/bin/mysql_config --with-munge=/usr`
- Installs Python ML libraries: `numpy scipy scikit-learn torch` (CPU-only PyTorch)
- Copies all four config files and the entrypoint script in at build time

**`scripts/docker-entrypoint.sh`** — Single entrypoint for all SLURM pods. The first argument determines the role:

- Waits for `/etc/munge/munge.key` to appear on the shared PVC (handles race with `munge-init`)
- Fixes ownership on munge and slurm directories
- Starts `munged` (the munge authentication daemon) as the `munge` user
- Branches on `$1`: `slurmctld`, `slurmd`, or `slurmdbd`
- For `slurmdbd`: adds an extra wait-loop polling MariaDB with `mysql -h mariadb -u slurm -pslurmdbpass -e "SELECT 1"` before launching

---

## 4. Cluster Lifecycle

### The `build.sh` Helper

All common operations go through `build.sh`. It wraps the raw Podman commands:

```bash
./build.sh up                 # Build image + deploy all pods
./build.sh down               # Tear down all pods (volumes are preserved)
./build.sh restart            # down + up
./build.sh status             # Show pod list, sinfo output, squeue output
./build.sh logs slurmctld     # Tail a container's logs (default: slurmctld)
./build.sh logs node01        # Tail node01 logs
./build.sh logs slurmdbd      # Tail slurmdbd logs
./build.sh setup-accounting   # One-time: create cluster, account, and user in sacctmgr
./build.sh build              # Build the image only (no deploy)
```

### Starting the Cluster for the First Time

```bash
cd /home/nikhil/Documents/HPC

# Step 1: Build + deploy (takes 10–20 min on first run — SLURM compiles from source)
./build.sh up

# The script:
#   1. podman build -t slurm-lab:latest -f Dockerfile.slurm .
#   2. podman play kube slurm-cluster.yaml
#   3. Waits 15s for daemons to initialise
#   4. Runs: podman exec slurmctld sinfo

# Step 2: One-time accounting setup (run once after the first launch)
./build.sh setup-accounting
# This runs:
#   sacctmgr -i add cluster locallab
#   sacctmgr -i add account default Description="Default Account" Organization="Lab"
#   sacctmgr -i add user $USER DefaultAccount=default
```

### Startup Ordering and Wait-Loops

`podman play kube` deploys all pods simultaneously — there is no native `depends_on`. Startup ordering is coordinated by wait-loops inside `scripts/docker-entrypoint.sh`:

```mermaid
sequenceDiagram
    participant PK as podman play kube
    participant MI as munge-init
    participant PVC as munge-key PVC
    participant MDB as mariadb
    participant DDB as slurmdbd
    participant CTL as slurmctld
    participant N1 as node01
    participant N2 as node02

    PK ->> MI: start (restartPolicy: Never)
    PK ->> MDB: start
    PK ->> DDB: start
    PK ->> CTL: start
    PK ->> N1: start
    PK ->> N2: start

    MI ->> PVC: write /etc/munge/munge.key
    MI -->> MI: exit

    loop poll every 1s
        DDB ->> PVC: check munge.key exists?
        CTL ->> PVC: check munge.key exists?
        N1 ->> PVC: check munge.key exists?
        N2 ->> PVC: check munge.key exists?
    end

    PVC -->> DDB: key ready → start munged
    PVC -->> CTL: key ready → start munged
    PVC -->> N1: key ready → start munged
    PVC -->> N2: key ready → start munged

    loop poll every 2s
        DDB ->> MDB: SELECT 1 (wait for MariaDB)
    end

    MDB -->> DDB: ready → exec slurmdbd -Dvvv
    DDB -->> CTL: slurmdbd available
    CTL -->> CTL: exec slurmctld -Dvvv
    N1 -->> CTL: slurmd registers
    N2 -->> CTL: slurmd registers
```

### Tearing Down

```bash
# Stops and removes all pods; volumes (data) are preserved
./build.sh down
# Equivalent to: podman play kube slurm-cluster.yaml --down

# Tear down AND remove all volumes (full reset)
./build.sh down
podman volume rm mariadb-data munge-key slurm-logs shared-jobs slurmctld-state
```

### After Editing Config Files

Config files are baked into the image at build time via `COPY` in `Dockerfile.slurm`. Any change to `config/` or `scripts/` requires a rebuild:

```bash
podman build -t slurm-lab:latest -f Dockerfile.slurm .
./build.sh restart
```

---

## 5. SLURM Fundamentals

### Running SLURM Commands

All SLURM commands must run inside the controller pod (`slurmctld`):

```bash
# Interactive shell in the controller
podman exec -it slurmctld bash

# One-liners from the host
podman exec slurmctld sinfo
podman exec slurmctld squeue
podman exec slurmctld sbatch /data/slurm-jobs/my-job.sh
```

### Command Reference

| Command | Purpose | Common Usage |
|---------|---------|--------------|
| `sinfo` | Cluster and partition status | `sinfo -N -l` (per-node detail) |
| `squeue` | View the job queue | `squeue -u $USER` |
| `sbatch` | Submit a batch job | `sbatch /data/slurm-jobs/job.sh` |
| `srun` | Run an interactive or parallel task | `srun --nodes=1 --ntasks=1 hostname` |
| `scancel` | Cancel a job | `scancel <jobid>` |
| `scontrol` | Inspect or modify cluster state | `scontrol show job <jobid>` |
| `sacct` | Query job accounting history | `sacct -j <jobid> --format=JobID,Elapsed,MaxRSS,State` |
| `sacctmgr` | Manage accounts, users, QOS, clusters | `sacctmgr show assoc` |
| `seff` | Job efficiency report (CPU/mem utilisation) | `seff <jobid>` |
| `sshare` | Show fairshare values per user/account | `sshare -a` |
| `sprio` | Show priority factors for pending jobs | `sprio -l` |

### Partitions

Partitions are named queues that group nodes and apply policies (time limits, access control, priority). The three partitions in this lab (`config/slurm.conf`):

```conf
PartitionName=batch Nodes=node01,node02 Default=YES MaxTime=INFINITE State=UP
PartitionName=gpu   Nodes=node01        MaxTime=INFINITE State=UP
PartitionName=debug Nodes=node01        MaxTime=00:30:00 State=UP
```

| Partition | Nodes | Time Limit | Intended Use |
|-----------|-------|-----------|--------------|
| `batch` | node01, node02 | Unlimited | Default for general jobs; multi-node jobs |
| `gpu` | node01 only | Unlimited | Jobs requesting GRES (fake_a100 GPUs) |
| `debug` | node01 only | 30 minutes | Quick tests; jobs exceeding 30 min are killed |

```mermaid
graph LR
    subgraph batch["batch (default) — unlimited"]
        B1[node01]
        B2[node02]
    end
    subgraph gpu["gpu — unlimited"]
        G1[node01]
    end
    subgraph debug["debug — 30 min limit"]
        D1[node01]
    end
```

Submit to a partition with `--partition=<name>`:

```bash
sbatch --partition=debug /data/slurm-jobs/test.sh
sbatch --partition=gpu --gres=gpu:fake_a100:1 /data/slurm-jobs/gpu-job.sh
```

### Node Definitions

Each node is defined in `slurm.conf`:

```conf
NodeName=node01 CPUs=4 RealMemory=4096 Gres=gpu:fake_a100:2 State=UNKNOWN
NodeName=node02 CPUs=4 RealMemory=4096 Gres=gpu:fake_a100:2 State=UNKNOWN
```

- `CPUs=4` — 4 allocatable CPU cores per node
- `RealMemory=4096` — 4096 MB (4 GB) of allocatable RAM
- `Gres=gpu:fake_a100:2` — 2 fake_a100 GPU slots per node
- `State=UNKNOWN` — SLURM discovers the actual state when slurmd registers

Check node state at any time:

```bash
sinfo
# PARTITION  AVAIL  TIMELIMIT  NODES  STATE  NODELIST
# batch*       up   infinite      2   idle   node01,node02
# gpu          up   infinite      1   idle   node01
# debug        up     30:00      1   idle   node01

scontrol show nodes   # full detail for all nodes
```

### GRES / Fake GPUs

GRES (Generic Resources) is how SLURM tracks non-CPU/memory resources — most commonly GPUs. This lab uses fake GPUs (`fake_a100`) to practice GRES allocation without real hardware.

The GRES are defined in `config/gres.conf`:

```
NodeName=node01 Name=gpu Type=fake_a100 Count=2
NodeName=node02 Name=gpu Type=fake_a100 Count=2
```

And enabled in `slurm.conf`:

```conf
GresTypes=gpu
NodeName=node01 ... Gres=gpu:fake_a100:2
```

To request a GPU in a job:

```bash
#SBATCH --partition=gpu
#SBATCH --gres=gpu:fake_a100:1

echo "Allocated GPU index: $SLURM_JOB_GPUS"
echo "CUDA_VISIBLE_DEVICES: $CUDA_VISIBLE_DEVICES"
```

SLURM sets `CUDA_VISIBLE_DEVICES` even for fake GPUs, exactly as it would on a real cluster. This teaches you the full allocation and environment variable flow.

Check GPU availability:

```bash
sinfo -o "%N %G"
# node01 gpu:fake_a100:2
# node02 gpu:fake_a100:2
```

### Scheduling: Backfill

`SchedulerType=sched/backfill` means SLURM continuously scans the pending queue and attempts to start lower-priority jobs if they will complete before a higher-priority job would start (i.e., they fit in the "gap"). This maximises cluster utilisation. On real clusters, this is why a short job sometimes starts ahead of a longer-running high-priority job.

### Fairshare

Fairshare adjusts job priority based on historical usage. Users who have consumed less of their share get a priority boost; heavy users get penalised. In this lab:

```bash
sshare -a          # show raw and normalised shares for all users
sprio -l           # show all priority factors: age, fairshare, partition, QOS
```

The `PriorityType` defaults in this lab allow fairshare to work as soon as accounting has data. Submit several jobs, let them complete, then inspect `sshare -a` to see the values update.

### QOS (Quality of Service)

QOS layers policies on top of partitions: max jobs per user, max TRES (CPUs, GPUs, memory), max wall time, priority multiplier. You can add QOS with `sacctmgr`:

```bash
# Create a normal QOS
podman exec slurmctld sacctmgr -i add qos normal Priority=50 MaxTRESPerUser=cpu=8,mem=16G

# Create a high-priority QOS with wall-time cap
podman exec slurmctld sacctmgr -i add qos high Priority=100 MaxTRESPerUser=cpu=16,mem=32G MaxWall=48:00:00

# Assign QOS to the default account
podman exec slurmctld sacctmgr -i modify account default set qos=normal,high defaultqos=normal

# Show all QOS
podman exec slurmctld sacctmgr show qos format=Name,Priority,MaxTRES,MaxWall
```

### Job Arrays

Job arrays submit many near-identical jobs with a single `sbatch` command. Each task gets a unique `$SLURM_ARRAY_TASK_ID`. The controller creates one job record per task but manages them efficiently.

```bash
#SBATCH --array=0-5           # spawn task IDs 0, 1, 2, 3, 4, 5
#SBATCH --array=0-100%10      # spawn 101 tasks, max 10 running at once

# Array output file naming:
#SBATCH --output=/data/slurm-jobs/sweep_%A_%a.log
#   %A = array master job ID
#   %a = task index (SLURM_ARRAY_TASK_ID)
```

Inside a job array script, use `$SLURM_ARRAY_TASK_ID` to select parameters:

```bash
PARAMS=(param0 param1 param2 param3 param4 param5)
CURRENT=${PARAMS[$SLURM_ARRAY_TASK_ID]}
```

### Key Environment Variables Set by SLURM

| Variable | Set When | Value |
|----------|----------|-------|
| `SLURM_JOB_ID` | All jobs | Unique job ID |
| `SLURM_ARRAY_TASK_ID` | Job arrays | Task index within the array |
| `SLURM_ARRAY_TASK_COUNT` | Job arrays | Total number of array tasks |
| `SLURM_NTASKS` | Multi-task jobs | Total number of tasks across all nodes |
| `SLURM_PROCID` | Each task via `srun` | This task's global rank (0-based) |
| `SLURM_LOCALID` | Each task via `srun` | This task's rank within its node |
| `SLURMD_NODENAME` | Each task | Hostname of the node running this task |
| `SLURM_NODELIST` | All jobs | List of nodes assigned to the job |
| `SLURM_JOB_GPUS` | Jobs with GRES | GPU index/indices allocated |
| `CUDA_VISIBLE_DEVICES` | Jobs with GRES | GPU indices visible to CUDA |

### Job Dependency Pipelines

Chain jobs so that downstream steps only start when upstream steps succeed:

```bash
# Submit jobs with dependency
JOB1=$(sbatch --parsable preprocess.sh)
JOB2=$(sbatch --parsable --dependency=afterok:$JOB1 train.sh)
sbatch --dependency=afterany:$JOB1:$JOB2 cleanup.sh
```

Dependency types:

| Type | Meaning |
|------|---------|
| `afterok:<jobid>` | Start only if the specified job completed successfully (exit code 0) |
| `afternotok:<jobid>` | Start only if the specified job failed |
| `afterany:<jobid>` | Start after the specified job completes, regardless of exit code |
| `after:<jobid>` | Start after the specified job has begun executing |

```mermaid
flowchart LR
    S[sbatch pipeline] --> J1[preprocess.sh\nJOB1]
    J1 -->|afterok| J2[train.sh\nJOB2]
    J2 -->|afterok| J3[evaluate.sh\nJOB3]
    J1 -->|afterany| J4[cleanup.sh]
    J2 -->|afterany| J4
    J3 -->|afterany| J4

    style J1 fill:#4a90d9,color:#fff
    style J2 fill:#7b68ee,color:#fff
    style J3 fill:#50c878,color:#fff
    style J4 fill:#888,color:#fff
```

---

## 6. AI/ML Workload Walkthroughs

All job scripts live in `jobs/` and need to be copied into the shared PVC before submission:

```bash
# Copy all job files into the shared volume
podman cp jobs/sklearn_train.py slurmctld:/data/slurm-jobs/
podman cp jobs/sklearn_sweep.sh slurmctld:/data/slurm-jobs/
podman cp jobs/torch_distributed.py slurmctld:/data/slurm-jobs/
podman cp jobs/torch_distributed.sh slurmctld:/data/slurm-jobs/
podman cp jobs/batch_inference.py slurmctld:/data/slurm-jobs/
podman cp jobs/batch_inference.sh slurmctld:/data/slurm-jobs/
```

### 6.1 Scikit-Learn Hyperparameter Sweep

**What it demonstrates:** Job arrays for parallelising hyperparameter search. Each array task runs a different (n_estimators, max_depth) combination and saves results to a JSON file.

#### The Job Script: `jobs/sklearn_sweep.sh`

```bash
#!/bin/bash
#SBATCH --job-name=sklearn-sweep
#SBATCH --partition=batch
#SBATCH --array=0-5               # 6 tasks: indices 0 through 5
#SBATCH --ntasks=1                # each task is a single process
#SBATCH --cpus-per-task=4         # 4 CPUs per task (passed to RandomForest n_jobs=-1)
#SBATCH --mem=2G                  # 2 GB RAM per task
#SBATCH --time=00:15:00           # 15 minute wall limit
#SBATCH --output=/data/slurm-jobs/sklearn_%A_%a.log   # %A=array job ID, %a=task index
```

The script defines two parallel arrays of hyperparameters:

```bash
ESTIMATORS=(50 100 200 300 500 1000)
DEPTHS=(5 10 15 20 25 30)

N_EST=${ESTIMATORS[$SLURM_ARRAY_TASK_ID]}   # picks the Nth estimator count
DEPTH=${DEPTHS[$SLURM_ARRAY_TASK_ID]}        # picks the Nth depth

python3 /data/slurm-jobs/sklearn_train.py \
    --n-estimators "$N_EST" \
    --max-depth "$DEPTH" \
    --output "/data/slurm-jobs/result_${SLURM_ARRAY_TASK_ID}.json"
```

Array task 0 runs (50 estimators, depth 5), task 1 runs (100 estimators, depth 10), and so on. All 6 tasks run in parallel across node01 and node02 (subject to resource availability).

```mermaid
flowchart TD
    S[sbatch sklearn_sweep.sh\n--array=0-5] --> T0[Task 0\nn_est=50 depth=5]
    S --> T1[Task 1\nn_est=100 depth=10]
    S --> T2[Task 2\nn_est=200 depth=15]
    S --> T3[Task 3\nn_est=300 depth=20]
    S --> T4[Task 4\nn_est=500 depth=25]
    S --> T5[Task 5\nn_est=1000 depth=30]

    T0 --> R0[result_0.json]
    T1 --> R1[result_1.json]
    T2 --> R2[result_2.json]
    T3 --> R3[result_3.json]
    T4 --> R4[result_4.json]
    T5 --> R5[result_5.json]

    T0 & T1 & T2 --> N1[node01]
    T3 & T4 & T5 --> N2[node02]
```

#### The Python Script: `jobs/sklearn_train.py`

Key points:

```python
# Reads SLURM context from environment variables
job_id = os.environ.get('SLURM_JOB_ID', 'local')     # which job submitted this
node   = os.environ.get('SLURMD_NODENAME', 'local')   # which node is running it

# The script works identically when run locally (variables default to 'local')
# and when run under SLURM — this is the correct pattern for HPC ML code

# 10,000 sample synthetic classification dataset
X, y = make_classification(n_samples=10000, n_features=20, n_informative=15, random_state=42)

# n_jobs=-1 tells scikit-learn to use all CPUs in the allocation (SLURM enforced via cgroups)
clf = RandomForestClassifier(n_estimators=args.n_estimators, max_depth=args.max_depth, n_jobs=-1)
scores = cross_val_score(clf, X, y, cv=5)

# Results saved to a per-task JSON file
result = {
    'job_id': job_id,
    'node': node,
    'n_estimators': args.n_estimators,
    'max_depth': args.max_depth,
    'mean_accuracy': float(scores.mean()),
    'std_accuracy': float(scores.std()),
    'elapsed_seconds': round(elapsed, 2),
}
with open(args.output, 'w') as f:
    json.dump(result, f, indent=2)
```

#### Submit and Monitor

```bash
# Enter the controller
podman exec -it slurmctld bash

# Submit the sweep
sbatch /data/slurm-jobs/sklearn_sweep.sh
# Submitted batch job 1  (array job: 1_[0-5])

# Watch all 6 tasks in the queue
watch -n 2 squeue
# JOBID      PARTITION  NAME           USER   ST  TIME  NODES  NODELIST
# 1_0        batch      sklearn-sweep  slurm  R   0:03  1      node01
# 1_1        batch      sklearn-sweep  slurm  R   0:03  1      node02
# 1_2        batch      sklearn-sweep  slurm  PD  0:00  1      (Resources)
# ...

# After completion, aggregate results
for f in /data/slurm-jobs/result_*.json; do
    python3 -c "import json; d=json.load(open('$f')); print(f\"{d['n_estimators']}est/{d['max_depth']}depth -> {d['mean_accuracy']:.4f}\")"
done
```

---

### 6.2 PyTorch Distributed Training

**What it demonstrates:** Multi-node, multi-task job distribution. `srun` spawns one process per task across two nodes; each process reads `SLURM_PROCID` (its global rank) and `SLURM_NTASKS` (world size) — the same variables that `torchrun` and `deepspeed` use on real GPU clusters.

#### The Job Script: `jobs/torch_distributed.sh`

```bash
#!/bin/bash
#SBATCH --job-name=torch-dist
#SBATCH --partition=batch
#SBATCH --nodes=2                  # allocate exactly 2 nodes (node01 AND node02)
#SBATCH --ntasks-per-node=2        # 2 tasks per node = 4 total tasks (world_size=4)
#SBATCH --cpus-per-task=2          # 2 CPUs per task
#SBATCH --mem-per-cpu=1G           # 1 GB per CPU = 2 GB per task
#SBATCH --time=00:30:00
#SBATCH --output=/data/slurm-jobs/torch_%j.log   # %j = job ID

echo "Job $SLURM_JOB_ID | Nodes: $SLURM_NODELIST | Tasks: $SLURM_NTASKS"

srun python3 /data/slurm-jobs/torch_distributed.py
```

The critical line is `srun python3 /data/slurm-jobs/torch_distributed.py`. `srun` is the SLURM parallel task launcher — it spawns the Python process on each of the 4 allocated task slots (2 nodes × 2 tasks), sets the SLURM env vars for each process, and waits for all of them to complete.

```mermaid
flowchart TD
    JOB[sbatch torch_distributed.sh\nnodes=2 ntasks-per-node=2] --> N1[node01]
    JOB --> N2[node02]

    N1 --> R0[srun task\nSLURM_PROCID=0\nSLURM_LOCALID=0\nrank 0 / world 4]
    N1 --> R1[srun task\nSLURM_PROCID=1\nSLURM_LOCALID=1\nrank 1 / world 4]
    N2 --> R2[srun task\nSLURM_PROCID=2\nSLURM_LOCALID=0\nrank 2 / world 4]
    N2 --> R3[srun task\nSLURM_PROCID=3\nSLURM_LOCALID=1\nrank 3 / world 4]

    R0 -->|rank 0 saves| M[model_JOBID.pt\n/data/slurm-jobs/]
```

#### The Python Script: `jobs/torch_distributed.py`

```python
"""
SLURM_PROCID / SLURM_NTASKS map directly to distributed rank / world_size
used by torchrun and deepspeed on real GPU clusters.
"""

# Read distributed training identity from SLURM
world_size = int(os.environ.get('SLURM_NTASKS', 1))    # total processes = 4
rank       = int(os.environ.get('SLURM_PROCID', 0))    # this process's global rank (0–3)
local_rank = int(os.environ.get('SLURM_LOCALID', 0))   # rank within this node (0 or 1)
node       = os.environ.get('SLURMD_NODENAME', 'local') # which node this is on

print(f"[Rank {rank}/{world_size}] on {node}, local_rank={local_rank}")
# Expected output:
# [Rank 0/4] on node01, local_rank=0
# [Rank 1/4] on node01, local_rank=1
# [Rank 2/4] on node02, local_rank=0
# [Rank 3/4] on node02, local_rank=1
```

Each rank gets a different random seed (`torch.manual_seed(42 + rank)`), simulating each GPU processing a different data shard. The training loop runs 5 epochs. Only rank 0 saves the model:

```python
if rank == 0:
    torch.save(model.state_dict(), f'/data/slurm-jobs/model_{job_id}.pt')
    print(f"[Rank 0] Model saved to /data/slurm-jobs/model_{job_id}.pt")
```

This mirrors real distributed training with PyTorch DDP / DeepSpeed: only the master rank (rank 0) writes checkpoints to shared storage.

**The connection to real GPU clusters:**

On a real cluster with 4 A100 GPUs across 2 nodes, the launch would look like:

```bash
# Real production command (on a cluster with torchrun):
srun torchrun --nproc_per_node=2 --nnodes=2 \
    --rdzv_id=$SLURM_JOB_ID --rdzv_backend=c10d \
    train.py
```

`SLURM_PROCID` → `RANK`, `SLURM_NTASKS` → `WORLD_SIZE`, `SLURM_LOCALID` → `LOCAL_RANK`. The mapping is direct.

#### Submit and Monitor

```bash
podman exec -it slurmctld bash

sbatch /data/slurm-jobs/torch_distributed.sh
# Submitted batch job 2

# Watch it run — should show NODES=2
squeue
# JOBID  PARTITION  NAME        USER   ST  TIME  NODES  NODELIST
# 2      batch      torch-dist  slurm  R   0:05  2      node01,node02

# Check output after completion
cat /data/slurm-jobs/torch_2.log
# Job 2 | Nodes: node01,node02 | Tasks: 4
# [Rank 0/4] on node01, local_rank=0
# [Rank 1/4] on node01, local_rank=1
# [Rank 2/4] on node02, local_rank=0
# [Rank 3/4] on node02, local_rank=1
# [Rank 0] Epoch 1/5, Loss: 0.6843
# ...
# [Rank 0] Model saved to /data/slurm-jobs/model_2.pt
```

---

### 6.3 Batch Inference with Sharding

**What it demonstrates:** Using a job array to parallelise inference across a large dataset by splitting it into shards. Each array task owns a slice of the data, processes it independently, and writes its results. This pattern scales linearly — 8 shards run in 1/8th the time compared to sequential processing.

```mermaid
flowchart TD
    S[sbatch batch_inference.sh\n--array=0-7] --> T0[Shard 0]
    S --> T1[Shard 1]
    S --> T2[Shard 2]
    S --> T3[Shard 3]
    S --> T4[Shard 4]
    S --> T5[Shard 5]
    S --> T6[Shard 6]
    S --> T7[Shard 7]

    T0 --> O0[inference_shard_0.json]
    T1 --> O1[inference_shard_1.json]
    T2 --> O2[inference_shard_2.json]
    T3 --> O3[inference_shard_3.json]
    T4 --> O4[inference_shard_4.json]
    T5 --> O5[inference_shard_5.json]
    T6 --> O6[inference_shard_6.json]
    T7 --> O7[inference_shard_7.json]
```

#### The Job Script: `jobs/batch_inference.sh`

```bash
#!/bin/bash
#SBATCH --job-name=batch-infer
#SBATCH --partition=batch
#SBATCH --array=0-7               # 8 shards: task IDs 0 through 7
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=2G
#SBATCH --time=00:15:00
#SBATCH --output=/data/slurm-jobs/infer_%A_%a.log

python3 /data/slurm-jobs/batch_inference.py
```

No arguments are passed — the Python script reads `SLURM_ARRAY_TASK_ID` directly.

#### The Python Script: `jobs/batch_inference.py`

```python
"""Sharded batch inference — each array task processes one data shard."""

# Task identity comes entirely from SLURM environment variables
task_id     = int(os.environ.get('SLURM_ARRAY_TASK_ID', 0))   # which shard am I?
job_id      = os.environ.get('SLURM_JOB_ID', 'local')
total_shards = int(os.environ.get('SLURM_ARRAY_TASK_COUNT', 1)) # how many shards total?

print(f"[Shard {task_id}/{total_shards}] on {os.environ.get('SLURMD_NODENAME', 'local')}")

time.sleep(2)    # simulate model loading (e.g., loading from /data/slurm-jobs/model.pt)

# Each shard gets deterministic data based on its task_id
np.random.seed(task_id)
predictions = np.random.rand(1000)

time.sleep(3)    # simulate compute (e.g., running forward passes through a model)

# Write per-shard results
result = {
    'shard_id': task_id,
    'job_id': job_id,
    'n_samples': 1000,
    'mean_prediction': float(predictions.mean()),
}
output_path = f'/data/slurm-jobs/inference_shard_{task_id}.json'
with open(output_path, 'w') as f:
    json.dump(result, f, indent=2)

print(f"[Shard {task_id}] Done → {output_path}")
```

On a real cluster this pattern is used when you have, say, 1 million samples and want to run inference across 100 GPUs: each array task processes `samples[task_id * chunk_size : (task_id + 1) * chunk_size]`.

#### Submit and Aggregate

```bash
podman exec -it slurmctld bash

sbatch /data/slurm-jobs/batch_inference.sh
# Submitted batch job 3  (array job: 3_[0-7])

# Watch — 8 tasks will run across node01 and node02
squeue
# 3_0   batch  batch-infer  slurm  R   0:02  1  node01
# 3_1   batch  batch-infer  slurm  R   0:02  1  node02
# 3_2   batch  batch-infer  slurm  PD  0:00  1  (Resources)
# ...

# After completion, aggregate all shard results
python3 - <<'EOF'
import json, glob
results = [json.load(open(f)) for f in sorted(glob.glob('/data/slurm-jobs/inference_shard_*.json'))]
total = sum(r['n_samples'] for r in results)
mean_pred = sum(r['mean_prediction'] for r in results) / len(results)
print(f"Total samples processed: {total}")
print(f"Mean prediction across all shards: {mean_pred:.4f}")
for r in results:
    print(f"  Shard {r['shard_id']}: {r['n_samples']} samples, mean={r['mean_prediction']:.4f}")
EOF
```

---

## 7. Monitoring and Accounting

```mermaid
flowchart LR
    SB[sbatch job.sh] --> PD[PENDING\nwaiting for resources]
    PD -->|resources available| RN[RUNNING\nexecuting on node]
    RN -->|exit code 0| CD[COMPLETED]
    RN -->|exit code ≠ 0| FL[FAILED]
    RN -->|wall time exceeded| TO[TIMEOUT]
    RN -->|scancel| CA[CANCELLED]

    CD --> AC[sacct / seff\naccounting record]
    FL --> AC
    TO --> AC
```

### Real-Time Queue Monitoring

```bash
# Live queue refresh every 2 seconds
watch -n 2 squeue

# Queue with more detail (reason for PENDING, time limit, resources)
squeue -o "%.7i %.9P %.20j %.8u %.8T %.10M %.5D %.4C %.8m %R"

# Check a specific job
scontrol show job <jobid>

# Why is a job PENDING?
scontrol show job <jobid> | grep Reason
```

### Cluster State

```bash
# Partition and node summary
sinfo

# Per-node detail (CPUs, memory, state)
sinfo -N -l

# Show all node details
scontrol show nodes

# Show partition details
scontrol show partitions
```

### Job Accounting with `sacct`

`sacct` queries the slurmdbd database for completed and running job history. It requires accounting to be set up (`./build.sh setup-accounting`).

```bash
# Show all completed jobs with key fields
sacct --format=JobID,JobName,Partition,Elapsed,MaxRSS,State,ExitCode

# Detailed stats for a specific job
sacct -j <jobid> --format=JobID,JobName,Elapsed,TotalCPU,MaxRSS,MaxDiskRead,State

# Show all jobs for the current user since today
sacct --starttime=$(date +%Y-%m-%d) --format=JobID,JobName,Elapsed,MaxRSS,State

# Parseable output (pipe-delimited, good for scripting)
sacct -j <jobid> --parsable2 --format=JobID,Elapsed,MaxRSS,State

# Array job accounting — each task has its own row
sacct -j <array_jobid> --format=JobID,Elapsed,MaxRSS,State
# Shows: 5_0, 5_1, 5_2, etc.
```

Key format fields:

| Field | Meaning |
|-------|---------|
| `JobID` | Job ID (or `ArrayJobID_TaskID` for arrays) |
| `Elapsed` | Wall clock time the job ran |
| `TotalCPU` | Total CPU time (sum across all cores and tasks) |
| `MaxRSS` | Peak resident set size (actual RAM used) |
| `MaxVMSize` | Peak virtual memory size |
| `MaxDiskRead` | Peak disk read bytes |
| `State` | COMPLETED, FAILED, CANCELLED, TIMEOUT |
| `ExitCode` | Exit code from the job script |

### Job Efficiency: `seff`

`seff` computes CPU and memory efficiency — how much of what you requested you actually used:

```bash
seff <jobid>
# Job ID: 1
# Cluster: locallab
# User/Group: slurm/slurm
# State: COMPLETED (exit code 0)
# Cores: 4
# CPU Utilized: 00:02:30
# CPU Efficiency: 93.75% of 00:02:40 core-walltime
# Job Wall-clock time: 00:00:40
# Memory Utilized: 312.00 MB
# Memory Efficiency: 15.23% of 2.00 GB
```

Low memory efficiency (like 15% above) means you over-requested memory. On a real cluster this wastes allocation and reduces your fairshare. The correct practice is to submit small test jobs, measure `MaxRSS` via `sacct`, then set `--mem` to `MaxRSS × 1.2` for production.

### Fairshare: `sshare`

```bash
# Show fairshare for all users and accounts
sshare -a

# Output columns:
# Account    User         RawShares  NormShares  RawUsage  NormUsage  FairShare
# root                    1          1.0         0         0.0        1.0
#   default               1          1.0         12345     0.5        0.5
#     default  slurm      1          1.0         12345     0.5        0.5
```

`FairShare` ranges from 0 to 1. A value of 1.0 means you've used nothing (maximum priority boost). As you consume more cluster time your fairshare drops, causing your jobs to have lower priority relative to other users.

### Priority Factors: `sprio`

```bash
# Show priority breakdown for pending jobs
sprio -l

# JOBID  PARTITION  PRIORITY  SITE  FAIRSHARE  JOBSIZE  PARTITION  QOS  AGE
# 10     batch      1000      0     500        100      0          400  0
```

Priority is composed of:

- **Age** — increases the longer a job waits in the queue
- **Fairshare** — based on historical usage (sshare)
- **Job size** — smaller jobs may get a slight boost or penalty depending on config
- **QOS** — priority multiplier from the job's QOS
- **Partition** — partition-level priority

---

## 8. Troubleshooting

### Nodes Stuck in DOWN State

Nodes go DOWN when slurmd fails to register with slurmctld (e.g., slow startup, munge auth failure). Force them back to IDLE:

```bash
podman exec slurmctld scontrol update NodeName=node01 State=IDLE Reason=""
podman exec slurmctld scontrol update NodeName=node02 State=IDLE Reason=""

# Or update both at once
podman exec slurmctld scontrol update NodeName=node[01-02] State=IDLE Reason=""
```

If nodes keep going DOWN, check the slurmd logs:

```bash
./build.sh logs node01
./build.sh logs node02
```

### Jobs Stuck in PENDING

```bash
# Check the reason field
podman exec slurmctld scontrol show job <jobid> | grep Reason
```

Common reasons and fixes:

| Reason | Meaning | Fix |
|--------|---------|-----|
| `Priority` | Higher-priority jobs are ahead in the queue | Wait, or use `sprio -l` to understand the queue |
| `Resources` | Not enough CPUs, memory, or GPUs are currently free | Wait for running jobs to finish, or reduce `--cpus-per-task` / `--mem` |
| `Dependency` | Waiting for a dependency job to finish | Check the dependency job's state with `squeue` |
| `QOSMaxJobsPerUserLimit` | You have hit your QOS job limit | Wait for running jobs to finish |
| `PartitionNodeLimit` | Requested more nodes than the partition allows | Check partition limits with `scontrol show partitions` |
| `ReqNodeNotAvail` | A specific requested node is down | Update node state or remove the `--nodelist` constraint |

### Munge Authentication Errors

Munge errors (`munge: Error: Credential replay detected`) mean nodes are not sharing the same munge key, or the key has different permissions.

```bash
# Test munge auth: encode on slurmctld, decode on node01
podman exec slurmctld munge -n | podman exec -i node01 unmunge
# Should output: STATUS: Success (0)

# Verify munged is running on all nodes
podman exec slurmctld pgrep munged
podman exec node01 pgrep munged
podman exec node02 pgrep munged

# If munge-init ran before volumes were ready, the key may be missing or corrupt
# Fix: tear down, remove the munge-key volume, and restart
./build.sh down
podman volume rm munge-key
./build.sh up
```

### slurmdbd Not Connecting

```bash
# Check that MariaDB is accessible from within the slurmdbd pod
podman exec mariadb mysql -u slurm -pslurmdbpass -e "SHOW DATABASES;"
# Should show: slurm_acct_db

# Check slurmdbd logs
./build.sh logs slurmdbd
# Look for: "mysql_db_info: Database slurm_acct_db" — this means connection succeeded
# Or errors like "Can't connect to MySQL" — means MariaDB isn't ready yet

# If slurmdbd started before MariaDB was ready, restart it
podman pod restart slurmdbd
```

### slurmctld Not Connecting to slurmdbd

```bash
# Check slurmctld logs
./build.sh logs slurmctld
# Look for: "accounting_storage/slurmdbd: slurm_open_slurmdbd_conn: connected"
# If you see repeated "slurmdbd: Registering slurmctld at slurmctld:6817"
# with no success, restart both:

podman pod restart slurmdbd
podman pod restart slurmctld
```

### Viewing Logs

```bash
# Tail logs for any service (uses podman logs -f <container>)
./build.sh logs slurmctld      # controller log
./build.sh logs node01          # compute node log
./build.sh logs node02          # compute node log
./build.sh logs slurmdbd        # accounting daemon log
./build.sh logs mariadb         # database log

# Or inspect the log files directly from inside a container
podman exec slurmctld tail -f /var/log/slurm/slurmctld.log
podman exec node01 tail -f /var/log/slurm/slurmd.log
podman exec slurmdbd tail -f /var/log/slurm/slurmdbd.log
```

### Full Cluster Reset

If things are badly broken, tear everything down including volumes and start fresh:

```bash
./build.sh down
podman volume rm mariadb-data munge-key slurm-logs shared-jobs slurmctld-state
./build.sh up
./build.sh setup-accounting

# Then re-copy job files
podman cp jobs/sklearn_train.py slurmctld:/data/slurm-jobs/
podman cp jobs/sklearn_sweep.sh slurmctld:/data/slurm-jobs/
podman cp jobs/torch_distributed.py slurmctld:/data/slurm-jobs/
podman cp jobs/torch_distributed.sh slurmctld:/data/slurm-jobs/
podman cp jobs/batch_inference.py slurmctld:/data/slurm-jobs/
podman cp jobs/batch_inference.sh slurmctld:/data/slurm-jobs/
```

---

## 9. Project Slinky — SLURM on Kubernetes

### What Is Project Slinky

Project Slinky is SchedMD's (SLURM's creator) official initiative to make SLURM run natively on Kubernetes. Released as v1.0.0 in November 2025, it solves the long-standing problem of running traditional HPC workloads on cloud-native infrastructure. It is the production-grade evolution of what this lab simulates locally — SLURM daemons running inside containers, orchestrated by a container platform.

### The Problem It Solves

HPC teams run SLURM on bare metal. Cloud/ML teams run Kubernetes. They have always been separate worlds — different tools, different schedulers, different infrastructure. Slinky merges them.

```mermaid
graph TD
    subgraph Before["Before Slinky"]
        HPC[HPC Team\nSLURM on bare metal]
        ML[ML/Cloud Team\nKubernetes]
        HPC <-->|separate tools\nno integration| ML
    end

    subgraph After["With Slinky"]
        SK[Slinky on EKS]
        SK --> SJ[SLURM jobs\nsbatch / squeue]
        SK --> KJ[Kubernetes jobs\nkubectl]
        SK --> GPU[Shared GPU pool\nauto-scaled nodes]
    end
```

### Two Key Components

**`slurm-operator`** — A Kubernetes operator that manages SLURM clusters as Kubernetes custom resources (CRDs). slurmctld, slurmdbd, and compute nodes (slurmd) all run as Kubernetes pods. The cluster is managed with `kubectl` and Helm, and compute nodes auto-scale via EKS node groups.

**`slurm-bridge`** — Runs SLURM as a Kubernetes scheduler. Kubernetes-native jobs are routed through SLURM's scheduling engine, so SLURM's fairshare, QOS, backfill, and GRES allocation apply to all workloads regardless of whether they were submitted via `sbatch` or `kubectl`.

### Architecture on Amazon EKS

```mermaid
graph TD
    subgraph EKS["Amazon EKS Cluster"]
        subgraph CP["Control Plane (pods)"]
            OP[slurm-operator\nKubernetes CRD controller]
            CTL[slurmctld pod\nSLURM scheduler]
            DDB[slurmdbd pod\naccounting]
            MDB[mariadb pod]
        end

        subgraph CN["Compute Nodes (auto-scaled pods)"]
            N1[slurmd pod]
            N2[slurmd pod]
            N3[slurmd pod\nauto-scaled]
        end

        subgraph SB["slurm-bridge"]
            BR[Kubernetes scheduler\npowered by SLURM]
        end
    end

    CLI1[sbatch / squeue\nSLURM CLI] --> CTL
    CLI2[kubectl\nHelm] --> OP
    OP --> CTL
    OP --> CN
    CTL --> N1
    CTL --> N2
    CTL --> N3
    DDB --> MDB
    CTL --> DDB
    BR --> CTL
```

### Key Capabilities

| Feature | This Lab (local) | Slinky on EKS |
|---------|-----------------|---------------|
| SLURM scheduler | slurmctld pod | slurmctld pod (same) |
| Compute nodes | node01, node02 (fixed) | Auto-scaled EKS node groups |
| Node management | manual podman play kube | kubectl / Helm / CRDs |
| GPU support | fake_a100 GRES | Real A100/H100 via device plugins |
| Storage | shared-jobs PVC (local) | EFS / FSx for Lustre |
| Job submission | sbatch / squeue | sbatch / squeue (identical) |
| Kubernetes jobs | not supported | via slurm-bridge |
| Burst scaling | not supported | EKS auto-scaling |

### What Stays the Same

This is the key insight: **every SLURM concept learned in this lab applies directly to a Slinky cluster**:

- `sbatch`, `squeue`, `scancel`, `sacct`, `sinfo` — identical commands
- Partitions, QOS, fairshare, job arrays, dependencies — same configuration
- GRES GPU allocation — same `#SBATCH --gres=gpu:1` syntax
- Multi-node jobs with `srun` — same patterns
- SLURM environment variables (`SLURM_PROCID`, `SLURM_NTASKS`, `CUDA_VISIBLE_DEVICES`) — identical

The only difference is the infrastructure underneath the SLURM daemons.

### Relevance to This Lab

```mermaid
flowchart LR
    LAB[This Lab\npodman play kube\nlocal SLURM cluster]
    SK[Project Slinky\nslurm-operator on EKS\nproduction scale]
    AP[Apptainer\n.sif images\nHPC job containers]

    LAB -->|same SLURM concepts\nsbatch squeue sacct| SK
    LAB -->|same job patterns\nmulti-node arrays pipelines| AP
    SK -->|runs Apptainer\njobs as pods| AP

    style LAB fill:#4a90d9,color:#fff
    style SK fill:#7b68ee,color:#fff
    style AP fill:#50c878,color:#fff
```

### Further Reading

- [Project Slinky — SchedMD official page](https://slurm.schedmd.com/slinky.html)
- [Running SLURM on Amazon EKS with Slinky — AWS Blog](https://aws.amazon.com/blogs/containers/running-slurm-on-amazon-eks-with-slinky/)
- [Slinky QuickStart for Amazon EKS](https://slinky.schedmd.com/docs/slurm-operator/0.2.x/quickstart-guides/amazon_eks/)
- [slurm-operator on GitHub](https://github.com/SlinkyProject/slurm-operator)

---

## 10. Apptainer — HPC-Native Containers (Next Step)

### What Apptainer Is

Apptainer (formerly called Singularity, renamed in 2021 when it joined the Linux Foundation) is a container runtime designed specifically for HPC. Unlike Docker or Podman, it runs containers as the invoking user with no background daemon and no root privilege escalation — making it the accepted standard on shared multi-user systems where giving users daemon-level access is not an option.

Apptainer is the default container runtime on university clusters, national laboratories (Argonne, NERSC, ORNL), and production AI infrastructure such as NVIDIA DGX SuperPOD and AWS ParallelCluster. Images are distributed as single portable `.sif` (Singularity Image Format) files: copy with `scp`, run anywhere that has Apptainer installed.

### Why HPC Needs a Different Runtime

```mermaid
graph TD
    subgraph Docker["Docker (cloud)"]
        U1[user] --> DC[dockerd\nruns as root]
        DC --> C1[container\nmay run as root]
    end
    subgraph Podman["Podman (rootless)"]
        U2[user] --> PF[direct fork\nno daemon]
        PF --> C2[container\nrootless]
    end
    subgraph Apptainer["Apptainer (HPC)"]
        U3[user on cluster] --> AF[direct exec\nno daemon, no root ever]
        AF --> C3[container\nalways runs as calling user]
    end
```

On a shared HPC system, running a Docker daemon means giving every user a socket that effectively grants root. Podman solves the daemon problem but still uses the OCI layer model, which is poorly suited to HPC storage systems (parallel filesystems like Lustre handle large single files far better than thousands of tiny layer tarballs). Apptainer was designed to solve both problems at once.

### Apptainer vs Podman — Key Differences

| Feature | Podman | Apptainer |
|---------|--------|-----------|
| Image format | OCI layers | Single `.sif` file |
| Runs as | Rootless user | Always calling user |
| HPC scheduler (SLURM) | Indirect | Native — `srun apptainer exec` |
| GPU passthrough | `--device` flag | `--nv` (NVIDIA) / `--rocm` (AMD) |
| MPI support | Complex | Built-in via SLURM env vars |
| Auto-bind $HOME | No | Yes |
| Typical use | Dev/build | Production HPC job execution |

### Building a .sif Image

**Option 1 — Pull directly from Docker Hub or NVIDIA NGC:**

```bash
# Pull PyTorch from NVIDIA Container Registry
apptainer pull pytorch.sif docker://nvcr.io/nvidia/pytorch:24.01-py3

# Pull from Docker Hub
apptainer pull ubuntu.sif docker://ubuntu:22.04
```

**Option 2 — Convert a locally built Podman image to .sif (the workflow for this project):**

```bash
# Step 1: build with Podman
podman build -t slurm-lab:latest -f Dockerfile.slurm .

# Step 2: convert to .sif
apptainer build slurm-lab.sif docker-daemon:slurm-lab:latest

# Step 3: verify
apptainer inspect slurm-lab.sif
```

The Podman-to-SIF conversion workflow:

```mermaid
flowchart LR
    DF[Dockerfile.slurm] -->|podman build| IMG[slurm-lab:latest\nlocal OCI image]
    IMG -->|apptainer build\ndocker-daemon:slurm-lab:latest| SIF[slurm-lab.sif\nportable SIF file]
    SIF -->|scp / rsync| CLUSTER[HPC Cluster\n/scratch/$USER/]
    SIF -->|apptainer exec| JOB[SLURM job]
```

### Running Apptainer Inside SLURM Jobs

**Single-node GPU job:**

```bash
#!/bin/bash
#SBATCH --job-name=apptainer-job
#SBATCH --partition=gpu
#SBATCH --gres=gpu:1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=16G
#SBATCH --output=/data/slurm-jobs/apptainer_%j.log

# Run a single container job
apptainer exec --nv /data/slurm-jobs/pytorch.sif python3 /data/slurm-jobs/train.py
```

**Multi-node distributed job — SLURM env vars pass through the container automatically:**

```bash
#SBATCH --nodes=2
#SBATCH --ntasks-per-node=2
#SBATCH --gres=gpu:2

# srun distributes tasks; each task runs the container
# SLURM_PROCID, SLURM_NTASKS, CUDA_VISIBLE_DEVICES are all visible inside
srun apptainer exec --nv /data/slurm-jobs/pytorch.sif python3 /data/slurm-jobs/torch_distributed.py
```

Key flags:

| Flag | Purpose |
|------|---------|
| `--nv` | Pass through NVIDIA GPUs and CUDA libraries |
| `--rocm` | Pass through AMD GPUs |
| `--bind /scratch:/scratch` | Bind-mount cluster storage inside the container |
| `--bind /data/slurm-jobs:/data/slurm-jobs` | Mount the shared jobs volume |

### Bind Mounts — Accessing Cluster Storage

Apptainer does not automatically see cluster-mounted filesystems (NFS, Lustre, GPFS). Use `--bind` to make them available inside the container:

```bash
apptainer exec \
    --bind /data/slurm-jobs:/data/slurm-jobs \
    --nv \
    slurm-lab.sif \
    python3 /data/slurm-jobs/train.py
```

For this lab, the shared PVC is mounted at `/data/slurm-jobs/` on all nodes — always bind-mount it when running Apptainer jobs so that scripts and output files are accessible.

### Apptainer Definition Files (.def)

The Apptainer equivalent of a Dockerfile — used to build `.sif` images from scratch with full control over the software stack:

```
Bootstrap: docker
From: rockylinux:9

%post
    dnf -y install python3 python3-pip
    pip3 install torch numpy scikit-learn

%environment
    export PATH=/usr/local/bin:$PATH

%runscript
    exec python3 "$@"
```

Build from a `.def` file:

```bash
apptainer build myenv.sif myenv.def
```

The `%runscript` section defines the default command when the image is invoked directly (`apptainer run myenv.sif script.py`). The `%post` section runs at build time as root inside a temporary build environment, so you can install system packages freely without affecting the host system.

### Why This Lab Uses Podman Now, Apptainer Later

```mermaid
flowchart LR
    subgraph Now["Current: Local Lab"]
        P[Podman\npodman play kube] --> SL[SLURM cluster\nin containers]
        SL --> J[Job scheduling\npractice]
    end
    subgraph Next["Next Step: Real HPC"]
        A[Apptainer] --> SIF[.sif images]
        SIF --> RS[Real SLURM cluster\nor cloud HPC]
        RS --> GPU[Actual GPU\ntraining]
    end
    J -->|skills transfer| RS
```

This lab runs the SLURM cluster itself inside Podman containers. Nesting Apptainer inside those containers without real hardware support (no actual GPUs, no NVIDIA driver, no privileged cgroup access) is impractical and would obscure the learning. Podman is the right tool for building and orchestrating the lab environment.

However, the SLURM concepts, job patterns, environment variables, and multi-node workflows learned here map 1:1 to running the same jobs with `apptainer exec` on a real cluster. The job scripts in `jobs/` — including the `SLURM_PROCID`/`SLURM_NTASKS` distributed pattern and the `SLURM_ARRAY_TASK_ID` sharding pattern — are exactly what you would submit on a university cluster or national lab system, just with `apptainer exec myenv.sif` prefixed before the Python call.

### Installing Apptainer (for when you're ready)

```bash
# On Pop!_OS / Ubuntu
sudo apt install -y apptainer

# Or install from the official GitHub release (latest version):
# https://github.com/apptainer/apptainer/releases

# Verify
apptainer --version
```

---

*SLURM Learning Lab — Local Podman Cluster. SLURM 24.05.4 on RockyLinux 9.*
