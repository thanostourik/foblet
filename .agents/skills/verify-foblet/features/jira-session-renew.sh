# Assign Jira issues, and keep working when Jira ends the session: foblet jira logs in again and sends the request once more.
# touches: internal/forward/jira.go internal/cli/jira.go
# covers: foblet jira assign, foblet jira create, foblet jira attachment upload, foblet jira api, foblet jira view
# expects: assign gives the issue to a username (README.md:   | `assign <key> <user>` | a username, or an account id on Jira Cloud; `none` unassigns |; internal/cli/jira.go: assign) -> Assign user
# expects: assign takes an account id on Jira Cloud (README.md:   | `assign <key> <user>` | a username, or an account id on Jira Cloud; `none` unassigns |; internal/cli/jira.go: assign) -> Assign on Cloud
# expects: assign none unassigns (README.md:   | `assign <key> <user>` | a username, or an account id on Jira Cloud; `none` unassigns |; internal/cli/jira.go: assign) -> Unassign
# expects: assign to a user Jira does not know is refused with Jira's message (internal/cli/jira.go: assign) -> Assign unknown user
# expects: a 401 right after a login is returned as it is, with no new login (internal/forward/jira.go: current, internal/forward/jira.go: sessionEnded, internal/forward/jira.go: RoundTrip) -> Young session
# expects: foblet logs in again when Jira ends the session, and the request that found it ended is sent again (README.md:   **Self-hosted Jira** logs in with a session, from the entry's username and password. The session stays in the service, and foblet logs in again when Jira ends it. A program's own login or logout at `/rest/auth/1/session` (or `latest` in place of `1`) is refused, so it can't end the session or count as a failed login. A host behind a front login gets that login too.; internal/forward/jira.go: RoundTrip, internal/forward/jira.go: sessionEnded, internal/forward/jira.go: send) -> Renew a read
# expects: a write Jira refused for a missing session is sent again with its body, and done once (internal/forward/jira.go: RoundTrip, internal/forward/jira.go: send) -> Renew a write
# expects: a write is sent with X-Atlassian-Token no-check and a read is not (internal/forward/jira.go: send) -> Atlassian token
# expects: cookies a Jira answer sets are kept for the next request, and cookies it clears are dropped (internal/forward/jira.go: afterAnswer, internal/forward/jira.go: cleared) -> Cookies kept
# expects: an answer that clears the session cookie makes the next request log in again (internal/forward/jira.go: afterAnswer, internal/forward/jira.go: hasSessionCookie) -> Session cookie cleared
# expects: a read answered as a visitor even after a new login is an error (internal/forward/jira.go: RoundTrip, internal/forward/jira.go: errAnonymous) -> Anonymous read
# expects: a write answered as a visitor with success is not sent again, and the next request logs in first (internal/forward/jira.go: RoundTrip, internal/forward/jira.go: afterAnswer) -> Anonymous write
# expects: a body over 16 MiB is not sent twice: when the session had ended the request fails and asks to send it again (internal/forward/jira.go: RoundTrip, internal/forward/jira.go: send, internal/forward/jira.go: errResend) -> Big body
# expects: an answer to a request sent with an older session does not change the newer session (internal/forward/jira.go: afterAnswer) -> Older session answer

host=jira-session-renew.example.com
cloud=jira-session-renew.atlassian.net
email=verify-renew@example.com

cleanup() { stub forget "$host" || true; stub forget "$cloud" || true; }
j() { box dev foblet jira --url "https://$host" "$@"; }
jc() { box dev foblet jira --url "https://$cloud" "$@"; }
logins() { stub jira-state "$host" | jq .logins; }
cookie_of() { j api GET /stub/echo | jq -r '.headers.Cookie[0] // ""'; }

