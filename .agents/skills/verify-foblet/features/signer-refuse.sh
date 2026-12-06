# See that foblet's signer refuses to add, remove, lock or extend its keys, and refuses every user but the configured one.
# touches: internal/signer/signer.go
# covers: ssh-agent Add, ssh-agent Remove, ssh-agent RemoveAll, ssh-agent Lock, ssh-agent Unlock, ssh-agent Extension
# expects: the signer lists its keys and refuses to add or remove keys (README.md:   **The signer.** An SSH agent at `/run/foblet/ssh.sock`. It lists its keys and signs with them. It never hands a key out, and it refuses to add or remove keys.) -> Refuse add, Refuse remove, Refuse remove all
# expects: only the configured user may use the signer, the service socket and the local addresses, and a page in the browser is refused (README.md:   **One user.** Only the user named in the config file may use the signer, the service socket and the local addresses. Any other Linux user on the machine is refused. A page in that user's browser is refused too: a local address is for programs, and a browser cannot reach a socket file.) -> Refuse other users at the signer, Refuse other user at the sockets, Refuse a browser page
# expects: the limits of foblet hold for another Linux user: the git settings reach them, and git and the signer refuse them (README.md: ## Limits) -> Other user's git
# expects: the git settings are system-wide and refuse another user's git: a request to a git = true host is refused, a signed commit fails, their own config wins, and the ssh setting is the configured user's only (README.md:   **The git settings are system-wide, so they also reach other Linux users on the machine.** git sends their requests for a `git = true` host to the local address, which refuses them. With `sign_commits = true` their commits fail, because git tries to sign with a key they cannot use. A user's own git config wins over both. On a machine that other people use git on, leave `sign_commits` off and add no local address, or have them set their own. The `ssh` setting is for the configured user only.) -> Other user's git, Other user's own config wins
# expects: adding a key is refused (internal/signer/signer.go: Add) -> Refuse add
# expects: removing a key is refused (internal/signer/signer.go: Remove) -> Refuse remove
# expects: removing all keys is refused (internal/signer/signer.go: RemoveAll) -> Refuse remove all
# expects: locking the agent is refused (internal/signer/signer.go: Lock) -> Refuse lock
# expects: unlocking the agent is refused (internal/signer/signer.go: Unlock) -> Refuse unlock
# expects: an agent extension is refused with a failure answer (internal/signer/signer.go: Extension) -> Refuse extension
# expects: a connection from any user but the configured one is closed and logged (internal/signer/signer.go: Serve) -> Refuse other users at the signer

key=verify-signer-refuse-key
host=git-verify-signer-refuse.example.com
sock=/run/foblet/ssh.sock
agent() { box dev env SSH_AUTH_SOCK=$sock "$@"; }

step "Start box" "A box with one key entry, sign_commits and a git address; the signer lists the key."
box up > /dev/null
box dev sh -c 'mkdir -p /home/dev/keys && cd /home/dev/keys && ssh-keygen -q -t ed25519 -N "" -f key -C key && ssh-keygen -q -t ed25519 -N "" -f extra -C extra'
box root foblet set "$key" --note-file /home/dev/keys/key < /dev/null > /dev/null
printf 'user = "dev"\n\n[ssh]\nkeys = ["%s"]\nsign_commits = true\n\n[address.verify-signer-refuse]\nupstream = "https://%s"\nport = 7412\nlogin = "basic"\ngit = true\n' "$key" "$host" | box root sh -c 'cat > /etc/foblet/foblet.toml'
box root foblet apply > "$EVIDENCE/apply.txt" 2>&1
agent ssh-add -L > "$EVIDENCE/list.txt"
test "$(wc -l < "$EVIDENCE/list.txt")" -eq 1
grep -q " $key\$" "$EVIDENCE/list.txt"

step "Refuse add" "ssh-add of a key file is refused by the agent, and the list still holds one key."
if agent ssh-add /home/dev/keys/extra > "$EVIDENCE/add.txt" 2>&1; then exit 1; fi
grep -q 'agent refused operation' "$EVIDENCE/add.txt"
test "$(agent ssh-add -L | wc -l)" -eq 1

step "Refuse remove" "ssh-add -d of the key is refused, and the key is still listed."
if agent ssh-add -d /home/dev/keys/key.pub > "$EVIDENCE/remove.txt" 2>&1; then exit 1; fi
grep -q 'agent refused operation' "$EVIDENCE/remove.txt"
agent ssh-add -L | grep -q " $key\$"

step "Refuse remove all" "ssh-add -D is refused, and the key is still listed."
if agent ssh-add -D > "$EVIDENCE/remove-all.txt" 2>&1; then exit 1; fi
grep -q 'Failed to remove all identities' "$EVIDENCE/remove-all.txt"
agent ssh-add -L | grep -q " $key\$"

