# Wire ssh and the signer to the config file with foblet apply: ssh config, ssh-keygen script, signing key, service reload.
# touches: internal/cli/apply.go internal/cli/install.go
# covers: foblet apply
# expects: ssh_config.d/50-foblet.conf makes ssh use the signer for the configured user only (README.md:   `/etc/ssh/ssh_config.d/50-foblet.conf`: makes `ssh` use the signer, for the configured user only. This also covers `git` over SSH, `scp` and `rsync`.) -> Apply with keys, ssh uses the signer, Change user
# expects: the ssh-keygen script is three lines, runs ssh-keygen with the signer for the configured user only (README.md:   `/usr/local/lib/foblet/ssh-keygen`: a three-line script that git calls to sign. It runs `ssh-keygen` with the signer, for the configured user only.) -> Apply with keys, Sign through the script
# expects: signing-key.pub holds the public half of the first key in [ssh] keys (README.md:   `/etc/foblet/signing-key.pub`: the public half of the first key in `[ssh] keys`.; internal/cli/apply.go: writeSigningKey) -> Apply with keys, First key
# expects: apply tells the running service to read the config file again (README.md:   Then it tells the running service to read the config file again.; internal/cli/apply.go: reloadService) -> First key
# expects: when the first key cannot be loaded, apply wires everything else, says why and exits with an error, and leaves the git signing settings out (README.md:   If the first SSH key cannot be loaded yet, `apply` wires everything else, says why, and leaves the git signing settings out. Run it again once `foblet status` shows the key. If an earlier run already saved the public half of that same key, the signing settings stay as they were.) -> Key not loaded
# expects: when an earlier run saved the public half of that same key, apply keeps the file and the signing settings (README.md:   If the first SSH key cannot be loaded yet, `apply` wires everything else, says why, and leaves the git signing settings out. Run it again once `foblet status` shows the key. If an earlier run already saved the public half of that same key, the signing settings stay as they were.) -> Saved key stays
# expects: when the first key cannot be loaded, a saved file of another key is removed (internal/cli/apply.go: writeSigningKey) -> Key not loaded
# expects: apply with no key in [ssh] keys removes the ssh config, the script and the signing key file (internal/cli/apply.go: keep, internal/cli/apply.go: writeSigningKey) -> Empty keys
# expects: removing a file that is already gone is no error (internal/cli/install.go: removeFile) -> Empty keys
# expects: with no key, the ssh_config Include check is not made (internal/cli/apply.go: apply) -> Empty keys
# expects: when the service is not running, apply restarts it and then reloads (internal/cli/apply.go: reloadService) -> Service stopped
# expects: an ssh_config with no Include of ssh_config.d is refused after the files are written (internal/cli/apply.go: sshReadsFolder, internal/cli/apply.go: apply) -> Include missing
# expects: an Include line of ssh_config.d is found whatever its case and indentation (internal/cli/apply.go: sshReadsFolder) -> Include forms
# expects: an ssh_config that cannot be read counts as reading the folder (internal/cli/apply.go: sshReadsFolder) -> Include forms
# expects: the ssh config and the script name the configured user and its id (internal/cli/apply.go: apply) -> Change user
# expects: apply with an argument prints its usage (internal/cli/apply.go: apply) -> Refuse apply
# expects: apply run by a user who is not root is refused (internal/cli/cli.go: needRoot) -> Refuse apply

cfg() { printf '%s' "$1" | box root sh -c 'cat > /etc/foblet/foblet.toml'; }
pubof() { box root ssh-keygen -y -P verify-pass -f "$1" | awk '{print $1, $2}'; }
include_line=$'Include /etc/ssh/ssh_config.d/*.conf\n'
conf_dev=$'Match localuser dev\n    IdentityAgent /run/foblet/ssh.sock'
script_dev=$'#!/bin/sh\n[ "$(id -u)" = "1000" ] && export SSH_AUTH_SOCK=/run/foblet/ssh.sock\nexec ssh-keygen "$@"'

