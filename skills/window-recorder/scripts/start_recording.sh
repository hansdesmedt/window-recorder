#!/bin/bash
#
# start_recording.sh
# Record multiple app windows simultaneously.
#
# Usage:
#   bash start_recording.sh                  # interactive picker (terminal)
#   bash start_recording.sh Code Figma       # record specific apps (non-interactive / Claude)
#   bash stop_recording.sh                   # stop and save
#
# OUTPUT_DIR can be overridden via environment variable:
#   OUTPUT_DIR=/tmp bash start_recording.sh
#

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR}"
TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")
FILES_FILE="/tmp/multi_screen_recorder_files"

SWIFT_SRC="$SCRIPT_DIR/record_windows.swift"
SWIFT_BIN="$SCRIPT_DIR/record_windows"

# ─── Ensure binary is executable (permissions can be lost when unpacked) ──────
[ -f "$SWIFT_BIN" ] && chmod +x "$SWIFT_BIN"

# ─── Compile if needed (only when Swift source is present and newer) ──────────
if [ ! -f "$SWIFT_BIN" ]; then
  if [ -f "$SWIFT_SRC" ]; then
    echo "🔨 Compileer record_windows.swift…"
    if ! swiftc "$SWIFT_SRC" -o "$SWIFT_BIN" \
      -framework ScreenCaptureKit \
      -framework AVFoundation \
      -framework CoreMedia \
      -framework AppKit \
      -O 2>&1; then
      echo "❌ Compilatie mislukt."
      exit 1
    fi
    echo "✅ Compilatie geslaagd."
    echo ""
  else
    echo "❌ record_windows binary niet gevonden in $SCRIPT_DIR"
    exit 1
  fi
elif [ -f "$SWIFT_SRC" ] && [ "$SWIFT_SRC" -nt "$SWIFT_BIN" ]; then
  echo "🔨 Compileer record_windows.swift (broncode is nieuwer)…"
  if ! swiftc "$SWIFT_SRC" -o "$SWIFT_BIN" \
    -framework ScreenCaptureKit \
    -framework AVFoundation \
    -framework CoreMedia \
    -framework AppKit \
    -O 2>&1; then
    echo "❌ Compilatie mislukt."
    exit 1
  fi
  echo "✅ Compilatie geslaagd."
  echo ""
fi

# ─── Interactive TUI picker ───────────────────────────────────────────────────

