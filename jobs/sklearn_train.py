#!/usr/bin/env python3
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

X, y = make_classification(n_samples=10000, n_features=20, n_informative=15, random_state=42)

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
    'elapsed_seconds': round(elapsed, 2),
}

print(f"[Job {job_id}] Accuracy: {scores.mean():.4f} ± {scores.std():.4f} in {elapsed:.2f}s")

with open(args.output, 'w') as f:
    json.dump(result, f, indent=2)
