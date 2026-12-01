"""Claude Code status line hook for the tray icon.

Claude Code pipes session JSON on stdin. This saves the official rate limits to
~/.claude-monitor/statusline/latest.json (the file the tray icon and claude-monitor
read) and prints one line for the status bar.

It uses claude-monitor's own writer and formatter, with two differences from
`claude-monitor --statusline`:

* It imports only the module it needs: about 140 ms per run instead of 480 ms.
* It never replaces newer numbers with older ones. Every open Claude Code session
  runs this hook, and a session that has been idle, or has not had its first reply
  yet, reports old limits or none. Within one limit window usage only goes up, so
  the later window wins, and for the same window the higher percentage wins.

Run with:  python.exe -I -X utf8 statusline.py
"""

import json
import sys
import time

from claude_monitor.output.official import (
    capture_statusline,
    default_statusline_path,
    format_statusline,
)

WINDOWS = ("five_hour", "seven_day")
SAME_WINDOW_SECONDS = 60


def _number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def parse_window(raw):
    """Return (used_percentage, resets_at) for one window, or None if unusable."""
    if not isinstance(raw, dict):
        return None
    pct, reset = raw.get("used_percentage"), raw.get("resets_at")
    # Rejects NaN, and the Claude Code bug where the reset timestamp leaks into pct.
    if not _number(pct) or not 0 <= pct <= 101:
        return None
    if not _number(reset) or not 0 < reset < 1e11:
        return None
    return float(min(pct, 100)), int(reset)


def pick_newest(new, old, now):
    """Choose the window that reflects the latest state. Returns (window, from_new)."""
    if new is None:
        still_current = old is not None and old[1] > now
        return (old if still_current else None), False
    if old is None:
        return new, True
    if old[1] > new[1] + SAME_WINDOW_SECONDS:
        return old, False
    if abs(old[1] - new[1]) <= SAME_WINDOW_SECONDS and old[0] > new[0]:
        return old, False
    return new, True


def read_saved_limits():
    try:
        saved = json.loads(default_statusline_path().read_text())
    except (OSError, ValueError):
        return {}
    limits = saved.get("rate_limits") if isinstance(saved, dict) else None
    return limits if isinstance(limits, dict) else {}


def main():
    try:
        text = sys.stdin.read()
        payload = json.loads(text) if text.strip() else {}
    except Exception:
        payload = {}
    if not isinstance(payload, dict):
        payload = {}

    capture = None
    try:
        now = int(time.time())
        incoming = payload.get("rate_limits")
        incoming = incoming if isinstance(incoming, dict) else {}
        saved = read_saved_limits()

        merged, has_fresh_data = {}, False
        for name in WINDOWS:
            window, from_new = pick_newest(
                parse_window(incoming.get(name)), parse_window(saved.get(name)), now
            )
            if window is not None:
                merged[name] = {"used_percentage": window[0], "resets_at": window[1]}
                has_fresh_data = has_fresh_data or from_new

        if merged:
            capture = {"rate_limits": merged}
            if has_fresh_data:
                capture_statusline(capture, now_epoch=now)
    except Exception:
        pass  # a failed save must never blank the status bar

    try:
        line = format_statusline(payload, capture)
    except Exception:
        line = "claude-monitor"
    print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main())
