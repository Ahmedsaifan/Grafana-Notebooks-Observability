#!/usr/bin/env bash
# Static checks for this repository. Run from anywhere: scripts/check-repo.sh
# Checks: shell syntax, JSON/YAML parse, relative Markdown links, banned terms, concrete
# project IDs/numbers, secret shapes, committed database files.
# Static only: it proves nothing about the live VM.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
FILES="$(git ls-files 2>/dev/null || find . -type f -not -path './.git/*' | sed 's|^\./||')"

echo "== shell syntax"
for f in $(echo "$FILES" | grep '\.sh$'); do bash -n "$f" || bad "bash -n $f"; done

echo "== JSON and YAML parse"
for f in $(echo "$FILES" | grep -E '\.json$'); do python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$f" 2>/dev/null || bad "invalid JSON $f"; done
if python3 -I -c 'import yaml' 2>/dev/null; then
  for f in $(echo "$FILES" | grep -E '\.ya?ml$'); do python3 -I -c 'import yaml,sys; list(yaml.safe_load_all(open(sys.argv[1])))' "$f" 2>/dev/null || bad "invalid YAML $f"; done
else echo "  (PyYAML missing, YAML parse skipped)"; fi

echo "== relative Markdown links"
python3 -I - <<'PY' || fail=1
import os, re, subprocess, sys
try: files = subprocess.check_output(["git","ls-files"], text=True).split()
except Exception: files = [os.path.join(d,f)[2:] for d,_,fs in os.walk(".") if ".git" not in d for f in fs]
bad = 0
for f in (x for x in files if x.endswith(".md")):
    text = re.sub(r"```.*?```", "", open(f, encoding="utf-8").read(), flags=re.S)
    for m in re.finditer(r"\[[^\]]*\]\(([^)\s]+)\)", text):
        t = m.group(1).split("#")[0]
        if not t or re.match(r"[a-z]+:", t): continue
        if not os.path.exists(os.path.normpath(os.path.join(os.path.dirname(f), t))):
            print(f"FAIL: {f}: broken link {m.group(1)}", file=sys.stderr); bad = 1
sys.exit(bad)
PY

echo "== banned terms (anything that is not the GCP VM design)"
# Assembled from pieces so this file does not match its own scan.
a=a; w=w; s=s; e=e; k=k; u=u; b=b; r=r; n=n; t=t
W="$a$w$s"; K8="$k$u$b$e$r$n$e$t$e$s"; KC="$k$u$b$e$r$n$e$t$e$s"
BANNED_WORD="\\b($W|${e}${k}${s}|${e}cr|ssm|k3d|k3s|${k}8${s})\\b"
BANNED_ANY="${K8}|${k}${u}${b}${e}ctl|${k}${u}${b}${e}_pod|cloud[ -]?${r}${u}${n}|${t}${e}${r}${r}a${k}orm|${t}${e}${r}${r}aform|kustomiz|persistentvolume|port-forward|${w}orkload identity"
hits="$(echo "$FILES" | xargs -d '\n' grep -nIiE "$BANNED_WORD|$BANNED_ANY" -- 2>/dev/null | grep -v '^scripts/check-repo.sh:' || true)"
[ -z "$hits" ] || { echo "$hits" >&2; bad "banned terms found (above)"; }

echo "== concrete project IDs/numbers, secret shapes, database files"
PID_PREFIX="ps${y:-y}chic-exp"   # first part of the old project ID, split so it is not stored here
h="$(echo "$FILES" | xargs -d '\n' grep -nIE "$PID_PREFIX|\b[0-9]{12}\b|projects/[0-9]{6,}|glsa_[A-Za-z0-9_]{10,}|AIza[0-9A-Za-z_-]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY" -- 2>/dev/null | grep -v '^scripts/check-repo.sh:' || true)"
[ -z "$h" ] || { echo "$h" >&2; bad "possible project id/number or secret (above)"; }
echo "$FILES" | grep -E '\.(db|sqlite3?|db-journal)$|grafana-backup' >&2 && bad "database file tracked"

[ "$fail" = 0 ] && echo "OK: all checks passed" || { echo "CHECKS FAILED" >&2; exit 1; }
