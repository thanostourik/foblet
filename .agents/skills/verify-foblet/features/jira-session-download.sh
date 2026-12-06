# Download the attachments of a Jira issue with foblet jira attachment download, all or by id or file name, never replacing a file.
# touches: internal/cli/jira.go
# covers: foblet jira attachment download
# expects: download saves all attachments, or the ones named, into the current folder or --to, and an existing file is never replaced (README.md:   | `attachment download <key> [<id or file name>...] [--to <folder>]` | all attachments, or the ones named, into the current folder; an existing file is never replaced |) -> Download by id, Keep existing file, Download all, Download named
# expects: download with no names saves every attachment into the current folder and says saved <path> (<n> bytes) for each (internal/cli/jira.go: download) -> Download all
# expects: download prints what it saved as JSON with --json (internal/cli/jira.go: download) -> Download by id
# expects: a name that is an id picks that attachment, else the file name picks it, and an attachment named twice is saved once (internal/cli/jira.go: download) -> Download named
# expects: a name that matches no attachment is refused (internal/cli/jira.go: download) -> Refuse unknown name
# expects: a name that matches several attachments is refused with their ids (internal/cli/jira.go: download) -> Refuse several matches
# expects: an issue with no attachments is refused (internal/cli/jira.go: download) -> Refuse no attachments
# expects: an issue Jira does not have fails with Jira's message (internal/cli/jira.go: download) -> Refuse no attachments
# expects: download with no issue key prints its usage (internal/cli/jira.go: download) -> Refuse no attachments
# expects: two attachments with the same file name are refused for one download, which writes nothing (internal/cli/jira.go: download) -> Refuse same names
# expects: a file name that cannot be saved, such as .., is refused (internal/cli/jira.go: download) -> Refuse unsafe name
# expects: a link outside --url is refused (internal/cli/jira.go: save) -> Refuse outside link
# expects: a download Jira does not answer with 200 fails with Jira's answer (internal/cli/jira.go: save) -> Refuse missing file
# expects: save never replaces a file that exists (internal/cli/jira.go: save) -> Keep existing file
# expects: a file whose size is not the size Jira says is refused and removed (internal/cli/jira.go: save) -> Refuse wrong size

host=jira-session-download.example.com
others="jira-session-download-out.example.com jira-session-download-gone.example.com jira-session-download-lie.example.com"
cleanup() {
  for h in $host $others; do stub forget "$h" || true; done
}
cleanup
fob() { box dev foblet jira --url "https://$host" "$@"; }
work=/home/dev/work

# odd <host> <jira config json>: an own Jira for one case, with its entry and an issue; prints the key
odd() {
  stub jira "$1" "$2" > /dev/null
  printf '%s\n' pw | box root foblet set "https://$1" --username u --secret-file - > /dev/null
  box dev foblet jira --url "https://$1" create --project VER --type Task --summary verify-jira-session-download-odd --json | jq -r .key
}

step "Prepare issues" "A fresh box with a Jira holds an issue with two files named x.txt, an issue with two other files, one with a file named .., and one with none."
box up > /dev/null
jira-entry "$host" u pw
box dev sh -c "mkdir -p $work/one $work/two $work/uniq && cd $work && printf 'first\n' > one/x.txt && printf 'second one\n' > two/x.txt && printf 'alpha\n' > uniq/u1.txt && printf 'beta beta\n' > uniq/u2.txt && printf 'ddd\n' > dots"
dup=$(fob create --project VER --type Task --summary verify-jira-session-download-dup --json | jq -r .key)
many=$(fob create --project VER --type Task --summary verify-jira-session-download-many --json | jq -r .key)
unsafe=$(fob create --project VER --type Task --summary verify-jira-session-download-unsafe --json | jq -r .key)
empty=$(fob create --project VER --type Task --summary verify-jira-session-download-empty --json | jq -r .key)
id1=$(box dev sh -c "cd $work/one && foblet jira --url https://$host --json attachment upload $dup x.txt" | jq -r '.[0].id')
id2=$(box dev sh -c "cd $work/two && foblet jira --url https://$host --json attachment upload $dup x.txt" | jq -r '.[0].id')
u1=$(box dev sh -c "cd $work/uniq && foblet jira --url https://$host --json attachment upload $many u1.txt" | jq -r '.[0].id')
u2=$(box dev sh -c "cd $work/uniq && foblet jira --url https://$host --json attachment upload $many u2.txt" | jq -r '.[0].id')
test -n "$id1" -a -n "$id2" -a "$id1" != "$id2" -a -n "$u1" -a -n "$u2"
# a file named .. can only come from a client other than foblet: log in and upload with curl, inside the box
box root sh -c "curl -sS -f -c /tmp/jar -H 'Content-Type: application/json' -d '{\"username\":\"u\",\"password\":\"pw\"}' https://$host/rest/auth/1/session > /dev/null && printf 'ddd\n' > /tmp/dots && curl -sS -f -b /tmp/jar -H 'X-Atlassian-Token: no-check' -F 'file=@/tmp/dots;filename=..' https://$host/rest/api/2/issue/$unsafe/attachments" > "$EVIDENCE/dots-upload.json"
jq -e 'any(.[]; .filename == "..")' "$EVIDENCE/dots-upload.json" > /dev/null

