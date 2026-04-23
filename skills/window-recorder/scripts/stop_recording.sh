#!/bin/bash
#
# stop_recording.sh
# Stop the recorder process and show results.
#

FILES_FILE="/tmp/multi_screen_recorder_files"
PID_FILE="/tmp/record_windows.pid"

if [ ! -f "$PID_FILE" ]; then
  echo "⚠️  Geen actieve opname gevonden (geen PID-bestand)."
  exit 1
fi

PID=$(cat "$PID_FILE")

# ─── Step 1: Send SIGINT ─────────────────────────────────────────────────────
echo "⏹  Opname stoppen… (PID $PID)"
if kill -0 "$PID" 2>/dev/null; then
  kill -INT "$PID"
  echo "  ✓ SIGINT gestuurd"
else
  echo "  ⚠  Proces was al gestopt"
fi

# ─── Step 2: Wait for process to finish ───────────────────────────────────────
echo ""
echo "⏳ Wachten op finalisatie…"
for i in $(seq 1 15); do
  if ! kill -0 "$PID" 2>/dev/null; then
    echo "  ✓ Recorder afgesloten"
    break
  fi
  sleep 1
  if [ "$i" -eq 15 ]; then
    echo "  ⚠  Reageert niet na 15s — forceer"
    kill -9 "$PID" 2>/dev/null
  fi
done
rm -f "$PID_FILE"

# ─── Step 3: Report results ──────────────────────────────────────────────────
echo ""
echo "📁 Resultaat:"

if [ -f "$FILES_FILE" ]; then
  while IFS=: read -r LABEL APP_LOWER OUT_FILE; do
    [ -z "$OUT_FILE" ] && continue

    # Check tracking file
    TRACKING="/tmp/record_window_${APP_LOWER}_outputpath"
    ACTUAL="$OUT_FILE"
    if [ -f "$TRACKING" ]; then
      TRACKED=$(cat "$TRACKING")
      [ -n "$TRACKED" ] && [ -f "$TRACKED" ] && ACTUAL="$TRACKED"
      rm -f "$TRACKING"
    fi

    if [ -f "$ACTUAL" ]; then
      SIZE=$(stat -f%z "$ACTUAL" 2>/dev/null || stat -c%s "$ACTUAL" 2>/dev/null)
      SIZE_KB=$((SIZE / 1024))
      if [ "$SIZE" -gt 1000 ]; then
        echo "  ✅ $LABEL → $(basename "$ACTUAL")  ($SIZE_KB KB)"
      else
        echo "  ❌ $LABEL → $(basename "$ACTUAL")  ($SIZE bytes — te klein)"
      fi
    else
      echo "  ❌ $LABEL → niet gevonden"
    fi
  done < "$FILES_FILE"
  rm -f "$FILES_FILE"
else
  echo "  (geen bestanden-registratie gevonden)"
fi

echo ""
echo "✅ Klaar."
echo "   Debug log: cat /tmp/record_windows.log"
