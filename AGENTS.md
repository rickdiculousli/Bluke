# Working in Bluke

Bluke is an Android app (Kotlin, Jetpack Compose, single `:app` module) that registers the phone as a Bluetooth HID device: keyboard, touchpad, gamepad and multimedia remote. It is a personal fork of `arnav-kr/Bluke`; nothing goes upstream. `README.md` holds requirements and the host behaviors that shape the code; read it before touching the Bluetooth layer.

## Commands

```bash
./gradlew assembleDebug                 # debug APK
./gradlew installDebug                  # install on a USB-debugging device
./gradlew fastTest                      # inner loop: debug unit tests minus Robolectric classes
./gradlew testDebugUnitTest             # full unit suite, Robolectric and screenshots included; run before pushing
./gradlew testDebugUnitTest --tests 'dev.arnv.bluke.bluetooth.HidLifecycleTest'   # one class (also works with fastTest)
./gradlew recordRoborazziDebug          # re-record screenshot baselines after an intended UI change
./gradlew verifyRoborazziDebug          # fail on screenshot drift
sh deploy/deploy.sh --notes "Summary"   # build debug APK, publish to Helm on k16, notify phone
adb logcat -s BlukeHID BlukeLifecycle   # live HID and lifecycle logs from a device
```

- `fastTest` excludes any test class annotated `@RunWith(RobolectricTestRunner::class)`, found by scanning `app/src/test` sources. A new test that needs Android framework classes must carry that annotation, or `fastTest` runs it and fails.
- Screenshot baselines are committed under `app/src/test/screenshots/`; each test passes its own `filePath` to `captureRoboImage`. For light, dark and font-scale captures of one screen, call `captureMatrix` (`app/src/test/java/dev/arnv/bluke/testing/ScreenshotMatrix.kt`) rather than writing the loop again.
- Compose UI tests with `mainClock.autoAdvance = false`:
  - State written from a touch handler doesn't recompose until `Snapshot.sendApplyNotifications()` runs, so call it before asserting.
  - A failed node lookup in a large tree, such as `performScrollTo`, prints the whole semantics tree and can run for minutes. That is a failed lookup, not a hang.
- There is no lint or formatter task beyond the Android Gradle Plugin defaults. Code style is Kotlin `official`.
- Release builds sign from `KEYSTORE_PATH`, `STORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD` (or `local.properties`).

## Testing

- `verify` (`sh tools/verify-changed.sh`) scopes checks to files changed against `origin/main` (fallback `main`):
  - Pure non-UI Kotlin or unit test edits under `app/` run `./gradlew --no-daemon -q fastTest`.
  - UI, Compose, resources, assets, manifest, screenshots, activities, Gradle/build files, Robolectric tests, or deleted files under `app/` run `./gradlew --no-daemon -q assembleDebug testDebugUnitTest verifyRoborazziDebug`.
  - Changes under `companion/` run `(cd companion && mise exec rust@1.99.0 -- cargo test --workspace --features bluke-mirror/rig)`.
  - Changes outside Android and `companion/` skip both and exit 0.
  - Clean `main`, a missing base ref, or edits to `tools/verify-changed.sh` run the full Android and `companion/` suites.
- `verify-full` runs the full Android and `companion/` suites unconditionally (used for L-sized changes or explicit full runs).
- Run `sh tools/test_verify_changed.sh` after changing `tools/verify-changed.sh`.

## Deploy

Landing a change that touches the Android app (`app/` or top-level Gradle files) is finished only once the new debug APK is published to Helm on `k16` (`~/repos/helm/docs/APK-PUBLISHING.md`). After the commit is on `main`:

1. Bring the main checkout to `main` (`git -C ~/repos/Bluke pull --ff-only`, on `main` with a clean tree; otherwise report it and stop).
2. Run `sh ~/repos/Bluke/deploy/deploy.sh --notes "<short plain-words summary>"`. It builds `app-debug.apk`, publishes it under `bluke` as `<versionName>-debug.<short-sha>` with a Web Push notification (`--notify`), and checks that `https://k16.tail227c11.ts.net:8443/api/apks` serves it.

