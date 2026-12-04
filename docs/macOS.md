# macOS mechanisms

What KoffeeLid asks of macOS, through which interface, and how each one behaves on a MacBook with Apple
silicon (developed on Mac16,8, macOS 27). The traps these mechanisms hide are in `docs/pitfalls.md`.

Tools that show the state of each mechanism: `ioreg -r -d1 -c IOPMrootDomain`, `pmset -g`, `pmset -g assertions`,
`pmset -g log`, the unified log (`/usr/bin/log show`, kernel lines start with `PMRD:`), and the app's
`diagnostics.log`.

## Private and undocumented interfaces in use

| Interface | Used by | For | If it disappears |
|---|---|---|---|
| `IOPMrootDomain` user client, external method 12 (`kPMSetClamshellSleepState`, xnu `IOPMLibDefs.h`) | `PowerManager.setLidSleepDisabled` | Disabling lid-close sleep | `arm` fails with `.flagSetFailed`; nothing else keeps a closed Mac awake |
| `IOPMSleepSystem(IOPMFindPowerManagement(MACH_PORT_NULL))` | `PowerManager.sleepNow` | Sleeping a closed Mac whose arm ended (`ClosedLidRelease`) | `/usr/bin/pmset sleepnow`; if both fail the Mac stays awake behind the lid, locked and dark |
| `DisplayServices.framework`: `DisplayServicesGetBrightness`, `DisplayServicesSetBrightness` (`dlopen`/`dlsym`) | `InternalDisplayBrightnessController` | Darkening the built-in panel behind a closed lid. `Set` returns 0 even for a display that is not online (the built-in panel behind a lid closed on an external display): only a `Get` on the online panel proves a level took | Falls back to `/usr/bin/pmset displaysleepnow` |
| `login.framework`: `SACLockScreenImmediate` (`dlopen`/`dlsym`) | `LidReopenLockController` | Locking the screen when the lid reopens | Five retries, then a notification asking the user to lock by hand |
| Distributed notifications `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked`, and `CGSSessionScreenIsLocked` in `CGSessionCopyCurrentDictionary` | `ScreenLockObserver`, `LidReopenLockController.isScreenLocked` | Knowing when the user logs back in | A one-close arm falls back to ending when the lid opens |
| Lid-angle HID sensor (vendor `0x05AC`, product `0x8104`, usage page `0x20`, usage `0x8A`), feature report 1 | `LidAngleSensor` | The lid gesture and the lid effect | Both are unavailable; every other arming path works |
| `~/Library/Group Containers/group.com.apple.usernoted/Library/Preferences/group.com.apple.usernoted.plist` | `KoffeeLidController.resetNotificationGrant` | The Settings reset puts the notification grant back to "not determined" | The reset reports nothing for notifications |
| The built-in keyboard's HID device (`Built-In`, usage page 1, usage 6) and its Fn key element on Apple's vendor top-case page `0xFF`, usage 3 | `BuiltInFnKeyReader` | Telling the built-in keyboard's Fn key from an external keyboard's | Any keyboard's Fn key arms the lid gesture |
| Claude Code's hook payloads and `<config>/sessions/<pid>.json` registry records | `ActivityTrim`, `ClaudeRegistryRecord` | Auto-arm on activity | See § Claude Code below |
| Copilot CLI's camelCase hook payloads and `~/.copilot/session-state/<id>/` folders; OpenCode 2's plugin API and event names | `ActivityTrim`, `CopilotSessionState` | Auto-arm on activity | See § Copilot and § OpenCode below |

The app is not sandboxed (`com.apple.security.app-sandbox` = false): an IOKit user client, private
frameworks, `sudo` and `pmset` are incompatible with the sandbox. Hardened Runtime is on.

## Kernel lid-sleep flag

- One scalar input: `1` disables lid-close sleep, `0` restores it. The flag belongs to the kernel, not to the
  process: a process that dies leaves it set until something clears it or the Mac restarts.
- Readable as `AppleClamshellCausesSleep` on the root domain (`No` = lid sleep disabled). `AppleClamshellState`
  is the lid (`Yes` = closed); its changes arrive as `kIOGeneralInterest` notifications on the root domain,
  which is how `LidObserver` learns of a close or an open.
- `AppleClamshellCausesSleep` is refreshed only by the kernel's own clamshell notifications, never by a
  selector-12 write. After a set it can read `Yes` until the next lid or power event, and after a clear it can
  read `No`. `koffeelid status`, the log and `pmset -g assertions` are the reliable views.
- **powerd owns the same bit.** xnu keeps a two-bit mask, `clamshellSleepDisableMask`: `Internal = 0x01` (set
  by the kernel while waking) and `Powerd = 0x02`. Selector 12 sets or clears the powerd bit for every caller;
  there is no per-client bit. powerd recomputes its own policy (desktop mode with AC, or an active
  `UserIsActive` / `DisplayWake` / `PreventSystemSleep` assertion carrying `AppliesOnLidClose`, a property
  that needs a private entitlement) on every power-source change and every raise or release of those
  assertion types, and writes the bit whenever its result flips.
