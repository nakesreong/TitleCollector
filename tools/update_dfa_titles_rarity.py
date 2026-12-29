#!/usr/bin/env python3
"""
TitleCollector — Automated Data for Azeroth Title Rarity Updater
Fetches the latest retail title ownership rarity snapshot from Data for Azeroth
(/retail/dynamic/index.json -> titlesrarity) and updates rarity & rarityTier fields
in-place inside Libs/TitlesDB-1.0/TitlesDB-1.0.lua.
"""

import datetime
import json
import os
import re
import sys
import urllib.request

DATA_BASE_URL = "https://www.dataforazeroth.com"
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DB_PATH = os.path.join(REPO_ROOT, "Libs", "TitlesDB-1.0", "TitlesDB-1.0.lua")
HEADERS = {
    "Accept": "application/json",
    "Origin": DATA_BASE_URL,
    "User-Agent": "TitleCollector (+https://github.com/nakesreong/TitleCollector)",
}


def fetch_json(url: str) -> dict:
    req = urllib.request.Request(url, headers=HEADERS)
    with urllib.request.urlopen(req, timeout=45) as resp:
        return json.loads(resp.read().decode("utf-8"))


def calc_rarity_tier(pct: float) -> int:
    if pct < 1.0:
        return 5
    if pct < 3.0:
        return 4
    if pct < 10.0:
        return 3
    if pct < 25.0:
        return 2
    return 1


def format_rarity(pct: float) -> str:
    return f"{pct:.4f}" if pct < 0.1 else f"{pct:.2f}"


def main() -> int:
    if not os.path.exists(DB_PATH):
        print(f"[ERROR] TitlesDB not found: {DB_PATH}", file=sys.stderr)
        return 1

    idx = fetch_json(f"{DATA_BASE_URL}/retail/dynamic/index.json")
    rel_path = idx.get("titlesrarity")
    if not isinstance(rel_path, str) or not rel_path:
        print("[ERROR] Missing 'titlesrarity' key in Data for Azeroth index.json", file=sys.stderr)
        return 1

    raw = fetch_json(f"{DATA_BASE_URL}{rel_path}")
    titles_map = raw.get("titles")
    if not isinstance(titles_map, dict) or len(titles_map) < 550:
        print(f"[ERROR] Unexpected titlesrarity payload (count={len(titles_map) if isinstance(titles_map, dict) else 0})", file=sys.stderr)
        return 1

    rarity_by_mask = {}
    for k, v in titles_map.items():
        if str(k).isdigit() and isinstance(v, (int, float)) and 0.0 <= float(v) <= 100.0:
            rarity_by_mask[int(k)] = float(v)

    with open(DB_PATH, "r", encoding="utf-8") as f:
        old_text = f.read()

    updated_count = 0
    added_count = 0
    new_lines = []
    row_re = re.compile(r"^(\s*)\[(\d+)\]\s*=\s*\{(.*)\},$")

    for line in old_text.splitlines():
        m = row_re.match(line)
        if not m:
            new_lines.append(line)
            continue

        indent, mask_str, body = m.group(1), m.group(2), m.group(3)
        mask_id = int(mask_str)
        if mask_id not in rarity_by_mask:
            new_lines.append(line)
            continue

        pct = rarity_by_mask[mask_id]
        tier = calc_rarity_tier(pct)
        r_str = format_rarity(pct)

        new_body = re.sub(r"\brarityTier=\d+", f"rarityTier={tier}", body, count=1)
        if re.search(r"\brarity=[0-9.]+", new_body):
            new_body = re.sub(r"\brarity=[0-9.]+", f"rarity={r_str}", new_body, count=1)
        else:
            new_body = re.sub(r"(rarityTier=\d+)", rf"\1, rarity={r_str}", new_body, count=1)
            added_count += 1

        new_line = f"{indent}[{mask_id}] = {{{new_body}}},"
        if new_line != line:
            updated_count += 1
        new_lines.append(new_line)

    if updated_count == 0:
        print(f"[OK] TitlesDB-1.0 rarity is already up to date ({len(rarity_by_mask)} upstream titles).")
        return 0

    now_utc = datetime.datetime.now(datetime.timezone.utc)
    new_date = now_utc.strftime("%Y-%m-%d")
    new_minor = int(now_utc.strftime("%Y%m%d%H"))

    out_text = "\n".join(new_lines) + "\n"
    out_text = re.sub(
        r'local MAJOR, MINOR = "TitlesDB-1\.0", \d+',
        f'local MAJOR, MINOR = "TitlesDB-1.0", {new_minor}',
        out_text,
        count=1,
    )
    out_text = re.sub(
        r'lib\.LastUpdated = "\d{4}-\d{2}-\d{2}"',
        f'lib.LastUpdated = "{new_date}"',
        out_text,
        count=1,
    )

    with open(DB_PATH, "w", encoding="utf-8", newline="\n") as f:
        f.write(out_text)

    print(f"[OK] Updated TitlesDB-1.0 (MINOR={new_minor}): {updated_count} titles updated ({added_count} newly populated with DfA rarity).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
