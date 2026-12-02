#!/bin/bash
# Double-click to build Cooldown, install it to ~/Applications and start it.
# Safe to run again to update. A log is kept in ~/Library/Logs/Cooldown install.log.
cd "$(dirname "$0")" || exit 1
LOG="$HOME/Library/Logs/Cooldown install.log"
mkdir -p "$(dirname "$LOG")"
set -o pipefail
{
    echo "== Cooldown install, $(date)"
    if ! xcode-select -p >/dev/null 2>&1; then
        echo "Swift isn't available. macOS will now offer to install the Command Line Tools;"
        echo "run this again once that has finished."
        xcode-select --install
        exit 1
    fi
    scripts/build.sh --install
} 2>&1 | tee -a "$LOG"
status=$?
echo
if [ $status -eq 0 ]; then
    echo "Done. Cooldown is running: look for the flame/thermometer in the menu bar."
    echo "To connect, click the Dab Rite GO's left button 5 times (blue blink, double beep)."
else
    echo "Something went wrong (log: $LOG)."
fi
