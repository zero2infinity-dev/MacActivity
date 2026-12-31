# MacActivity

A small, private, ActivityWatch-style time tracker for macOS. It lives in the menu bar,
records which app (and window title) you're using, skips time when you're away, and shows
where your day went in a dashboard. Everything stays on your Mac in a single SQLite file.

![The dashboard's week view: active time, a timeline of each day, activity by day and time per category](docs/dashboard-week.png)

<details>
<summary>The day view, with websites, apps and window titles</summary>

![The dashboard's day view: a timeline, activity by hour, categories, websites, apps and window titles](docs/dashboard-day.png)

</details>

*Shown with sample data.*

## Features

- **Automatic tracking** of the frontmost app and focused window title (5 s heartbeats, plus instant updates on app switches).
- **Website tracking**: which site a browser window shows (just the site, such as example.com, never the full address). Works in Safari, Chrome and other Chromium browsers, using the same Accessibility access as window titles. Can be turned off.
- **Away detection**: no keyboard/mouse input for *N* minutes (default 3), screen locked, display asleep or Mac asleep → not counted. Idle time is trimmed back to your last input. A video playing in the app in front, or a call, counts as active (can be turned off).
- **Menu bar**: today's active time, current app, top apps, pause/resume.
- **Dashboard** (day, week, month or year; the year view shows a daily heatmap): active time, active span / daily average, timeline (hover for details), activity by hour/day stacked by app, daily average and share per app (week/month/year), app list with share of time, window titles per app.
- **Categories**: apps are sorted into Development, Browsing, Productivity and so on, and the charts can be coloured by category or by app. Click a category to see just its apps and titles. Right-click an app or website to change its category. Rename, recolour, add or delete categories in Settings → Categories, where rules for websites and window titles can also split up an app (e.g. github.com counts as Development).
- **Getting around**: click a heatmap day or a bar to open it, click the date to pick another, or step with ← and →.
- **Search** (⌘F) by app, window title or website: the whole dashboard narrows down to the time that matches every word. Search a year to see on which days you worked on something.
- **Comparison** with the previous day, week, month or year. While a period is in progress, it's compared with the same point in the previous one. Shown once the whole previous period has been tracked.
- **Exclusions**: leave apps out entirely or just their window titles. Private browser windows are recorded normally unless you choose otherwise in Settings (recognised in Safari, Chrome, Edge, Brave and Firefox, in English, with Accessibility access).
- **CSV export** of the selected period (or just what a search found), including categories and websites.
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

Window titles and websites need **Accessibility** access (System Settings → Privacy & Security → Accessibility).
Settings has a *Grant Access…* button, or run `open -a MacActivity --args --request-accessibility`.

macOS ties that permission to the app's code signature. If a code-signing certificate named
**MacActivity Local Signing** is in your keychain, `build.sh` signs with it, so the permission survives
rebuilds. Without it the app is signed ad hoc and you must re-grant after every rebuild. To create one:

```bash
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes -keyout key.pem -out cert.pem \
  -subj "/CN=MacActivity Local Signing" -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning"
openssl pkcs12 -export -legacy -inkey key.pem -in cert.pem -name "MacActivity Local Signing" -out id.p12 -passout pass:tmp
security import id.p12 -k ~/Library/Keychains/login.keychain-db -P tmp -T /usr/bin/codesign
rm key.pem cert.pem id.p12
```

The first build asks for keychain access. Choose *Always Allow*.

## Data

`~/Library/Application Support/MacActivity/activity.sqlite`. Each distinct app, window title and website is
stored once, in `windows`; `log` says which was in front when. The `events` view combines them
(`start`, `end` as Unix seconds, `app`, `bundle_id`, `title`, `site`). Databases from older versions are converted
at the first launch; older versions can't record to a converted one. Query it with `sqlite3` if you like:

```bash
sqlite3 ~/Library/Application\ Support/MacActivity/activity.sqlite \
  "SELECT app, ROUND(SUM(end-start)/3600.0, 2) AS hours FROM events
   WHERE start > strftime('%s','now','start of day') GROUP BY app ORDER BY hours DESC"
```

## License

[MIT](LICENSE)
