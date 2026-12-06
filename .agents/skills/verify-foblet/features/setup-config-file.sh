# Set up foblet through its config file, which apply reads, and which foblet refuses when it is wrong.
# touches: internal/config/config.go
# expects: the config file holds the user, the SSH keys and the addresses (README.md: ## The config file) -> Start box, Use the user, Use keys
# expects: the config file is written by root and readable by everyone, and holds no secret (README.md:   `/etc/foblet/foblet.toml` is written by root and readable by everyone. It holds no secret.) -> Start box
# expects: user is the Linux user who may use the signer, the service socket and the local addresses (README.md:   `user`: the Linux user who may use the signer, the service socket and the local addresses.) -> Use the user, Use keys
# expects: [ssh] keys names the entries that hold SSH keys, and an empty list does not use the signer (README.md:   `[ssh] keys`: the names of the entries that hold SSH keys. Leave the list empty to not use the signer.) -> Use keys, No keys
# expects: [ssh] sign_commits true makes git sign every commit, and without it git signs when asked with -S (README.md:   `[ssh] sign_commits`: `true` makes git sign every commit of every repo on the machine. Without it, git is still set up to sign with the first key when asked (`git commit -S`).) -> Use keys, Sign every commit
# expects: after every change to the file apply must be run, as the service keeps the old config until then (README.md:   After every change to the file, run `sudo foblet apply`.) -> Use the user
# expects: a config file without a user is refused (internal/config/config.go: validate) -> Refuse bad users
# expects: a user that does not exist on the machine is refused (internal/config/config.go: validate, UserID) -> Refuse bad users
# expects: a user known to the machine's directory service, not in /etc/passwd, is accepted (internal/config/config.go: UserID) -> Directory user
# expects: sign_commits without a key in keys is refused (internal/config/config.go: validate) -> Refuse sign_commits without keys
# expects: a setting foblet does not know is refused (internal/config/config.go: Load) -> Refuse bad files
# expects: a config file that is not valid TOML is refused (internal/config/config.go: Load) -> Refuse bad files
# expects: a refused config file is named in the message and changes nothing (internal/config/config.go: Load) -> Refuse bad users, Refuse sign_commits without keys, Refuse bad files

cfg() { printf '%s' "$1" | box root sh -c 'cat > /etc/foblet/foblet.toml'; }
# apply refuses the config with $2, naming the file
refused() {
  local name=$1 expected=$2
  if box root foblet apply > "$EVIDENCE/$name.txt" 2>&1; then echo "$name: apply accepted the config"; exit 1; fi
  grep -q -F -- "foblet: /etc/foblet/foblet.toml: $expected" "$EVIDENCE/$name.txt"
}
# a commit of the user other, with $1 as the git options; prints its object
commit() { box other sh -c "cd /home/other/repo && git -c user.name=verify -c user.email=verify@example.com commit -q --allow-empty $1 -m verify && git cat-file -p HEAD"; }

step "Start box" "The config file is written by root, readable by everyone, writable by no one else, and holds no secret even with an entry that has one."
box up > /dev/null
printf 'verify-config-file-secret\n' | box root foblet set verify-config-file-entry --secret-file - > /dev/null
test "$(box root stat -c '%U %a' /etc/foblet/foblet.toml)" = "root 644"
box dev cat /etc/foblet/foblet.toml > "$EVIDENCE/config-start.txt"
box other cat /etc/foblet/foblet.toml > /dev/null
grep -q -x 'user = "dev"' "$EVIDENCE/config-start.txt"
if grep -q verify-config-file-secret "$EVIDENCE/config-start.txt"; then echo "the config holds a secret"; exit 1; fi
if box dev sh -c 'echo x >> /etc/foblet/foblet.toml' 2> /dev/null; then echo "dev wrote the config"; exit 1; fi
box other sh -c 'git init -q /home/other/repo'

step "Use the user" "After the user is changed in the file, the service keeps the old user until apply; then only the new user may use the service."
box dev foblet list > "$EVIDENCE/list-dev.txt"
grep -q -x 'store     verify-config-file-entry' "$EVIDENCE/list-dev.txt"
cfg 'user = "other"

[ssh]
keys = []
'
box dev foblet list > /dev/null
if box other foblet list > "$EVIDENCE/list-other-early.txt" 2>&1; then echo "other was served before apply"; exit 1; fi
grep -q 'only root and the user "dev" may ask foblet about its entries' "$EVIDENCE/list-other-early.txt"
box root foblet apply
box other foblet list > "$EVIDENCE/list-other.txt"
grep -q -x 'store     verify-config-file-entry' "$EVIDENCE/list-other.txt"
if box dev foblet list > "$EVIDENCE/list-dev-late.txt" 2>&1; then echo "dev was served after apply"; exit 1; fi
grep -q 'only root and the user "other" may ask foblet about its entries' "$EVIDENCE/list-dev-late.txt"
box root foblet status > "$EVIDENCE/status-other.txt"
grep -q -x 'user       other' "$EVIDENCE/status-other.txt"

step "Use keys" "With an SSH key entry in keys, apply sets up the signer for the user only and git signs when asked with -S, not otherwise."
box root ssh-keygen -q -t ed25519 -N verify-config-file-pass -f /root/verify-key
printf 'verify-config-file-pass\n' | box root sh -c 'foblet set verify-config-file-key --note-file /root/verify-key --secret-file -' > /dev/null
cfg 'user = "other"

