# Pacing

The pace line says how much of a limit you can have used by now and still be on track.
Under the line, you have quota to spare. Over it, you will probably run out early.

Without a reset, the line goes from 0% at the start of the window to 100% at its end.

## Resets you hold

Claude and Codex sometimes give you a reset that you use yourself.
A reset you use late, or not at all, wastes quota.
So OpenUsage plans a time to use each one, called the **target**, and the pace line climbs faster to reach it.

| Reset | What it clears | The line after the target |
| --- | --- | --- |
| Claude weekly | Weekly and Fable | Starts again at 0% and reaches 100% when the window ends |
| Claude Fable | Fable, and the weekly usage that came from Fable | Fable starts again at 0%. Weekly drops by 50 points. Both reach 100% when the window ends |
| Codex credit | Session and Weekly | A new 7-day window starts at 0% |

The 5-hour session limits always keep the plain line.
A reset shown without a type plans nothing, because OpenUsage doesn't know what it clears.

## When the target is

- At least 30 minutes before the reset expires.
- Between 08:00 and 22:00 on your Mac's clock, so you are awake to use it.
- For Claude, early enough to leave time to use the quota you get back.
- For Codex, at least 30 minutes before the window ends. A later reset gains nothing, so OpenUsage doesn't plan it.

Each window plans at most one reset. A window where you already used a Claude reset plans no other.

## What changes the line

- **You get a reset, one goes away, or its expiry changes:** the line bends from where it is now. Its past doesn't change.
- **You use a reset:** the line starts again as soon as the limits show it, which can take a few minutes.
  The projection then counts only what you used since.
- **The target passes and you didn't use the reset:** the line stays level until the reset expires or the
  window ends. Then it goes back to the plain line.
- **A new window starts:** the line starts at 0%, and the resets you still hold are planned again.
- **Codex has no window yet:** a new Codex window starts with your first message. Until then nothing is planned.

OpenUsage never uses a reset for you. The target is a plan, not a deadline.

## Projection

The projection says where your usage ends up if you keep the rate of the last 24 hours.
It ends at the target of the planned reset, or at the window's reset when nothing is planned or the target has passed.
What stays below 100% there is quota you leave unused.
If you reach 100% first, the projection ends there and says when.

- Only readings since the last reset count: readings of this window, and since your usage last fell.
  In a window younger than a day, the rate covers the time since its first reading.
- With less than 6 hours of readings, OpenUsage shows no projection, because a few readings give a wild rate.

The projection on the dashboard row (`~35% left at reset`) is a different one.

## Where you see it

- [Dashboard](dashboard.md): the bar's color, its tick, the projection `at target`, and the graph behind the pace text.
  The graph draws the [projection](#projection) as a dotted line.
- [Notifications](settings.md): the pace alerts follow the dashboard row's projection. The **Use Your Reset** alert tells you when to use a planned reset.
- [Local HTTP API](local-http-api.md): `pace` and `pace.projected` on each limit, and the whole line in `/v1/history`.
