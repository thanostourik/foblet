# Install foblet on a fresh machine from a release, for a named user, and have its service running.
# touches: internal/cli/install.go
# covers: foblet install
# expects: the Install section's block downloads, checks and installs foblet on a fresh machine (README.md: ## Install) -> Install release
# expects: foblet needs a Linux with systemd on amd64 or arm64, with OpenSSH for ssh and git for the git parts (README.md:   foblet needs a Linux with systemd, on amd64 or arm64. `ssh` needs OpenSSH, and the git parts need git.) -> Check requirements
# expects: the release is downloaded into a new empty folder, checked with openssl 3 and sha256sum, and installed for the given user (README.md:   Download the latest release into a new empty folder, check it, and install it. The check needs `curl` and OpenSSL 3.0 or newer (Ubuntu 22.04 and Linux Mint 21 on); with an older one, build foblet yourself as described below. Put the user who may use the credentials in place of `thanos`:) -> Install release
# expects: install copies the program to /usr/local/bin/foblet, creates the foblet user, the store and /etc/foblet/foblet.toml, starts foblet.service which also starts at boot, and the downloaded folder can be deleted afterwards (README.md:   This copies the program to `/usr/local/bin/foblet`, creates the `foblet` user, the store and `/etc/foblet/foblet.toml`, and starts `foblet.service`, which also starts at every boot. Without `--user`, the user who ran `sudo` is used. The downloaded folder can be deleted afterwards. Later versions come with `sudo foblet update`.) -> Install release
# expects: without --user, the user who ran sudo is used (README.md:   This copies the program to `/usr/local/bin/foblet`, creates the `foblet` user, the store and `/etc/foblet/foblet.toml`, and starts `foblet.service`, which also starts at every boot. Without `--user`, the user who ran `sudo` is used. The downloaded folder can be deleted afterwards. Later versions come with `sudo foblet update`.; internal/cli/install.go: install) -> Install as the sudo user
# expects: a build of your own installs the same way and says dev (README.md:   To build it yourself instead, use Go 1.26.10 or newer (an older Go, from 1.21 on, downloads the right version by itself), then run the result's `install` the same way:) -> Install as the sudo user
# expects: --user wins over the user who ran sudo (internal/cli/install.go: install) -> Install with --user
# expects: foblet install is the command that sets up the program, the foblet user, the store, the config file and the service (README.md: ## `sudo foblet install [--user <name>]`; README.md:   Sets up the program, the foblet user, the store, the config file and the service. See Install.) -> Install release
# expects: install makes the foblet system user with the store as its home and no login shell, and a store owned by it (internal/cli/install.go: install) -> Install release
# expects: install writes the config file for the given user with an empty [ssh] keys list, mode 644 (internal/cli/install.go: install, internal/cli/install.go: writeFile) -> Install release
# expects: install writes the binary (mode 755) and the unit (mode 644) beside and renames them over, leaving no temporary file (internal/cli/install.go: writeFile) -> Install release
# expects: install enables the unit and starts it when it is not running (internal/cli/install.go: install, internal/cli/install.go: startService) -> Install release
# expects: install prints nothing when it succeeds (internal/cli/install.go: install) -> Install as the sudo user, Install with --user
# expects: install stops with the failed command's line and its output when useradd fails (internal/cli/install.go: run, internal/cli/install.go: install) -> Refuse a clashing group
# expects: install stops when the store folder cannot be made and installs nothing (internal/cli/install.go: install) -> Refuse an unusable store folder

cleanup() { for b in sudo named grp store; do BOX=$b box rm || true; done; }

step "Check requirements" "A bare machine is a Linux with systemd on amd64, has OpenSSH and git, and has no foblet user, store, config, program or service."
box up --bare > /dev/null
box root test -d /run/systemd/system
test "$(box root uname -m)" = x86_64
box root ssh -V > "$EVIDENCE/ssh-version.txt" 2>&1
box root git --version > "$EVIDENCE/git-version.txt"
if box root id foblet > /dev/null 2>&1; then exit 1; fi
box root sh -c 'test ! -e /etc/foblet && test ! -e /var/lib/foblet && test ! -e /usr/local/bin/foblet && test ! -e /etc/systemd/system/foblet.service'

