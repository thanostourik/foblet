# Run foblet jira issue commands as the configured user, with the login added by the service, and read their usage and failure messages.
# touches: internal/cli/jira.go internal/cli/jiraclient.go
# covers: foblet jira view, foblet jira comment, foblet jira create
# expects: the command uses the login of the entry whose address is --url, holds no secret, and sends its requests over the service socket where the service adds the login (README.md:   Uses a Jira with the login of the entry whose address is `--url`. The command runs as you and holds no secret: it sends its requests over the service socket, and the service adds the login.; jiraclient.go: jiraHTTPClient) -> Use the entry login
# expects: a request to the Jira at --url is sent to the service with the entry's address, and the CLI sends no login of its own (jiraclient.go: jiraHTTPClient) -> Use the entry login
# expects: a flag the command does not know prints the usage and fails (jira.go: jiraCommand, jira.go: flags) -> Refuse unknown flag
# expects: no command, or a command the list does not have, prints the usage (jira.go: dispatch) -> Refuse unknown command
# expects: a command with the wrong number of arguments prints its own usage line (jira.go: parse, jira.go: exactly) -> Refuse wrong arguments
# expects: a command without --url asks to name the Jira with --url (jira.go: parse) -> Refuse missing url
# expects: a --url that is not an https address of a host is refused with an example (jira.go: parse) -> Refuse bad url
# expects: a --url with no entry in the store is refused with the service's own message, without the service's prefix doubled (jiraclient.go: answerError, jiraclient.go: jiraFailure) -> Refuse unknown entry
# expects: a trailing slash of --url is ignored, and create prints the issue's browse address built from it (jira.go: browse, jira.go: parse) -> Browse address
# expects: an issue key is escaped into one path segment of the issue address (jira.go: issuePath) -> Escape key
# expects: a failed command prints Jira's error messages after the status (jira.go: do, jiraclient.go: jiraFailure, jiraclient.go: answerError) -> Jira error message
# expects: a failure with field errors prints each field and its message, sorted by field and joined with semicolons (jiraclient.go: answerError) -> Field errors
# expects: a failure whose body has no error messages prints only Jira's status (jiraclient.go: answerError) -> Status only
# expects: a request to a host the entry does not cover, such as a redirect target, is sent directly, not through the service, with no login (jiraclient.go: jiraHTTPClient) -> Send other host directly
# expects: when the service cannot be reached the command says so (jiraclient.go: jiraHTTPClient, jiraclient.go: jiraFailure) -> Service down

host=jira-issues-request-path.example.com
url=https://$host
other=verify-issues-request-path-other.example.com
secret=verify-issues-request-path-secret-1

cleanup() { stub forget "$host" || true; stub forget "$other" || true; }
jira() { box dev foblet jira --url "$url" "$@"; }
# fails <name> <command...>: the command must fail; its output goes to $EVIDENCE/<name>.txt
fails() {
  local name=$1
  shift
  if "$@" > "$EVIDENCE/$name.txt" 2>&1; then
    echo "$name: the command succeeded, it should fail"
    cat "$EVIDENCE/$name.txt"
    exit 1
  fi
}

step "Start box" "A fresh box boots, a Jira on the stub takes the login and the store holds its entry."
cleanup
box up > /dev/null
jira-entry "$host" verify-alice "$secret"
jira create --project VRP --type Task --summary verify-issues-request-path-first > "$EVIDENCE/create.txt"
key=$(awk '{print $2}' "$EVIDENCE/create.txt")
test "$key" = VRP-1

step "Use the entry login" "foblet jira view as dev shows the issue; dev cannot read the store, the service logged in with the entry's login, and no request from the command carried a login."
jira view "$key" > "$EVIDENCE/view.txt"
grep -q 'verify-issues-request-path-first' "$EVIDENCE/view.txt"
if box dev sh -c 'cat /var/lib/foblet/entries/*' > "$EVIDENCE/dev-store.txt" 2>&1; then exit 1; fi
grep -q 'Permission denied' "$EVIDENCE/dev-store.txt"
box dev sh -c 'ps -eo args' > "$EVIDENCE/ps.txt"
if grep -q "$secret" "$EVIDENCE/ps.txt"; then exit 1; fi
stub requests "$host" > "$EVIDENCE/requests.json"
jq -e --arg s "$secret" 'any(.[]; .method == "POST" and .path == "/rest/auth/1/session" and (.body | fromjson | .username == "verify-alice" and .password == $s))' "$EVIDENCE/requests.json" > /dev/null
jq -e 'any(.[]; .method == "GET" and (.path | startswith("/rest/api/2/issue/VRP-1")) and (.headers.Cookie | length) > 0)' "$EVIDENCE/requests.json" > /dev/null
jq -e 'all(.[]; (.headers | has("Authorization") | not) and (.headers | has("Foblet-Login") | not) and (.headers | has("Foblet-Address") | not))' "$EVIDENCE/requests.json" > /dev/null

step "Refuse unknown flag" "A flag foblet jira does not know fails with the flag error and the usage."
fails unknown-flag box dev foblet jira --bogus
grep -q 'flag provided but not defined: -bogus' "$EVIDENCE/unknown-flag.txt"
grep -q 'usage: foblet jira --url <jira address> \[--json\] <command>' "$EVIDENCE/unknown-flag.txt"

