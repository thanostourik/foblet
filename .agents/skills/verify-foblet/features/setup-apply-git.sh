# Wire git to the config file with foblet apply: signing settings, local addresses, the include line and the user@ drop-in.
# touches: internal/cli/apply.go
# covers: foblet apply
# expects: apply reads the config file and wires the machine to it (README.md: ## `sudo foblet apply`) -> Apply with key and addresses
# expects: apply writes its files in full each time, so a setting taken out of the config file is taken off the machine too (README.md:   Reads the config file and wires the machine to it. It writes these files in full each time, so a setting that you take out of the config file is taken off the machine too:) -> Take settings out, Take everything out
# expects: /etc/foblet/gitconfig makes git sign with the files above and sends each local address's upstream to the local address, and one include line for it is added to /etc/gitconfig (README.md:   `/etc/foblet/gitconfig`: git's settings. It makes git sign with the files above (`gpg.format ssh`, `gpg.ssh.program`, `user.signingkey`, and `commit.gpgsign` if `sign_commits` is on), and sends requests for each local address's upstream to the local address (`url.<local address>.insteadOf`). One `include` line for this file is added to `/etc/gitconfig`.) -> Apply with key and addresses, Signed commit
# expects: the gitconfig names the ssh-keygen script as gpg.ssh.program whenever a key is configured (internal/cli/apply.go: writeGitConfig) -> Apply with key and addresses, Take everything out
# expects: the gitconfig sets gpg.format ssh and user.signingkey only when the signing key file exists (internal/cli/apply.go: writeGitConfig, internal/cli/apply.go: apply) -> Apply with key and addresses, Signing key file decides
# expects: the gitconfig sets commit.gpgsign only when sign_commits is on (internal/cli/apply.go: writeGitConfig) -> Apply with key and addresses, Take settings out
# expects: the gitconfig has one url insteadOf block per local address, in name order, from the address's local address and its upstream without a trailing slash (internal/cli/apply.go: writeGitConfig) -> Apply with key and addresses, Take settings out
# expects: the include line is appended to /etc/gitconfig on its own line after existing text, and not added twice (internal/cli/apply.go: writeGitConfig) -> Include once
# expects: the drop-in for the configured user's id makes the user's services start after foblet.service, and systemd reads it (README.md:   `/etc/systemd/system/user@<user id>.service.d/foblet.conf`: makes the user's own services start after foblet at boot.; internal/cli/apply.go: startUserServicesAfterFoblet) -> Apply with key and addresses
# expects: apply removes the foblet drop-in of any other user id (internal/cli/apply.go: startUserServicesAfterFoblet) -> Drop-ins, Other user
# expects: systemd is reloaded only when a drop-in changed (internal/cli/apply.go: startUserServicesAfterFoblet) -> Drop-ins
# expects: the settings are system-wide with the lowest priority, so a setting in the user's own ~/.gitconfig wins (README.md:   These are system-wide git settings, which have the lowest priority in git: a setting in your own `~/.gitconfig` or in a repo still wins. None of this depends on the `SSH_AUTH_SOCK` environment variable.) -> Own settings win
# expects: signing works with no SSH_AUTH_SOCK in the environment, and sign_commits signs a commit with no -S (README.md:   These are system-wide git settings, which have the lowest priority in git: a setting in your own `~/.gitconfig` or in a repo still wins. None of this depends on the `SSH_AUTH_SOCK` environment variable.) -> Signed commit

cfg() { printf '%s' "$1" | box root sh -c 'cat > /etc/foblet/foblet.toml'; }
reloads() { box root journalctl -o cat _PID=1 | grep -c 'Reloading' || true; }
gitconfig() { box root cat /etc/foblet/gitconfig > "$EVIDENCE/gitconfig-$1.txt"; }
head_toml=$'user = "dev"\n\n[ssh]\nkeys = ["ssh-key"]\n'
addr_b=$'\n[address.b]\nupstream = "https://git-setup-apply-git-b.example.com"\nport = 7502\nlogin = "basic"\ngit = true\n'
addr_a=$'\n[address.a]\nupstream = "https://git-setup-apply-git-a.example.com/team/"\nport = 7501\nlogin = "bearer"\ngit = true\n'
program=$'[gpg "ssh"]\n\tprogram = /usr/local/lib/foblet/ssh-keygen\n'
signing=$'[gpg]\n\tformat = ssh\n[user]\n\tsigningkey = /etc/foblet/signing-key.pub\n'
url_a=$'[url "http://127.0.0.1:7501/"]\n\tinsteadOf = https://git-setup-apply-git-a.example.com/team/\n'
url_b=$'[url "http://127.0.0.1:7502/"]\n\tinsteadOf = https://git-setup-apply-git-b.example.com/\n'

step "Apply with key and addresses" "foblet apply with a key, sign_commits and two addresses writes the full gitconfig, adds the include line, and writes the user's drop-in that systemd has read."
box up > /dev/null
box root ssh-keygen -q -t ed25519 -N verify-pass -f /root/key -C verify
printf 'verify-pass\n' | box root foblet set ssh-key --note-file /root/key --secret-file - > /dev/null
cfg "${head_toml}sign_commits = true"$'\n'"$addr_b$addr_a"
box root foblet apply > "$EVIDENCE/apply-1.txt" 2>&1
gitconfig 1
expected="$program$signing"$'[commit]\n\tgpgsign = true\n'"$url_a$url_b"
test "$(cat "$EVIDENCE/gitconfig-1.txt")" = "${expected%$'\n'}"
box root cat /etc/gitconfig > "$EVIDENCE/etc-gitconfig.txt"
grep -q -x $'\tpath = /etc/foblet/gitconfig' "$EVIDENCE/etc-gitconfig.txt"
test "$(box root cat /etc/systemd/system/user@1000.service.d/foblet.conf)" = $'[Unit]\nAfter=foblet.service'
box root systemctl show -p After user@1000.service | grep -q foblet.service

