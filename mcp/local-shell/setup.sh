#!/bin/bash
# =============================================================================
# setup.sh — Local Shell MCP Server installer
#
# Creates a Python virtual environment and installs the MCP dependency.
# Run this once after cloning the repo, then register the server in
# Claude Desktop (see README.md for the exact config snippet).
#
# Usage:
#   bash mcp/local-shell/setup.sh
# =============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
VENV_DIR="$SCRIPT_DIR/.venv"
PYTHON="${PYTHON:-python3}"

echo "🔧 Local Shell MCP — setup"
echo ""

# ─── Check Python ──────────────────────────────────────────────────────────────
if ! command -v "$PYTHON" &>/dev/null; then
  echo "❌ Python 3 niet gevonden. Installeer via: brew install python"
  exit 1
fi

PYTHON_VERSION=$("$PYTHON" -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')")
echo "   Python: $PYTHON ($PYTHON_VERSION)"

# ─── Create venv ───────────────────────────────────────────────────────────────
if [ -d "$VENV_DIR" ]; then
  echo "   venv:   $VENV_DIR (al aanwezig)"
else
  echo "   venv:   aanmaken in $VENV_DIR…"
  "$PYTHON" -m venv "$VENV_DIR"
  echo "   venv:   ✅ aangemaakt"
fi

# ─── Install dependencies ──────────────────────────────────────────────────────
echo "   deps:   mcp[cli] installeren…"
"$VENV_DIR/bin/pip" install --quiet --upgrade pip
"$VENV_DIR/bin/pip" install --quiet "mcp[cli]>=1.0.0"
echo "   deps:   ✅ geïnstalleerd"

# ─── Verify ────────────────────────────────────────────────────────────────────
"$VENV_DIR/bin/python3" -c "from mcp.server.fastmcp import FastMCP" 2>/dev/null \
  && echo "   import: ✅ OK" \
  || { echo "   import: ❌ mislukt — check je Python-versie (3.10+ vereist)"; exit 1; }

# ─── Print config snippet ──────────────────────────────────────────────────────
echo ""
echo "✅ Setup geslaagd!"
echo ""
echo "Voeg dit toe aan ~/Library/Application Support/Claude/claude_desktop_config.json"
echo "in het \"mcpServers\" blok:"
echo ""
cat <<JSON
    "local-shell": {
      "command": "$VENV_DIR/bin/python3",
      "args": ["$SCRIPT_DIR/server.py"]
    }
JSON
echo ""
echo "Herstart Claude Desktop daarna om de server te activeren."
