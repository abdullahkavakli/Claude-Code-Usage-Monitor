# Windows tray icon and mini window

Shows Claude usage limits in two places on Windows:

- **Tray icon:** next to the clock, the used percentage of the 5-hour limit.
- **Mini window:** a small always-on-top window with one bar each for the 5-hour, 7-day and model-specific weekly limit (for example Fable).

It runs on Windows PowerShell 5.1, which ships with Windows. The interface is English; it switches to Turkish on a Turkish Windows, or with `-Language tr`.

## Colours

| Colour | Meaning |
|---|---|
| Green / amber / red | Official percentage: below 60% / 60–85% / 85% and above |
| Blue-grey | Local estimate only; no official data, not reliable |
| Dark grey | No data |

## Where the data comes from

| Data | Source | Refreshed |
|---|---|---|
| 5-hour and 7-day percentages | The `rate_limits` Claude Code sends to its status line (saved by `statusline.py`) | Whenever Claude Code refreshes |
| Model-specific weekly limit | Anthropic's usage endpoint (queried by `fetch_usage.py`) | At most every 5 minutes |
| Session cost and token count | `claude-monitor --once --output json` (local logs) | Every minute |

## Setup

The scripts expect `claude-monitor` installed in a `.venv` inside this folder. The steps below install nothing system-wide: everything, Python included, stays in this folder.

1. Download `uv-x86_64-pc-windows-msvc.zip` from the [uv releases](https://github.com/astral-sh/uv/releases) and put its `uv.exe` into `bin\` in this folder.
2. Open a Command Prompt in this folder and run:

   ```bat
   set UV_NO_CONFIG=1
   set UV_PYTHON_INSTALL_DIR=%CD%\python
   set UV_CACHE_DIR=%CD%\cache
   bin\uv.exe python install 3.13 --no-bin --no-registry --managed-python
   bin\uv.exe venv .venv --python python\cpython-3.13-windows-x86_64-none\python.exe
   bin\uv.exe pip install --python .venv\Scripts\python.exe --link-mode copy ..
   rmdir /s /q cache
   ```

   If you already have Python, you can create the `.venv` with it instead. What matters is that `.venv\Scripts\claude-monitor.exe` exists in this folder.

3. Add the status line entry to the Claude Code settings file (`%USERPROFILE%\.claude\settings.json`). Replace `C:/PATH` with the path of this folder and keep the forward slashes:

   ```json
   "statusLine": {
     "type": "command",
     "command": "C:/PATH/windows-tray/.venv/Scripts/python.exe -I -X utf8 C:/PATH/windows-tray/statusline.py"
   }
   ```

4. Double-click `start-tray.vbs`. If the icon is hidden behind the `^` arrow, drag it onto the taskbar.
5. To start it at every logon, open the `shell:startup` folder with `Win+R` and create a shortcut to `start-tray.vbs` there.

## Usage

- **Icon:** click it for the limits, reset times, session cost and the menu.
- **Mini window:** drag it with the mouse; its position is remembered. Click it for the same menu. Hide it with "Mini window" in the menu.
- **Stop:** "Exit" in the menu.

## Files

| File | Purpose |
|---|---|
| `tray.ps1` | The icon and the mini window. Must stay saved as UTF-8 with BOM. |
| `start-tray.vbs` | Starts `tray.ps1` without showing a console window. |
| `statusline.py` | Claude Code status line command; writes the official limits to `%USERPROFILE%\.claude-monitor\statusline\latest.json`. |
| `fetch_usage.py` | Queries model-specific limits; writes percentages to `state\usage-api.json`. |

## Privacy

- `fetch_usage.py` reads the Claude Code login token from `%USERPROFILE%\.claude\.credentials.json` and sends it only to `https://api.anthropic.com/api/oauth/usage`. The token is never written to any file.
- If you do not want this, delete `fetch_usage.py`. The icon and the mini window keep working; only the model-specific line disappears.
- No other data leaves the computer.

## Known limits

- **The usage endpoint is undocumented.** If Anthropic changes it, the model-specific line disappears.
- **Official percentages refresh only while Claude Code is running.** When it is closed, the last known value is shown until its window resets.
- **The local estimate is unreliable.** The tool guesses the plan limit from local logs, and that guess can be far from the real limit. Do not trust blue-grey values.
- **WSL logs are not read.** Official percentages are account-wide, so they include WSL usage, but the cost line does not.
- **The mini window also stays above full-screen applications.**
