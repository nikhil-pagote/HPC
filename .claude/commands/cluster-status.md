# Cluster Status

Show the current state of the local SLURM cluster: container health, node status, and job queue.

```bash
echo "=== Container Status ===" && podman ps --filter name=slurmctld --filter name=node01 --filter name=node02 --filter name=slurmdbd --filter name=mariadb --format "table {{.Names}}\t{{.Status}}"
echo ""
echo "=== Node Status ===" && podman exec slurmctld sinfo -N -l 2>/dev/null || echo "slurmctld not ready"
echo ""
echo "=== Job Queue ===" && podman exec slurmctld squeue 2>/dev/null || echo "No jobs or controller not ready"
```
