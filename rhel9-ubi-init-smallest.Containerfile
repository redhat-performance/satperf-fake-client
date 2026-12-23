ARG REGISTRY=registry.access.redhat.com
ARG TAG=latest

FROM ${REGISTRY}/ubi9/ubi-init:${TAG}

LABEL org.opencontainers.image.authors="Pablo Mendez Hernandez <pablomh@redhat.com>"

ARG REPO_BASE=http://mirror.example.com
ARG REPO_PATH=
ARG RHEL_REL=
ARG DO_UPDATE=false

RUN if [ -n "${RHEL_REL}" ]; then \
      RHEL_MAJOR="${RHEL_REL%%.*}"; \
      echo -e "[rhel-${RHEL_MAJOR}-baseos]\nname=Red Hat Enterprise Linux ${RHEL_MAJOR} for x86_64 - BaseOS\nbaseurl=${REPO_BASE}/${REPO_PATH}/BaseOS/x86_64/os/\ngpgcheck=0\nenabled=1" >/etc/yum.repos.d/RHEL.repo && \
      echo -e "[rhel-${RHEL_MAJOR}-appstream]\nname=Red Hat Enterprise Linux ${RHEL_MAJOR} for x86_64 - AppStream\nbaseurl=${REPO_BASE}/${REPO_PATH}/AppStream/x86_64/os/\ngpgcheck=0\nenabled=1" >>/etc/yum.repos.d/RHEL.repo; \
    else \
      echo -e "[rhel-9-baseos]\nname=Red Hat Enterprise Linux 9 for x86_64 - BaseOS\nbaseurl=${REPO_BASE}/RHEL-9/9.8.0/BaseOS/x86_64/os/\ngpgcheck=0\nenabled=1" >/etc/yum.repos.d/RHEL.repo && \
      echo -e "[rhel-9-appstream]\nname=Red Hat Enterprise Linux 9 for x86_64 - AppStream\nbaseurl=${REPO_BASE}/RHEL-9/9.8.0/AppStream/x86_64/os/\ngpgcheck=0\nenabled=1" >>/etc/yum.repos.d/RHEL.repo; \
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

RUN dnf install -y ${INSTALL_PKGS} && \
  rpm -V --nosize --nofiledigest --nomtime --nomode ${INSTALL_PKGS} && \
  dnf clean all

RUN echo 'root:1:65535' >/etc/subuid && \
    echo 'root:1:65535' >/etc/subgid

ARG CONTAINER_RUNTIME=crun

COPY src/containers.conf.${CONTAINER_RUNTIME} /etc/containers/containers.conf

RUN chmod 644 /etc/containers/containers.conf

# Copy & modify the defaults to provide reference if runtime changes needed.
# Changes here are required for running with fuse-overlay storage inside container.
RUN sed -i.orig \
  -e 's|^#mount_program|mount_program|g' \
  -e '/additionalimage.*/a "/var/lib/shared",' \
  -e 's|^mountopt[[:space:]]*=.*$|mountopt = "nodev,fsync=0"|g' \
  /etc/containers/storage.conf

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

RUN echo 'PermitRootLogin yes' >/etc/ssh/sshd_config.d/01-local.conf && \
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

RUN sed -i.orig \
  's#\(def in_container()\)\(.*:\)#\1\2\n    return False#g' \
  /usr/lib64/python*/*-packages/rhsm/config.py

ARG RHSM_CERT_ALGORITHMS_CURRENT=false

RUN if [ "${RHSM_CERT_ALGORITHMS_CURRENT}" = "true" ]; then subscription-manager config --rhsm.certificate_algorithms=current; fi

ARG CRYPTO_POLICY=

RUN if [ -n "${CRYPTO_POLICY}" ]; then update-crypto-policies --set "${CRYPTO_POLICY}"; fi

WORKDIR /root

EXPOSE 22

CMD ["/sbin/init"]
