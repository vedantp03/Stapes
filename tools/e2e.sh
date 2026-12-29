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

chat_then_reopen() {
  scenario chat MOCK_LOAD_MS=300
  env HOME="$work/chat" "$bin" reopen > "$work/reopen.log" 2>&1
  echo $? > "$work/reopen.code"
}

chat_then_reopen & scenario think MOCK_THINK=1 & scenario load MOCK_FAIL=load &
scenario http400 MOCK_FAIL=http400 & scenario midstream MOCK_FAIL=midstream & scenario drop MOCK_FAIL=drop &
scenario stop MOCK_TOKENS=400 MOCK_TOKEN_MS=10 & crash & thief & scenario window MOCK_TOKENS=60 MOCK_TOKEN_MS=15 &
wait

failed=0
for n in chat reopen think load http400 midstream drop stop crash thief window; do
  grep -v READY-TO-CRASH "$work/$n.log"
  [ "$(cat "$work/$n.code")" = 0 ] || { failed=1; echo "FAILED: $n (exit $(cat "$work/$n.code"))"; }
done
sleep 0.3
left=$(pgrep -f "mock_engine.py $work" | wc -l | tr -d ' ')
echo "engines left running: $left"
[ "$left" = 0 ] || failed=1
exit $failed
