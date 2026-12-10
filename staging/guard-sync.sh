#!/usr/bin/env bash
# guard-sync.sh — refuse when any insert column is missing from its ON CONFLICT update set
# in the live public.mizan_sync_batch of both projects.
#
# The token is never stored here: it comes from SUPABASE_ACCESS_TOKEN.
# If it is missing we FAIL instead of skipping the check — a guard that passes when it
# cannot run is worse than no guard.
set -euo pipefail
: "${SUPABASE_ACCESS_TOKEN:?SUPABASE_ACCESS_TOKEN is not set - cannot check the live sync functions, refusing to pass}"
WEB_PROJECT="${MIZAN_WEB_PROJECT:-osjbbccckonfzhtjwsre}"
PHARMA_PROJECT="${MIZAN_PHARMA_PROJECT:-pnfndyqnvaqatcongzqb}"
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fetch() { # project, label
  local proj="$1" label="$2" out="$TMP/$2.json"
  local sql="select p.proname as name, pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid=p.pronamespace where p.proname in ('mizan_sync_batch','mizan_sync_batch_v2') and n.nspname='public'"
  local code
  code=$(curl -sS -o "$TMP/raw_$label.json" -w '%{http_code}' \
    -X POST "https://api.supabase.com/v1/projects/$proj/database/query" \
    -H "Authorization: Bearer $SUPABASE_ACCESS_TOKEN" -H 'Content-Type: application/json' \
    --data "$(node -e 'process.stdout.write(JSON.stringify({query:process.argv[1]}))' "$sql")")
  if [ "$code" != "200" ] && [ "$code" != "201" ]; then
    echo "guard-sync: could not read the live functions from $label (HTTP $code)" >&2
    head -c 300 "$TMP/raw_$label.json" >&2 || true
    echo >&2
    exit 1
  fi
  node -e 'const fs=require("fs");const a=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));const out=a.map(x=>({name:process.argv[3]+":"+x.name,def:x.def}));fs.writeFileSync(process.argv[2],JSON.stringify(out));' "$TMP/raw_$label.json" "$out" "$label"
  printf '%s\n' "$out"
}

node -e 'process.exit(0)' # node must exist before we start
: > "$TMP/all.json"
echo "[" > "$TMP/all.json"
first=1
for pair in "$WEB_PROJECT:web" "$PHARMA_PROJECT:pharma"; do
  proj="${pair%%:*}"; label="${pair##*:}"
  part=$(fetch "$proj" "$label")
  node -e '
    const fs=require("fs");const all=process.argv[1],part=process.argv[2],first=process.argv[3]==="1";
    const rows=JSON.parse(fs.readFileSync(part,"utf8"));
    const body=rows.map(r=>JSON.stringify(r)).join(",\n");
    fs.appendFileSync(all,(first?"":"\n,")+body);
  ' "$TMP/all.json" "$part" "$first"
  first=0
done
echo "]" >> "$TMP/all.json"

node "$HERE/guard-sync-columns.mjs" "$TMP/all.json"
