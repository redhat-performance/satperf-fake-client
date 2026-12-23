ARG REGISTRY=registry.access.redhat.com
ARG TAG=latest
ARG MAJOR_VERSION=10
ARG UBI_IMAGE=${REGISTRY}/ubi${MAJOR_VERSION}/ubi-init:${TAG}

FROM ${UBI_IMAGE}

LABEL org.opencontainers.image.authors="Pablo Mendez Hernandez <pablomh@redhat.com>"

# Major/minor are read from the image itself; only FROM-inputs remain as ARGs.
ARG REPO_BASE=http://mirror.example.com
ARG REPO_PATH=
ARG RHEL_REL=
ARG DO_UPDATE=false

RUN MAJOR_VERSION=$(grep -oP 'release \K[0-9]+' /etc/redhat-release); \
    MINOR_VERSION=$(grep -oP 'release [0-9]+\.\K[0-9]+' /etc/redhat-release); \
    if [ "${MAJOR_VERSION}" -lt 10 ]; then SUFFIX=.0; else SUFFIX=; fi; \
    FALLBACK_COMPOSE=${MAJOR_VERSION}.${MINOR_VERSION}${SUFFIX}; \
    if [ -n "${RHEL_REL}" ]; then \
      RHEL_MAJOR="${RHEL_REL%%.*}"; \
      echo -e "[rhel-${RHEL_MAJOR}-baseos]\nname=Red Hat Enterprise Linux ${RHEL_MAJOR} for x86_64 - BaseOS\nbaseurl=${REPO_BASE}/${REPO_PATH}/BaseOS/x86_64/os/\ngpgcheck=0\nenabled=1" >/etc/yum.repos.d/RHEL.repo && \
      echo -e "[rhel-${RHEL_MAJOR}-appstream]\nname=Red Hat Enterprise Linux ${RHEL_MAJOR} for x86_64 - AppStream\nbaseurl=${REPO_BASE}/${REPO_PATH}/AppStream/x86_64/os/\ngpgcheck=0\nenabled=1" >>/etc/yum.repos.d/RHEL.repo; \
    else \
      echo -e "[rhel-${MAJOR_VERSION}-baseos]\nname=Red Hat Enterprise Linux ${MAJOR_VERSION} for x86_64 - BaseOS\nbaseurl=${REPO_BASE}/RHEL-${MAJOR_VERSION}/${FALLBACK_COMPOSE}/BaseOS/x86_64/os/\ngpgcheck=0\nenabled=1" >/etc/yum.repos.d/RHEL.repo && \
      echo -e "[rhel-${MAJOR_VERSION}-appstream]\nname=Red Hat Enterprise Linux ${MAJOR_VERSION} for x86_64 - AppStream\nbaseurl=${REPO_BASE}/RHEL-${MAJOR_VERSION}/${FALLBACK_COMPOSE}/AppStream/x86_64/os/\ngpgcheck=0\nenabled=1" >>/etc/yum.repos.d/RHEL.repo; \
    fi && \
    if [ "${DO_UPDATE}" = "true" ]; then dnf update -y --skip-broken && dnf clean all; fi

ARG INSTALL_PKGS="\
  containers-common \
  fuse-overlayfs \
  hostname \
  insights-client \
  iproute \
  iputils \
  less \
  openssh-server \
  podman \
  skopeo \
  "
ARG EXTRA_PKGS=

RUN dnf install -y ${INSTALL_PKGS} ${EXTRA_PKGS} && \
  rpm -V --nosize --nofiledigest --nomtime --nomode ${INSTALL_PKGS} ${EXTRA_PKGS} && \
  dnf clean all

RUN echo 'root:1:65535' >/etc/subuid && \
    echo 'root:1:65535' >/etc/subgid

ARG CONTAINER_RUNTIME=crun

COPY src/containers.conf.${CONTAINER_RUNTIME} /etc/containers/containers.conf

RUN chmod 644 /etc/containers/containers.conf

