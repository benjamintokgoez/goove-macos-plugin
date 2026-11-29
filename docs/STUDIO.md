# Studio, remembered looks and moving light

## Open it

Menu bar → **Open Studio**. To try it with pretend lamps (temporary config, nothing sent to real lamps):

```bash
LUMEN_DEMO=1 swift run Lumen
```

## The window

| Left: pick a starting point | Middle: see it | Right: tune it |
|---|---|---|
| Bring back my last look · For the moment · Moving · Your scenes | Room preview (click a lamp to edit only that one) · brightness and power · **Remember my look** · **What decides your light** | White · Colour · Motion, plus a note on the look you started from |

* What you see is what you edit. With **Live on lamps** on, the editor follows the lamps (also when an automation takes
  over) and every edit is sent. Switch it off to experiment on screen only, then **Send to lamps** or **Discard**.
* **Save as scene…** adds the look to your scenes. In the same step it can become the scene for an automation, for
  example "On a call". Each automation's scene can also be changed in the *What decides your light* list.
* Right-click one of your scenes to rename it, replace it with the editor's look, or delete it (not while an automation
  or the start-up setting uses it).

## What decides the light (top wins)

1. **Something you just changed** (a look, a slider, a timer), until an automation starts or ends, or a timer runs out.
2. **Automations**, by priority (call, Mac asleep, away, Focus, wake-up boost …).
3. **Your remembered look.**
4. The start-up look (SPEC.md §3.1.1).
5. The daylight curve.

*Pause* suspends automations. Your own choices made during a pause still apply.

## Remember my look

| Setting | Meaning |
|---|---|
| Off | A manual look lasts until an automation takes over (the old behaviour) |
| **Today** (default) | It comes back after calls, breaks, sleep and restarts, until the next day starts (`dayStartHour`) |
| Always | Same, until you change it or choose *Back to automatic* |

* While a **camera, microphone, Focus or app** automation applies, a change is only for that moment; the remembered
  look stays. **Keep this as my look** overrides that.
* Clock automations (wake-up boost) and lock / idle / sleep do not make a choice temporary.
* Not remembered: timers, *Try on lamps* in Settings, and the lamps switching off when Lumen quits.
* *Back to automatic* forgets the remembered look. *Bring back my last look* restores the last hand-made one.
* After a restart a remembered look takes the place of the start-up look, **also if that look was "off"**.
* Stored in `~/Library/Application Support/Lumen/looks.json`; the setting is `keepLook` in `config.json`.

## Moving looks

A moving look is an ordinary scene with a `motion` block, so automations and the menu can use it. The scene's entries give
power and master brightness. Brightness and power keep it moving; picking a plain white or colour makes it still.
Once a sunrise or wind down has finished it counts as a still light where it ended, so the controls work on that.

| Style | What it does | Allowed period |
|---|---|---|
| Drift | glides through up to 5 colours | at least 4 s per colour (8–600 s a cycle) |
| Breathe | brightness rises 40 % and falls 60 % of the cycle | 3–10 breaths a minute |
| Wave | a soft swell, offset between lamps | 5–60 s |
| Fireside | slow irregular glow, dip capped at 40 % | 4–16 s (fastest component ≤ 0.65 Hz) |
| Sunrise | once, from 1 % to the master brightness | 1–60 min (default 30) |
| Wind down | once, down to 1 %, then off (optional) | 1–60 min (default 30) |

Periods are clamped in code, so a hand-edited file cannot make them faster. The Conductor sends about four frames a
second at most. Transports without fades (a future Cloud driver) show the still look. On real lamps only *Aurora* has
been tried (see below).

## Flash safety

Flashing or colour changes at 3–60 Hz can trigger seizures in people with photosensitive epilepsy (see the report).
`FlashGuard` sits where the Conductor sends frames, so it covers motions, fades, slider dragging, blinks and rules
changing quickly. It limits *reversals*, a change of at least 10 % and then back, measured twice: in brightness
(relative luminance) and in colour (the red/green/blue mix, which catches swaps at equal brightness). For each:

* one lamp turns round at most once every 0.5 s (1 s with saturated red);
* all lamps together at most twice a second (lamps changed in the same send pass, within 0.15 s, count once).

