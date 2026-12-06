# Use Jira Cloud with an email and API token, and see foblet jira follow only the redirects it should.
# touches: internal/cli/jira.go internal/cli/jiraclient.go internal/forward/jira.go
# covers: foblet jira api, foblet jira create, foblet jira attachment upload, foblet jira attachment download
# expects: Jira Cloud logs in with the entry's username as the account's email and its secret as an API token (README.md:   **Jira Cloud** (`*.atlassian.net`) logs in with the entry's username as the account's email and its secret as an API token.; internal/forward/jira.go: jiraKind, internal/forward/jira.go: JiraCloud) -> Cloud token login
# expects: a redirect is followed for a GET with no body (README.md:   A redirect is followed only for a `GET` with no body, at most 10 times, and never from `https` to `http`. A redirect to another host, such as Jira Cloud's attachment downloads, goes there directly, with no login.; internal/cli/jiraclient.go: jiraHTTPClient) -> Follow redirect
# expects: a redirect to another host goes there directly, with no login (README.md:   A redirect is followed only for a `GET` with no body, at most 10 times, and never from `https` to `http`. A redirect to another host, such as Jira Cloud's attachment downloads, goes there directly, with no login.; internal/cli/jiraclient.go: jiraHTTPClient) -> Redirect to another host, Cloud attachment redirect
# expects: a redirect of a POST is not followed (README.md:   A redirect is followed only for a `GET` with no body, at most 10 times, and never from `https` to `http`. A redirect to another host, such as Jira Cloud's attachment downloads, goes there directly, with no login.; internal/cli/jiraclient.go: jiraHTTPClient) -> Refuse POST redirect
# expects: a redirect of a GET that has a body is not followed (README.md:   A redirect is followed only for a `GET` with no body, at most 10 times, and never from `https` to `http`. A redirect to another host, such as Jira Cloud's attachment downloads, goes there directly, with no login.; internal/cli/jiraclient.go: jiraHTTPClient) -> Refuse body redirect
# expects: a redirect is followed at most 10 times (README.md:   A redirect is followed only for a `GET` with no body, at most 10 times, and never from `https` to `http`. A redirect to another host, such as Jira Cloud's attachment downloads, goes there directly, with no login.; internal/cli/jiraclient.go: jiraHTTPClient) -> Redirect limit
# expects: a redirect from https to http is refused (README.md:   A redirect is followed only for a `GET` with no body, at most 10 times, and never from `https` to `http`. A redirect to another host, such as Jira Cloud's attachment downloads, goes there directly, with no login.; internal/cli/jiraclient.go: jiraHTTPClient) -> Refuse http redirect
# expects: a request under the entry's address goes through the service, which logs in (internal/cli/jiraclient.go: jiraHTTPClient) -> Follow redirect
# expects: the text of a Jira error answer is kept and shown (internal/cli/jiraclient.go: jiraHTTPClient) -> Jira error text
# expects: an address that is not https is refused before anything is sent (internal/cli/jira.go: parse) -> Refuse http address
# expects: foblet jira says so when the foblet service is not running (internal/cli/jiraclient.go: jiraHTTPClient) -> Service stopped

host=jira-session-redirects.example.com
cloud=jira-session-redirects.atlassian.net
other=verify-redirects-echo.example.com
email=verify-redirects@example.com
token=verify-redirects-token

cleanup() { stub forget "$host" || true; stub forget "$cloud" || true; stub forget "$other" || true; }
j() { box dev foblet jira --url "https://$host" "$@"; }
jc() { box dev foblet jira --url "https://$cloud" "$@"; }
chain() {
  local url="https://$host/rest/api/2/myself" i
  for ((i = 0; i < $1; i++)); do
    url="https://$host/stub/redirect?to=$(jq -rn --arg u "$url" '$u | @uri')"
  done
  printf '%s' "${url#https://$host}"
}

step "Cloud token login" "On a *.atlassian.net address foblet sends the entry's email and API token as Basic login on every request, and never starts a session."
cleanup
box up > /dev/null
jira-entry "$cloud" "$email" "$token"
jc api GET /rest/api/2/myself | tee "$EVIDENCE/cloud-myself.json"
jq -e --arg e "$email" '.accountId == $e' "$EVIDENCE/cloud-myself.json" > /dev/null
stub requests "$cloud" > "$EVIDENCE/cloud-requests.json"
basic=$(printf '%s:%s' "$email" "$token" | base64 -w0)
jq -e --arg b "Basic $basic" 'length > 0 and all(.[]; .headers.Authorization[0] == $b)' "$EVIDENCE/cloud-requests.json" > /dev/null
jq -e 'all(.[]; (.path | test("/rest/auth/")) | not)' "$EVIDENCE/cloud-requests.json" > /dev/null
stub jira-state "$cloud" | jq -e '.logins == 0 and .failed == 0 and .sessions == 0' > /dev/null

