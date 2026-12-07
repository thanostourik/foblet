# Send requests through local addresses and git through foblet: each gets the entry's login, a basic or a bearer one, and the caller's own login is dropped.
# touches: internal/address/address.go internal/forward/login.go internal/forward/relay.go
# covers: local address request
# expects: login says how the login is added: each address adds the kind it names (README.md:   `login`: how the login is added.) -> Basic login, Bearer login
# expects: basic sends the entry's username and secret as an HTTP Basic login (README.md:   `basic`: the entry's username and secret, as an HTTP Basic login.; internal/forward/login.go: RoundTrip) -> Basic login
# expects: bearer sends the entry's secret as a Bearer token, whatever its username (README.md:   `bearer`: the entry's secret, as a Bearer token.; internal/forward/login.go: RoundTrip) -> Bearer login
# expects: git = true makes git send every request for upstream to the local address, and local addresses are only for git (README.md:   `git`: must be `true`: local addresses are only for git. It makes git send every request for `upstream` to the local address. Other programs reach a service through the service socket.) -> Git over the address, Refuse git false
# expects: the address uses the entry whose address is the upstream, so one host under two upstreams uses two entries (README.md:   **Which entry an address uses.** The one whose address is `upstream`: in the example above, `https://gitlab.example.com`.) -> Basic login, Entry per upstream
# expects: git over HTTPS needs nothing: repos keep their remote URLs, with no stored token (README.md:   **git over HTTPS:** nothing to do. Repos keep their remote URLs. Remove the old token from `~/.git-credentials`.) -> Git over the address
# expects: git push of a pack over 1 MiB and git fetch work through the local address, and the service gets the pushed commit (README.md:   **git over HTTPS:** nothing to do. Repos keep their remote URLs. Remove the old token from `~/.git-credentials`.) -> Git push and fetch
# expects: the caller's Authorization and Cookie are dropped, so only the entry's login reaches the service (internal/address/address.go: addLogin, internal/forward/relay.go: Outgoing, outgoingHeader) -> Basic login
# expects: the caller's Forwarded, X-Forwarded-For, X-Forwarded-Host and X-Forwarded-Proto headers are dropped (internal/forward/relay.go: outgoingHeader) -> Basic login
# expects: a request goes to the upstream's host, with its path and query, and under the upstream's own path when it has one, escapes kept, an encoded slash at its end too, and an empty query kept (internal/address/address.go: addLogin, basePath) -> Basic login, Entry per upstream
# expects: the service is asked for plain answers, whatever the caller accepts (internal/address/address.go: addLogin, internal/forward/relay.go: outgoingHeader) -> Basic login
# expects: an error of the address is answered 502 with foblet's message (internal/address/address.go: New) -> Unreachable upstream, Missing entry
# expects: the login is blanked out of the answer when the service sends it back (internal/address/address.go: addLogin) -> Basic login, Bearer login
# expects: an upstream that cannot be reached is answered with "could not reach" and its host (internal/address/address.go: send) -> Unreachable upstream
# expects: an upstream that cannot be reached is answered at once, also to an upload that waits for 100 Continue (internal/forward/relay.go: Outgoing, Close) -> Unreachable upstream
# expects: the caller's body is not read once its request is over, even by a send still running (internal/forward/relay.go: Outgoing, Read) -> not driven: it needs the transport's writer to still be reading when the handler returns, a timing no step can arrange
# expects: a request for an address whose entry does not exist is refused with that error, and nothing is sent (internal/forward/login.go: RoundTrip, internal/address/address.go: addLogin) -> Missing entry

a=verify-forward-address-login.example.com
b=verify-forward-address-login-b.example.com
down=verify-forward-address-login-down.example.com
none=verify-forward-address-login-none.example.com
g=git-forward-address-login.example.com
repo=verify-forward-address-login-repo
gitsecret=verify-forward-address-login-gitsecret

cleanup() {
  for h in $a $b $down $none $g; do stub forget "$h" || true; done
  box rm || true
}

# the stub's last recorded request for a host
last() { stub requests "$1" | jq -c '.[-1]'; }
basic() { printf '%s' "$1:$2" | base64 -w0; }
saveentry() { printf '%s\n' "$3" | box root foblet set "$1" --username "$2" --secret-file - > /dev/null; }

step "Start box" "A box with seven addresses (basic, bearer, basic under a path, basic under a path ending in an encoded slash, git, one with no entry and one unreachable) and their entries, applied; each address answers."
cleanup
box up > /dev/null
saveentry "https://$a" verify-login-user verify-login-secret-1
saveentry "https://$b" verify-login-ignored verify-login-bearer-1
saveentry "https://$a/base" verify-login-base-user verify-login-base-secret-1
saveentry "https://$a/enc%2F" verify-login-enc-user verify-login-enc-secret-1
saveentry "https://$g" gituser "$gitsecret"
saveentry "https://$down:8443" verify-login-down-user verify-login-down-secret-1
stub git-host "$g" basic "gituser:$gitsecret"
stub git-repo "$g" "$repo"
box root sh -c 'cat >> /etc/foblet/foblet.toml' << EOF

