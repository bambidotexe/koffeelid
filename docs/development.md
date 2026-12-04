# Development guide

## Environment

- macOS 15+ target (the Settings kit needs SwiftUI's `Group(subviews:)`); developed on macOS 27 with Xcode 27 / Swift 6.4 in Swift 5 language mode.
- XcodeGen (`brew install xcodegen`) generates `KoffeeLid.xcodeproj` from `project.yml`; `script/bootstrap.sh`
  installs it if missing and generates. Run it again after adding, removing or moving a file under
  `App/Sources`, `App/Resources`, `Watchdog/Sources` or `Hook/Sources` (directories are included whole).
  `KoffeeLid.xcodeproj`, `DerivedData/` and `.build/` are generated and git-ignored: edit `project.yml`.
- Signing is automatic with the Wooflab team's Developer ID (`85F6AC5QZF` in `project.yml`). Hardened Runtime
  on, no App Sandbox. `script/signing.env` holds the team id, the `wooflab-notary` notarytool profile and the
  other constants every signing/build/publish script sources; the signing identity itself,
  `Developer ID Application: Wooflab (85F6AC5QZF)`, is looked up in the keychain by team id, not written out.
- The Metal shader is a Swift string compiled at runtime; a syntax error only shows as
  `PlaneRenderer: pipeline failed` in Console and `effect: no built-in display or Metal unavailable` in the
  log at the next arm. Check it after every edit (needs the Metal Toolchain:
  `xcodebuild -downloadComponent MetalToolchain`):

  ```bash
  sed -n '/^    static let source = #"""$/,/^    """#$/p' Sources/LidPlaneKit/PlaneShader.swift | sed '1d;$d' > "$TMPDIR/plane.metal" \
    && xcrun -sdk macosx metal -c "$TMPDIR/plane.metal" -o "$TMPDIR/plane.air" && echo shader ok
  ```
- **Claude Code's sandbox**: `swift test` and `xcodebuild` fail inside it (SwiftPM's manifest cache under
  `~/Library/Caches`), and so do image and video decoders that go through system services. Run those commands
  with the sandbox off. `$TMPDIR` differs inside and outside the sandbox, so build throwaway tools in the
  session scratchpad.
- If `xcodebuild` prints "Stale file … outside of the allowed root paths" or `swift test` fails on a
  module-cache path, the repository folder moved: `rm -rf DerivedData .build` and rebuild.

## Daily loop

```bash
swift test                                   # Core + LidPlaneKit unit tests, hermetic
swift test --filter FoldTrackerTests         # one class; append /testName for one test
script/bootstrap.sh                          # only when files were added or removed
script/install.sh                            # the change, installed in /Applications and running
tail -f "$HOME/Library/Application Support/KoffeeLid/diagnostics.log"
osascript -e 'tell application id "dev.rubens.koffeelid" to quit'
```

Compiler warnings are failures; the tree is warning-free. A `warning:` line from `appintentsmetadataprocessor`
(`Metadata extraction skipped`) is not a compiler warning: that build wrote no `Metadata.appintents`, and the next
build that relinks the app does (`docs/pitfalls.md` § Working on this Mac). `swift build` covers `Sources/` only:
the app targets need `xcodebuild` (App Intents metadata, String Catalog, asset catalog). No linter is configured.
XCTest's summary line undercounts here; count the per-case `passed` lines.

**Testing.** Every test but one is hermetic. `OpencodePluginExecutedTests` runs the generated OpenCode plugin
under a real `node`, found on `PATH` or the usual install locations a minimal environment's `PATH` might miss
(Homebrew, `/usr/local`, `/usr/bin`, mise, Volta, nvm); with none found it `XCTSkip`s rather than failing, so
`swift test` still comes back green on a machine with no Node.

**Definition of done.** A change is done when the code and `docs/functional.md` (and the other documents it
touches: architecture, macOS facts, pitfalls, the manual checklist) describe the same app, `swift test` and the
warning check pass, the string catalog covers every new `L("…")` key, and the commit is per task. A request that
contradicts a written rule is put to the owner before the code changes (`CLAUDE.md` § Changing behaviour).

## The two actions

A build of this app reaches a Mac by one of two paths and by nothing else.

