# Job Logs

Tail the SLURM daemon logs for debugging. Shows slurmctld, slurmd (node01), and slurmdbd logs.

```bash
echo "=== slurmctld log ===" && podman exec slurmctld tail -20 /var/log/slurm/slurmctld.log 2>/dev/null
echo ""
echo "=== node01 slurmd log ===" && podman exec node01 tail -20 /var/log/slurm/slurmd.log 2>/dev/null
echo ""
echo "=== slurmdbd log ===" && podman exec slurmdbd tail -20 /var/log/slurm/slurmdbd.log 2>/dev/null
```
