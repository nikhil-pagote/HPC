FROM rockylinux:9

ARG SLURM_VERSION=24.05.4

RUN dnf -y install epel-release && \
    dnf -y groupinstall "Development Tools" && \
    dnf -y install \
      munge munge-libs munge-devel \
      mariadb-devel \
      python3 python3-pip python3-devel \
      pam-devel readline-devel \
      perl-ExtUtils-MakeMaker \
      openssl openssl-devel \
      hwloc hwloc-devel \
      lua lua-devel \
      json-c json-c-devel \
      http-parser http-parser-devel \
      libyaml libyaml-devel \
      curl wget tar bzip2 \
      sudo hostname iproute net-tools \
      dbus-devel \
    && dnf clean all

RUN groupadd -g 1001 slurm && \
    useradd -m -u 1001 -g slurm slurm

RUN cd /tmp && \
    wget https://download.schedmd.com/slurm/slurm-${SLURM_VERSION}.tar.bz2 && \
    tar xjf slurm-${SLURM_VERSION}.tar.bz2 && \
    cd slurm-${SLURM_VERSION} && \
    ./configure --prefix=/usr --sysconfdir=/etc/slurm \
      --with-mysql_config=/usr/bin/mysql_config \
      --with-munge=/usr && \
    make -j$(nproc) && \
    make install && \
    cd / && rm -rf /tmp/slurm-*

RUN mkdir -p /etc/slurm /var/spool/slurmctld /var/spool/slurmd \
    /var/log/slurm /var/run/slurm /data/slurm-jobs && \
    chown -R slurm:slurm /var/spool/slurmctld /var/spool/slurmd \
    /var/log/slurm /var/run/slurm /data/slurm-jobs

RUN pip3 install --break-system-packages \
    numpy scipy scikit-learn torch --index-url https://download.pytorch.org/whl/cpu

COPY config/slurm.conf /etc/slurm/slurm.conf
COPY config/slurmdbd.conf /etc/slurm/slurmdbd.conf
COPY config/cgroup.conf /etc/slurm/cgroup.conf
COPY config/gres.conf /etc/slurm/gres.conf
COPY scripts/docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
