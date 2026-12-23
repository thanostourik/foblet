# Log in to a self-hosted Jira with a session kept in the service, see issues with foblet jira view, and be refused a program's own login.
# touches: internal/forward/jira.go
# covers: foblet jira view, foblet jira create, foblet jira link, foblet jira comment, foblet jira attachment upload, foblet jira api
# expects: view shows one issue with its links, attachments and comments (internal/cli/jira.go: view) -> View issue
# expects: a self-hosted Jira is logged in with a session from the entry's username and password, and the session stays in the service (internal/forward/jira.go: jiraKind, internal/forward/jira.go: RoundTrip, internal/forward/jira.go: ensureSession, internal/forward/jira.go: current, internal/forward/jira.go: login, internal/forward/jira.go: postLogin) -> View issue
# expects: a program's own login or logout at /rest/auth/1/session or latest is refused, and neither ends the session nor counts as a failed login (internal/forward/jira.go: RoundTrip, internal/forward/jira.go: changesJira) -> Refuse own login
# expects: creating a Jira token is refused, with any version and spelling of the path and any login, and Jira never gets the request (internal/forward/relay.go: Exchange, internal/forward/jira.go: changesJira, isJiraResource) -> Refuse new token
# expects: a host behind a front login gets that login too (internal/api/api.go: exchange) -> Front login
# expects: a request for an address with no entry is refused (internal/forward/jira.go: RoundTrip) -> No entry
# expects: a login Jira rejects with 401 says so, and is not tried again until the entry changes, whatever the address is spelled like (internal/forward/jira.go: login, internal/forward/jira.go: postLogin, internal/forward/jira.go: jiraKind) -> Wrong password
# expects: once the entry changes, the login is tried again and a good one clears the pause (internal/forward/jira.go: login, internal/forward/jira.go: ensureSession) -> Entry fixed
# expects: a login Jira refuses with 403 says it may be a CAPTCHA (internal/forward/jira.go: postLogin) -> Forbidden login
# expects: any other failed login says so and is not tried again for a minute (internal/forward/jira.go: login, internal/forward/jira.go: postLogin) -> Failed login pause
# expects: a login is tried again once the pause has passed (internal/forward/jira.go: login) -> Failed login pause
# expects: a login that returns no session cookie, or only the xsrf token, is an error (internal/forward/jira.go: postLogin, internal/forward/jira.go: hasSessionCookie) -> No session cookie
# expects: a session cookie the login also clears does not count (internal/forward/jira.go: postLogin, internal/forward/jira.go: cleared) -> No session cookie
# expects: a request that waited while its entry changed is refused instead of logging in with the old password (internal/forward/jira.go: ensureSession) -> Entry changed while waiting
# expects: a request whose caller gave up while waiting for a login stops (internal/forward/jira.go: ensureSession) -> Caller gave up

host=jira-session-login.example.com
bad=jira-session-login-bad.example.com
forbid=jira-session-login-403.example.com
none=jira-session-login-none.example.com
xsrf=jira-session-login-xsrf.example.com
cleared=jira-session-login-clr.example.com
front=jira-session-login-front.example.com
noentry=jira-session-login-noentry.example.com
race=jira-session-login-race.example.com
gaveup=jira-session-login-gaveup.example.com

cleanup() { for h in "$host" "$bad" "$forbid" "$none" "$xsrf" "$cleared" "$front" "$noentry" "$race" "$gaveup"; do stub forget "$h" || true; done; }
j() { box dev foblet jira --url "https://$host" "$@"; }
at() { local h=$1; shift; box dev foblet jira --url "https://$h" "$@"; }
entry() { printf '%s\n' "$3" | box root foblet set "https://$1" --username "$2" --secret-file - > /dev/null; }
state() { stub jira-state "$1"; }
posts() { stub requests "$1" | jq '[.[] | select(.method == "POST" and (.path | test("/rest/auth/")))] | length'; }

step "View issue" "The first foblet jira call logs in once; two linked issues, a comment and an attachment all show in view, and later calls reuse the session."
cleanup
box up > /dev/null
jira-entry "$host" verify-login-user verify-login-pass
a=$(j --json create --project VER --type Task --summary verify-login-first | jq -r .key)
b=$(j --json create --project VER --type Task --summary verify-login-second | jq -r .key)
j link "$a" Blocks "$b" > /dev/null
j comment "$a" 'verify login comment' > /dev/null
printf 'verify login attachment\n' | box dev sh -c 'cat > /home/dev/verify-login.txt'
j attachment upload "$a" /home/dev/verify-login.txt > /dev/null
j view "$a" | tee "$EVIDENCE/view.txt"
grep -q "^$a  verify-login-first" "$EVIDENCE/view.txt"
grep -q "blocks .*$b" "$EVIDENCE/view.txt"
grep -q 'verify-login.txt' "$EVIDENCE/view.txt"
grep -q 'verify login comment' "$EVIDENCE/view.txt"
state "$host" > "$EVIDENCE/state.json"
jq -e '.logins == 1 and .failed == 0 and .sessions == 1' "$EVIDENCE/state.json" > /dev/null

