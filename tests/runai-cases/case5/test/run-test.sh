#!/bin/bash
# Offline test of case5/run.sh: each run gets its own results directory and a masked run.log. A fake `op` stands in
# for 1Password and the live run.
# check() evals its condition, so the single quotes that defer expansion and the use of $log are intended.
# shellcheck disable=SC2016,SC2034
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
mkdir -p "$tmp/bin"
cat > "$tmp/bin/op" <<'EOF'
#!/bin/bash
echo "fake run OUT_DIR=$OUT_DIR"
echo "Authorization: Bearer abcdef1234567890"
echo "RESULT fake case5: ok"
EOF
chmod +x "$tmp/bin/op"
pass=0 fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else echo "FAIL: $1"; fail=$((fail + 1)); fi; }
PATH="$tmp/bin:$PATH" WS_REF=x "$here/../run.sh" "$tmp/results" > "$tmp/out1" 2>&1
sleep 1
PATH="$tmp/bin:$PATH" WS_REF=x "$here/../run.sh" "$tmp/results" > "$tmp/out2" 2>&1
runs=$(find "$tmp/results" -mindepth 1 -maxdepth 1 -type d -name 'run-*' | wc -l | tr -d ' ')
check "two runs give two run directories (got $runs)" '[ "$runs" = 2 ]'
log=$(find "$tmp/results" -name run.log | head -1)
check "run.log exists" '[ -n "$log" ] && [ -s "$log" ]'
check "run.log has the result line" 'grep -q "RESULT fake case5: ok" "$log"'
check "run.log masks the bearer token" '! grep -q abcdef1234567890 "$log" && grep -q "Bearer <masked>" "$log"'
check "OUT_DIR is the run directory" 'grep -q "OUT_DIR=$tmp/results/run-" "$log"'
check "stdout names the run directory" 'grep -q "^results: $tmp/results/run-" "$tmp/out1"'
echo "run.sh: $pass passed, $fail failed"
rm -rf "$tmp"
[ "$fail" = 0 ]