- When that write brings the mask to 0 with the lid closed, the kernel evaluates the clamshell inside the same
  call and starts a `Clamshell Sleep`. Plugging the charger does it (PowerChime holds a `DisplayWake` assertion
  for about a second and its release flips powerd's result), and so do display hot-plug and leaving desktop
  mode. Signature in the unified log, within one millisecond: powerd `EvaluateClamshell. Disable : 0`, kernel
  `PMRD: setClamShellSleepDisable(2->0)`, `PMRD: sleep reason Clamshell Sleep`.
- **The bit is also macOS's closed-display mode.** With the lid shut on an external display and AC power, powerd's
  own policy keeps the bit set, and the kernel's own desktop-mode check does not hold on this Mac: a clear of
  the bit by the app with two external displays and the charger connected made the kernel evaluate the
  clamshell inside the call and start a `Clamshell Sleep` (powerd: `Turning off display for Clamshell Sleep`),
  on which loginwindow locked the session (`kLWLockFromDisplayDim`). The sleep is cut short within a second
  (WindowServer's `DMGrace` assertion, powerd re-disabling clamshell sleep on `kIOMessageSystemWillSleep`) and
  the displays come back, with the lock screen up. `SleepDisabled` (the sleep lock) is the only thing that makes
  the kernel refuse that sleep: `disarm` and `shutdown` clear the bit while the lock still holds, and
  `script/install.sh` holds the lock across its relaunch.
- **Nothing evaluates the closed lid again once the lock goes.** After a clear refused by the lock, releasing
  the lock starts no clamshell evaluation: a closed Mac with no external display stays awake behind its lid
  (seen: a charger unplug that disarmed at 10:36:37 and no sleep in `pmset -g log` until the lid opened 19 s
  later). The app asks for the sleep itself (`IOPMSleepSystem`, a console user's right; `pmset sleepnow` as the
  fallback), after the flag and the lock are gone.
- That sleep goes full wake → dark wake first, with `kIOMessageSystemWillSleep` (`NSWorkspace.willSleepNotification`)
  sent on that step, then `checkSystemCanSleep`, which honours the CPU assertion bit powerd raises for an
  active `PreventSystemSleep` (on AC power only; powerd disables that assertion type on battery). Holding the
  assertion keeps the Mac in dark wake: processes run, display and audio are off. The kernel re-evaluates the
  clamshell 20 s after every full wake.
- Around real sleep/wake and display changes the root domain drops the bit on its own. While armed,
  `KoffeeLidController.reapplyFlag` sets it again after root-domain notifications, power-source changes
  (`IOPSNotificationCreateRunLoopSource`), display sleep/wake, system wake and screen-parameter changes, but
  only when `AppleClamshellCausesSleep` does not already read `No`.

## Sleep lock (`pmset disablesleep`)

- `pmset disablesleep 1` sets `SleepDisabled` on the root domain (`userDisabledAllSleep` in xnu), checked first
  in `checkSystemSleepAllowed`, before every sleep request, clamshell evaluations included. It is the only
  setting that stops the powerd-induced clamshell sleep from starting. While it is on, idle sleep and the Apple
  menu's Sleep are off too.
- Setting the property directly needs a private entitlement and `pmset` needs root, so `SleepLock` runs
  `/usr/bin/sudo -n /usr/bin/pmset disablesleep 1|0` under a sudoers rule:
  `/etc/sudoers.d/koffeelid`, mode 0440, `<user> ALL=(root) NOPASSWD: /usr/bin/pmset disablesleep 1, /usr/bin/pmset disablesleep 0`.
- The rule is written as root by `NSAppleScript` `do shell script … with administrator privileges`
  (`SleepLock.installRule`, script text from `SleepLockSetup`). The script names every tool by absolute path,
  stages the rule as a dotted temp file inside `/etc/sudoers.d` (sudo ignores dotted names), validates it with
  `visudo -cf` and renames it into place; a failed validation removes the temp file.
- The setting persists across reboots in `/Library/Preferences/com.apple.PowerManagement.plist`. The app
  records that it engaged the lock in `~/Library/Application Support/KoffeeLid/sleep-lock`; a launch that finds
  the marker releases the lock.
- Availability = the rule file exists **and** `sudo -n -l /usr/bin/pmset disablesleep 1` succeeds.

## Power assertions

| Assertion | Name | Held |
|---|---|---|
| `PreventUserIdleSystemSleep` | `KoffeeLid: keeping Mac awake` | while armed |
| `PreventSystemSleep` | `KoffeeLid: protecting closed-lid power transitions` | while armed |
| `PreventUserIdleDisplaySleep` | `KoffeeLid: keeping the display on` | Armed + screen on, lid open or closed |
| `UserIsActive` via `IOPMAssertionDeclareUserActivity(kIOPMUserActiveLocal)` | `KoffeeLid: caffeinate` | Armed + screen on, lid open only, renewed every 30 s |

The display assertion does not reset the user-idle timer, which drives the screen saver and "require password
after"; the 30 s activity declaration does. A declaration wakes a sleeping display, so it stops while the lid
is closed. It is an assertion, not a HID event: `CGEventSource.secondsSinceLastEventType(.hidSystemState, …)`,
which `LocalInputMonitor` reads, does not see it.

## Lid-angle sensor

- `IOHIDManager` match on the ids above; on this Mac an `AppleSPUHIDDevice`. Feature report id 1, degrees =
  `UInt16(report[1]) | UInt16(report[2]) << 8`, valid 0…180, whole degrees.
- The value flickers between neighbouring degrees while the lid rests.
- The value changes at most every ~100 ms (10 Hz), in steps of 1–10° depending on speed; one
  `IOHIDDeviceGetReport` costs about 0.5 ms. `script/lid-sensor-rate.swift` measures both.
- `LidAngleObserver` polls only while a consumer is registered: 30 Hz at rest, 120 Hz while the value has
  changed within the last 0.7 s, and delivers to the main thread at 30 Hz whatever the poll rate.

## Modifier keys

`GestureController.readModifier` reads the gesture modifier fresh on every lid-angle sample from
`CGEventSource.flagsState(.combinedSessionState)` and `NSEvent.modifierFlags`.

- Option is `maskAlternate` / `.option`.
- Fn (Globe) is `maskSecondaryFn` / `.function`. Observed on this Mac: the physical Fn key reads raw flags
  `0x800100` (no numeric-pad flag) with `CGEventSource.keyState(…, 63 /* kVK_Function */)` = 1, and clears on
  release. macOS also sets the Fn flag on every arrow-key event, together with `maskNumericPad` / `.numericPad`
  (raw `0xa00100`, key state of 63 = 0), and **those flags stay in the session state after the arrow key is
  released, until the next keyboard event**. Function keys used as F1–F12 and an external keyboard's navigation
  keys carry the Fn flag without the numeric-pad flag and without key 63. A reading therefore counts as Fn only
  without the numeric-pad flag and with `CGEventSource.keyState(.combinedSessionState, key: 63)` true
  (`FnKeyReading`). Whether an external keyboard's own Fn/Globe key presses key 63 has not been checked on this
  Mac; a third-party keyboard's Fn key is usually handled inside the keyboard and never reaches macOS.
- **Per-keyboard Fn.** An external Apple keyboard's Globe key sets the same flag and, on this Mac, exposes the
  same HID element as the built-in one (both keyboards carry usage page `0xFF`, usage 3). `BuiltInFnKeyReader`
  enumerates the keyboards through `IOHIDManager`, keeps the one whose `Built-In` property is set (the kernel
  does not match on that key: a matching dictionary carrying it matched both keyboards), opens that one device
  (`IOHIDDeviceOpen`), subscribes to the Fn element's input values on the main run loop, and `FnKeyReading`
  requires the reading in addition to the session key state.
  Keyboard HID input is gated by the Input Monitoring grant (`IOHIDCheckAccess` /
  `IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)`; `IOHIDManagerOpen` fails without it): System Settings ›
  Privacy & Security › Input Monitoring, per bundle path like Screen Recording. The reader retries whenever the
  app becomes active, so a grant made in System Settings is picked up on return.
- macOS runs the Globe key's "Press 🌐 key to" action on release when nothing else was pressed; set it to
  "Do Nothing" if the emoji picker appears after the gesture.

## Displays

- Topology = `CGGetOnlineDisplayList` + `CGDisplayIsBuiltin`; changes arrive as
  `NSApplication.didChangeScreenParametersNotification`.
- Behind a shut lid the display list keeps a display that went away until the lid opens: it is reported about
  130 ms **after** the lid-open notification. A single charger-fed display unplugged that way posted no
  screen-parameter change at all; a dock carrying two displays and the charger, unplugged that way, posted two
  within 0.25 s, the power-source change following 0.9 s later, with the list still showing the displays.
- The effect's overlay sits at `NSWindow.Level.screenSaver`: above the menu bar and status items, below the
  lock screen and shielding windows.

## Screen capture

ScreenCaptureKit (`SCShareableContent`, `SCScreenshotManager`, `SCStream`), gated by the Screen Recording TCC
grant (`CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess`). Grants are per bundle path: the
DerivedData build and the `/Applications` build are different apps to TCC. A stream takes 150–300 ms to
start. The capture is tagged sRGB and the Metal layer carries the same colour space, so the overlay matches
the desktop at fold 0.

## Login items and the watchdog

- `SMAppService.mainApp` is launch at login. `SMAppService.agent(plistName: "dev.rubens.koffeelid.agent.plist")`
  registers the LaunchAgent embedded at `Contents/Library/LaunchAgents/`: `BundleProgram
  Contents/MacOS/KoffeeLidWatchdog`, `RunAtLoad`, `KeepAlive.SuccessfulExit = false`, `ProcessType Background`.
- Both need the user's approval in System Settings › General › Login Items
  (`SMAppService.Status.requiresApproval` until then). Approval lives in Background Task Management, keyed by
  bundle id **and** team id; there is no per-app reset (`sfltool resetbtm` wipes every app's).
- launchd starts a `BundleProgram` agent with a relative `argv[0]` and `/` as working directory.
- launchd starts the agent before the app at login, so the app runs `launchctl kickstart` on every start.
- While the app runs with the agent enabled the watchdog runs too. No API says so; the Health page looks for a
  process whose executable is this bundle's `Contents/MacOS/KoffeeLidWatchdog`, compared by device and inode
  rather than by path (`ProcWalk.isRunning`: `proc_listallpids`, `proc_pidpath`, `stat`), so a firmlinked path
  and a second copy of the app elsewhere can neither fool it nor be taken for it.
- `SMAppService.mainApp.status` reads `requiresApproval` once the user switches KoffeeLid off under "Open at
  Login" after it registered: a login that will not happen although the app asked for it. The General page's
  switch simply reads off; the Health page does not report it, since opening at login is a preference.
- An `LSUIElement` app that is **already running** receives `applicationShouldHandleReopen(_:hasVisibleWindows:)`
  when it is opened again (Finder, Spotlight, `open`); no second process starts. A **cold** open receives
  `applicationDidFinishLaunching` only: it never becomes active (`NSApp.isActive` stays false, no
  `applicationDidBecomeActive`), gets no arguments and has the same `XPC_SERVICE_NAME`
  (`application.<bundle id>.…`) as the launch-at-login one — so a cold user open cannot be told apart from
  launchd's. The only difference is LaunchServices' `parentASN` (`Finder` vs `loginwindow`, visible in
  `lsappinfo info -app <bundle id>`), which has no public API. Reopen is therefore the one reliable "the user
  asked for the app" signal.

## Updates: disk images, signatures, the helper

- GitHub's anonymous `GET /repos/<owner>/<repo>/releases/latest` lists each asset with `size` and
  `digest: "sha256:<hex>"`, and `browser_download_url` answers 302 to a 200 that carries `content-length`. A
  repository that is private, or has no release, answers 404.
- A file this app fetches itself is not quarantined (the bundle does not set `LSFileQuarantineEnabled`), so the
  copy taken out of its disk image opens without a Gatekeeper prompt regardless of notarization.
- `hdiutil attach <dmg> -nobrowse -readonly -noautoopen -mountpoint <folder>` mounts a release's one volume on a
  folder of our choosing, so nothing of its output is parsed. On macOS 27 it still works and prints a deprecation
  notice naming `diskutil image attach --readOnly --nobrowse --mountPoint <folder>`, which the stager falls back
  on. `hdiutil detach <folder> -force` unmounts; `diskutil eject` is the fallback.
- `FileManager.copyItem` out of the mounted image keeps the bundle's signature valid (measured against
  `codesign --verify --deep --strict`).
- `SecStaticCodeCheckValidity` with `kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate`
  is that same check. The requirement `anchor apple generic and certificate leaf[subject.OU] = "<team>"` holds
  for an Apple Development and for a Developer ID certificate of one team alike; a copy from another signer
  fails with `errSecCSReqFailed`, a tampered one with `errSecCSBadResource`. `SecCodeCopySigningInformation`
  gives the running app's team, and none for an ad-hoc build.
- When a launchd job's main process exits, launchd kills whatever is left in the job's process group (measured:
  a plain `posix_spawn` child of a job that exits is gone before it runs; a child spawned with
  `POSIX_SPAWN_SETPGROUP` and group 0 runs on). Apps opened through LaunchServices are launchd jobs too.
- `ps -axo comm=` prints each process's full executable path, which `grep -Fx` matches exactly: that is how the
  helper sees the new version running without matching by name.
- Moving a bundle is one `rename(2)` when source and destination are on the same volume, which is why the
  update is unpacked under Application Support and refused when the app lives on another volume.
- A notification's action button belongs to its `UNNotificationCategory`; with `.foreground` the click brings
  the app forward. Both the button and a click on the notification reach
  `userNotificationCenter(_:didReceive:withCompletionHandler:)`, the second as
  `UNNotificationDefaultActionIdentifier`. A centre with no delegate shows nothing while its app is frontmost;
  with one, `willPresent` decides per notification.

## Permissions and how each is reset

| Grant | Store | Reset |
|---|---|---|
| Sleep lock | `/etc/sudoers.d/koffeelid` | `SleepLock.removeRule()` (administrator dialog) |
| Login Items | Background Task Management (bundle id + team id). The switch the user flips is KoffeeLid under “Background App Activity” in System Settings › General › Login Items; the pane is `Login Items` (`LoginItems.appex`), and both names are quoted from its own `Localizable.loctable` | none per app: `sfltool` resets every app's approval at once, and an approval survives an uninstall, so a reinstalled bundle re-registers silently |
| Screen Recording | TCC | `tccutil reset ScreenCapture dev.rubens.koffeelid` |
| Input Monitoring | TCC | `tccutil reset ListenEvent dev.rubens.koffeelid` |
| Notifications | usernoted's group preferences, `apps[]` entry with `bundle-id` | drop the entry, `killall usernoted` and `killall NotificationCenter` |
| Preferences | UserDefaults domain `dev.rubens.koffeelid` | `defaults delete dev.rubens.koffeelid` |

An accessory app is left out of macOS's activation stack. When an app quits, macOS gives the front back to
whatever was in front before it, but it skips `LSUIElement` apps doing so, so a window that sent the user to
System Settings is not brought back when they close it: the front goes to whatever else was open. There is no
flag for this. Either the app becomes `.regular` for as long as the window is up, which gives it a Dock icon
and needs a main menu it does not have, or it watches for that app to quit and brings its own window back,
which is what `FocusReturnWatch` does. System Settings quits when its window is closed, so its
`NSWorkspace.didTerminateApplicationNotification` is the signal.

**A grant is called, in the app, exactly what System Settings calls it.** The user has to find the switch in a
list, so a name of our own is a dead end however accurate it reads. macOS 27 shows these, and the app quotes
them from the system's own tables rather than from memory:

| The app asks for | System Settings shows | French | Quoted from |
|---|---|---|---|
| the login item / watchdog agent | Background App Activity, in General › Login Items | Activité des apps en arrière-plan | `LoginItems.appex/Contents/Resources/Localizable.loctable` |
| `CGRequestScreenCaptureAccess` | Screen Recording | Enregistrement de l’écran | `SecurityPrivacyExtension.appex`, key `SCREEN_CAPTURE` |
| `IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)` | Input Monitoring | Surveillance de l’entrée | the same, key `LISTEN_EVENT` |

Two traps in that table. The Login Items **pane** is not the name of the switch: the pane lists "Open at Login"
above and "Background App Activity" below, KoffeeLid appears in both, and only the second is the one to turn
on. And screen capture is **two** grants in Privacy & Security, listed separately: `SCREEN_CAPTURE`
("Screen Recording") for the screen, `SCREENANDAUDIOCAPTURE` ("Screen & System Audio Recording") for the
screen with the system's audio. The app calls `CGRequestScreenCaptureAccess`, which is the first, and never
asks for audio, so the first is the one to name. The sleep lock has no system name at all, being a sudoers
rule of ours, and keeps its own.

Asking for a grant and pointing at System Settings are two different things, and the app only ever does the
first. `CGRequestScreenCaptureAccess()` (Screen Recording) and `IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)`
(Input Monitoring) show the system's dialog, whose own button opens the right pane; both return **the state at
the moment of the call**, which is still not-granted while the user is looking at the dialog, so their result
says nothing about an answer. `UNUserNotificationCenter.requestAuthorization` is the same for notifications, and
once a grant is explicitly denied macOS shows no dialog at all and the call returns the denial. Login Items has
no dialog: `SMAppService.openSystemSettingsLoginItems()` is the only flow there is.

The app signs with the Wooflab team's Developer ID Application identity (`85F6AC5QZF`, `project.yml`'s
`DEVELOPMENT_TEAM` with `CODE_SIGN_STYLE: Automatic`; `script/signing.env` looks the identity up in the
keychain by team id). `script/release.sh` notarizes and staples both the app and the disk image, so a release
passes Gatekeeper on any Mac without a warning. `CODE_SIGN_INJECT_BASE_ENTITLEMENTS: NO` keeps
`com.apple.security.get-task-allow` out of the build so it stays debuggable only through Xcode's own attach,
not through a blanket entitlement.

Finder does not scale a disk image's background image to the window: it draws the image at its natural size
from the top-left corner of the icon view's content area, and Finder's own chrome (the title bar, an open tab
bar, the status/path bar) can cover up to about 120 points at the bottom of that window. A background meant to
fill a 660×480 DMG window therefore has to keep every mark inside the top 340 points and leave the rest a
plain field; `script/dmg-background.swift` renders to that constraint and refuses to render a layout that
reaches below the line. The Finder/AppleScript way of setting a disk image's icon layout needs an Automation
grant and fails silently without one, which is why `script/make-dmg.sh` writes the layout straight into the
image's `.DS_Store` with `dmgbuild` instead.

## Claude Code

Three surfaces the activity feature depends on, none documented upstream:

- **Hook events and payload keys.** The 15 event names in `ActivityEventName.claudeCodeEvents` and the payload
  fields `hook_event_name`, `session_id`, `agent_id`, `tool_name`, `prompt_id`, `notification_type`, `source`,
  `background_tasks`, `transcript_path`. `prompt_id` is the turn's id (`ActivityEvent.turnId`): every event of
  a turn carries the id its `UserPromptSubmit` carried, a helper's events the parent turn's. `transcript_path`
  is the session's conversation, `<config>/projects/<slug>/<session id>.jsonl`, kept on `SessionStart`,
  `UserPromptSubmit` and `Stop`. `ActivityTrim.event(fromHookPayload:)` reads only these; prompts, tool input
  and output and assistant messages never reach the journal.
- **`<config>/sessions/<pid>.json`.** Claude Code's per-process registry record (`ClaudeRegistryRecord`): `pid`,
  `sessionId`, `status` (`busy` while a turn runs, `idle` at the prompt), `statusUpdatedAt` (epoch
  milliseconds). It is the only signal about a turn that does not travel through hooks. A pid another
  Claude Code took over names that process's session.
- **`CLAUDE_CONFIG_DIR`.** Relocates the registry, and the transcripts, away from `~/.claude`. macOS withholds
  another process's environment from a same-user reader (`ps -E` prints none either), so the variable itself
  cannot be read; the transcript path the hooks name carries the directory instead.
  `ClaudeRegistryRecord.configDir(fromTranscriptPath:)` takes the folder above the last `projects` folder
  over the file's own folder, and `ClaudeProcessRegistry.read(pid:configDir:)` reads `<that>/sessions/<pid>.json`,
  `~/.claude/sessions/<pid>.json` when the session names no such path.

Hooks are installed in `~/.claude/settings.json` (symlinks resolved), one entry per event:
`{"matcher": "*", "hooks": [{"type": "command", "command": "<bundle>/Contents/MacOS/KoffeeLidHook hook claude", "timeout": 5}]}`.
The hook names its agent; `KoffeeLidHook hook` with nothing after it writes no line.

## Codex

Read from Codex's source (`openai/codex`, `codex-rs/hooks`, `codex-rs/config`) and checked against Codex CLI
0.157.0 on this Mac: its `hooks/list` answer, one real turn under a probe hook, and a trust it wrote itself.

- **Hook events and payload keys.** The 12 event names in `ActivityEventName.codexEvents`: Claude Code's list
  without `Notification`, `PermissionDenied`, `PostToolUseFailure` and `StopFailure`, plus `Interrupt`, which
  Esc and Ctrl-C fire. Every payload carries `session_id`, `hook_event_name` and `transcript_path` (the
  session's rollout, below); `turn_id` on everything but `SessionStart` and `SessionEnd`; `agent_id` and
  `agent_type` on a helper's events; `tool_name` on the tool events; `source` on `SessionStart` (`startup`,
  `resume`, `clear`, `compact`, `fork`); `reason` on `SessionEnd`, the constant `other` in 0.157. `Stop` fires
  for the main agent only, `SubagentStop` for a helper, and `Stop` only when a turn completes normally: an
  aborted or errored turn never reaches it. `SessionStart` fires at the session's first prompt, not when the
  TUI opens; a thread quit before any prompt sends `SessionEnd` alone. The tool a question to the user goes
  through is `request_user_input`.
- **`~/.codex/hooks.json`** (`$CODEX_HOME/hooks.json`, the same `hooks` object as Claude Code's, under a root
  that may also hold a `description`). A missing `matcher` matches everything; `"*"` does too, but a matcher is
  otherwise a regular expression. The `hooks` feature is on by default. Hooks can also live in `config.toml`
  under `[hooks]`; loading both draws a warning, so only the JSON file is written.
- **Trust.** Codex runs a user hook only while `config.toml` holds `[hooks.state."<key>"]` with
  `trusted_hash` equal to the hash it computes for the hook, and `enabled` not `false`. The key is
  `<hooks.json path>:<event label>:<group index>:<handler index>`, the label the event's snake_case name,
  the path Codex's home with symlinks resolved. The hash is `sha256:` and the SHA-256 of the canonical JSON
  (keys sorted, no spaces) of `{"event_name": <label>, "hooks": [<the entry, normalised>]}`; a normalised
  command entry is `{"async": false, "command", "timeout", "type": "command"}` plus the matcher when there is
  one, and Codex clamps the timeout of `SessionEnd` and `Interrupt` to 1–3 s before hashing (the entries are
  written with 3 there and 5 elsewhere). A hook whose hash no longer matches reads as `modified` in Codex's
  `/hooks` screen and stops running. `CodexHookTrust` reproduces key and hash, `CodexHookTrustTests` pins
  them to the hashes Codex reported.
- **How the hook runs.** `$SHELL -lc "<command>"` from the session's environment snapshot, in the session's
  cwd, the payload on stdin; the shell usually execs the hook, so its parent is the `codex` process that runs
  the session's thread: for the TUI that is the managed daemon (below), never the TUI itself; for `codex exec`
  and the desktop app, their own `codex`. A `codex` started from a Claude Code tool call has `claude` further
  up the chain. `ProcWalk.pid(of: .codex, inChainFrom:)` takes the nearest `codex`.
- **Process shapes.** `~/.local/bin/codex` is a symlink to `~/.codex/packages/standalone/<version>/bin/codex`.
  `p_comm` is `codex` for every Codex process. The TUI does not run its own threads: the **managed daemon**,
  `codex app-server --listen unix:// --managed-daemon` from
  `~/.codex/packages/app-server-daemon/releases/<version>/bin/codex`, does. It is one per user, started by the
  first TUI, parented by launchd, beside a `codex app-server daemon pid-update-loop` companion, and alive after
  the last TUI has gone: on 2026-09-25 five overlapping TUI sessions carried its one pid, and it was still up
  19 min after the last TUI detached. A killed TUI does not stop a running turn: the daemon finishes it, its
  hooks still fire, and it unloads a thread 30 min after it is idle with no subscriber. So the pid a TUI
  session's hooks record proves nothing about the session; only the daemon's death drops them all.
  `ProcWalk.isManagedCodexDaemon` recognises it by its path or its `--managed-daemon` argument. The desktop app
  (ChatGPT) runs its threads in its own long-lived `codex`, which also carries an `app-server` argument but not
  `--managed-daemon` and is not under `app-server-daemon/`: another shared host, whose pid proves nothing
  about one thread either. `ProcWalk.isSharedCodexHost` is true for both (any `codex` with an `app-server`
  argument). `codex exec` runs in its own process. No per-process registry exists; the rollout is the
  session's record.
- **The rollout.** `~/.codex/sessions/<yyyy>/<mm>/<dd>/rollout-<timestamp>-<session id>.jsonl`, the path every
  hook sends as `transcript_path`: one JSON line per item, each with `timestamp` (ISO 8601, milliseconds, UTC),
  `type` and `payload`. The turn markers are the `event_msg` lines whose `payload.type` is `task_started`,
  `task_complete` or `turn_aborted`, each with `payload.turn_id`; on 2026-09-25, 399 `task_started` across 55
  rollouts met 392 `task_complete` and 7 `turn_aborted`, one for one. The other `event_msg` types
  (`item_completed`, `token_count`, `thread_settings_applied`) are items, not turns: an `item_completed` for an
  aborted call can land after the `turn_aborted`, under the same turn id. The file holds the whole
  conversation; `CodexRolloutTail` reads only the markers' type, stamp and turn id from its last 64 KB. A
  session quit before its first prompt has a rollout with no marker.
- **The daemon's control socket.** `~/.codex/app-server-control/app-server-control.sock` is a symlink to the
  managed daemon's socket (`/private/tmp/codex-daemon-<uid>/<hash>`, mode `0600`), present while the daemon
  has been started and not stopped (`codex app-server daemon stop`); a stale link can outlive it. It speaks
  WebSocket over the unix socket, with no token: an HTTP/1.1 `GET /` with `Host: localhost`, `Upgrade:
  websocket`, `Connection: Upgrade`, a 16-byte base64 `Sec-WebSocket-Key` and `Sec-WebSocket-Version: 13` is
  answered `101 Switching Protocols` (with an `x-codex-websocket-max-unfragmented-message-bytes` header), then
  JSON-RPC 2.0 in text frames, masked from the client, unmasked from the daemon. KoffeeLid does not check
  `Sec-WebSocket-Accept`: the socket is the user's own, `0600`, local, and a `101` is all it needs. The
  daemon's answers carry `id` and `result` (or `error`) and no `jsonrpc` field, and it sends notifications (a
  `method` and `params`, no `id`) between them: one came between the `initialize` answer and the next. KoffeeLid sends only three methods and one
  notification: `initialize` `{clientInfo: {name, title, version}}`, answered `{userAgent, codexHome,
  platformFamily, platformOs}`; then `initialized`; then either `thread/read` `{threadId, includeTurns:
  false}`, answered `{thread: {id, status: {type}, path, createdAt, updatedAt, recencyAt, cwd, originator,
  …}}`, where `status.type` is `notLoaded` (not in memory; the thread is still read from disk), `idle`
  (loaded, no turn) or `active` (a turn runs, `activeFlags` naming a pending approval or question); or
  `thread/loaded/list` `{}`, answered `{data: [<thread id>…], nextCursor}`, the threads held in memory (with
  no `limit`, all of them in one page). A thread the TUI has quit stays loaded 30 min after it goes idle. The
  daemon runs the TUI's threads only: a `codex exec` or desktop-app thread runs in another process, so what
  the daemon says of it proves nothing, and only a `hostedByManagedDaemon` session is asked.
  Captured by a read-only probe on 2026-09-25 against Codex 0.157; `CodexDaemonClient`, `CodexThreadRecord`
  and `WebSocketFrame` hold it.
