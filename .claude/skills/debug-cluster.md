---
name: debug-cluster
description: Diagnose SLURM cluster issues — checks pod health, daemon logs, munge auth, MariaDB connectivity, and node/job state. Use when nodes are DOWN, jobs are stuck PENDING, or a daemon won't start.
---

Run the following diagnostic sequence and report findings with root cause + fix:

1. Check all pod states: `podman pod ps` and `podman ps --all`
2. Tail controller log: `podman logs slurmctld --tail 40`
3. Tail compute node logs: `podman logs node01 --tail 20` and `podman logs node02 --tail 20`
4. Tail accounting log: `podman logs slurmdbd --tail 20`
5. Test munge auth between controller and node01: `podman exec slurmctld munge -n | podman exec -i node01 unmunge`
6. Test MariaDB connectivity: `podman exec mariadb mysql -u slurm -pslurmdbpass -e "SHOW DATABASES;"`
7. Check node states: `podman exec slurmctld sinfo -N -l`
8. If a job ID is given, check: `podman exec slurmctld scontrol show job <jobid> | grep -E 'Reason|State|NodeList'`

For each issue found, explain what the error means in plain language, then provide the exact fix command.

Common fixes:
- Node DOWN → `podman exec slurmctld scontrol update NodeName=<node> State=IDLE Reason=""`
- Full reset → `cd /home/nikhil/Documents/HPC && ./build.sh down && ./build.sh up`
