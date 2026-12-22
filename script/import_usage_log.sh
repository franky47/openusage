#!/bin/bash
# Converts the 30-minute usage log into OpenUsage's usage history. Close OpenUsage first, then run:
#
#   ./script/import_usage_log.sh [usage.log] [history folder]
#
# It replaces an earlier import, so you can run it again.
set -euo pipefail
umask 077

LOG="${1-$HOME/Library/Logs/openusage/usage.log}"
HISTORY="${2-$HOME/Library/Application Support/OpenUsage/history}"

if [[ "$LOG" == -* || "$HISTORY" == -* || ! -f "$LOG" || ! -r "$LOG" ]]; then
    echo "Usage: $0 [usage.log] [history folder]" >&2
    echo "Not a readable log file, or an unknown option: $*" >&2
    exit 2
fi

mkdir -p "$HISTORY"
jq -cnR '
    604800 as $window
    | inputs
    | select(contains("[stale]") | not)
    | capture("^(?<at>\\S+Z) (?<limit>claude/weekly|claude/fable|codex/weekly): (?<used>[0-9.]+)% used\\b.* at (?<resetsAt>\\S+Z)")
    | (.limit / "/") as [$card, $resource]
    | ((1 - ((.resetsAt | fromdate) - (.at | fromdate)) / $window) * 100 | [0, .] | max | [100, .] | min) as $plain
    | {
        kind: "point", at, cardId: $card, resource: $resource, used: (.used | tonumber), limit: 100,
        resetsAt, windowSeconds: $window, pace: $plain, plain: $plain
      }
' "$LOG" > "$HISTORY/import-usage-log.tmp"

if [[ ! -s "$HISTORY/import-usage-log.tmp" ]]; then
    rm "$HISTORY/import-usage-log.tmp"
    echo "No points found in $LOG" >&2
    exit 1
fi
mv "$HISTORY/import-usage-log.tmp" "$HISTORY/import-usage-log.jsonl"
echo "Imported $(wc -l < "$HISTORY/import-usage-log.jsonl" | tr -d ' ') points into $HISTORY/import-usage-log.jsonl"