- **`CODEX_HOME`.** Relocates the whole folder. Like `CLAUDE_CONFIG_DIR`, it is invisible from another
  process, so the installer and the Health page use `~/.codex`.
- **The desktop app.** LaunchServices answers `com.openai.codex` with the OpenAI desktop app (named ChatGPT
  on this Mac, an Electron bundle), whose icon is the OpenAI mark: that is the badge Codex's work wears on
  the cup, read like every other badge through the system's icon service. Claude Code has no app of its
  own: its badge is the Claude desktop app's, `com.anthropic.claudefordesktop`.

## Copilot

GitHub Copilot CLI 1.0.88 (`~/.local/bin/copilot`), probed on this Mac on 2026-09-26 with three real prompts and
offline runs against a local model; the rest from its bundled schemas, SDK typings and changelog.

- **Where user hooks live.** Every `~/.copilot/hooks/*.json` (`$COPILOT_HOME/hooks/`), read at each `copilot`
  start, with no trust step and no flag; the folder does not exist until something creates it. Hooks from every
  source add up (policy, user files, a `hooks` key in `~/.copilot/settings.json`, repo files under
  `.github/hooks/` and, once the folder is trusted, a project's `.claude/settings.json`); `~/.claude/settings.json`
  and `~/.codex` are not read. The file is `{"version": 1, "hooks": {"<event>": [<entry>…]}}`; an entry
  `{"type": "command", "exec": "<absolute path>", "args": […], "timeoutSec": 5}` runs the program directly, no
  shell (`bash`/`command` run a string through `/bin/bash --norc --noprofile -c`); unknown event keys are ignored
  and leave the rest of the file valid. `"disableAllHooks": true` in `~/.copilot/settings.json` (JSON) or
  `~/.copilot/config.json` (JSON with `//` comments, managed by Copilot) turns every user hook off; a
  `disabledHooks` array of hashes silences single hooks.
- **Events and payloads.** A camelCase event key gets a camelCase payload on stdin with **no event name**, so
  the name has to ride in the hook's own arguments. Every payload carries `sessionId` (a UUID), `timestamp`
  (epoch milliseconds) and `cwd`; `toolName` on the tool events; `notification` carries snake `notification_type`
  (`permission_prompt`, `elicitation_dialog` for an `ask_user` question, `shell_completed`, …) and a
  `hook_event_name`; `agentStop` carries `transcriptPath` and `stopReason`; `sessionStart` carries `source`
  (`new`, `resume`, `startup`); `sessionEnd` carries `reason` (`complete` after every `-p` turn, `user_exit` at an
  interactive exit, `error`, `abort`, `timeout`). PascalCase keys get Claude-shaped snake payloads for some
  events only; KoffeeLid reads the camelCase ones (`ActivityTrim.copilotEvent`), taking `session_id` too. The
  seven events it reads are `ActivityEventName.copilotHookEvents`.
- **Fail-closed hooks.** For `preToolUse` any non-zero exit, a crash or a missing binary **denies the tool**,
  and exit 2 denies for `permissionRequest` too; a timeout is fail-open. A hook file outliving the app would
  block every Copilot tool call, so KoffeeLid reads neither event and its hook exits 0 whatever it is given.
  `permissionRequest` also fires under allow-all, so it is not "a prompt is shown".
- **Order quirks.** `sessionStart` is lazy: it fires with the first prompt, after `userPromptSubmitted`, so it
  says nothing about the turn. An interactive exit fires `sessionEnd` even for a session that never started.
  Hooks run one after another, about 75 ms each, and the agent waits for them.
- **Subagents.** A subagent's own `userPromptSubmitted` and `agentStop` carry the **subagent's** id, which has
  no session folder (its `agentStop`'s `transcriptPath` names the parent's file); `subagentStart` /
  `subagentStop` carry the parent's. The session folder is what tells them apart (`CopilotSessionState`).
- **What no hook reports.** Ctrl+C or a double Esc fires nothing; a failed model call fires only
  `errorOccurred` (also fired for a retried error that then succeeds) and no `agentStop`; answering a permission
  prompt or a question fires no hook either — `events.jsonl` writes `permission.completed` at that instant, and
  a second prompt can open (`permission.requested` again) right after, before any hook runs at all — but the
  next hook to actually fire is whatever event follows, `postToolUse` once the approved tool call itself
  finishes, which for a long-running command is minutes later; a killed Copilot fires no `sessionEnd`. There is
  no `postCompact` and no interrupt event.
- **The session folder.** `~/.copilot/session-state/<session id>/` (`$COPILOT_HOME/session-state/`), created
  when Copilot opens the session, before any prompt (a start refused before its first model call leaves an
  empty one), holds `events.jsonl`, `workspace.yaml` and, while a process holds the session,
  `inuse.<pid>.lock` (removed on a clean exit, left behind by a killed one). `events.jsonl` is one JSON object
  per line, `{"type", "data", "id", "timestamp" (ISO 8601, UTC, milliseconds), "parentId"}`. Its turn markers:
  `abort` (`data.reason` `user_initiated` for Ctrl+C, `user_abort`, `remote_command`, `autopilot_credit_limit`)
  for an aborted turn, `session.error` for a failed one, `session.shutdown` for a closed session, and
  `hook.start` with `data.hookType` `agentStop` for a natural end (written only while hooks are configured);
  `user.message`, `assistant.turn_start`, `assistant.message`, `tool.execution_start`, `tool.execution_complete`,
  `permission.requested`, `permission.completed` mean running. `assistant.turn_start`/`turn_end` are per model
  call, not per user turn; `session.idle` is never written.
- **The file, as KoffeeLid reads it.** Every hook Copilot runs is mirrored as a `hook.start` line (`hookType`,
  and `input`, the payload the hook is handed) written before the hook runs, so its stamp is a little earlier
  than the line the hook journals, and a `hook.end` after it. A subagent's `agentStop` is mirrored into its
  **parent's** file with the **subagent's** id in `data.input.sessionId` (no `parentToolCallId` on that line,
  though the schema has one); the parent's own `agentStop` follows once the subagent's tool call returns.
  Ctrl+C at a permission prompt wrote `permission.completed` (`cancelled`), `assistant.turn_end`, then
  `abort`; a model call that gave up wrote `assistant.turn_end`, then `session.error`; a `-p` run ends with the
  `agentStop` and `sessionEnd` hooks' lines, then `session.shutdown`. KoffeeLid reads the last 64 KB of
  `<session-state>/<session id>/events.jsonl` for its turn markers only (`CopilotTranscriptTail`), where
  `<session-state>` follows `COPILOT_HOME` in the app's own environment, not the shell's: a `COPILOT_HOME` set
  only in a shell moves the file out of the app's sight, and only Copilot's exit or staleness ends such a
  turn when its end fired no hook.
- **Process shapes.** The hook's parent is the `copilot` process itself (`p_comm` and executable name
  `copilot`), which can hold several sessions (`/resume`, background sessions); there is no daemon.
  GitHub Copilot.app (`com.github.githubapp`, executable `Contents/MacOS/github`) runs its sessions in a pooled
  CLI, `~/Library/Caches/github-copilot-sdk/cli/<version>/copilot`, whose sessions share `~/.copilot`.
  `ProcWalk.isCopilotProcess` takes either. The hook's environment carries `COPILOT_CLI=1`, and
  `COPILOT_LOADER_PID` in interactive runs.
