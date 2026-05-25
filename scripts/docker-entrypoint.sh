#!/bin/bash
set -e

if [ ! -f /etc/munge/munge.key ]; then
    echo "Waiting for munge key..."
    while [ ! -f /etc/munge/munge.key ]; do
        sleep 1
    done
fi

chown -R munge:munge /etc/munge /var/log/munge /var/lib/munge /run/munge
chmod 400 /etc/munge/munge.key

sudo -u munge munged --force

chown -R slurm:slurm /var/spool/slurmctld /var/spool/slurmd /var/log/slurm /var/run/slurm

case "$1" in
    slurmctld)
        echo "Starting SLURM Controller..."
        exec slurmctld -Dvvv
        ;;
    slurmd)
        echo "Starting SLURM Compute Daemon on $(hostname)..."
        exec slurmd -Dvvv
        ;;
    slurmdbd)
        echo "Starting SLURM Database Daemon..."
        echo "Waiting for MariaDB..."
        while ! mysql -h mariadb -u slurm -pslurmdbpass -e "SELECT 1" &>/dev/null; do
            sleep 2
        done
        echo "MariaDB is ready."
        exec slurmdbd -Dvvv
        ;;
    *)
        exec "$@"
        ;;
esac
