# Curio iOS — notes

## Build and test

```sh
cd apps/ios
xcodegen generate            # also runs scripts/postgen.sh (StoreKit config → Test action)
xcodebuild test -project Curio.xcodeproj -scheme Curio \
  -destination 'id=F64F063A-68F8-4471-BD0F-EDFF726A3E26' \
  -derivedDataPath /tmp/curio-dd           # never a path inside ~/Documents (TCC hang)
node ../../shared/cover/test.mjs           # cover.js fixtures in node
node ../../shared/cover/contact-sheet.mjs  # every pattern family → /tmp/curio-covers/sheet.png
node scripts/make-icon.mjs                 # re-render the app icon
```

`Curio.xcodeproj` is generated and gitignored; `project.yml` is the source of truth.
Screenshots from `ScreenshotTests` land in `/tmp/curio-shots/` (and as XCTAttachments).

Launch arguments (DEBUG): `-resetState`, `-seedFixtures` (dev fixtures as user curios),
`-seedBroken` (a curio that throws, for the Fix-it chip), `-skipOnboarding`,
`-appearance light|dark`, `-coverLab`, `-runtimeProbe write|read`,
`-debugTier free|pro|none` (x-curio-debug-tier; outranks a StoreKit entitlement on the server),
`-apiBase http://…`, `-demoAPI` (in-process canned API, see below) with `-demoBuildSeconds N`
and `-demoFreeMakes N`.

### Test tiers (nothing spends unless asked)

- `CurioTests` (unit) and `ScreenshotTests` / `PlayerTests` / `ShelfActionsTests` run on `-demoAPI`:
  `Services/DemoAPI.swift` answers make/change/jobs/cancel/share/account in-process with timed
  SSE shaped like the Worker's. Hermetic, no network.
- `FlowTests` (purchase gate → StoreKit → make continues; Home mid-build; kill + relaunch mid-build)
  need the mock stack and skip without it:
  `node services/api/scripts/mock-anthropic.mjs 8790 40 &` and
  `npx wrangler dev --port 8788 --var ANTHROPIC_BASE_URL:http://127.0.0.1:8790 --var ALLOW_DEBUG_TIER:true --var ALLOW_UNVERIFIED_ENTITLEMENTS:true --var FREE_MAKES:0 --persist-to /tmp/curio-mock-persist`.
- `LiveE2ETests` spends 2 real generations (make + change) and only runs with
  `TEST_RUNNER_CURIO_LIVE=1`; `TEST_RUNNER_CURIO_LIVE_BASE=http://localhost:8788` rehearses it on the mock.
- StoreKit test transactions outlive the app (storekitd keeps them). UI tests clear them with
  `SKTestSession.clearTransactions()` from the runner (`StoreKitReset`), which does reach the app.

## Verify-first results (brief §3) — 2026-12-11, iOS 27.0 simulator, iPhone 18 Pro

Checked with `RuntimeProbeView` (Settings → Debug → Runtime probe, or `-runtimeProbe`),
automated in `CurioUITests/RuntimeProbeUITests` (passes).

**(a) localStorage per curio origin + persistence across relaunch: works. No fallback needed.**
- `curio-app://probe-a` and `curio-app://probe-b` report distinct `location.origin`s.
- B does not see A's value; A reads its own value back after B wrote.
- After `terminate` + relaunch (no `-resetState`), both values are still there
  (`a.persisted == a.written`, `b.persisted == b.written`).
- So `WKWebsiteDataStore(forIdentifier:)` per curio is not used. Hosts are lowercased UUIDs.
- Deleting a curio purges website-data records whose display name contains its host
  (best effort; WebKit's record naming for custom schemes isn't documented).
  "Clear all data" removes all website data.

**(b) CSP response header on scheme-handler responses: honoured. No fallback needed.**
- Page served with the CSP header: `fetch('https://example.com', {mode:'no-cors'})` →
  rejected ("Load failed"); `new Image().src = 'https://…'` → `error`;
  2 `securitypolicyviolation` events.
- Control page served *without* the header (same handler): fetch → `ok:opaque`,
  image → `loaded`, 0 violations. So the header is what blocks, not ATS or CORS.
