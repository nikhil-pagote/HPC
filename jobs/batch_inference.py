#!/usr/bin/env python3
"""Sharded batch inference — each array task processes one data shard."""
import os
import json
import time
import numpy as np

task_id = int(os.environ.get('SLURM_ARRAY_TASK_ID', 0))
job_id = os.environ.get('SLURM_JOB_ID', 'local')
total_shards = int(os.environ.get('SLURM_ARRAY_TASK_COUNT', 1))

print(f"[Shard {task_id}/{total_shards}] on {os.environ.get('SLURMD_NODENAME', 'local')}")

time.sleep(2)  # simulate model load
np.random.seed(task_id)
predictions = np.random.rand(1000)
time.sleep(3)  # simulate compute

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