step "Young session" "The very first request logs in, and a 401 answered right after is returned as it is, with no second login."
cleanup
box up > /dev/null
jira-entry "$host" verify-renew-user verify-renew-pass
if j api GET '/stub/echo?status=401' > "$EVIDENCE/young.txt" 2>&1; then exit 1; fi
grep -q 'Jira answered 401' "$EVIDENCE/young.txt"
test "$(logins)" -eq 1

step "Assign user" "assign gives an issue to a user by username, and unknown users are refused by Jira."
key=$(j --json create --project VER --type Task --summary verify-renew-issue | jq -r .key)
j assign "$key" verify-renew-user | tee "$EVIDENCE/assign.txt"
grep -q -x "assigned $key to verify-renew-user" "$EVIDENCE/assign.txt"
j --json view "$key" | jq -e '.assignee.name == "verify-renew-user"' > /dev/null

step "Assign unknown user" "assign to a user Jira does not know fails with Jira's 400, and the assignee stays."
if j assign "$key" verify-renew-nobody > "$EVIDENCE/assign-unknown.txt" 2>&1; then exit 1; fi
grep -q 'Jira answered 400' "$EVIDENCE/assign-unknown.txt"
j --json view "$key" | jq -e '.assignee.name == "verify-renew-user"' > /dev/null

step "Unassign" "assign none removes the assignee."
j assign "$key" none | tee "$EVIDENCE/unassign.txt"
grep -q -x "unassigned $key" "$EVIDENCE/unassign.txt"
j --json view "$key" | jq -e '.assignee == null' > /dev/null

step "Assign on Cloud" "On Jira Cloud assign sends an account id."
jira-entry "$cloud" "$email" verify-renew-token
ckey=$(jc --json create --project VER --type Task --summary verify-renew-cloud | jq -r .key)
jc assign "$ckey" "$email" | tee "$EVIDENCE/assign-cloud.txt"
grep -q -x "assigned $ckey to $email" "$EVIDENCE/assign-cloud.txt"
jc --json view "$ckey" | jq -e --arg e "$email" '.assignee.accountId == $e' > /dev/null

step "Renew a read" "After Jira ends every session, a read logs in again and is sent again, so it succeeds."
before=$(logins)
stub end-sessions "$host"
renewed_read() { j api GET /rest/api/2/myself | jq -e '.name == "verify-renew-user"' && test "$(logins)" -eq $((before + 1)); }
wait_for 20 renewed_read

step "Renew a write" "After Jira ends every session, creating an issue logs in again and sends the same body again: exactly one issue is made."
before=$(logins)
stub end-sessions "$host"
renewed_write() { j create --project VER --type Task --summary verify-renew-replay > "$EVIDENCE/replay.txt" 2>&1 && test "$(logins)" -eq $((before + 1)); }
wait_for 20 renewed_write
cat "$EVIDENCE/replay.txt"
stub jira-state "$host" > "$EVIDENCE/state.json"
test "$(jq '[.. | objects | select(.summary? == "verify-renew-replay")] | length' "$EVIDENCE/state.json")" -eq 1

step "Atlassian token" "The recorded requests show X-Atlassian-Token no-check on the writes and none on the reads."
stub requests "$host" > "$EVIDENCE/requests.json"
jq -e 'any(.[]; .method == "POST" and .path == "/rest/api/2/issue" and .headers["X-Atlassian-Token"][0] == "no-check")' "$EVIDENCE/requests.json" > /dev/null
jq -e 'any(.[]; .method == "GET") and all(.[] | select(.method == "GET"); .headers | has("X-Atlassian-Token") | not)' "$EVIDENCE/requests.json" > /dev/null