- The response must be an `HTTPURLResponse`; a plain `URLResponse` carries no headers.
- No `<meta http-equiv>` CSP and no `WKContentRuleList` are installed.

## Also verified (2026-12-11)

- Player: ✕, ✎, top-edge close and "mid-screen swipe stays in the game" all checked *after*
  the game starts (`PlayerTests`). "Fix it" opens the Change sheet prefilled with the error;
  restoring take 1 from the sheet reloads the web view and clears the chip; thumbnails were
  written for both takes (`take-1.png`, `take-2.png`, 720×1566).
- Navigation lockdown: https and another curio's origin are cancelled, `window.open` returns null
  (`RuntimeTests.testNavigationLockdown`).
- Shelf menu: Duplicate (toast), Rename (alert), Export HTML (share sheet), Delete (confirm)
  (`ShelfActionsTests`).
- StoreKit: products, free-week intro and a purchase → Pro with a 3-part JWS (`PurchaseTests`);
  the local Worker accepted that JWS and `/v1/account` returned Pro.
- Bricolage loads as `BricolageGrotesque-96ptExtraBold_Regular`; the wght/wdth axes respond
  (`TypographyTests`).
- Release sim build: no warnings, `CurioAPIBase = https://api.curio.invalid`, no `DevFixtures`.
- Live API shapes: empty-prompt make → 400 SSE `error`; unknown job → 404 SSE `error`.

## Phase 2 verified (2026-12-11)

- Real make + change through the UI against the live-key Worker (`LiveE2ETests`): "Keeper's Light",
  meta at 25s, done at 1:38, auto-zoom into the Player; change "Gentler first 20 seconds and a bigger
  score" landed as take 2 with the Undo slip; take 1 restored from the Takes list.
- Free gate → paywall → StoreKit test purchase (real confirmation sheet) → the blocked make started
  by itself and landed (real Worker, mock model).
- Home for 25s mid-build → back → still on Build → landed. Killed mid-build → relaunch → printing
  tile on the shelf → landed in the cabinet.
- `POST /v1/jobs/:id/cancel` from `JobRunner.cancel()`, including a cancel before the `job` event
  (the stream is kept just long enough to learn the id) and a resumable (dropped) job.

## Not verified / known gaps

- Only the iOS 27 simulator; nothing ran on iOS 18 or a device.
- The zoom transition was not observed frame by frame (screenshots are taken after it settles).
- A background build only "survives" as long as iOS keeps the app's background task; after that the
  stream drops (shown as Reconnecting) and resumes on foreground. Not tested past 25s in background.

## Things learned the hard way

- **SwiftUI views layered over a WKWebView in a ZStack don't get taps.** WebKit took them.
  The player chrome (✕/✎ capsule, "Something broke · Fix it" chip) is therefore UIKit:
  `PlayerSurface` puts content-sized `UIHostingController` views above the web view.