step "Refuse own login" "A program's own login (version 1 or latest) and logout at the session address are refused; Jira sees no failed login and the session still works."
if j api --data '{"username":"verify-login-user","password":"nope"}' POST /rest/auth/1/session > "$EVIDENCE/own-login.txt" 2>&1; then exit 1; fi
grep -q 'keeps its own Jira session' "$EVIDENCE/own-login.txt"
if j api --data '{"username":"verify-login-user","password":"nope"}' POST /rest/auth/latest/session > "$EVIDENCE/own-login-latest.txt" 2>&1; then exit 1; fi
grep -q 'keeps its own Jira session' "$EVIDENCE/own-login-latest.txt"
if j api DELETE /rest/auth/1/session.json > "$EVIDENCE/own-logout-json.txt" 2>&1; then exit 1; fi
grep -q 'keeps its own Jira session' "$EVIDENCE/own-logout-json.txt"
n=0
for path in /rest/auth/1/session%3Bx=%2Fy /rest/auth/latest/session%3bx=%5cy '/rest%3B%2Fauth/1/session;x=%5Cy' '/rest;x=%2Fauth/1/session;y=%5Cz'; do
  n=$((n + 1))
  box dev curl -s -i --max-time 10 --unix-socket /run/foblet/api.sock -X DELETE -H 'Foblet-Login: jira' -H "Foblet-Address: https://$host" "http://$host$path" > "$EVIDENCE/own-logout-encoded$n.txt"
  grep -q 'keeps its own Jira session' "$EVIDENCE/own-logout-encoded$n.txt"
done
stub requests "$host" | jq -e 'all(.[]; .method != "DELETE")' > /dev/null
if j api DELETE /rest/auth/1/session > "$EVIDENCE/own-logout.txt" 2>&1; then exit 1; fi
grep -q 'keeps its own Jira session' "$EVIDENCE/own-logout.txt"
j api GET /rest/api/2/myself | jq -e '.name == "verify-login-user"' > /dev/null
state "$host" | jq -e '.logins == 1 and .failed == 0 and .sessions == 1' > /dev/null

step "Refuse new token" "Creating a Jira token is refused in every spelling of the path that Jira takes, also with the basic and bearer logins; listing the tokens, a path that only resembles it and another path with an encoded semicolon are forwarded."
n=0
for path in /rest/pat/latest/tokens /rest/pat/1.0/tokens /REST/pat/latest/Tokens/ '//rest/pat/latest;x=1/tokens;y=2' /rest/pat/latest/tokens.json /rest/pat/latest/tokens.json/ '/rest/pat/latest/tokens.json;x=1.2' /rest/pat/latest/tokens/.json '/rest/pat/latest/tokens;x=%2Fy' '/rest/pat/latest/tokens;x=%5Cy' /rest/pat/latest/tokens%3Bx=%2Fy /rest/pat/latest/tokens%3bx=%5cy '/rest%3B%2Fpat/latest/tokens;x=%5Cy' '/rest;x=%2Fpat/latest/tokens;y=%5Cz' '/rest;x=%2Fpat%2Flatest%2Ftokens' /rest/pat/latest/%74okens; do
  for login in jira basic bearer; do
    n=$((n + 1))
    box dev curl -s -i --max-time 10 --path-as-is --unix-socket /run/foblet/api.sock -H "Foblet-Login: $login" -H "Foblet-Address: https://$host" -H 'Content-Type: application/json' --data '{"name":"verify"}' "http://$host$path" > "$EVIDENCE/token$n.txt"
    head -n 1 "$EVIDENCE/token$n.txt" | grep -q ' 502 '
    grep -q 'foblet: creating a Jira token is not forwarded' "$EVIDENCE/token$n.txt"
  done
