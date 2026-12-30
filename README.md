# Dynamic Notch

[![Dynamic Notch: a Dynamic Island for your MacBook, that comes with you](docs/media/dynamic-notch-on-the-go.gif)](docs/media/dynamic-notch-on-the-go.mp4)

▶ **[Watch it in full quality](docs/media/dynamic-notch-on-the-go.mp4)** (1 min): the notch, the iPhone Live Activity, and approving Claude Code from your pocket.

A Dynamic Island for the MacBook notch. It lives around the camera notch and shows live activities:

- **Now Playing**: album art and equalizer bars driven by the audio that's actually playing (a Core Audio tap plus an FFT). Hover to get controls and a seek bar. Works with Music, Spotify, browsers and anything else that reports to macOS Now Playing.
- **Claude Code**: shows when Claude is working, needs your permission or input, or has finished, for each session. When it needs permission, answer with **Allow** or **Deny** right under the notch, or click to jump to the terminal it's running in. When Claude asks a question, **Open** takes you to it. Sessions also show how many subagents they're running, and count as working until the last one is done. Claude's mark is orange while it works and white otherwise.
- **Terminal**: each open zsh session is listed with how long it's been open, what it's running, and a button to quit it (which also closes its Terminal or iTerm2 tab). Commands that run longer than 10s also show in the notch while they run, then show a ✓ or ✗ banner when they finish.
- **Timers**: built-in timers and a stopwatch, plus timers running in **Clock.app**.
- **Two at once**: like the iPhone, a second activity gets its own glass bubble (black before macOS 26, or with Reduce Transparency) to the right of the notch while the main one stays on the left wing. Click either side to open it.
- **System**: charger plugged in or unplugged, low battery, Bluetooth devices (AirPods…) connecting. The battery looks like the menu bar's: the percentage beside an outlined battery, with a bolt while plugged in.
- **Device cards**: when AirPods, headphones, a keyboard or a mouse connects, the notch grows into a card with a picture of that exact model and its battery levels (left, right and case for AirPods). Apple and Beats devices use the product pictures from macOS's Bluetooth settings, in your device's colour; other brands use pictures from `Resources/DeviceImages` or `~/Library/Application Support/DynamicNotch/DeviceImages` (see [Resources/DeviceImages/README.md](Resources/DeviceImages/README.md)). Plugging in the charger shows the same kind of card with your Mac and the time until it's full.
- **Caffeinated mode**: the ☕ button in the expanded notch (or the menu) keeps the Mac awake **with the lid closed**, so agents keep working in your bag. It turns itself off when the battery drops below 20% (configurable), when the Mac gets hot, after a set time, or when your agents finish, and it's always undone when the app quits. The menu bar icon becomes a cup while it's on (or a notch with a dot while Claude is waiting for you, which wins over the cup).
- **iPhone indicator**: a companion iPhone app shows a Live Activity on the Lock Screen and in the Dynamic Island, with Claude's mark and the number of agents while they work, and a black hand on orange when one needs you. The Mac sends status over Bluetooth LE, encrypted with a key you pair once by QR code, so there's no server and no paid developer account. The Live Activity also shows the Mac's battery and has a ☕ button to turn Caffeinated mode on or off from your Lock Screen or Dynamic Island. See [iOS/README.md](iOS/README.md).
- **Answer Claude Code permission requests on the iPhone**: when Claude asks to run a command or edit a file, the Dynamic Island lights up with what it wants to do and **Allow** / **Deny** buttons (also on the Lock Screen, which never shows the command, and in the app with *Always allow*). The terminal prompt stays usable too, and whichever you answer first wins.
- **Answer Claude's questions on the iPhone**: when Claude asks you to choose, the questions go to the phone one at a time, to pick from the options or type your own answer. Things only the terminal can answer, like reviewing a plan, show up on the phone as a notice.

## Build & install

```sh
./build.sh            # builds build/DynamicNotch.app
./build.sh --install  # copies it to /Applications and launches it
```

Requires Xcode 16+ (Swift 6) on macOS 14+. Run `scripts/make-signing-cert.sh` once first: it creates a local signing certificate so macOS remembers permissions across rebuilds (ad-hoc builds lose them every time). Then, from the menu bar icon:

- **Install Claude Code hooks** adds a hook to each event in `~/.claude/settings.json` (a backup is saved next to it).
- **Install shell integration (zsh)** adds one `source` line to `~/.zshrc`.
- **Install `notch` command** symlinks the CLI into `/usr/local/bin` or `~/.local/bin`.
- **Live equalizer** needs the System Audio Recording permission (macOS asks the first time). The audio is analyzed in memory and never recorded. Turn it off in the menu with *Sync equalizer to audio*.
- **Caffeinated mode** needs a one-time *Set up Caffeinated mode…*: macOS asks for your admin password once to install `/etc/sudoers.d/dynamicnotch`, which allows only `pmset -a disablesleep 0|1` without a password (it's checked with `visudo` first). Remove it from the menu at any time. If you ever need to undo it by hand: `sudo pmset -a disablesleep 0`.
- **Permission requests** in the notch and on the iPhone need the `PermissionRequest` hook: if you installed the hooks before, choose *Update Claude Code hooks* (also **Update hooks** in the notch's Claude tab). Both show up whenever an event is missing, such as `SubagentStart` and `SubagentStop`, which count subagents. Turn either off with *Answer Claude Code requests in the notch* and *Answer permission requests on iPhone*.
- **iPhone indicator** needs the companion app (build it from `iOS/`, see [iOS/README.md](iOS/README.md)), then *Pair iPhone…*: scan the QR code with the iPhone's Camera to share the encryption key. Allow Bluetooth when macOS asks.
- **Clock app timers** need Full Disk Access (System Settings › Privacy & Security › Full Disk Access › Dynamic Notch). Without it, macOS blocks reading Clock's data.

## CLI

```sh
notch timer 25m Focus      # also 90s, 1h30m, 5:00
notch timer pause|resume|cancel
notch stopwatch start|stop|reset
notch notify "Deploy finished" "api-server" --icon checkmark.circle.fill
notch showcase             # every feature at once, for about a minute (also in Try it)
```

## How it works

| Piece | Where |
|---|---|
| Transparent panel above the menu bar, sized from `NSScreen.auxiliaryTopLeftArea`/`safeAreaInsets` | `Window/` |
| Activity priorities, banners, idle → compact → banner → expanded | `Core/NotchModel.swift` |
| Unix socket (`~/Library/Application Support/DynamicNotch/notch.sock`, JSON lines) | `Core/SocketServer.swift` |
| Now Playing. MediaRemote only answers Apple-signed processes since macOS 15.4, so `Helper/MediaRemoteHelper.m` is loaded into `/usr/bin/perl` | `Activities/NowPlaying.swift` |
| Live equalizer. Taps the Now Playing app's audio processes (falls back to all system audio), FFTs it into 6 log-spaced bands with adaptive gain, and delays the result by the output latency so the bars match what you hear | `Activities/AudioVisualizer.swift` |
| Clock.app timers, read from mobiletimerd's Core Data store (`ZMTCDTIMER`; state 2 = paused, 3 = running; end date archived as `MTTimerDate`) | `Activities/ClockAppTimers.swift` |
| Caffeinated mode: `pmset disablesleep` via a narrow sudoers rule, plus battery/thermal/time/agent safety checks and crash recovery on next launch | `Activities/Caffeinate.swift` |
| iPhone indicator: a CoreBluetooth peripheral publishing a compact `AgentStatus` (each value sealed with AES-GCM; the key is paired once by QR code), with a 60s heartbeat so the phone can tell when the Mac is gone. The phone sends sealed, timestamped Caffeinated commands back on a second characteristic (replays are rejected) | `Phone/StatusBeacon.swift`, `NotchShared/AgentStatus.swift`, `iOS/` |
| Permission requests: the `PermissionRequest` hook (`notch claude-hook`) sends a summary to the app and keeps its socket open until the notch or the phone answers (up to ~10 min). Claude Code shows its own prompt meanwhile; if you answer there, the session's next hook events release the waiting hook. The phone sees the request id in the status, long-reads the details from a third characteristic, and answers with a sealed command | `Activities/ClaudePermissions.swift`, `notch/main.swift` |
| Claude's questions: the same hook sends the questions of `AskUserQuestion`, and once all are answered returns the tool's input with the `answers` added. Without a connected phone, or when you dismiss one or choose Open, the hook ends and the terminal asks | `Activities/ClaudePermissions.swift`, `notch/main.swift` |
| Subagents: `SubagentStart`/`SubagentStop`, the `Agent` tool's calls and results (for the names) and the background tasks listed when a turn ends. One that's silent for 10 minutes is dropped, since no hook fires when it's killed | `Activities/ClaudeCode.swift` |
| App icon: `Resources/AppIcon.icon` (Icon Composer format, with default, dark and tinted appearances) for macOS 26+, plus a classic `.icns` from `DynamicNotchIcons/AppIcon.appiconset` for older systems. Edit the two layers and the `Drop-*.png` pictures in `DynamicNotchIcons/`, then run `scripts/make-app-icon.sh` | `build.sh` |
| zsh hook using `zsh/net/socket`, so it adds no extra process per command | `hooks/notch.zsh` |

The Now Playing and Clock integrations use undocumented system internals, so a future macOS update may break them. Each one fails on its own without affecting the rest of the app.

## Design

Black is hardware, glass is a control, and colour means something: orange is "Claude needs you" or a ringing timer, red is a problem, green is charging, and Claude's mark has its own softer orange while it works. Everything else is white. The values are in `UI/NotchTheme.swift` (Mac) and `iOS/Shared/PhoneTheme.swift` (iPhone). The app follows Reduce Motion, Reduce Transparency and Increase Contrast.

## License

MIT, see [LICENSE](LICENSE).
