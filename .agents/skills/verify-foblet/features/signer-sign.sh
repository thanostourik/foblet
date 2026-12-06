# Use foblet's signer for ssh, git push, signed commits and any program that wants an SSH agent, and see how it signs.
# touches: internal/signer/signer.go
# covers: ssh-agent SignWithFlags
# expects: the README's Using it section: the programs sign through foblet without a passphrase (README.md: ## Using it) -> Ssh through foblet, Signed commit, Another agent program
# expects: ssh and git push sign through foblet with no passphrase, though the key has one (README.md:   **`ssh`, `git push`, `scp`:** nothing to do. They sign through foblet with no passphrase.) -> Ssh through foblet
# expects: git commit -S signs through foblet, with sign_commits every commit is signed, and the user's own user.signingkey wins (README.md:   **Signed commits:** `git commit -S`, or every commit with `sign_commits = true`. To have GitHub or GitLab show them as verified, add `/etc/foblet/signing-key.pub` to your account as a signing key. If your own git config already sets `user.signingkey` to another key, yours wins: remove it to sign through foblet.) -> Signed commit, Own signing key wins, Sign every commit
# expects: another program signs through the agent when started with SSH_AUTH_SOCK=/run/foblet/ssh.sock (README.md:   **Another program that wants an SSH agent:** start it with `SSH_AUTH_SOCK=/run/foblet/ssh.sock`.) -> Another agent program
# expects: Sign signs with no flags, like a request for the key's own algorithm (internal/signer/signer.go: Sign) -> Sign default
# expects: a request for an RSA key with no flags is signed with ssh-rsa (internal/signer/signer.go: SignWithFlags) -> Sign RSA flags
# expects: the rsa-sha2-256 flag signs an RSA key with rsa-sha2-256 (internal/signer/signer.go: SignWithFlags) -> Sign RSA flags
# expects: the rsa-sha2-512 flag signs an RSA key with rsa-sha2-512 (internal/signer/signer.go: SignWithFlags) -> Sign RSA flags
# expects: with both RSA flags the rsa-sha2-512 flag wins (internal/signer/signer.go: SignWithFlags) -> Sign RSA flags
# expects: a key whose entry cannot be loaded is skipped and the next matching key signs (internal/signer/signer.go: SignWithFlags) -> Sign default, Sign RSA flags
# expects: a request for a key foblet does not hold fails (internal/signer/signer.go: SignWithFlags) -> Sign unknown key

ed=verify-signer-sign-ed broken=verify-signer-sign-broken rsa=verify-signer-sign-rsa
host=verify-signer-sign.example.com repo=verify-signer-sign-repo
sock=/run/foblet/ssh.sock
agent() { box dev env SSH_AUTH_SOCK=$sock "$@"; }
gitssh="ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR"
dgit() { box dev env GIT_SSH_COMMAND="$gitssh" git -C /home/dev/clone "$@"; }
config() { printf 'user = "dev"\n\n[ssh]\nkeys = ["%s", "%s", "%s"]\nsign_commits = %s\n' "$ed" "$broken" "$rsa" "$1" | box root sh -c 'cat > /etc/foblet/foblet.toml'; }

cleanup() { stub sh "grep -v verify-signer-sign /home/git/.ssh/authorized_keys > /tmp/verify-signer-sign-ak; cat /tmp/verify-signer-sign-ak > /home/git/.ssh/authorized_keys; rm -rf /tmp/verify-signer-sign-ak /home/git/$repo.git" > /dev/null 2>&1 || true; }
cleanup

step "Start box" "A box with a passphrase ed25519 key, a broken entry and an RSA key; the signer lists the two good keys."
box up > /dev/null
box dev sh -c 'mkdir -p /home/dev/keys && cd /home/dev/keys && ssh-keygen -q -t ed25519 -N verifypass -f ed -C ed && ssh-keygen -q -t rsa -b 2048 -N "" -f rsa -C rsa && ssh-keygen -q -t ed25519 -N "" -f extra -C extra && rm extra'
printf 'verifypass\n' | box root foblet set "$ed" --note-file /home/dev/keys/ed --secret-file - > /dev/null
printf 'x\n' | box root foblet set "$broken" --secret-file - > /dev/null
box root foblet set "$rsa" --note-file /home/dev/keys/rsa < /dev/null > /dev/null
config false
box root foblet apply > "$EVIDENCE/apply.txt" 2>&1
agent ssh-add -L > "$EVIDENCE/list.txt"
test "$(wc -l < "$EVIDENCE/list.txt")" -eq 2
ed_blob=$(awk -v n="$ed" '$3 == n {print $2}' "$EVIDENCE/list.txt")
rsa_blob=$(awk -v n="$rsa" '$3 == n {print $2}' "$EVIDENCE/list.txt")
test -n "$ed_blob"
test -n "$rsa_blob"

step "Sign default" "A sign request for the ed25519 key with no flags is signed with ssh-ed25519, though an unloadable entry comes before the RSA key in the list."
agent-raw dev sign "$ed_blob" 0 | tee "$EVIDENCE/sign-ed.txt"
grep -q -x 'reply 14 ssh-ed25519' "$EVIDENCE/sign-ed.txt"