step "Refuse lock" "ssh-add -x is refused by the agent."
if printf 'pw\npw\n' | agent ssh-add -x > "$EVIDENCE/lock.txt" 2>&1; then exit 1; fi
grep -q 'Failed to lock agent: agent refused operation' "$EVIDENCE/lock.txt"

step "Refuse unlock" "ssh-add -X is refused by the agent, and the keys are still listed."
if printf 'pw\n' | agent ssh-add -X > "$EVIDENCE/unlock.txt" 2>&1; then exit 1; fi
grep -q 'Failed to unlock agent: agent refused operation' "$EVIDENCE/unlock.txt"
agent ssh-add -L | grep -q " $key\$"

step "Refuse extension" "An extension request is answered with SSH_AGENT_FAILURE (5)."
agent-raw dev ext verify-signer-refuse@example.com | tee "$EVIDENCE/extension.txt"
grep -q -x 'reply 5' "$EVIDENCE/extension.txt"

step "Refuse other users at the signer" "Another Linux user and root get no answer from the signer, and the service logs both refusals."
if box other env SSH_AUTH_SOCK=$sock ssh-add -L > "$EVIDENCE/other-list.txt" 2>&1; then exit 1; fi
if agent-raw other ext x@example.com > "$EVIDENCE/other-raw.txt" 2>&1; then exit 1; fi
grep -q 'no reply' "$EVIDENCE/other-raw.txt"
if box root env SSH_AUTH_SOCK=$sock ssh-add -L > "$EVIDENCE/root-list.txt" 2>&1; then exit 1; fi
wait_for 10 bash -c "box root journalctl -u foblet -o cat | grep -q 'signer: refused a connection from user id 1001'"
box root journalctl -u foblet -o cat > "$EVIDENCE/journal.txt"
grep -q 'signer: refused a connection from user id 1001' "$EVIDENCE/journal.txt"
grep -q 'signer: refused a connection from user id 0' "$EVIDENCE/journal.txt"
agent ssh-add -L | grep -q " $key\$"

step "Refuse other user at the sockets" "Another user is refused at the service socket and at the local address."
box other curl -sS -m 10 -w '\n%{http_code}' --unix-socket /run/foblet/api.sock http://localhost/ > "$EVIDENCE/other-api.txt"
test "$(tail -n 1 "$EVIDENCE/other-api.txt")" = 403
box other curl -sS -m 10 -w '\n%{http_code}' "http://127.0.0.1:7412/x.git/info/refs" > "$EVIDENCE/other-address.txt"
test "$(tail -n 1 "$EVIDENCE/other-address.txt")" = 403
grep -q 'foblet: only the user "dev" may use this address' "$EVIDENCE/other-address.txt"

step "Refuse a browser page" "A request with an Origin header, as a page in the user's browser sends, is refused at the local address even for the configured user."
box dev curl -sS -m 10 -w '\n%{http_code}' -H 'Origin: https://evil.example.com' "http://127.0.0.1:7412/x.git/info/refs" > "$EVIDENCE/browser.txt"
test "$(tail -n 1 "$EVIDENCE/browser.txt")" = 403
grep -q 'foblet: a local address is for programs, not for pages in a browser' "$EVIDENCE/browser.txt"

step "Other user's git" "With the system-wide git settings, another user's clone of the git = true host is refused and their commit fails to sign."
if box other git clone "https://$host/x.git" /home/other/clone > "$EVIDENCE/other-clone.txt" 2>&1; then exit 1; fi
grep -q 'foblet: only the user "dev" may use this address' "$EVIDENCE/other-clone.txt"
box other sh -c 'git init -q /home/other/repo'
if box other git -C /home/other/repo -c user.name=other -c user.email=other@example.com commit --allow-empty -m refused > "$EVIDENCE/other-commit.txt" 2>&1; then exit 1; fi
grep -q 'No private key found for public key "/etc/foblet/signing-key.pub"' "$EVIDENCE/other-commit.txt"
grep -q 'failed to write commit object' "$EVIDENCE/other-commit.txt"

step "Other user's own config wins" "The other user's own git config turns signing off and their commit works; ssh -G shows the signer socket for dev only."
box other git config --global commit.gpgsign false
box other git -C /home/other/repo -c user.name=other -c user.email=other@example.com commit --allow-empty -m allowed > /dev/null
box other git -C /home/other/repo log --format=%s -1 | grep -q -x allowed
box dev ssh -G verify-signer-refuse.example.com | grep -q -i "^identityagent $sock\$"
box other ssh -G verify-signer-refuse.example.com > "$EVIDENCE/other-ssh-g.txt"
if grep -q -i "$sock" "$EVIDENCE/other-ssh-g.txt"; then exit 1; fi
