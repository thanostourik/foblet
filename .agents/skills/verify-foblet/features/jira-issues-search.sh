# Search a Jira (self-hosted and Cloud) with foblet jira search, and read the issue lines and the count it prints.
# touches: internal/cli/jira.go
# covers: foblet jira search
# expects: foblet jira runs a command against the Jira named by --url, with the login of that entry and no secret in the command (README.md: ## `foblet jira --url <jira address> [--json] <command>`) -> Search self-hosted, Search Jira Cloud
# expects: the commands are listed in a table of command and what it does (README.md:   | command | what it does |) -> Search self-hosted
# expects: the table has a row for each command (README.md:   | --- | --- |) -> Search self-hosted
# expects: search prints the issues that match, at most 50 unless --max says otherwise (README.md:   | `search <jql> [--max <n>]` | the issues that match, at most 50 unless `--max` says otherwise |) -> Search self-hosted, Search default limit, Limit self-hosted
# expects: search prints one line per issue with its key, status, type, assignee and summary, in the order Jira answers (jira.go: search, jira.go: lineOf, jira.go: named) -> Search self-hosted
# expects: an unassigned issue shows "-" and an assigned one its display name and username (jira.go: userOf, jira.go: String) -> Search self-hosted
# expects: a tab or line break in a summary prints as a space (jira.go: cell) -> Search self-hosted
# expects: on a self-hosted Jira the last line says how many of the matching issues were printed, "1 issue" for one and "N issues" otherwise (jira.go: search, jira.go: searchServer, jira.go: issueCount) -> Search self-hosted, Limit self-hosted
# expects: --max limits the issues printed on a self-hosted Jira, and the last line shows the total (jira.go: search, jira.go: searchServer) -> Limit self-hosted
# expects: search with no --max prints at most 50 issues and asks the Jira for the next page when --max wants more (jira.go: searchServer) -> Search default limit
# expects: --json prints the issues with key, summary, status, type, priority, assignee and updated as RFC 3339, the total and whether more match (jira.go: search, jira.go: print, jira.go: when, jira.go: lineOf) -> Search JSON
# expects: on Jira Cloud search prints the same lines and a last line with the number of issues (jira.go: searchCloud, jira.go: search, jira.go: issueCount) -> Search Jira Cloud
# expects: on Jira Cloud --max cuts the list and the last line says that more match (jira.go: searchCloud, jira.go: search) -> Cloud limit
# expects: on Jira Cloud the JSON has no total (jira.go: search) -> Cloud limit
# expects: search refuses a --max below 1 (jira.go: search) -> Refuse bad search
# expects: search without exactly one query prints its usage (jira.go: search) -> Refuse bad search
# expects: a query Jira refuses prints Jira's own message (jira.go: search, jira.go: searchServer) -> Refuse bad search
# expects: a Cloud search that Jira answers with more issues than --max asked for is cut at --max (jira.go: searchCloud) -> Cloud oversized page

host=jira-jira-issues-search.example.com
cloud=jira-issues-search.atlassian.net
cleanup() { stub forget "$host" || true; stub forget "$cloud" || true; }

jira() { box dev foblet jira --url "https://$host" "$@"; }
jirac() { box dev foblet jira --url "https://$cloud" "$@"; }

step "Start box" "A fresh box starts with a self-hosted Jira and a Jira Cloud on the stub, each with three issues and one assigned."
box up > /dev/null
jira-entry "$host" verify-alice verify-pw-1
jira-entry "$cloud" verify-cloud@example.com verify-token-1
jira create --project SRCH --type Task --summary $'verify first\tsummary' > /dev/null
jira create --project SRCH --type Bug --summary 'verify second' > /dev/null
jira create --project SRCH --type Story --summary 'verify third' > /dev/null
jira assign SRCH-1 verify-alice > /dev/null
for n in 1 2 3; do jirac create --project SRCH --type Task --summary "verify cloud $n" > /dev/null; done
jirac assign SRCH-2 verify-cloud@example.com > /dev/null

step "Search self-hosted" "search lists the three issues, newest first, with status, type, assignee ('-' when none) and summary with the tab turned into a space, and ends with '3 of 3 issues'."
jira search 'project = SRCH' | tee "$EVIDENCE/server.txt"
test "$(wc -l < "$EVIDENCE/server.txt")" -eq 4
grep -q -E '^SRCH-3 +To Do +Story +- +verify third$' "$EVIDENCE/server.txt"
grep -q -E '^SRCH-2 +To Do +Bug +- +verify second$' "$EVIDENCE/server.txt"
grep -q -E '^SRCH-1 +To Do +Task +User verify-alice \(verify-alice\) +verify first summary$' "$EVIDENCE/server.txt"
test "$(sed -n 4p "$EVIDENCE/server.txt")" = "3 of 3 issues"
test "$(sed -n 1p "$EVIDENCE/server.txt" | cut -c 1-6)" = "SRCH-3"

step "Limit self-hosted" "search with --max 2 prints two issues and '2 of 3 issues'; a query for one issue ends with '1 of 1 issue', one for none with '0 of 0 issues'."
jira search 'project = SRCH' --max 2 > "$EVIDENCE/max2.txt"
test "$(wc -l < "$EVIDENCE/max2.txt")" -eq 3
test "$(tail -n 1 "$EVIDENCE/max2.txt")" = "2 of 3 issues"
jira search 'key = SRCH-2' > "$EVIDENCE/one.txt"
test "$(tail -n 1 "$EVIDENCE/one.txt")" = "1 of 1 issue"
grep -q -E '^SRCH-2 ' "$EVIDENCE/one.txt"
jira search 'project = NOSUCH' > "$EVIDENCE/none.txt"
test "$(cat "$EVIDENCE/none.txt")" = "0 of 0 issues"

