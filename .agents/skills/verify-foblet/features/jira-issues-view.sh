# Read one issue with foblet jira view, in plain text or as JSON, on a self-hosted Jira and on Jira Cloud.
# touches: internal/cli/jira.go
# covers: foblet jira view
# expects: view prints plain text, one issue with its fields, links, subtasks, attachments, description and comments (README.md:   Output is plain text, or JSON with `--json`. The JSON has the same fields for both kinds of Jira; `view --json` adds every other field Jira sent, when it is not null, under `fields`.) -> View as text
# expects: view --json has the same fields for both kinds of Jira, and adds every other field Jira sent, when it is not null, under fields (README.md:   Output is plain text, or JSON with `--json`. The JSON has the same fields for both kinds of Jira; `view --json` adds every other field Jira sent, when it is not null, under `fields`.; internal/cli/jira.go: view, internal/cli/jira.go: print) -> View as JSON, View on Cloud
# expects: a view line has the key, summary, status, type, priority and assignee of the issue (internal/cli/jira.go: lineOf, internal/cli/jira.go: named) -> View as text, View as JSON
# expects: an assignee, reporter or comment author shows as "name (id)", a Cloud one with its account id, and "-" when there is none (internal/cli/jira.go: userOf, internal/cli/jira.go: String) -> View as text, View on Cloud, View bare issue
# expects: the times are shown as RFC 3339 (internal/cli/jira.go: when, internal/cli/jira.go: whenText) -> View as text, View as JSON
# expects: tabs and line breaks in a summary, status or link text become spaces in plain text (internal/cli/jira.go: cell) -> View as text
# expects: a priority the issue does not have shows as "-" (internal/cli/jira.go: orDash) -> View bare issue
# expects: view gives the issue's address in Jira (internal/cli/jira.go: browse) -> View as text, View with a trailing slash
# expects: a resolved issue shows its resolution, and labels, components, the parent and the sections links, subtasks and attachments appear only when the issue has them (internal/cli/jira.go: view) -> View as text, View a subtask, View bare issue
# expects: a link shows how it reads from this issue, "blocks" on the blocking one and "is blocked by" on the other (internal/cli/jira.go: view) -> View as text, View a subtask
# expects: view lists every comment in order, fetching the rest with further requests when the issue embeds only some (internal/cli/jira.go: allComments, internal/cli/jira.go: view) -> Page comments
# expects: view without exactly one key prints its usage (internal/cli/jira.go: view) -> Refuse bad view
# expects: view of an issue Jira does not have shows Jira's refusal (internal/cli/jira.go: view) -> Refuse bad view

host=jira-issues-view.example.com
cloud=jira-issues-view.atlassian.net
j() { box dev foblet jira --url "https://$host" "$@"; }
jc() { box dev foblet jira --url "https://$cloud" "$@"; }
refuse() {
  local out=$1
  shift
  if "$@" > "$out" 2>&1; then
    echo "expected a refusal from: $*"
    exit 1
  fi
}
# seed <url> <user>: VW-1 has everything, VW-2 is its subtask, VW-3 is blocked by it, VW-4 has nothing
seed() {
  local url=$1 user=$2 run="box dev foblet jira --url $1"
  $run create --project VW --type Task --summary $'verify-view rich\tissue' --description $'Description line 1\nline 2 *wiki*' \
    --field labels='["verify-view-l1","verify-view-l2"]' --field components='[{"name":"verify-view-c1"},{"name":"verify-view-c2"}]' \
    --field customfield_10001=5 --field priority='{"name":"High"}' > /dev/null
  $run create --project VW --type Task --summary 'verify-view subtask' --field parent='{"key":"VW-1"}' > /dev/null
  $run create --project VW --type Bug --summary 'verify-view blocked' > /dev/null
  $run create --project VW --type Task --summary 'verify-view bare' --field priority=null > /dev/null
  $run link VW-1 Blocks VW-3 > /dev/null
  $run assign VW-1 "$user" > /dev/null
  for n in 1 2 3 4 5; do $run comment VW-1 "verify-view comment $n" > /dev/null; done
  box root sh -c 'printf "attachment body\n" > /tmp/verify-view-note.txt && chmod 644 /tmp/verify-view-note.txt'
  $run attachment upload VW-1 /tmp/verify-view-note.txt > /dev/null
  $run transition VW-1 Start > /dev/null
  $run transition VW-1 Resolve --field resolution='{"name":"Fixed"}' > /dev/null
}
cleanup() {
  stub forget "$host" || true
  stub forget "$cloud" || true
}
cleanup