- **The desktop app.** GitHub Copilot.app's icon is the badge Copilot's work wears on the cup.

## OpenCode

OpenCode 2.0.17, read from its source at the `v2.0.17` tag and probed on this Mac on 2026-09-26 with three real
prompts and scratch servers. The public docs still describe version 1's plugin API, which 2.x refuses to load.

- **One server.** The TUI, `opencode run` and OpenCode.app are all clients of one background service,
  `opencode serve --service` (parented by launchd, cwd `$HOME`), which hosts every session of every directory;
  a turn survives its client. `--standalone` starts a private `opencode-cli serve --stdio` under the client
  instead, which dies with it. The server's executable is `opencode` (`~/.opencode/bin/`, Homebrew),
  `opencode-cli` (inside `/Applications/OpenCode.app/Contents/Resources/`, and the copy the app stages under
  `~/Library/Application Support/ai.opencode.desktop/cli/<version>/`) or `.opencode` (the npm package's);
  `ProcWalk.isOpencodeProcess` takes the three names. Alive, the server proves nothing about one session;
  dead, all its sessions are gone.
- **No command hooks: a plugin.** Every `.js` or `.ts` file in `~/.config/opencode/plugins/` (or `plugin/`) is
  loaded, reloaded when it changes and unloaded when it goes, within a second, with no registration and no
  trust step. A 2.x plugin is `export default { id, setup(ctx) }`; ids must be unique across plugins.
  `ctx.event.subscribe()` is an async iterable of every server event, `{id, created, type, data, location?}`.
  One instance runs per open directory and every instance sees every directory's events, so a plugin
  de-duplicates by event id through `globalThis`. A child the plugin spawns has the server as its parent. A
  plugin that throws at load is logged and skipped; nothing else breaks.
- **The payload `hook opencode` reads.** One JSON object on stdin, in the shape of the plugin tested against a
  real 2.0.17 server: `hook_event_name` (the event type verbatim), `session_id` (`ses_…`), `event_time`
  (milliseconds), `opencode_pid` (the server), and, where they apply, `parent_id` (the session is a subagent's), `delivery`, `status` (`succeeded`, `failed`,
  `interrupted`, or a permission reply `once`, `always`, `reject`), `reason`, `error_name`, `tool_name` (from
  the preceding `session.tool.input.started`), `tool_use_id`, `permission` (the action) and `question` (a form
  that is a question to the user). No prompt, input, output, answer, error text or path.
- **The lifecycle.** Each busy period is one `session.execution.started` and exactly one terminal:
  `session.execution.succeeded`, `.failed` or `.interrupted` (`reason` `user`, `shutdown`, `inactivity`), so a
  user's abort is always told apart. A prompt is `session.inbox.enqueued` with an item of type `user`. Tools are
  `session.tool.called`, `.success`, `.failed` (`error.type` `aborted` on a reject or an interrupt). A permission
  wait is `permission.asked` … `permission.replied`; auto-approved, the reply comes about 3 ms later. A question
  is `form.created` with `metadata.kind` `question` … `form.replied` or `form.cancelled`; an MCP form is a form
  too, possibly under the session id `global`. A subagent is a child session, `session.created` with a
  `parentID`. `session.idle` and `session.status` are never published. `opencode run` without `--auto`
  rejects every permission and interrupts the turn.
- **What the plugin can miss.** A standalone server's client quitting mid-turn tears the plugin down before the
  terminal event; a crashed server sends nothing; a turn already running when the plugin loads is unseen until
  its next event. The server's death covers the first two, staleness the rest.
- **The desktop app.** OpenCode.app (`ai.opencode.desktop`) is a client of the same service; its icon is the
  badge OpenCode's work wears on the cup.

## zsh

The snippet printed by `koffeelid shell-init zsh` registers `preexec` and `precmd` hooks. `precmd` must read
`$?` as its first statement to preserve the exit status for other hooks. The snippet lives in `~/.zshrc`
between two `# ---------- KoffeeLid ----------` lines.

The terminal app hosting a shell is on the shell's process chain: Terminal runs `login`, which runs the shell,
from `Terminal.app/Contents/MacOS/Terminal`; an editor's terminal runs it from a helper bundle nested in the
editor's (`Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/…`), where the outermost `.app`
is the one whose icon the user knows. A shell over ssh or under launchd has no app above it.
`ProcWalk.hostApplicationPath(in:)` reads it from the chain the job's pid gives (`$$`, the interactive shell).

**A shell at its prompt owns its terminal's foreground process group.** `kinfo_proc.kp_eproc` carries the
process group (`e_pgid`) and its terminal's foreground group (`e_tpgid`, 0 without a terminal; `ps -o
pid,pgid,tpgid`). At the prompt the two are equal; while the shell runs a foreground command it has handed the
group to the command's (a zsh running `claude` showed `claude`'s pid as its `tpgid`), and the command is its
child (`proc_listchildpids`). A shell's children are not only its commands: Powerlevel10k starts a
`gitstatusd` (`~/.cache/gitstatus/gitstatusd-darwin-arm64`) in the shell's own process group when the shell
starts and keeps it for the shell's life, and an earlier `&` job stays a child too; only a child forked after
a command began belongs to that command. `ProcWalk.info` reads the groups, `ProcWalk.childStartTimes` each
child's fork time. A builtin that blocks (`wait`, `read`, a loop of builtins) keeps the group and forks
nothing: it looks like the prompt. `exec`
keeps the pid and the fork time (`p_starttime`, `ProcInfo.startedAt`) and changes `p_comm`; a login shell's
`p_comm` starts with `-` (`-zsh`).

**Re-reading the snippet.** `source ~/.zshrc` runs the snippet again inside the `source` command, between its
`preexec` and its `precmd`; `exec zsh` starts a new image under the same pid that reads it from scratch. Any
variable the snippet assigns at load is reset in both, so it declares its job variable without assigning it
(`(( ${+_koffeelid_job} )) || typeset -g _koffeelid_job=`), and an interactive shell loading it sends `job end
--id zsh-$$`, which ends whatever job an earlier image of that pid began (a `job end` for an unknown id changes
nothing). A subshell that re-reads it (`(source ~/.zshrc; make)`) is still interactive and its `$$` is the
parent's, so its load ends the parent's running job.

## Sounds

Six clips in `App/Resources/Sounds/close-sound-<name>.mp3`. The default output plays them with `AVAudioPlayer`,
which always follows the default output; the speakers play them through an `AVAudioEngine` whose output unit
is pinned to their device (`kAudioOutputUnitProperty_CurrentDevice`, set before the engine starts), so they
sound whatever the default output is. The forced volume writes each device's volume and mute through CoreAudio
and writes them back when the clip ends (the moments are in `functional.md` § Lid closed, lid open); a device
without a settable volume plays at its current level. After a restore the volume is read back, and a device
holding another value than the one written is logged (`volume override: device … holds …% after the restore`).

- The speakers are the output device with transport `kAudioDeviceTransportTypeBuiltIn` and output data source
  `'ispk'`. Measured on this Mac (macOS 27): "Haut-parleurs MacBook Pro", `bltn`, `ispk`. A built-in device with
  any other source, or none, is headphones in the jack; everything else (AirPods are `blue`) is external.
- An output's delay is its device latency, safety offset and first output stream's latency, in frames, over its
  nominal sample rate. Measured: AirPods Pro 7680 frames at 48 kHz (160 ms), the speakers 108 frames (about
  2 ms). The speakers start that difference later (`AVAudioPlayerNode.play(at:)`), capped at 0.5 s.
