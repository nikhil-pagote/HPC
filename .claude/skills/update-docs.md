---
name: update-docs
description: Update or generate project documentation. Use when a new feature is added, a config changes, or the tutorial needs a new section. Delegates to doc-agent.
---

Read the relevant project files first, then update or create documentation in `docs/`.

Key rules:
- **Always use Mermaid for visualizations** — `graph TD/LR` for architecture, `sequenceDiagram` for startup/lifecycle, `flowchart LR` for pipelines, `gantt` for scheduling. Never use ASCII art.
- Main tutorial: `docs/slurm-tutorial.md`
- Use real values from project files — no placeholders
- Reference `build.sh` commands, not raw `podman play kube` commands, for lifecycle operations
- Always note when a config change requires `podman build -t slurm-lab:latest -f Dockerfile.slurm . && ./build.sh restart`
- Keep SLURM concepts grounded: relate partitions/QOS/GRES to real HPC clusters (NVIDIA DGX, AWS ParallelCluster)

Spawn the `doc-agent` subagent to do the actual writing if the task is larger than a single section update.
