# Change an issue's summary, description and fields with foblet jira edit, and add comments with foblet jira comment, as plain text through Jira's API version 2.
# touches: internal/cli/jira.go
# covers: foblet jira edit, foblet jira comment
# expects: edit changes fields (README.md:   | `edit <key> [--summary <text>] [--description <text>] [--field <id>=<value>]...` | changes fields |) -> Edit fields
# expects: edit sends the summary, the description and every --field in one change, and says "updated <key>" (internal/cli/jira.go: edit) -> Edit fields
# expects: a --field value that is JSON is sent as JSON, any other value as text (internal/cli/jira.go: fieldFlag) -> Edit fields
# expects: a --field without <id>=<value>, or with an empty id, is refused (internal/cli/jira.go: fieldFlag) -> Refuse bad edit
# expects: a --description given as "-" is read from standard input (internal/cli/jira.go: text, internal/cli/jira.go: edit) -> Edit description from stdin
# expects: an empty --description is sent, and clears the description (internal/cli/jira.go: edit) -> Clear description
# expects: edit with no --summary, --description or --field is refused (internal/cli/jira.go: edit) -> Refuse bad edit
# expects: edit without exactly one issue key prints its usage (internal/cli/jira.go: edit) -> Refuse bad edit
# expects: with --json, edit and comment print JSON instead of plain text (internal/cli/jira.go: print) -> Edit as JSON, Comment as JSON
# expects: comment adds a comment (README.md:   | `comment <key> <text>` | adds a comment |) -> Add comment
# expects: comment posts the text to the issue and says "added comment <id> to <key>" (internal/cli/jira.go: comment) -> Add comment
# expects: a comment text given as "-" is read from standard input (internal/cli/jira.go: text, internal/cli/jira.go: comment) -> Comment from stdin
# expects: a comment that is empty or only blanks is refused (internal/cli/jira.go: comment) -> Refuse empty comment
# expects: comment without exactly one key and one text prints its usage (internal/cli/jira.go: comment) -> Refuse empty comment
# expects: Issues are read and written through Jira's API version 2, which takes descriptions and comments as plain text (README.md:   Issues are read and written through Jira's API version 2, which takes descriptions and comments as plain text (Jira's wiki markup).) -> Send plain text through API v2

host=jira-issues-edit-comment.example.com
cloud=jira-issues-edit-comment.atlassian.net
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

step "Start box" "A fresh box with a self-hosted Jira and a Jira Cloud on the stub, each holding the issue VEC-1."
box up > /dev/null
jira-entry "$host" verify-edit-comment-user verify-edit-comment-pass
jira-entry "$cloud" verify-edit-comment@example.com verify-edit-comment-token
j create --project VEC --type Task --summary 'verify-edit-comment original' --description 'original description' | tee "$EVIDENCE/create.txt"
grep -q '^created VEC-1 ' "$EVIDENCE/create.txt"
jc create --project VEC --type Task --summary 'verify-edit-comment cloud original' --description 'cloud original' > /dev/null

step "Edit fields" "foblet jira edit with --summary, --description and several --field changes all of them, JSON values as JSON and other values as text."
j edit VEC-1 --summary 'verify-edit-comment changed' --description 'Wiki *bold* and _italic_ {{mono}}' \
  --field labels='["verify-edit-comment-a","verify-edit-comment-b"]' --field customfield_10001=7 \
  --field customfield_10002='plain words' --field customfield_10003='{"k":"v"}' | tee "$EVIDENCE/edit.txt"
grep -q -x 'updated VEC-1' "$EVIDENCE/edit.txt"
state "$host"
jq -e '.issues["VEC-1"].fields | .summary == "verify-edit-comment changed" and .description == "Wiki *bold* and _italic_ {{mono}}"
  and .labels == ["verify-edit-comment-a","verify-edit-comment-b"] and .customfield_10001 == 7
  and .customfield_10002 == "plain words" and .customfield_10003 == {"k":"v"}' "$EVIDENCE/state-$host.json" > /dev/null

step "Edit description from stdin" "foblet jira edit --description - takes the new description from standard input and leaves the summary alone."
printf 'line one\nline two' | j edit VEC-1 --description - > /dev/null
state "$host"
jq -e '.issues["VEC-1"].fields | .description == "line one\nline two" and .summary == "verify-edit-comment changed"' "$EVIDENCE/state-$host.json" > /dev/null

step "Clear description" "foblet jira edit --description with an empty text sends it, and the issue has no description."
j edit VEC-1 --description '' > /dev/null
state "$host"
jq -e '.issues["VEC-1"].fields | .description == null and .summary == "verify-edit-comment changed"' "$EVIDENCE/state-$host.json" > /dev/null

