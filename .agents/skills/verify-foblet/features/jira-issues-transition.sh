# List an issue's transitions and move it with foblet jira transition, by transition id, name or target status.
# touches: internal/cli/jira.go
# covers: foblet jira transition
# expects: transition moves the issue by a transition or status name, and with no name lists its transitions (README.md:   | `transition <key> [<name>] [--field <id>=<value>]...` | moves the issue by a transition or status name; with no name, lists its transitions |) -> List transitions, Move by name, Move by id, Move by status
# expects: transition with no name lists each transition of the issue with its id, name and target status, as text or as JSON, and moves nothing (jira.go: transition, jira.go: print) -> List transitions
# expects: a name is matched against the transition ids, names and target statuses, ignoring case, and the move says which status the issue reached (jira.go: transition, jira.go: print) -> Move by name, Move by id, Move by status
# expects: with --json a move prints the key, the transition and the status (jira.go: transition, jira.go: print) -> Move by id
# expects: a name that matches more than one transition is refused, asking for the id and listing the transitions (jira.go: transition) -> Ambiguous name
# expects: a name that matches no transition is refused, listing the transitions (jira.go: transition) -> Unknown name
# expects: --field values are sent with the move, as JSON when the value is JSON and as text otherwise (jira.go: transition, jira.go: fieldFlag) -> Move with fields
# expects: a transition that needs a field Jira does not get is refused with Jira's field error (jira.go: transition) -> Move needs field
# expects: --field without <id>=<value> is refused (jira.go: fieldFlag) -> Refuse bad field
# expects: transition with no key, or with more than a key and a name, prints its usage (jira.go: transition) -> Refuse wrong arguments
# expects: transition of an issue Jira does not have prints Jira's refusal (jira.go: transition) -> Unknown issue

host=jira-issues-transition.example.com
url=https://$host

cleanup() { stub forget "$host" || true; }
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
# status_is <status>: the issue's status, read with view
status_is() { jira view "$key" | grep -q -E "^status +$1\$"; }

step "Start box" "A fresh box boots with a Jira on the stub and its entry; an issue is made in To Do."
cleanup
box up > /dev/null
jira-entry "$host" verify-bob verify-issues-transition-secret-1
jira create --project VTR --type Task --summary verify-issues-transition-first > "$EVIDENCE/create.txt"
key=$(awk '{print $2}' "$EVIDENCE/create.txt")
test "$key" = VTR-1
status_is "To Do"

step "List transitions" "transition with no name lists the three transitions out of To Do as text and as JSON, and the issue stays in To Do."
jira transition "$key" | tee "$EVIDENCE/list.txt"
grep -q -x '11  Start   -> In Progress' "$EVIDENCE/list.txt"
grep -q -x '21  Finish  -> Done' "$EVIDENCE/list.txt"
grep -q -x '41  Close   -> Done' "$EVIDENCE/list.txt"
test "$(wc -l < "$EVIDENCE/list.txt")" -eq 3
jira --json transition "$key" > "$EVIDENCE/list.json"
jq -e '. == [{"id":"11","name":"Start","to":"In Progress"},{"id":"21","name":"Finish","to":"Done"},{"id":"41","name":"Close","to":"Done"}]' "$EVIDENCE/list.json" > /dev/null
status_is "To Do"

step "Move by name" "transition with the name start, in lower case, moves the issue to In Progress."
jira transition "$key" start | tee "$EVIDENCE/move-name.txt"
grep -q -x "moved $key to In Progress" "$EVIDENCE/move-name.txt"
status_is "In Progress"

step "Move by id" "transition with the id 61 and --json moves the issue back to To Do and prints the key, transition and status."
jira --json transition "$key" 61 > "$EVIDENCE/move-id.json"
jq -e --arg k "$key" '. == {"key": $k, "transition": "Stop", "status": "To Do"}' "$EVIDENCE/move-id.json" > /dev/null
status_is "To Do"

step "Move by status" "transition with the status name In Progress moves the issue through the transition that leads there."
jira transition "$key" "in progress" | tee "$EVIDENCE/move-status.txt"
grep -q -x "moved $key to In Progress" "$EVIDENCE/move-status.txt"
status_is "In Progress"

step "Move needs field" "transition resolve without a resolution is refused with Jira's field error, and the issue stays in In Progress."
fails needs-field jira transition "$key" resolve
grep -q -x "foblet: Jira answered 400 Bad Request: resolution: Field 'resolution' is required" "$EVIDENCE/needs-field.txt"
status_is "In Progress"

step "Move with fields" "transition resolve with --field of a JSON object, a number and plain text moves the issue to Done, and the move carried each value as JSON or text."
jira transition "$key" resolve --field 'resolution={"name":"Fixed"}' --field customfield_7=5 --field 'customfield_8=plain text' | tee "$EVIDENCE/move-fields.txt"
grep -q -x "moved $key to Done" "$EVIDENCE/move-fields.txt"
status_is "Done"
stub requests "$host" > "$EVIDENCE/requests.json"
jq -e 'any(.[]; .method == "POST" and (.path | endswith("/transitions")) and (.body | fromjson | .transition.id == "51" and .fields == {"resolution": {"name": "Fixed"}, "customfield_7": 5, "customfield_8": "plain text"}))' "$EVIDENCE/requests.json" > /dev/null

step "Ambiguous name" "After reopening, transition done matches Finish and Close, is refused asking for the id with the list, and the issue stays in To Do."
jira transition "$key" reopen > /dev/null
fails ambiguous jira transition "$key" done
grep -q -x "foblet: more than one transition of $key matches \"done\": give its id. The transitions are:" "$EVIDENCE/ambiguous.txt"
grep -q -x '21  Finish  -> Done' "$EVIDENCE/ambiguous.txt"
grep -q -x '41  Close   -> Done' "$EVIDENCE/ambiguous.txt"
status_is "To Do"

step "Unknown name" "transition with a name no transition has is refused with the list, and the issue stays in To Do."
fails unknown-name jira transition "$key" nothing-like-it
grep -q -x "foblet: no transition of $key is or leads to \"nothing-like-it\". The transitions are:" "$EVIDENCE/unknown-name.txt"
grep -q -x '11  Start   -> In Progress' "$EVIDENCE/unknown-name.txt"
status_is "To Do"

step "Refuse bad field" "--field with no equals sign, and with an empty id, are refused and nothing moves."
fails bad-field jira transition "$key" start --field novalue
grep -q 'give a field as <id>=<value>, got "novalue"' "$EVIDENCE/bad-field.txt"
fails empty-id jira transition "$key" start --field =5
grep -q 'give a field as <id>=<value>, got "=5"' "$EVIDENCE/empty-id.txt"
status_is "To Do"

step "Refuse wrong arguments" "transition with no key, and with a key and two names, print the transition usage."
fails no-key jira transition
grep -q -x 'foblet: usage: foblet jira --url <jira address> transition <key> \[<name>\] \[--field <id>=<value>\]...' "$EVIDENCE/no-key.txt"
fails three jira transition "$key" start finish
grep -q -x 'foblet: usage: foblet jira --url <jira address> transition <key> \[<name>\] \[--field <id>=<value>\]...' "$EVIDENCE/three.txt"
status_is "To Do"

step "Unknown issue" "transition of an issue that does not exist prints Jira's refusal."
fails unknown-issue jira transition VTR-99 start
grep -q -x 'foblet: Jira answered 404 Not Found: Issue does not exist or you do not have permission to see it.' "$EVIDENCE/unknown-issue.txt"