step "Install release" "The README's block downloads a published release, prints the two successful checks, installs it for dev, and prints nothing else; the user, store, config, program, unit and running service are there, and the download folder can be deleted."
release publish v9.9.9
readme-install dev | tee "$EVIDENCE/block.txt"
grep -q -x 'Signature Verified Successfully' "$EVIDENCE/block.txt"
grep -q -x 'foblet-linux-amd64: OK' "$EVIDENCE/block.txt"
test "$(wc -l < "$EVIDENCE/block.txt")" -eq 2
box root getent passwd foblet > "$EVIDENCE/passwd.txt"
grep -q '^foblet:x:[0-9]*:[0-9]*::/var/lib/foblet:/usr/sbin/nologin$' "$EVIDENCE/passwd.txt"
test "$(box root id -u foblet)" -lt 1000
test "$(box root id -gn foblet)" = foblet
test "$(box root stat -c '%U:%G' /var/lib/foblet)" = foblet:foblet
box root cat /etc/foblet/foblet.toml > "$EVIDENCE/foblet.toml"
printf 'user = "dev"\n\n[ssh]\nkeys = []\n' | cmp - "$EVIDENCE/foblet.toml"
test "$(box root stat -c %a /etc/foblet/foblet.toml)" = 644
box root cmp /root/download/foblet-linux-amd64 /usr/local/bin/foblet
test "$(box root stat -c %a /usr/local/bin/foblet)" = 755
test "$(box root /usr/local/bin/foblet version)" = v9.9.9
test "$(box root stat -c %a /etc/systemd/system/foblet.service)" = 644
box root cat /etc/systemd/system/foblet.service > "$EVIDENCE/foblet.service"
grep -q -x 'User=foblet' "$EVIDENCE/foblet.service"
grep -q -x 'ExecStart=/usr/local/bin/foblet serve' "$EVIDENCE/foblet.service"
test "$(box root systemctl is-enabled foblet.service)" = enabled
box root test -e /etc/systemd/system/multi-user.target.wants/foblet.service
test "$(box root systemctl is-active foblet.service)" = active
pid=$(box root systemctl show -p MainPID --value foblet.service)
test "$(box root ps -o user= -p "$pid")" = foblet
test -z "$(box root find /usr/local/bin /etc/systemd/system /etc/foblet -name '.foblet*')"
box root rm -rf /root/download
box dev foblet status > "$EVIDENCE/status.txt"
grep -q '^user       dev$' "$EVIDENCE/status.txt"
test "$(box root systemctl is-active foblet.service)" = active

step "Install as the sudo user" "A build of your own, installed with SUDO_USER=other and no --user, prints nothing, configures user other, says dev and runs."
BOX=sudo box up --bare > /dev/null
BOX=sudo box root env SUDO_USER=other /opt/foblet/foblet install > "$EVIDENCE/install-sudo.txt" 2>&1
test ! -s "$EVIDENCE/install-sudo.txt"
BOX=sudo box root cat /etc/foblet/foblet.toml > "$EVIDENCE/sudo.toml"
grep -q -x 'user = "other"' "$EVIDENCE/sudo.toml"
test "$(BOX=sudo box root foblet version)" = dev
test "$(BOX=sudo box root systemctl is-active foblet.service)" = active

step "Install with --user" "With SUDO_USER=other and --user dev, install prints nothing and configures user dev."
BOX=named box up --bare > /dev/null
BOX=named box root env SUDO_USER=other /opt/foblet/foblet install --user dev > "$EVIDENCE/install-named.txt" 2>&1
test ! -s "$EVIDENCE/install-named.txt"
BOX=named box root cat /etc/foblet/foblet.toml > "$EVIDENCE/named.toml"
grep -q -x 'user = "dev"' "$EVIDENCE/named.toml"
if grep -q other "$EVIDENCE/named.toml"; then exit 1; fi

step "Refuse a clashing group" "With a group named foblet already there, install fails showing the useradd line, and installs no program, config or unit."
BOX=grp box up --bare > /dev/null
BOX=grp box root groupadd foblet
if BOX=grp box root /opt/foblet/foblet install --user dev > "$EVIDENCE/install-group.txt" 2>&1; then exit 1; fi
grep -q 'useradd --system --user-group --home-dir /var/lib/foblet --no-create-home --shell /usr/sbin/nologin foblet: exit status' "$EVIDENCE/install-group.txt"
BOX=grp box root sh -c 'test ! -e /usr/local/bin/foblet && test ! -e /etc/foblet/foblet.toml && test ! -e /etc/systemd/system/foblet.service'

step "Refuse an unusable store folder" "With a file where the store folder belongs, install fails and installs no program, config or unit."
BOX=store box up --bare > /dev/null
BOX=store box root touch /var/lib/foblet
if BOX=store box root /opt/foblet/foblet install --user dev > "$EVIDENCE/install-store.txt" 2>&1; then exit 1; fi
test -s "$EVIDENCE/install-store.txt"
BOX=store box root sh -c 'test ! -e /usr/local/bin/foblet && test ! -e /etc/foblet/foblet.toml && test ! -e /etc/systemd/system/foblet.service'