| | | |
|---|---|---|
| `script/install.sh` | skill `macos-install-locally` | The production bundle in `/Applications` |
| `script/publish.sh` | skill `macos-publish-release` | The same, plus the disk image on GitHub |

Both build the real thing — Release, signed with the Wooflab Developer ID under the Hardened Runtime,
notarized, stapled, wrapped in the disk image — and install the bundle from inside that image, so what runs
here is what a stranger would download. Both take about five minutes, most of it Apple's notary service.

**Neither leaves an `.app` or a `.dmg` anywhere under the repository**, on any exit path including a failed
one. A signed bundle in `build/` or `DerivedData/` is a complete application: Spotlight indexes it and it runs
beside the installed copy as a second instance with the same bundle identifier, preferences and launch agent,
both driving the kernel lid-sleep flag. `script/no-leftovers.sh` holds that rule, and `script/release.sh`
writes `.metadata_never_index` into the directories it builds through so Spotlight cannot offer a bundle even
while the build is running.

The version comes from `script/version.sh`: **a local install always builds and installs exactly the tree's
own version**, the same version production runs until the next publish. Publishing is the only thing that
moves it: `script/publish.sh <patch|minor|major>` bumps the tree by that level, commits and pushes the bump
before it builds anything, then releases exactly that version. Nothing bumps it again afterward.

`script/install.sh` **refuses only while quitting would sleep the Mac at once** — armed, the lid shut, and no
external display on AC power keeping the desktop up (`status` carries the warning `quitting would sleep the Mac`,
`KoffeeLidController.quitWouldSleepTheMac`); no override. An open lid, an external display, or an unarmed app
are all safe to quit over: the script quits the app and its watchdog, installs, relaunches, and puts the
manual mode back itself (`caffeinate` / `arm`), so the Mac is unarmed only for the seconds between the quit
and the relaunch; with the sudoers rule in place it holds the sleep lock itself across those seconds
(`sleep lock held across the relaunch`) and hands it to the relaunched copy, letting go only if that copy ends
up not armed. With a Claude Code session working, a fresh launch auto-arms at once (`launched` then
`armed (activity, armed)`) regardless. `script/run.sh` installs and tails the log.

**A Debug build is never installed, and never made without the owner asking for one.** It exists only to read
something a Release build will not show. `script/build.sh Debug` refuses without `DEBUG_OK=1`. A Debug
instance launched while the installed app runs exits at once (`duplicate-instance exit`), and its bundle is
deleted when it has served its purpose.

## Debugging

- The diagnostics log is the primary tool: `~/Library/Application Support/KoffeeLid/diagnostics.log`, rotated to
  `diagnostics.1.log` at 256 KB, guarded by `diagnostics.lock`, shared with the watchdog (lines prefixed
  `watchdog:`). Log through `DiagnosticLog.shared.log` (app) or `DiagnosticFileWriter` (watchdog). Settings ›
  System › Diagnostics silences the app's writer: an empty log usually means it is off. Keep the existing
  phrasing of log lines; `docs/manual-test-checklist.md` greps for them.
- Kernel flag: `ioreg -r -d1 -c IOPMrootDomain | grep -E 'AppleClamshellCausesSleep|AppleClamshellState'`.
  Trust `koffeelid status`, the log and `pmset -g assertions | grep KoffeeLid` over `AppleClamshellCausesSleep`
  alone (`docs/pitfalls.md`).
- `pmset -g | grep SleepDisabled` must read `0` whenever nothing is armed. `1` with the app off means a crashed
  instance left the sleep lock on: `sudo pmset disablesleep 0` (the next launch does it too).
- CLI: the wrapper in `/usr/local/bin`, or `"/Applications/KoffeeLid.app/Contents/MacOS/KoffeeLid" <verb>`.
  `status` is always safe. Prefer the CLI over `open "koffeelid://…"`.
- Settings without the menu bar: `koffeelid settings`, or run the bundle binary with `--open-settings`.
  Onboarding: Settings › System › "Show Onboarding Again", or `defaults delete dev.rubens.koffeelid onboardingCompleted`
  and relaunch. Settings › System › "Reset KoffeeLid…" puts every grant back (the Login Items
  approval is remembered by macOS per team id and may come back as granted).
