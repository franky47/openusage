#!/bin/sh
# Builds t3-usage-bridge and runs it under launchd for the current user.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
label=com.openusage.t3-usage-bridge
bin="$HOME/.local/bin/t3-usage-bridge"
plist="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"
t3="$HOME/.t3/bin/t3"

PATH="$HOME/.blood/bin:$PATH"
(cd "$here" && blood build)

# Self-healing starts its fix thread in the main checkout, from the commit this build came from.
repo=$(git -C "$here" worktree list --porcelain | sed -n "1s/^worktree //p")
base=$(git -C "$here" rev-parse HEAD)
heal=no
if ! git -C "$here" diff --quiet HEAD -- . || [ -n "$(git -C "$here" ls-files --others --exclude-standard -- .)" ]; then
    echo "Self-healing is off: commit the bridge's changes first, so the fix thread starts from this source."
elif ! git -C "$repo" cat-file -e "HEAD:tools/t3-usage-bridge/reading.blood" 2>/dev/null; then
    echo "Self-healing is off: the branch checked out in $repo has no bridge yet, and fix threads start from it."
elif ! "$t3" thread list --project "$repo" >/dev/null 2>&1; then
    echo "Self-healing is off: T3 Code isn't running, or has no project for $repo."
else
    heal=yes
fi

mkdir -p "$HOME/.local/bin" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/OpenUsage"
install -m 0755 "$here/t3_usage_bridge" "$bin"
cp "$here/launchd/$label.plist" "$plist"
# plutil keeps every path as it is, & and quotes included.
plutil -replace ProgramArguments -json "[]" "$plist"
plutil -insert ProgramArguments.0 -string "$bin" "$plist"
plutil -replace WatchPaths -json "[]" "$plist"
plutil -insert WatchPaths.0 -string "$HOME/.t3/userdata/logs/provider" "$plist"
plutil -replace StandardOutPath -string "$HOME/Library/Logs/OpenUsage/t3-usage-bridge.log" "$plist"
plutil -replace StandardErrorPath -string "$HOME/Library/Logs/OpenUsage/t3-usage-bridge.log" "$plist"
if [ "$heal" = yes ]; then
    plutil -insert ProgramArguments.1 -string --repo "$plist"
    plutil -insert ProgramArguments.2 -string "$repo" "$plist"
    plutil -insert ProgramArguments.3 -string --base "$plist"
    plutil -insert ProgramArguments.4 -string "$base" "$plist"
fi
plutil -lint "$plist" >/dev/null

launchctl bootout "$domain/$label" 2>/dev/null || true
# launchd can take a moment to let go of the old job.
for attempt in 1 2 3 4 5; do
    launchctl bootstrap "$domain" "$plist" && break
    [ "$attempt" = 5 ] && exit 1
    sleep 1
done

echo "Installed $bin and started $label."
echo "Log: $HOME/Library/Logs/OpenUsage/t3-usage-bridge.log"
