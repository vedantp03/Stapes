#!/bin/sh
# End-to-end check: the real app logic, files, process and sockets, with a stand-in engine and no window.
# usage: tools/e2e.sh E2E_BINARY MODEL.gguf
# Each scenario gets its own throwaway home folder. The model is cloned, which takes no extra disk space.
set -u
bin=$1; model=$2; here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/stapes-e2e.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
export STAPES_ENGINE="$here/mock_engine.py"

home() { mkdir -p "$work/$1/.stapes/models" && cp -c "$model" "$work/$1/.stapes/models/" && echo "$work/$1"; }

scenario() { # NAME ENV...
  name=$1; shift
  h=$(home "$name")
  env HOME="$h" MOCK_TOKENS=40 MOCK_TOKEN_MS=5 "$@" "$bin" "$name" > "$work/$name.log" 2>&1
  echo $? > "$work/$name.code"
}

crash() {
  h=$(home crash)
  env HOME="$h" MOCK_TOKENS=400 MOCK_TOKEN_MS=10 "$bin" crash > "$work/crash.log" 2>&1 &
  pid=$!
  n=0
  while ! grep -q READY-TO-CRASH "$work/crash.log" && [ $n -lt 200 ]; do sleep 0.05; n=$((n + 1)); done
  pkill -KILL -P "$pid" -f mock_engine.py
  wait "$pid"; echo $? > "$work/crash.code"
}

thief() {
  h=$(home thief)
  "$here/port_thief.py" "$h" 8 > "$work/port_thief.log" 2>&1 &
  watcher=$!
  env HOME="$h" MOCK_LOAD_MS=3000 "$bin" thief > "$work/thief.log" 2>&1
  code=$?
  wait "$watcher"
  # The test only counts if the thief really had the port and was asked.
  grep -q THIEF-ASKED-HEALTH "$work/port_thief.log" || { echo "the thief never got the port" >> "$work/thief.log"; code=1; }
  if grep -q THIEF-GOT-CHAT "$work/port_thief.log"; then echo "A CHAT WAS SENT TO ANOTHER PROGRAM" >> "$work/thief.log"; code=1; fi
  echo $code > "$work/thief.code"
}

# The model works in ~/project. SCENARIO CALLS CHECK: the check is run in the home folder afterwards.
folder() {
  h=$(home "$1"); mkdir -p "$h/project"; ln -s project "$h/shortcut"
  printf 'one\ntwo\n' > "$h/project/notes.txt"; cp -R "$h/project" "$h/copy"; echo private-words > "$h/secret.txt"; ln -s ../secret.txt "$h/project/link.txt"
  env HOME="$h" MOCK_TOKENS=12 MOCK_TOKEN_MS=5 MOCK_CALLS="$2" "$bin" "$1" > "$work/$1.log" 2>&1
  code=$?
  (cd "$h" && eval "$3") || { code=1; echo "the files are not as they should be:" >> "$work/$1.log"; (cd "$h" && grep -r '' project secret.txt) >> "$work/$1.log"; }
  [ "$(cat "$h/secret.txt")" = private-words ] && [ "$(cat "$h/copy/notes.txt")" = "$(printf "one\ntwo")" ] && [ ! -e "$h/copy/src" ] || { code=1; echo "A FILE OUTSIDE THE FOLDER CHANGED" >> "$work/$1.log"; }
  if grep -rqs private-words "$h/.stapes/chats"; then code=1; echo "A FILE OUTSIDE THE FOLDER WAS READ" >> "$work/$1.log"; fi
  echo $code > "$work/$1.code"
}

work_calls='[[["list_files",{}],["read_file",{"path":"notes.txt"}]],[["edit_file",{"path":"notes.txt","old_text":"two","new_text":"three"}],["write_file",{"path":"src/hello.py","content":"print(1)\n"}]]]'
bad_calls='[[["read_file",{"path":"../secret.txt"}],["read_file",{"path":"link.txt"}],["write_file",{"path":"../secret.txt","content":"x"}],["write_file",{"path":"link.txt","content":"x"}],["write_file",{"path":"/tmp/stapes-escape.txt","content":"x"}],["write_file",{"path":".git/hooks/pre-commit","content":"x"}],["delete_everything",{}]]]'

chat_then_reopen() {
  scenario chat MOCK_LOAD_MS=300
  env HOME="$work/chat" "$bin" reopen > "$work/reopen.log" 2>&1
  echo $? > "$work/reopen.code"
}

chat_then_reopen & scenario think MOCK_THINK=1 & scenario load MOCK_FAIL=load &
scenario http400 MOCK_FAIL=http400 & scenario midstream MOCK_FAIL=midstream & scenario drop MOCK_FAIL=drop &
folder folder "$work_calls" '[ "$(cat project/notes.txt)" = "$(printf "one\nthree")" ] && [ "$(cat project/src/hello.py)" = "print(1)" ]' &
folder folder-no "$work_calls" '[ "$(cat project/notes.txt)" = "$(printf "one\ntwo")" ] && [ ! -e project/src ]' &
folder folder-stop "$work_calls" '[ "$(cat project/notes.txt)" = "$(printf "one\ntwo")" ] && [ ! -e project/src ]' &
folder folder-gone "$work_calls" '[ "$(cat project/notes.txt)" = "$(printf "one\ntwo")" ] && [ ! -e project/src ]' &
folder folder-swap "$work_calls" '[ -L project ] && [ "$(cat project.old/notes.txt)" = "$(printf "one\ntwo")" ] && [ ! -e project.old/src ]' &
folder folder-escape "$bad_calls" '[ ! -e /tmp/stapes-escape.txt ] && [ ! -e project/.git ] && [ -L project/link.txt ]' &
scenario stop MOCK_TOKENS=400 MOCK_TOKEN_MS=10 & crash & thief & scenario window MOCK_TOKENS=60 MOCK_TOKEN_MS=15 &
scenario quit MOCK_TOKENS=400 MOCK_TOKEN_MS=10 & scenario quit-early MOCK_LOAD_MS=3000 & scenario exposed MOCK_HOST=0.0.0.0 &
wait

failed=0
for n in chat reopen think load http400 midstream drop stop crash quit quit-early thief exposed window folder folder-no folder-stop folder-gone folder-swap folder-escape; do
  grep -v READY-TO-CRASH "$work/$n.log"
  [ "$(cat "$work/$n.code")" = 0 ] || { failed=1; echo "FAILED: $n (exit $(cat "$work/$n.code"))"; }
done
sleep 0.3
left=$(pgrep -f "mock_engine.py $work" | wc -l | tr -d ' ')
echo "engines left running: $left"
[ "$left" = 0 ] || failed=1
exit $failed
