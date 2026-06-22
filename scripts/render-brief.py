#!/usr/bin/env python3
"""render-brief.py — deterministic morning brief assembler.

Architecture (evening-prep + morning-render split):
  ZERO LLM calls. Reads:
    (a) command-center/brief-draft-TODAY.json — last night's synthesized intel
        (written by run-evening-prep.sh Phase E2: Today's Play, Overnight Intel,
        Claudia Flags, Email Highlights, Pattern)
    (b) daily/TODAY.md — Phase 1's calendar/Granola output (already written by
        run-morning-render.sh Phase 1 before this is called)
    (c) DB fires via scripts/db/render.py (Fires, Deadlines, Resurfaced, Resolved)

  Assembles these deterministically into daily/TODAY.md by MERGING the AI
  sections (from the evening draft) with the deterministic sections (from
  Phase 1 + DB). Never overwrites Phase 1's schedule, Granola imports, or
  1:1 prep blocks.

Degraded mode (no evening draft):
  If brief-draft-TODAY.json is missing, ships a brief with:
    - Schedule from Phase 1 (already in daily note)
    - DB fires (deterministic)
    - A clear banner noting intel is from [last_draft_date] or unavailable
  Never errors. Never blocks. The brief always ships.

  This is the KEY SAFETY PROPERTY of the architecture: the morning render is
  always fast and deterministic regardless of whether the evening job ran.

Usage:
    python3 scripts/render-brief.py [options]
    Options:
      --mode morning          (default) morning render, reads draft for today
      --draft PATH            override draft file path
      --output PATH           override output path (default: daily/<today>.md)
      --draft-date YYYY-MM-DD override the date to search for the draft
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import sys
from pathlib import Path
from typing import Optional

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

# DB helpers — imported conditionally so the script degrades gracefully if
# the DB layer is not yet set up (first-run case)
try:
    from db.connection import get_db
    from db.render import (
        open_fires,
        deadlines_5bd,
        resurfaced_this_week,
        resolved_yesterday,
    )
    _DB_AVAILABLE = True
except ImportError:
    _DB_AVAILABLE = False


# ─────────────────────────────────────────────────────────────────────────────
# Markdown helpers
# ─────────────────────────────────────────────────────────────────────────────

def _md_for_fires(rows: list[dict], cap: int = 8) -> str:
    if not rows:
        return "_No open fires._"
    lines = []
    for r in rows[:cap]:
        age_marker = ""
        if r.get("surfaced_count", 1) >= 3:
            age_marker = f" *(surfaced {r['surfaced_count']}× — stuck)*"
        link = r.get("source_file") or "?"
        lines.append(f"- **{r['text']}**.{age_marker} Source: {link}")
    return "\n".join(lines)


def _md_for_deadlines(rows: list[dict]) -> str:
    if not rows:
        return "_None this week._"
    return "\n".join(
        f"- **{r['text']}** — due {r['due_date']}" for r in rows
    )


def _md_for_resurfaced(rows: list[dict]) -> str:
    if not rows:
        return "_No stuck items this week._"
    out = []
    for r in rows:
        first = (r.get("first_surfaced_at") or "")[:10]
        out.append(
            f"- **{r['text']}** — surfaced {r['surfaced_count']}× since {first}"
        )
    return "\n".join(out)


def _md_for_resolved(rows: list[dict]) -> str:
    if not rows:
        return "_Nothing closed since yesterday._"
    out = []
    for r in rows:
        link = f" [evidence]({r['link']})" if r.get("link") else ""
        out.append(f"- **{r['text']}**.{link}")
    return "\n".join(out)


# ─────────────────────────────────────────────────────────────────────────────
# Draft loading
# ─────────────────────────────────────────────────────────────────────────────

def _load_draft(draft_path: Optional[Path]) -> Optional[dict]:
    """Load and validate the evening brief draft. Returns None if missing/corrupt."""
    if draft_path is None or not draft_path.exists():
        return None
    try:
        data = json.loads(draft_path.read_text())
        if data.get("schema_version") != 1:
            print(
                f"render-brief: draft schema_version mismatch at {draft_path}",
                file=sys.stderr,
            )
            return None
        return data
    except (json.JSONDecodeError, OSError) as e:
        print(f"render-brief: failed to load draft {draft_path}: {e}", file=sys.stderr)
        return None


def _find_last_draft(today_iso: str) -> Optional[Path]:
    """Scan command-center/ for the most recent brief-draft file, up to 7 days back."""
    cmd_center = REPO_ROOT / "command-center"
    today = datetime.date.fromisoformat(today_iso)
    for days_back in range(0, 8):
        candidate_date = today - datetime.timedelta(days=days_back)
        candidate = cmd_center / f"brief-draft-{candidate_date.isoformat()}.json"
        if candidate.exists():
            return candidate
    return None


# ─────────────────────────────────────────────────────────────────────────────
# Daily note section surgery
# ─────────────────────────────────────────────────────────────────────────────

# Sections render-brief WRITES (never overwrites Phase 1 / Granola / 1:1 prep)
MANAGED_SECTIONS = [
    "🔥 Fires & Overdue",
    "🎯 Today's Play",
    "⏰ Deadlines (5 BD)",
    "🔁 Resurfaced This Week",
    "✅ Resolved Since Yesterday",
    "🔔 Claudia Flags",
    "📡 Overnight Intel",
    "📧 Email Highlights",
    "🧭 Pattern",
]

# Sections Phase 1 / Granola / 1:1 prep writes — render-brief NEVER touches these
PRESERVED_SECTIONS = [
    "📅 Schedule",
    "🎙️ Meetings from Granola",
    "1:1 Prep Today",
]


def _section_header_pattern(title: str) -> re.Pattern:
    """Build a regex that matches '## <emoji> Title' as a section header."""
    escaped = re.escape(title)
    return re.compile(r"^##\s+" + escaped + r"\s*$", re.MULTILINE)


def _extract_section(text: str, title: str) -> Optional[str]:
    """Return the content of a section (between its H2 header and the next H2)."""
    pat = _section_header_pattern(title)
    m = pat.search(text)
    if not m:
        return None
    start = m.end()
    next_h2 = re.search(r"^## ", text[start:], re.MULTILINE)
    if next_h2:
        return text[start: start + next_h2.start()].strip()
    return text[start:].strip()


def _build_brief(
    existing_md: str,
    today_iso: str,
    draft: Optional[dict],
    fires_md: str,
    deadlines_md: str,
    resurfaced_md: str,
    resolved_md: str,
) -> str:
    """
    Assemble the final brief markdown.

    Strategy:
      1. Keep the existing file's PRESERVED sections verbatim (schedule,
         Granola imports, 1:1 prep) — Phase 1 already wrote them correctly.
      2. Replace / inject the MANAGED sections with fresh content from the
         draft + DB.
      3. Preserve any sections not in either list (pass through).
    """
    today = datetime.date.fromisoformat(today_iso)
    weekday = today.strftime("%A")

    # ── build managed section content ──────────────────────────────────────
    sections: dict[str, str] = {}

    # DB sections — always fresh (pulled at render time, not from draft)
    sections["🔥 Fires & Overdue"] = fires_md
    sections["⏰ Deadlines (5 BD)"] = deadlines_md
    sections["🔁 Resurfaced This Week"] = resurfaced_md
    sections["✅ Resolved Since Yesterday"] = resolved_md

    # Draft sections — from last night's LLM synthesis
    if draft:
        # Strip any leading "## Section Title" that the LLM may have included.
        # render-brief adds the H2 header; we only want the content under it.
        def _strip_header(text: str) -> str:
            lines = text.strip().splitlines()
            if lines and lines[0].startswith("## "):
                return "\n".join(lines[1:]).strip()
            return text.strip()

        sections["🎯 Today's Play"] = _strip_header(draft.get("todays_play_md", ""))
        sections["📡 Overnight Intel"] = _strip_header(draft.get("overnight_intel_md", ""))
        sections["📧 Email Highlights"] = _strip_header(draft.get("email_highlights_md", ""))
        sections["🔔 Claudia Flags"] = _strip_header(draft.get("claudia_flags_md", ""))
        sections["🧭 Pattern"] = _strip_header(draft.get("pattern_md", ""))

        # STALENESS NOTE: if the draft is from a prior day (Mac was closed
        # traveling, evening prep missed), prepend a banner so the user knows
        # the intel is from an earlier run. Schedule is always fresh from
        # this morning's Phase 1 pull.
        draft_for_date = draft.get("for_date", today_iso)
        if draft_for_date != today_iso:
            staleness_note = (
                f"> ℹ️ **Intel from {draft_for_date}** — "
                f"evening prep did not run for {today_iso} "
                f"(Mac may have been closed). Schedule is fresh from this morning.\n\n"
            )
            sections["📡 Overnight Intel"] = staleness_note + sections.get("📡 Overnight Intel", "")
    else:
        # No draft at all — provide clear placeholders and a banner
        sections["🎯 Today's Play"] = (
            "> ℹ️ **Evening prep did not run** — "
            "Today's Play not synthesized. Review Active Board for priorities.\n\n"
            "_Run `bash scripts/run-evening-prep.sh` to backfill._"
        )
        sections["📡 Overnight Intel"] = (
            "> ℹ️ **No overnight intel available** — evening scans did not run.\n\n"
            "_Check Active Board for current state._"
        )
        sections["📧 Email Highlights"] = ""  # omit
        sections["🔔 Claudia Flags"] = "## 🔔 Claudia Flags — Evening prep skipped"
        sections["🧭 Pattern"] = ""  # omit

    # ── desired section order in the brief ─────────────────────────────────
    DESIRED_ORDER = [
        ("🔥 Fires & Overdue", True),        # (title, always_include)
        ("🎯 Today's Play", True),
        ("📅 Schedule", True),               # preserved from Phase 1
        ("🧭 Pattern", False),               # omit if empty
        ("🔔 Claudia Flags", True),
        ("📡 Overnight Intel", True),
        ("📧 Email Highlights", False),      # omit if empty
        ("🎙️ Meetings from Granola", False), # preserved, include if present
        ("1:1 Prep Today", False),           # preserved, include if present
        ("⏰ Deadlines (5 BD)", False),      # omit if no deadlines
        ("🔁 Resurfaced This Week", False),
        ("✅ Resolved Since Yesterday", False),
    ]

    # ── extract preserved sections from existing_md ─────────────────────────
    preserved: dict[str, str] = {}
    for title in PRESERVED_SECTIONS:
        content = _extract_section(existing_md, title)
        if content:
            preserved[title] = content

    # Grab the H1 title from the existing note if present
    h1_match = re.match(r"^# .+$", existing_md, re.MULTILINE)
    h1_line = h1_match.group(0) if h1_match else f"# {today_iso} — {weekday}"

    # ── assemble output ─────────────────────────────────────────────────────
    parts = [h1_line, ""]

    for title, always_include in DESIRED_ORDER:
        if title in preserved:
            # Preserved section — use Phase 1 content verbatim
            parts.append(f"## {title}")
            parts.append(preserved[title])
            parts.append("")
        elif title in sections:
            content = sections[title]
            if not content and not always_include:
                continue   # omit empty optional sections
            parts.append(f"## {title}")
            if content:
                parts.append(content)
            parts.append("")

    # VERIFY marker so the morning watchdog / verify-morning-run.sh can confirm
    # the render completed
    parts.append("<!-- VERIFY:passed -->")
    parts.append(f"PHASE_2C_COMPLETE date={today_iso}")

    return "\n".join(parts)


# ─────────────────────────────────────────────────────────────────────────────
# Main
# ─────────────────────────────────────────────────────────────────────────────

def main() -> int:
    parser = argparse.ArgumentParser(
        description="Deterministic morning brief assembler (no LLM)"
    )
    parser.add_argument(
        "--mode", default="morning",
        help="Render mode. Currently only 'morning' is supported.",
    )
    parser.add_argument(
        "--draft", default=None,
        help="Override path to evening brief-draft JSON.",
    )
    parser.add_argument(
        "--output", default=None,
        help="Override output path (default: daily/<today>.md).",
    )
    parser.add_argument(
        "--draft-date", default=None,
        help="Override date to search for draft (default: today).",
    )
    args = parser.parse_args()

    today_iso = datetime.date.today().isoformat()
    output_path = (
        Path(args.output) if args.output
        else REPO_ROOT / "daily" / f"{today_iso}.md"
    )

    # ── locate the draft ────────────────────────────────────────────────────
    if args.draft:
        draft_path = Path(args.draft)
    else:
        draft_date = args.draft_date or today_iso
        draft_path = REPO_ROOT / "command-center" / f"brief-draft-{draft_date}.json"
        if not draft_path.exists():
            # Fallback: find the most recent draft (up to 7 days back)
            draft_path = _find_last_draft(today_iso)

    draft = _load_draft(draft_path)

    if draft:
        print(f"render-brief: using draft from {draft_path}")
    else:
        print(
            f"render-brief: no draft found — degraded mode "
            f"(Active Board + calendar only)",
            file=sys.stderr,
        )

    # ── pull DB sections ─────────────────────────────────────────────────────
    fires, deadlines, resurfaced, resolved = [], [], [], []
    if _DB_AVAILABLE:
        try:
            conn = get_db()
            fires = open_fires(conn)
            deadlines = deadlines_5bd(conn)
            resurfaced = resurfaced_this_week(conn)
            resolved = resolved_yesterday(conn)
            conn.close()
        except Exception as e:
            print(
                f"render-brief: DB unavailable ({e}) — using empty DB sections",
                file=sys.stderr,
            )
    else:
        print(
            "render-brief: DB layer not available — skipping fires/deadlines. "
            "Set up scripts/db/ to enable.",
            file=sys.stderr,
        )

    fires_md = _md_for_fires(fires)
    deadlines_md = _md_for_deadlines(deadlines)
    resurfaced_md = _md_for_resurfaced(resurfaced)
    resolved_md = _md_for_resolved(resolved)

    # ── read existing daily note (Phase 1 may have already written it) ──────
    existing_md = ""
    if output_path.exists():
        try:
            existing_md = output_path.read_text()
        except OSError as e:
            print(f"render-brief: could not read {output_path}: {e}", file=sys.stderr)

    # ── assemble brief ───────────────────────────────────────────────────────
    brief_md = _build_brief(
        existing_md=existing_md,
        today_iso=today_iso,
        draft=draft,
        fires_md=fires_md,
        deadlines_md=deadlines_md,
        resurfaced_md=resurfaced_md,
        resolved_md=resolved_md,
    )

    # ── write output ─────────────────────────────────────────────────────────
    output_path.parent.mkdir(parents=True, exist_ok=True)
    try:
        output_path.write_text(brief_md)
    except OSError as e:
        print(f"render-brief: failed to write {output_path}: {e}", file=sys.stderr)
        return 1

    print(f"render-brief: wrote {output_path} ({len(brief_md)} bytes)")
    print(
        f"render-brief: fires={len(fires)} deadlines={len(deadlines)} "
        f"draft={'yes' if draft else 'no (degraded)'}"
    )
    print(f"PHASE_2C_COMPLETE date={today_iso}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