step "Refuse same names" "download of every attachment of the issue with two files named x.txt is refused, naming both ids, and writes no file."
box dev sh -c "mkdir -p $work/all-dup"
if box dev sh -c "cd $work/all-dup && foblet jira --url https://$host attachment download $dup" > "$EVIDENCE/same.txt" 2>&1; then exit 1; fi
grep -q "attachments $id1 and $id2 are both named \"x.txt\": download them one at a time, by id, into different folders" "$EVIDENCE/same.txt"
test -z "$(box dev ls "$work/all-dup")"

step "Refuse several matches" "download of x.txt by name on that issue is refused, listing both ids, and writes no file."
if box dev sh -c "cd $work/all-dup && foblet jira --url https://$host attachment download $dup x.txt" > "$EVIDENCE/several.txt" 2>&1; then exit 1; fi
grep -q "$dup has 2 attachments named \"x.txt\": name one by its id ($id1, $id2)" "$EVIDENCE/several.txt"
test -z "$(box dev ls "$work/all-dup")"

step "Download by id" "download of the two x.txt files by id, into two folders with --to, saves each with its own content; --json prints what was saved."
box dev sh -c "mkdir -p $work/out1 $work/out2"
fob attachment download "$dup" "$id1" --to "$work/out1" | tee "$EVIDENCE/by-id.txt"
grep -q -x "saved $work/out1/x.txt (6 bytes)" "$EVIDENCE/by-id.txt"
fob --json attachment download "$dup" "$id2" --to "$work/out2" > "$EVIDENCE/by-id.json"
jq -e --arg id "$id2" --arg p "$work/out2/x.txt" 'length == 1 and .[0].id == $id and .[0].filename == "x.txt" and .[0].path == $p and .[0].size == 11' "$EVIDENCE/by-id.json" > /dev/null
test "$(box dev cat "$work/out1/x.txt")" = "first"
test "$(box dev cat "$work/out2/x.txt")" = "second one"

step "Keep existing file" "download of the same attachment into the folder that has its file fails because the file exists, and the file keeps its content."
if fob attachment download "$dup" "$id1" --to "$work/out1" > "$EVIDENCE/exists.txt" 2>&1; then exit 1; fi
grep -q 'file exists' "$EVIDENCE/exists.txt"
test "$(box dev cat "$work/out1/x.txt")" = "first"

step "Download all" "download with no names, run in a folder, saves every attachment of the issue there, one saved line each."
box dev sh -c "mkdir -p $work/out-all"
box dev sh -c "cd $work/out-all && foblet jira --url https://$host attachment download $many" | tee "$EVIDENCE/all.txt"
grep -q -x 'saved u1.txt (6 bytes)' "$EVIDENCE/all.txt"
grep -q -x 'saved u2.txt (10 bytes)' "$EVIDENCE/all.txt"
test "$(box dev cat "$work/out-all/u1.txt")" = "alpha"
test "$(box dev cat "$work/out-all/u2.txt")" = "beta beta"

step "Download named" "download of u1.txt by name, the same attachment by id, and u2 by id saves two files, the first once."
box dev sh -c "mkdir -p $work/out-named"
fob attachment download "$many" u1.txt "$u1" "$u2" --to "$work/out-named" | tee "$EVIDENCE/named.txt"
test "$(grep -c '^saved ' "$EVIDENCE/named.txt")" -eq 2
test "$(box dev ls "$work/out-named" | wc -l)" -eq 2
test "$(box dev cat "$work/out-named/u2.txt")" = "beta beta"