- French UI: `defaults write dev.rubens.koffeelid AppleLanguages -array fr` (delete it afterwards).
- Watchdog by hand, no Login Items approval needed: run `"…/KoffeeLid.app/Contents/MacOS/KoffeeLidWatchdog" &`
  while the app runs, then `kill -9` the pid from `koffeelid.pid`. Simulate launchd's relative `argv[0]` with
  `(cd / && exec -a Contents/MacOS/KoffeeLidWatchdog "<abs path>")`.
- `swift script/lid-sensor-rate.swift 8` while moving the lid: how often the sensor's value really changes and
  what a read costs.
- Gesture: `gesture: started @…deg (fn via hardware|events)` tells which source saw the modifier;
  `gesture: cancelled (optionLost|reversed|timeout)` explains a miss. `defaults write dev.rubens.koffeelid
  gestureModifier option` switches the key without the UI. A `gesture: started` line while nobody touches the
  modifier means the modifier read is wrong (`docs/pitfalls.md` § The Fn flag is not the Fn key).
- Inspecting the Settings UI without screenshots: launch with `--open-settings`, then read the accessibility
  tree with `osascript` (`tell application "System Events" to tell process "KoffeeLid" to …`; controls live
  inside `scroll area 1 of window 1`).

Log lines worth grepping:

```
launched (pid N) · clean termination · launch: unclean previous exit detected; …
armed (SOURCE, MODE) · disarmed (REASON) · manual off (REASON); the auto-arm holds the session
mode A → B (SOURCE) · arm blocked (SOURCE): REASON
re-applied lid-sleep flag after REASON · lid-sleep flag clear FAILED
sleep lock engaged|released · sleep lock unavailable: …
macOS started a lid sleep behind the arm …; holding the session in dark wake
lid state notification: open -> closed|closed -> open · lid opened; arm stands (MODE)
lid-open lock confirmed · lid-open lock still unconfirmed; giving up
external display connected while armed; standing by · external display disconnected; …
gesture: started|armed via tilt|modifier + close while armed|cancelled (…)|lid reopened …|lid still …
one-close session held on lid open · one-close arm held · one-close session ended on unlock|lid open
effect: capture started|capture stopped|stopped|retracting from N°|following the lid from N°
effect: gesture fold ended; waiting below N° again
activity: running (…)|idle|quiet turn …|quiet Codex turn …|quiet Copilot turn …|no registry record for pid …
activity: hooks look dead for … — registry busy|daemon says active|rollout says running, no hook for 5 min
activity: job … ended without a hook (…)|could not journal the … verdict (…); a relaunch replays the session as it was
activity: no rollout for Codex session …; the daemon or staleness ends it
activity: no transcript for Copilot session …; staleness ends it
activity: Codex daemon says thread … has nothing running, turn over
activity: Codex daemon has not loaded thread …, turn over|Codex daemon not answering; using the rollout
activity: Codex daemon reports an unknown thread status …
auto-armed (activity) · auto-disarm scheduled in Ns · auto-arm ended: local input during the hold-off
built-in Fn reader: reading …|Input Monitoring not granted|no built-in keyboard found|open FAILED
```

## Testing an update without publishing one

`KOFFEELID_UPDATE_FEED` replaces the URL of GitHub's latest-release reply with any `file://` or `http://` URL, and
the `browser_download_url` inside that reply can be a `file://` URL too, so the whole update runs offline:

```bash
# 1. A build to install: bump the three version places in a scratch copy, script/build.sh Release, then
hdiutil create -volname KoffeeLid -srcfolder <folder holding KoffeeLid.app and an Applications symlink> -format UDZO /tmp/KoffeeLid-9.9.9.dmg
# 2. The stand-in reply. "size" and "digest" are optional; when present they are enforced.
cat > /tmp/latest.json <<JSON
{ "tag_name": "v9.9.9", "assets": [ { "name": "KoffeeLid-9.9.9.dmg",
  "browser_download_url": "file:///tmp/KoffeeLid-9.9.9.dmg",
  "size": $(stat -f %z /tmp/KoffeeLid-9.9.9.dmg), "digest": "sha256:$(shasum -a 256 /tmp/KoffeeLid-9.9.9.dmg | cut -d' ' -f1)" } ] }
JSON
# 3. The installed app, started by hand with the stand-in (quit it first, off and lid open: CLAUDE.md § Rules)
KOFFEELID_UPDATE_FEED=file:///tmp/latest.json /Applications/KoffeeLid.app/Contents/MacOS/KoffeeLid
```

