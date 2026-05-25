#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

case "${1:-up}" in
  build)
    echo "Building slurm-lab image..."
    podman build -t slurm-lab:latest -f "$SCRIPT_DIR/Dockerfile.slurm" "$SCRIPT_DIR"
    echo "Build complete."
    ;;

  up)
    echo "Building slurm-lab image..."
    podman build -t slurm-lab:latest -f "$SCRIPT_DIR/Dockerfile.slurm" "$SCRIPT_DIR"
    echo "Deploying cluster..."
    podman play kube "$SCRIPT_DIR/slurm-cluster.yaml"
    echo ""
    echo "Waiting 15s for daemons to start..."
    sleep 15
    echo ""
    echo "=== Cluster Status ==="
    podman exec slurmctld sinfo 2>/dev/null || echo "slurmctld not ready yet — check: podman logs slurmctld"
    echo ""
    echo "Exec into controller:  podman exec -it slurmctld bash"
    ;;

  down)
    echo "Tearing down cluster..."
    podman play kube "$SCRIPT_DIR/slurm-cluster.yaml" --down
    echo "Done."
    ;;

  restart)
    "$0" down
    "$0" up
    ;;

  status)
    echo "=== Pods ==="
    podman pod ps
    echo ""
    echo "=== SLURM Nodes ==="
    podman exec slurmctld sinfo 2>/dev/null || echo "Controller not running."
    echo ""
    echo "=== Job Queue ==="
    podman exec slurmctld squeue 2>/dev/null || echo "Controller not running."
    ;;

  logs)
    SERVICE="${2:-slurmctld}"
    podman logs -f "$SERVICE"
    ;;

  setup-accounting)
    echo "Setting up SLURM accounting (run once after first launch)..."
    podman exec slurmctld sacctmgr -i add cluster locallab
    podman exec slurmctld sacctmgr -i add account default Description="Default Account" Organization="Lab"
    podman exec slurmctld sacctmgr -i add user "$USER" DefaultAccount=default
    echo "Accounting setup complete."
    ;;

  *)
    echo "Usage: $0 {build|up|down|restart|status|logs [service]|setup-accounting}"
    exit 1
    ;;
esac
