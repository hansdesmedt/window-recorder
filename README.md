# window-recorder

Record macOS app windows from Claude Desktop or Claude Code. Each window is captured as an independent `.mov` file at full Retina resolution using ScreenCaptureKit.

## What's in this repo

```
window-recorder/
├── skills/
│   └── window-recorder/          # Claude skill (SKILL.md + recording scripts)
│       ├── SKILL.md              # Skill definition — loaded by Claude
│       └── scripts/
│           ├── record_windows    # Pre-compiled Swift binary (ARM64 + x86_64)
│           ├── start_recording.sh
│           └── stop_recording.sh
└── mcp/
    └── local-shell/              # MCP server — lets Claude Desktop run local commands
        ├── server.py
        ├── setup.sh              # One-command installer
        └── requirements.txt
```

---

## Quick start

### 1. Install the skill plugin

Add this repo as a plugin so Claude can find the `window-recorder` skill:

```bash
# In Claude Code settings or CLAUDE.md, register the plugin:
# Path: /path/to/window-recorder
```

### 2. Install the local-shell MCP server (Claude Desktop only)

```bash
bash mcp/local-shell/setup.sh
```

The script creates a Python venv, installs the MCP dependency, and prints the JSON snippet you need to add to Claude Desktop's config file.

### 3. Register the MCP server

Add the printed snippet to `~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "local-shell": {
      "command": "/path/to/window-recorder/mcp/local-shell/.venv/bin/python3",
      "args": ["/path/to/window-recorder/mcp/local-shell/server.py"]
    }
  }
}
```

### 4. Restart Claude Desktop

The `local-shell` MCP server will now appear in Claude Desktop's tool list.

### 5. Deploy recording scripts to your project

Copy the scripts to wherever you want recordings saved:

```bash
cp skills/window-recorder/scripts/* /your/project/recording-tools/
chmod +x /your/project/recording-tools/record_windows
chmod +x /your/project/recording-tools/start_recording.sh
chmod +x /your/project/recording-tools/stop_recording.sh
```

---

## How it works

```
Claude Desktop
    │
    │  MCP (stdio)
    ▼
local-shell server          ← Python process on your Mac
    │  shell_run(command)
    ▼
start_recording.sh          ← bash script in your project
    │
    ▼
record_windows              ← Swift binary
    │  ScreenCaptureKit
    ▼
  app1.mov  app2.mov        ← saved next to the scripts
```

**Why a separate MCP server?**
Claude Desktop's built-in tools run on Anthropic's Linux servers, not your Mac. The `local-shell` MCP server is a small Python process that runs *on your Mac* and bridges the gap by executing shell commands locally.

---

## Recording workflow (Claude Desktop)

1. Claude calls `shell_run` with `chmod +x record_windows && ./record_windows --list`
2. Claude parses the output and shows a numbered window list in chat
3. You tell Claude which windows to record
4. Claude calls `shell_run` with `bash start_recording.sh Code Figma`
5. When you're done, Claude calls `shell_run` with `bash stop_recording.sh`
6. `.mov` files appear in your project directory

---

## Requirements

- macOS 12.3+ (ScreenCaptureKit)
- Python 3.10+ (for the MCP server)
- Screen Recording permission granted to Terminal

---

## Rebuilding the binary

The `record_windows` binary is pre-compiled for ARM64 + x86_64. If you need to rebuild it (e.g. after macOS API changes), the Swift source is in `skills/window-recorder/scripts/record_windows.swift`:

```bash
swiftc skills/window-recorder/scripts/record_windows.swift \
  -o skills/window-recorder/scripts/record_windows \
  -framework ScreenCaptureKit \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework AppKit \
  -O
```

Key implementation notes are in `SKILL.md` under **Technical notes**.
