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
`-appearance light|dark`, `-coverLab`, `-runtimeProbe write|read`.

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

## Not verified / known gaps

- `JobRunner` has only run against mocked streams, not a real make (avoided spending on one).
- Only the iOS 27 simulator; nothing ran on iOS 18 or a device.
- The zoom transition was not observed frame by frame (screenshots are taken after it settles).
- `JobRunner.cancel()` only stops listening; there is no server cancel endpoint, so a
  cancelled make can still complete server-side (quota is charged on done).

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
- Container-level `.accessibilityIdentifier` in SwiftUI overwrites children's identifiers.

## Phase 2 entry points

- `Router` (`App/Router.swift`): `presentWorkbench(prefill:)`, `presentChange(for:prefill:)`,
  `presentPaywall(reason:)`, `presentSettings()`, `play(_:)`, `closePlayer()`.
  `Router.sheet` is shown by whichever layer is on top (Shelf root or Player).
- `SheetHost` and the placeholder views in `Screens/Phase2/Phase2Placeholders.swift`
  (Workbench + Build, Change sheet + Takes, Paywall, Onboarding) are marked `// PHASE2`.
  Replace the views; keep `SheetHost` routing.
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
- `AppModel.shareLink(_:)` is a stub (toast). `APIClient.share(html:meta:)` exists (Pro-only, 402 for free).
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