step "Start box" "A fresh box with a self-hosted Jira holding a rich issue VW-1, its subtask, a blocked issue and a bare one."
box up > /dev/null
jira-entry "$host" verify-view-user verify-view-pass
seed "https://$host" verify-view-user

step "View as text" "foblet jira view VW-1 prints its summary with the tab as a space, its address, fields, links, subtasks, attachments, description and comments."
j view VW-1 | tee "$EVIDENCE/view.txt"
grep -q -x 'VW-1  verify-view rich issue' "$EVIDENCE/view.txt"
grep -q -x "https://$host/browse/VW-1" "$EVIDENCE/view.txt"
grep -q -E '^type +Task$' "$EVIDENCE/view.txt"
grep -q -E '^status +Done$' "$EVIDENCE/view.txt"
grep -q -E '^resolution +Fixed$' "$EVIDENCE/view.txt"
grep -q -E '^priority +High$' "$EVIDENCE/view.txt"
grep -q -E '^assignee +User verify-view-user \(verify-view-user\)$' "$EVIDENCE/view.txt"
grep -q -E '^reporter +User verify-view-user \(verify-view-user\)$' "$EVIDENCE/view.txt"
grep -q -E '^created +[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$EVIDENCE/view.txt"
grep -q -E '^updated +[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$EVIDENCE/view.txt"
grep -q -E '^labels +verify-view-l1, verify-view-l2$' "$EVIDENCE/view.txt"
grep -q -E '^components +verify-view-c1, verify-view-c2$' "$EVIDENCE/view.txt"
grep -q -x 'links' "$EVIDENCE/view.txt"
grep -q -E '^  blocks +VW-3 +To Do +verify-view blocked$' "$EVIDENCE/view.txt"
grep -q -x 'subtasks' "$EVIDENCE/view.txt"
grep -q -E '^  VW-2 +To Do +verify-view subtask$' "$EVIDENCE/view.txt"
grep -q -x 'attachments' "$EVIDENCE/view.txt"
grep -q -E '^  [0-9]+ +verify-view-note.txt +16 bytes +application/octet-stream$' "$EVIDENCE/view.txt"
grep -q -x 'description' "$EVIDENCE/view.txt"
grep -q -x 'Description line 1' "$EVIDENCE/view.txt"
grep -q -x 'line 2 \*wiki\*' "$EVIDENCE/view.txt"
grep -q -E '^comment 10001 by User verify-view-user \(verify-view-user\), [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$EVIDENCE/view.txt"
grep -q -x 'verify-view comment 1' "$EVIDENCE/view.txt"
if grep -q -E '^parent ' "$EVIDENCE/view.txt"; then echo "VW-1 has no parent"; exit 1; fi

