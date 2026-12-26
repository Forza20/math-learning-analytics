# Supabase

| | |
|---|---|
| Project | `math-learning-analytics` |
| Project ref | `fmyqoyzpafqthksfpdcn` |
| API URL | https://fmyqoyzpafqthksfpdcn.supabase.co |
| Region | eu-central-1 (Frankfurt) |
| Plan | Free |

The project URL and the publishable (anon) key are public by design: the game uses them in the browser.
The database password and the service role key are secrets. They go in `.env` locally and in GitHub secrets for CI, never in the repo.
CI logs in as the role `pipeline` (migration `0006`), not as `postgres`. Make a new password with `python tools/new_pipeline_password.py`: it puts the password on the clipboard for the `DBT_PASSWORD` secret and writes only a SCRAM verifier, which is applied with `ALTER ROLE pipeline PASSWORD '<verifier>'`.

## Migrations

Files in `migrations/` are applied in order with the Supabase SQL editor.
In a new database, run `dbt build` as `postgres` after `0005`: `0006` hands over the silver and gold objects, so they must exist first.

| File | Applied | Verified |
|---|---|---|
| `0001_bronze_answer_events.sql` | 2026-11-20 | RLS on; anon can insert 11 columns only; anon select and insert of `source` are denied; security advisor clean |
| `0002_mixed_topic.sql` | 2026-11-22 | Topic `mixed` plus `task_type` and `question_text`. Tested as anon in a rolled-back transaction: a mixed and a classic row insert; mixed without a task, classic with a task and non-ASCII text are rejected |
| `0003_spelling_topic.sql` | 2026-11-22 | Topic `spelling` plus `word` |
| `0004_insert_rate_limit.sql` | Never | Found missing on 2026-12-19 (no trigger). Replaced by `0005` |
| `0006_pipeline_role.sql` | 2026-12-19 | Role `pipeline` for CI. Tested with `set role pipeline` in rolled-back transactions: reads bronze, silver and gold, inserts a simulated row, creates and drops a gold table and a silver view, renames a gold table; inserting a `real` row is rejected by RLS; no rights on auth or ratelimit, no update or delete on bronze. `stats_reader`: connection limit 2, statement timeout 30 s |
| `0005_per_ip_rate_limit.sql` | 2026-12-19 | Tested as anon in rolled-back transactions: 120 rows from one sender pass, the 121st is blocked; two IPv6 addresses in one /64 share a limit; a faked first part of `x-forwarded-for` makes no new sender. Live REST request: the trigger reads the real headers. No test row stored |
| `0007_bot_hardening.sql` | 2026-12-19 | IPv6 senders grouped by /48 and limit hits answer HTTP 429. Tested in a rolled-back transaction: 120 rows from three /64 networks in one /48 pass, the 121st is blocked with `PT429`, another /48 still inserts. Over REST, `PT429` gave HTTP 429 and a bad row still gives 400 |
| `0008_reassign_dbt_objects.sql` | 2026-12-19 | 14 silver and gold objects that runs as `postgres` had recreated go back to `pipeline`. Then nightly ran as `pipeline`: 85 of 85 passed, and all 17 objects were still owned by `pipeline` after the rebuild |
| `0009_stats_reader_role.sql` | Not needed | Describes the role `stats_reader`, which was made by hand and already exists in the live project. Tested 2026-12-26 under another role name in a rolled-back transaction, run twice: same attributes as the live role, reads bronze, no insert, no access to ratelimit or gold |

## Required dashboard setting

The game writes through the REST API, which only serves exposed schemas.
Add `bronze` under **Project Settings > Data API > Exposed schemas**.

## Notes for the game

- Insert without asking for the row back. With supabase-js, call `.insert(...)` without `.select()`; anon has no select right, so a returning insert fails.
- Do not send `source`, `event_id` or `received_at`. The database sets them.
