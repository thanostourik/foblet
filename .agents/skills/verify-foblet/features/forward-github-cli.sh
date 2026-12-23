# Use the GitHub CLI (gh) through api.sock with a bearer module, so that gh works and never holds the token.
# touches: internal/api/api.go internal/module/module.go internal/activity/activity.go
# covers: api.sock request
# expects: a module of type bearer adds its entry's secret as a Bearer token to a request that names no login (internal/api/api.go: exchange) -> List and view, Call the API
# expects: gh signs in with a placeholder, and gh auth token prints the placeholder (internal/api/api.go: exchange) -> Sign gh in
# expects: gh creates pull requests and issues through the socket (internal/api/api.go: exchange) -> Create
# expects: a GET to a host that a bearer module's host redirected to is sent with no login (internal/api/api.go: exchange, internal/api/api.go: redirectedTo) -> Read a run's log, Download a release
# expects: a host is refused before a bearer module's host redirects to it (internal/api/api.go: route, internal/api/api.go: redirectedTo) -> Refuse other hosts
# expects: only GET and HEAD go to a host that was redirected to (internal/api/api.go: redirectedTo) -> Refuse a write to a download host
# expects: a host is refused again a minute after the redirect to it (internal/api/api.go: keepRedirect, internal/api/api.go: redirectedTo) -> Let a redirect end
# expects: a redirect of a basic module opens no host (internal/api/api.go: exchange) -> Refuse the redirect of a basic module
# expects: a host that was redirected to is refused again once the module is removed (internal/api/api.go: redirectedTo) -> Remove the module
# expects: a token that the service sends back is blanked out of its headers and body (internal/api/api.go: exchange) -> Hide the token
# expects: a request that got the token is logged with gh, the token's entry, the method, the url and the status, and one to a host that was redirected to is not logged (internal/api/api.go: ServeHTTP) -> Log the uses

p=verify-github-cli
token=github_pat_verify$(date +%s%N)
assets=release-assets.githubusercontent.com
logs=productionresultssa0.blob.core.windows.net
basic=$p-basic.example.com

cleanup() { stub forget "$basic" || true; box rm || true; }

ghrun() {
  local name=$1
  shift
  box dev gh "$@" > "$EVIDENCE/$name.txt" 2>&1 || { cat "$EVIDENCE/$name.txt"; return 1; }
}
has() { grep -q -F -- "$2" "$EVIDENCE/$1.txt" || { cat "$EVIDENCE/$1.txt"; echo "expected in $1: $2"; exit 1; }; }
refused() {
  local host=$1
  shift
  box dev curl -sS -w '\n%{http_code}\n' --unix-socket /run/foblet/api.sock "$@" "http://$host/x?sig=verify-signature" > "$EVIDENCE/refused.txt"
  has refused "foblet: no login to add for $host"
  test "$(tail -n 1 "$EVIDENCE/refused.txt")" = 400
}
redirect() { test "$(curlbox http://api.github.com/repos/octo/demo/releases/assets/7)" = 302; }
curlbox() { box dev curl -sS -o /dev/null -w '%{http_code}' --unix-socket /run/foblet/api.sock "$@"; }
# since: Docker gives a removed box's address to a later one
from_box() { stub requests "$1" | jq -c --arg ip "$ip" --arg since "$since" '[.[] | select(.from == $ip and .time > $since)]'; }

step "Start box" "A fresh box has the token in an entry, saved with a space after it, and gh installed with no login."
box up > /dev/null
since=$(date -u +%Y-%m-%dT%H:%M:%S.%N)
ip=$(box root hostname -I | tr -d ' \n')
stub github "$token"
printf '%s \n' "$token" | box root foblet set https://api.github.com --secret-file - > /dev/null
if box dev gh auth status > "$EVIDENCE/before.txt" 2>&1; then exit 1; fi

step "Refuse the redirect of a basic module" "A host that a basic module's host redirects to stays refused, as before."
printf 'verify-basic-password\n' | box root foblet set "https://$basic" --username verify --secret-file - > /dev/null
printf '[front]\nhosts = ["%s"]\nlogin = "https://%s"\ntype = "basic"\n' "$basic" "$basic" | box root sh -c 'cat > /root/plain.toml'
box root foblet module add /root/plain.toml
box dev curl -sS -o /dev/null --unix-socket /run/foblet/api.sock "http://$basic/x?status=302&location=https://$assets/x"
refused "$assets"

step "Add the module" "module add takes type bearer, and status and module list show it."
printf '[front]\nhosts = ["api.github.com", "uploads.github.com"]\nlogin = "https://api.github.com"\ntype = "bearer"\n' | box root sh -c 'cat > /root/github.toml'
box root foblet module add /root/github.toml
box dev foblet module list > "$EVIDENCE/module-list.txt"
has module-list 'bearer front login for api.github.com, uploads.github.com, with the entry https://api.github.com'
box dev foblet status > "$EVIDENCE/status.txt"
has status 'login entry https://api.github.com: loaded from store'

step "Sign gh in" "With the socket set, gh signs in with the word foblet as its token, and gh auth token prints that word."
box dev gh config set http_unix_socket /run/foblet/api.sock
echo foblet | box dev gh auth login --hostname github.com --with-token > "$EVIDENCE/login.txt" 2>&1 || { cat "$EVIDENCE/login.txt"; exit 1; }
ghrun auth-status auth status
has auth-status 'Logged in to github.com account verify-octocat'
ghrun auth-token auth token
test "$(cat "$EVIDENCE/auth-token.txt")" = foblet

step "Refuse other hosts" "Before GitHub redirects to it, a download host is refused, and so is any other host."
refused "$assets"
refused "$logs"
refused example.com