done
stub requests "$host" | jq -e 'all(.[]; .method != "POST" or (.path | test("pat(/|%2f)"; "i") | not))' > /dev/null
j api GET /rest/pat/latest/tokens > "$EVIDENCE/token-list.txt" 2>&1 || true
stub requests "$host" | jq -e 'any(.[]; .method == "GET" and .path == "/rest/pat/latest/tokens")' > /dev/null
j api PUT /files/rest.client/pat.tests/v1/tokens.go > "$EVIDENCE/token-like.txt" 2>&1 || true
stub requests "$host" | jq -e 'any(.[]; .method == "PUT" and .path == "/files/rest.client/pat.tests/v1/tokens.go")' > /dev/null
box dev curl -s -i --max-time 10 --unix-socket /run/foblet/api.sock -X PUT -H 'Foblet-Login: jira' -H "Foblet-Address: https://$host" --data '1' "http://$host/rest/api/2/issue/$a/properties/x%3By%2Fz" > "$EVIDENCE/encoded-semicolon.txt"
stub requests "$host" | jq -e --arg p "/rest/api/2/issue/$a/properties/x%3By%2Fz" 'any(.[]; .method == "PUT" and .path == $p)' > /dev/null

step "Front login" "A Jira behind a front login is reached with the front login as well as the session."
jira-entry "$front" verify-login-user verify-login-pass verify-front-user:verify-front-pass
at "$front" api GET /rest/api/2/myself | tee "$EVIDENCE/front.json"
jq -e '.name == "verify-login-user"' "$EVIDENCE/front.json" > /dev/null
state "$front" | jq -e '.logins == 1' > /dev/null

step "No entry" "A Jira address with no entry is refused, with nothing sent to Jira."
if at "$noentry" api GET /rest/api/2/myself > "$EVIDENCE/no-entry.txt" 2>&1; then exit 1; fi
cat "$EVIDENCE/no-entry.txt"
grep -q -i 'no entry' "$EVIDENCE/no-entry.txt"

step "Wrong password" "A wrong password is rejected once; the next call, also with the address spelled in capitals, repeats the answer without another login."
stub jira "$bad" '{"users":{"verify-login-user":"verify-login-right"}}'
entry "$bad" verify-login-user verify-login-wrong
if at "$bad" api GET /rest/api/2/myself > "$EVIDENCE/wrong-1.txt" 2>&1; then exit 1; fi
grep -q "rejected the login: check the entry for https://$bad" "$EVIDENCE/wrong-1.txt"
grep -q 'not tried again until that entry changes, or for an hour' "$EVIDENCE/wrong-1.txt"
if box dev foblet jira --url "https://JIRA-SESSION-LOGIN-BAD.example.com/" api GET /rest/api/2/myself > "$EVIDENCE/wrong-2.txt" 2>&1; then exit 1; fi
grep -q 'not tried again until that entry changes, or for an hour' "$EVIDENCE/wrong-2.txt"
state "$bad" | jq -e '.failed == 1 and .logins == 0' > /dev/null

step "Entry fixed" "With the entry's password corrected, the next call logs in at once, past the pause."
entry "$bad" verify-login-user verify-login-right
at "$bad" api GET /rest/api/2/myself | tee "$EVIDENCE/fixed.json"
jq -e '.name == "verify-login-user"' "$EVIDENCE/fixed.json" > /dev/null
state "$bad" | jq -e '.failed == 1 and .logins == 1' > /dev/null

step "Forbidden login" "A login Jira refuses with 403 is reported as such, with the hint about a CAPTCHA."
stub jira "$forbid" '{"users":{"verify-login-user":"verify-login-pass"},"loginMode":"forbidden"}'
entry "$forbid" verify-login-user verify-login-pass
if at "$forbid" api GET /rest/api/2/myself > "$EVIDENCE/forbidden.txt" 2>&1; then exit 1; fi
grep -q 'refused the login (403)' "$EVIDENCE/forbidden.txt"
grep -q 'CAPTCHA' "$EVIDENCE/forbidden.txt"
grep -q 'sign in once in a browser' "$EVIDENCE/forbidden.txt"

step "Failed login pause" "A login that fails otherwise (a host Jira has not set up answers 404) is reported with its code and not tried again for a minute, then tried again after the pause."
entry "$none" verify-login-user verify-login-pass
if at "$none" api GET /rest/api/2/myself > "$EVIDENCE/none-1.txt" 2>&1; then exit 1; fi
grep -q "the login at $none failed (404)" "$EVIDENCE/none-1.txt"
grep -q 'not tried again for a minute' "$EVIDENCE/none-1.txt"
if at "$none" api GET /rest/api/2/myself > "$EVIDENCE/none-2.txt" 2>&1; then exit 1; fi
grep -q 'not tried again for a minute' "$EVIDENCE/none-2.txt"
test "$(posts "$none")" -eq 1
retried() { at "$none" api GET /rest/api/2/myself > /dev/null 2>&1 || true; test "$(posts "$none")" -ge 2; }
wait_for 20 retried