A failed deploy is a failed change: fix it or report the block with the script's output; never leave APK publishing as an operator step. Changes that touch only docs, specs, `.bmesh/`, `tools/`, or `companion/` skip the APK publish. A change to `companion/` (`bluke-mirror`) also needs `cargo build --release -p bluke-mirror` on `ricks-macbook`, which `k16` can't reach: name that in the closing line as waiting on the operator. When an APK was deployed, name the published version, commit, and `https://k16.tail227c11.ts.net:8443/#/box/apks` in the closing line.

## End-to-end HID rig

`tools/hid-rig/run.sh` boots a headless Android emulator (wiped each boot), installs the debug APK, and runs `rig.py`: Google's Bumble stack plays the computer on the emulator's virtual Bluetooth controller (netsim), pairs with Bluke, and checks the exact bytes of keyboard, mouse, consumer, LED and every gamepad profile's reports, that all profiles advertise one descriptor, and disconnect/reconnect. `KEEP_EMULATOR=1` leaves the emulator up; a run against an already-running emulator reuses it.

- The rigs run as the `rig` routine kind (`bmesh routine run rig`): this rig, then the Mirror rig (`tools/mirror-rig/run.sh`). Verify doesn't run them.
  - A lead runs `rig` after its last commit (spec `done`, review fixes) and before `bmesh land`. Land requires a kind only when the landed tree has a result for it, so a commit after the run drops the rig. Check that land's `required:` line names `rig` and the `Verified:` trailer has a `rig ok` entry.
  - A recorded result answers every repeat run of the same tree. For a failure you've judged a flake, run `bmesh routine run rig --rerun`, and file the flake as a bug.
  - Commits that reach `main` without a lead's land run no rig: a coordinator's or operator's direct commit, `spec set --land`, and scaffold commits.
  - Mid-build, run a rig only after touching the descriptor, report encoding, connection or Mirror code, and only through its `run.sh`, which holds the one-emulator lock.
- The expected bytes in `rig.py` are written out by hand on purpose, independent of the Kotlin encoders. A deliberate encoding change updates both.
- The rig drives the app through `app/src/debug/.../debug/RigReceiver.kt`, a debug-only receiver guarded by the `DUMP` permission so only `adb` can reach it: `adb shell am broadcast -f 32 -a dev.arnv.bluke.debug.RIG -p dev.arnv.bluke --es cmd state`; its commands are the `when` branches in that file. Add a command there when a new check needs one.
- First pairing shows Android's consent prompt; the rig taps Pair through `uiautomator`, as a person would.
- It proves Bluke against a spec-following host, not against Windows, Linux, Android or macOS hosts; their quirks still need a real host and phone.
- Needs emulator hardware acceleration: Hypervisor.framework on the Mac, read/write on `/dev/kvm` on Linux.

## Architecture

**One manager owns Bluetooth.** `BlukeApplication` lazily creates a single `BluetoothKeyboardManager` (`bluetooth/BluetoothKeyboardManager.kt`), shared by every activity. It binds the `BluetoothHidDevice` proxy, registers the HID app with SDP settings, tracks the connected host, scans and pairs, and sends reports. UI reads its `StateFlow`s (`serviceState`, `connectedDevice`, `lifecycleState`, lock-key LEDs, device lists) and calls `sendKey`, `sendMouseReport`, `sendGamepadReport`, `sendConsumerControl`. `HomeViewModel` folds those flows into `HomeUiState`.

**Threading.** Bluetooth callbacks and registration commands are serialized on the `bt-manager-scheduler` executor; reports go out on a separate `bt-report-sender` executor. A report is dropped if the connection epoch, HID proxy or host changed between submit and send. Connection selection is guarded by `connectionSelectionLock`.

**Policy is pulled out into small testable files.** The manager is too framework-bound to unit test, so decisions live in pure functions and coordinators beside it in `bluetooth/`, tested in `app/src/test/.../bluetooth/`:
- `HidRegistrationCoordinator` and `HidConnectionCoordinator` sit behind `BluetoothRegistrationFacade` and `BluetoothConnectionFacade`, so retries, timeouts and teardown are tested without Android Bluetooth.
- `HidLifecycle.kt` has the lifecycle states, failure kinds, `RetryPolicy`, and the rule for when a failure means the firmware lacks a usable HID Device role (the terminal `ProfileNotSupported` state).
- `HidSessionPolicy.kt` and `LatestRequestProcessor` cover incoming-host adoption and latest-wins request handling.
- UI-side policies follow the same pattern in `ui/*Policy.kt`.