step "Sign RSA flags" "Sign requests for the RSA key give ssh-rsa with no flags, rsa-sha2-256 with flag 2, rsa-sha2-512 with flag 4 and rsa-sha2-512 with both, skipping the broken entry before it."
agent-raw dev sign "$rsa_blob" 0 | tee "$EVIDENCE/sign-rsa-0.txt"
grep -q -x 'reply 14 ssh-rsa' "$EVIDENCE/sign-rsa-0.txt"
agent-raw dev sign "$rsa_blob" 2 | tee "$EVIDENCE/sign-rsa-2.txt"
grep -q -x 'reply 14 rsa-sha2-256' "$EVIDENCE/sign-rsa-2.txt"
agent-raw dev sign "$rsa_blob" 4 | tee "$EVIDENCE/sign-rsa-4.txt"
grep -q -x 'reply 14 rsa-sha2-512' "$EVIDENCE/sign-rsa-4.txt"
agent-raw dev sign "$rsa_blob" 6 | tee "$EVIDENCE/sign-rsa-6.txt"
grep -q -x 'reply 14 rsa-sha2-512' "$EVIDENCE/sign-rsa-6.txt"

step "Sign unknown key" "A sign request for a key foblet does not hold is answered with a failure (5)."
extra_blob=$(box dev cut -d' ' -f2 /home/dev/keys/extra.pub)
agent-raw dev sign "$extra_blob" 0 | tee "$EVIDENCE/sign-unknown.txt"
grep -q -x 'reply 5' "$EVIDENCE/sign-unknown.txt"

step "Ssh through foblet" "ssh logs in to the stub and git clones and pushes over SSH with the passphrase key, with nothing but the signer to sign."
stub ssh-key "$(sed -n 1p "$EVIDENCE/list.txt")"
stub ssh-repo "$repo"
box dev env GIT_SSH_COMMAND="$gitssh" git clone -q "git@$host:$repo.git" /home/dev/clone
test -f /home/dev/clone/README.md || box dev test -f /home/dev/clone/README.md
box dev git -C /home/dev/clone config user.name verify
box dev git -C /home/dev/clone config user.email verify@example.com
box dev sh -c 'echo pushed > /home/dev/clone/pushed.txt && git -C /home/dev/clone add pushed.txt && git -C /home/dev/clone commit -q -m pushed'
dgit push -q origin HEAD:main
stub sh "git -c safe.directory=\* -C /home/git/$repo.git log --format=%s main" | grep -q -x pushed
box dev sh -c "$gitssh git@$host" > "$EVIDENCE/ssh.txt" 2>&1 || true
grep -q 'Interactive git shell is not enabled' "$EVIDENCE/ssh.txt"

step "Signed commit" "git commit -S, with sign_commits off, signs through foblet with the first key and git verifies the signature."
box root cat /etc/foblet/signing-key.pub > "$EVIDENCE/signing-key.pub"
grep -q "^$(sed -n 1p "$EVIDENCE/list.txt" | cut -d' ' -f1,2) $ed\$" "$EVIDENCE/signing-key.pub"
printf 'verify@example.com %s\n' "$(cat "$EVIDENCE/signing-key.pub")" | box root sh -c 'cat > /home/dev/allowed && chmod 644 /home/dev/allowed'
if dgit cat-file -p HEAD | grep -q '^gpgsig '; then echo "an unsigned commit was signed"; exit 1; fi
dgit commit -q -S --allow-empty -m signed
dgit cat-file -p HEAD | grep -q '^gpgsig '
dgit -c gpg.ssh.allowedSignersFile=/home/dev/allowed verify-commit HEAD > "$EVIDENCE/verify.txt" 2>&1
grep -q 'Good "git" signature' "$EVIDENCE/verify.txt"

step "Own signing key wins" "With the user's own user.signingkey set to another key, git commit -S does not sign through foblet and fails; unsetting it signs again."
dgit config user.signingkey /home/dev/keys/extra.pub
if dgit commit -q -S --allow-empty -m own > "$EVIDENCE/own.txt" 2>&1; then exit 1; fi
grep -q 'No private key found for public key "/home/dev/keys/extra.pub"' "$EVIDENCE/own.txt"
dgit config --unset user.signingkey
dgit commit -q -S --allow-empty -m signed-again
dgit cat-file -p HEAD | grep -q '^gpgsig '

step "Sign every commit" "With sign_commits = true, a plain git commit is signed through foblet."
config true
box root foblet apply > "$EVIDENCE/apply2.txt" 2>&1
dgit commit -q --allow-empty -m every
dgit cat-file -p HEAD | grep -q '^gpgsig '
dgit -c gpg.ssh.allowedSignersFile=/home/dev/allowed verify-commit HEAD 2>&1 | grep -q 'Good "git" signature'

step "Another agent program" "ssh-keygen started with SSH_AUTH_SOCK=/run/foblet/ssh.sock signs a file with the key and the signature checks."
box dev sh -c 'echo verify-signer-sign-data > /home/dev/data.txt'
agent ssh-keygen -Y sign -n verify -f /home/dev/keys/rsa.pub /home/dev/data.txt > "$EVIDENCE/keygen.txt" 2>&1
box dev test -s /home/dev/data.txt.sig
box dev sh -c 'ssh-keygen -Y check-novalidate -n verify -s /home/dev/data.txt.sig < /home/dev/data.txt' > "$EVIDENCE/check.txt" 2>&1
grep -q 'Good "verify" signature' "$EVIDENCE/check.txt"
