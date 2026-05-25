#!/bin/bash
# Stop hook — fires when Claude finishes a turn.
# Shows quick-reference cluster commands.

echo ""
echo "── SLURM Lab Quick Reference ─────────────────────────────────────"
echo "  ./build.sh up              build image + start all pods"
echo "  ./build.sh status          show pods + sinfo + squeue"
echo "  ./build.sh down            tear down cluster"
echo "  ./build.sh logs <pod>      tail pod logs"
echo "  podman exec -it slurmctld bash   enter the controller"
echo "──────────────────────────────────────────────────────────────────"
echo ""
