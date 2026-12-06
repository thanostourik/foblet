# Save entries with foblet set from a terminal or from files, in every way its arguments and files can be given.
# touches: internal/cli/entries.go
# covers: foblet set
# expects: on a terminal set asks for the username and the secret it was not given (README.md:   Saves an entry in the store. On a terminal it asks for what you did not give:; internal/cli/entries.go: set) -> Ask on a terminal
# expects: set asks for the username only when --username was not given (internal/cli/entries.go: set) -> Ask only for the secret
# expects: set does not ask when --secret-file is given, even on a terminal (internal/cli/entries.go: set) -> Ask only for the secret
# expects: with no terminal set saves what --username, --secret-file and --note-file give (README.md:   With no terminal:) -> No terminal
# expects: line breaks at the end of the secret file are dropped, other spaces kept (README.md:   Line breaks at the end of the secret file are dropped. The note is for text that does not fit on a line. An SSH key is saved with the private key file as the note and the key's passphrase as the secret:; internal/cli/entries.go: set) -> No terminal
# expects: the note keeps its line breaks and holds text that does not fit on a line (README.md:   Line breaks at the end of the secret file are dropped. The note is for text that does not fit on a line. An SSH key is saved with the private key file as the note and the key's passphrase as the secret:; internal/cli/entries.go: set) -> Note from standard input
# expects: an SSH key is saved with the private key file as the note and its passphrase as the secret (README.md:   Line breaks at the end of the secret file are dropped. The note is for text that does not fit on a line. An SSH key is saved with the private key file as the note and the key's passphrase as the secret:; internal/cli/entries.go: set) -> SSH key entry
# expects: a key with no passphrase is saved by leaving --secret-file out and pressing Enter at the prompts (README.md:   For a key with no passphrase, leave `--secret-file` out and press Enter at the prompts. Delete the files you read from when you are done. The service uses a new or changed entry at once.; internal/cli/entries.go: set) -> Enter at the prompts
# expects: the service uses a new or changed entry at once (README.md:   For a key with no passphrase, leave `--secret-file` out and press Enter at the prompts. Delete the files you read from when you are done. The service uses a new or changed entry at once.) -> No terminal, SSH key entry, Change entry
# expects: set with nothing to save, on a terminal or not, refuses and saves nothing (internal/cli/entries.go: set) -> Nothing to save
# expects: set with no key or more than one key prints its usage (internal/cli/entries.go: set) -> Usage
# expects: set refuses a secret file and a note file that are both "-" (internal/cli/entries.go: set) -> Refuse standard input twice
# expects: set fails with the reason when the note file or the secret file cannot be read (internal/cli/entries.go: set) -> Unreadable files
# expects: set prints the key without the spaces around it (internal/cli/entries.go: set) -> Trimmed key
# expects: flags may come before or after the key, as --name value or --name=value (internal/cli/entries.go: parse) -> Flags around the key
# expects: after -- every word is a key, even one that starts with a dash (internal/cli/entries.go: parse, internal/cli/entries.go: stoppedAtSeparator) -> Separator
# expects: a flag that takes a value takes the next word, even when it is -- (internal/cli/entries.go: stoppedAtSeparator) -> Flag value is a separator
# expects: set -h prints the flags and fails (internal/cli/entries.go: parse) -> Help and unknown flag
# expects: set refuses a flag it does not have (internal/cli/entries.go: parse) -> Help and unknown flag
# expects: set saves a changed entry under the same key, replacing it (internal/cli/entries.go: set) -> Change entry

p=verify-entries-set-input
tty() { box root script -qefc "$1" /dev/null; }
stored() { box root sh -c 'cat /var/lib/foblet/entries/*' > "$EVIDENCE/stored.json"; }
count() { box root sh -c 'ls /var/lib/foblet/entries | wc -l'; }
store_count() { box dev foblet status | grep -Eq "store +$1 "; }
expect_fail() {
  local want=$1
  shift
  if "$@" > "$EVIDENCE/out.txt" 2>&1 < /dev/null; then echo "succeeded, but should fail: $*"; exit 1; fi
  grep -q -F -- "$want" "$EVIDENCE/out.txt" || { echo "wanted '$want', got: $(cat "$EVIDENCE/out.txt")"; exit 1; }
}
has() { jq -e -s --arg key "$1" "any(.[]; .key == \$key and $2)" "$EVIDENCE/stored.json" > /dev/null || { echo "entry $1 does not match $2"; cat "$EVIDENCE/stored.json"; exit 1; }; }

