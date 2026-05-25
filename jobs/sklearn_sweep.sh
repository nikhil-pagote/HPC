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
    --n-estimators "$N_EST" \
    --max-depth "$DEPTH" \
    --output "/data/slurm-jobs/result_${SLURM_ARRAY_TASK_ID}.json"
