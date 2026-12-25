# Local HTTP API

OpenUsage exposes an HTTP API on the loopback interface so other local apps can read the same usage data shown in the menu bar. One route lets a local program post limits it saw.

**Base URL:** `http://127.0.0.1:6736`

The server starts automatically with the app. If the port is already in use, the feature is silently disabled for that session.

## Routes

### `GET /v1/limits`

Returns a machine-facing envelope for all **enabled** providers. Providers and resources are keyed by
stable IDs; values are raw scalars with explicit units. This is the preferred route for new integrations
and the format the `openusage` CLI prints, without `pace`.

### `GET /v1/limits/:id`

Returns the same envelope containing every provider the ID names. It works for disabled providers too.
Matching is plain string comparison: an exact provider ID names that provider, and a family ID
(`claude`, `codex`) names every account card of that family — with one account that's exactly the one
card. There is no aliasing or "pick the right account" logic; the same request always names the same
providers.

- **200 OK** — limits envelope with every matched provider that has data (an `errors` entry appears
  when a refresh failed; a matched provider with no data yet simply has no entry).
- **404 Not Found** — the ID names no known provider and no family.

### `GET /v1/history/:id?since=<ISO 8601>`

Returns the [limit history](refreshing.md#limit-history) and the [pace line](pacing.md) of every provider
the ID names (same matching as `/v1/limits/:id`).

`since` is optional. It defaults to the start of the previous window of the provider's longest limit, and
goes back 35 days at most. Write a `+` in a time zone as `%2B`, or use `Z`.

- **200 OK** — history envelope. A matched provider with no data yet has no entry.
- **400 Bad Request** — `since` is empty or not a date.
- **404 Not Found** — the ID names no known provider and no family.

### `POST /v1/limits/:id`

Posts limits that another program on this Mac saw, for example the Claude limits T3 Code receives with each reply.
OpenUsage shows each one that is newer than its own reading. See [Limits from other programs](refreshing.md#limits-from-other-programs).

```jsonc
// Content-Type: application/json
{
  "source": "t3code",          // optional, for the log
  "resources": {
    "weekly": {
      "used": 85, "limit": 100,
      "resetsAt": "2026-12-29T04:00:00.000Z", "windowSeconds": 604800,
      "observedAt": "2026-12-24T17:41:04.267Z"
    }
  }
}
```

- `:id` must name exactly one card: its card ID, or a family ID. For `claude`, OpenUsage reads which login
  Claude Code uses at each post and picks that login's card, which after a swap can be a `claude@…` card.
  It drops readings seen before the first post that found that login. A switch away and back while OpenUsage
  is closed goes unseen.
- Resource keys are the card's consumption resources that come from a meter, for example Claude
  `session`, `weekly`, `fable` and `sonnet`.
- `used` is 0 or more and `limit` more than 0, in the resource's unit.
- `resetsAt` and `windowSeconds` are optional. Without them, OpenUsage keeps the ones it has.
  A card with no limits at all, like Claude while it shows "Rate limited", gets a row for each posted percent
  limit. Send `windowSeconds` so the row gets a pace line too.
- A limit whose `resetsAt` has passed is ignored.
- `observedAt` is when the program saw the value, at most 5 minutes in the future. A later time counts as
  the time OpenUsage got the request.
- The body is at most 64 KB.

Replies:

- **200 OK** — `{"applied":["weekly"],"ignored":[]}`. `ignored` lists the keys OpenUsage already shows a newer
  reading for, or can't show: its window has reset, or the card has no row for it.
- **400 Bad Request** — `invalid_body`, or `unknown_resource` for a key that can't be posted.
- **403 Forbidden** — the request carries an `Origin` header. Browsers send one with every POST.
- **404 Not Found** — the ID names no known card.
- **409 Conflict** — `unknown_login` when Claude Code uses a login OpenUsage has no card for, `ambiguous_provider` when a family
  has several cards and OpenUsage can't tell which login is current, `no_snapshot` when the card has no data yet.
- **411 Length Required**, **413 Content Too Large**, **415 Unsupported Media Type** (anything but `application/json`).

### `GET /v1/usage`

Returns the legacy UI-oriented snapshots for all **enabled** providers, in your dashboard order. Existing
consumers remain supported while this route is deprecated; new consumers should use `/v1/limits`.

Both routes read the same rendered provider snapshots. When iCloud Sync is on, that means they both see
the same iCloud-combined usage as the dashboard; `/v1/usage` returns the old UI-oriented shape, while
`/v1/limits` projects the data into stable resource IDs and raw scalar values.

- **200 OK** — JSON array (may be empty `[]` if nothing has been fetched yet).

### `GET /v1/usage/:id`

Returns the latest snapshots for every provider the ID names (same matching as `/v1/limits/:id`).
Works for disabled providers too.

- **200 OK** — JSON array, one snapshot per matched provider that has one (`[]` when none do yet).
- **404 Not Found** — the ID names no known provider and no family.

> **Breaking change:** this route previously returned a single JSON object and `204` when the
> provider had no snapshot. It now always returns an array, so the shape stays identical whether an
> ID names one provider or a whole account family.

### Everything else

`POST` works on `/v1/limits/:id` only. Other methods return **405**; unknown routes return **404**. When the server is already handling its maximum of 16 concurrent connections, requests get **503** — back off and retry.

## Limits response shape

```jsonc
{
  "schema": "openusage.limits.v1",
  "generatedAt": "2026-07-13T01:40:00.000Z",
  "providers": {
    "codex": {
      "displayName": "Codex",
      "plan": "Pro 200",
      "fetchedAt": "2026-07-13T01:39:30.000Z",
      "expiresAt": "2026-07-13T01:44:30.000Z",
      "stale": false,
      "resources": {
        "session": {
          "kind": "consumption",
          "unit": "percent",
          "used": 42,
          "limit": 100,
          "remaining": 58,
          "utilization": 0.42,
          "resetsAt": "2026-07-13T06:00:00.000Z",
          "windowSeconds": 18000,
          "pace": { "value": 13.3, "plain": 13.3, "targetAt": null, "resetId": null, "projected": null }
        },
        "weekly": {
          "kind": "consumption",
          "unit": "percent",
          "used": 20,
          "limit": 100,
          "remaining": 80,
          "utilization": 0.2,
          "resetsAt": "2026-07-17T01:40:00.000Z",
          "windowSeconds": 604800,
          "pace": {
            "value": 60,
            "plain": 42.9,
            "targetAt": "2026-07-15T01:40:00.000Z",
            "resetId": "credit-1",
            "projected": { "value": 48.8, "at": "2026-07-15T01:40:00.000Z", "ratePerDay": 14.4 }
          }
        },
        "credits": {
          "kind": "balance",
          "unit": "credits",
          "available": 821
        },
        "rateLimitResets": {
          "kind": "balance",
          "unit": "resets",
          "available": 1,
          "expiresAt": ["2026-07-15T02:10:00.000Z"],
          "items": [
            { "id": "credit-1", "expiresAt": "2026-07-15T02:10:00.000Z", "type": "codexCredit" }
          ]
        }
      }
    }
  },
  "errors": []
}
```

`kind` is `consumption` (`used`) or `balance` (`available`). Bounded consumption also carries `limit`,
`remaining`, and a 0–1 `utilization`. Reset, window, expiry-list, and `estimated` fields appear only when
the provider supplies that meaning. A provider or resource with no current value is omitted rather than
invented as zero. `expiresAt` is always `fetchedAt` plus the same five-minute freshness interval used by
the app and CLI; `stale` says whether that instant has passed. `fetchedAt` is when the limits were read: while
Anthropic rate-limits Claude, that is the last reading OpenUsage repeats. Refresh failures appear in `errors` as
`{"providerId":"…","message":"…"}` while a last-good provider snapshot remains available.
For bounded progress resources, `unit` follows the provider's live metric format. For example, Cursor
`totalUsage` is `percent` on percentage-based plans, `requests` on request-based Enterprise plans, and
`usd` when Cursor reports a dollar pool. Copilot `premiumCredits` is `percent` on paid plans and a
`credits` count on org-managed seats that only report personal `credits_used`. Claude `extraUsage` is
the billing currency in lowercase (`usd`, `eur`, …). OpenCode `session`,
`weekly`, and `monthly` are `percent`. An untouched OpenCode `session` omits `resetsAt`; the field appears
with the anchored reset instant after the first model call starts the rolling window, even while `used`
is still 0 because OpenCode reports whole percentages.

`pace` appears on each consumption resource with a running window. Just after launch it is absent until the
app has read its history. Compare it with `used` as a percentage of `limit`:

- `value`: the [pace line](pacing.md) now, in percent. `plain`: the same without planned resets.
- `targetAt`: when to use the reset planned for this window. It can be in the past, if you didn't use the
  reset yet. `resetId`: that reset's `id` in `rateLimitResets.items`. Both are `null` when no reset is planned.
- `projected`: where `used` ends up if the [rate of the last 24 hours](pacing.md#projection) carries on.
  `value` is in percent, at the time `at`: the target of the planned reset if it is still ahead, else the
  window's reset. A `value` of 100 with an earlier `at` means you reach the limit at `at`.
  `ratePerDay` is the rate, in percent of the limit a day. `null` with less than 6 hours of history since
  the last reset.

`items` lists each reset you hold: its `id`, `expiresAt` and `type` (`weekly`, `fable`, `codexCredit`, or
`unknown` when OpenUsage doesn't know what it clears). It is absent when there are none, or when the provider
sent only a count.

### Public resources

| Provider | Resource keys |
| --- | --- |
| Claude | `session`, `weekly`, `sonnet`, `fable`, `extraUsage`, `rateLimitResets` |
| Codex | `session`, `weekly`, `spark`, `sparkWeekly`, `credits`, `creditValue`, `rateLimitResets` |
| Cursor | `totalUsage`, `grokBot`, `autoUsage`, `apiUsage`, `onDemand`, `requests`, `credits` |
| Antigravity | `geminiSession`, `geminiWeekly`, `argonWeekly`, `nonGeminiSession`, `nonGeminiWeekly` |
| Copilot | `premiumCredits`, `extraUsage`, `orgCredits`, `orgSpend`, `chat`, `completions` |
| Devin | `daily`, `weekly`, `extraUsageBalance` |
| Grok | `weekly` |
| Ollama | `session`, `weekly`, `monthly` |
| OpenCode | `session`, `weekly`, `monthly` |
| OpenRouter | `credits`, `balance`, `keyLimit` |
| Z.ai | `session`, `weekly`, `webSearches` |

Charts, colors, subtitles, formatted badges, layout state, and historical spend periods stay out of this
contract. Codex's combined Credits UI row becomes two scalar resources: `credits` and `creditValue`.
Antigravity's `argonWeekly` reports the separate Gemini 4 Argon weekly quota when the account exposes
it. It is omitted when unavailable, including on older endpoints and accounts without that quota.

## History response shape

```jsonc
{
  "schema": "openusage.history.v1",
  "generatedAt": "2026-12-24T04:00:00.000Z",
  "cards": {
    "claude": {
      "since": "2026-12-15T04:00:00.000Z",
      "records": [
        { "kind": "point", "at": "…", "cardId": "claude", "resource": "weekly", "used": 30, "limit": 100,
          "resetsAt": "…", "windowSeconds": 604800, "pace": 63.6, "plain": 28.6 },
        { "kind": "resets", "at": "…", "cardId": "claude", "items": [{ "id": "…", "expiresAt": "…", "type": "weekly" }] },
        { "kind": "anchor", "at": "…", "cardId": "claude", "resource": "weekly", "value": 28.6, "used": 21 },
        { "kind": "resetUsed", "at": "…", "cardId": "claude", "itemId": "…", "resources": ["weekly", "fable"] }
      ],
      "lines": {
        "weekly": [{ "at": "2026-12-22T04:00:00.000Z", "value": 0 }, { "at": "2026-12-25T07:29:00.000Z", "value": 100 }]
      }
    }
  }
}
```

`records` are oldest first. A `point` is one reading of a limit, `resets` the resets you hold from then on,
`resetUsed` a reset you used, and `anchor` a point where the pace line changed course. `lines` holds the
corners of each limit's pace line, in percent, from the start of this window to the end of the next one.
Two corners at the same time are a drop. A limit without a running window has no line.

## Legacy usage response shape

```jsonc
{
  "providerId": "claude",
  "displayName": "Claude",
  "plan": "Team 5x",
  "lines": [
    {
      "type": "progress",
      "label": "Session",
      "used": 42.0,
      "limit": 100.0,
      "format": { "kind": "percent" },          // or "dollars", "currency" (+ "code", e.g. "EUR"), or "count" (+ "suffix")
      "resetsAt": "2026-03-26T13:00:00.161Z",   // optional
      "periodDurationMs": 18000000,             // optional
      "color": null
    },
    {
      "type": "text",
      "label": "Today",
      "value": "$5.17 · 9.2M tokens",
      "color": null,
      "subtitle": null
    },
    {
      "type": "badge",
      "label": "Pay as you go",
      "text": "2500 cap",
      "color": "#22c55e",
      "subtitle": null
    },
    {
      "type": "barChart",
      "label": "Usage Trend",
      "points": [
        { "label": "Mar 25", "value": 1200000.0, "valueLabel": "1.2M tokens" },
        { "label": "Mar 26", "value": 2400000.0, "valueLabel": "2.4M tokens" }
      ],
      "note": "Estimated from local Claude logs at API rates.",
      "color": null
    }
  ],
  "fetchedAt": "2026-03-26T11:16:29.000Z"
}
```

Line types are `progress`, `text`, `badge`, and `barChart`. A `barChart` line carries a `points` array — one `{ label, value, valueLabel? }` per day, oldest first — plus an optional `note`; `value` is the day's token count, `valueLabel` its pre-formatted readout, and `label` a localized month/day (e.g. "Mar 25"). `fetchedAt` is when the snapshot was last fetched successfully (ISO 8601).

The in-app model breakdown shown when hovering spend rows is not included in this API yet. Spend rows continue to serialize as the same `text` lines so existing local integrations keep their current shape.

## Errors

```json
{ "error": "provider_not_found" }
```

Codes: `provider_not_found`, `not_found`, `invalid_since`, `method_not_allowed`, `server_busy`,
`invalid_body`, `unknown_resource`, `forbidden`, `unknown_login`, `ambiguous_provider`, `no_snapshot`, `length_required`,
`body_too_large`, `unsupported_media_type`.

## CORS and privacy

All responses include permissive CORS headers (`Access-Control-Allow-Origin: *`, methods `GET, OPTIONS`). `OPTIONS` requests return **204** for preflight.

The server only listens on the loopback interface (`127.0.0.1`), so it is not reachable from other machines on your network. Because the CORS header is permissive, though, a web page open in your browser can read your usage snapshots and limit history from this API while the app is running. The data exposed is your usage numbers and the resets you hold — no credentials or tokens are ever served. This matches the original app's behavior so existing integrations keep working.

A web page can't post limits. Browsers send an `Origin` header with every POST, and OpenUsage refuses those.
A JSON body also makes the browser ask first, and OpenUsage allows pages only `GET`.

## Caching behavior

The API serves whatever the app is showing: only successful fetches replace data, so a failed refresh never blanks the API — you keep getting the last good snapshot. See [Refreshing & caching](refreshing.md).
