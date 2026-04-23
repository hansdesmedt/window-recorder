#!/usr/bin/env python3
"""
Local Shell MCP Server
======================

Enables Claude Desktop to execute shell commands on the local Mac via the
Model Context Protocol (MCP). Without this server, Claude Desktop runs in an
isolated Linux sandbox and cannot start local processes like screen recorders,
scripts, or binaries.

Architecture
------------
- Transport : stdio  (Claude Desktop spawns this server as a subprocess)
- Framework : FastMCP (official MCP Python SDK)
- Tool      : shell_run — the single, general-purpose tool

Why a single tool?
------------------
A general `shell_run` tool is more flexible than task-specific tools. It lets
Claude compose any sequence of commands without requiring a server update every
time a new script is added. The calling skill (e.g. window-recorder) documents
*which* commands to run; this server just provides the execution capability.

Security note
-------------
This server runs with your Mac user's full permissions. Only install it when
you trust the Claude agent that will call it. Claude Desktop shows tool calls
before executing them, giving you visibility into what is being run.

Setup
-----
Run `bash setup.sh` once to create the venv and install dependencies, then
register the server in claude_desktop_config.json (setup.sh prints the snippet).

Usage (called by Claude Desktop via MCP)
-----------------------------------------
Claude will call shell_run like:
    shell_run(command="bash start_recording.sh Code Figma",
              working_directory="/path/to/recording-tools")

The tool returns a JSON object with stdout, stderr, exit_code, and success.
"""

import json
import os
import subprocess
from typing import Optional

from mcp.server.fastmcp import FastMCP
from pydantic import BaseModel, ConfigDict, Field

# ---------------------------------------------------------------------------
# Server initialisation
# ---------------------------------------------------------------------------

mcp = FastMCP(
    "local_shell_mcp",
    # Human-readable description shown in Claude Desktop's MCP panel
    instructions=(
        "Runs shell commands on the local Mac. "
        "Use shell_run to execute scripts, binaries, or any bash command "
        "that Claude Desktop cannot run directly."
    ),
)


# ---------------------------------------------------------------------------
# Input model
# ---------------------------------------------------------------------------


class ShellRunInput(BaseModel):
    """Validated input for the shell_run tool."""

    model_config = ConfigDict(
        str_strip_whitespace=True,
        validate_assignment=True,
        extra="forbid",  # Reject unknown fields — avoids silent mistakes
    )

    command: str = Field(
        ...,
        description=(
            "The bash command to execute on the local Mac. "
            "Can be any valid shell expression: a script call, a binary with flags, "
            "or a pipeline. Examples:\n"
            "  - 'chmod +x record_windows && ./record_windows --list'\n"
            "  - 'bash start_recording.sh Code Figma'\n"
            "  - 'bash stop_recording.sh'\n"
            "  - 'ls -la recordings/'"
        ),
        min_length=1,
    )

    working_directory: Optional[str] = Field(
        default=None,
        description=(
            "Absolute path of the directory to run the command in. "
            "Defaults to the user's home directory (~) when omitted. "
            "Set this to the directory that contains the scripts you want to run "
            "so that relative paths inside those scripts resolve correctly. "
            "Example: '/Users/hans/projects/my-app/recording-tools'"
        ),
    )

    timeout: Optional[int] = Field(
        default=30,
        description=(
            "Maximum number of seconds to wait before killing the command. "
            "Use a longer timeout for commands that take time to start (e.g. a recorder "
            "that waits 1 second before confirming). "
            "Range: 1–300 seconds. Default: 30."
        ),
        ge=1,
        le=300,
    )


# ---------------------------------------------------------------------------
# Tool definition
# ---------------------------------------------------------------------------


@mcp.tool(
    name="shell_run",
    annotations={
        "title": "Run Shell Command",
        # This tool CAN modify the system (start processes, write files)
        "readOnlyHint": False,
        # It can be destructive — caller should be deliberate
        "destructiveHint": True,
        # Same command may have different effects when run twice
        "idempotentHint": False,
        # Operates on the local machine, not an external web service
        "openWorldHint": False,
    },
)
async def shell_run(params: ShellRunInput) -> str:
    """Execute a shell command on the local Mac and return its output.

    Runs the given command in bash and returns stdout, stderr, exit code, and
    a boolean success flag. Use this whenever Claude Desktop needs to interact
    with the local filesystem or run local tools — for example:

    - Listing recordable windows:
        command  = "chmod +x record_windows && ./record_windows --list"
        cwd      = "/path/to/recording-tools"

    - Starting a recording:
        command  = "bash start_recording.sh Code Figma"
        cwd      = "/path/to/recording-tools"

    - Stopping a recording:
        command  = "bash stop_recording.sh"
        cwd      = "/path/to/recording-tools"

    - Checking a file exists:
        command  = "ls -lh recordings/"
        cwd      = "/path/to/project"

    Args:
        params (ShellRunInput):
            command (str)                  — bash command to run
            working_directory (str | None) — directory to run in (default: home dir)
            timeout (int | None)           — seconds before kill (default: 30, max: 300)

    Returns:
        str: JSON string with schema:
            {
                "stdout":    str,   # Everything the command printed to stdout
                "stderr":    str,   # Everything the command printed to stderr
                "exit_code": int,   # Process exit code  (0 = success, non-zero = error)
                "success":   bool   # True when exit_code == 0
            }

        On timeout or internal error, exit_code is -1 and success is false.
    """
    cwd = params.working_directory or os.path.expanduser("~")

    try:
        result = subprocess.run(
            params.command,
            shell=True,           # Run via shell so pipes, &&, etc. work
            capture_output=True,
            text=True,            # Decode stdout/stderr as UTF-8 strings
            cwd=cwd,
            timeout=params.timeout,
            executable="/bin/bash",  # Always use bash, regardless of user's default shell
        )

        return json.dumps(
            {
                "stdout": result.stdout,
                "stderr": result.stderr,
                "exit_code": result.returncode,
                "success": result.returncode == 0,
            },
            ensure_ascii=False,  # Preserve non-ASCII characters (emoji, Dutch, etc.)
        )

    except subprocess.TimeoutExpired:
        return json.dumps({
            "stdout": "",
            "stderr": (
                f"Command timed out after {params.timeout} seconds. "
                "Increase 'timeout' if the command needs more time to start."
            ),
            "exit_code": -1,
            "success": False,
        })

    except Exception as e:  # noqa: BLE001
        return json.dumps({
            "stdout": "",
            "stderr": f"Failed to execute command: {type(e).__name__}: {e}",
            "exit_code": -1,
            "success": False,
        })


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

if __name__ == "__main__":
    # stdio transport: Claude Desktop spawns this process and communicates
    # over stdin/stdout using the MCP protocol.
    mcp.run()
