# tools/lib/phone.sh - shared helper for the PC-side phone scripts (sourced).
#
# phone_run [--sudo] [--env K=V]... [--file PATH]... PAYLOAD [ARGS...]
#
# Copies tools/phone/PAYLOAD and every --file (files or folders) into a fresh
# private folder on the phone, runs the payload there with bash (as root with
# --sudo; sudo asks for the phone user's PIN on this terminal), then deletes
# the folder again. tools/windows/o1s.ps1 does the same from PowerShell, so
# both run the very same phone-side files.
#
# PHONE (default user@10.21.0.2) and KEY (default ~/.ssh/o1s_phone) can be set.

PHONE=${PHONE:-user@10.21.0.2}
KEY=${KEY:-$HOME/.ssh/o1s_phone}
SSHOPT=(-i "$KEY" -o IdentitiesOnly=yes -o ConnectTimeout=10)
O1S_TOOLS=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

phone_fail() { echo "error: $*" >&2; exit 1; }

phone_run() {
  local sudo="" envs=() files=() payload dir q a
  while [ $# -gt 0 ]; do
    case "$1" in
      --sudo) sudo="sudo"; shift ;;
      --env)  envs+=("$2"); shift 2 ;;
      --file) files+=("$2"); shift 2 ;;
      *) break ;;
    esac
  done
  payload=${1:?payload name}; shift
  [ -f "$O1S_TOOLS/phone/$payload" ] || phone_fail "missing tools/phone/$payload"
  [ -f "$KEY" ] || phone_fail "no SSH key $KEY (see docs/WSL.md, or set KEY=)"
  for a in "${files[@]}"; do [ -e "$a" ] || phone_fail "missing $a"; done
  dir=$(ssh "${SSHOPT[@]}" "$PHONE" 'mktemp -d "$HOME/.o1s-run.XXXXXX"') ||
    phone_fail "cannot reach $PHONE over SSH (is the phone booted and the tether running?)"
  case "$dir" in */.o1s-run.*) ;; *) phone_fail "unexpected folder from the phone: $dir" ;; esac
  scp -q -r "${SSHOPT[@]}" "$O1S_TOOLS/phone/$payload" "${files[@]}" "$PHONE:$dir/"
  q=""
  for a in "${envs[@]}"; do q+=" $(printf '%q' "$a")"; done
  [ -n "$q" ] && q="env$q"
  local args=""
  for a in "$@"; do args+=" $(printf '%q' "$a")"; done
  ssh -t "${SSHOPT[@]}" "$PHONE" "cd $(printf '%q' "$dir") && $sudo $q bash ./$(printf '%q' "$payload")$args; rc=\$?; cd; rm -rf -- $(printf '%q' "$dir"); exit \$rc"
}