When adding behavior to the manager, put the decision in one of these pure units and test it there.

**One shared HID descriptor.** `SHARED_HID_DESCRIPTOR` in `GamepadDescriptor.kt` declares every input kind under report IDs: 1 keyboard (with LED output), 2 mouse/touchpad, 3 gamepad, 4 consumer controls. All gamepad profiles (Native, Android, Web) advertise this same descriptor; switching profile only changes the bytes `buildGamepadReport` writes (`GamepadReport.kt`), never the descriptor, because hosts cache it per pairing. If you change the descriptor itself, bump `CURRENT_HID_DESCRIPTOR_REVISION` in `HidDescriptorRevision.kt`; that makes the home screen tell existing users to unpair and re-pair.

**Foreground service.** `BluetoothSessionService` is a connected-device foreground service that exists only to stop Android unregistering the HID app when the UI is backgrounded. It stops itself when `shouldKeepBluetoothSession` turns false (app hidden, no host, nothing pending). App visibility comes from activity counting in `BlukeApplication`, not from `MainActivity`.

**UI.** Each settings screen is its own `ComponentActivity` (all declared in `AndroidManifest.xml`); the main input surfaces (`KeyboardView`, `TouchpadView`, `GamepadView`, `MediaPresentationView`) are Compose views in `ui/`, chosen by `InputMode` in `InputSurface.kt`, which `HomeScreen` calls once. The keyboard surface's toolbar, key handling and state live in `KeyboardSurface.kt`; `HomeScreen` remembers that state, so it outlives the surface. Settings persist in `SharedPreferences`/DataStore. Keyboard layouts send key positions, not characters (`KeyboardLayouts.kt`, `KeyboardCharacterLayouts.kt` for on-screen labels). Key-click sound packs are audio assets under `app/src/main/assets/audio/<pack>/{press,release}/` played by `sound/`.

**Diagnostics.** `DeveloperLogManager` keeps the in-app log shown in Developer options; it only records when enabled. Logs include Bluetooth MAC addresses and raw keycodes, so don't paste them into anything outward-facing.

<!-- bmesh:rules core design tests e9cb534b -->
## Engineering rules
From bmesh's rule sets `core`, `design`, `tests`. Where the rest of this file says otherwise, the rest wins. Edit them freely: `bmesh repo scaffold` keeps an edited block and marks it customized.

### core
- Make the smallest change that solves the problem. Delete what's dead before adding.
- Read the code before you change it, and say what you learned before deciding.
- When the `pick-principles` skill is installed, use it before designing, building, debugging, migrating or deleting, or briefing a builder.
- Fix the first place it went wrong, not where it showed. A guard is a fix only when the state it handles is legitimate.
- Prove it works on the real thing: run it the way a user would. Passing tests prove only what they reach.
- When two fixes have failed on the same assumption, stop and test the assumption.
- A rule you've had to state twice becomes a check or a script, not a third sentence.
- Do reversible work, then report it. Ask only what no experiment or reading can settle.
- Before trusting a number (a timing, a speedup, a count), find what limits it and rule out that it measured something else.

### design
- Name the data shape before writing logic.
- Keep the domain in one structure (a type, a table, a state machine), not in conditionals spread across files.
- Check input where it enters the system. Inside, trust your own types.
- One writer per file, branch, key or record. Remove the sharing before reaching for a lock.
- Make steps safe to run twice, so a retry after a crash ends in the same state.
- When a new API replaces an old one, move every caller and delete the old one in the same change.

