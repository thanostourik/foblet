# Assign an issue to a user or unassign it with foblet jira assign, and link two issues with foblet jira link.
# touches: internal/cli/jira.go
# covers: foblet jira assign, foblet jira link
# expects: assign takes a username on a self-hosted Jira and says "assigned <key> to <user>" (internal/cli/jira.go: assign) -> Assign user
# expects: on Jira Cloud assign takes an account id (internal/cli/jira.go: assign) -> Assign on Cloud
# expects: assign with "none" unassigns the issue and says "unassigned <key>" (internal/cli/jira.go: assign) -> Unassign
# expects: with --json, assign and link print JSON instead of plain text (internal/cli/jira.go: print) -> Assign as JSON, Link as JSON
# expects: assign to a user Jira does not know, or on an issue it does not have, shows Jira's refusal and changes nothing (internal/cli/jira.go: assign, internal/cli/jira.go: issuePath) -> Refuse bad assign
# expects: assign without exactly one key and one user prints its usage (internal/cli/jira.go: assign) -> Refuse bad assign
# expects: `link PROJ-1 Blocks PROJ-2` makes PROJ-1 block PROJ-2 (README.md:   | `link <key> <type> <other key>` | `link PROJ-1 Blocks PROJ-2` makes PROJ-1 block PROJ-2 |) -> Link issues
# expects: link says "linked <key> to <other key> (<type>)" (internal/cli/jira.go: link) -> Link issues
# expects: link of a link type or an issue Jira does not have shows Jira's refusal and links nothing (internal/cli/jira.go: link) -> Refuse bad link
# expects: link without exactly one key, one type and one other key prints its usage (internal/cli/jira.go: link) -> Refuse bad link

host=jira-issues-assign-link.example.com
cloud=jira-issues-assign-link.atlassian.net
j() { box dev foblet jira --url "https://$host" "$@"; }
jc() { box dev foblet jira --url "https://$cloud" "$@"; }
state() { stub jira-state "$1" > "$EVIDENCE/state-$1.json"; }
refuse() {
  local out=$1
  shift
  if "$@" > "$out" 2>&1; then
    echo "expected a refusal from: $*"
    exit 1
  fi
}
cleanup() {
  stub forget "$host" || true
  stub forget "$cloud" || true
}
cleanup

step "Start box" "A fresh box with a self-hosted Jira and a Jira Cloud on the stub, each with issues AL-1 and AL-2 and a user who can be assigned."
box up > /dev/null
jira-entry "$host" verify-assign-link-user verify-assign-link-pass
stub jira "$host" '{"users":{"verify-assign-link-user":"verify-assign-link-pass"},"assignable":["verify-assign-link-other"]}' > /dev/null
jira-entry "$cloud" verify-assign-link@example.com verify-assign-link-token
stub jira "$cloud" '{"users":{"verify-assign-link@example.com":"verify-assign-link-token"},"assignable":["verify-assign-link-account-2"]}' > /dev/null
for n in 1 2; do
  j create --project AL --type Task --summary "verify-assign-link issue $n" > /dev/null
  jc create --project AL --type Task --summary "verify-assign-link cloud issue $n" > /dev/null
done

step "Assign user" "foblet jira assign AL-1 with a username assigns the issue to that user, and view shows the assignee."
j assign AL-1 verify-assign-link-other | tee "$EVIDENCE/assign.txt"
grep -q -x 'assigned AL-1 to verify-assign-link-other' "$EVIDENCE/assign.txt"
state "$host"
jq -e '.issues["AL-1"].fields.assignee.name == "verify-assign-link-other"' "$EVIDENCE/state-$host.json" > /dev/null
j --json view AL-1 | jq -e '.assignee.name == "verify-assign-link-other"' > /dev/null
stub requests "$host" | jq -e 'any(.[]; .method == "PUT" and (.path | endswith("/rest/api/2/issue/AL-1/assignee")) and ((.body | fromjson) == {"name": "verify-assign-link-other"}))' > /dev/null

step "Unassign" "foblet jira assign AL-1 none unassigns the issue and says so."
j assign AL-1 none | tee "$EVIDENCE/unassign.txt"
grep -q -x 'unassigned AL-1' "$EVIDENCE/unassign.txt"
state "$host"
jq -e '.issues["AL-1"].fields.assignee == null' "$EVIDENCE/state-$host.json" > /dev/null

step "Assign as JSON" "foblet jira --json assign prints the key and the assignee as JSON, and null for none."
j --json assign AL-1 verify-assign-link-user | jq -e '.key == "AL-1" and .assignee == "verify-assign-link-user"' > /dev/null
j --json assign AL-1 none | jq -e '.key == "AL-1" and .assignee == null' > /dev/null
state "$host"
jq -e '.issues["AL-1"].fields.assignee == null' "$EVIDENCE/state-$host.json" > /dev/null

