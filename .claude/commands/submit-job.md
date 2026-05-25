# Submit Job

Submit a SLURM batch job and watch its progress. Pass the path to a job script as the argument.

Usage: `/submit-job jobs/my-job.sh`

```bash
SCRIPT="${1:-/data/slurm-jobs/test.sh}"
echo "Submitting: $SCRIPT"
JOB_ID=$(podman exec slurmctld sbatch "$SCRIPT" 2>&1 | awk '{print $NF}')
echo "Job ID: $JOB_ID"
echo ""
echo "Watching queue (Ctrl+C to stop)..."
podman exec slurmctld watch -n 2 "squeue; echo ''; sacct -j $JOB_ID --format=JobID,State,Elapsed,MaxRSS 2>/dev/null"
```
