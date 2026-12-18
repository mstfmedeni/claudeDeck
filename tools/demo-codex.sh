#!/bin/sh
# Demo stand-in for the OpenAI Codex CLI (`codex`): puts a braille spinner in the terminal title
# while a "turn" runs, like the real one, answers `login status` and the app server's
# `account/rateLimits/read`, and echoes what it was given. Used by tools/demo.sh via
# CLAUDEDECK_CODEX_PATH; never talks to a server.
case "${1:-}" in
  login) echo "Logged in using ChatGPT (demo)"; exit 0 ;;
  logout) echo "Logged out (demo)"; exit 0 ;;
  app-server)
    while IFS= read -r line; do
      case "$line" in
        *'"id":1'*) echo '{"id":1,"result":{"userAgent":"demo"}}' ;;
        *rateLimits*) echo '{"id":2,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"primary":{"usedPercent":23,"windowDurationMins":300,"resetsAt":1893456000},"secondary":{"usedPercent":41,"windowDurationMins":10080,"resetsAt":1893456000},"planType":"plus","rateLimitReachedType":null}}}' ;;
      esac
    done
    exit 0 ;;
  exec) shift; for last; do :; done; echo "codex exec (demo): $last"; exit 0 ;;
esac
title() { printf '\033]0;%s\007' "$1"; }
folder=$(basename "$(pwd)")
echo "codex (demo) $*"
turn() {
  for frame in ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧; do title "$frame $folder"; sleep 0.4; done
  echo "▸ $1"
  echo "Done: $1"
  title "$folder"
}
title "$folder"
prompt=""
for arg; do prompt=$arg; done
case "$prompt" in -*|*=*|"") prompt="" ;; esac
[ -n "$prompt" ] && turn "$prompt"
while :; do
  printf '› '
  IFS= read -r line || exit 0
  [ "$line" = "/quit" ] && exit 0
  [ -n "$line" ] && turn "$line"
done