step "Cookies kept" "A cookie Jira sets in an answer is sent with the next request; a cookie Jira clears is not."
j api GET '/stub/echo?header=Set-Cookie:verify-renew-flag=verify-renew-flag-value%3B%20Path=/' > /dev/null
cookie_of | tee "$EVIDENCE/cookie-set.txt"
grep -q 'verify-renew-flag=' "$EVIDENCE/cookie-set.txt"
grep -q 'JSESSIONID=' "$EVIDENCE/cookie-set.txt"
j api GET '/stub/echo?header=Set-Cookie:verify-renew-flag=%3B%20Path=/' > /dev/null
cookie_of | tee "$EVIDENCE/cookie-cleared.txt"
if grep -q 'verify-renew-flag' "$EVIDENCE/cookie-cleared.txt"; then exit 1; fi
grep -q 'JSESSIONID=' "$EVIDENCE/cookie-cleared.txt"

step "Session cookie cleared" "An answer that clears the session cookie drops the session: the next request logs in again."
before=$(logins)
j api GET '/stub/echo?header=Set-Cookie:JSESSIONID=%3B%20Max-Age=0%3B%20Path=/' > /dev/null
j api GET /rest/api/2/myself | jq -e '.name == "verify-renew-user"' > /dev/null
test "$(logins)" -eq $((before + 1))

step "Anonymous read" "A read that Jira answers as a visitor (X-AUSERNAME anonymous), even after a new login, is an error."
if j api GET '/stub/echo?header=X-AUSERNAME:anonymous' > "$EVIDENCE/anonymous-read.txt" 2>&1; then exit 1; fi
grep -q 'answered as if nobody were logged in' "$EVIDENCE/anonymous-read.txt"

step "Anonymous write" "A write Jira takes as a visitor's is not sent again; the next request logs in first."
j api GET /rest/api/2/myself > /dev/null
before=$(logins)
j api --data '{}' POST '/stub/echo?header=X-AUSERNAME:anonymous' > "$EVIDENCE/anonymous-write.txt"
stub requests "$host" > "$EVIDENCE/anonymous-requests.json"
jq -e '[.[] | select(.method == "POST" and (.path | startswith("/stub/echo")))] | length == 1' "$EVIDENCE/anonymous-requests.json" > /dev/null
j api GET /rest/api/2/myself | jq -e '.name == "verify-renew-user"' > /dev/null
test "$(logins)" -eq $((before + 1))

step "Big body" "With the session ended, uploading a file over 16 MiB fails with a request to send it again, because foblet keeps no copy of it."
head -c 16778240 /dev/zero | box dev sh -c 'cat > /home/dev/verify-renew-big.bin'
j api GET /rest/api/2/myself > /dev/null
since=$SECONDS
stub end-sessions "$host"
# the session must be older than the run's youngSession (2 s), or its 401 is taken for something else
session_old() { test $((SECONDS - since)) -ge 4; }
wait_for 20 session_old
if j attachment upload "$key" /home/dev/verify-renew-big.bin > "$EVIDENCE/big.txt" 2>&1; then exit 1; fi
cat "$EVIDENCE/big.txt"
grep -q 'keeps no body over 16 MiB' "$EVIDENCE/big.txt"

step "Older session answer" "An answer to a request sent with an older session does not change the newer session: after a second request renewed the session, the held answer's Set-Cookie is ignored, and the next request makes no login."
j api GET /rest/api/2/myself > /dev/null
since=$SECONDS
j api GET '/stub/echo?late=10000&header=Set-Cookie:JSESSIONID=verify-renew-stale%3B%20Path=/' > "$EVIDENCE/older-a.txt" 2>&1 &
pid_a=$!
a_seen() { stub requests "$host" | jq -e 'any(.[]; .path | startswith("/stub/echo?late=10000"))' > /dev/null; }
wait_for 10 a_seen
session_aged() { test $((SECONDS - since)) -ge 3; }
wait_for 20 session_aged
stub end-sessions "$host"
before=$(logins)
j api GET /rest/api/2/myself | jq -e '.name == "verify-renew-user"' > /dev/null
test "$(logins)" -eq $((before + 1))
kill -0 "$pid_a"
wait "$pid_a"
j api GET /rest/api/2/myself | jq -e '.name == "verify-renew-user"' > /dev/null
test "$(logins)" -eq $((before + 1))