step "Apply with keys" "foblet apply with a key writes the ssh config (644), the script (755) and the signing key file with the first key's public half."
box up > /dev/null
box root ssh-keygen -q -t ed25519 -N verify-pass -f /root/key -C verify
box root ssh-keygen -q -t ed25519 -N verify-pass -f /root/key2 -C verify
printf 'verify-pass\n' | box root foblet set ssh-key --note-file /root/key --secret-file - > /dev/null
printf 'verify-pass\n' | box root foblet set ssh-key2 --note-file /root/key2 --secret-file - > /dev/null
cfg $'user = "dev"\n\n[ssh]\nkeys = ["ssh-key"]\n'
box root foblet apply > "$EVIDENCE/apply-1.txt" 2>&1
test "$(box root cat /etc/ssh/ssh_config.d/50-foblet.conf)" = "$conf_dev"
test "$(box root stat -c %a /etc/ssh/ssh_config.d/50-foblet.conf)" = 644
test "$(box root cat /usr/local/lib/foblet/ssh-keygen)" = "$script_dev"
test "$(box root grep -c '' /usr/local/lib/foblet/ssh-keygen)" = 3
test "$(box root stat -c %a /usr/local/lib/foblet/ssh-keygen)" = 755
box root cat /etc/foblet/signing-key.pub > "$EVIDENCE/signing-key.txt"
test "$(awk '{print $1, $2}' "$EVIDENCE/signing-key.txt")" = "$(pubof /root/key)"
test "$(awk '{print $3}' "$EVIDENCE/signing-key.txt")" = ssh-key

step "ssh uses the signer" "ssh run by dev resolves IdentityAgent to the foblet socket; ssh run by another user does not."
box dev ssh -G localhost > "$EVIDENCE/ssh-dev.txt"
grep -q -x 'identityagent /run/foblet/ssh.sock' "$EVIDENCE/ssh-dev.txt"
box other ssh -G localhost > "$EVIDENCE/ssh-other.txt"
if grep -q 'identityagent /run/foblet/ssh.sock' "$EVIDENCE/ssh-other.txt"; then exit 1; fi

step "Sign through the script" "The script signs for dev with no SSH_AUTH_SOCK set, and signs nothing for another user."
box dev sh -c 'echo data > m && env -u SSH_AUTH_SOCK /usr/local/lib/foblet/ssh-keygen -Y sign -f /etc/foblet/signing-key.pub -n file m' > "$EVIDENCE/sign-dev.txt" 2>&1
box dev cat /home/dev/m.sig | grep -q -e '-----BEGIN SSH SIGNATURE-----'
box other cat /etc/foblet/signing-key.pub > /dev/null
if box other sh -c 'echo data > m && env -u SSH_AUTH_SOCK /usr/local/lib/foblet/ssh-keygen -Y sign -f /etc/foblet/signing-key.pub -n file m' > "$EVIDENCE/sign-other.txt" 2>&1; then exit 1; fi
box other test ! -e /home/other/m.sig

step "First key" "With two keys apply reloads the running service, which then lists both; the signing key file holds the first key, and follows a swap of the order."
pid=$(box root systemctl show -p MainPID --value foblet.service)
cfg $'user = "dev"\n\n[ssh]\nkeys = ["ssh-key", "ssh-key2"]\n'
box root foblet apply > "$EVIDENCE/apply-2.txt" 2>&1
test "$(box root systemctl show -p MainPID --value foblet.service)" = "$pid"
box root foblet status > "$EVIDENCE/status-1.txt"
grep -q 'ssh-key2 .*loaded from store' "$EVIDENCE/status-1.txt"
test "$(box root cat /etc/foblet/signing-key.pub | awk '{print $1, $2}')" = "$(pubof /root/key)"
cfg $'user = "dev"\n\n[ssh]\nkeys = ["ssh-key2", "ssh-key"]\n'
box root foblet apply > "$EVIDENCE/apply-3.txt" 2>&1
box root cat /etc/foblet/signing-key.pub > "$EVIDENCE/signing-key-2.txt"
test "$(awk '{print $1, $2}' "$EVIDENCE/signing-key-2.txt")" = "$(pubof /root/key2)"
test "$(awk '{print $3}' "$EVIDENCE/signing-key-2.txt")" = ssh-key2

step "Service stopped" "With foblet.service stopped, apply starts it again and still succeeds."
box root systemctl stop foblet.service
box root foblet apply > "$EVIDENCE/apply-4.txt" 2>&1
test "$(box root systemctl is-active foblet.service)" = active
box root foblet status | grep -q 'ssh-key2 .*loaded from store'

step "Key not loaded" "A first key that cannot be loaded makes apply fail with the reason and a hint, after wiring ssh and the script; the saved file of another key is removed and git gets no signing settings."
printf 'verify-pass\n' | box root foblet set bad-key --note-file /etc/hostname --secret-file - > /dev/null
cfg $'user = "dev"\n\n[ssh]\nkeys = ["bad-key"]\n'
if box root foblet apply > "$EVIDENCE/apply-5.txt" 2>&1; then exit 1; fi
grep -q 'git is not set up to sign yet, because the key "bad-key" is not loaded: ' "$EVIDENCE/apply-5.txt"
grep -q 'Run "sudo foblet apply" again when "foblet status" shows the key' "$EVIDENCE/apply-5.txt"
box root test -e /etc/ssh/ssh_config.d/50-foblet.conf
box root test -e /usr/local/lib/foblet/ssh-keygen
box root test ! -e /etc/foblet/signing-key.pub
if box root grep -q signingkey /etc/foblet/gitconfig; then exit 1; fi
box root grep -q 'program = /usr/local/lib/foblet/ssh-keygen' /etc/foblet/gitconfig