Each command is judged when it is really sent and timed when it arrives, so a slow lamp can't squeeze changes
together. A held frame is sent a little later. One-way fades are not slowed, and the shipped moving looks never hit
the limit. A random stress test (`testNothingRandomEverGetsNearThreeFlashesASecond`: edits, scenes, blinks, calls,
pauses and slow commands) saw at most one flash a second per lamp and two for both lamps' brightness added up; three
a second is the limit to stay under. With the guard switched off, that test fails.

**It does not cover:** effects the lamps run by themselves (Govee app scenes and music modes), flicker from the lamps'
LED dimming (not measured), or how a real lamp renders quickly arriving commands. It judges what is sent, not light
that was measured. Switching **off** is never delayed. It is a software safeguard, not a medical guarantee.

## How the research maps onto Lumen

Source: `reports/Lighting effects on states of mind.md`. Brightness percentages are **not** lux; the lamps have not been
measured, so no preset is a validated dose.

| Topic | What the research supports | Lumen before | Now | Still open |
|---|---|---|---|---|
| Evenings | Best-supported area: dim first, warm second | Standard curve: 60 % at 20:00, 35 % at 21:30 | *Dim evenings* curve preset (Settings → Daylight, opt-in; your curve is unchanged), *Evening* and *Wind down* looks | A bedtime setting with an evening cap; measuring lux |
| Waking | A ramp of about 30 min made waking feel easier (moderate to weak) | 90 s fade to 100 % | *Sunrise* look, started by hand | An automatic sunrise before you wake needs the Mac awake at that time |
| Concentration | Slightly less sleepiness; no accuracy gain; no best kelvin | *Focus – Work* 5000 K 70 % | *Focus* look with that caveat | – |
| Relaxing | Warm dim light looks cosy; calming is weak to moderate | *Relax* 2700 K 40 % | *Relax* and *Chill* looks | – |
| Reading, screens | Light where you need it, no glare; ~500 lux on the page is a workplace figure | – | *Reading* and *Screen work* looks with placement tips | – |
| Video calls | Avoid backlight; front light (little evidence) | Call scene: both lamps 5000 K 90 % | *Video call* look with one lamp stronger than the other | Decide whether your call scene should use it |
| Gaming, film | Taste; no performance evidence; dim neutral surround for true picture colour | – | Labelled *taste* / *guideline* | Screen-synced light is not built |
| Movement | Draws the eye; faster felt tenser (one small study); calm not shown | Fades only | Slow moving looks with a note | – |
| Safety | Limit flashing and colour swaps | No limit | `FlashGuard` | Measure the lamps' flicker |
| Claims | No focus, stress, sleep or eye-health promises | – | Notes in the Studio say how strong the evidence is | – |

Two existing issues found while checking:

* With a location set, the **standard** curve can brighten again in the evening in summer: the `sunset−60` key lands
  after the 20:00 key. For 52.5° N on 21 June it gives 60 % at 20:00 and 84 % at 20:30 (checked with `lumenctl eval`).
  A config without a location is not affected. The *Dim evenings* curve uses clock times in the evening.
* `lumenctl curve` ignores `--date` and always prints today.

## Checking the interface without lamps

Debug builds only. Plays a script against pretend lamps, writes screenshots and prints lamp states:

```bash
swift build && LUMEN_SNAPSHOT=/tmp/studio-shots "$(swift build --show-bin-path)/Lumen"
```

## Tried on real lamps

2026-11-29, two `H16B0` over Wi-Fi. The owner was asked to check four things and answered "All worked" (reported by
the owner, not observed or measured by the author):

1. *Relax* from the Studio: both lamps follow.
2. *Aurora*: whether the movement looks smooth or visibly steps.
3. Camera on (Photo Booth) shows the call light; camera off brings *Aurora* back.
4. Quit and reopen: *Aurora* comes back.

## Not verified

* On real lamps: the other moving styles, speeds other than *Aurora*'s default, and long runs.
* How the lamps render quickly arriving commands when the flash limit is at work, and their LED flicker.
* Apart from the four checks above, the interface was checked with the scripted run and its screenshots. The
  right-click menu, renaming and saving through the sheet are not known to have been used.
* That opening the Studio leaves an "app in front" automation in place (Lumen skips itself) has not been tried with a
  real front-app rule.
* The tests have not been rerun on Linux since this change.
* Bluetooth is unchanged (GOVEE.md §6 still applies).
