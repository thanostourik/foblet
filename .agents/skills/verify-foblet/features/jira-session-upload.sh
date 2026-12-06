# Attach files to a Jira issue with foblet jira attachment upload, streamed from disk, and resent when Jira ended the session.
# touches: internal/cli/jira.go internal/forward/jira.go
# covers: foblet jira attachment upload
# expects: upload adds the files to the issue (README.md:   | `attachment upload <key> <file>...` | adds files to the issue |) -> Upload files
# expects: attach sends each file as a multipart upload with the X-Atlassian-Token no-check header, its bytes streamed unchanged from disk (internal/cli/jira.go: attach, internal/cli/jira.go: upload) -> Upload files
# expects: upload says uploaded <file> to <key> as attachment <id> (<n> bytes) for each file, or prints them as JSON with --json (internal/cli/jira.go: upload) -> Upload files, Upload JSON
# expects: an upload answer whose id and created are numbers is read, and the created time in milliseconds prints as RFC 3339 UTC (internal/cli/jira.go: UnmarshalJSON, internal/cli/jira.go: when) -> Numeric answer
# expects: an upload answer whose id is neither text nor a number fails (internal/cli/jira.go: UnmarshalJSON) -> Bad answer
# expects: a file that does not exist, or is not a regular file such as a folder or a named pipe, is refused before it is opened (internal/cli/jira.go: attach) -> Refuse bad files
# expects: the files Jira took are shown before the error of the next one that failed (internal/cli/jira.go: upload) -> Refuse bad files
# expects: an issue Jira does not have fails with Jira's message (internal/cli/jira.go: attach) -> Refuse issue
# expects: upload with no file prints its usage (internal/cli/jira.go: upload) -> Refuse issue
# expects: a write with a body whose session Jira ended is sent again on a new login, with the body it kept (internal/forward/jira.go: RoundTrip) -> Resend after ended session
# expects: a write with a body over 16 MiB, whose session Jira ended, is not sent twice, and says to send it again (internal/forward/jira.go: RoundTrip) -> Refuse resend of big body

host=jira-session-upload.example.com
numeric=jira-session-upload-num.example.com
bad=jira-session-upload-bad.example.com
cleanup() { for h in $host $numeric $bad; do stub forget "$h" || true; done; }
cleanup
fob() { box dev foblet jira --url "https://$host" "$@"; }
work=/home/dev/work

step "Prepare" "A fresh box with a Jira holds an issue, and the box has a text file, a binary file of 3 MB and a binary file of 17 MB."
box up > /dev/null
jira-entry "$host" u pw
key=$(fob create --project VER --type Task --summary verify-jira-session-upload-one --json | jq -r .key)
box dev sh -c "mkdir -p $work && cd $work && printf 'verify upload text\n' > note.txt && head -c 3000000 /dev/urandom > bin3.dat && head -c 17000000 /dev/urandom > big17.dat"
want=$(box dev sh -c "cd $work && sha256sum bin3.dat" | cut -d' ' -f1)

step "Upload files" "upload of the text file and the 3 MB file adds both to the issue, says so for each, and Jira has their exact bytes."
box dev sh -c "cd $work && foblet jira --url https://$host attachment upload $key note.txt bin3.dat" | tee "$EVIDENCE/upload.txt"
grep -q -E "^uploaded note.txt to $key as attachment [0-9]+ \(19 bytes\)$" "$EVIDENCE/upload.txt"
grep -q -E "^uploaded bin3.dat to $key as attachment [0-9]+ \(3000000 bytes\)$" "$EVIDENCE/upload.txt"
box dev foblet jira --url "https://$host" api GET "/rest/api/2/issue/$key" > "$EVIDENCE/issue.json"
jq -e '[.fields.attachment[] | {filename, size}] | sort_by(.filename) == [{"filename":"bin3.dat","size":3000000},{"filename":"note.txt","size":19}]' "$EVIDENCE/issue.json" > /dev/null
box dev sh -c "mkdir -p $work/back && cd $work/back && foblet jira --url https://$host attachment download $key" > /dev/null
test "$(box dev sh -c "cd $work/back && sha256sum bin3.dat" | cut -d' ' -f1)" = "$want"
test "$(box dev cat "$work/back/note.txt")" = "verify upload text"
stub requests "$host" > "$EVIDENCE/requests.json"
jq -e 'any(.[]; .method == "POST" and (.path | endswith("/attachments")))' "$EVIDENCE/requests.json" > /dev/null

step "Upload JSON" "upload --json prints the added file as JSON with its id, name, size, type, created time and author."
box dev sh -c "cd $work && foblet jira --url https://$host --json attachment upload $key note.txt" > "$EVIDENCE/upload.json"
jq -e 'length == 1 and .[0].filename == "note.txt" and .[0].size == 19 and (.[0].id | test("^[0-9]+$")) and (.[0].mimeType | length > 0) and (.[0].created | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T")) and .[0].author.name == "u"' "$EVIDENCE/upload.json" > /dev/null

step "Numeric answer" "upload to a Jira that answers with a numeric id and a created time in milliseconds prints both, the time as RFC 3339 UTC."
stub jira "$numeric" '{"users":{"u":"pw"},"uploadAnswer":"numeric"}' > /dev/null
printf '%s\n' pw | box root foblet set "https://$numeric" --username u --secret-file - > /dev/null
nkey=$(box dev foblet jira --url "https://$numeric" create --project VER --type Task --summary verify-jira-session-upload-num --json | jq -r .key)
box dev sh -c "cd $work && foblet jira --url https://$numeric --json attachment upload $nkey note.txt" > "$EVIDENCE/numeric.json"
jq -e '.[0].created == "2023-11-14T22:13:20Z" and (.[0].id | test("^[0-9]+$"))' "$EVIDENCE/numeric.json" > /dev/null