step "No session cookie" "A login that answers 200 with only the xsrf token, or with a session cookie it clears again, is an error saying no session cookie came back."
stub jira "$xsrf" '{"users":{"verify-login-user":"verify-login-pass"},"loginMode":"xsrfonly"}'
entry "$xsrf" verify-login-user verify-login-pass
if at "$xsrf" api GET /rest/api/2/myself > "$EVIDENCE/xsrf.txt" 2>&1; then exit 1; fi
grep -q 'returned no session cookie' "$EVIDENCE/xsrf.txt"
stub jira "$cleared" '{"users":{"verify-login-user":"verify-login-pass"},"loginMode":"cleared"}'
entry "$cleared" verify-login-user verify-login-pass
if at "$cleared" api GET /rest/api/2/myself > "$EVIDENCE/cleared.txt" 2>&1; then exit 1; fi
grep -q 'returned no session cookie' "$EVIDENCE/cleared.txt"

step "Entry changed while waiting" "A request that waits for a login while its entry changes is refused, not logged in with the old password: Jira sees one failed login and no good one, and a later request logs in with the new password."
stub jira "$race" '{"users":{"verify-login-user":"verify-login-new"},"loginLate":4000}'
entry "$race" verify-login-user verify-login-old
at "$race" api GET /rest/api/2/myself > "$EVIDENCE/race-a.txt" 2>&1 &
pid_a=$!
failed_one() { state "$race" | jq -e '.failed == 1' > /dev/null; }
wait_for 10 failed_one
box dev curl -v --unix-socket /run/foblet/api.sock "http://$race/rest/api/2/myself" -H "Foblet-Login: jira" -H "Foblet-Address: https://$race" > "$EVIDENCE/race-b.txt" 2> "$EVIDENCE/race-b.err" &
pid_b=$!
b_sent() { grep -q '^> GET ' "$EVIDENCE/race-b.err"; }
wait_for 10 b_sent
entry "$race" verify-login-user verify-login-new
if wait "$pid_a"; then exit 1; fi
wait "$pid_b" || true
cat "$EVIDENCE/race-a.txt" "$EVIDENCE/race-b.txt"
grep -q "rejected the login: check the entry for https://$race" "$EVIDENCE/race-a.txt"
grep -q 'its entry changed, while this request waited' "$EVIDENCE/race-b.txt"
state "$race" | jq -e '.failed == 1 and .logins == 0' > /dev/null
stub jira "$race" '{"users":{"verify-login-user":"verify-login-new"},"loginLate":0}'
at "$race" api GET /rest/api/2/myself | jq -e '.name == "verify-login-user"' > /dev/null
state "$race" | jq -e '.logins == 1' > /dev/null

step "Caller gave up" "A request whose caller gives up while another login holds the entry's lock stops without a login of its own: two spellings of the address share one lock and keep a session each."
stub jira "$gaveup" '{"users":{"verify-login-user":"verify-login-pass"},"loginLate":4000}'
entry "$gaveup/jira" verify-login-user verify-login-pass
at "$gaveup/jira" api GET /rest/api/2/myself > "$EVIDENCE/gaveup-a.txt" 2>&1 &
pid_a=$!
one_login() { state "$gaveup" | jq -e '.logins == 1' > /dev/null; }
wait_for 10 one_login
rc=0
box dev curl -sS --max-time 1 --unix-socket /run/foblet/api.sock "http://$gaveup/JIRA/rest/api/2/myself" -H "Foblet-Login: jira" -H "Foblet-Address: https://$gaveup/JIRA" > "$EVIDENCE/gaveup-b.txt" 2>&1 || rc=$?
test "$rc" -eq 28
wait "$pid_a"
jq -e '.name == "verify-login-user"' "$EVIDENCE/gaveup-a.txt" > /dev/null
stub jira-state "$gaveup" | jq -e '.logins == 1' > /dev/null
at "$gaveup/jira" api GET /rest/api/2/myself | jq -e '.name == "verify-login-user"' > /dev/null
stub jira-state "$gaveup" | jq -e '.logins == 1' > /dev/null
stub jira "$gaveup" '{"users":{"verify-login-user":"verify-login-pass"},"loginLate":0}'
at "$gaveup/JIRA" api GET /rest/api/2/myself | jq -e '.name == "verify-login-user"' > /dev/null
stub jira-state "$gaveup" | jq -e '.logins == 2' > /dev/null
