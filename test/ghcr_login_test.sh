#!/usr/bin/env bash
# Stub-based tests for bin/ghcr-login: fake gh/docker/helm, no real calls.
# The fake token never reaches output, argv, or a file (stubs write only markers).
set -eo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HELPER="${ANYWAYE_GHCR_LOGIN:-$ROOT/bin/ghcr-login}"
[ -x "$HELPER" ] || { printf 'FAIL: helper not found: %s\n' "$HELPER" >&2; exit 1; }

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok: %s\n' "$*"; }

TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT
STUBS="$TMP/stubs"; mkdir -p "$STUBS" "$TMP/stdin"

cat > "$STUBS/gh" <<'STUB'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >> "$STUB_ARGV_LOG"
case "$1 $2" in
  "auth status")
    if [ "${TEST_GH_AUTH:-1}" = "0" ]; then
      printf 'gh: not logged in to github.com\n' >&2
      exit 1
    fi
    printf "github.com:\n  Logged in to github.com account test-user\n  Token scopes: '%s'\n" "${TEST_GH_SCOPES:-repo, write:packages}"
    ;;
  "auth token") printf '%s\n' "$TEST_GH_TOKEN" ;;
  "api user") printf 'test-user\n' ;;
  *) printf 'unexpected gh invocation: %s\n' "$*" >&2; exit 2 ;;
esac
STUB
cat > "$STUBS/docker" <<'STUB'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >> "$STUB_ARGV_LOG"
if [ "$1" = "login" ]; then
  got="$(cat)"
  if [ "$got" = "$TEST_GH_TOKEN" ]; then : > "$STUB_STDIN_DIR/docker-ok"; else : > "$STUB_STDIN_DIR/docker-bad"; fi
  printf 'Login Succeeded\n'
fi
STUB
cat > "$STUBS/helm" <<'STUB'
#!/usr/bin/env bash
printf 'helm %s\n' "$*" >> "$STUB_ARGV_LOG"
if [ "$1 $2" = "registry login" ]; then
  got="$(cat)"
  if [ "$got" = "$TEST_GH_TOKEN" ]; then : > "$STUB_STDIN_DIR/helm-ok"; else : > "$STUB_STDIN_DIR/helm-bad"; fi
  printf 'Login Succeeded\n'
fi
STUB
chmod +x "$STUBS/gh" "$STUBS/docker" "$STUBS/helm"

TOKEN='TEST-TOKEN-NOT-A-CREDENTIAL-abcdefghijklmnopqrstuvwxyz'
run_helper() {
  : > "$TMP/argv.log"
  /bin/rm -f "$TMP/stdin"/*
  PATH="$STUBS:/usr/bin:/bin" \
  STUB_ARGV_LOG="$TMP/argv.log" STUB_STDIN_DIR="$TMP/stdin" \
  TEST_GH_AUTH="$1" TEST_GH_SCOPES="$2" TEST_GH_TOKEN="$TOKEN" \
    bash "$HELPER" > "$TMP/out" 2>&1
}

# 1. Happy path: token goes via stdin to both clients, never to output or argv.
if run_helper 1 'repo, write:packages'; then ec=0; else ec=$?; fi
[ "$ec" -eq 0 ] || fail "happy path exited $ec: $(cat "$TMP/out")"
grep -q 'docker and helm are logged in' "$TMP/out" || fail 'no success line'
if grep -q "$TOKEN" "$TMP/out"; then fail 'token appeared in output'; fi
if grep -q "$TOKEN" "$TMP/argv.log"; then fail 'token appeared in argv'; fi
[ -f "$TMP/stdin/docker-ok" ] || fail 'docker did not receive gh token via stdin'
[ -f "$TMP/stdin/helm-ok" ] || fail 'helm did not receive gh token via stdin'
[ ! -f "$TMP/stdin/docker-bad" ] && [ ! -f "$TMP/stdin/helm-bad" ] || fail 'a client got the wrong stdin'
ok 'token reaches docker+helm via stdin; absent from output and argv'

# 2. Missing write:packages: stop with the exact refresh command, no login.
if run_helper 1 'repo, read:packages'; then ec=0; else ec=$?; fi
[ "$ec" -ne 0 ] || fail 'missing scope was accepted'
grep -Fq 'gh auth refresh -h github.com -s write:packages' "$TMP/out" || fail 'refresh instruction missing'
if grep -q "$TOKEN" "$TMP/out"; then fail 'token in scope-failure output'; fi
[ ! -f "$TMP/stdin/docker-ok" ] && [ ! -f "$TMP/stdin/helm-ok" ] || fail 'login attempted without scope'
ok 'missing write:packages stops with refresh instruction, no login'

# 3. Not authenticated on this machine: clear message, refresh instruction.
if run_helper 0 'repo, write:packages'; then ec=0; else ec=$?; fi
[ "$ec" -ne 0 ] || fail 'unauthenticated gh was accepted'
grep -qi 'not authenticated' "$TMP/out" || fail 'unauthenticated message missing'
grep -Fq 'gh auth refresh -h github.com -s write:packages' "$TMP/out" || fail 'refresh instruction missing'
[ ! -f "$TMP/stdin/docker-ok" ] && [ ! -f "$TMP/stdin/helm-ok" ] || fail 'login attempted while unauthenticated'
ok 'unauthenticated machine reports clearly, no login'