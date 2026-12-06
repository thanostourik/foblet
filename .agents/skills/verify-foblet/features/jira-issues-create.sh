# Create Jira issues with foblet jira create: fields, descriptions from standard input and --field values.
# touches: internal/cli/jira.go
# covers: foblet jira create
# expects: create makes a new issue from --project, --type and --summary, and says which (README.md:   | `create --project <key> --type <name> --summary <text> [--description <text>] [--field <id>=<value>]...` | a new issue |) -> Create issue
# expects: a --description given as - is read from standard input (README.md:   A `--description`, a comment's text or `--data` given as `-` is read from standard input. Put `--` before a text or file name that starts with `-`. The value of `--field` is JSON, such as `5`, `"text"` or `["a","b"]`; a value that is not JSON is taken as text.) -> Create with every field
# expects: a --description that starts with a dash is taken as the text, and -- ends the flags (README.md:   A `--description`, a comment's text or `--data` given as `-` is read from standard input. Put `--` before a text or file name that starts with `-`. The value of `--field` is JSON, such as `5`, `"text"` or `["a","b"]`; a value that is not JSON is taken as text.) -> Create with dash text
# expects: a --field value that is JSON (5, "text", an array) is sent as JSON (README.md:   A `--description`, a comment's text or `--data` given as `-` is read from standard input. Put `--` before a text or file name that starts with `-`. The value of `--field` is JSON, such as `5`, `"text"` or `["a","b"]`; a value that is not JSON is taken as text.; jira.go: fieldFlag) -> Create with every field
# expects: a --field value that is not JSON is sent as text (README.md:   A `--description`, a comment's text or `--data` given as `-` is read from standard input. Put `--` before a text or file name that starts with `-`. The value of `--field` is JSON, such as `5`, `"text"` or `["a","b"]`; a value that is not JSON is taken as text.; jira.go: fieldFlag) -> Create with every field
# expects: a --field that is not <id>=<value> is refused (jira.go: fieldFlag) -> Refuse bad create
# expects: create sends the project, the type and the summary, and no description when none is given (jira.go: create) -> Create issue
# expects: create with a missing --project, --type or --summary, or with a positional argument, prints its usage (jira.go: create) -> Refuse bad create
# expects: a create that Jira refuses prints Jira's own message and makes no issue (jira.go: create) -> Refuse bad create
# expects: create prints the new key and its address under the Jira's /browse/ path, and --json prints key, id and url (jira.go: create, jira.go: print, jira.go: browse) -> Create issue, Create with dash text
# expects: a description from standard input keeps its line break, a text value is passed as it was typed (jira.go: text) -> Create with every field, Create with dash text

host=jira-jira-issues-create.example.com
cleanup() { stub forget "$host" || true; }

jira() { box dev foblet jira --url "https://$host" "$@"; }
fields() { stub jira-state "$host" | jq -c --arg key "$1" '.issues[$key]'; }

step "Start box" "A fresh box starts with a self-hosted Jira on the stub that takes the entry's login."
box up > /dev/null
jira-entry "$host" verify-bob verify-pw-2

step "Create issue" "create with only project, type and summary says 'created <key> <address>/browse/<key>', and the Jira holds that issue with no description."
jira create --project CRT --type Task --summary 'verify plain issue' | tee "$EVIDENCE/plain.txt"
grep -q -x "created CRT-1 https://$host/browse/CRT-1" "$EVIDENCE/plain.txt"
fields CRT-1 > "$EVIDENCE/plain-issue.json"
jq -e '.key == "CRT-1" and .fields.project.key == "CRT" and .fields.issuetype.name == "Task" and .fields.summary == "verify plain issue" and .fields.description == null and .fields.status.name == "To Do"' "$EVIDENCE/plain-issue.json" > /dev/null

step "Create with every field" "create with a description from standard input and --field values 5, \"text\", an array and plain text stores each, the description with its line break."
printf 'line one\nline two\n' | jira create --project CRT --type Bug --summary 'verify full issue' --description - --field 'labels=["verify-a","verify-b"]' --field customfield_10001=5 --field 'customfield_10002="quoted"' --field 'customfield_10003=["x","y"]' --field customfield_10004=plain-text | tee "$EVIDENCE/full.txt"
grep -q -x "created CRT-2 https://$host/browse/CRT-2" "$EVIDENCE/full.txt"
fields CRT-2 > "$EVIDENCE/full-issue.json"
jq -e '.fields.issuetype.name == "Bug" and .fields.summary == "verify full issue" and .fields.description == "line one\nline two\n" and .fields.labels == ["verify-a","verify-b"] and .fields.customfield_10001 == 5 and .fields.customfield_10002 == "quoted" and .fields.customfield_10003 == ["x","y"] and .fields.customfield_10004 == "plain-text"' "$EVIDENCE/full-issue.json" > /dev/null

step "Create with dash text" "A --description that starts with a dash is stored as typed, -- ends the flags, and --json prints key, id and url."
jira --json create --project CRT --type Story --summary 'verify dash issue' --description '-dash text' -- > "$EVIDENCE/dash.json"
jq -e --arg url "https://$host/browse/CRT-3" '.key == "CRT-3" and (.id | test("^[0-9]+$")) and .url == $url' "$EVIDENCE/dash.json" > /dev/null
fields CRT-3 > "$EVIDENCE/dash-issue.json"
jq -e '.fields.description == "-dash text" and .fields.issuetype.name == "Story"' "$EVIDENCE/dash-issue.json" > /dev/null

step "Refuse bad create" "create with a malformed --field, a missing flag, a positional argument or a type the Jira refuses each fail with a message, and the Jira gets no new issue."
if jira create --project CRT --type Task --summary x --field nofield > "$EVIDENCE/bad-field.txt" 2>&1; then exit 1; fi
grep -q 'give a field as <id>=<value>, got "nofield"' "$EVIDENCE/bad-field.txt"
if jira create --project CRT --type Task --summary x --field =5 > "$EVIDENCE/empty-id.txt" 2>&1; then exit 1; fi
grep -q 'give a field as <id>=<value>, got "=5"' "$EVIDENCE/empty-id.txt"
if jira create --project CRT --type Task > "$EVIDENCE/no-summary.txt" 2>&1; then exit 1; fi
grep -q -x 'foblet: usage: foblet jira --url <jira address> create --project <key> --type <name> --summary <text> \[--description <text>\] \[--field <id>=<value>\]...' "$EVIDENCE/no-summary.txt"
if jira create extra --project CRT --type Task --summary x > "$EVIDENCE/positional.txt" 2>&1; then exit 1; fi
grep -q -x 'foblet: usage: foblet jira --url <jira address> create --project <key> --type <name> --summary <text> \[--description <text>\] \[--field <id>=<value>\]...' "$EVIDENCE/positional.txt"
if jira create --project CRT --type Nope --summary x > "$EVIDENCE/bad-type.txt" 2>&1; then exit 1; fi
grep -q 'Jira answered 400 Bad Request: issuetype: Specify a valid issue type' "$EVIDENCE/bad-type.txt"
test "$(stub jira-state "$host" | jq '.issues | length')" -eq 3