step "Refuse unknown name" "download of a name that is no id and no file name is refused, and writes nothing."
box dev sh -c "mkdir -p $work/out-none"
if fob attachment download "$many" nothing.txt --to "$work/out-none" > "$EVIDENCE/unknown.txt" 2>&1; then exit 1; fi
grep -q "$many has no attachment with the id or file name \"nothing.txt\"" "$EVIDENCE/unknown.txt"
test -z "$(box dev ls "$work/out-none")"

step "Refuse no attachments" "download from an issue with none, from an issue that does not exist, and with no key are each refused with their message."
if fob attachment download "$empty" > "$EVIDENCE/empty.txt" 2>&1; then exit 1; fi
grep -q "$empty has no attachments" "$EVIDENCE/empty.txt"
if fob attachment download VER-99999 > "$EVIDENCE/nokey.txt" 2>&1; then exit 1; fi
grep -q 'Jira answered 404 Not Found: Issue does not exist or you do not have permission to see it.' "$EVIDENCE/nokey.txt"
if fob attachment download > "$EVIDENCE/usage.txt" 2>&1; then exit 1; fi
grep -q 'usage: foblet jira --url <jira address> attachment download <key> \[<id or file name>...\] \[--to <folder>\]' "$EVIDENCE/usage.txt"

step "Refuse unsafe name" "download of an attachment named .. is refused as a file name that cannot be saved."
if fob attachment download "$unsafe" --to "$work/out-none" > "$EVIDENCE/unsafe.txt" 2>&1; then exit 1; fi
grep -q 'has a file name that cannot be saved: ".."' "$EVIDENCE/unsafe.txt"

step "Refuse outside link" "download from a Jira whose attachment link is on another host is refused, and writes nothing."
out_key=$(odd jira-session-download-out.example.com '{"users":{"u":"pw"},"contentBase":"https://jira-session-download-elsewhere.example.com"}')
box dev sh -c "cd $work/uniq && foblet jira --url https://jira-session-download-out.example.com attachment upload $out_key u1.txt" > /dev/null
box dev sh -c "mkdir -p $work/out-link"
if box dev foblet jira --url https://jira-session-download-out.example.com attachment download "$out_key" --to "$work/out-link" > "$EVIDENCE/outside.txt" 2>&1; then exit 1; fi
grep -q -F 'is not under --url https://jira-session-download-out.example.com' "$EVIDENCE/outside.txt"
test -z "$(box dev ls "$work/out-link")"

step "Refuse missing file" "download of an attachment whose link Jira answers with 404 fails with Jira's answer, and writes nothing."
gone_key=$(odd jira-session-download-gone.example.com '{"users":{"u":"pw"},"contentBase":"https://jira-session-download-gone.example.com/gone"}')
box dev sh -c "cd $work/uniq && foblet jira --url https://jira-session-download-gone.example.com attachment upload $gone_key u1.txt" > /dev/null
box dev sh -c "mkdir -p $work/out-gone"
if box dev foblet jira --url https://jira-session-download-gone.example.com attachment download "$gone_key" --to "$work/out-gone" > "$EVIDENCE/gone.txt" 2>&1; then exit 1; fi
grep -q 'Jira answered 404' "$EVIDENCE/gone.txt"
test -z "$(box dev ls "$work/out-gone")"

step "Refuse wrong size" "download of an attachment that Jira says is 7 bytes bigger than it comes is refused, and its file is removed."
lie_key=$(odd jira-session-download-lie.example.com '{"users":{"u":"pw"},"sizeExtra":7}')
box dev sh -c "cd $work/uniq && foblet jira --url https://jira-session-download-lie.example.com attachment upload $lie_key u1.txt" > /dev/null
box dev sh -c "mkdir -p $work/out-lie"
if box dev foblet jira --url https://jira-session-download-lie.example.com attachment download "$lie_key" --to "$work/out-lie" > "$EVIDENCE/lie.txt" 2>&1; then exit 1; fi
grep -q 'came with 6 bytes, but Jira says it has 13' "$EVIDENCE/lie.txt"
test -z "$(box dev ls "$work/out-lie")"
