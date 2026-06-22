# CRM / Data Source Setup (Optional)

This is **optional and company-specific**. The base AI Chief of Staff works fully without it. Set this up only if you want Claude to pull live data (forecast, pipeline, reports) from your CRM or data warehouse into your knowledge base.

The pattern is vendor-neutral — it works with any CRM or warehouse that exposes a **CLI, API, or SQL endpoint** (Salesforce, HubSpot, a data warehouse like Snowflake/BigQuery, an internal REST service, etc.).

---

## The pattern

1. **Pick your access method** — whatever your CRM/warehouse already gives you:
   - A CLI (e.g. a Salesforce `sf` CLI, a `snowsql` client)
   - A REST/GraphQL API + an API token
   - A read-only SQL connection

2. **Store credentials safely** — in your `.env` (gitignored) or your system keychain. **Never** commit tokens, instance URLs, or schema details to a shared repo.

3. **Describe it to Claude** — add a short section to your `TOOLS.md` and `CLAUDE.md`:
   - what the tool/endpoint is and how to invoke it
   - the queries or reports you care about (pipeline, forecast, workload, etc.)
   - any query discipline (date ranges, filters) Claude should always apply

4. **Keep proprietary detail out of the shared repo.** Field names, object schemas, dashboard IDs, and org-specific query logic belong in your own gitignored config (e.g. `command-center/` or a local notes file) — not in any file you'd publish.

---

## Example shape (genericize to your stack)

```
## My CRM (optional)

Tool: <your CLI or API>
Auth: <where the token lives — keychain / .env>

What Claude can pull:
- Forecast / pipeline for my team
- Workload / capacity reports
- Win-loss data for pattern analysis

Discipline:
- Always state the filters + date range back to me before running a query.
- Treat the CRM as source of truth; flag stale data.
```

---

## Safety notes

- **Confirm queries before running.** Have Claude state the filters and date range back to you before executing — a wrong filter can pull (or expose) the wrong data.
- **Read-only by default.** Give Claude read access; reserve writes for explicit, reviewed actions.
- **No schema leaks.** If you ever open-source or share your vault, keep all CRM-specific objects, fields, and IDs in gitignored config.