step "Follow redirect" "A GET answered with a redirect inside the same Jira is followed, with the service's session login."
jira-entry "$host" verify-redirects-user verify-redirects-pass
j api GET "/stub/redirect?to=https://$host/rest/api/2/myself" | tee "$EVIDENCE/follow.json"
jq -e '.name == "verify-redirects-user"' "$EVIDENCE/follow.json" > /dev/null
stub jira-state "$host" | jq -e '.logins == 1' > /dev/null

step "Redirect to another host" "A redirect to another host goes there directly: that host gets no cookie and no login."
j api GET "/stub/redirect?to=https://$other/direct-hit" | tee "$EVIDENCE/direct.json"
jq -e '.path == "/direct-hit" and .host == "'"$other"'"' "$EVIDENCE/direct.json" > /dev/null
jq -e '.headers | (has("Cookie") or has("Authorization") or has("Foblet-Login")) | not' "$EVIDENCE/direct.json" > /dev/null

step "Refuse POST redirect" "A POST answered with a redirect is not followed: the 307 comes back as the error."
if j api --data '{}' POST "/stub/redirect?status=307&to=https://$host/rest/api/2/myself" > "$EVIDENCE/post-redirect.txt" 2>&1; then exit 1; fi
grep -q 'Jira answered 307' "$EVIDENCE/post-redirect.txt"

step "Refuse body redirect" "A GET that carries a body is not followed either: the 302 comes back as the error."
if j api --data '{}' GET "/stub/redirect?to=https://$host/rest/api/2/myself" > "$EVIDENCE/body-redirect.txt" 2>&1; then exit 1; fi
grep -q 'Jira answered 302' "$EVIDENCE/body-redirect.txt"

step "Redirect limit" "Nine redirects in a row are followed to the end; a tenth is refused with 'stopped after 10 redirects'."
j api GET "$(chain 9)" | tee "$EVIDENCE/nine.json"
jq -e '.name == "verify-redirects-user"' "$EVIDENCE/nine.json" > /dev/null
if j api GET "$(chain 10)" > "$EVIDENCE/ten.txt" 2>&1; then exit 1; fi
grep -q 'stopped after 10 redirects' "$EVIDENCE/ten.txt"

step "Refuse http redirect" "A redirect from https to http is refused, naming the http address."
if j api GET "/stub/redirect?to=http://$host/rest/api/2/myself" > "$EVIDENCE/http-redirect.txt" 2>&1; then exit 1; fi
grep -q "refused a redirect from https to http://$host/rest/api/2/myself" "$EVIDENCE/http-redirect.txt"

step "Jira error text" "A 404 from Jira comes back with Jira's own message."
if j api GET /rest/api/2/issue/VER-99999 > "$EVIDENCE/not-found.txt" 2>&1; then exit 1; fi
grep -q 'Jira answered 404 Not Found: Issue does not exist' "$EVIDENCE/not-found.txt"

step "Refuse http address" "foblet jira with an http:// address is refused and sends nothing."
if box dev foblet jira --url "http://$host" api GET /rest/api/2/myself > "$EVIDENCE/http-address.txt" 2>&1; then exit 1; fi
grep -q -e 'must look like' -e 'only over https' "$EVIDENCE/http-address.txt"

step "Cloud attachment redirect" "Downloading an attachment on Jira Cloud follows Jira's 303 to the media host, which gets no login and sends the file."
key=$(jc --json create --project VER --type Task --summary verify-redirects-cloud | jq -r .key)
printf 'verify redirects attachment body\n' | box dev sh -c 'cat > /home/dev/verify-redirects.txt'
jc attachment upload "$key" /home/dev/verify-redirects.txt | tee "$EVIDENCE/upload.txt"
box dev mkdir -p /home/dev/verify-redirects-dl
jc attachment download --to /home/dev/verify-redirects-dl "$key" | tee "$EVIDENCE/download.txt"
test "$(box dev cat /home/dev/verify-redirects-dl/verify-redirects.txt)" = "verify redirects attachment body"
id=$(jc --json view "$key" | jq -r '.attachments[0].id')
stub requests api.media.atlassian.com > "$EVIDENCE/media-requests.json"
jq -e --arg p "/file/$id" 'any(.[]; .path == $p) and all(.[] | select(.path == $p); (.headers | has("Authorization") or has("Cookie")) | not)' "$EVIDENCE/media-requests.json" > /dev/null

step "Service stopped" "With the foblet service stopped, foblet jira says it could not reach the service."
box root systemctl stop foblet.service
if j api GET /rest/api/2/myself > "$EVIDENCE/stopped.txt" 2>&1; then exit 1; fi
grep -q 'could not reach the foblet service' "$EVIDENCE/stopped.txt"
