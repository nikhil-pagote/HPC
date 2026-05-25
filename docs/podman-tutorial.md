# Podman Tutorial for the SLURM Learning Lab

This tutorial covers every Podman concept and command used in this project — from first principles through the full cluster lifecycle. All examples are grounded in the actual `slurm-cluster.yaml`, `Dockerfile.slurm`, and `build.sh` in this repository.

---

## Table of Contents

1. [What is Podman and Why We Use It](#1-what-is-podman-and-why-we-use-it)
2. [Installation on Pop!\_OS / Ubuntu](#2-installation-on-pop_os--ubuntu)
3. [Core Podman Concepts](#3-core-podman-concepts)
4. [Building the SLURM Image](#4-building-the-slurm-image)
5. [podman play kube — Deploying with Kubernetes YAML](#5-podman-play-kube--deploying-with-kubernetes-yaml)
6. [Managing the Cluster with build.sh](#6-managing-the-cluster-with-buildsh)
7. [Essential Podman Commands for This Project](#7-essential-podman-commands-for-this-project)
8. [Networking Deep Dive — How Inter-Pod DNS Works](#8-networking-deep-dive--how-inter-pod-dns-works)
9. [Volume Persistence and the Full Reset Workflow](#9-volume-persistence-and-the-full-reset-workflow)
10. [Troubleshooting Podman Issues](#10-troubleshooting-podman-issues)

---

## 1. What is Podman and Why We Use It

### Daemonless by Design

Docker requires a long-running background daemon (`dockerd`) that runs as root and manages every container on your behalf. Podman eliminates that daemon entirely. When you run `podman run`, Podman forks the container process directly from your shell — no intermediary, no privileged background service.

```mermaid
graph TD
  subgraph Docker["Docker Model"]
    CLI1[docker CLI] --> D["dockerd daemon\nruns as root\n(always running)"]
    D --> C1[container process]
    D --> C2[container process]
  end
  subgraph Podman["Podman Model"]
    CLI2[podman CLI] --> C3["container process\ndirect fork"]
    CLI2 --> C4["container process\ndirect fork"]
  end
```

### Rootless Containers

Podman can run containers entirely as your normal user account — no `sudo`, no membership in a `docker` group, no root privileges at any point. This matters for HPC for several reasons:

- **Security**: A container escape cannot compromise the host as root. The process inside the container maps to your UID on the host.
- **Multi-user safety**: On shared systems, users cannot interfere with each other's containers.
- **No privileged daemon**: On many HPC clusters, users cannot install or run root daemons. Podman works without any system-level service.
- **Auditability**: All container activity appears in the OS process table under your own UID.

In this project, every `podman` command runs as your normal user. The cluster — five pods, five volumes, a virtual network — all live entirely within your user session.

### Drop-in Docker Replacement

Podman is OCI-compliant and accepts the same CLI flags as Docker. Most `docker` commands translate directly:

| Docker | Podman |
|--------|--------|
| `docker build` | `podman build` |
| `docker run` | `podman run` |
| `docker exec` | `podman exec` |
| `docker logs` | `podman logs` |
| `docker ps` | `podman ps` |
| `docker-compose up` | `podman-compose up` OR `podman play kube` |

### Podman vs podman-compose vs podman play kube

This project uses `podman play kube`, not `podman-compose`. Understanding why matters:

| Tool | Format | Use case |
|------|--------|----------|
| `podman run` | CLI flags | Single container, one-off |
| `podman-compose` | `docker-compose.yml` | Multi-container, simple networking |
| `podman play kube` | Kubernetes YAML | Multi-pod, proper DNS hostnames, PVC support |

`podman play kube` is the right choice here because each SLURM component (controller, compute nodes, accounting daemon) needs its own stable DNS hostname. With `podman-compose`, containers share a pod and a single hostname. With `podman play kube`, each Pod gets its own hostname — `slurmctld`, `node01`, `node02`, `slurmdbd`, `mariadb` — and every pod can resolve every other pod by name. This mirrors exactly how real HPC clusters use DNS.

---

## 2. Installation on Pop!_OS / Ubuntu

### Install Podman

```bash
sudo apt update
sudo apt install -y podman
```

### Verify Version (must be 4.0+)

```bash
podman --version
# podman version 4.x.x
```

Versions before 4.0 lack the `netavark` network stack required for inter-pod DNS in this project.

### Check the Network Backend

```bash
podman info | grep networkBackend
# networkBackend: netavark
```

If you see `cni` instead of `netavark`, the inter-pod DNS will not work. Install the required packages:

```bash
sudo apt install -y netavark aardvark-dns
```

Then reset the network configuration:

```bash
podman system reset   # warning: removes all containers, images, volumes
```

After reset, `podman info | grep networkBackend` should return `netavark`.

### Why netavark + aardvark-dns is Required

Every pod in `slurm-cluster.yaml` resolves every other pod by hostname:

- `slurmctld` connects to `slurmdbd` on port 6819
- `slurmdbd` connects to `mariadb` on port 3306
- `node01` and `node02` connect to `slurmctld` on port 6817
- `docker-entrypoint.sh` waits on `mysql -h mariadb ...`

All of these hostname lookups are answered by `aardvark-dns`, which `netavark` automatically spawns when you deploy pods. Without it, every cross-pod connection fails with "Name or service not known."

### Verify cgroups v2 (Required for Resource Isolation)

```bash
stat -fc %T /sys/fs/cgroup/
# cgroup2fs
```

If this returns `tmpfs`, cgroups v1 is active. Enable cgroups v2 by adding `systemd.unified_cgroup_hierarchy=1` to your kernel boot parameters.

---

## 3. Core Podman Concepts

The five building blocks of the container model, explained through this project:

```mermaid
graph LR
  DF["Dockerfile.slurm\n(build instructions)"] -->|"podman build -t slurm-lab:latest"| IMG["slurm-lab:latest\n(image — immutable snapshot)"]
  MARIA["docker.io/library/mariadb:10.11\n(pulled from registry)"] -->|"podman play kube"| PM[Pod: mariadb]
  IMG -->|"podman play kube"| P1[Pod: slurmctld]
  IMG -->|"podman play kube"| P2[Pod: node01]
  IMG -->|"podman play kube"| P3[Pod: node02]
  IMG -->|"podman play kube"| P4[Pod: slurmdbd]
  IMG -->|"podman play kube"| P5["Pod: munge-init\n(runs once, exits)"]
  PVC[("Podman Volumes\nmariadb-data\nmunge-key\nslurm-logs\nshared-jobs\nslurmctld-state")] --> P1
  PVC --> P2
  PVC --> P3
  PVC --> P4
  PVC --> PM
  NET["podman network\n(netavark + aardvark-dns)"] --> P1
  NET --> P2
  NET --> P3
  NET --> P4
  NET --> PM
```

### Images

An image is an immutable, layered filesystem snapshot. It contains the OS, installed packages, compiled binaries, and configuration files baked in at build time.

In this project there is one custom image — `slurm-lab:latest` — used by five containers: `munge-init`, `slurmdbd`, `slurmctld`, `node01`, and `node02`. The `mariadb` container uses the official `docker.io/library/mariadb:10.11` image pulled from Docker Hub.

`slurm-lab:latest` includes:
- RockyLinux 9 base OS
- SLURM 24.05.4 compiled from source
- Python 3 with numpy, scipy, scikit-learn, torch (CPU)
- All SLURM config files baked in (`slurm.conf`, `slurmdbd.conf`, `cgroup.conf`, `gres.conf`)
- The entrypoint script at `/usr/local/bin/docker-entrypoint.sh`

### Containers

A container is a running instance of an image. Multiple containers can run from the same image simultaneously — `slurmctld`, `slurmdbd`, `node01`, and `node02` all start from `slurm-lab:latest` but serve completely different roles, determined by the argument passed to `docker-entrypoint.sh`.

### Pods

A Podman Pod is a group of one or more containers that share a network namespace, IPC namespace, and hostname. In this project, each Pod contains exactly one container. The Pod's `hostname:` field (set in `slurm-cluster.yaml`) is what other pods use to reach it by DNS name.

### Volumes

Volumes are named, persistent storage directories managed by Podman. Unlike container filesystems (which are destroyed when a container is removed), volumes survive pod teardown. This is why job output, the munge key, database data, and controller state all persist across `./build.sh restart`.

This project uses five named volumes, all defined as PersistentVolumeClaims in `slurm-cluster.yaml`:

| Volume | Size | Purpose |
|--------|------|---------|
| `mariadb-data` | 5 Gi | MariaDB database files |
| `munge-key` | 1 Mi | Shared munge authentication key |
| `slurm-logs` | 1 Gi | Daemon logs for all SLURM services |
| `shared-jobs` | 10 Gi | Job scripts and output at `/data/slurm-jobs/` |
| `slurmctld-state` | 1 Gi | Controller state (job queue, node registry) |

### Networks

Every pod deployed by `podman play kube` automatically joins the default `podman` network. The `netavark` driver creates this virtual network and `aardvark-dns` provides DNS for all pod hostnames within it. Containers on this network can reach each other by hostname without any manual configuration.

---

## 4. Building the SLURM Image

### The Single Image for Five Roles

`slurm-lab:latest` is a single image that serves five distinct roles. The role is determined by the argument passed to `ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]`:

- `docker-entrypoint.sh slurmctld` — starts the SLURM controller
- `docker-entrypoint.sh slurmd` — starts a compute node daemon
- `docker-entrypoint.sh slurmdbd` — starts the accounting daemon
- (munge-init uses a custom inline command, bypassing the entrypoint)

### Build Command

```bash
podman build -t slurm-lab:latest -f Dockerfile.slurm .
```

- `-t slurm-lab:latest` — tags the resulting image with this name
- `-f Dockerfile.slurm` — specifies which Dockerfile to use
- `.` — build context (all files in current directory, including `config/` and `scripts/`)

### Dockerfile Stages

```mermaid
flowchart TD
  BASE["FROM rockylinux:9\nARG SLURM_VERSION=24.05.4"] --> DEPS["dnf install\nepel-release, Development Tools\nmunge munge-libs munge-devel\nmariadb-devel, python3, python3-pip\npam-devel, readline-devel, openssl-devel\nhwloc, lua, json-c, http-parser\nlibyaml, curl, wget, tar, bzip2\nsudo, hostname, iproute, net-tools, dbus-devel"]
  DEPS --> USER["groupadd slurm (GID 1001)\nuseradd slurm (UID 1001)"]
  USER --> COMPILE["Download slurm-24.05.4.tar.bz2 from schedmd.com\n./configure --prefix=/usr --sysconfdir=/etc/slurm\n  --with-mysql_config --with-munge\nmake -j\$(nproc)\nmake install\nrm -rf /tmp/slurm-*"]
  COMPILE --> DIRS["mkdir -p\n/etc/slurm /var/spool/slurmctld /var/spool/slurmd\n/var/log/slurm /var/run/slurm /data/slurm-jobs\nchown -R slurm:slurm ..."]
  DIRS --> PYLIBS["pip3 install --break-system-packages\nnumpy scipy scikit-learn\ntorch (CPU-only, from pytorch.org/whl/cpu)"]
  PYLIBS --> COPY["COPY config/slurm.conf /etc/slurm/slurm.conf\nCOPY config/slurmdbd.conf /etc/slurm/slurmdbd.conf\nCOPY config/cgroup.conf /etc/slurm/cgroup.conf\nCOPY config/gres.conf /etc/slurm/gres.conf\nCOPY scripts/docker-entrypoint.sh /usr/local/bin/\nchmod +x docker-entrypoint.sh"]
  COPY --> ENTRY["ENTRYPOINT [\"/usr/local/bin/docker-entrypoint.sh\"]"]
```

### Why the Build Takes 10–20 Minutes

The compile stage downloads SLURM 24.05.4 source from `download.schedmd.com` and runs `make -j$(nproc)` — a full C compilation of the SLURM codebase. On a machine with 8 cores this takes roughly 10 minutes. The PyTorch CPU install also downloads several hundred megabytes. Subsequent builds reuse Docker layer cache for unchanged layers, so only modified layers rebuild.

### Image Inspection

```bash
podman images                          # list all local images with size and age
podman inspect slurm-lab:latest        # full metadata as JSON (layers, env, entrypoint)
podman history slurm-lab:latest        # show each layer and the command that created it
```

---

## 5. podman play kube — Deploying with Kubernetes YAML

### How It Works

`podman play kube slurm-cluster.yaml` reads the YAML file, which contains multiple Kubernetes resource documents separated by `---`, and creates Podman objects for each:

- `PersistentVolumeClaim` documents become named Podman volumes
- `Pod` documents become Podman pods with their containers

```bash
podman play kube slurm-cluster.yaml    # deploy everything
podman play kube slurm-cluster.yaml --down   # tear down (volumes preserved)
```

### YAML Structure to Podman Objects

```mermaid
graph TD
  YAML["slurm-cluster.yaml\n(7 documents separated by ---)"] --> PVC1["PVC: mariadb-data\n5 Gi → ReadWriteOnce"]
  YAML --> PVC2["PVC: munge-key\n1 Mi → ReadWriteMany"]
  YAML --> PVC3["PVC: slurm-logs\n1 Gi → ReadWriteMany"]
  YAML --> PVC4["PVC: shared-jobs\n10 Gi → ReadWriteMany"]
  YAML --> PVC5["PVC: slurmctld-state\n1 Gi → ReadWriteOnce"]
  YAML --> POD1["Pod: munge-init\nimage: slurm-lab:latest\nrestartPolicy: Never\n(runs once, exits)"]
  YAML --> POD2["Pod: mariadb\nimage: mariadb:10.11\nport 3306"]
  YAML --> POD3["Pod: slurmdbd\nimage: slurm-lab:latest\nport 6819"]
  YAML --> POD4["Pod: slurmctld\nimage: slurm-lab:latest\nport 6817"]
  YAML --> POD5["Pod: node01\nimage: slurm-lab:latest\nport 6818"]
  YAML --> POD6["Pod: node02\nimage: slurm-lab:latest\nport 6818"]

  PVC1 --> POD2
  PVC2 --> POD1
  PVC2 --> POD3
  PVC2 --> POD4
  PVC2 --> POD5
  PVC2 --> POD6
  PVC3 --> POD3
  PVC3 --> POD4
  PVC3 --> POD5
  PVC3 --> POD6
  PVC4 --> POD4
  PVC4 --> POD5
  PVC4 --> POD6
  PVC5 --> POD4
```

### The Five PersistentVolumeClaims

These appear at the top of `slurm-cluster.yaml` and are created first:

```yaml
# mariadb-data: 5Gi, ReadWriteOnce — MariaDB's data directory
# munge-key:    1Mi, ReadWriteMany — auth key shared by all SLURM pods
# slurm-logs:   1Gi, ReadWriteMany — daemon logs
# shared-jobs:  10Gi, ReadWriteMany — job scripts + output at /data/slurm-jobs/
# slurmctld-state: 1Gi, ReadWriteOnce — controller job queue state
```

`ReadWriteMany` volumes (munge-key, slurm-logs, shared-jobs) are mounted by multiple pods simultaneously. `ReadWriteOnce` volumes (mariadb-data, slurmctld-state) are exclusive to a single pod.

### Pod Spec Key Fields

Each Pod document in `slurm-cluster.yaml` uses these critical fields:

**`hostname:`** — sets the DNS name for the pod. `hostname: slurmctld` means any container on the same Podman network can reach this pod at `slurmctld`. This is how `node01` finds the controller.

**`restartPolicy: Never`** — used only by `munge-init`. This one-shot pod generates the munge key and exits. Podman will not restart it. All other pods use the default `restartPolicy: Always`.

**`command:` and `args:`** — override or supplement the image's `ENTRYPOINT`. The `slurmdbd`, `slurmctld`, `node01`, and `node02` pods pass the daemon name as the command argument: `["/usr/local/bin/docker-entrypoint.sh", "slurmctld"]`.

**`volumeMounts:`** — maps a volume into the container at a specific path. The `munge-key` volume is mounted at `/etc/munge` in every SLURM pod so they all share the same authentication key.

### Difference from podman-compose

With `podman-compose`, all containers share a single pod and a single hostname — you cannot give `node01` the hostname `node01` and `slurmctld` the hostname `slurmctld` independently. With `podman play kube`, each Pod is a separate network entity with its own hostname registered in aardvark-dns. This is essential for SLURM, which uses hostnames to identify every cluster component.

---

## 6. Managing the Cluster with build.sh

`build.sh` is a thin wrapper around Podman commands. Every subcommand translates directly to Podman operations:

| Command | What it does | Underlying Podman command(s) |
|---------|-------------|------------------------------|
| `./build.sh build` | Build image only | `podman build -t slurm-lab:latest -f Dockerfile.slurm .` |
| `./build.sh up` | Build image + deploy all pods | `podman build ...` then `podman play kube slurm-cluster.yaml` |
| `./build.sh down` | Tear down all pods (volumes preserved) | `podman play kube slurm-cluster.yaml --down` |
| `./build.sh restart` | down then up | both, sequentially |
| `./build.sh status` | Pod list + sinfo + squeue | `podman pod ps` + `podman exec slurmctld sinfo` + `podman exec slurmctld squeue` |
| `./build.sh logs <pod>` | Follow a pod's logs | `podman logs -f <pod>` |
| `./build.sh setup-accounting` | One-time sacctmgr setup | `podman exec slurmctld sacctmgr -i add cluster locallab` + account + user |

### What `./build.sh up` Does Step by Step

1. Runs `podman build` — rebuilds `slurm-lab:latest` (uses layer cache where possible)
2. Runs `podman play kube slurm-cluster.yaml` — creates volumes if they don't exist, then starts all pods
3. Waits 15 seconds for daemons to initialize
4. Runs `podman exec slurmctld sinfo` to verify the cluster is up

### The Setup-Accounting Step

After the very first `./build.sh up`, run this once:

```bash
./build.sh setup-accounting
```

This executes three `sacctmgr` commands inside the controller:

```bash
podman exec slurmctld sacctmgr -i add cluster locallab
podman exec slurmctld sacctmgr -i add account default Description="Default Account" Organization="Lab"
podman exec slurmctld sacctmgr -i add user $USER DefaultAccount=default
```

Because accounting data lives in MariaDB (persisted in the `mariadb-data` volume), you only need to do this once. It survives restarts.

---

## 7. Essential Podman Commands for This Project

### Inspecting Pods and Containers

```bash
podman pod ps                          # list all pods and their status
podman ps --all                        # list all containers (including stopped ones)
podman ps --filter name=slurmctld      # filter by name
podman inspect slurmctld               # full container metadata as JSON
podman top slurmctld                   # running processes inside the container
```

### Executing Commands Inside Containers

All SLURM commands must run inside the controller pod — the compute nodes and accounting daemon do not have direct user access:

```bash
podman exec -it slurmctld bash         # interactive shell in the controller
podman exec slurmctld sinfo            # cluster status
podman exec slurmctld squeue           # job queue
podman exec slurmctld sbatch /data/slurm-jobs/job.sh   # submit a job
podman exec slurmctld scontrol show job 5               # job details
podman exec slurmctld sacct -j 5 --format=JobID,Elapsed,MaxRSS,State
```

### Logs

```bash
podman logs slurmctld                  # all logs since container start
podman logs slurmctld --tail 50        # last 50 lines
podman logs -f slurmctld              # follow (live tail)
podman logs node01 --tail 20
podman logs slurmdbd --tail 30        # check accounting daemon startup
podman logs munge-init                # verify munge key was generated
```

### Volumes

```bash
podman volume ls                       # list all named volumes
podman volume inspect shared-jobs      # full metadata including host mountpoint path
podman volume inspect munge-key        # check where the key lives on disk
podman volume rm munge-key             # delete a volume (permanent data loss)
```

To find exactly where a volume's data lives on your host:

```bash
podman volume inspect shared-jobs --format '{{.Mountpoint}}'
# e.g. /home/nikhil/.local/share/containers/storage/volumes/shared-jobs/_data
```

### Copying Files into the Shared Volume

The `shared-jobs` volume is mounted at `/data/slurm-jobs/` in `slurmctld`, `node01`, and `node02`. Copy job scripts in via the controller:

```bash
podman cp jobs/sklearn_train.py slurmctld:/data/slurm-jobs/
podman cp jobs/sklearn_sweep.sh slurmctld:/data/slurm-jobs/
podman cp jobs/torch_distributed.py slurmctld:/data/slurm-jobs/
podman cp jobs/torch_distributed.sh slurmctld:/data/slurm-jobs/
podman cp jobs/batch_inference.py slurmctld:/data/slurm-jobs/
podman cp jobs/batch_inference.sh slurmctld:/data/slurm-jobs/
```

Because `shared-jobs` is a `ReadWriteMany` volume, files copied via `slurmctld` are immediately visible to `node01` and `node02` — no sync needed.

### Image Management

```bash
podman images                          # list all local images with sizes
podman rmi slurm-lab:latest            # remove the image (forces a full rebuild next time)
podman image prune                     # remove dangling (untagged) images
podman system prune                    # remove all stopped containers, dangling images, unused networks
```

### Network Inspection

```bash
podman network ls                      # list all networks
podman network inspect podman          # inspect the default network (shows DNS config, subnets)
```

---

## 8. Networking Deep Dive — How Inter-Pod DNS Works

### The Full Picture

Every pod deployed by `podman play kube` automatically connects to Podman's default `podman` network. Two components make hostname resolution work:

**netavark** — the network driver. It creates and manages the virtual network interface, routes packets between pods, and interfaces with the kernel's network stack. It replaced the older `CNI` driver in Podman 4.0.

**aardvark-dns** — a lightweight DNS server that netavark automatically spawns. When a pod starts, aardvark-dns registers its hostname and IP. Any container on the same network can query aardvark-dns to resolve other pods by name.

### How Hostnames Get Registered

In `slurm-cluster.yaml`, every Pod has an explicit `hostname:` field:

```yaml
spec:
  hostname: slurmctld   # this name is registered in aardvark-dns
```

When `podman play kube` creates the `slurmctld` pod, aardvark-dns adds a record mapping `slurmctld` to the pod's IP on the `podman` network. The same happens for `mariadb`, `slurmdbd`, `node01`, and `node02`.

### DNS Resolution in Action

```mermaid
sequenceDiagram
    participant slurmd as slurmd (node01)
    participant DNS as aardvark-dns
    participant CTL as slurmctld pod
    participant DBO as slurmdbd pod
    participant DB as mariadb pod

    Note over slurmd: Container starts, reads /etc/slurm/slurm.conf
    slurmd ->> DNS: resolve "slurmctld"
    DNS -->> slurmd: 10.88.0.x (slurmctld pod IP)
    slurmd ->> CTL: TCP connect port 6817 (slurm control)
    CTL -->> slurmd: slurmd registered

    Note over DBO: docker-entrypoint.sh slurmdbd waits for DB
    DBO ->> DNS: resolve "mariadb"
    DNS -->> DBO: 10.88.0.y (mariadb pod IP)
    DBO ->> DB: TCP connect port 3306
    DB -->> DBO: MySQL connection established
    DBO ->> DBO: exec slurmdbd -Dvvv
```

### Why This Matters for SLURM Config

The SLURM configuration files baked into the image use plain hostnames, not IP addresses:

```conf
# slurm.conf
SlurmctldHost=slurmctld
AccountingStorageHost=slurmdbd

# slurmdbd.conf
StorageHost=mariadb
```

And `docker-entrypoint.sh` uses hostname-based health checks:

```bash
# Wait for MariaDB before starting slurmdbd
while ! mysql -h mariadb -u slurm -pslurmdbpass -e "SELECT 1" &>/dev/null; do
    sleep 2
done
```

None of this works without aardvark-dns. IP addresses would change on every restart; hostnames are stable.

### Verify DNS is Working

```bash
# Test that node01 can resolve and reach slurmctld
podman exec node01 ping -c 1 slurmctld

# Test that slurmdbd can reach mariadb
podman exec slurmdbd mysql -h mariadb -u slurm -pslurmdbpass -e "SHOW DATABASES;"

# Confirm the network backend
podman info | grep networkBackend
# networkBackend: netavark

# Inspect DNS configuration in the network
podman network inspect podman | grep -i dns
```

---

## 9. Volume Persistence and the Full Reset Workflow

### What Survives a Restart

`podman play kube slurm-cluster.yaml --down` stops all pods and removes their container filesystems. It does **not** touch volumes. This means:

| Data | Stored in | Survives `--down`? |
|------|----------|-------------------|
| Job scripts and output | `shared-jobs` volume | Yes |
| Munge authentication key | `munge-key` volume | Yes |
| SLURM job queue and state | `slurmctld-state` volume | Yes |
| Accounting data (jobs, users) | `mariadb-data` volume | Yes |
| Daemon logs | `slurm-logs` volume | Yes |
| Config files (slurm.conf etc.) | Baked into image | Lost on `podman rmi` |

`./build.sh restart` = down + up. All five volumes are preserved. The cluster comes back up with the same job history, same munge key, same accounting records.

### The Full Reset Workflow

```mermaid
flowchart TD
    UP["./build.sh up\n(build image + deploy pods)"] --> PODS["All 6 pods running\nmunge-init, mariadb, slurmdbd\nslurmctld, node01, node02"]
    PODS --> WORK["Submit jobs\nView output in /data/slurm-jobs/\nRun sacct, sinfo, squeue"]
    WORK --> DOWN["./build.sh down\n(podman play kube --down)"]
    DOWN --> VOL{"What to do\nwith volumes?"}
    VOL -->|"Do nothing\n(volumes preserved)"| RST["./build.sh up\nCluster restarts with\nexisting data intact"]
    RST --> WORK
    VOL -->|"Full reset\n(manual volume removal)"| WIPE["podman volume rm \\\n  mariadb-data munge-key \\\n  slurm-logs shared-jobs \\\n  slurmctld-state"]
    WIPE --> FRESH["./build.sh up\n(fresh cluster, no data)"]
    FRESH --> ACCT["./build.sh setup-accounting\n(required after full reset)"]
    ACCT --> WORK
```

### Performing a Full Reset

```bash
# 1. Tear down pods
./build.sh down

# 2. Remove all volumes (permanent — all job output, DB data, munge key deleted)
podman volume rm mariadb-data munge-key slurm-logs shared-jobs slurmctld-state

# 3. Optionally remove the image to force a full rebuild
podman rmi slurm-lab:latest

# 4. Bring the cluster back up
./build.sh up

# 5. Re-run the one-time accounting setup
./build.sh setup-accounting
```

### Selective Volume Reset

You can delete individual volumes without wiping everything:

```bash
# Reset only the munge key (forces munge-init to generate a new one)
./build.sh down
podman volume rm munge-key
./build.sh up

# Reset only job output (keep accounting data and munge key)
./build.sh down
podman volume rm shared-jobs
./build.sh up
```

---

## 10. Troubleshooting Podman Issues

### Pod Won't Start

```bash
podman pod ps                          # check status of all pods
podman ps --all                        # check container status (look for Exited)
podman logs <podname> --tail 30        # read startup errors
podman inspect <podname>               # verify image, mounts, environment
```

Common causes:
- **Image not built**: run `./build.sh build` first
- **Port already in use**: another process has port 6817/6818/6819/3306
- **Volume mount failure**: check `podman volume ls` — volume may need to be created

### munge-init Didn't Generate the Key

`munge-init` runs once with `restartPolicy: Never`. If it failed, it will not retry.

```bash
# Check what munge-init did
podman logs munge-init

# Verify the key exists in the volume
podman volume inspect munge-key
ls $(podman volume inspect munge-key --format '{{.Mountpoint}}')
# Should show: munge.key

# If the key is missing, remove the volume and restart
./build.sh down
podman volume rm munge-key
./build.sh up
```

If munge authentication fails between pods:

```bash
# Test munge auth: sign on slurmctld, verify on node01
podman exec slurmctld munge -n | podman exec -i node01 unmunge
```

### DNS Not Resolving Between Pods

```bash
# Confirm netavark is the backend
podman info | grep networkBackend
# must be: netavark

# Check aardvark-dns is configured
podman network inspect podman | grep -i dns

# Test resolution from a compute node
podman exec node01 ping -c 1 slurmctld
podman exec node01 ping -c 1 mariadb

# Check the full network config
podman network inspect podman
```

If `networkBackend` shows `cni`, install `netavark` and `aardvark-dns` then run `podman system reset` (this wipes all containers and volumes — backup any data first).

### Image Build Fails

```bash
# Force a completely clean rebuild (ignores all cache)
podman build -t slurm-lab:latest -f Dockerfile.slurm . --no-cache

# Clean up dangling images and stopped containers before retrying
podman system prune

# Check disk space — SLURM compile + PyTorch needs ~5 GB free
df -h ~/.local/share/containers/
```

Common build failures:
- **Network error downloading SLURM tarball**: retry; `schedmd.com` is occasionally slow
- **PyTorch download timeout**: the CPU-only wheel is ~700 MB; increase timeout or retry
- **Out of disk space**: run `podman system prune` and `podman image prune`

### Port Conflicts

If you see "address already in use" errors:

```bash
# Check if old pods are still running
podman pod ps

# Check what's using a port on the host
ss -tlnp | grep 6817

# Clean teardown before restarting
./build.sh down
./build.sh up
```

### slurmdbd Not Connecting to MariaDB

The `docker-entrypoint.sh` for `slurmdbd` waits for MariaDB in a loop. If it never connects:

```bash
# Check MariaDB started correctly
podman logs mariadb --tail 30

# Test the connection manually
podman exec mariadb mysql -u slurm -pslurmdbpass -e "SHOW DATABASES;"

# Check slurmdbd logs
podman logs slurmdbd --tail 30

# Verify the munge-key volume is mounted in slurmdbd (munge must start first)
podman inspect slurmdbd | grep -A5 munge
```

### Nodes Stuck in DOWN After Restart

After a clean restart, compute nodes sometimes re-register slowly:

```bash
podman exec slurmctld sinfo            # check node states

# Force nodes back to IDLE
podman exec slurmctld scontrol update NodeName=node01 State=IDLE Reason=""
podman exec slurmctld scontrol update NodeName=node02 State=IDLE Reason=""
```

### General Diagnostic Sequence

When something isn't working, check in this order:

```bash
# 1. Are all pods running?
podman pod ps

# 2. What are the logs saying?
podman logs munge-init
podman logs mariadb --tail 20
podman logs slurmdbd --tail 20
podman logs slurmctld --tail 20
podman logs node01 --tail 20

# 3. Is the cluster reachable?
podman exec slurmctld sinfo

# 4. Are volumes mounted correctly?
podman inspect slurmctld | grep -A 20 Mounts

# 5. Is DNS working?
podman exec node01 ping -c 1 slurmctld
```
