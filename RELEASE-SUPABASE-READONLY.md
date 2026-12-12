# Approved publish guard without a Management API credential

Use the normal `publish.sh` when the Management API credential is already available securely. Otherwise this approved path uses the same live PostgreSQL definition query and the same `guard-sync-columns.mjs` checker. Never extract, record or copy a dashboard session credential. Do not modify either guard to skip a failed or unavailable check.

## Prepare

- Freeze the candidate commit and record the observed remote `main` commit. Review the diff. For build 543's link/loading patch, neither application shell nor service worker should change, and no migration or owner activity client code should be included.
- Verify the regular local checks in `publish.sh`: clean tree; JavaScript syntax; real `app.js` size; equal `MIZAN_BUILD`, `SW_VERSION`, and numeric index cache stamps; and listed release files tracked and matching the candidate. Run the synthetic loading tests in a disposable checkout.
- Do not proceed while there is a release hold, if the source branch advances, or if a required release check fails. Keep the release record private and outside the public repository.

## Collect exact live definitions, without accessing business records

1. With the authorized saved login, open each verified project's SQL Editor (web and pharma). Use a new unsaved query. Run only the following read-only catalog query and save the exact SQL and the original exported result separately for each project:

```sql
select p.proname as name, pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid=p.pronamespace where p.proname in ('mizan_sync_batch','mizan_sync_batch_v2') and n.nspname='public';
```

2. Prefer the editor's JSON export. If only CSV is available, retain the original CSV and parse its quoted cells with a standard CSV parser using `newline=''` so embedded line breaks are not changed. Check for truncation and reject missing, empty, or duplicate definitions. Both names should appear exactly once in each project, unless separately verified and approved before release; never accept zero parsed upserts as a pass. Record project identity, retrieval time, raw artifact hashes, and the candidate commit.
3. Add `web:` or `pharma:` to each `name` in a combined JSON array; do not trim, reformat or otherwise rewrite `def`. Run `node guard-sync-columns.mjs defs.json` from the candidate. Save the combined input, exact command, checker output, and exit status in the private release record. Inspect the output for a positive number of upserts and a clean result. This guard checks insert versus update columns in the two live projects; it does not validate application compatibility on its own.
4. Only with an explicit release go-ahead and all checks passing, recheck the remote base and publish the isolated commit by fast-forward, with an approved repository credential. No forced push, SQL migration, or registration settings write is part of the guard.

## Live checks for the link and loading patch

1. Confirm Pages serves the candidate's `register.js` and `trials.js` cache stamps. Check the exact public URL in a fresh public browser and, if available, an existing normal Mizan profile, without deleting storage or changing an account. Capture the loading state in the fresh browser when possible; for repeatability use a local delayed-response fixture and label it as such. Verify the form appears without reload after the live response. No registration submission is needed.
2. Verify an invalid test link does not show the form and gives a visible invalid-link message. A network-error and hanging-response test can remain local; do not turn off live registration to manufacture an error without prior approval.
3. The owner opens the real trial panel from inside the program, uses Copy, and confirms the returned URL points to the root `/register.html` with the active query parameter and opens the public form. Do not open the owner panel using Adel's account yourself. Anonymous verification covers the served code, not the owner-only Copy click. Redact the query value from screenshots and release logs.
4. Verify no production SQL was run other than the approved read-only catalog checks. Record the deployment revision, checked URLs with sensitive query values omitted, time, outcomes, and exactly which owner-side check is pending.
