#!/usr/bin/env python3
"""
Simulates distributed PyTorch training using SLURM env vars.
SLURM_PROCID / SLURM_NTASKS map directly to distributed rank / world_size
used by torchrun and deepspeed on real GPU clusters.
"""
import os
import torch
import torch.nn as nn
import torch.optim as optim
from torch.utils.data import DataLoader, TensorDataset

world_size = int(os.environ.get('SLURM_NTASKS', 1))
rank = int(os.environ.get('SLURM_PROCID', 0))
local_rank = int(os.environ.get('SLURM_LOCALID', 0))
node = os.environ.get('SLURMD_NODENAME', 'local')
job_id = os.environ.get('SLURM_JOB_ID', 'local')

print(f"[Rank {rank}/{world_size}] on {node}, local_rank={local_rank}")

model = nn.Sequential(
    nn.Linear(20, 64), nn.ReLU(),
    nn.Linear(64, 32), nn.ReLU(),
    nn.Linear(32, 1), nn.Sigmoid(),
)

torch.manual_seed(42 + rank)
X = torch.randn(1000, 20)
y = (X[:, 0] + X[:, 1] > 0).float().unsqueeze(1)
loader = DataLoader(TensorDataset(X, y), batch_size=64, shuffle=True)

criterion = nn.BCELoss()
optimizer = optim.Adam(model.parameters(), lr=0.001)

for epoch in range(5):
    total_loss = sum(
        (lambda: (optimizer.zero_grad(), loss := criterion(model(bx), by),
                  loss.backward(), optimizer.step(), loss.item()))()[-1]
        for bx, by in loader
    )
    print(f"[Rank {rank}] Epoch {epoch+1}/5, Loss: {total_loss/len(loader):.4f}")

if rank == 0:
    torch.save(model.state_dict(), f'/data/slurm-jobs/model_{job_id}.pt')
    print(f"[Rank 0] Model saved to /data/slurm-jobs/model_{job_id}.pt")

print(f"[Rank {rank}] Done.")