step "Bad answer" "upload to a Jira that answers with an id that is an object fails with a JSON error, and prints no file."
stub jira "$bad" '{"users":{"u":"pw"},"uploadAnswer":"bad"}' > /dev/null
printf '%s\n' pw | box root foblet set "https://$bad" --username u --secret-file - > /dev/null
bkey=$(box dev foblet jira --url "https://$bad" create --project VER --type Task --summary verify-jira-session-upload-bad --json | jq -r .key)
if box dev sh -c "cd $work && foblet jira --url https://$bad attachment upload $bkey note.txt" > "$EVIDENCE/bad.txt" 2>&1; then exit 1; fi
grep -q '^foblet: json: ' "$EVIDENCE/bad.txt"
if grep -q '^uploaded ' "$EVIDENCE/bad.txt"; then exit 1; fi

step "Refuse bad files" "upload of a missing file, a folder and a named pipe is refused with its message; a good file before a missing one is still shown as uploaded."
box dev sh -c "cd $work && mkfifo pipe.fifo"
if box dev sh -c "cd $work && foblet jira --url https://$host attachment upload $key nofile.txt" > "$EVIDENCE/missing.txt" 2>&1; then exit 1; fi
grep -q 'foblet: stat nofile.txt: no such file or directory' "$EVIDENCE/missing.txt"
if box dev sh -c "cd $work && foblet jira --url https://$host attachment upload $key back" > "$EVIDENCE/folder.txt" 2>&1; then exit 1; fi
grep -q 'foblet: back is not a file' "$EVIDENCE/folder.txt"
if box dev sh -c "cd $work && timeout 20 foblet jira --url https://$host attachment upload $key pipe.fifo" > "$EVIDENCE/pipe.txt" 2>&1; then exit 1; fi
grep -q 'foblet: pipe.fifo is not a file' "$EVIDENCE/pipe.txt"
if box dev sh -c "cd $work && foblet jira --url https://$host attachment upload $key note.txt nofile.txt" > "$EVIDENCE/partial.txt" 2>&1; then exit 1; fi
grep -q -E "^uploaded note.txt to $key as attachment [0-9]+ \(19 bytes\)$" "$EVIDENCE/partial.txt"
grep -q 'foblet: stat nofile.txt: no such file or directory' "$EVIDENCE/partial.txt"

step "Refuse issue" "upload to an issue Jira does not have shows Jira's message, and upload with no file prints its usage."
if box dev sh -c "cd $work && foblet jira --url https://$host attachment upload VER-99999 note.txt" > "$EVIDENCE/no-issue.txt" 2>&1; then exit 1; fi
grep -q 'Jira answered 404 Not Found: Issue does not exist or you do not have permission to see it.' "$EVIDENCE/no-issue.txt"
if fob attachment upload "$key" > "$EVIDENCE/usage.txt" 2>&1; then exit 1; fi
grep -q 'usage: foblet jira --url <jira address> attachment upload <key> <file>...' "$EVIDENCE/usage.txt"

# the service reuses a session younger than 2 s in the run (youngSession), so wait until it is older
session_old() { test "$(date +%s)" -ge "$1"; }

step "Resend after ended session" "With Jira having ended every session, upload still adds the file: the service logs in again and sends the kept body a second time."
stub jira-state "$host" > "$EVIDENCE/state-before.json"
logins=$(jq -r .logins "$EVIDENCE/state-before.json")
wait_for 10 session_old $(($(date +%s) + 3))
stub end-sessions "$host" > /dev/null
box dev sh -c "cd $work && foblet jira --url https://$host attachment upload $key note.txt" > "$EVIDENCE/resend.txt"
grep -q -E "^uploaded note.txt to $key as attachment [0-9]+ \(19 bytes\)$" "$EVIDENCE/resend.txt"
stub jira-state "$host" > "$EVIDENCE/state-after.json"
jq -e --argjson before "$logins" '.logins > $before' "$EVIDENCE/state-after.json" > /dev/null
box dev foblet jira --url "https://$host" api GET "/rest/api/2/issue/$key" > "$EVIDENCE/issue-after.json"
test "$(jq '[.fields.attachment[] | select(.filename == "note.txt")] | length' "$EVIDENCE/issue-after.json")" -eq 4

step "Refuse resend of big body" "With Jira having ended every session, upload of the 17 MB file is refused with the message to send it again, and Jira keeps no copy."
wait_for 10 session_old $(($(date +%s) + 3))
stub end-sessions "$host" > /dev/null
if box dev sh -c "cd $work && foblet jira --url https://$host attachment upload $key big17.dat" > "$EVIDENCE/big.txt" 2>&1; then exit 1; fi
grep -q 'it keeps no body over 16 MiB to send twice: send the request again' "$EVIDENCE/big.txt"
box dev foblet jira --url "https://$host" api GET "/rest/api/2/issue/$key" > "$EVIDENCE/issue-big.json"
test "$(jq '[.fields.attachment[] | select(.filename == "big17.dat")] | length' "$EVIDENCE/issue-big.json")" -eq 0
