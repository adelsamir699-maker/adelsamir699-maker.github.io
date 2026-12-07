#!/usr/bin/env node
/* guard-sync-columns.mjs — fails when an insert column is missing from its ON CONFLICT
 * update set in public.mizan_sync_batch. A column that is inserted but never updated
 * silently stops changing after the first insert (that was the opening-balance bug).
 *
 * Usage: node guard-sync-columns.mjs defs.json
 *   defs.json = [{ "name": "mizan_sync_batch", "def": "<pg_get_functiondef text>" }, ...]
 * Exit 1 on any gap, 0 when clean.
 */
import { readFileSync } from "node:fs";

const IGNORE = new Set(["id", "org_id", "local_id", "created_at"]);
/* Append-only tables carry no update set on purpose: a row is written once and never changes. */
const APPEND_ONLY = /(_log|_audit|_applied|_events|_history)$/;

function inQuotes(def, idx) {
  let inQ = false;
  for (let i = 0; i < idx; i++) {
    if (def[i] !== "'") continue;
    if (def[i + 1] === "'") { i++; continue; }   // '' inside a literal is an escaped quote
    inQ = !inQ;
  }
  return inQ;
}
function postUpsertCols(def, table) {
  const cols = new Set();
  const re = new RegExp("update public\\." + table + "\\s+tgt\\s+set\\s+([a-z_][a-z0-9_]*)\\s*=", "gi");
  let m;
  while ((m = re.exec(def))) cols.add(m[1]);
  return cols;
}
function blocks(def) {
  const out = [];
  const re = /insert into public\.(\w+)\s*\(([^)]*)\)/g;
  let m;
  while ((m = re.exec(def))) {
    if (inQuotes(def, m.index)) continue;
    const table = m[1];
    const insertCols = m[2].split(",").map((s) => s.trim()).filter(Boolean);
    const rest = def.slice(m.index, m.index + 8000);
    const up = /on conflict\s*\(([^)]*)\)\s*do update set([\s\S]*?)\bwhere\b/i.exec(rest);
    if (!up) {
      out.push({ table, insertCols, updateCols: Array.from(postUpsertCols(def, table)), conflict: null });
      continue;
    }
    const updateCols = up[2]
      .split(",")
      .map((s) => s.trim().split("=")[0].trim())
      .filter((s) => /^[a-z_][a-z0-9_]*$/i.test(s));
    const extra = postUpsertCols(def, table);
    out.push({ table, insertCols, updateCols: updateCols.concat(Array.from(extra)), conflict: up[1].trim() });
  }
  return out;
}

const file = process.argv[2];
if (!file) {
  console.error("usage: node guard-sync-columns.mjs defs.json");
  process.exit(2);
}
const defs = JSON.parse(readFileSync(file, "utf8"));
let gaps = 0;
let tables = 0;
for (const fn of defs) {
  for (const b of blocks(fn.def || "")) {
    tables++;
    if (APPEND_ONLY.test(b.table)) continue;
    if (!b.conflict) {
      console.error(`GAP  ${fn.name} ${b.table}: no ON CONFLICT clause`);
      gaps++;
      continue;
    }
    const missing = b.insertCols.filter((c) => !IGNORE.has(c) && !b.updateCols.includes(c));
    if (missing.length) {
      gaps += missing.length;
      for (const c of missing) {
        console.error(`GAP  ${fn.name} ${b.table}: inserts "${c}" but the update set never sets it`);
      }
    }
  }
}
if (gaps) {
  console.error(`\n${gaps} column gap(s) across ${tables} upserts - refusing.`);
  process.exit(1);
}
console.log(`clean: ${tables} upserts, every insert column is also in its update set.`);