step "Saved key stays" "When a saved file of the same key exists, a failing apply keeps it and the git signing settings."
box root sh -c 'echo "ssh-ed25519 AAAAverify bad-key" > /etc/foblet/signing-key.pub'
if box root foblet apply > "$EVIDENCE/apply-6.txt" 2>&1; then exit 1; fi
grep -q 'because the key "bad-key" is not loaded' "$EVIDENCE/apply-6.txt"
test "$(box root cat /etc/foblet/signing-key.pub)" = "ssh-ed25519 AAAAverify bad-key"
box root grep -q 'signingkey = /etc/foblet/signing-key.pub' /etc/foblet/gitconfig

step "Include missing" "An /etc/ssh/ssh_config without an Include of ssh_config.d makes apply fail with a hint, after the files are written."
cfg $'user = "dev"\n\n[ssh]\nkeys = ["ssh-key"]\n'
box root sed -i '/^Include/Id' /etc/ssh/ssh_config
if box root foblet apply > "$EVIDENCE/apply-7.txt" 2>&1; then exit 1; fi
grep -q 'does not read /etc/ssh/ssh_config.d/: add "Include /etc/ssh/ssh_config.d/\*.conf" as its first line' "$EVIDENCE/apply-7.txt"
box root test -e /etc/ssh/ssh_config.d/50-foblet.conf
test "$(box root cat /etc/foblet/signing-key.pub | awk '{print $1, $2}')" = "$(pubof /root/key)"

step "Include forms" "An indented, upper-case Include line is accepted, and so is a missing ssh_config."
printf '  INCLUDE /etc/ssh/ssh_config.d/*.conf\n' | box root sh -c 'cat > /etc/ssh/ssh_config'
box root foblet apply > "$EVIDENCE/apply-8.txt" 2>&1
box root rm -f /etc/ssh/ssh_config
box root foblet apply > "$EVIDENCE/apply-9.txt" 2>&1

step "Empty keys" "With no key, apply removes the ssh config, the script and the signing key file, skips the Include check, and runs again without error."
printf '# nothing\n' | box root sh -c 'cat > /etc/ssh/ssh_config'
cfg $'user = "dev"\n'
box root foblet apply > "$EVIDENCE/apply-10.txt" 2>&1
box root test ! -e /etc/ssh/ssh_config.d/50-foblet.conf
box root test ! -e /usr/local/lib/foblet/ssh-keygen
box root test ! -e /etc/foblet/signing-key.pub
box root foblet apply > "$EVIDENCE/apply-11.txt" 2>&1

step "Change user" "With user = other, the ssh config and the script name other and its id, and ssh uses the signer for other only."
printf '%s' "$include_line" | box root sh -c 'cat > /etc/ssh/ssh_config'
cfg $'user = "other"\n\n[ssh]\nkeys = ["ssh-key"]\n'
box root foblet apply > "$EVIDENCE/apply-12.txt" 2>&1
test "$(box root cat /etc/ssh/ssh_config.d/50-foblet.conf)" = $'Match localuser other\n    IdentityAgent /run/foblet/ssh.sock'
box root grep -q -F '[ "$(id -u)" = "1001" ] && export SSH_AUTH_SOCK=/run/foblet/ssh.sock' /usr/local/lib/foblet/ssh-keygen
box other ssh -G localhost | grep -q -x 'identityagent /run/foblet/ssh.sock'
if box dev ssh -G localhost | grep -q 'identityagent /run/foblet/ssh.sock'; then exit 1; fi

step "Refuse apply" "apply with an argument prints its usage, and apply run by dev is refused with a hint to use sudo."
if box root foblet apply extra > "$EVIDENCE/apply-usage.txt" 2>&1; then exit 1; fi
grep -q 'usage: sudo foblet apply' "$EVIDENCE/apply-usage.txt"
if box dev foblet apply > "$EVIDENCE/apply-dev.txt" 2>&1; then exit 1; fi
grep -q '"foblet apply" changes the machine: run it with sudo' "$EVIDENCE/apply-dev.txt"