step "List and view" "gh lists and views pull requests and issues, finds the repository of a clone with an SSH address, and shows a pull request's checks and diff."
ghrun pr-list pr list -R octo/demo
has pr-list 'verify pull request'
box dev sh -c 'git init -q clone && cd clone && git remote add origin git@github.com:octo/demo.git && gh pr list' > "$EVIDENCE/pr-list-clone.txt"
has pr-list-clone 'verify pull request'
ghrun pr-view pr view 1 -R octo/demo
has pr-view 'verify pull body'
ghrun pr-checks pr checks 1 -R octo/demo
has pr-checks 'verify check'
ghrun pr-diff pr diff 1 -R octo/demo
has pr-diff '+# verify diff line'
ghrun issue-list issue list -R octo/demo
has issue-list 'verify issue'
ghrun issue-view issue view 2 -R octo/demo
has issue-view 'verify issue body'

step "Create" "gh creates a pull request and an issue, and prints their addresses."
ghrun pr-create pr create -R octo/demo --head topic --base main --title 'verify pull request' --body 'verify pull body'
has pr-create 'https://github.com/octo/demo/pull/1'
ghrun issue-create issue create -R octo/demo --title 'verify issue' --body 'verify issue body'
has issue-create 'https://github.com/octo/demo/issues/2'

step "Call the API" "gh api works for REST and GraphQL, and follows a redirect of a renamed repository on the same host with the login."
ghrun api-rest api user --jq .login
test "$(cat "$EVIDENCE/api-rest.txt")" = verify-octocat
ghrun api-graphql api graphql -f query='query Me { viewer { login } }' --jq .data.viewer.login
test "$(cat "$EVIDENCE/api-graphql.txt")" = verify-octocat
ghrun api-renamed api repos/octo/renamed --jq .full_name
test "$(cat "$EVIDENCE/api-renamed.txt")" = octo/demo

step "Read a run's log" "gh run view --log follows GitHub's redirect to the log storage, which gets no login."
ghrun run-log run view 5 --log -R octo/demo
has run-log 'verify log line'
from_box "$logs" | jq -e 'length > 0 and all(.[]; .headers.Authorization == null)' > /dev/null

step "Download a release" "gh release download fetches an asset and the source archive under its own name, from hosts that get no login."
ghrun release-download release download v1.0.0 -R octo/demo --dir /home/dev/assets
box dev cat assets/demo.txt | grep -q -x 'verify release asset'
ghrun release-archive release download v1.0.0 -R octo/demo --archive zip --dir /home/dev/archive
box dev test -s archive/demo-1.0.0.zip
for host in "$assets" codeload.github.com; do
  from_box "$host" | jq -e 'length > 0 and all(.[]; .headers.Authorization == null)' > /dev/null
done

step "Upload to a release" "gh release upload sends the file to uploads.github.com with the login."
box dev sh -c 'echo verify-upload-body > upload.txt'
ghrun release-upload release upload v1.0.0 upload.txt -R octo/demo
from_box uploads.github.com | jq -e --arg login "Bearer $token" '.[-1] | .headers.Authorization == [$login] and .body == "verify-upload-body\n"' > /dev/null

step "Refuse a write to a download host" "Right after GitHub redirects to a host, GET and HEAD go to it, and a POST is refused and not sent."
redirect
test "$(curlbox "http://$assets/x?sig=verify-signature")" = 200
test "$(curlbox -I "http://$assets/x?sig=verify-signature")" = 200
before=$(from_box "$assets" | jq length)
refused "$assets" -X POST -d x=1
test "$(from_box "$assets" | jq length)" -eq "$before"

step "Let a redirect end" "The host is refused again once the time to follow the redirect is over."
closed() { test "$(curlbox "http://$assets/x?sig=verify-signature")" = 400; }
wait_for 30 closed
refused "$assets"

step "Hide the token" "A token that GitHub sends back is x characters in the header and the body, a login that gh sends is replaced, and no command printed the token."
ghrun echo api -i stub/echo-login
has echo "\"token\":\"$(printf '%s' "$token" | tr -c '' x)\""
has echo "X-Stub-Login: Bearer $(printf '%s' "$token" | tr -c '' x)"
from_box api.github.com | jq -e --arg login "Bearer $token" 'length > 10 and all(.[]; .headers.Authorization == [$login])' > /dev/null
box dev grep -r . /home/dev > "$EVIDENCE/gh-files.txt"
if grep -r -l -F -- "$token" "$EVIDENCE"; then echo "the token was printed or saved"; exit 1; fi

step "Log the uses" "The journal has a line for a read, a redirect and an upload that got the token, none for the download and log hosts, and no token."
box root journalctl -u foblet -o cat --no-pager > "$EVIDENCE/journal.txt"
logged() { grep -q -x -E "INFO used program=gh pid=[0-9]+ front=https://api.github.com $1" "$EVIDENCE/journal.txt" || { echo "not logged: $1"; exit 1; }; }
logged 'method=GET url=https://api.github.com/user status=200'
logged 'method=POST url=https://api.github.com/graphql status=200'
logged 'method=GET url=https://api.github.com/repos/octo/demo/releases/assets/7 status=302'
logged 'method=POST url=https://uploads.github.com/repos/octo/demo/releases/9/assets status=201'
for text in "$assets" "$logs" codeload.github.com verify-signature "$token"; do
  if grep -F -- "$text" "$EVIDENCE/journal.txt"; then echo "the journal holds $text"; exit 1; fi
done

step "Remove the module" "Once the module is removed, the download host and GitHub itself are refused again."
redirect
test "$(curlbox "http://$assets/x?sig=verify-signature")" = 200
box root foblet module rm github
refused "$assets"
refused api.github.com
