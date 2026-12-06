FROM ubuntu:26.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      systemd systemd-sysv dbus openssh-client openssh-server git curl ca-certificates jq openssl less dnsmasq \
    && rm -rf /var/lib/apt/lists/* \
    && systemctl mask getty@tty1.service console-getty.service systemd-logind.service ssh.service ssh.socket e2scrub_reap.service dnsmasq.service \
    && (userdel --remove ubuntu 2> /dev/null || true) \
    && useradd --create-home --uid 1000 --shell /bin/bash dev \
    && useradd --create-home --uid 1001 --shell /bin/bash other
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