- **Native gestures attached to the web view die once a game calls `preventDefault()`**
  (WebKit's deferring gesture recognizers). The top-edge close pan is attached to the window,
  begins only within `safeAreaInsets.top + 28pt`, never cancels touches, and is removed
  when the player disappears. The Dynamic Island itself belongs to the system.
- The zoom transition's interactive dismiss is off (`interactiveDismissDisabled`), so a
  vertical swipe inside a game never closes the player (UI-tested after the game starts).
- With the status bar hidden, the capsule sits in the band beside the Dynamic Island
  (centered on it), so it doesn't cover the game's HUD, which games keep below the safe area.
- XcodeGen writes the StoreKit config only into LaunchAction; `postgen.sh` copies it to the
  end of TestAction. Unit tests use `SKTestSession(contentsOf:)` on the same file. The
  first hand-written `.storekit` (with `_storefront`/`_locale`/`numberOfPeriods`) loaded but
  returned no products; the current minimal format works.
- `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` for the app; data types used off-main are
  marked `nonisolated`. Test targets use `nonisolated` default isolation.
- Container-level `.accessibilityIdentifier` in SwiftUI overwrites children's identifiers
  (it hid the paywall's pinned CTA from UI tests until removed).
- `UIColor(light:dark:)` providers run on SwiftUI's async render thread for animating views
  (TimelineView); main-actor-isolated closures there crash with `dispatch_assert_queue`.
  The colour helpers are `nonisolated`.
- The StoreKit confirmation sheet fires `onDisappear` on the view under it. The paywall's
  swipe-to-close handling ignores it while a purchase/restore is in flight.
- `.gitignore`'s `build/` matches `Build/` on a case-insensitive disk: the Build screen lives in
  `Screens/Printing/`.
- An XCUITest tap uses the element's activation point; the Make bar's was derived from its
  placeholder text (5pt from the top edge) and sometimes missed. It's pinned to the centre.

## Navigation and screens

- `Router` (`App/Router.swift`): `presentWorkbench(prefill:)`, `presentChange(for:prefill:autoSend:)`,
  `presentPaywall(reason:)`, `presentSettings()`, `play(_:)`, `dismissSheetThenPlay(_:)` (Build →
  Player: the Player opens from the sheet's `onDismiss`), `closePlayer()`.
  `Router.sheet` is shown by whichever layer is on top (Shelf root or Player); `SheetHost` routes it.
- Screens: `Workbench/` (editor + idea deck), `Printing/` (Build screen, printing cover, step log),
  `Change/` (Change sheet + Takes), `Paywall/`, `Onboarding/`.
- `AppModel.make(_:)` / `change(_:instruction:)` gate on the account (free with none left → paywall);
  `AppModel.blocked` remembers what the paywall interrupted and `purchaseCompleted()` resumes it.
- A change that lands in the curio being played sets `AppModel.landedTake`; the Player shows it as
  a UIKit-hosted "TAKE n · summary · Undo" slip (a SwiftUI toast over the web view can't take taps).
- `JobRunner` (`Services/JobRunner.swift`): `startMake(prompt:)`, `startChange(curioID:instruction:)`,
  `cancel()`, `dismiss()`, `resumeIfNeeded()`. Observe `jobs.state: JobRunner.State?`:
  `kind`, `input`, `stage` (.connecting/.thinking/.writing/.finishing/.done/.failed),
  `meta` (title/tagline/kind/cover as soon as `meta` lands), `steps`, `chars`, `progress`
  (eased, capped at 0.92 until done), `startedAt`/`finishedAt`, `summary`, `take`,
  `curioID` (target, or the new curio after a make), `failure` (`JobFailure.code`:
  paywall/quota/refused/bad_request/upstream/too_large/unreachable/expired/unknown).
  On `.done` the curio/take is already in the store; navigate with `router.play(id)`.
  `jobs.onFinish` is used by AppModel for haptics + the "TAKE n — summary" toast.
- `CoverView(spec:title:reveal:)`: `reveal` 0…1 draws primitives progressively, for the
  Build screen's "printing" cover.
- `AppModel.shareLink(_:)`: `POST /v1/share` (Pro; a free account gets the paywall, and the share
  continues after a purchase), then the system share sheet with the URL.
- `AppSettings.hasOnboarded` gates the onboarding cover in `RootView`.

## API notes (from the Worker agent)

- Pre-job errors (paywall/quota/bad input) are HTTP 4xx with a single SSE `error` event and
  no `job` event; `APIClient.failure(from:)` parses that, JSON `{code,message}` and
  `{error:{…}}`.
- Pro `/v1/account`: `makesLeft:null, changesLeft:null, dailyLeft:n` — Settings shows
  "Left today" for Pro.
- `done` may carry `mode` (patch | full | patch-then-full); decoded, unused.
- `/v1/jobs/:id` 404s for another device; a 404 on resume clears the pending job (`.expired`).

## Starters

`toybox/starters/<slug>/{index.html,curio.json}` is rsynced into the bundle at build time
(`Starters/`); DEBUG builds also bundle `dev-fixtures/` (`DevFixtures/`) and fall back to them
only when `Starters/` is empty. Starter ids are derived from the slug (stable across restores,
so saved scores survive). Starter `curio.json` nests the meta (`{"meta":{…},"prompt","createdAt"}`);
dev fixtures are flat; both are read. Deleted starters stay deleted until
Settings → "Restore starter curios".
