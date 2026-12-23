#!/bin/bash
set -euo pipefail
cp /certs/ca.crt /usr/local/share/ca-certificates/verify-foblet.crt
update-ca-certificates > /dev/null
id git > /dev/null 2>&1 || useradd --create-home --shell /usr/bin/git-shell git
mkdir -p /run/sshd /data/git /data/github /home/git/.ssh
ssh-keygen -A > /dev/null
/usr/sbin/sshd
self=$(hostname -i | cut -d' ' -f1)
dnsmasq --no-resolv --no-hosts --user=root --log-facility=/tmp/dnsmasq.log \
  --address="/example.com/$self" --address="/atlassian.net/$self" --address="/github.com/$self" --address="/githubusercontent.com/$self" --address="/blob.core.windows.net/$self" --address="/media.atlassian.com/$self" \
  --address="/passbolt.example.com/$PASSBOLT_IP" --address="/vault.example.com/$VAULTWARDEN_IP"
exec /tools/upstream
