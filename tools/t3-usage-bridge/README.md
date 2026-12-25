# t3-usage-bridge

Sends the Claude limits that T3 Code sees to OpenUsage.

## What it does

Each time Claude replies in T3 Code, the reply carries the current rate limits, and T3 Code writes them to its log files.
This tool reads the newest of those numbers and posts them to OpenUsage's local API (`POST /v1/limits/claude`, see [the local HTTP API](../../docs/local-http-api.md)).
OpenUsage then shows them on the Claude card:

| T3 Code window | OpenUsage resource |
| --- | --- |
| `five_hour` | `session` |
| `seven_day` | `weekly` |
| `seven_day_overage_included`, or the only usage scope | `fable` |

## Why it exists

Anthropic's usage endpoint rate-limits OpenUsage, so the Claude card can fall behind.
T3 Code already gets the same numbers with every Claude reply, at no extra cost.

## Install

You need the [Blood](https://blood-lang.org/) toolchain in `~/.blood/bin`.

```sh
tools/t3-usage-bridge/install.sh
```

This builds the tool, copies it to `~/.local/bin/t3-usage-bridge`, and starts it with launchd.
It runs at login, when T3 Code adds a log file, and once a minute.
Its log is `~/Library/Logs/OpenUsage/t3-usage-bridge.log`.

To see what it would send, without sending it:

```sh
~/.local/bin/t3-usage-bridge --dry-run
```

Other flags: `--logs DIR` (default `~/.t3/userdata/logs/provider`), `--url URL` (default `http://127.0.0.1:6736`), `--state DIR` (default `~/Library/Application Support/t3-usage-bridge`), `--repo DIR` and `--base REF` (the OpenUsage checkout and commit for [self-healing](#self-healing)), and `--t3 PATH` (default `~/.t3/bin/t3`).

## Self-healing

The tool notices when T3 Code changes its log format:

- the two newest rate-limit events, across all logs, don't parse, or have a window the tool doesn't know, or
- the logs of the last day hold 50 or more finished Claude turns but no rate-limit line.
  Claude doesn't send a rate-limit event with every turn: real logs show up to 18 turns in a row without one.

It then writes one line to its log, and starts a T3 Code thread in the OpenUsage project with `t3 thread start`.
The thread works in a new worktree, on a branch that starts at the main checkout's branch tip: it adds fixtures and tests for the new format, fixes the parser, and commits on a local branch, `t3-usage-bridge/fix-<commit>-<time>`.
Reviewer agents then review the commit, for up to 5 rounds; a clean round counts only for the exact commit that lands.
The thread then fast-forwards the main checkout's branch to the fix, runs `install.sh`, and checks that self-healing is still on. It never pushes.
It stops and leaves the branch for you when the reviews don't come clean, the main checkout has uncommitted changes or moved to another branch, or the fix changes files outside this folder.

The thread must run without approval prompts. T3 Code starts it with the OpenUsage project's default permission mode, so set that to **Full access** (Settings → Threads → New threads → Permissions, or the project's own setting). In a lower mode, the thread waits for you at its first git or install command.
The prompt is in [`fix_prompt.blood`](fix_prompt.blood).

`install.sh` passes the main OpenUsage checkout with `--repo` and the build's commit with `--base`. It leaves self-healing off, and says why, when the bridge has changes that aren't committed, when the main checkout's branch has no bridge yet, or when T3 Code isn't running or has no project for the checkout. Without `--repo`, the tool only logs the change.

A rate-limit event that carries only a status is valid, so it never counts as a format change. A format change that turns every event into that shape goes unseen.
The tool finds lines by their exact JSON text, as T3 Code writes it today (no spaces). If T3 Code starts to add spaces in its JSON, the tool finds no lines and can't tell that the format changed.

The tool starts at most one fix thread for each installed build, and doesn't retry a failed start, so a broken setup can't start a thread every minute.
T3 Code's nightly version changes every day, so the count goes by build, not by T3 Code version: after you install a fix, a new format change can start a new thread.
If T3 Code isn't running at that moment, the log says so; start the thread yourself, or remove the build's commit from `~/Library/Application Support/t3-usage-bridge/fix-started-builds` to try again.
With self-healing off, it logs each T3 Code version once, in `logged-t3-versions`; turning self-healing on later still starts a fix thread.

## Remove

```sh
tools/t3-usage-bridge/uninstall.sh
```

## Caveats

- T3 Code's log format is internal. A T3 Code update can change it; see [Self-healing](#self-healing).
  Run it with `--dry-run` to check: it prints the readings it finds, a count of the lines it couldn't read, and a line when the format changed.
- The events don't say which Claude login sent them. The numbers go to the card of the login Claude Code uses now. After you switch accounts, OpenUsage drops the readings from before the switch, and the card waits for your next Claude reply in T3 Code.
- The log only gets a line when OpenUsage took a newer reading or refused one, or when the log format changed. A run that finds nothing new, or finds OpenUsage closed, writes nothing.

## Develop

```sh
cd tools/t3-usage-bridge
blood test
blood check && blood lint && blood build
```

The test fixtures in `fixtures/` are real T3 Code lines with fake session IDs.
