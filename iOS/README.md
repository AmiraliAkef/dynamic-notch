# Dynamic Notch for iPhone

A companion app that shows your Mac's agents as a **Live Activity** on the Lock Screen and in the Dynamic Island. While agents work it shows Claude's mark in orange and how many there are; the mark is white when everything is idle or done (black in the app's light mode), and dimmed when the Mac is out of range. A black hand on a brighter orange means one needs you.

The app lists the subagents each session is running, with their names and times. The Live Activity only says how many there are.

## How it talks to the Mac

Over **Bluetooth LE**, with no server, no push notifications and no paid developer account:

- Dynamic Notch on the Mac is a Bluetooth peripheral publishing one `AgentStatus` value (`Sources/NotchShared/AgentStatus.swift`, shared by both apps). It sends on every change and every 60s as a heartbeat; when only the running tool's name changes, at most every 10s.
- The iPhone app subscribes with the `bluetooth-central` background mode, so iOS wakes it for each update and it refreshes the Live Activity. If the Mac stops sending for 2.5 minutes, the activity greys out ("Mac out of range") without the app having to run.
- macOS doesn't let apps accept Bluetooth pairing, so each status is encrypted with AES-GCM instead. The key is made on the Mac and handed to the iPhone once through a QR code; anyone nearby can connect, but only the paired phone can read it.

## Install on your iPhone

1. On the Mac, turn on **iPhone indicator** in the Dynamic Notch menu (it's on by default) and allow Bluetooth if macOS asks.
2. `cd iOS && xcodegen` (only needed after editing `project.yml`; `brew install xcodegen`), then `open DynamicNotch.xcodeproj`.
3. Plug in your iPhone, select it as the run destination, and press **Run**. The first time, trust the developer profile on the phone: Settings › General › VPN & Device Management.
4. Open the app and allow Bluetooth. On the Mac, choose **Pair iPhone…** in the Dynamic Notch menu, point the iPhone's Camera at the QR code and tap the link. The Live Activity starts on its own.

## Caffeinated mode from the iPhone

The ☕ button on the Lock Screen banner and in the expanded Dynamic Island (and the toggle in the app) turns Caffeinated mode on the Mac on or off. The command is written to a second Bluetooth characteristic, sealed with the same pairing key and timestamped, so only your phone can send one and a recorded command can't be replayed. Caffeinated mode must be set up on the Mac once first (it needs your admin password).

## Answering Claude from the iPhone

**Permissions.** When Claude Code asks for permission (run a command, edit a file, fetch a page…), the Dynamic Island expands with a sound and shows what it wants to do, with **Deny** and **Allow**. On the Lock Screen the same card replaces the agent list, but it never shows the command, and a locked iPhone asks for Face ID or the passcode before it sends an answer. The app shows the full command and, when Claude Code offers one, **Always allow** (it adds the same rule as "Yes, and don't ask again" in the terminal).

**Questions.** When Claude asks a question, tap **Answer** to open it in the app, then pick one or more of the options or type your own answer. A set of questions comes one at a time on the same page. The Lock Screen and Dynamic Island only say that Claude has a question.

**Everything else**, such as approving a plan, has to be answered on the Mac. The iPhone still tells you about it.

The prompt in the terminal keeps working at the same time, so you can answer at whichever device is closer. A request waits for the phone for up to about 10 minutes.

### Alerts

The Live Activity alerts you while it's running. When it isn't (iOS ends it after about 8 hours, or you turned it off), the app sends a normal notification instead, also from the background. Allow notifications when the app asks for it after connecting to your Mac; if you didn't, the app shows a button to Settings. Notifications only name the project and the kind of request, and go away once it's answered. Permission notifications have Deny and Allow buttons, which also need Face ID or the passcode on a locked iPhone.

On the Mac this needs the updated Claude Code hooks: choose *Update Claude Code hooks to answer requests* in the Dynamic Notch menu.

## Limits

- **Range**: Bluetooth reaches about 10 m.
- **Starting**: iOS only lets an app start a Live Activity while it's open, and ends it after about 8 hours. Opening the app brings it back; until then you get notifications.
- **Free signing**: apps signed with a free Apple ID expire after 7 days. Press Run in Xcode again to renew.

## Testing in the Simulator

The Simulator has no Bluetooth. Run with the `-demoStatus` launch argument (Debug builds only) to fill the app and Live Activity with fake agents. It shows a permission request, or with one more argument:

- `-demoWorking`, `-demoIdle`: nothing waiting
- `-demoQuestion`, `-demoMulti`: a set of three questions, starting with one choice or with several
- `-demoNotice`: something to answer on the Mac
- `-demoUnread`: an agent is waiting, but its request couldn't be read

These combine with the others: `-demoSubagents` adds subagents, `-demoLongText` uses long texts, and `-demoLater` makes the request arrive 12 seconds after launch, to see the alerts with the app in the background.