### tests
- Test what callers can observe, not how the code does it. A test that breaks on a rename is testing internals.
- Test through the real entry point (the command, the package's public functions) where you can.
- A piece isn't done while no test exercises its code.
- A flaky test is a bug. Find the cause rather than retrying it away.
- Test as narrow as the phase: while changing code, the one test that covers it, by name (else its file); when a piece is done, its package or module; the whole suite once the code is final, as the repo's verify.
- Go deep as late as you can: fakes and unit tests in the loop; the real entry point when a piece is done; browsers, devices and repeated runs once, before landing.
<!-- /bmesh:rules -->

<!-- bmesh:done -->
## Definition of done
A change is done when all of these hold: the repo's verify commands pass (`export ANDROID_HOME=${ANDROID_HOME:-$HOME/Android/Sdk} JAVA_HOME=${JAVA_HOME:-$(mise where java@temurin-21)}; ./gradlew --no-daemon -q assembleDebug testDebugUnitTest verifyRoborazziDebug`, `cd companion && mise exec rust@1.99.0 -- cargo test --workspace --features bluke-mirror/rig`); a change sized M or larger (its spec's `size` as built: a change whose scope grew is sized by what it grew to, and work with no spec is sized as a spec would be (by risk, not file count: XS trivial local tweak, S contained change or small targeted edits across files, M new behavior or nontrivial refactor across modules, L architectural shift, storage/wire migration, or breaking external/cross-repo contract); at medium effort for M, high for L or larger) was reviewed once against its spec by Gemini 4 Neon in a session that didn't write it and the findings were fixed, while an XS or S change is done on verify alone; the branch is rebased onto `main` with verify re-run; it is merged fast-forward to `main` and pushed to `rickdiculousli/Bluke`. If the rebase conflicts, resolve it: read your spec and the specs that landed since you branched, make every intent hold, widen your spec if a landed one changes what yours must look like, re-validate, then merge. Stop only when the widened scope can't be met from the specs alone; then report the block with `bmesh node event blocked` and the reason. End with one line: what's done (the commit on `main`), its push state from a fresh fetch (pushed, with the commit `origin/main` is at and that it contains yours, or not pushed and why), what wasn't checked, and what, if anything, waits on the operator. Say what each thing is: the first time a message names a spec, issue, PR, commit, job or numbered item, it says in plain words what that is, with the number after it in brackets if at all, so the operator never has to look anything up. The last line is final: it reads on its own, names nothing not explained above it, and says in plain words what waits on the operator and what they'd do about it.
<!-- /bmesh:done -->

<!-- bmesh:proposals -->
## Proposals
Specs live in `docs/proposals/NNN-slug.md` (the template is `bmesh spec template`; the lifecycle is in `docs/proposals/README.md`). The build thread owns its spec's status: it sets `done` on its own branch, so the spec lands with its code; a build in flight, or blocked, is its lead's node on the mesh, never a status in git. Rejected specs stay so they aren't re-proposed. A spec the operator picks is built by a buildermesh lead (see Buildermesh below).
<!-- /bmesh:proposals -->

<!-- bmesh:mesh -->
## Buildermesh
Builds here run as nodes on a buildermesh mesh through the `bmesh` CLI: a lead owns one spec in its own worktree, executors build pieces on branches under the lead's and hand them back through the mesh, and routines run this repo's checks. The repo's routine kinds live in `.bmesh/routines/<kind>.toml` (`verify` runs `export ANDROID_HOME=${ANDROID_HOME:-$HOME/Android/Sdk} JAVA_HOME=${JAVA_HOME:-$(mise where java@temurin-21)}; ./gradlew --no-daemon -q assembleDebug testDebugUnitTest verifyRoborazziDebug`, `cd companion && mise exec rust@1.99.0 -- cargo test --workspace --features bluke-mirror/rig`; `review` asks Gemini 4 Neon, in a session that never saw the change, for findings; add a kind rather than a script when a check should be recorded). Commit before queueing a job: a job names a commit, and every result is recorded under that commit's tree hash, so a deterministic kind answers a repeat run from its record. A spec lands with its code, reading `done` in the tree that lands, and `bmesh land` rewords the landed commit to carry its proof as two trailers, `Spec: NNN` and `Verified: <entries>` (`verify ok t:<tree8>; review ok t:<tree8> m:<model>`), composed from the results a box or the operator recorded for the landed tree; a lead's `bmesh node event done` is the last word: it refuses until that commit is on `origin/main` with such a result for every entry. Every read of the approval key first shows a `bmesh:` dialog naming what it signs; a Keychain prompt about bmesh with no such dialog before it is not bmesh's, and the operator denies it.
<!-- /bmesh:mesh -->