step "Search JSON" "search --json --max 1 prints the newest issue as JSON with priority and an RFC 3339 updated, total 3 and more true; an assigned issue has its display name and username."
jira --json search 'project = SRCH' --max 1 > "$EVIDENCE/json.json"
jq -e '.total == 3 and .more == true and (.issues | length) == 1 and .issues[0].key == "SRCH-3" and .issues[0].summary == "verify third" and .issues[0].status == "To Do" and .issues[0].type == "Story" and .issues[0].priority == "Medium" and .issues[0].assignee == null and (.issues[0].updated | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+Z$"))' "$EVIDENCE/json.json" > /dev/null
jira --json search 'key = SRCH-1' > "$EVIDENCE/json-one.json"
jq -e '.total == 1 and .more == false and .issues[0].assignee == {displayName: "User verify-alice", name: "verify-alice"} and (.issues[0].summary | contains("\t"))' "$EVIDENCE/json-one.json" > /dev/null

step "Search default limit" "With 51 matching issues, search prints 50 and '50 of 51 issues'; --max 51 prints all 51, over two pages of the Jira."
box dev sh -c 'for i in $(seq 1 51); do foblet jira --url https://'"$host"' create --project BIGSRCH --type Task --summary "verify big $i" > /dev/null || exit 1; done'
jira search 'project = BIGSRCH' > "$EVIDENCE/big.txt"
test "$(wc -l < "$EVIDENCE/big.txt")" -eq 51
test "$(tail -n 1 "$EVIDENCE/big.txt")" = "50 of 51 issues"
jira search 'project = BIGSRCH' --max 51 > "$EVIDENCE/big51.txt"
test "$(wc -l < "$EVIDENCE/big51.txt")" -eq 52
test "$(tail -n 1 "$EVIDENCE/big51.txt")" = "51 of 51 issues"

step "Search Jira Cloud" "On Jira Cloud search lists the three issues with the assignee's display name and account id, and ends with '3 issues'."
jirac search 'project = SRCH' | tee "$EVIDENCE/cloud.txt"
test "$(wc -l < "$EVIDENCE/cloud.txt")" -eq 4
grep -q -E '^SRCH-3 +To Do +Task +- +verify cloud 3$' "$EVIDENCE/cloud.txt"
grep -q -E '^SRCH-2 +To Do +Task +User verify-cloud@example.com \(verify-cloud@example.com\) +verify cloud 2$' "$EVIDENCE/cloud.txt"
test "$(tail -n 1 "$EVIDENCE/cloud.txt")" = "3 issues"

step "Cloud limit" "On Jira Cloud search --max 2 prints two issues and '2 issues, and more match: raise --max to see them'; --max 3 prints '3 issues'; --json has no total."
jirac search 'project = SRCH' --max 2 > "$EVIDENCE/cloud-max2.txt"
test "$(wc -l < "$EVIDENCE/cloud-max2.txt")" -eq 3
test "$(tail -n 1 "$EVIDENCE/cloud-max2.txt")" = "2 issues, and more match: raise --max to see them"
jirac search 'project = SRCH' --max 3 > "$EVIDENCE/cloud-max3.txt"
test "$(tail -n 1 "$EVIDENCE/cloud-max3.txt")" = "3 issues"
jirac search 'key = SRCH-1' > "$EVIDENCE/cloud-one.txt"
test "$(tail -n 1 "$EVIDENCE/cloud-one.txt")" = "1 issue"
jirac --json search 'project = SRCH' --max 1 > "$EVIDENCE/cloud.json"
jq -e 'has("total") == false and .more == true and (.issues | length) == 1 and .issues[0].assignee == null' "$EVIDENCE/cloud.json" > /dev/null

step "Cloud oversized page" "When the Jira Cloud answers a page with 2 issues more than --max asked for, search --max 2 still prints two issues and says more match."
stub jira "$cloud" '{"users":{"verify-cloud@example.com":"verify-token-1"},"searchExtra":5}' > /dev/null
jirac search 'project = SRCH' --max 2 > "$EVIDENCE/cloud-oversized.txt"
test "$(wc -l < "$EVIDENCE/cloud-oversized.txt")" -eq 3
test "$(tail -n 1 "$EVIDENCE/cloud-oversized.txt")" = "2 issues, and more match: raise --max to see them"
grep -q -E '^SRCH-3 ' "$EVIDENCE/cloud-oversized.txt"
grep -q -E '^SRCH-2 ' "$EVIDENCE/cloud-oversized.txt"
if grep -q 'SRCH-1' "$EVIDENCE/cloud-oversized.txt"; then echo "the list was not cut at --max"; exit 1; fi

step "Refuse bad search" "search with --max 0, with no query, and with a query Jira refuses each fail with a message and print no issue."
if jira search 'project = SRCH' --max 0 > "$EVIDENCE/max0.txt" 2>&1; then exit 1; fi
grep -q -x 'foblet: --max must be 1 or more' "$EVIDENCE/max0.txt"
if jira search > "$EVIDENCE/noquery.txt" 2>&1; then exit 1; fi
grep -q -x 'foblet: usage: foblet jira --url <jira address> search <jql> \[--max <n>\]' "$EVIDENCE/noquery.txt"
if jira search 'bogus jql' > "$EVIDENCE/badjql.txt" 2>&1; then exit 1; fi
grep -q "Jira answered 400 Bad Request: Error in the JQL Query: Expecting operator but got 'bogus jql'" "$EVIDENCE/badjql.txt"
if grep -q SRCH- "$EVIDENCE/max0.txt" "$EVIDENCE/noquery.txt" "$EVIDENCE/badjql.txt"; then exit 1; fi
