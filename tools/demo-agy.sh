#!/bin/sh
# Demo stand-in for the Antigravity CLI (`agy`): reports its state over OSC 7501 like the real
# one (idle → working → done per prompt) and echoes what it was given. Used by tools/demo.sh via
# CLAUDEDECK_AGY_PATH; never talks to a server.
if [ "${1:-}" = usage ]; then
  cat <<'JSON'
{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.82,"reset_time":"2030-01-01T00:00:00Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":0.64,"reset_time":"2030-01-01T00:00:00Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":1},{"id":"3p-5h","window":"5h","remaining_fraction":0.95}]}]}}}
JSON
  exit 0
fi
status() { printf '\033]7501;state=%s%s\033\\' "$1" "${2:+:msg=$2}"; }
echo "agy (demo) $*"
turn() {
  status working "Thinking"
  echo "▸ $1"
  sleep 3
  echo "Done: $1"
  status done "Answered"
}
prompt=""
while [ $# -gt 0 ]; do
  case "$1" in -i|--prompt-interactive) prompt=$2; shift ;; esac
  shift
done
[ -n "$prompt" ] && turn "$prompt"
while :; do
  printf '> '
  IFS= read -r line || exit 0
  [ "$line" = "/quit" ] && exit 0
  [ -n "$line" ] && turn "$line"
done