pick_windows() {
  local WINDOW_DATA="$1"
  local -a APP_NAMES=()
  local -a TITLES=()
  local -a SIZES=()
  local -a SELECTED=()
  local NUM=0

  # Parse window data into arrays
  while IFS=$'\t' read -r APP _BUNDLE TITLE WIDTH HEIGHT; do
    APP_NAMES+=("$APP")
    TITLES+=("$TITLE")
    SIZES+=("${WIDTH}×${HEIGHT}")
    SELECTED+=(0)
    NUM=$((NUM + 1))
  done <<< "$WINDOW_DATA"

  if [ "$NUM" -eq 0 ]; then
    echo "❌ Geen vensters gevonden."
    exit 1
  fi

  local CURSOR=0

  # Draw the picker
  draw_picker() {
    # Move cursor up to redraw (except first draw)
    if [ "${FIRST_DRAW:-1}" -eq 0 ]; then
      printf "\033[%dA" $((NUM + 4))
    fi
    FIRST_DRAW=0

    echo ""
    echo "  ┌─ Selecteer vensters ─────────────────────────────┐"
    for i in $(seq 0 $((NUM - 1))); do
      local marker="  "
      local arrow="  "
      if [ "${SELECTED[$i]}" -eq 1 ]; then
        marker="✓ "
      fi
      if [ "$i" -eq "$CURSOR" ]; then
        arrow="▸ "
      fi
      printf "  │ %s%s%-18s %10s  %-16s │\n" "$arrow" "$marker" "${APP_NAMES[$i]}" "${SIZES[$i]}" "${TITLES[$i]:0:16}"
    done
    echo "  └─────────────────────────────────────────────────┘"
    echo "    ↑↓ navigeer  ␣ selecteer  a alles  ⏎ start  q annuleer"
  }

  FIRST_DRAW=1
  draw_picker

  # Read keys
  while true; do
    # Read a single key (raw mode)
    IFS= read -rsn1 KEY

    case "$KEY" in
      # Enter
      "")
        break
        ;;
      # Space
      " ")
        if [ "${SELECTED[CURSOR]}" -eq 0 ]; then
          SELECTED[CURSOR]=1
        else
          SELECTED[CURSOR]=0
        fi
        draw_picker
        ;;
      # Escape sequence (arrow keys)
      $'\x1b')
        read -rsn2 SEQ
        if [ "${SEQ:0:1}" = "[" ]; then
          SEQ2="${SEQ:1:1}"
          case "$SEQ2" in
            A) # Up
              CURSOR=$(( (CURSOR - 1 + NUM) % NUM ))
              draw_picker
              ;;
            B) # Down
              CURSOR=$(( (CURSOR + 1) % NUM ))
              draw_picker
              ;;
          esac
        fi
        ;;
      # 'a' for all
      a|A)
        local all_selected=1
        for i in $(seq 0 $((NUM - 1))); do
          if [ "${SELECTED[$i]}" -eq 0 ]; then
            all_selected=0
            break
          fi
        done
        for i in $(seq 0 $((NUM - 1))); do
          if [ "$all_selected" -eq 1 ]; then
            SELECTED[i]=0
          else
            SELECTED[i]=1
          fi
        done
        draw_picker
        ;;
      # 'q' to quit
      q|Q)
        echo ""
        echo "  Geannuleerd."
        exit 0
        ;;
    esac
  done

  # Collect selected apps
  PICKER_RESULT=()
  for i in $(seq 0 $((NUM - 1))); do
    if [ "${SELECTED[$i]}" -eq 1 ]; then
      PICKER_RESULT+=("${APP_NAMES[$i]}")
    fi
  done
}

# ─── Determine which apps to record ──────────────────────────────────────────
SELECTED_APPS=()

if [ $# -gt 0 ]; then
  # Apps given as arguments (non-interactive / Claude mode)
  SELECTED_APPS=("$@")
else
  echo "🔍 Beschikbare vensters ophalen…"

  WINDOW_DATA=$("$SWIFT_BIN" --list 2>/dev/null)

  if [ -z "$WINDOW_DATA" ]; then
    echo "❌ Geen vensters gevonden. Zijn de apps open?"
    exit 1
  fi

  pick_windows "$WINDOW_DATA"
  SELECTED_APPS=("${PICKER_RESULT[@]}")

  echo ""
fi

if [ ${#SELECTED_APPS[@]} -eq 0 ]; then
  echo ""
  echo "  ⚠  Geen vensters geselecteerd."
  exit 1
fi

# ─── Build arguments and start recording ──────────────────────────────────────
true > "$FILES_FILE"
RECORD_ARGS=()

echo ""
echo "🎬 Opnames starten…"
echo "   Uitvoermap: $OUTPUT_DIR"
for APP in "${SELECTED_APPS[@]}"; do
  LABEL=$(echo "$APP" | tr '[:upper:]' '[:lower:]' | tr ' ' '_')
  OUT_FILE="$OUTPUT_DIR/${LABEL}_${TIMESTAMP}.mov"

  echo "${LABEL}:${LABEL}:${OUT_FILE}" >> "$FILES_FILE"
  RECORD_ARGS+=("$APP" "$OUT_FILE")

  echo "   ▶ $APP → $(basename "$OUT_FILE")"
done

echo ""

"$SWIFT_BIN" "${RECORD_ARGS[@]}" > /tmp/record_windows_stdout.log 2>&1 &
BG_PID=$!

# Give it a moment to start and check it's still running
sleep 1
if ! kill -0 "$BG_PID" 2>/dev/null; then
  echo "❌ Recorder onverwacht gestopt. Check: cat /tmp/record_windows.log"
  exit 1
fi

echo "✅ Opnames gestart (PID $BG_PID)."
echo "   Stop:  bash stop_recording.sh"
echo "   Log:   cat /tmp/record_windows.log"
