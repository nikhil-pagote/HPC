#!/bin/bash
#SBATCH --job-name=batch-infer
#SBATCH --partition=batch
#SBATCH --array=0-7
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=2G
#SBATCH --time=00:15:00
#SBATCH --output=/data/slurm-jobs/infer_%A_%a.log

python3 /data/slurm-jobs/batch_inference.py
