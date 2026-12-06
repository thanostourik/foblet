# Call any Jira endpoint with foblet jira api, with the login the service adds, and read Jira's answer as it is.
# touches: internal/cli/jira.go internal/cli/jiraclient.go
# covers: foblet jira api
# expects: foblet jira --url <jira address> runs a command against the Jira of the entry whose address is --url, with that entry's login (README.md: ## `foblet jira --url <jira address> [--json] <command>`) -> Call myself
# expects: api sends any other Jira call and prints Jira's answer as it is (README.md:   | `api <method> <path> [--data <json>]` | any other Jira call, such as `api GET /rest/api/2/myself`; prints Jira's answer as it is |) -> Call myself, Post data, Put data from stdin
# expects: the method is read in any letter case (internal/cli/jira.go: api) -> Call myself
# expects: --data sends its text as the JSON body, and --data - reads the body from standard input (internal/cli/jira.go: api) -> Post data, Put data from stdin
# expects: Jira requests go over the service socket with Foblet-Login and Foblet-Address, so the service adds the login and the program holds no secret (internal/cli/jiraclient.go: jiraHTTPClient) -> Call myself
# expects: a Jira answer that is not 2xx fails with its status and error messages, kept from the answer body (internal/cli/jiraclient.go: jiraHTTPClient, internal/cli/jira.go: api) -> Jira refuses
# expects: a service that is not running fails with could not reach the foblet service (internal/cli/jiraclient.go: jiraHTTPClient) -> Service down
# expects: api with other than two words before its flags prints its usage (internal/cli/jira.go: parse) -> Refuse bad input
# expects: a missing --url asks to name the Jira with --url (internal/cli/jira.go: parse) -> Refuse bad input
# expects: a --url that is not an https Jira address is refused (internal/cli/jira.go: parse) -> Refuse bad input
# expects: a path that does not start with / is refused (internal/cli/jira.go: api) -> Refuse bad input

host=jira-session-api.example.com
user=verify-jira-session-api-user
secret=verify-jira-session-api-secret
cleanup() { stub forget "$host" || true; }
cleanup

step "Start box" "A fresh box boots with a Jira entry on the stub, and the service has not logged in yet."
box up > /dev/null
jira-entry "$host" "$user" "$secret"
stub jira-state "$host" > "$EVIDENCE/state-start.json"
jq -e '.logins == 0' "$EVIDENCE/state-start.json" > /dev/null

step "Call myself" "foblet jira api get /rest/api/2/myself, as the configured user, prints Jira's own JSON on one line, and the service made the login."
box dev foblet jira --url "https://$host" api get /rest/api/2/myself > "$EVIDENCE/myself.json"
test "$(wc -l < "$EVIDENCE/myself.json")" -le 1
head -c 1 "$EVIDENCE/myself.json" | grep -q '{'
jq -e --arg u "$user" '.name == $u and .active == true' "$EVIDENCE/myself.json" > /dev/null
stub jira-state "$host" > "$EVIDENCE/state-after.json"
jq -e '.logins >= 1' "$EVIDENCE/state-after.json" > /dev/null
if grep -q "$secret" "$EVIDENCE/myself.json"; then exit 1; fi

step "Post data" "api POST with --data creates an issue; Jira's answer is printed as it is, and the issue is there."
box dev foblet jira --url "https://$host" api POST /rest/api/2/issue --data '{"fields":{"project":{"key":"VER"},"issuetype":{"name":"Task"},"summary":"verify-jira-session-api-one"}}' > "$EVIDENCE/created.json"
key=$(jq -r .key "$EVIDENCE/created.json")
test -n "$key" -a "$key" != null
box dev foblet jira --url "https://$host" api GET "/rest/api/2/issue/$key" > "$EVIDENCE/issue.json"
jq -e '.fields.summary == "verify-jira-session-api-one"' "$EVIDENCE/issue.json" > /dev/null

step "Put data from stdin" "api PUT with --data - reads the body from standard input and changes the issue; Jira's empty answer prints nothing."
printf '%s' '{"fields":{"summary":"verify-jira-session-api-two"}}' | box dev foblet jira --url "https://$host" api PUT "/rest/api/2/issue/$key" --data - > "$EVIDENCE/put.txt"
test ! -s "$EVIDENCE/put.txt"
box dev foblet jira --url "https://$host" api GET "/rest/api/2/issue/$key" > "$EVIDENCE/issue-after.json"
jq -e '.fields.summary == "verify-jira-session-api-two"' "$EVIDENCE/issue-after.json" > /dev/null

step "Jira refuses" "api GET of an issue that does not exist fails and shows Jira's status and its message, and prints nothing on standard output."
if box dev foblet jira --url "https://$host" api GET /rest/api/2/issue/VER-99999 > "$EVIDENCE/missing-out.txt" 2> "$EVIDENCE/missing-err.txt"; then exit 1; fi
grep -q 'Jira answered 404 Not Found: Issue does not exist or you do not have permission to see it.' "$EVIDENCE/missing-err.txt"
test ! -s "$EVIDENCE/missing-out.txt"

step "Refuse bad input" "api refuses a missing path, a path without /, a missing --url, and an address that is not https, each with its message."
if box dev foblet jira --url "https://$host" api GET > "$EVIDENCE/usage.txt" 2>&1; then exit 1; fi
grep -q 'usage: foblet jira --url <jira address> api <method> <path> \[--data <json>\]' "$EVIDENCE/usage.txt"
if box dev foblet jira api GET /rest/api/2/myself > "$EVIDENCE/no-url.txt" 2>&1; then exit 1; fi
grep -q 'name the Jira with --url, such as --url https://jira.example.com' "$EVIDENCE/no-url.txt"
if box dev foblet jira --url "http://$host" api GET /rest/api/2/myself > "$EVIDENCE/http-url.txt" 2>&1; then exit 1; fi
grep -q -F -e "--url must look like https://jira.example.com or https://example.com/jira, got \"http://$host\"" "$EVIDENCE/http-url.txt"
if box dev foblet jira --url "https://$host" api GET rest/api/2/myself > "$EVIDENCE/no-slash.txt" 2>&1; then exit 1; fi
grep -q 'the path starts with /, such as /rest/api/2/myself, got "rest/api/2/myself"' "$EVIDENCE/no-slash.txt"

step "Service down" "With the foblet service stopped, api fails saying it could not reach the foblet service."
box root systemctl stop foblet.service foblet.socket 2> /dev/null || box root systemctl stop foblet.service
if box dev foblet jira --url "https://$host" api GET /rest/api/2/myself > "$EVIDENCE/down.txt" 2>&1; then exit 1; fi
grep -q 'could not reach the foblet service' "$EVIDENCE/down.txt"