step "Refuse unknown command" "foblet jira with no command, and with a command the list does not have, fails with the usage."
fails no-command box dev foblet jira --url "$url"
grep -q -x 'foblet: usage: foblet jira --url <jira address> \[--json\] <command>' "$EVIDENCE/no-command.txt"
grep -q '  search <jql>' "$EVIDENCE/no-command.txt"
fails unknown-command box dev foblet jira --url "$url" bogus "$key"
grep -q -x 'foblet: usage: foblet jira --url <jira address> \[--json\] <command>' "$EVIDENCE/unknown-command.txt"

step "Refuse wrong arguments" "comment with one argument, and view with two, fail with the command's own usage line."
fails comment-usage jira comment "$key"
grep -q -x 'foblet: usage: foblet jira --url <jira address> comment <key> <text>' "$EVIDENCE/comment-usage.txt"
fails view-usage jira view "$key" extra
grep -q -x 'foblet: usage: foblet jira --url <jira address> view <key>' "$EVIDENCE/view-usage.txt"

step "Refuse missing url" "view without --url fails and asks to name the Jira."
fails no-url box dev foblet jira view "$key"
grep -q -x 'foblet: name the Jira with --url, such as --url https://jira.example.com' "$EVIDENCE/no-url.txt"

step "Refuse bad url" "A --url with http, and one that is not an address, fail with the https example."
fails url-http box dev foblet jira --url http://jira-x.example.com view "$key"
grep -q -x 'foblet: --url must look like https://jira.example.com or https://example.com/jira, got "http://jira-x.example.com"' "$EVIDENCE/url-http.txt"
fails url-word box dev foblet jira --url notanaddress view "$key"
grep -q -x 'foblet: --url must look like https://jira.example.com or https://example.com/jira, got "notanaddress"' "$EVIDENCE/url-word.txt"

step "Refuse unknown entry" "view for a --url the store has no entry for fails with the service's message, printed once with foblet's prefix."
fails unknown-entry box dev foblet jira --url https://jira-verify-issues-request-path-none.example.com view "$key"
grep -q -x 'foblet: no entry for "https://jira-verify-issues-request-path-none.example.com" in the store, and no password manager is connected' "$EVIDENCE/unknown-entry.txt"

step "Browse address" "create with --url ending in a slash prints the issue key and its browse address with no doubled slash."
box dev foblet jira --url "$url/" create --project VRP --type Task --summary verify-issues-request-path-second > "$EVIDENCE/create2.txt"
grep -q -x "created VRP-2 $url/browse/VRP-2" "$EVIDENCE/create2.txt"

step "Escape key" "view of a key holding a question mark is refused as one unknown issue, and is not read as VRP-1 with a query."
fails escaped-key jira view "$key?x"
grep -q 'Jira answered 404 Not Found' "$EVIDENCE/escaped-key.txt"
stub requests "$host" > "$EVIDENCE/requests.json"
jq -e 'any(.[]; .path == "/rest/api/2/issue/VRP-1%3Fx")' "$EVIDENCE/requests.json" > /dev/null

step "Jira error message" "comment on an issue that does not exist fails with Jira's status and its error message."
fails missing-issue jira comment VRP-99 hello
grep -q -x 'foblet: Jira answered 404 Not Found: Issue does not exist or you do not have permission to see it.' "$EVIDENCE/missing-issue.txt"

step "Field errors" "create with two fields Jira refuses fails listing both, sorted, joined with semicolons."
fails field-errors jira create --project VRP --type Task --summary verify-issues-request-path-bad --field zeta=1 --field alpha=2
grep -q -F "Jira answered 400 Bad Request: alpha: Field 'alpha' cannot be set. It is not on the appropriate screen, or unknown.; zeta: Field 'zeta' cannot be set." "$EVIDENCE/field-errors.txt"

step "Status only" "A Jira answer with no error message prints only its status."
fails status-only jira api GET '/stub/echo?status=502'
grep -q -x 'foblet: Jira answered 502 Bad Gateway' "$EVIDENCE/status-only.txt"

step "Send other host directly" "A redirect of the Jira to another https host is followed by the command itself: that host receives the request with no login and no foblet header."
jira api GET "/stub/redirect?to=https://$other/verify-issues-request-path%3Fx%3D1&status=302" > "$EVIDENCE/other.txt"
stub requests "$other" > "$EVIDENCE/other.json"
jq -e 'length == 1 and .[0].path == "/verify-issues-request-path?x=1" and (.[0].headers | has("Cookie") | not) and (.[0].headers | has("Authorization") | not) and (.[0].headers | has("Foblet-Login") | not)' "$EVIDENCE/other.json" > /dev/null

step "Service down" "With the service stopped, view fails saying it could not reach the foblet service."
box root systemctl stop foblet.service
fails service-down jira view "$key"
grep -q -x 'foblet: could not reach the foblet service: dial unix /run/foblet/api.sock: connect: no such file or directory' "$EVIDENCE/service-down.txt"
