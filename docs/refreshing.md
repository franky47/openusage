# Refreshing & Caching

## When data updates

- All enabled providers refresh together: once at launch, then every 5 minutes (a fixed cadence — there's no setting for it). Opening the popover does not start a second automatic pass. Providers fetch in parallel, so fast cards update without waiting for a slow one; close-together results are briefly grouped so a burst shows as one update and is saved once (adapted from Runway (mstallone/runway) #47, MIT). The batch itself still finishes only after every provider returns; notifications, history sync, and the next five-minute wait begin after that point.
- Turning a provider on (yourself in Customize, or automatically by first-launch/new-provider detection) fetches it promptly instead of waiting out the interval — even when the change lands in the middle of a refresh that's already running.
- The Dashboard and Settings footer shows `Next update in Nm`. **Clicking it (or pressing ⌘R while that footer is present)** refreshes immediately, skipping the cache.
- The one-shot `openusage` command reuses this same persisted cache for five minutes, refreshes missing or stale entries without starting the app, and exits. `openusage --force` runs the same forced provider refresh as ⌘R regardless of cache age.
- While a provider is fetching, a small spinner appears next to its name (and one shows in the footer beside the countdown), so you can tell a refresh is in flight rather than wondering if the numbers are stale.
- With [iCloud Sync](icloud-sync.md) on, a refresh batch writes one machine-history file after the whole
  batch finishes. Manual provider refreshes write after that provider finishes, and adjacent changes are
  debounced into one write.

## Caching

Snapshots are cached on disk and load instantly at launch, so you see your last-known values immediately instead of placeholders — even before the first fetch finishes.

Claude and Codex cache entries also remember which account produced them. If you swap the account
signed in at the provider's default home between launches, the previous account's cached values are
discarded at the next launch (the card starts empty and fills on its first fetch) instead of briefly
showing the old account's limits and plan under the new login.

A cached value only counts as *fresh* (skip-a-refresh fresh) when it was fetched **during the current running session**. So a value cached in an earlier session always re-fetches on the first pass after launch — you still see it instantly, but the app never waits out the old interval before getting live numbers. This matters after an update: a new app version refreshes right away instead of showing the previous version's data until its interval lapses. Within a session, a freshly fetched value then counts as fresh for one refresh interval before the next pass re-fetches it.

Claude, Codex, and pi spend history has a separate local-log parse cache under
`~/Library/Application Support/OpenUsage/log-scan-cache/`. It stores parsed usage events before OpenUsage
applies model-rate estimates, so pricing updates take effect without re-reading unchanged JSONL. On
relaunch, an entry is reused only when its path, size, modification time, and parser version still match.
When a supported JSONL file only grows, the scanner resumes from the last complete line and reads only
the appended bytes. A changed prefix, truncated file, incomplete appended line, or unusable parser state
falls back to a full streamed parse instead of dropping that record. Same-home cards share parsed data,
and changing one source file rewrites only that file's record. Old files leave the cache as the history
window advances, and identities unused for 35 days are removed. App writes are debounced until after
refresh; the one-shot CLI drains pending writes before it exits.

The append-only scanner is adapted from Runway (mstallone/runway, MIT). The Codex line scan checks
event markers in one pass, also adapted from Runway #45.

## Limit history

After each successful refresh, OpenUsage adds your limits to a history in
`~/Library/Application Support/OpenUsage/history/`, with one file per month (UTC).
A development build uses `history-dev/` instead.

- It writes a limit when the used amount, the reset time or the whole pace percentage changed, or when
  the last entry is 30 minutes old.
- It writes the resets you hold when they change or once a week, and each reset you use. For Claude and Codex it also
  notices a weekly reset used outside OpenUsage, from the jump in the limit.
- It writes the [pace line](pacing.md) with each limit, and each point where the line changes course.
- Cached values, failed refreshes and the last good values shown while Anthropic blocks updates add
  nothing. The `openusage` command never writes to the history.
- The history stays on this Mac forever and is never synced. If a write fails, the error goes to the
  [log](logging.md) and the app keeps running.

## When a fetch fails

A failed refresh **never wipes your data**: the last good values stay on screen, and a small warning triangle appears next to the provider's name — hover it for the error message (e.g. "Not logged in"). The error clears on the next successful refresh.

A provider that stops responding altogether is given up on after two minutes. Its spinner stops, the
warning triangle reads "Refresh timed out after 120s", and it is tried again on a later pass — so one
stuck provider can't leave a spinner turning for the rest of the session. The wait is deliberately long:
a healthy provider on a slow network can legitimately take over a minute, and it should be reported as
slow, not as broken.

The last good normalized history is preserved too, so a temporary provider failure—or a successful
limit refresh whose local log scan is temporarily unavailable—does not remove this Mac's previous
contribution from an iCloud-combined spend total.

Rows that have never had data show "No data" rather than made-up numbers.

## Keychain access

Some logins live in your macOS Keychain, and macOS asks before OpenUsage can read them.

- Choose **Always Allow** so later refreshes stay quiet.
- Each login shows one request at a time, and OpenUsage waits for your answer.
- If you choose **Deny**, OpenUsage stops asking for that login until you refresh manually.

## Stale data

Because a failed refresh keeps the last good values on screen, those values can persist if refreshes keep failing — so a plan or limit that changed on the provider's side could otherwise keep showing the old figures indefinitely. To make that obvious, a small **"Outdated"** tag appears next to the provider's name once its data is more than a couple of refresh cycles old (about ten minutes); hover it for the precise age ("Last updated 3h ago"). The tag stays short so it never crowds a long plan name. When you see it, the numbers below are from that earlier time, not live — usually because the provider is failing to refresh (check the warning triangle) or the Mac was asleep. A successful refresh clears it.

When Anthropic rate-limits Claude, OpenUsage keeps showing the last limits it read. The tag counts from that
reading, not from the refresh that repeated it, and the local API marks those limits `stale`.

## Limits from other programs

Another program on this Mac can post limits it saw to the [local API](local-http-api.md#post-v1limitsid).

- OpenUsage shows a posted limit only when it is newer than its own reading. It also fills a card that has no
  limits yet, for example right after you use a reset while Anthropic rate-limits OpenUsage.
  OpenUsage drops what was posted before the reset.
- When a posted percentage is 1 point or less below the shown one, in the same window, OpenUsage keeps the shown
  one. Claude's replies often report 1 point less than its usage endpoint, and without this the number would flip
  between the two. A larger fall shows at once; a real 1-point fall shows at OpenUsage's own next reading.
- Posted Claude limits go to the card of the login Claude Code uses. After you switch accounts, OpenUsage drops
  readings seen before it noticed the switch, so the card waits for your next Claude reply. A switch away and
  back while OpenUsage is closed goes unseen.
- The usage history gets each posted limit at the time the program saw it.
- OpenUsage's own next reading replaces a posted limit when that reading is newer.
- The "Outdated" tag stays while any limit on the card still comes from an old reading.
- After a restart, OpenUsage shows its own readings until the program posts again.

`tools/t3-usage-bridge` posts the Claude limits that T3 Code receives with every Claude reply.
That keeps Claude current while Anthropic rate-limits OpenUsage.