step "Start box" "A fresh box boots and foblet installs, with an empty store."
box up > /dev/null
test "$(count)" -eq 0

step "Ask on a terminal" "On a terminal, set with only a key asks Username (optional) and Secret, then saves both."
printf '%s\n%s\n' "$p-user-1" "$p-secret-1" | tty "foblet set $p-term" > "$EVIDENCE/term.txt"
grep -q -F 'Username (optional): ' "$EVIDENCE/term.txt"
grep -q -F 'Secret: ' "$EVIDENCE/term.txt"
grep -q -F "Saved the entry \"$p-term\" in the store." "$EVIDENCE/term.txt"
stored
has "$p-term" ".username == \"$p-user-1\" and .secret == \"$p-secret-1\""

step "Ask only for the secret" "On a terminal, set with --username asks only for the secret; set with --secret-file asks for nothing."
printf '%s\n' "$p-secret-2" | tty "foblet set $p-given --username $p-user-2" > "$EVIDENCE/given.txt"
grep -q -F 'Secret: ' "$EVIDENCE/given.txt"
if grep -q -F 'Username (optional)' "$EVIDENCE/given.txt"; then echo "asked for the username"; exit 1; fi
box root sh -c "printf 'verify file secret\r\n' > /root/secret.txt"
printf '\n\n' | tty "foblet set $p-file --secret-file /root/secret.txt" > "$EVIDENCE/file.txt"
if grep -q -e 'Username (optional)' -e 'Secret: ' "$EVIDENCE/file.txt"; then echo "asked on a terminal despite --secret-file"; exit 1; fi
stored
has "$p-given" ".username == \"$p-user-2\" and .secret == \"$p-secret-2\""
has "$p-file" '.secret == "verify file secret"'

step "No terminal" "With no terminal, set saves the username and the secret file, dropping line breaks at the end of the secret only, and the service counts the entry at once."
printf ' verify  spaced secret \r\n\r\n' | box root foblet set "$p-plain" --username "$p-user-3" --secret-file - | tee "$EVIDENCE/plain.txt"
grep -q -x "Saved the entry \"$p-plain\" in the store." "$EVIDENCE/plain.txt"
stored
has "$p-plain" ".username == \"$p-user-3\" and .secret == \" verify  spaced secret \""
store_count 4

step "Note from standard input" "set with --note-file - saves the note with its line breaks, and no secret."
printf 'first line\n\nthird line\n' | box root foblet set "$p-note" --note-file - > /dev/null
stored
has "$p-note" '.note == "first line\n\nthird line\n" and .secret == null'

step "SSH key entry" "set with a private key as --note-file and its passphrase as --secret-file saves the whole key as the note and the passphrase as the secret."
box root ssh-keygen -q -t ed25519 -N "$p-passphrase" -C "$p" -f /root/id_verify
box root sh -c "printf '%s\n' '$p-passphrase' > /root/id_pass.txt"
box root foblet set "$p-ssh" --note-file /root/id_verify --secret-file /root/id_pass.txt > /dev/null
box get /root/id_verify "$EVIDENCE/id_verify"
stored
jq -e -s --arg key "$p-ssh" --rawfile note "$EVIDENCE/id_verify" --arg pass "$p-passphrase" 'any(.[]; .key == $key and .note == $note and .secret == $pass)' "$EVIDENCE/stored.json" > /dev/null
store_count 6

step "Enter at the prompts" "On a terminal, set with only --note-file and Enter at both prompts saves the key as the note, with no secret."
printf '\n\n' | tty "foblet set $p-nopass --note-file /root/id_verify" > "$EVIDENCE/nopass.txt"
grep -q -F "Saved the entry \"$p-nopass\" in the store." "$EVIDENCE/nopass.txt"
stored
jq -e -s --arg key "$p-nopass" --rawfile note "$EVIDENCE/id_verify" 'any(.[]; .key == $key and .note == $note and .secret == null)' "$EVIDENCE/stored.json" > /dev/null
store_count 7