[ssh]
keys = ["verify-config-file-key"]
'
box root foblet apply
pub=$(box root cut -d' ' -f1,2 /root/verify-key.pub)
test "$(box root cut -d' ' -f1,2 /etc/foblet/signing-key.pub)" = "$pub"
box root cat /etc/ssh/ssh_config.d/50-foblet.conf > "$EVIDENCE/ssh-config.txt"
grep -q -x 'Match localuser other' "$EVIDENCE/ssh-config.txt"
box other sh -c 'SSH_AUTH_SOCK=/run/foblet/ssh.sock ssh-add -L' > "$EVIDENCE/agent-other.txt"
grep -q -F "$pub" "$EVIDENCE/agent-other.txt"
if box dev sh -c 'SSH_AUTH_SOCK=/run/foblet/ssh.sock ssh-add -L' > "$EVIDENCE/agent-dev.txt" 2>&1; then echo "dev used the signer"; exit 1; fi
box root cat /etc/foblet/gitconfig > "$EVIDENCE/gitconfig-keys.txt"
grep -q 'program = /usr/local/lib/foblet/ssh-keygen' "$EVIDENCE/gitconfig-keys.txt"
grep -q 'signingkey = /etc/foblet/signing-key.pub' "$EVIDENCE/gitconfig-keys.txt"
if grep -q gpgsign "$EVIDENCE/gitconfig-keys.txt"; then echo "gpgsign is on without sign_commits"; exit 1; fi
commit '' > "$EVIDENCE/commit-plain.txt"
if grep -q '^gpgsig ' "$EVIDENCE/commit-plain.txt"; then echo "a plain commit was signed"; exit 1; fi
commit '-S' > "$EVIDENCE/commit-S.txt"
grep -q '^gpgsig -----BEGIN SSH SIGNATURE-----' "$EVIDENCE/commit-S.txt"

step "Sign every commit" "With sign_commits true, apply makes git sign every commit, with no -S."
cfg 'user = "other"

[ssh]
keys = ["verify-config-file-key"]
sign_commits = true
'
box root foblet apply
box root cat /etc/foblet/gitconfig > "$EVIDENCE/gitconfig-sign.txt"
grep -q -x '	gpgsign = true' "$EVIDENCE/gitconfig-sign.txt"
commit '' > "$EVIDENCE/commit-signed.txt"
grep -q '^gpgsig -----BEGIN SSH SIGNATURE-----' "$EVIDENCE/commit-signed.txt"

step "No keys" "With keys empty, apply takes the signer off the machine: no SSH config, signing key, ssh-keygen script or git signing, and commits are not signed."
cfg 'user = "other"

[ssh]
keys = []
'
box root foblet apply
box root sh -c 'test ! -e /etc/ssh/ssh_config.d/50-foblet.conf && test ! -e /etc/foblet/signing-key.pub && test ! -e /usr/local/lib/foblet/ssh-keygen'
box root cat /etc/foblet/gitconfig > "$EVIDENCE/gitconfig-none.txt"
if grep -q -e gpg -e signingkey "$EVIDENCE/gitconfig-none.txt"; then echo "git is still set up to sign"; exit 1; fi
commit '' > "$EVIDENCE/commit-none.txt"
if grep -q '^gpgsig ' "$EVIDENCE/commit-none.txt"; then echo "a commit was signed"; exit 1; fi

step "Refuse bad users" "A file with no user, or a user the machine does not have, is refused by apply, naming the file; the service keeps its user."
cfg '[ssh]
keys = []
'
refused no-user '"user" is missing'
cfg 'user = "verify-config-file-nosuch"
'
refused unknown-user 'user "verify-config-file-nosuch" does not exist on this machine'
box root foblet status > "$EVIDENCE/status-kept.txt"
grep -q -x 'user       other' "$EVIDENCE/status-kept.txt"

step "Refuse sign_commits without keys" "sign_commits true with an empty keys list is refused by apply; git stays as it was."
cfg 'user = "other"

[ssh]
keys = []
sign_commits = true
'
refused sign-no-keys '[ssh]: "sign_commits" needs a key in "keys"'
box root cat /etc/foblet/gitconfig > "$EVIDENCE/gitconfig-after-refusal.txt"
cmp "$EVIDENCE/gitconfig-none.txt" "$EVIDENCE/gitconfig-after-refusal.txt"

step "Refuse bad files" "A setting foblet does not know, and a file that is not TOML, are refused by apply, naming the file and the problem."
cfg 'user = "other"
verify_bogus = 1
'
refused unknown-setting 'unknown setting "verify_bogus"'
cfg 'user = "other'
refused broken-toml 'toml: line 1'
box root foblet status > "$EVIDENCE/status-kept2.txt"
grep -q -x 'user       other' "$EVIDENCE/status-kept2.txt"

step "Directory user" "A user that only the directory service knows (answered by id, not in /etc/passwd) is refused until id knows it, then accepted by apply."
cfg 'user = "verifyghost"
'
refused ghost-before 'user "verifyghost" does not exist on this machine'
box root sh -c 'printf "#!/bin/sh\n[ \"\$1 \$2\" = \"-u verifyghost\" ] && { echo 4242; exit 0; }\nexec /usr/bin/id \"\$@\"\n" > /usr/local/sbin/id; chmod 755 /usr/local/sbin/id'
box root foblet apply
box root foblet status > "$EVIDENCE/status-ghost.txt"
grep -q -x 'user       verifyghost' "$EVIDENCE/status-ghost.txt"