The update is only accepted from a build signed by the same team as the running one, and the app replaces the
bundle it runs from: test on the installed copy, not on `DerivedData`. The helper's own log is
`~/Library/Application Support/KoffeeLid/updates/install.log`; `docs/manual-test-checklist.md` § Updates is the walk.

## Safety on this Mac

The installed app is the user's daily driver; see `docs/pitfalls.md` § Working on this Mac. Other utilities that
disable lid-close sleep drive the same kernel flag: quit them before any test that arms, disarms or clears it.
A safe pgrep is `pgrep -fl "KoffeeLid.app/Contents/MacOS/"`.

## How to add things

**A preference.** Register the default in `Preferences.init` and add the accessor (`get { d.… } set {
set("key", …) }`). If the coordinator must react, add a case in `KoffeeLidController.preferenceChanged(_:)`;
`Preferences.onChange` has exactly one subscriber, the coordinator. A Settings page binds it with
`model.binding(\.key)`, which announces the change to SwiftUI itself (`SettingsModel`).

**A user-visible string.** Write `L("Exact English text")`, then add the key to
`App/Resources/Localizable.xcstrings` with an `fr` stringUnit (`state: translated`), in the tone of the
existing French (macOS System Settings vocabulary). No interpolation inside `L()`: use
`String(format: L("… %d …"), …)`. App Intents titles, descriptions and dialogs are `LocalizedStringResource`
literals and use the same catalog. App name + version strings are not localized. Edit the catalog **in place**;
renaming a key means renaming it where `L("…")` is called and in the catalog's key, nothing else. Check
coverage: `grep -rhoE 'L\("[^"]+"\)' App/Sources | sort -u` against the catalog's keys. An
untranslated key is a build warning.

**A settings control.** Start with the `macos-building-settings-pages` skill
(`~/.claude/skills/macos-building-settings-pages/SKILL.md`): it holds the window's structure, its numbers and how its
words are written, in both languages. The window is `SettingsWindow` (an `NSToolbar` over one
`NSHostingController`); a page is a SwiftUI `Settings…Page` built only from the kit in `SettingsKit.swift`
(`SettingsPage`, `SettingsGroup`, `ToggleRow`, `SegmentedRow`, `SliderRow`, `PopUpRow`, `StatusRow`,
`ButtonRow`); `SettingsModel` gives the bindings onto `Preferences` and the polled states. Pick the page by
subject and the group by what the control governs; a control that depends on a switch sits under it with
`enabled:`. A rule about a state's colour goes in `SettingsStatus` (Core, tested); the Updates group's rules
are `UpdatePanel` (Core, tested). How it looks or reads is judged by the owner in the running app, never by
the agent. `SettingsWordsTests` reads every `L("…")` key of the window's `Settings…` and `Health…` files
against the catalog: French present, no long dash, a key's symbol before its name.

**A Health page line.** Start with the skill's *The Health page*: a line is either a check (something that has
to be in place or running for KoffeeLid to work: green, orange or red, never a preference) or a reading (blue,
at most eight), and a line that does neither job does not go on the page. It is decided in Core: a fact in
`HealthFacts` (a plain value, nil while unread); a check is a case in `HealthItemID` and its line in
`HealthReport.checks(for:)`, with its level from a `HealthRules` rule (red only for what stops KoffeeLid keeping a
closed Mac awake, or doing it safely; a missing grant through `HealthRules.grant`), its `HealthWord`, its
`HealthDetail` and its `HealthFix`; a reading is a case in `HealthReadingID` and its line in
`HealthReport.readings(for:)` with its `HealthValue`. A check that has nothing to say while it is fine (the
lid-sleep flag, the crashes) is a line only while it is wrong. `HealthTests` holds the worst case to
`HealthLimits`: thirteen checks, eight readings. The words go in `HealthWords` (`HealthWords.swift`) with their French
in the catalog. The fact is read where it lives: a grant or anything else the window polls from
`SettingsModel`; KoffeeLid's own state as a read-only property of the coordinator, read as the page draws;
anything else in `HealthCheck.read()`, off the main thread, never on a timer.

