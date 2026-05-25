# SLURM Learning Lab — Local Setup with Podman on Pop!_OS

A complete step-by-step guide to installing, configuring, and using SLURM on your local machine using Podman containers, with practical AI/ML workload examples.

---

## Table of Contents

1. [Prerequisites](#1-prerequisites)
2. [Architecture Overview](#2-architecture-overview)
3. [Build the SLURM Container Images](#3-build-the-slurm-container-images)
4. [Create the Podman Compose Stack](#4-create-the-podman-compose-stack)
5. [Launch the Cluster](#5-launch-the-cluster)
6. [Verify the Cluster](#6-verify-the-cluster)
7. [SLURM Fundamentals — Commands and Concepts](#7-slurm-fundamentals)
8. [Writing SLURM Batch Scripts](#8-writing-slurm-batch-scripts)
9. [GPU and GRES Configuration](#9-gpu-and-gres-configuration)
10. [AI/ML Workload Examples](#10-aiml-workload-examples)
11. [Monitoring and Accounting](#11-monitoring-and-accounting)
12. [Advanced Topics](#12-advanced-topics)
13. [Troubleshooting](#13-troubleshooting)
14. [Next Steps — Connecting to Real HPC/AI Infrastructure Roles](#14-next-steps)

---

## 1. Prerequisites

### System Requirements

- Pop!_OS (or any Linux distribution)
- At least 8 GB RAM (16 GB recommended)
- 20 GB free disk space
- Podman installed (v4.0+)
- podman-compose installed

### Install Podman and podman-compose

```bash
# Install Podman (Pop!_OS / Ubuntu-based)
sudo apt update
sudo apt install -y podman

# Verify
podman --version

# Install podman-compose via pip
pip install podman-compose --break-system-packages

# Verify
podman-compose --version
```

### Enable cgroups v2 (required for SLURM resource enforcement)

```bash
# Check current cgroup version
stat -fc %T /sys/fs/cgroup/

# If it says 'tmpfs', you're on cgroups v1. Switch to v2:
sudo grubby --update-kernel=ALL --args="systemd.unified_cgroup_hierarchy=1"
# Or manually edit /etc/default/grub and add to GRUB_CMDLINE_LINUX:
#   systemd.unified_cgroup_hierarchy=1
# Then: sudo update-grub && sudo reboot
```

---

## 2. Architecture Overview

Your local SLURM cluster will consist of the following containers, all running inside a single Podman pod:

```
┌─────────────────────────────────────────────────────┐
│                  Podman Pod: slurm-cluster           │
│                                                      │
│  ┌──────────┐  ┌──────────┐  ┌──────────┐           │
│  │ slurmctld│  │  slurmd   │  │  slurmd   │          │
│  │(controller)│ │ (node01) │  │ (node02) │           │
│  │ port 6817│  │ port 6818│  │ port 6819│           │
│  └────┬─────┘  └────┬─────┘  └────┬─────┘           │
│       │              │              │                 │
│  ┌────┴──────────────┴──────────────┴────┐           │
│  │           Shared Munge Key            │           │
│  └────┬──────────────────────────────────┘           │
│       │                                              │
│  ┌────┴─────┐  ┌──────────┐                          │
│  │ slurmdbd │  │ MariaDB  │                          │
│  │(accounting)│ │(database)│                          │
│  └──────────┘  └──────────┘                          │
│                                                      │
│  ┌──────────────────────────────────────┐            │
│  │   Shared Volume: /data/slurm-jobs    │            │
│  │   (job scripts and output files)     │            │
│  └──────────────────────────────────────┘            │
└──────────────────────────────────────────────────────┘
```

**Components:**

- **slurmctld** — The central controller daemon; manages job scheduling, resource allocation, and queue management.
- **slurmd** (×2) — Compute node daemons; execute the actual jobs. Two nodes let you practise multi-node jobs.
- **slurmdbd** — The database daemon; stores job accounting, usage, and fairshare data.
- **MariaDB** — Backend database for slurmdbd.
- **Munge** — Authentication service shared across all nodes (common key).

---

## 3. Build the SLURM Container Images

Create a project directory:

```bash
mkdir -p ~/slurm-lab/{config,scripts,jobs}
cd ~/slurm-lab
```

### 3.1 Dockerfile — Base SLURM Image

Create `Dockerfile.slurm`:

```dockerfile
FROM rockylinux:9

ARG SLURM_VERSION=24.05.4

# Install dependencies
RUN dnf -y install epel-release && \
    dnf -y groupinstall "Development Tools" && \
    dnf -y install \
      munge munge-libs munge-devel \
      mariadb-devel \
      python3 python3-pip python3-devel \
      pam-devel readline-devel \
      perl-ExtUtils-MakeMaker \
      openssl openssl-devel \
      hwloc hwloc-devel \
      lua lua-devel \
      json-c json-c-devel \
      http-parser http-parser-devel \
      libyaml libyaml-devel \
      curl wget tar bzip2 \
      sudo hostname iproute net-tools \
      dbus-devel \
    && dnf clean all

# Create slurm user
RUN groupadd -g 1001 slurm && \
    useradd -m -u 1001 -g slurm slurm

# Download and compile SLURM
RUN cd /tmp && \
    wget https://download.schedmd.com/slurm/slurm-${SLURM_VERSION}.tar.bz2 && \
    tar xjf slurm-${SLURM_VERSION}.tar.bz2 && \
    cd slurm-${SLURM_VERSION} && \
    ./configure --prefix=/usr --sysconfdir=/etc/slurm \
      --with-mysql_config=/usr/bin/mysql_config \
      --with-munge=/usr && \
    make -j$(nproc) && \
    make install && \
    cd / && rm -rf /tmp/slurm-*

# Create required directories
RUN mkdir -p /etc/slurm /var/spool/slurmctld /var/spool/slurmd \
    /var/log/slurm /var/run/slurm /data/slurm-jobs && \
    chown -R slurm:slurm /var/spool/slurmctld /var/spool/slurmd \
    /var/log/slurm /var/run/slurm /data/slurm-jobs

# Install Python ML libraries (for AI workload examples)
RUN pip3 install --break-system-packages \
    numpy scipy scikit-learn torch --index-url https://download.pytorch.org/whl/cpu

COPY config/slurm.conf /etc/slurm/slurm.conf
COPY config/slurmdbd.conf /etc/slurm/slurmdbd.conf
COPY config/cgroup.conf /etc/slurm/cgroup.conf
COPY scripts/docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
```

### 3.2 SLURM Configuration — slurm.conf

Create `config/slurm.conf`:

```conf
# ============================================================
# slurm.conf — SLURM Configuration for Local Podman Lab
# ============================================================

# --- Cluster Identity ---
ClusterName=locallab
SlurmctldHost=slurmctld

# --- Authentication ---
AuthType=auth/munge
CryptoType=crypto/munge

# --- Logging ---
SlurmctldLogFile=/var/log/slurm/slurmctld.log
SlurmdLogFile=/var/log/slurm/slurmd.log
SlurmctldDebug=info
SlurmdDebug=info

# --- Process Tracking ---
ProctrackType=proctrack/linuxproc

# --- Scheduling ---
SchedulerType=sched/backfill
SelectType=select/cons_tres
SelectTypeParameters=CR_Core_Memory

# --- Accounting ---
AccountingStorageType=accounting_storage/slurmdbd
AccountingStorageHost=slurmdbd
AccountingStoragePort=6819
JobAcctGatherType=jobacct_gather/linux

# --- State Save ---
StateSaveLocation=/var/spool/slurmctld
SlurmdSpoolDir=/var/spool/slurmd

# --- Ports ---
SlurmctldPort=6817
SlurmdPort=6818

# --- Timeouts ---
ReturnToService=2
InactiveLimit=0
MinJobAge=300
SlurmctldTimeout=120
SlurmdTimeout=300
Waittime=0

# --- Default Resources ---
DefMemPerCPU=512
MaxMemPerCPU=2048

# --- Compute Nodes ---
# Each container simulates a 4-CPU, 4GB RAM node
NodeName=node01 CPUs=4 RealMemory=4096 State=UNKNOWN
NodeName=node02 CPUs=4 RealMemory=4096 State=UNKNOWN

# --- Partitions ---
PartitionName=batch Nodes=node01,node02 Default=YES MaxTime=INFINITE State=UP
PartitionName=gpu   Nodes=node01        MaxTime=INFINITE State=UP
PartitionName=debug Nodes=node01        MaxTime=00:30:00 State=UP
```

### 3.3 Accounting Configuration — slurmdbd.conf

Create `config/slurmdbd.conf`:

```conf
# slurmdbd.conf
AuthType=auth/munge
DbdHost=slurmdbd
DbdPort=6819
SlurmUser=slurm
DebugLevel=info
LogFile=/var/log/slurm/slurmdbd.log
PidFile=/var/run/slurm/slurmdbd.pid
StorageType=accounting_storage/mysql
StorageHost=mariadb
StoragePort=3306
StorageUser=slurm
StoragePass=slurmdbpass
StorageLoc=slurm_acct_db
```

### 3.4 Cgroup Configuration — cgroup.conf

Create `config/cgroup.conf`:

```conf
# cgroup.conf — Resource Isolation
CgroupPlugin=autodetect
ConstrainCores=yes
ConstrainRAMSpace=yes
ConstrainSwapSpace=yes
```

### 3.5 Entrypoint Script

Create `scripts/docker-entrypoint.sh`:

```bash
#!/bin/bash
set -e

# Generate munge key if not present (shared via volume)
if [ ! -f /etc/munge/munge.key ]; then
    echo "Waiting for munge key..."
    while [ ! -f /etc/munge/munge.key ]; do
        sleep 1
    done
fi

# Fix ownership
chown -R munge:munge /etc/munge /var/log/munge /var/lib/munge /run/munge
chmod 400 /etc/munge/munge.key

# Start munge
sudo -u munge munged --force

# Fix SLURM directories ownership
chown -R slurm:slurm /var/spool/slurmctld /var/spool/slurmd /var/log/slurm /var/run/slurm

# Determine role from command argument
case "$1" in
    slurmctld)
        echo "Starting SLURM Controller..."
        exec slurmctld -Dvvv
        ;;
    slurmd)
        echo "Starting SLURM Compute Daemon on $(hostname)..."
        exec slurmd -Dvvv
        ;;
    slurmdbd)
        echo "Starting SLURM Database Daemon..."
        # Wait for MariaDB to be ready
        echo "Waiting for MariaDB..."
        while ! mysql -h mariadb -u slurm -pslurmdbpass -e "SELECT 1" &>/dev/null; do
            sleep 2
        done
        echo "MariaDB is ready."
        exec slurmdbd -Dvvv
        ;;
    *)
        exec "$@"
        ;;
esac
```

---

## 4. Create the Podman Compose Stack

Create `podman-compose.yml` in `~/slurm-lab/`:

```yaml
version: "3"

services:
  # --- MariaDB (Accounting Database) ---
  mariadb:
    image: docker.io/library/mariadb:10.11
    container_name: mariadb
    hostname: mariadb
    environment:
      MYSQL_ROOT_PASSWORD: rootpass
      MYSQL_DATABASE: slurm_acct_db
      MYSQL_USER: slurm
      MYSQL_PASSWORD: slurmdbpass
    volumes:
      - mariadb_data:/var/lib/mysql
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 10s
      timeout: 5s
      retries: 5
    networks:
      - slurm-net

  # --- Munge Key Generator (init container) ---
  munge-init:
    build:
      context: .
      dockerfile: Dockerfile.slurm
    container_name: munge-init
    hostname: munge-init
    entrypoint: ["/bin/bash", "-c"]
    command:
      - |
        if [ ! -f /etc/munge/munge.key ]; then
          echo "Generating munge key..."
          dd if=/dev/urandom of=/etc/munge/munge.key bs=1024 count=1
          chmod 400 /etc/munge/munge.key
          chown munge:munge /etc/munge/munge.key
        fi
        echo "Munge key ready."
    volumes:
      - munge_key:/etc/munge
    networks:
      - slurm-net

  # --- SLURM Database Daemon ---
  slurmdbd:
    build:
      context: .
      dockerfile: Dockerfile.slurm
    container_name: slurmdbd
    hostname: slurmdbd
    command: ["slurmdbd"]
    volumes:
      - munge_key:/etc/munge
      - slurm_logs:/var/log/slurm
    depends_on:
      mariadb:
        condition: service_healthy
      munge-init:
        condition: service_completed_successfully
    networks:
      - slurm-net

  # --- SLURM Controller ---
  slurmctld:
    build:
      context: .
      dockerfile: Dockerfile.slurm
    container_name: slurmctld
    hostname: slurmctld
    command: ["slurmctld"]
    volumes:
      - munge_key:/etc/munge
      - slurm_logs:/var/log/slurm
      - shared_jobs:/data/slurm-jobs
      - slurmctld_state:/var/spool/slurmctld
    depends_on:
      - slurmdbd
    networks:
      - slurm-net

  # --- Compute Node 01 ---
  node01:
    build:
      context: .
      dockerfile: Dockerfile.slurm
    container_name: node01
    hostname: node01
    command: ["slurmd"]
    volumes:
      - munge_key:/etc/munge
      - slurm_logs:/var/log/slurm
      - shared_jobs:/data/slurm-jobs
    depends_on:
      - slurmctld
    networks:
      - slurm-net

  # --- Compute Node 02 ---
  node02:
    build:
      context: .
      dockerfile: Dockerfile.slurm
    container_name: node02
    hostname: node02
    command: ["slurmd"]
    volumes:
      - munge_key:/etc/munge
      - slurm_logs:/var/log/slurm
      - shared_jobs:/data/slurm-jobs
    depends_on:
      - slurmctld
    networks:
      - slurm-net

volumes:
  mariadb_data:
  munge_key:
  slurm_logs:
  shared_jobs:
  slurmctld_state:

networks:
  slurm-net:
    driver: bridge
```

---

## 5. Launch the Cluster

```bash
cd ~/slurm-lab

# Build the images
podman-compose build

# Start the cluster (detached)
podman-compose up -d

# Watch the logs to confirm startup
podman-compose logs -f
# Wait until you see:
#   "slurmctld: slurmctld version 24.05.4 started"
#   "slurmd: slurmd version 24.05.4 started"

# Press Ctrl+C to exit logs
```

### Set Up Accounting (one-time)

```bash
# Exec into the controller
podman exec -it slurmctld bash

# Create the cluster in accounting
sacctmgr -i add cluster locallab

# Create an account and user
sacctmgr -i add account default Description="Default Account" Organization="Lab"
sacctmgr -i add user $USER DefaultAccount=default

exit
```

---

## 6. Verify the Cluster

```bash
# Exec into the controller to run SLURM commands
podman exec -it slurmctld bash

# Check cluster info
sinfo
# Expected output:
# PARTITION  AVAIL  TIMELIMIT  NODES  STATE  NODELIST
# batch*       up   infinite      2   idle   node01,node02
# gpu          up   infinite      1   idle   node01
# debug        up     30:00      1   idle   node01

# Check node details
scontrol show nodes

# Check partitions
scontrol show partitions

# Run a quick test job
srun --nodes=1 --ntasks=1 hostname
# Should return: node01 or node02

# Submit a batch job
echo '#!/bin/bash
#SBATCH --job-name=test
#SBATCH --output=/data/slurm-jobs/test_%j.out
echo "Hello from $(hostname) at $(date)"
sleep 5
echo "Job complete"' > /data/slurm-jobs/test.sh

sbatch /data/slurm-jobs/test.sh

# Check queue
squeue

# Check job output once complete
cat /data/slurm-jobs/test_*.out
```

---

## 7. SLURM Fundamentals — Commands and Concepts

### 7.1 Essential Commands

| Command | Purpose | Example |
|---------|---------|---------|
| `sinfo` | Cluster and partition status | `sinfo -N -l` (per-node detail) |
| `squeue` | View job queue | `squeue -u $USER` |
| `sbatch` | Submit a batch job | `sbatch job.sh` |
| `srun` | Run an interactive/parallel task | `srun --ntasks=4 ./myapp` |
| `salloc` | Allocate resources interactively | `salloc --nodes=2 --time=01:00:00` |
| `scancel` | Cancel a job | `scancel 12345` |
| `scontrol` | Admin control and inspection | `scontrol show job 12345` |
| `sacct` | View job accounting history | `sacct -j 12345 --format=JobID,Elapsed,MaxRSS` |
| `sacctmgr` | Manage accounts, users, QOS | `sacctmgr show assoc` |
| `sstat` | Stats on running jobs | `sstat -j 12345 --format=AveCPU,MaxRSS` |

### 7.2 Key Concepts

**Partitions** — Logical groupings of nodes (like queues). Each partition can have its own time limits, access controls, and priority. In production HPC, you'll see partitions like `gpu`, `cpu`, `highmem`, `preemptible`.

**QOS (Quality of Service)** — Defines limits and priorities: max jobs, max CPUs, priority weights. Used to implement fairshare policies for multi-tenant clusters.

**Job Arrays** — Submit hundreds of near-identical jobs with one command. Each array element gets a unique `$SLURM_ARRAY_TASK_ID`. Essential for hyperparameter sweeps.

**TRES (Trackable Resources)** — SLURM tracks CPUs, memory, GPUs, and custom resources. The `select/cons_tres` plugin enables fine-grained GPU scheduling.

**Fair Share** — Scheduling algorithm that balances usage across users/groups over time. Users who've consumed less of their allocation get higher priority.

---

## 8. Writing SLURM Batch Scripts

### 8.1 Basic Structure

```bash
#!/bin/bash
#SBATCH --job-name=my-job           # Job name
#SBATCH --partition=batch           # Partition (queue)
#SBATCH --nodes=1                   # Number of nodes
#SBATCH --ntasks=1                  # Number of tasks (processes)
#SBATCH --cpus-per-task=4           # CPUs per task
#SBATCH --mem=4G                    # Total memory
#SBATCH --time=01:00:00             # Wall time limit (HH:MM:SS)
#SBATCH --output=/data/slurm-jobs/output_%j.log   # stdout (%j = job ID)
#SBATCH --error=/data/slurm-jobs/error_%j.log     # stderr

# Load modules (if using Environment Modules)
# module load python/3.11

echo "Job started on $(hostname) at $(date)"
echo "Working directory: $(pwd)"
echo "SLURM_JOB_ID: $SLURM_JOB_ID"
echo "SLURM_NODELIST: $SLURM_NODELIST"
echo "SLURM_NTASKS: $SLURM_NTASKS"

# Your workload here
python3 my_training_script.py

echo "Job finished at $(date)"
```

### 8.2 Multi-Node Job

```bash
#!/bin/bash
#SBATCH --job-name=multi-node
#SBATCH --partition=batch
#SBATCH --nodes=2
#SBATCH --ntasks-per-node=2
#SBATCH --cpus-per-task=2
#SBATCH --mem-per-cpu=512M
#SBATCH --time=00:30:00
#SBATCH --output=/data/slurm-jobs/multi_%j.log

echo "Running on nodes: $SLURM_NODELIST"
echo "Total tasks: $SLURM_NTASKS"

# srun distributes tasks across allocated nodes
srun bash -c 'echo "Task $SLURM_PROCID on $(hostname), CPU $SLURM_LOCALID"'
```

### 8.3 Job Array (Hyperparameter Sweep)

```bash
#!/bin/bash
#SBATCH --job-name=hp-sweep
#SBATCH --partition=batch
#SBATCH --array=0-9                  # 10 array tasks (indices 0 to 9)
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=2G
#SBATCH --time=00:30:00
#SBATCH --output=/data/slurm-jobs/sweep_%A_%a.log  # %A=array job, %a=task index

# Define hyperparameters based on array index
LEARNING_RATES=(0.001 0.002 0.005 0.01 0.02 0.05 0.1 0.2 0.5 1.0)
LR=${LEARNING_RATES[$SLURM_ARRAY_TASK_ID]}

echo "Array Task ID: $SLURM_ARRAY_TASK_ID"
echo "Learning Rate: $LR"

python3 /data/slurm-jobs/train.py --lr $LR --output /data/slurm-jobs/results_${SLURM_ARRAY_TASK_ID}.json
```

### 8.4 Job Dependencies (Pipeline)

```bash
# Step 1: Data preprocessing
JOB1=$(sbatch --parsable preprocess.sh)
echo "Preprocessing: $JOB1"

# Step 2: Training (runs after preprocessing succeeds)
JOB2=$(sbatch --parsable --dependency=afterok:$JOB1 train.sh)
echo "Training: $JOB2"

# Step 3: Evaluation (runs after training succeeds)
JOB3=$(sbatch --parsable --dependency=afterok:$JOB2 evaluate.sh)
echo "Evaluation: $JOB3"

# Step 4: Cleanup (runs after everything, even if they fail)
sbatch --dependency=afterany:$JOB1:$JOB2:$JOB3 cleanup.sh
```

---

## 9. GPU and GRES Configuration

Even without physical GPUs, you can configure SLURM to schedule "fake" GPU resources. This teaches you the GRES (Generic Resources) workflow that's critical for AI infrastructure roles.

### 9.1 Add GRES to slurm.conf

Append to your `config/slurm.conf`:

```conf
# --- GPU (GRES) Configuration ---
GresTypes=gpu
NodeName=node01 Gres=gpu:fake_a100:2
NodeName=node02 Gres=gpu:fake_a100:2
```

### 9.2 Create gres.conf

Create `config/gres.conf`:

```conf
# gres.conf — Define GPU resources
# In production, these would reference /dev/nvidia0, /dev/nvidia1, etc.
NodeName=node01 Name=gpu Type=fake_a100 Count=2
NodeName=node02 Name=gpu Type=fake_a100 Count=2
```

Add this file to your Dockerfile COPY and rebuild.

### 9.3 Submit a GPU Job

```bash
#!/bin/bash
#SBATCH --job-name=gpu-training
#SBATCH --partition=gpu
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=4G
#SBATCH --gres=gpu:fake_a100:1       # Request 1 GPU
#SBATCH --time=01:00:00
#SBATCH --output=/data/slurm-jobs/gpu_%j.log

echo "Allocated GPUs: $SLURM_JOB_GPUS"
echo "GPU devices: $CUDA_VISIBLE_DEVICES"

# In production, this would use actual CUDA
python3 -c "
import os
print(f'SLURM Job ID: {os.environ.get(\"SLURM_JOB_ID\")}')
print(f'CUDA_VISIBLE_DEVICES: {os.environ.get(\"CUDA_VISIBLE_DEVICES\", \"not set\")}')
print('Simulating GPU training...')
import time; time.sleep(10)
print('Training complete.')
"
```

### 9.4 Multi-GPU, Multi-Node Job

```bash
#!/bin/bash
#SBATCH --job-name=distributed-train
#SBATCH --partition=batch
#SBATCH --nodes=2
#SBATCH --ntasks-per-node=2
#SBATCH --gres=gpu:fake_a100:2
#SBATCH --cpus-per-task=2
#SBATCH --mem-per-cpu=1G
#SBATCH --time=02:00:00
#SBATCH --output=/data/slurm-jobs/dist_%j.log

echo "Nodes: $SLURM_NODELIST"
echo "GPUs per node: $SLURM_GPUS_ON_NODE"
echo "Total tasks: $SLURM_NTASKS"

# In production with real GPUs, you'd use torchrun or deepspeed here
srun python3 -c "
import os
rank = int(os.environ.get('SLURM_PROCID', 0))
local_rank = int(os.environ.get('SLURM_LOCALID', 0))
node = os.environ.get('SLURMD_NODENAME', 'unknown')
print(f'[Rank {rank}] on {node}, local_rank={local_rank}')
"
```

---

## 10. AI/ML Workload Examples

These examples simulate real AI infrastructure workflows using CPU-only PyTorch (since we have no physical GPUs).

### 10.1 Scikit-Learn Training Job

Create `/data/slurm-jobs/sklearn_train.py`:

```python
#!/usr/bin/env python3
"""SLURM-submitted ML training job using scikit-learn."""
import os
import json
import time
import argparse
from sklearn.datasets import make_classification
from sklearn.ensemble import RandomForestClassifier
from sklearn.model_selection import cross_val_score

parser = argparse.ArgumentParser()
parser.add_argument('--n-estimators', type=int, default=100)
parser.add_argument('--max-depth', type=int, default=10)
parser.add_argument('--output', type=str, default='/data/slurm-jobs/result.json')
args = parser.parse_args()

job_id = os.environ.get('SLURM_JOB_ID', 'local')
node = os.environ.get('SLURMD_NODENAME', 'local')

print(f"[Job {job_id}] Running on {node}")
print(f"[Job {job_id}] Params: n_estimators={args.n_estimators}, max_depth={args.max_depth}")

# Generate synthetic dataset
X, y = make_classification(n_samples=10000, n_features=20, n_informative=15, random_state=42)

# Train model
start = time.time()
clf = RandomForestClassifier(n_estimators=args.n_estimators, max_depth=args.max_depth, n_jobs=-1)
scores = cross_val_score(clf, X, y, cv=5)
elapsed = time.time() - start

result = {
    'job_id': job_id,
    'node': node,
    'n_estimators': args.n_estimators,
    'max_depth': args.max_depth,
    'mean_accuracy': float(scores.mean()),
    'std_accuracy': float(scores.std()),
    'elapsed_seconds': round(elapsed, 2)
}

print(f"[Job {job_id}] Accuracy: {scores.mean():.4f} ± {scores.std():.4f}")
print(f"[Job {job_id}] Time: {elapsed:.2f}s")

with open(args.output, 'w') as f:
    json.dump(result, f, indent=2)
```

SLURM submission script `jobs/sklearn_sweep.sh`:

```bash
#!/bin/bash
#SBATCH --job-name=sklearn-sweep
#SBATCH --partition=batch
#SBATCH --array=0-5
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=2G
#SBATCH --time=00:15:00
#SBATCH --output=/data/slurm-jobs/sklearn_%A_%a.log

ESTIMATORS=(50 100 200 300 500 1000)
DEPTHS=(5 10 15 20 25 30)

N_EST=${ESTIMATORS[$SLURM_ARRAY_TASK_ID]}
DEPTH=${DEPTHS[$SLURM_ARRAY_TASK_ID]}

python3 /data/slurm-jobs/sklearn_train.py \
    --n-estimators $N_EST \
    --max-depth $DEPTH \
    --output /data/slurm-jobs/result_${SLURM_ARRAY_TASK_ID}.json
```

### 10.2 PyTorch Distributed Training (CPU Simulation)

Create `/data/slurm-jobs/torch_distributed.py`:

```python
#!/usr/bin/env python3
"""Simulated distributed PyTorch training via SLURM.

This demonstrates how SLURM environment variables map to
PyTorch distributed training ranks — the same pattern used
for multi-node GPU training with torchrun/deepspeed.
"""
import os
import torch
import torch.nn as nn
import torch.optim as optim
from torch.utils.data import DataLoader, TensorDataset

# SLURM environment → training config
world_size = int(os.environ.get('SLURM_NTASKS', 1))
rank = int(os.environ.get('SLURM_PROCID', 0))
local_rank = int(os.environ.get('SLURM_LOCALID', 0))
node = os.environ.get('SLURMD_NODENAME', 'local')
job_id = os.environ.get('SLURM_JOB_ID', 'local')

print(f"[Rank {rank}/{world_size}] on {node}, local_rank={local_rank}")

# Simple model
model = nn.Sequential(
    nn.Linear(20, 64),
    nn.ReLU(),
    nn.Linear(64, 32),
    nn.ReLU(),
    nn.Linear(32, 1),
    nn.Sigmoid()
)

# Synthetic data (each rank gets a different shard)
torch.manual_seed(42 + rank)
X = torch.randn(1000, 20)
y = (X[:, 0] + X[:, 1] > 0).float().unsqueeze(1)
dataset = TensorDataset(X, y)
loader = DataLoader(dataset, batch_size=64, shuffle=True)

# Training loop
criterion = nn.BCELoss()
optimizer = optim.Adam(model.parameters(), lr=0.001)

for epoch in range(5):
    total_loss = 0
    for batch_X, batch_y in loader:
        optimizer.zero_grad()
        output = model(batch_X)
        loss = criterion(output, batch_y)
        loss.backward()
        optimizer.step()
        total_loss += loss.item()
    avg_loss = total_loss / len(loader)
    print(f"[Rank {rank}] Epoch {epoch+1}/5, Loss: {avg_loss:.4f}")

# Save model (only rank 0 in production)
if rank == 0:
    torch.save(model.state_dict(), f'/data/slurm-jobs/model_{job_id}.pt')
    print(f"[Rank 0] Model saved.")

print(f"[Rank {rank}] Training complete.")
```

Submission script `jobs/torch_distributed.sh`:

```bash
#!/bin/bash
#SBATCH --job-name=torch-dist
#SBATCH --partition=batch
#SBATCH --nodes=2
#SBATCH --ntasks-per-node=2
#SBATCH --cpus-per-task=2
#SBATCH --mem-per-cpu=1G
#SBATCH --time=00:30:00
#SBATCH --output=/data/slurm-jobs/torch_%j.log

echo "======================================="
echo "SLURM Distributed PyTorch Training"
echo "Job ID:     $SLURM_JOB_ID"
echo "Nodes:      $SLURM_NODELIST"
echo "Tasks:      $SLURM_NTASKS"
echo "======================================="

srun python3 /data/slurm-jobs/torch_distributed.py
```

### 10.3 Inference Batch Processing

Create `/data/slurm-jobs/batch_inference.py`:

```python
#!/usr/bin/env python3
"""Batch inference job — process a shard of data based on SLURM_ARRAY_TASK_ID."""
import os
import json
import time
import numpy as np

task_id = int(os.environ.get('SLURM_ARRAY_TASK_ID', 0))
job_id = os.environ.get('SLURM_JOB_ID', 'local')
total_shards = int(os.environ.get('SLURM_ARRAY_TASK_COUNT', 1))

print(f"[Shard {task_id}/{total_shards}] Starting inference on {os.environ.get('SLURMD_NODENAME', 'local')}")

# Simulate loading a model
time.sleep(2)
print(f"[Shard {task_id}] Model loaded.")

# Simulate processing a data shard
np.random.seed(task_id)
n_samples = 1000
data = np.random.randn(n_samples, 20)

# Fake inference
start = time.time()
predictions = np.random.rand(n_samples)
time.sleep(3)  # Simulate compute
elapsed = time.time() - start

result = {
    'shard_id': task_id,
    'job_id': job_id,
    'n_samples': n_samples,
    'mean_prediction': float(predictions.mean()),
    'elapsed_seconds': round(elapsed, 2)
}

output_path = f'/data/slurm-jobs/inference_shard_{task_id}.json'
with open(output_path, 'w') as f:
    json.dump(result, f, indent=2)

print(f"[Shard {task_id}] Complete. Results: {output_path}")
```

Submission script `jobs/batch_inference.sh`:

```bash
#!/bin/bash
#SBATCH --job-name=batch-infer
#SBATCH --partition=batch
#SBATCH --array=0-7                    # 8 shards
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=2G
#SBATCH --time=00:15:00
#SBATCH --output=/data/slurm-jobs/infer_%A_%a.log

python3 /data/slurm-jobs/batch_inference.py
```

---

## 11. Monitoring and Accounting

### 11.1 Job Accounting with sacct

```bash
# View completed jobs with resource usage
sacct --format=JobID,JobName,Partition,Elapsed,MaxRSS,MaxVMSize,State,ExitCode

# Detailed stats for a specific job
sacct -j <JOB_ID> --format=JobID,JobName,Elapsed,TotalCPU,MaxRSS,MaxDiskRead,MaxDiskWrite,State

# Usage by user
sacct --starttime=2024-01-01 --endtime=now --format=User,Account,Elapsed,TotalCPU,MaxRSS -u $USER

# Parse-friendly output
sacct -j <JOB_ID> --parsable2 --format=JobID,Elapsed,MaxRSS,State
```

### 11.2 Real-time Monitoring

```bash
# Watch the queue in real-time
watch -n 2 squeue

# Detailed node status
scontrol show nodes

# Job efficiency report
seff <JOB_ID>

# Cluster utilization
sinfo -N -l
```

### 11.3 Fair Share and Priorities

```bash
# Show fair share values
sshare -a

# Show job priority factors
sprio -l

# Show QOS configuration
sacctmgr show qos format=Name,Priority,MaxTRES,MaxWall
```

### 11.4 Setting Up QOS Policies

```bash
# Create QOS levels
sacctmgr -i add qos normal Priority=50 MaxTRESPerUser=cpu=8,mem=16G
sacctmgr -i add qos high   Priority=100 MaxTRESPerUser=cpu=16,mem=32G MaxWall=48:00:00
sacctmgr -i add qos low    Priority=10 MaxTRESPerUser=cpu=4,mem=8G

# Assign QOS to an account
sacctmgr -i modify account default set qos=normal,high,low defaultqos=normal
```

---

## 12. Advanced Topics

### 12.1 SLURM + Container Integration (Enroot/Pyxis Pattern)

In production AI clusters (NVIDIA DGX, cloud HPC), workloads run inside containers managed by SLURM via Pyxis + Enroot. You can simulate this pattern:

```bash
#!/bin/bash
#SBATCH --job-name=container-job
#SBATCH --partition=batch
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --time=00:30:00
#SBATCH --output=/data/slurm-jobs/container_%j.log

# In production with Pyxis, this would be:
# srun --container-image=nvcr.io/nvidia/pytorch:24.01-py3 python3 train.py

# Local simulation: run a Podman container from within the SLURM job
# (requires Podman socket access from compute nodes)
echo "Simulating containerised workload..."
echo "In production, this would use:"
echo "  srun --container-image=nvcr.io/nvidia/pytorch:24.01-py3 \\"
echo "       --container-mounts=/data:/data \\"
echo "       python3 /data/train.py"

python3 -c "
print('Running inside SLURM-scheduled container')
print('This is how NVIDIA DGX/HGX clusters run training jobs')
"
```

### 12.2 Job Preemption

Configure preemption to simulate production priority queues:

Add to `slurm.conf`:

```conf
PreemptType=preempt/partition_prio
PreemptMode=REQUEUE

# High-priority partition that can preempt batch
PartitionName=priority Nodes=node01,node02 MaxTime=04:00:00 State=UP Priority=100 PreemptMode=cancel
PartitionName=batch    Nodes=node01,node02 MaxTime=INFINITE State=UP Priority=50  Default=YES
```

### 12.3 SLURM REST API

SLURM provides a REST API (slurmrestd) for programmatic cluster interaction. This is increasingly used in MLOps platforms:

```bash
# Start the REST API daemon (inside the controller container)
slurmrestd -a rest_auth/local 0.0.0.0:6820 &

# Submit a job via API
curl -X POST http://localhost:6820/slurm/v0.0.40/job/submit \
  -H "Content-Type: application/json" \
  -d '{
    "job": {
      "name": "api-test",
      "partition": "batch",
      "nodes": "1",
      "tasks": "1",
      "current_working_directory": "/data/slurm-jobs",
      "environment": ["PATH=/usr/bin"],
      "script": "#!/bin/bash\necho Hello from REST API"
    }
  }'

# List jobs
curl http://localhost:6820/slurm/v0.0.40/jobs
```

### 12.4 Burst Scheduling to Cloud

Understand the concept of SLURM cloud bursting (relevant for hybrid HPC/cloud roles):

```conf
# Example cloud burst config in slurm.conf (conceptual)
# Nodes with State=CLOUD are powered up on demand
NodeName=cloud-[001-010] CPUs=8 RealMemory=32768 Gres=gpu:a100:4 State=CLOUD

# With AWS ParallelCluster, this is managed automatically.
# Understanding this architecture is key for AI infrastructure interviews.
```

---

## 13. Troubleshooting

### Common Issues and Fixes

**Nodes stuck in DOWN state:**
```bash
scontrol update NodeName=node01 State=IDLE Reason=""
```

**Munge authentication errors:**
```bash
# Verify munge is running on all nodes
podman exec node01 pgrep munged
podman exec node02 pgrep munged

# Test munge communication
podman exec slurmctld munge -n | podman exec -i node01 unmunge
```

**Jobs stuck in PENDING:**
```bash
# Check why a job is pending
scontrol show job <JOB_ID> | grep Reason

# Common reasons:
#   Priority       → higher priority jobs are ahead
#   Resources      → not enough CPUs/memory/GPUs available
#   QOSMaxJobsPerUserLimit → QOS limit reached
#   Dependency     → waiting for another job
```

**slurmdbd connection errors:**
```bash
# Check MariaDB is accessible
podman exec slurmdbd mysql -h mariadb -u slurm -pslurmdbpass -e "SHOW DATABASES;"

# Check slurmdbd logs
podman exec slurmdbd cat /var/log/slurm/slurmdbd.log | tail -20
```

### Useful Log Locations

```bash
podman exec slurmctld tail -f /var/log/slurm/slurmctld.log
podman exec node01 tail -f /var/log/slurm/slurmd.log
podman exec slurmdbd tail -f /var/log/slurm/slurmdbd.log
```

### Restart Cycle

```bash
cd ~/slurm-lab
podman-compose down
podman-compose up -d
```

---

## 14. Next Steps — Connecting to Real HPC/AI Infrastructure Roles

### Skills This Lab Demonstrates

Once you've worked through this lab, you can confidently discuss the following in interviews:

- **Job scheduling and resource management** — partitions, QOS, fair share, preemption, GPU (GRES) allocation.
- **Distributed workload orchestration** — multi-node jobs, MPI-style task distribution, job arrays for hyperparameter sweeps.
- **Container-native HPC** — SLURM + container runtimes (Enroot/Pyxis, Singularity/Apptainer).
- **Job pipelines and dependencies** — chaining preprocessing → training → evaluation → cleanup.
- **Monitoring and accounting** — sacct, sshare, job efficiency analysis.
- **REST API integration** — programmatic job submission for MLOps platforms.

### Stretch Goals

1. **Add Prometheus + Grafana monitoring** — Export SLURM metrics with `slurm-exporter` and build dashboards. You already know this stack from your Redwood/SRE work.
2. **Integrate with AWS ParallelCluster** — Spin up a real multi-node SLURM cluster on AWS with GPU instances for a short experiment. This directly maps to your target role profile.
3. **Set up Singularity/Apptainer** — Build and run HPC containers, which is the standard in academic and research HPC (as opposed to Docker/Podman).
4. **Experiment with NVIDIA Enroot** — The container runtime used on DGX clusters with SLURM + Pyxis plugin.
5. **Build an MLOps pipeline** — Combine SLURM job submission with MLflow experiment tracking, creating a lightweight training platform.

### Interview Talking Points

Frame your experience as: "I built a local SLURM cluster to practise HPC job scheduling, GPU resource management, and distributed AI training workflows. I configured GRES for GPU allocation, set up multi-node PyTorch training jobs, implemented QOS policies for multi-tenant fairshare, and integrated container runtimes — the same patterns used on NVIDIA DGX and cloud HPC platforms like AWS ParallelCluster."

---

*Guide created for Nikhil's HPC/AI Infrastructure learning path. Last updated: May 2026.*
