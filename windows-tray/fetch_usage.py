"""Fetch Claude usage limits for the tray icon (adds limits the status line lacks,
such as the weekly Fable limit).

Reads the Claude Code login token from ~/.claude/.credentials.json and sends it only
to api.anthropic.com. Writes percentages and reset times, never the token, to
state/usage-api.json next to this script. Prints nothing.

The endpoint is undocumented and may change. On any failure the previous file is
kept, so the tray simply shows the last known values until they expire.

Run with:  python.exe -I -X utf8 fetch_usage.py
"""

import json
import os
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
CREDENTIALS_FILE = Path.home() / ".claude" / ".credentials.json"
STATE_FILE = Path(__file__).resolve().parent / "state" / "usage-api.json"
MIN_INTERVAL_SECONDS = 60
DEFAULT_BACKOFF_SECONDS = 600


def _number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def to_epoch(value):
    """ISO timestamp or epoch seconds -> epoch seconds rounded to the minute."""
    if _number(value):
        seconds = float(value)
    elif isinstance(value, str) and value:
        try:
            parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            return None
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
        seconds = parsed.timestamp()
    else:
        return None
    if not 0 < seconds < 1e11:
        return None
    return int(round(seconds / 60.0)) * 60


def scope_label(scope):
    """Name of what a scoped limit applies to, e.g. 'Fable'. None for account-wide limits."""
    if not isinstance(scope, dict):
        return None
    for key in ("model", "surface"):
        part = scope.get(key)
        if isinstance(part, str) and part:
            return part
        if isinstance(part, dict):
            name = part.get("display_name") or part.get("id")
            if isinstance(name, str) and name:
                return name
    return None


def parse_limits(payload):
    """Extract the 'limits' list of the usage response into a small, stable shape."""
    result = []
    entries = payload.get("limits") if isinstance(payload, dict) else None
    for entry in entries if isinstance(entries, list) else []:
        if not isinstance(entry, dict):
            continue
        percent = entry.get("percent")
        if not _number(percent) or not 0 <= percent <= 101:
            continue
        kind, group = entry.get("kind"), entry.get("group")
        result.append(
            {
                "kind": kind if isinstance(kind, str) else None,
                "group": group if isinstance(group, str) else None,
                "label": scope_label(entry.get("scope")),
                "percent": float(min(percent, 100)),
                "resets_at_epoch": to_epoch(entry.get("resets_at")),
            }
        )
    return result


def read_state():
    try:
        state = json.loads(STATE_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return state if isinstance(state, dict) else {}


def write_state(state):
    STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
    temp = STATE_FILE.with_suffix(".%d.tmp" % os.getpid())
    temp.write_text(json.dumps(state), encoding="utf-8")
    os.replace(temp, STATE_FILE)


def read_token(now):
    """Current access token, or None if missing or expired (Claude Code renews it)."""
    try:
        credentials = json.loads(CREDENTIALS_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    oauth = credentials.get("claudeAiOauth") if isinstance(credentials, dict) else None
    if not isinstance(oauth, dict):
        return None
    token, expires = oauth.get("accessToken"), oauth.get("expiresAt")
    if not isinstance(token, str) or not token:
        return None
    if _number(expires):
        expires_seconds = expires / 1000.0 if expires > 1e11 else float(expires)
        if expires_seconds <= now + 60:
            return None
    return token


def backoff_seconds(header):
    try:
        return max(60, min(int(header), 6 * 3600))
    except (TypeError, ValueError):
        return DEFAULT_BACKOFF_SECONDS


def main():
    now = int(time.time())
    state = read_state()

    retry_after = state.get("retry_after_epoch")
    if _number(retry_after) and now < retry_after:
        return 0  # the server asked us to wait
    attempted = state.get("attempted_at_epoch")
    if _number(attempted) and now < attempted + MIN_INTERVAL_SECONDS:
        return 0  # asked very recently

    token = read_token(now)
    if token is None:
        return 0

    state["attempted_at_epoch"] = now
    state.pop("retry_after_epoch", None)
    request = urllib.request.Request(
        USAGE_URL,
        headers={
            "Authorization": "Bearer " + token,
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "usage-tray/1.0",
            "Accept": "application/json",
        },
        method="GET",
    )
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            payload = json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        if exc.code == 429:
            state["retry_after_epoch"] = now + backoff_seconds(exc.headers.get("Retry-After"))
        write_state(state)
        return 2
    except (OSError, ValueError):
        write_state(state)
        return 3

    state["fetched_at_epoch"] = now
    state["limits"] = parse_limits(payload)
    write_state(state)
    return 0


if __name__ == "__main__":
    sys.exit(main())