[address.verify-login-basic]
upstream = "https://$a"
port = 7421
login = "basic"
git = true

[address.verify-login-bearer]
upstream = "https://$b"
port = 7422
login = "bearer"
git = true

[address.verify-login-path]
upstream = "https://$a/base"
port = 7423
login = "basic"
git = true

[address.verify-login-encoded]
upstream = "https://$a/enc%2F"
port = 7427
login = "basic"
git = true

[address.verify-login-git]
upstream = "https://$g"
port = 7424
login = "basic"
git = true

[address.verify-login-down]
upstream = "https://$down:8443"
port = 7425
login = "basic"
git = true

[address.verify-login-none]
upstream = "https://$none"
port = 7426
login = "basic"
git = true
EOF
box root foblet apply
for port in 7421 7422 7423 7425 7426 7427; do
  wait_for 10 box dev curl -s -o /dev/null http://127.0.0.1:$port/
done

step "Basic login" "A request with its own Authorization, Cookie and Accept-Encoding, through the basic address, reaches the upstream with the entry's Basic login, no Cookie, plain encoding and the same path and query; the answer has the login blanked out."
box dev curl -s -f -H 'Authorization: Bearer verify-caller-token-1' -H 'Cookie: verify=caller' -H 'Accept-Encoding: gzip' \
  -H 'Forwarded: for=192.0.2.1' -H 'X-Forwarded-For: 192.0.2.1' -H 'X-Forwarded-Host: evil.example.com' -H 'X-Forwarded-Proto: http' "http://127.0.0.1:7421/a/b?q=1" > "$EVIDENCE/basic-answer.json"
last "$a" > "$EVIDENCE/basic-seen.json"
jq -e '[.headers | keys[] | select(. == "Forwarded" or startswith("X-Forwarded-"))] | length == 0' "$EVIDENCE/basic-seen.json" > /dev/null
box dev curl -s -f -o /dev/null --request-target "/empty?" "http://127.0.0.1:7421/"
last "$a" | jq -e '.path == "/empty?"' > /dev/null
jq -e --arg v "Basic $(basic verify-login-user verify-login-secret-1)" '.path == "/a/b?q=1" and .headers.Authorization == [$v] and (.headers | has("Cookie") | not) and .headers["Accept-Encoding"] == ["identity"]' "$EVIDENCE/basic-seen.json" > /dev/null
jq -e '.host == "'"$a"'" and .path == "/a/b" and .query == "q=1" and (.headers.Authorization[0] | test("^Basic x+$"))' "$EVIDENCE/basic-answer.json" > /dev/null
if grep -q -e verify-login-secret-1 -e "$(basic verify-login-user verify-login-secret-1)" "$EVIDENCE/basic-answer.json"; then exit 1; fi

step "Bearer login" "A request through the bearer address, whose entry also has a username, reaches the upstream with only the secret as a Bearer token; the answer has it blanked out."
box dev curl -s -f -H 'Authorization: Basic dmVyaWZ5OmNhbGxlcg==' "http://127.0.0.1:7422/t" > "$EVIDENCE/bearer-answer.json"
last "$b" > "$EVIDENCE/bearer-seen.json"
jq -e '.path == "/t" and .headers.Authorization == ["Bearer verify-login-bearer-1"]' "$EVIDENCE/bearer-seen.json" > /dev/null
jq -e '.headers.Authorization[0] | test("^Bearer x+$")' "$EVIDENCE/bearer-answer.json" > /dev/null
if grep -q verify-login-bearer-1 "$EVIDENCE/bearer-answer.json"; then exit 1; fi

step "Entry per upstream" "An address whose upstream has a path uses the entry of that upstream, not the host's, and sends the request under that path, with its escapes and an encoded slash at its end kept."
box dev curl -s -f "http://127.0.0.1:7423/a/b" > "$EVIDENCE/path-answer.json"
last "$a" > "$EVIDENCE/path-seen.json"
jq -e --arg v "Basic $(basic verify-login-base-user verify-login-base-secret-1)" '.path == "/base/a/b" and .headers.Authorization == [$v]' "$EVIDENCE/path-seen.json" > /dev/null
jq -e '.path == "/base/a/b"' "$EVIDENCE/path-answer.json" > /dev/null
box dev curl -s -f "http://127.0.0.1:7427/x%2Fy/z" > "$EVIDENCE/encoded-answer.json"
last "$a" > "$EVIDENCE/encoded-seen.json"
jq -e --arg v "Basic $(basic verify-login-enc-user verify-login-enc-secret-1)" '.path == "/enc%2F/x%2Fy/z" and .headers.Authorization == [$v]' "$EVIDENCE/encoded-seen.json" > /dev/null