**A permission or a hook row.** Start with the `macos-building-onboarding` skill: it holds the rules below and the
traps behind them. Add a case to `SettingsGrant` (Core) and say in `isRequired` whether KoffeeLid cannot keep a
closed Mac awake safely without it: that is the onboarding's ⚠︎ (`PermissionItem.required` reads it) and the
colour of the missing grant on every page (red when required, orange otherwise, `SettingsStatus`); then its line
in the Health table (`HealthReport.checks`, within `HealthLimits.checks`) and a `PermissionItem` to `PermissionCatalog.items` or `HookCatalog.items`:
its `id`, title, why, a synchronous `granted` closure (cache asynchronous state the way notifications do),
button title and an action
that calls `done` when the state may have changed. The onboarding lists it from the catalog; the Settings page
that owns it adds its `StatusRow`, and its `ButtonRow` shown only while it is missing. Four rules the row has
to keep, each of which was once broken:

- **The title is what System Settings calls the switch**, quoted from the system's own tables, not the pane it
  sits in and not the API (`macOS.md` § Permissions has the mapping and where each name comes from).
- **`granted` reads and never asks**: the preflight or check call, never the paired request call, which also
  prompts and would do so on every 2 s tick of both windows.
- **The action asks macOS and nothing else.** No System Settings pane beside the dialog, and never branching on
  a request call's result, which is the state before the user has answered.
- **Set `mayOpen` to System Settings** for any macOS grant, and `returnsFocus` only for a flow that puts up its
  own dialog and waits for it. Those two decide who is in front afterwards; `pitfalls.md` § Windows and
  permission grants says what goes wrong with either.

**A block reason.** Add the case to `ArmBlockReason` (Core, with tests), handle it in
`KoffeeLidController.notifyBlocked(_:)` and `describe(_:)` (exhaustive switches), add the notification text.

**A CLI / URL verb.** Add the case to `DeepLink` (Core, test the spelling in `SmallPoliciesTests`), handle it in
`KoffeeLidController.perform(_:source:)`, add an App Intent if Shortcuts should have it, update
`CommandLineClient.usage`.

**Core logic.** Test first in `Tests/KoffeeLidCoreTests`, inject `now:` instead of calling `Date()`, Foundation
only.

**An effect tunable.** In this order: the field in `EffectParameters` (default in `default`, range in
`clamped()`, `decodeIfPresent … ?? Self.default.x` in `init(from:)` so stored settings keep decoding); its tests
in `EffectParametersTests`; the maths in `PlaneRemap` with tests in `PlaneRemapTests`; the same maths in
`PlaneShader.source` and the value in `PlaneUniforms` (field order must match the MSL `Uniforms` struct); a
`SliderRow` in `SettingsLidEffectPage` with its `fr` string; the defaults row in
`docs/functional.md` and the Reset item in `docs/manual-test-checklist.md`. Then check the shader offline.

**Tuning the effect's look without the lid.** The plane is `PlaneRemap` plus four Gaussian levels, so a CPU
render of the same formulas shows what the shader draws: blur a still with `CIGaussianBlur` at σ = 2, 6, 16,
40 × height/1000, then per display pixel apply `remap`, `coverage`, `shade` and the four-level blend at a few
fold angles and compare. One 1440 × 900 render takes about a second with `swiftc -O`.

