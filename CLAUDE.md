# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Purpose

A local SLURM learning lab running entirely inside Podman containers on Pop!_OS. The cluster simulates a real HPC environment — controller, compute nodes, accounting database — so you can practice job scheduling and AI/ML workload patterns without real hardware.

## Cluster Architecture

```
Podman Pods (podman play kube):
├── munge-init     — one-shot: generates shared munge auth key, then exits
├── mariadb        — accounting database backend
├── slurmdbd       — accounting daemon (port 6819)
├── slurmctld      — scheduler/controller (port 6817)
├── node01         — compute node (slurmd, port 6818)
└── node02         — compute node (slurmd, port 6819)

Shared PVCs (Podman volumes):
├── munge-key      — auth key shared across all SLURM pods
├── shared-jobs    — job scripts + output, mounted at /data/slurm-jobs/
├── slurm-logs     — daemon logs
├── slurmctld-state — controller state (job queue persistence)
└── mariadb-data   — database storage
```

Each Pod has its own hostname matching its name. Pods resolve each other by DNS via Podman's aardvark-dns. Startup ordering is handled by wait-loops in `scripts/docker-entrypoint.sh`.

## Build & Launch

```bash
# Build image + deploy cluster
./build.sh up

# Or step by step:
podman build -t slurm-lab:latest -f Dockerfile.slurm .
podman play kube slurm-cluster.yaml

# One-time accounting setup (after first launch)
./build.sh setup-accounting

# Other operations
./build.sh status          # show pods + sinfo + squeue
./build.sh down            # tear down all pods and volumes
./build.sh restart         # down + up
./build.sh logs slurmctld  # tail a container's logs
```

## Running SLURM Commands

All SLURM commands run inside the controller pod:

```bash
podman exec -it slurmctld bash      # interactive shell
podman exec slurmctld sinfo         # one-liner
podman exec slurmctld squeue
podman exec slurmctld sbatch /data/slurm-jobs/my-job.sh
```

## Key SLURM Commands

```bash
sinfo                                                     # cluster/partition status
squeue -u $USER                                           # your jobs
sbatch /data/slurm-jobs/job.sh                            # submit batch job
srun --nodes=1 --ntasks=1 hostname                        # interactive run
scancel <jobid>                                           # cancel job
scontrol show job <jobid> | grep Reason                   # why is job PENDING?
sacct -j <jobid> --format=JobID,Elapsed,MaxRSS,State      # job accounting
seff <jobid>                                              # job efficiency report
watch -n 2 squeue                                         # live queue
sshare -a                                                 # fair share values
sprio -l                                                  # job priority factors
```

## Project Structure

```
.
├── Dockerfile.slurm          # builds the SLURM image (RockyLinux 9 + SLURM 24.05.4)
├── slurm-cluster.yaml        # podman play kube manifest (PVCs + Pods)
├── build.sh                  # helper: build / up / down / status / logs
├── config/
│   ├── slurm.conf            # partitions, nodes, scheduling policy
│   ├── slurmdbd.conf         # accounting daemon → MariaDB connection
│   ├── cgroup.conf           # CPU/RAM/swap isolation
│   └── gres.conf             # fake GPU definitions (fake_a100 × 2 per node)
├── scripts/
│   └── docker-entrypoint.sh  # container startup: munge → slurm daemon
└── jobs/                     # job scripts (copied into /data/slurm-jobs/ shared PVC)
    ├── sklearn_train.py       # scikit-learn RF training with --n-estimators/--max-depth
    ├── sklearn_sweep.sh       # job array sweep over 6 hyperparameter combos
    ├── torch_distributed.py   # PyTorch sim using SLURM_PROCID/SLURM_NTASKS
    ├── torch_distributed.sh   # 2-node × 2-task distributed job
    ├── batch_inference.py     # sharded inference via SLURM_ARRAY_TASK_ID
    └── batch_inference.sh     # 8-shard inference array job
```

## Config Files

Baked into the image at build time via `COPY` in Dockerfile.slurm. After editing any config, rebuild: `podman build -t slurm-lab:latest -f Dockerfile.slurm . && ./build.sh restart`.

## Partitions

| Partition | Nodes | Time Limit | Use |
|-----------|-------|-----------|-----|
| `batch` (default) | node01, node02 | unlimited | general jobs |
| `gpu` | node01 | unlimited | GPU/GRES jobs |
| `debug` | node01 | 30 min | quick tests |

## GPU / GRES

Fake GPUs (`fake_a100`, 2 per node) are defined in `config/gres.conf`. Teaches GRES allocation without real hardware.

```bash
#SBATCH --partition=gpu
#SBATCH --gres=gpu:fake_a100:1
echo "Allocated: $SLURM_JOB_GPUS"
```

## Job Script Patterns

### Job array (hyperparameter sweep)
```bash
#SBATCH --array=0-9
#SBATCH --output=/data/slurm-jobs/sweep_%A_%a.log
python3 /data/slurm-jobs/train.py --lr ${LR_VALUES[$SLURM_ARRAY_TASK_ID]}
```

### Multi-node distributed job
```bash
#SBATCH --nodes=2
#SBATCH --ntasks-per-node=2
srun python3 /data/slurm-jobs/torch_distributed.py
```

### Pipeline (job dependencies)
```bash
JOB1=$(sbatch --parsable preprocess.sh)
JOB2=$(sbatch --parsable --dependency=afterok:$JOB1 train.sh)
sbatch --dependency=afterany:$JOB1:$JOB2 cleanup.sh
```

## Troubleshooting

**Nodes stuck in DOWN:**
```bash
podman exec slurmctld scontrol update NodeName=node01 State=IDLE Reason=""
```

**Jobs stuck in PENDING — check reason:**
```bash
podman exec slurmctld scontrol show job <jobid> | grep Reason
# Priority = higher-priority jobs ahead
# Resources = not enough CPUs/memory/GPUs
# Dependency = waiting for another job
```

**Munge auth errors:**
```bash
podman exec slurmctld munge -n | podman exec -i node01 unmunge
```

**slurmdbd not connecting:**
```bash
podman exec mariadb mysql -u slurm -pslurmdbpass -e "SHOW DATABASES;"
podman exec slurmdbd tail -20 /var/log/slurm/slurmdbd.log
```

**View logs:**
```bash
./build.sh logs slurmctld
./build.sh logs node01
./build.sh logs slurmdbd
```

## Prerequisites

- Pop!_OS / Ubuntu-based Linux
- Podman v4.0+ with netavark network backend (aardvark-dns required for inter-pod DNS)
- cgroups v2: `stat -fc %T /sys/fs/cgroup/` must return `cgroup2fs`
- 8 GB+ RAM, 20 GB+ disk
