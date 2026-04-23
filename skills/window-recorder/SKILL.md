---
name: window-recorder
description: Use when the user wants to record app windows, capture screen recordings of specific apps, make demo videos, record VS Code and Figma simultaneously, or capture what's happening in an application. Triggers on "record window", "record screen", "opnemen", "screen capture", "record my app", "capture video", "record Figma", "record VS Code", "schermopname", "venster opnemen", "record for presentation", "demo recording".
---

# Window Recorder (macOS)

Record specific macOS app windows simultaneously at full Retina resolution.
Each window gets its own `.mov` file. Windows can overlap — each capture only sees its own window.

## Requirements

| Requirement | Detail |
|---|---|
| macOS | 12.3+ (ScreenCaptureKit) |
| Screen Recording permission | Grant to Terminal in System Settings → Privacy & Security |
| Claude Desktop | Requires the `local-shell` MCP server (see below) |
| Claude Code | No extra setup — Bash runs locally |

## How it works

Three files work together:

| File | Role |
|---|---|
| `record_windows` | Pre-compiled Swift binary. Interfaces with ScreenCaptureKit. |
| `start_recording.sh` | Lists windows, picks targets, launches the binary in the background. |
| `stop_recording.sh` | Sends SIGINT to the binary and reports the saved files. |

A single Swift process runs multiple ScreenCaptureKit streams in parallel (one per window). This is intentional — separate processes conflict on macOS (-3805 deadlock).

---

## MCP Dependency — local-shell

**Claude Desktop runs in an isolated Linux sandbox and cannot execute local Mac commands directly.**

This skill requires the `local-shell` MCP server from this same repository to be installed and registered. It provides one tool — `shell_run` — which Claude Desktop uses to run the recording scripts on your Mac.

**Setup (one-time):**

```bash
# 1. Install the MCP server
bash /path/to/window-recorder-repo/mcp/local-shell/setup.sh

# 2. The script prints the exact JSON snippet to add to:
#    ~/Library/Application Support/Claude/claude_desktop_config.json

# 3. Restart Claude Desktop
```

Once the MCP server is active, this skill works fully autonomously — no manual terminal steps needed.

---

## Deploying the recording scripts

Copy the three files from `skills/window-recorder/scripts/` to your project:

```bash
cp scripts/record_windows   /your/project/recording-tools/
cp scripts/start_recording.sh /your/project/recording-tools/
cp scripts/stop_recording.sh  /your/project/recording-tools/
```

Make them executable (Claude will do this automatically via `shell_run`):

```bash
chmod +x record_windows start_recording.sh stop_recording.sh
```

Recordings save in the **same directory as the scripts** by default (`$SCRIPT_DIR`).
Override with an environment variable: `OUTPUT_DIR=~/Movies bash start_recording.sh`

---

## Usage — Claude Desktop (with local-shell MCP)

Use `shell_run` for every step. Replace `/path/to/recording-tools` with the actual deployed path.

### Step 1 — Make binary executable and list available windows

```
shell_run:
  command: "chmod +x record_windows && ./record_windows --list"
  working_directory: "/path/to/recording-tools"
```

Output is tab-separated: `AppName \t BundleId \t WindowTitle \t Width \t Height`

### Step 2 — Present the window list in chat

Parse the output and show it as a numbered list, then ask the user which windows to record:

```
Beschikbare vensters:
1. Code       1920×1080  my-project — index.ts
2. Figma      2560×1440  Design System
3. Safari     1280×800   localhost:3000

Welke vensters wil je opnemen? (bv. "1 en 2" of "alles")
```

### Step 3 — Start recording

Map the user's choices to app names and call:

```
shell_run:
  command: "bash start_recording.sh Code Figma"
  working_directory: "/path/to/recording-tools"
  timeout: 10
```

Confirm success from the JSON response (`"success": true`) and tell the user the recording has started.

### Step 4 — Stop recording

When the user says they're done:

```
shell_run:
  command: "bash stop_recording.sh"
  working_directory: "/path/to/recording-tools"
  timeout: 30
```

Report the saved files from stdout to the user.

---

## Usage — Claude Code (CLI / desktop app)

Claude Code has direct Bash access — no MCP needed.

### Step 1 — List available windows

```bash
./record_windows --list
```

Present the output as a numbered list and ask which windows to record.

### Step 2 — Start recording

```bash
bash start_recording.sh Code Figma
```

### Step 3 — Stop recording

```bash
bash stop_recording.sh
```

---

## Interactive mode (user runs manually in Terminal)

Running `bash start_recording.sh` without arguments shows a TUI picker:

```
  ┌─ Selecteer vensters ─────────────────────────────┐
  │ ▸ ✓ Code               1920×1080  my-project     │
  │     Figma              2560×1440  Design System  │
  │     Safari             1280×800   localhost       │
  └─────────────────────────────────────────────────┘
    ↑↓ navigeer  ␣ selecteer  a alles  ⏎ start  q annuleer
```

---

## Customization

| Setting | How to change |
|---|---|
| Output directory | `OUTPUT_DIR=/path bash start_recording.sh` |
| Frame rate | Change `timescale: 30` in the Swift source |
| Show cursor | Set `cfg.showsCursor = true` in the Swift source |
| Quality | Adjust `bitsPerPixel` (default 4.0, range 1.0–8.0) |

---

## Troubleshooting

**Permission denied on binary**
The execute bit can be lost when files are unpacked. Always run `chmod +x record_windows` before the first use (the `shell_run` command in Step 1 does this automatically).

**"Screen Recording permission"**
Go to System Settings → Privacy & Security → Screen Recording and enable it for Terminal.

**"App niet gevonden"**
The app must be open with a visible window (≥ 200×200 px). Matching is case-insensitive on both app name and bundle ID.

**Recording starts but file is empty / too small**
Check `/tmp/record_windows.log` for detailed diagnostics including frame counts and timing.

**`local-shell` MCP not available**
In Claude Desktop, verify the server is registered in `claude_desktop_config.json` and that Claude Desktop was restarted after adding it.

---

## Technical notes

- **One process, multiple streams**: Two separate ScreenCaptureKit processes deadlock (-3805). Always use one process with multiple `SCStream` instances.
- **NSApplication is required**: Without `NSApplication.shared` + `.prohibited` activation policy → `CGS_REQUIRE_INIT` crashes.
- **Global state**: `SCStream`/`AVAssetWriter` references must be global or they get deallocated and the process exits silently.
- **AVAssetWriter timing**: Call `startSession(atSourceTime:)` with the FIRST frame's PTS inside the frame callback — not before. Starting too early silently drops all frames.
- **Frame filtering**: Only process frames where `SCFrameStatus == .complete`. Idle and status frames must be skipped.
- **Signal handling**: Use `DispatchSource.makeSignalSource` on `.main` queue, set up BEFORE async work begins.
- **macOS 26 API**: `includingWindows:` was renamed to `including:` but `excludingWindows:` kept the old name (API inconsistency).
- **ffmpeg / AVCaptureScreenInput**: Completely deprecated on modern macOS. Do not attempt.
