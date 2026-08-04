# SaBiSysWidget

A small floating panel for macOS showing live **CPU** and **RAM** usage, a rolling
CPU history graph, and the **apps using the most resources**. Near-transparent —
your desktop shows straight through it — resizable from any edge, and it minimises
to a slim bar when you want the screen space back. No Dock icon.

There is no blur and no solid background. The panel is a barely-there dark scrim
(4–32% depending on the level you pick) with white text carrying a soft dark halo,
which is what keeps it readable over a white document, a photo wallpaper or a dark
editor alike. Every piece of chrome — border, bar tracks, divider — is drawn as a
dark pass under a light one so it stays visible on any background.

```
Maximised                    Minimised
┌──────────────────────────┐ ┌──────────────────────────┐
│  SYSTEM               ▴  │ │  CPU 42%    RAM 71%   ▾  │
│  CPU                42%  │ └──────────────────────────┘
│  ▓▓▓▓▓▓▓░░░░░░░░░░░░░░   │  ↕ drag any edge to resize
│  RAM                71%  │
│  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░░░░░░   │
│  11.4 GB of 16 GB used   │
│  ╭─╮  ╭╮   ╭──╮          │
│ ──────────────────────── │
│  TOP PROCESSES      CPU  │
│  Google Chrome      38%  │
│  zoom.us            21%  │
│  com.docker.backend 14%  │
│  Slack               9%  │
│  WindowServer        3%  │
└──────────────────────────┘
   see-through; white haloed text
```

## Install it (auto-starts every time you log in)

```bash
./install.sh
```

That compiles the widget, packages it as `~/Applications/SaBiSysWidget.app`
(no Dock icon), installs a **LaunchAgent**, and starts it. It survives closing
Terminal, and launchd brings it back automatically on every boot/login — the
script prints `Starts automatically: YES` when that's wired up.

A GUI app can only start once you're logged in (nothing can draw on screen before
that), so "login" is as early as a widget can appear. That's what a LaunchAgent
gives you, and unlike a Login Item it also restarts the widget if it ever crashes.

Check it any time:

```bash
launchctl print "gui/$(id -u)/local.sabisyswidget" | head -5
```

Remove everything with `./uninstall.sh`.

## Or just run it once

You need the Xcode Command Line Tools (`xcode-select --install`). No Xcode
project, no dependencies.

```bash
./build.sh && ./SaBiSysWidget
```

This one dies when you close the Terminal window. `./build.sh --app` builds a
double-clickable `.app` in the current folder without installing the LaunchAgent.

## Using it

- **Drag the middle** of the panel to move it.
- **Drag any edge or corner to resize it** — the cursor changes to a resize arrow
  when you're within 6pt of an edge. The opposite edge stays pinned, so the panel
  grows in the direction you pull. Range is 224×251 up to 560×820, and it won't let
  you grow up under the menu bar. Taller means **more process rows** (up to 28) and
  a slightly taller graph; wider stretches the bars and gives long app names room.
- **Minimise / maximise** three ways: click the **chevron** in the top-right,
  **double-click** the middle of the panel, or use the right-click menu. Minimised
  it's a 38pt bar showing just `CPU 42%  RAM 71%`, colour-coded by load. It
  collapses and expands around its top edge, so the panel never wanders, and
  expanding is clamped to stay on screen. Your maximised height is remembered while
  it's collapsed; the bar itself is still width-resizable.
- Position, size, *and* whether it was minimised are all remembered between
  launches (in `~/Library/Application Support/SaBiSysWidget/state3`).
- **Right-click** the panel for:
  - *Keep Awake* — stops your Mac sleeping (see below). An amber **AWAKE** badge
    appears next to the header, and a dot in the minimised bar.
  - *Check Idle Apps Now* — run the idle scan immediately instead of waiting
  - *Reclaim* ▸ — appears only when something idle was found; lists each app with
    its memory and idle time, plus *Quit All Listed*
  - *Minimise* / *Maximise*
  - *Transparency* → **Barely There** (4%), **Almost Invisible** (10%, default),
    **Faint** (18%), **Dimmed** (32%). Your choice is remembered.
  - *Sort by CPU* / *Sort by Memory* — switches the process list (the column header
    changes to `CPU` or `MEM` to match)
  - *Always on Top* — toggle whether it floats above other windows
  - *Reset Size & Position* — back to the default size in the top-right corner
  - *Quit* — stays quit until your next login
- Bars and numbers turn **green** under 60%, **amber** 60–85%, **red** above 85%.

## Keep Awake (the Amphetamine-ish bit)

Right-click → **Keep Awake**. The menu shows what's actually holding, e.g.
`lid closed OK · off in 7:52`.

There are two layers, because they do different jobs:

