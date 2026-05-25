#!/bin/bash
#SBATCH --job-name=torch-dist
#SBATCH --partition=batch
#SBATCH --nodes=2
#SBATCH --ntasks-per-node=2
#SBATCH --cpus-per-task=2
#SBATCH --mem-per-cpu=1G
#SBATCH --time=00:30:00
#SBATCH --output=/data/slurm-jobs/torch_%j.log

echo "Job $SLURM_JOB_ID | Nodes: $SLURM_NODELIST | Tasks: $SLURM_NTASKS"

srun python3 /data/slurm-jobs/torch_distributed.py