step "Signed commit" "With sign_commits on and no SSH_AUTH_SOCK, a plain git commit by dev is signed through the foblet signer."
box dev sh -c 'rm -rf repo && git init -q repo && cd repo && echo one > f && git add f && env -u SSH_AUTH_SOCK git -c user.name=verify -c user.email=verify@example.com commit -q -m one && git cat-file commit HEAD' > "$EVIDENCE/commit.txt"
grep -q -e '-----BEGIN SSH SIGNATURE-----' "$EVIDENCE/commit.txt"

step "Own settings win" "A user.signingkey in dev's own ~/.gitconfig wins over the system-wide one, which stays set."
box dev git config --global user.signingkey /home/dev/own.pub
test "$(box dev git config --get user.signingkey)" = /home/dev/own.pub
test "$(box dev git config --system --includes --get user.signingkey)" = /etc/foblet/signing-key.pub
box dev git config --global --unset user.signingkey
test "$(box dev git config --get user.signingkey)" = /etc/foblet/signing-key.pub

step "Include once" "An /etc/gitconfig that ends without a line break keeps its text and gets the include line on its own line, once, however often apply runs."
box root sh -c "printf '[core]\n\teditor = true' > /etc/gitconfig"
box root foblet apply > "$EVIDENCE/apply-2.txt" 2>&1
box root cat /etc/gitconfig > "$EVIDENCE/etc-gitconfig-2.txt"
test "$(cat "$EVIDENCE/etc-gitconfig-2.txt")" = $'[core]\n\teditor = true\n[include]\n\tpath = /etc/foblet/gitconfig'
box root foblet apply > "$EVIDENCE/apply-3.txt" 2>&1
test "$(box root grep -c 'path = /etc/foblet/gitconfig' /etc/gitconfig)" = 1
test "$(box root grep -c '' /etc/gitconfig)" = 4

step "Drop-ins" "An apply that changes no drop-in does not reload systemd; a stray foblet drop-in of another user id is removed and systemd is reloaded."
before=$(reloads)
box root foblet apply > "$EVIDENCE/apply-4.txt" 2>&1
test "$(reloads)" = "$before"
box root sh -c 'mkdir -p /etc/systemd/system/user@1001.service.d && echo x > /etc/systemd/system/user@1001.service.d/foblet.conf'
box root foblet apply > "$EVIDENCE/apply-5.txt" 2>&1
box root test ! -e /etc/systemd/system/user@1001.service.d/foblet.conf
box root test -e /etc/systemd/system/user@1000.service.d/foblet.conf
test "$(reloads)" -gt "$before"

step "Take settings out" "After sign_commits and address b come out of the config file, apply leaves no commit.gpgsign and no block for b, and keeps the rest."
cfg "$head_toml$addr_a"
box root foblet apply > "$EVIDENCE/apply-6.txt" 2>&1
gitconfig 2
test "$(cat "$EVIDENCE/gitconfig-2.txt")" = "${program%$'\n'}"$'\n'"${signing%$'\n'}"$'\n'"${url_a%$'\n'}"

step "Signing key file decides" "With a key that cannot be loaded, the gitconfig keeps only the ssh-keygen program; once a saved file of that same key exists, the signing settings are written again."
printf 'verify-pass\n' | box root foblet set bad-key --note-file /etc/hostname --secret-file - > /dev/null
cfg $'user = "dev"\n\n[ssh]\nkeys = ["bad-key"]\nsign_commits = true\n'
if box root foblet apply > "$EVIDENCE/apply-7.txt" 2>&1; then exit 1; fi
box root test ! -e /etc/foblet/signing-key.pub
gitconfig 3
test "$(cat "$EVIDENCE/gitconfig-3.txt")" = "${program%$'\n'}"
box root sh -c 'echo "ssh-ed25519 AAAAverify bad-key" > /etc/foblet/signing-key.pub'
if box root foblet apply > "$EVIDENCE/apply-8.txt" 2>&1; then exit 1; fi
gitconfig 4
test "$(cat "$EVIDENCE/gitconfig-4.txt")" = "$program$signing"$'[commit]\n\tgpgsign = true'

step "Other user" "Changing the configured user moves the drop-in: the new user id's drop-in exists, the old one is removed."
cfg $'user = "other"\n'
box root foblet apply > "$EVIDENCE/apply-9.txt" 2>&1
box root test -e /etc/systemd/system/user@1001.service.d/foblet.conf
box root test ! -e /etc/systemd/system/user@1000.service.d/foblet.conf
box root systemctl show -p After user@1001.service | grep -q foblet.service

step "Take everything out" "With no keys and no address, apply leaves an empty gitconfig and the include line in /etc/gitconfig."
cfg $'user = "dev"\n'
box root foblet apply > "$EVIDENCE/apply-10.txt" 2>&1
gitconfig 5
test ! -s "$EVIDENCE/gitconfig-5.txt"
box root grep -q 'path = /etc/foblet/gitconfig' /etc/gitconfig