| | How | Needs |
|---|---|---|
| Lid **open** | `IOPMAssertion` — the same thing `caffeinate` uses | nothing |
| Lid **closed** | the kernel's `SleepDisabled` flag via `pmset -a disablesleep 1` | one-time sudo grant |

The first layer is always used. macOS treats closing the lid as a *hardware*
trigger that ignores those assertions, so surviving a closed lid needs the second
layer — no external display, keyboard or power adapter required, which is exactly
[how Amphetamine gets around Apple's usual closed-display requirements](https://iffy.freshdesk.com/support/solutions/articles/48001077199-amphetamine-closed-display-mode).

### Enabling the closed-lid part

`./install.sh` offers it, or run `./install.sh --closed-lid`. It writes one narrow
rule to `/etc/sudoers.d/sabisyswidget`:

```
you ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
```

sudoers matches arguments **literally** — no wildcards, extra arguments rejected —
so this permits those two exact commands and nothing else. It can't be widened
into general root access; the worst a same-user attacker gets is "the Mac won't
sleep". Skip it and Keep Awake still works, lid-open only; the menu then shows a
*Set Up Closed-Lid Mode…* item that copies the command for you.

Undo any time: `sudo rm /etc/sudoers.d/sabisyswidget` (or `./uninstall.sh`).

### The guardrails

A Mac held awake with the lid shut gets hot and drains, so it always turns itself
off eventually:

- **8 hour timer**, with a live countdown in the menu
- **10% battery floor** — on battery only; ignored while plugged in
- **Low Power Mode** — turning it on switches Keep Awake off
- **Reverts on quit**, including `launchctl bootout`, logout and `kill` (SIGTERM
  is handled explicitly, since AppKit doesn't turn it into a normal quit)
- **Reverts at next launch** if a crash left the flag set — and only if *this*
  widget was the one that set it, so a `disablesleep` you set yourself is left alone
- Never auto-enables. Keep Awake always starts **off** after a login.

You get a notice when a guardrail trips, saying which one. To change the limits,
edit `Config.keepAwakeTimeout` and `Config.keepAwakeBatteryFloor`.

Check the state yourself any time:

```bash
pmset -g | grep SleepDisabled     # 1 = cannot sleep
pmset -g assertions | head -20    # who is holding what
```

## Idle app watcher

Every 5 minutes the widget looks for apps you've forgotten about: **over 500 MB
resident and idle for 5+ minutes**. When it finds some you get a brief notice
next to the widget, an amber line at the bottom of the panel
(`3 idle apps · up to 4.1G`), and a **Reclaim** submenu in the right-click menu
listing each one with its memory and how long it's been idle.

Don't want to wait for the timer? Right-click → **Check Idle Apps Now**. It takes
a fresh sample and reports immediately, ignoring the 6-hour announcement cooldown,
and tells you when there's nothing to report — including "only watching 4m so far
of the 5 min needed" if it hasn't been running long enough to know yet.

**Nothing is ever quit automatically.** Clicking an entry asks that app to quit
the same way Cmd-Q does, so anything with unsaved work prompts you first. *Quit
All Listed* asks for confirmation.

A few deliberate choices, since this is the part that could do damage:

- **Only real apps are listed.** Helper processes and daemons show up in the
  totals but are never offered, because stopping them means a hard signal — and
  SIGTERM-ing Safari's `WebContent` pids would kill every open tab while Safari
  stays running. There's no signal fallback at all: it's a polite quit or nothing.
- **Terminals, VMs and system processes are on a deny list** (`IdleWatcher.denyList`),
  so you can't close the window you're working in or pull the floor out from a VM.
- **Idle time is measured on `systemUptime`, not wall clock**, so closing the lid
  overnight doesn't wake up claiming everything idled for nine hours. The clock
  also restarts on wake, since a Mac that slept for a week hasn't been observed
  for a week either.
- **The automatic scan never interrupts you while minimised** — minimising is you
  asking for quiet. Sampling continues (every 15s instead of every 3s, so idle
  times stay honest) and the Reclaim menu stays current; only the popup is
  suppressed. A manual check always reports.
- **"Busy" is 4% CPU across an app's whole helper family**, not 1% — an idle
  Chrome with fifteen renderers still adds up to a couple of percent.
- Each app is announced **at most once every 6 hours**, so something hovering on
  the threshold can't nag you every 5 minutes.

Two honest caveats. The memory figure sums resident size per process, which
double-counts shared pages — hence "up to 4.1G" rather than a promise. And
idleness is measured by CPU, so something network- or disk-bound (a long download,
a sync) can look idle while doing exactly what you want.

Worth saying plainly: on macOS this is **housekeeping, not memory optimisation**.
Inactive and compressed memory is already available to whatever needs it, which is
why your RAM always reads high and that's healthy. The win here is noticing Docker
sitting on 2 GB since this morning, not "freeing" RAM.

Tune it in `Config`: `reclaimScanInterval`, `reclaimMemoryFloor`, `reclaimIdleAfter`,
`reclaimBusyCPU`, `reclaimRenotifyAfter`.

## Memory log

Whenever the widget is running it appends a row every 30 seconds to:

```
~/Library/Logs/SaBiSysWidget/memory-log.tsv
```

No Terminal, no separate process — if the widget is up, the log is being written.
Columns are `time, cpu%, mem%, used, swap, pressure, strays, top5, note`, and the
`note` column is filled on notable events: a runaway app crossing the ceiling, the
pressure watchdog firing, stray browsers killed, the widget starting or quitting.

Right-click → **Memory Log** to toggle *Recording* or *Show in Finder*. It rotates
at 5 MB, keeping one previous generation as `memory-log.previous.tsv`.

That's what makes a spike diagnosable after the fact — open it in Numbers, or:

```bash
# every row where memory was over 85%
awk -F'\t' '$3 > 85' ~/Library/Logs/SaBiSysWidget/memory-log.tsv

# just the notable events
awk -F'\t' '$9 != "" && $9 != "note"' ~/Library/Logs/SaBiSysWidget/memory-log.tsv
```

`memory-report.sh` is still there for a deeper one-off look (it breaks VS Code into
extension host / tsserver / renderers, which the widget's log doesn't).

## What the numbers mean

- **CPU** (top bar) — total load across all cores, from the delta in kernel tick
  counters each second (`host_statistics` / `HOST_CPU_LOAD_INFO`). Same basis as
  Activity Monitor's CPU graph.
- **RAM** — "Memory Used" the way Activity Monitor defines it: app memory
  (internal − purgeable) + wired + compressed, via `host_statistics64` /
  `HOST_VM_INFO64`. It will not match "free memory" — macOS deliberately uses
  spare RAM for cache, so a high-ish number is normal and healthy.
- **Top processes** — sampled from `ps` every 3 seconds. Percentages are
  *per core*, exactly like Activity Monitor's CPU column, so a busy app on an
  8-core Mac can legitimately read 300%. Helper processes are folded into their
  parent app, so Chrome's dozens of renderers show as one line rather than
  filling every row. While minimised it samples every 15 seconds instead of every
  3, so the bar is close to free but the idle watcher keeps a continuous picture.

Reading other processes' stats needs no special permission this way — `ps` is
doing the privileged part. Nothing runs as root and nothing is sent anywhere.

## Tweaks

Everything adjustable lives in the `Config` enum at the top of the Swift file:

```swift
static let size = NSSize(width: 240, height: 308)      // default maximised size
static let collapsedHeight: CGFloat = 38              // minimised height
static let minSize = NSSize(width: 224, height: 251)  // resize limits
static let maxSize = NSSize(width: 560, height: 820)
static let refreshInterval: TimeInterval = 1.0        // seconds between samples
static let processRefreshEvery = 3                    // sample `ps` every N ticks
static let maxProcessRows = 28                        // ranked; only as many as fit are drawn
static let historyLength = 48                         // sparkline width in samples
static let cornerRadius: CGFloat = 14
static let resizeMargin: CGFloat = 6                  // edge grab zone

// the transparency menu — add or change levels here
static let opacityLevels: [(name: String, scrim: CGFloat)] = [
    ("Barely There", 0.04),
    ("Almost Invisible", 0.10),
    ("Faint", 0.18),
    ("Dimmed", 0.32)
]
```

Want it fully invisible behind the text? Change a level's scrim to `0.0`. Want it
opaque? `0.85` or so.

All colours live in the `Theme` enum — the white text alphas, the `…Under` dark
companion colours, the halo strength, and the green/amber/red thresholds in
`Theme.level`. Font sizes are inline in the `draw…` methods; row spacing is
`Layout.rowHeight`.

Implementation notes, in case you tweak the look: there is no `NSVisualEffectView`
— `WidgetView` is the window's content view and paints its own rounded scrim, so
the corners are a drawn antialiased path rather than a layer clip (which is what
was making the edge look ragged). Text uses `draw(at:)` rather than `draw(in:)`
wherever possible so the halo isn't sliced off by a bounding rect.

After any change, re-run `./install.sh` (it rebuilds, replaces the app and
restarts it) or `./build.sh` if you're running it by hand.

## Troubleshooting

```bash
# is it running?
pgrep -x SaBiSysWidget

# what did it say?
cat ~/Library/Logs/local.sabisyswidget.log

# restart it
launchctl kickstart -k "gui/$(id -u)/local.sabisyswidget"
```
