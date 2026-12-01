# MacActivity

A small, private, ActivityWatch-style time tracker for macOS. It lives in the menu bar,
records which app (and window title) you're using, skips time when you're away, and shows
where your day went in a dashboard. Everything stays on your Mac in a single SQLite file.

## Features

- **Automatic tracking** of the frontmost app and focused window title (5 s heartbeats, plus instant updates on app switches).
- **Away detection**: no keyboard/mouse input for *N* minutes (default 3), screen locked, display asleep or Mac asleep → not counted. Idle time is trimmed back to your last input.
- **Menu bar**: today's active time, current app, top apps, pause/resume.
- **Dashboard** (day or week): active time, active span / daily average, timeline (hover for details), activity by hour/day stacked by app, app list with share of time, window titles per app.
- **CSV export** of the selected day/week.
- **Settings**: window titles on/off, away threshold, menu bar time, launch at login, delete all data.

## Build & install

Needs macOS 15+ and the Swift toolchain (Xcode or just the Command Line Tools).

```bash
./build.sh            # builds build/MacActivity.app
./build.sh install    # also copies it to /Applications and launches it
```

Launch at login can be toggled in Settings, or from a shell:

```bash
open -a MacActivity --args --enable-launch-at-login   # or --disable-launch-at-login
```

Open the dashboard from the menu bar icon, or by launching the app again from Spotlight/Finder.

## Permissions

Window titles need **Accessibility** access (System Settings → Privacy & Security → Accessibility).
Settings has a *Grant Access…* button. The app is ad-hoc signed, so after rebuilding you may need to
remove and re-add it in that list. Without the permission, app-level tracking still works.

## Data

`~/Library/Application Support/MacActivity/activity.sqlite` — one `events` table
(`start`, `end` as Unix seconds, `app`, `bundle_id`, `title`). Query it with `sqlite3` if you like:

```bash
sqlite3 ~/Library/Application\ Support/MacActivity/activity.sqlite \
  "SELECT app, ROUND(SUM(end-start)/3600.0, 2) AS hours FROM events
   WHERE start > strftime('%s','now','start of day') GROUP BY app ORDER BY hours DESC"
```