step "Refuse bad assign" "foblet jira assign of an unknown user or issue shows Jira's refusal, and with no user prints the usage; the assignee stays."
j assign AL-2 verify-assign-link-user > /dev/null
refuse "$EVIDENCE/nobody.txt" j assign AL-2 verify-assign-link-nobody
grep -q "User 'verify-assign-link-nobody' does not exist" "$EVIDENCE/nobody.txt"
refuse "$EVIDENCE/missing.txt" j assign AL-99 verify-assign-link-user
grep -q 'Issue does not exist or you do not have permission to see it' "$EVIDENCE/missing.txt"
refuse "$EVIDENCE/nouser.txt" j assign AL-2
grep -q 'usage: foblet jira --url <jira address> assign <key> <user>' "$EVIDENCE/nouser.txt"
state "$host"
jq -e '.issues["AL-2"].fields.assignee.name == "verify-assign-link-user"' "$EVIDENCE/state-$host.json" > /dev/null

step "Assign on Cloud" "On a Jira Cloud foblet jira assign sends the account id, and none unassigns."
jc assign AL-1 verify-assign-link-account-2 | tee "$EVIDENCE/assign-cloud.txt"
grep -q -x 'assigned AL-1 to verify-assign-link-account-2' "$EVIDENCE/assign-cloud.txt"
state "$cloud"
jq -e '.issues["AL-1"].fields.assignee.accountId == "verify-assign-link-account-2"' "$EVIDENCE/state-$cloud.json" > /dev/null
stub requests "$cloud" | jq -e 'any(.[]; .method == "PUT" and (.path | endswith("/rest/api/2/issue/AL-1/assignee")) and ((.body | fromjson) == {"accountId": "verify-assign-link-account-2"}))' > /dev/null
jc assign AL-1 none | grep -q -x 'unassigned AL-1'
state "$cloud"
jq -e '.issues["AL-1"].fields.assignee == null' "$EVIDENCE/state-$cloud.json" > /dev/null

step "Link issues" "foblet jira link AL-1 Blocks AL-2 makes AL-1 block AL-2: AL-1 shows blocks, AL-2 shows is blocked by."
j link AL-1 Blocks AL-2 | tee "$EVIDENCE/link.txt"
grep -q -x 'linked AL-1 to AL-2 (Blocks)' "$EVIDENCE/link.txt"
state "$host"
jq -e '(.issues["AL-1"].fields.issuelinks | length == 1 and .[0].outwardIssue.key == "AL-2" and .[0].type.name == "Blocks")
  and (.issues["AL-2"].fields.issuelinks | length == 1 and .[0].inwardIssue.key == "AL-1")' "$EVIDENCE/state-$host.json" > /dev/null
j --json view AL-1 | jq -e '.links == [{"relation": "blocks", "key": "AL-2", "summary": "verify-assign-link issue 2", "status": "To Do"}]' > /dev/null
j --json view AL-2 | jq -e '.links[0].relation == "is blocked by" and .links[0].key == "AL-1"' > /dev/null
stub requests "$host" | jq -e 'any(.[]; .method == "POST" and (.path | endswith("/rest/api/2/issueLink")) and ((.body | fromjson) | .inwardIssue.key == "AL-1" and .outwardIssue.key == "AL-2" and .type.name == "Blocks"))' > /dev/null

step "Link as JSON" "foblet jira --json link prints the key, the type and the other key as JSON."
j --json link AL-2 Relates AL-1 | jq -e '. == {"key": "AL-2", "type": "Relates", "other": "AL-1"}' > /dev/null
j --json view AL-2 | jq -e 'any(.links[]; .relation == "relates to" and .key == "AL-1")' > /dev/null

step "Refuse bad link" "foblet jira link of an unknown type or issue shows Jira's refusal, and with a missing argument prints the usage; no link is added."
refuse "$EVIDENCE/type.txt" j link AL-1 Nope AL-2
grep -q "No issue link type with name 'Nope' found" "$EVIDENCE/type.txt"
refuse "$EVIDENCE/issue.txt" j link AL-1 Blocks AL-99
grep -q 'Issue Does Not Exist' "$EVIDENCE/issue.txt"
refuse "$EVIDENCE/args.txt" j link AL-1 Blocks
grep -q 'usage: foblet jira --url <jira address> link <key> <type> <other key>' "$EVIDENCE/args.txt"
state "$host"
jq -e '(.issues["AL-1"].fields.issuelinks | length) == 2' "$EVIDENCE/state-$host.json" > /dev/null
