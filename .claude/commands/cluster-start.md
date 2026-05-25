# Start Cluster

Build the SLURM image and deploy all pods via `podman play kube`. Waits for the controller to be ready, then shows cluster status.

```bash
cd /home/nikhil/Documents/HPC && ./build.sh up
```

If the image is already built and you just want to redeploy without rebuilding:

```bash
podman play kube /home/nikhil/Documents/HPC/slurm-cluster.yaml
```

After first launch, run one-time accounting setup:

```bash
cd /home/nikhil/Documents/HPC && ./build.sh setup-accounting
```

Exec into the controller to run SLURM commands:

```bash
podman exec -it slurmctld bash
```
