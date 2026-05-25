---
name: write-job
description: Write a new SLURM batch job script and companion Python workload. Use when asked to create a training job, sweep, multi-node job, inference pipeline, or job dependency chain.
---

Read the existing jobs in `/home/nikhil/Documents/HPC/jobs/` to understand the project's patterns before writing.

Rules for all jobs in this lab:
- Scripts go in `jobs/` (mounted as `/data/slurm-jobs/` inside the cluster)
- Output/error logs: `--output=/data/slurm-jobs/<name>_%j.log` and `--error=/data/slurm-jobs/<name>_%j.err`
- Node limits: each node has 4 CPUs and 4 GB RAM — keep `--mem` ≤ 3G and `--cpus-per-task` ≤ 4
- Partitions: `batch` (both nodes), `gpu` (node01 only, fake_a100 GRES), `debug` (node01, 30-min limit)
- GPU jobs: `--partition=gpu --gres=gpu:fake_a100:1` (max 2 per node)
- Python env: numpy, scipy, scikit-learn, torch (CPU build) are available

SLURM env vars to use in Python scripts (mirrors real GPU clusters):
- `SLURM_JOB_ID`, `SLURM_PROCID` (rank), `SLURM_NTASKS` (world size)
- `SLURM_LOCALID` (local rank), `SLURMD_NODENAME`, `SLURM_ARRAY_TASK_ID`

After writing both files, provide the submit command:
```bash
podman exec slurmctld sbatch /data/slurm-jobs/<script>.sh
```