**Testing the activity feature.** Set `KOFFEELID_DISABLE_ACTIVITY=1` in a Debug app's environment: it shares
UserDefaults and the activity journal with the installed app. Fake one Claude Code turn:
`echo '{"hook_event_name":"UserPromptSubmit","session_id":"fake"}' | /Applications/KoffeeLid.app/Contents/MacOS/KoffeeLidHook hook claude`
(arms if the activity switch is on; the fake event carries no pid, so only a matching `Stop` or staleness ends
it; `hook` with no agent word writes nothing), or one Codex turn with `… KoffeeLidHook hook codex` (ended by a `Stop`, an `Interrupt` or staleness), or
one Copilot turn with
`echo '{"sessionId":"fake"}' | COPILOT_HOME=/tmp/kl-nowhere /Applications/KoffeeLid.app/Contents/MacOS/KoffeeLidHook hook copilot userPromptSubmitted`
then `… hook copilot agentStop` (the event name is Copilot's own, in `args`, not the payload; `COPILOT_HOME`
points at a directory with no `session-state` so the fake session is kept rather than dropped as a
subagent's — `docs/manual-test-checklist.md` § Auto-arm on activity), or one OpenCode turn with `echo
'{"hook_event_name":"session.execution.started","session_id":"fake","opencode_pid":1}' | …
KoffeeLidHook hook opencode`.
Run `koffeelid install-hooks` and `install-hooks codex|copilot|opencode` only from `/Applications/KoffeeLid.app`:
they write the absolute path of the binary that ran them, and Codex's trust hash covers that path. To see what Codex
makes of the hooks without a turn: `codex app-server` on stdio, send `initialize` then `hooks/list`, and read
each entry's `currentHash` and `trustStatus` (`docs/macOS.md` § Codex). The timings in `ActivityConstants`
were sized from recorded Claude Code sessions; change them only against new recordings.

**A collaborator.** One file, one system API, closures back to the coordinator (`onX`), an `onLog` closure if
it can fail, a `deinit` that tears down any C callback holding an unretained `self`. Wire it in
`KoffeeLidController.start()` and tear it down in `shutdown()`. It calls back on the main thread.

## Icons

The menu-bar glyph and the app icon are two separate pieces of artwork of the same mug. They are not
generated from each other: a change to one is a change to one.

**The menu-bar glyph** is `App/Sources/MugShape.swift`, whose path constants are the `d` attributes of
`App/Resources/Glyphs/mug-off.svg`, `mug-armed.svg`, `mug-caffeinate.svg` (viewBox 325 × 244, even-odd fill):
the shared `cup`, one eye string per armed state, and the `liquid` ellipse in every state but off. To change
it: edit the SVGs, paste the new `d` strings into `MugShape` (the parser handles M L H V C A Z), update
`MugShape.box` if the cup bounds moved, and rebuild. Glyph size and vertical offset live in
`StatusItemController.mugImage` (22 pt wide, template image). The auto-armed cup has no artwork of its own:
the bar tints a template image in a colour it derives from the wallpaper, which nothing else can reproduce, so
the cup stays a template image: `StatusItemController.badgedMugImage` is the armed cup, at `mugImage`'s size,
with a hole cut where each badge goes (`MugShape.badgeFrames`, `cutBadgeHole`; the badge size, step, knock-out,
overhang and drop are the constants beside it). The icons themselves, which carry colour, are a second image
(`badgesImage`, `MugShape.drawBadges`) in a view laid over the button on the image's own rect (`layoutBadges`,
run at every render and every change of the button's frame), which lets clicks through. The item keeps the
plain cup's size, so the cup never moves: the badges overflow it, to the right and below, into the item's own
margin and the bar's. Every armed cup wears the badges (`shownBadgeCount`): `badgedMugImage` cuts their holes
in the armed or the round-eyed cup alike. The charger's bolt (`chargerBadge`, a template image) is a third
layer, its own view laid after the badges' (`boltView`), at `chargerOrigin`: off the cup's top-right corner,
above the handle, clear of the cup by about 1.35 pt, nothing cut in the cup. Two badges stay clear of it; under
it the badges image has the bolt's outline cut, grown by the knock-out (`badgesImage(_:boltCut:)`), so a third
badge stacks behind it. The icons come from `ActivityIcons` (the system's icon for the app, cropped to its rounded square so it fills the
badge, cached per app), the apps from `ActivityBadge` in Core.

**The app icon** is `App/Resources/AppIcon.icon`, an Icon Composer document (Xcode ships Icon Composer.app
under Xcode › Open Developer Tool). It holds `icon.json` and three 1024 × 1024 layers in `Assets/`:
`0_background.png` (the espresso gradient), `1_coffee.svg` (the coffee surface, `#9A5A2E`) and `2_cup.svg`
(the armed cup in `#FFF4E6`, `glass: true`, opacity 0.85, its rim, handle and eyes even-odd holes). The
group carries a neutral shadow at 0.5 and translucency 0.3. `actool` compiles it into `Assets.car` as a
layer stack plus pre-rendered sizes and an `AppIcon.icns` fallback, so macOS 26 and later draw it with the
system mask, shadow and specular glass while older systems get the flat rendering.

`project.yml` reaches it as **one file reference**, not as the four files inside: `App/Resources` excludes
`AppIcon.icon`, and a second `sources` entry adds `App/Resources/AppIcon.icon` with `type: file`. Without
that, XcodeGen walks into the directory, `actool` never sees a document, and the app ships with no icon.
`ASSETCATALOG_COMPILER_APPICON_NAME` is `AppIcon`, matching the bundle's base name.

To change it: edit the layers in Icon Composer (or replace the files), `script/bootstrap.sh` only if the set
of files changed, then rebuild. To refresh the README image, take the 256 px rendering out of the built app:

```bash
iconutil -c iconset DerivedData/Build/Products/Debug/KoffeeLid.app/Contents/Resources/AppIcon.icns -o /tmp/AppIcon.iconset
cp /tmp/AppIcon.iconset/icon_128x128@2x.png docs/assets/icon.png
```

## Release checklist

The release itself is one command, `script/publish.sh <patch|minor|major> --notes=<file>`. The list is what to have done
before running it.

1. `swift test` green, `xcodebuild` warning-free; adjust the README test badge if the count changed.
2. The code and the documents describe the same app, and the commit is made and pushed. `script/publish.sh`
   refuses on a dirty tree before it does anything else, because that is not this script's to resolve.
3. `script/install.sh`, approve Login Items and grant Screen Recording if asked, quit and reopen.
4. Walk `docs/manual-test-checklist.md` with any other lid-sleep utility quit.
5. Read every commit since the last tag and write the release notes from them, for the people who install
   the app (skill `macos-publish-release`, *Release notes*), in a file outside the repository.
6. Decide the level — patch for a fix, minor for a new feature, major for a breaking change — and run
   `script/publish.sh <level> --notes=<file>`. It computes the new version and refuses if that tag already exists, then
   bumps the version by that level, commits and pushes the bump, builds the notarized image, tags, pushes,
   creates the GitHub release with the image attached. It installs the same bundle in `/Applications` only
   with `--install`, passed only when the owner asks for it; otherwise the installed copy finds the release
   and installs it itself.
   Nothing is left to commit afterward: the version bump was already committed and pushed before the build
   started.

The version is not chosen ad hoc: `script/version.sh` holds it, and `script/publish.sh` is the only thing
that ever moves it — by the level asked for, committed and pushed before it builds, never bumped again
afterward.

The installed copies update themselves from that release, which holds it to a contract: a tag that parses as a
version, one asset whose name ends in `.dmg` with `KoffeeLid.app` at the image's root, a
`CFBundleShortVersionString` strictly newer than the versions it replaces, and a signature from the same team
as theirs.

One-time setup, by the Wooflab team's Account Holder, which `script/release.sh` refuses without: the Developer
ID Application certificate in the keychain, and
`xcrun notarytool store-credentials wooflab-notary --key <AuthKey_XXXX.p8> --key-id <KEY_ID> --issuer <ISSUER_ID>`.

## Known limitations

- The effect's stream needs 150–300 ms to start; the still image bridges the gap, so a very fast slam shows the
  plane only for its last part. Capture is capped at 2560 px on the long side.
- The lock on reopen relies on the private `SACLockScreenImmediate`; if it disappears the app notifies and gives
  up after five retries.
- macOS runs the Globe key's "Press 🌐 key to" action on release when nothing else was pressed; set it to
  Do Nothing if the emoji picker appears after the gesture.
- The shortcuts are fixed at ⌃⌥⌘L and ⌃⌥⌘K; Settings only switches each on or off. `hotKeyCode`,
  `hotKeyModifiers`, `caffeinateHotKeyCode` and `caffeinateHotKeyModifiers` are read by `HotKeyController` and
  can be changed with `defaults write`.
- `/usr/local/bin` is usually root-owned, so `script/install.sh` prints the `sudo` one-liner for the `koffeelid`
  wrapper instead of writing it. The wrapper is a zsh `exec` of the bundle binary.
- Without the sudoers rule every arm logs `sleep lock unavailable` and only the dark-wake hold protects a closed
  Mac from a charger or display change. While the lock is on, idle sleep and the Apple menu's Sleep are off too.
