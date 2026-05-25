# Generate Documentation

Generate a comprehensive SLURM tutorial document based on the current project — covering Podman play kube setup, cluster architecture, commands, job patterns, and AI workloads used in this hands-on lab.

Read the following files to gather accurate details before writing:
- CLAUDE.md
- Readme.md
- slurm-cluster.yaml
- Dockerfile.slurm
- config/slurm.conf
- config/gres.conf
- scripts/docker-entrypoint.sh
- jobs/sklearn_sweep.sh
- jobs/torch_distributed.sh
- jobs/batch_inference.sh

Then generate docs/slurm-tutorial.md with:
1. Overview of the local lab architecture (Podman play kube, each pod role)
2. Prerequisites and one-time setup (cgroups v2, Podman netavark, build.sh)
3. Cluster lifecycle (build, up, down, setup-accounting)
4. SLURM fundamentals — commands table, key concepts (partitions, QOS, fairshare, GRES, job arrays)
5. Job script patterns with annotated examples from the jobs/ directory
6. AI/ML workload walkthroughs: sklearn sweep, distributed PyTorch, batch inference
7. Monitoring and accounting (sacct, seff, sshare, sprio)
8. Troubleshooting reference

Write to docs/slurm-tutorial.md. Use concrete commands and values from the actual project files — no generic placeholders.