step "Change entry" "set again under an existing key replaces the entry, and the service still counts the same number of entries."
printf 'verify-new-secret\n' | box root foblet set "$p-plain" --secret-file - > /dev/null
stored
has "$p-plain" '.secret == "verify-new-secret"'
store_count 7

step "Nothing to save" "set with no secret and no note refuses, on or off a terminal, whether the files are empty or not given, and saves nothing."
expect_fail 'nothing to save: give the secret at the prompt, or with --secret-file or --note-file' box root foblet set "$p-none" --username "$p-user-4"
box root sh -c ': > /root/empty.txt'
expect_fail 'nothing to save' box root foblet set "$p-none" --secret-file /root/empty.txt
expect_fail 'nothing to save' box root foblet set "$p-none" --note-file /root/empty.txt
if printf '\n\n' | tty "foblet set $p-none" > "$EVIDENCE/none-tty.txt" 2>&1; then echo "set on a terminal with empty answers succeeded"; exit 1; fi
grep -q -F 'nothing to save' "$EVIDENCE/none-tty.txt"
test "$(count)" -eq 7

step "Usage" "set with no key, or with two keys, prints its usage and saves nothing."
expect_fail 'usage: sudo foblet set <address or name> [--username <name>] [--secret-file <file>] [--note-file <file>]' box root foblet set --secret-file /root/secret.txt
expect_fail 'usage: sudo foblet set' box root foblet set "$p-one" "$p-two" --secret-file /root/secret.txt
test "$(count)" -eq 7

step "Refuse standard input twice" "set with both --secret-file - and --note-file - is refused."
expect_fail 'only one file can be "-": standard input can be read once' box root foblet set "$p-twice" --secret-file - --note-file -
test "$(count)" -eq 7

step "Unreadable files" "set with a note file or a secret file that does not exist fails with the reason, and saves nothing."
expect_fail 'open /root/missing-note.txt: no such file or directory' box root foblet set "$p-missing" --note-file /root/missing-note.txt --secret-file /root/secret.txt
expect_fail 'open /root/missing-secret.txt: no such file or directory' box root foblet set "$p-missing" --secret-file /root/missing-secret.txt
test "$(count)" -eq 7

step "Trimmed key" "set with spaces around the key prints the key without them."
printf 'x\n' | box root foblet set "  $p-trim  " --secret-file - | tee "$EVIDENCE/trim.txt"
grep -q -x "Saved the entry \"$p-trim\" in the store." "$EVIDENCE/trim.txt"

step "Flags around the key" "Flags may come before the key and after it, and as --name=value."
printf 'flag-secret\n' | box root foblet set --username="$p-user-5" "$p-flags" --secret-file - > /dev/null
stored
has "$p-flags" ".username == \"$p-user-5\" and .secret == \"flag-secret\""

step "Separator" "After -- every word is a key, even one that starts with a dash; two words after it are two keys and print the usage."
printf 'dash-secret\n' | box root foblet set --secret-file - -- "-$p-dash" > /dev/null
stored
has "-$p-dash" '.secret == "dash-secret"'
expect_fail 'usage: sudo foblet set' box root foblet set --secret-file /root/secret.txt -- "$p-after-1" "$p-after-2"

step "Flag value is a separator" "A flag that takes a value takes the next word even when it is --, so --username -- saves the username --."
printf 'dd-secret\n' | box root foblet set "$p-dd" --username -- --secret-file - > /dev/null
stored
has "$p-dd" '.username == "--" and .secret == "dd-secret"'

step "Help and unknown flag" "set -h prints the flags and fails; set with a flag it does not have is refused; neither saves anything."
before=$(count)
expect_fail 'Usage of set:' box root foblet set -h
grep -q -F -e '-secret-file' "$EVIDENCE/out.txt"
expect_fail 'flag provided but not defined: -bogus' box root foblet set "$p-bogus" --bogus x --secret-file /root/secret.txt
test "$(count)" -eq "$before"