step "Git over the address" "git ls-remote and git clone of the service's own https URL, as the configured user with no stored token, work through the local address with the entry's login, and the clone keeps its https remote URL."
box dev test ! -e /home/dev/.git-credentials
box dev git config --get "url.http://127.0.0.1:7424/.insteadof" > "$EVIDENCE/insteadof.txt"
grep -q -x "https://$g/" "$EVIDENCE/insteadof.txt"
box dev git ls-remote "https://$g/$repo.git" > "$EVIDENCE/ls-remote.txt"
grep -q 'refs/heads/main$' "$EVIDENCE/ls-remote.txt"
last "$g" > "$EVIDENCE/git-seen.json"
jq -e --arg v "Basic $(basic gituser "$gitsecret")" '.path | endswith("/git-upload-pack")' "$EVIDENCE/git-seen.json" > /dev/null
jq -e --arg v "Basic $(basic gituser "$gitsecret")" '.headers.Authorization == [$v]' "$EVIDENCE/git-seen.json" > /dev/null
box dev sh -c "cd /tmp && rm -rf verify-login-clone && git clone -q https://$g/$repo.git verify-login-clone && git -C verify-login-clone config remote.origin.url" > "$EVIDENCE/remote-url.txt"
grep -q -x "https://$g/$repo.git" "$EVIDENCE/remote-url.txt"
box dev test -f /tmp/verify-login-clone/README.md

step "Git push and fetch" "A commit with a 2 MiB file pushed from the clone to a new branch arrives at the service, and a fetch into a second clone made before the push brings the commit and the file."
box dev sh -c "cd /tmp && rm -rf verify-login-fetch && git clone -q https://$g/$repo.git verify-login-fetch"
box dev sh -c 'cd /tmp/verify-login-clone && head -c 2097152 /dev/urandom > big.bin && git add big.bin &&
  git -c user.name=verify -c user.email=verify@example.com -c commit.gpgsign=false commit -q -m verify-push &&
  git push -q origin HEAD:refs/heads/verify-push && git rev-parse HEAD' > "$EVIDENCE/push-head.txt"
stub sh "git -c safe.directory=\* --git-dir=/data/git/$g/$repo.git rev-parse refs/heads/verify-push" > "$EVIDENCE/push-server.txt"
test "$(cat "$EVIDENCE/push-server.txt")" = "$(cat "$EVIDENCE/push-head.txt")"
stub requests "$g" | jq -e 'any(.[]; .method == "POST" and (.path | endswith("/git-receive-pack")))' > /dev/null
box dev sh -c 'cd /tmp/verify-login-fetch && git fetch -q origin && git rev-parse refs/remotes/origin/verify-push && git cat-file -s refs/remotes/origin/verify-push:big.bin' > "$EVIDENCE/fetch-head.txt"
test "$(sed -n 1p "$EVIDENCE/fetch-head.txt")" = "$(cat "$EVIDENCE/push-head.txt")"
test "$(sed -n 2p "$EVIDENCE/fetch-head.txt")" = 2097152

step "Unreachable upstream" "An upstream whose port nothing listens on is answered 502 with foblet's could-not-reach message naming the host, also at once to a chunked upload that waits for 100 Continue."
out=$(box dev curl -s -w '\n%{http_code}' http://127.0.0.1:7425/x)
printf '%s\n' "${out%$'\n'*}" > "$EVIDENCE/down.txt"
test "${out##*$'\n'}" = 502
grep -q "^foblet: could not reach $down:8443" "$EVIDENCE/down.txt"
box dev sh -c 'head -c 1048576 /dev/zero > /tmp/verify-login-upload.bin'
out=$(box dev curl -s --max-time 15 --expect100-timeout 30 -H 'Expect: 100-continue' -H 'Transfer-Encoding: chunked' --data-binary @/tmp/verify-login-upload.bin -w '\n%{http_code} %{time_total}' http://127.0.0.1:7425/upload) || true
printf '%s\n' "$out" > "$EVIDENCE/down-upload.txt"
read -r code seconds <<< "${out##*$'\n'}"
test "$code" = 502
test "${seconds%.*}" -lt 10

step "Missing entry" "An address with no entry for its upstream is answered 502 with foblet's no-entry message, and the stub gets no request."
out=$(box dev curl -s -w '\n%{http_code}' http://127.0.0.1:7426/x)
printf '%s\n' "${out%$'\n'*}" > "$EVIDENCE/none.txt"
test "${out##*$'\n'}" = 502
grep -q -F "foblet: no entry for \"https://$none\" in the store, and Passbolt is not connected" "$EVIDENCE/none.txt"
test "$(stub requests "$none" | jq length)" -eq 0

step "Refuse git false" "A config whose address says git = false is refused by apply with a message that local addresses are only for git."
box root sed -i '/^upstream = "https:\/\/'"$g"'"$/,/^git = true$/ s/^git = true$/git = false/' /etc/foblet/foblet.toml
rc=0
box root foblet apply > "$EVIDENCE/apply-git-false.txt" 2>&1 || rc=$?
test "$rc" -ne 0
grep -q 'local addresses are only for git: add git = true' "$EVIDENCE/apply-git-false.txt"