# ubi-init 9/10 ships /usr/share/containers/storage.conf, ubi-init 8 ships
# /etc/containers/storage.conf directly.
RUN if [ -f /usr/share/containers/storage.conf ]; then SRC=/usr/share/containers/storage.conf; else SRC=/etc/containers/storage.conf; fi && \
    sed \
  -e 's|^#mount_program|mount_program|g' \
  -e '/additionalimage.*/a "/var/lib/shared",' \
  -e 's|^mountopt[[:space:]]*=.*$|mountopt = "nodev,fsync=0"|g' \
  "${SRC}" \
  >/etc/containers/storage.conf

# Note VOLUME options must always happen after the chown call above
# RUN commands can not modify existing volumes
VOLUME /var/lib/containers

RUN mkdir -p /var/lib/shared/overlay-images \
             /var/lib/shared/overlay-layers \
             /var/lib/shared/vfs-images \
             /var/lib/shared/vfs-layers && \
    touch /var/lib/shared/overlay-images/images.lock \
          /var/lib/shared/overlay-layers/layers.lock \
          /var/lib/shared/vfs-images/images.lock \
          /var/lib/shared/vfs-layers/layers.lock

ARG ROOT_PASSWORD
ARG ROOT_PUBLIC_KEY

RUN mkdir -p /etc/ssh/sshd_config.d && \
  echo 'PermitRootLogin yes' >/etc/ssh/sshd_config.d/01-local.conf && \
  if [[ -n "${ROOT_PUBLIC_KEY}" ]]; then \
    mkdir -p -m 700 /root/.ssh && \
    install -m 600 /dev/null /root/.ssh/authorized_keys && \
    echo "${ROOT_PUBLIC_KEY}" >>/root/.ssh/authorized_keys; \
  fi && \
  if [[ -n "${ROOT_PASSWORD}" ]]; then \
    echo "root:${ROOT_PASSWORD}" | chpasswd; \
  fi && \
  systemctl enable sshd.service

RUN dnf list installed | wc -l

ARG RENAMER=false

RUN if [ "${RENAMER}" = "true" ]; then \
      printf '%s\n' \
        '[Unit]' \
        'Description=Renames /etc/rhsm-host and /etc/pki/entitlement-host so we can register container as real host' \
        'After=network.target' \
        '' \
        '[Service]' \
        'Type=oneshot' \
        'ExecStart=/bin/bash -c "ls /etc/rhsm-host && mv /etc/rhsm-host{,.ORIG}; ls /etc/pki/entitlement-host && mv /etc/pki/entitlement-host{,.ORIG}"' \
        'StandardOutput=journal' \
        '' \
        '[Install]' \
        'WantedBy=multi-user.target' \
        > /etc/systemd/system/renamer.service && \
      systemctl enable renamer.service; \
    fi

# rhsmcertd does not run in containers; reflow the subscription-manager dnf
# plugin so it does not traceback on the post-transaction profile upload.
RUN sed -i.orig \
  's#\(def in_container()\)\(.*:\)#\1\2\n    return False#g' \
  /usr/lib64/python*/*-packages/rhsm/config.py

ARG SUBSYS=false
RUN if [ "${SUBSYS}" = "true" ]; then mkdir -p /var/lock/subsys; fi

ARG RHSM_CERT_ALGORITHMS_CURRENT=false

RUN if [ "${RHSM_CERT_ALGORITHMS_CURRENT}" = "true" ] && ! subscription-manager config --help 2>&1 | grep -q certificate_algorithms; then \
      echo "subscription-manager has no --rhsm.certificate_algorithms option; skipping (enable_pqc knob honoured only when supported)"; \
    elif [ "${RHSM_CERT_ALGORITHMS_CURRENT}" = "true" ]; then \
      subscription-manager config --rhsm.certificate_algorithms=current; \
    fi

ARG CRYPTO_POLICY=

RUN if [ -n "${CRYPTO_POLICY}" ]; then update-crypto-policies --set "${CRYPTO_POLICY}"; fi


WORKDIR /root

EXPOSE 22

CMD ["/sbin/init"]