step "View as JSON" "foblet jira --json view VW-1 has the issue's fields, its other non-null fields under fields, and nothing null there."
j --json view VW-1 > "$EVIDENCE/view-self.json"
jq -e '.key == "VW-1" and .summary == "verify-view rich\tissue" and .status == "Done" and .type == "Task" and .priority == "High"
  and .resolution == "Fixed" and .assignee == {"displayName": "User verify-view-user", "name": "verify-view-user"}
  and .reporter.name == "verify-view-user" and (.updated | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")) and (.created | test("Z$"))
  and .url == "https://'"$host"'/browse/VW-1" and .labels == ["verify-view-l1","verify-view-l2"] and .components == ["verify-view-c1","verify-view-c2"]
  and .description == "Description line 1\nline 2 *wiki*" and (.links | length) == 1 and (.subtasks | length) == 1
  and (.attachments | length) == 1 and .attachments[0].filename == "verify-view-note.txt" and .attachments[0].size == 16
  and (.attachments[0].created | test("Z$")) and (.comments | length) == 5' "$EVIDENCE/view-self.json" > /dev/null
jq -e '.fields.customfield_10001 == 5 and .fields.project.key == "VW" and (.fields | has("customfield_99999") | not)
  and (.fields | has("summary") | not) and all(.fields[]; . != null)' "$EVIDENCE/view-self.json" > /dev/null

step "View a subtask" "foblet jira view VW-2 shows its parent, and VW-3 shows it is blocked by VW-1."
j view VW-2 | tee "$EVIDENCE/view-sub.txt"
grep -q -E '^parent +VW-1$' "$EVIDENCE/view-sub.txt"
j view VW-3 | tee "$EVIDENCE/view-blocked.txt"
grep -q -E '^  is blocked by +VW-1 +Done +verify-view rich issue$' "$EVIDENCE/view-blocked.txt"
j --json view VW-2 | jq -e '.parent == "VW-1"' > /dev/null

step "View bare issue" "foblet jira view VW-4 shows a dash for the missing priority and assignee, and none of the optional lines or sections."
j view VW-4 | tee "$EVIDENCE/view-bare.txt"
grep -q -E '^priority +-$' "$EVIDENCE/view-bare.txt"
grep -q -E '^assignee +-$' "$EVIDENCE/view-bare.txt"
for word in resolution labels components parent links subtasks attachments description comment; do
  if grep -q -E "^$word" "$EVIDENCE/view-bare.txt"; then echo "VW-4 printed $word"; exit 1; fi
done
j --json view VW-4 | jq -e '.assignee == null and (has("priority") | not) and .links == [] and .subtasks == [] and .attachments == [] and .comments == [] and .labels == [] and .components == []' > /dev/null

step "Page comments" "foblet jira view lists all five comments in order though the issue embeds three, by asking for the comment pages."
jq -e '[.comments[].id] == ["10001","10002","10003","10004","10005"] and [.comments[].body] == ["verify-view comment 1","verify-view comment 2","verify-view comment 3","verify-view comment 4","verify-view comment 5"]' "$EVIDENCE/view-self.json" > /dev/null
stub requests "$host" > "$EVIDENCE/requests.json"
jq -e 'any(.[]; .method == "GET" and (tostring | contains("/rest/api/2/issue/VW-1/comment")) and (tostring | contains("startAt=0")))' "$EVIDENCE/requests.json" > /dev/null
grep -q -x 'verify-view comment 5' "$EVIDENCE/view.txt"

step "View on Cloud" "On a Jira Cloud the same issue gives the same JSON fields, with the account id in place of the username."
jira-entry "$cloud" verify-view@example.com verify-view-token
seed "https://$cloud" verify-view@example.com
jc --json view VW-1 > "$EVIDENCE/view-cloud.json"
test "$(jq -c -S 'keys' "$EVIDENCE/view-self.json")" = "$(jq -c -S 'keys' "$EVIDENCE/view-cloud.json")"
test "$(jq -c -S '.fields | keys' "$EVIDENCE/view-self.json")" = "$(jq -c -S '.fields | keys' "$EVIDENCE/view-cloud.json")"
jq -e '.assignee == {"displayName": "User verify-view@example.com", "accountId": "verify-view@example.com"} and .reporter.accountId == "verify-view@example.com"
  and .url == "https://'"$cloud"'/browse/VW-1" and (.comments | length) == 5 and .comments[0].author.accountId == "verify-view@example.com"' "$EVIDENCE/view-cloud.json" > /dev/null
jc view VW-1 | tee "$EVIDENCE/view-cloud.txt"
grep -q -E '^assignee +User verify-view@example.com \(verify-view@example.com\)$' "$EVIDENCE/view-cloud.txt"

step "View with a trailing slash" "foblet jira --url with a slash at its end gives the address without a doubled slash."
box dev foblet jira --url "https://$host/" --json view VW-3 | jq -e --arg url "https://$host/browse/VW-3" '.url == $url' > /dev/null

step "Refuse bad view" "foblet jira view with no key prints its usage, and with a key Jira does not have shows Jira's refusal."
refuse "$EVIDENCE/nokey.txt" j view
grep -q 'usage: foblet jira --url <jira address> view <key>' "$EVIDENCE/nokey.txt"
refuse "$EVIDENCE/missing.txt" j view VW-99
grep -q 'Issue does not exist or you do not have permission to see it' "$EVIDENCE/missing.txt"