step "Edit as JSON" "foblet jira --json edit prints the key as JSON."
j --json edit VEC-1 --summary 'verify-edit-comment json' | tee "$EVIDENCE/edit-json.txt" | jq -e '.key == "VEC-1"' > /dev/null
state "$host"
jq -e '.issues["VEC-1"].fields.summary == "verify-edit-comment json"' "$EVIDENCE/state-$host.json" > /dev/null

step "Refuse bad edit" "foblet jira edit with nothing to change, a --field with no <id>=<value>, an empty field id or no key is refused and changes nothing."
refuse "$EVIDENCE/nothing.txt" j edit VEC-1
grep -q 'nothing to change: give --summary, --description or --field' "$EVIDENCE/nothing.txt"
refuse "$EVIDENCE/field-bare.txt" j edit VEC-1 --field nothing
grep -q 'give a field as <id>=<value>, got "nothing"' "$EVIDENCE/field-bare.txt"
refuse "$EVIDENCE/field-empty.txt" j edit VEC-1 --field =5
grep -q 'give a field as <id>=<value>, got "=5"' "$EVIDENCE/field-empty.txt"
refuse "$EVIDENCE/nokey.txt" j edit --summary x
grep -q 'usage: foblet jira --url <jira address> edit <key> \[--summary <text>\] \[--description <text>\] \[--field <id>=<value>\]...' "$EVIDENCE/nokey.txt"
state "$host"
jq -e '.issues["VEC-1"].fields.summary == "verify-edit-comment json"' "$EVIDENCE/state-$host.json" > /dev/null

step "Add comment" "foblet jira comment adds the text to the issue as a comment and says which."
j comment VEC-1 'First *bold* comment with _wiki_ and {{mono}}' | tee "$EVIDENCE/comment.txt"
grep -q -x 'added comment 10001 to VEC-1' "$EVIDENCE/comment.txt"
state "$host"
jq -e '.issues["VEC-1"].fields.comment | .total == 1 and .comments[0].body == "First *bold* comment with _wiki_ and {{mono}}"' "$EVIDENCE/state-$host.json" > /dev/null

step "Comment from stdin" "foblet jira comment VEC-1 - takes the comment from standard input, line breaks kept."
printf 'multi\nline comment' | j comment VEC-1 - > /dev/null
state "$host"
jq -e '.issues["VEC-1"].fields.comment | .total == 2 and .comments[1].body == "multi\nline comment"' "$EVIDENCE/state-$host.json" > /dev/null

step "Comment as JSON" "foblet jira --json comment prints the key and the new comment's id as JSON."
j --json comment VEC-1 'third comment' | tee "$EVIDENCE/comment-json.txt" | jq -e '.key == "VEC-1" and .id == "10003"' > /dev/null
state "$host"
jq -e '.issues["VEC-1"].fields.comment.total == 3' "$EVIDENCE/state-$host.json" > /dev/null

step "Refuse empty comment" "foblet jira comment with blanks only, an empty stdin or a missing text is refused and adds no comment."
refuse "$EVIDENCE/blank.txt" j comment VEC-1 '   '
grep -q 'the comment is empty' "$EVIDENCE/blank.txt"
if printf '' | j comment VEC-1 - > "$EVIDENCE/empty-stdin.txt" 2>&1; then exit 1; fi
grep -q 'the comment is empty' "$EVIDENCE/empty-stdin.txt"
refuse "$EVIDENCE/notext.txt" j comment VEC-1
grep -q 'usage: foblet jira --url <jira address> comment <key> <text>' "$EVIDENCE/notext.txt"
state "$host"
jq -e '.issues["VEC-1"].fields.comment.total == 3' "$EVIDENCE/state-$host.json" > /dev/null

step "Send plain text through API v2" "On both kinds of Jira, edit and comment send the description and the comment as plain strings to /rest/api/2/ paths."
jc edit VEC-1 --summary 'verify-edit-comment cloud changed' --description 'cloud *wiki* description' > /dev/null
jc comment VEC-1 'cloud *wiki* comment' > /dev/null
state "$cloud"
jq -e '.issues["VEC-1"].fields | .summary == "verify-edit-comment cloud changed" and .description == "cloud *wiki* description"
  and .comment.comments[0].body == "cloud *wiki* comment"' "$EVIDENCE/state-$cloud.json" > /dev/null
stub requests "$host" > "$EVIDENCE/requests-self.json"
stub requests "$cloud" > "$EVIDENCE/requests-cloud.json"
for file in requests-self requests-cloud; do
  jq -e '(any(.[]; .method == "PUT" and (.path | endswith("/rest/api/2/issue/VEC-1")) and ((.body | fromjson | .fields.description) | type == "string")))
    and (any(.[]; .method == "POST" and (.path | endswith("/rest/api/2/issue/VEC-1/comment")) and ((.body | fromjson | .body) | type == "string")))' "$EVIDENCE/$file.json" > /dev/null
done
