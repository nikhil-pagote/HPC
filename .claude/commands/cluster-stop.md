# Stop Cluster

Tear down all SLURM cluster pods and remove associated Podman volumes.

```bash
cd /home/nikhil/Documents/HPC && ./build.sh down
```

This runs `podman play kube slurm-cluster.yaml --down` which stops and removes:
- All pods: munge-init, mariadb, slurmdbd, slurmctld, node01, node02
- All PVC-backed volumes: munge-key, shared-jobs, slurm-logs, slurmctld-state, mariadb-data

To restart cleanly after stopping:

```bash
cd /home/nikhil/Documents/HPC && ./build.sh restart
```

To verify everything is down:

```bash
podman pod ps
podman volume ls
```
