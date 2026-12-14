# Morning Dashboard

A full-screen macOS dashboard to wake up to: clock, weather, today's calendar, your reminders, news headlines, and an AI briefing of the morning's news. Tap a headline for an AI outline of the article and a QR code to read it on your phone.

About 1,000 lines of SwiftUI, no dependencies, no accounts. Weather comes from [Open-Meteo](https://open-meteo.com) (no key), news from any RSS feeds you choose, calendar and reminders from your Mac. The Gemini key is optional.

## Requirements

- macOS 14 or later
- Xcode 15 or later. The full Xcode, not just the Command Line Tools: `xcode-select -p` should print a path ending in `Xcode.app/Contents/Developer`.

## Install

```sh
git clone https://github.com/Adit-Shah1/morning-dashboard.git
cd morning-dashboard
./build.sh
open -a MorningDashboard
```

`build.sh` compiles the app, runs its self-test and installs it to `~/Applications`. macOS asks for Calendar access on first launch, and again after each rebuild (the app is ad-hoc signed).

Close it with Esc or the ✕ in the top right.

## Make it yours

All settings are in [`Sources/Config.swift`](Sources/Config.swift). Edit, then run `./build.sh` again.

| Setting | What it does |
|---|---|
| `latitude`, `longitude` | Weather location. Defaults to Melbourne. |
| `temperatureUnit` | `"celsius"` or `"fahrenheit"` |
| `headlineFeeds`, `techFeeds` | The two news columns. Any RSS or Atom feed. |
| `calendars` | Which calendars to show, by name, e.g. `["Home", "Work"]`. Empty shows all. If none match, the dashboard lists your calendar names. |
| `remindersShortcut` | Name of the shortcut below |
| `pageHost` | Address the QR codes point to (see [Reading on your phone](#reading-on-your-phone)) |

The layout is designed for a 2560×1080 ultrawide. On any other screen it scales down to fit, with bars above and below.

## Reminders

The dashboard gets reminders by running a shortcut, so you decide exactly which ones appear (a list, a tag, flagged, due today…). Create a shortcut named **Dashboard Reminders** in the Shortcuts app:

1. **Find Reminders**, filtered to what you want to see, with `Is Completed` switched **off**. Without that, completed reminders show up too.
2. **Repeat with Each** item in *Reminders*
3. **Format Date**: *Repeat Item › Due Date*, format **ISO 8601**, with *Include ISO 8601 Time* on
4. **Text**: `Repeat Item › Title` `||` `Formatted Date`
5. *(End Repeat)*
6. **Combine Text**: *Repeat Results*, separator **New Lines**
7. **Stop and Output**: *Combined Text*

Check it from Terminal:

```sh
shortcuts run "Dashboard Reminders" -o /tmp/r.txt && cat /tmp/r.txt
```

It should print one line per reminder, like `Pay rent||2026-09-30T09:00:00+10:00`. A reminder with no due date is just its title.

## AI briefing (optional)

Get a free Gemini key at https://aistudio.google.com/apikey and store it in your Keychain. The command prompts for the key, so it stays out of your shell history:

```sh
security add-generic-password -U -s morning-dashboard -a gemini -w
```

Without a key the briefing panel is hidden and headlines open with just the feed's summary. With one, the headline titles are sent to Gemini for the briefing, and an article's text is sent when you open it.

## Reading on your phone

Tapping a headline shows a QR code. It points at a small web server inside the app (port 8765), which serves only the news and article outlines and is reachable by anyone on your network while the dashboard is open.

You can also skip the QR code: open `http://YOUR-MAC.local:8765` on your phone for the briefing and every headline, and tap one for its outline. Add it to your home screen to keep it one tap away.

By default the QR code uses your Mac's `.local` name, so your phone needs to be on the same Wi-Fi. To read away from home, put both devices on [Tailscale](https://tailscale.com) and set `pageHost` to your Mac's Tailscale IP.

## Opening it automatically

```sh
open -a MorningDashboard                     # open, or bring to front
osascript -e 'quit app "MorningDashboard"'   # close
```

Run those from anything that can run a command: a Shortcuts automation, `cron`, or a smart home hub. For example, from Home Assistant over SSH (needs Remote Login on under System Settings › General › Sharing, and Home Assistant's public key in `~/.ssh/authorized_keys`):

```yaml
shell_command:
  dashboard_open: ssh -i /config/.ssh/id_ed25519 -o StrictHostKeyChecking=accept-new YOU@YOUR-MAC.local open -a MorningDashboard
  dashboard_close: ssh -i /config/.ssh/id_ed25519 -o StrictHostKeyChecking=accept-new YOU@YOUR-MAC.local pkill -x MorningDashboard
```

`open` only works once you're logged in, so add a delay if the same automation wakes the Mac.
