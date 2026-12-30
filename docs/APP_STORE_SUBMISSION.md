# App Store submission checklist — Anchorline / iOS

Single-source-of-truth for everything needed to ship the first iOS
build to TestFlight and then the App Store. Items marked **✓ done**
already exist; **→ action** items are tasks you do (mostly in Xcode or
App Store Connect — I can't drive those screens from this CLI).

## 1. Bundle + signing — ✓ done

- Bundle ID: `nl.despaankamer.ccrlogger`
- Team ID: `U8945M3R9X`
- Code signing: Automatic (Xcode-managed)
- iOS deployment target: 15.0 (Apple's current minimum is 13.0; we're
  ahead of the floor — fine)
- Encryption export compliance: `ITSAppUsesNonExemptEncryption = false`
  in `Info.plist` (no annual export form needed)

## 2. App icons — ✓ done

All 22 sizes generated under `ios/Runner/Assets.xcassets/AppIcon.appiconset/`.
`Icon-App-1024x1024@1x.png` is 8-bit RGB (no alpha channel), which is
what Apple requires for the marketing icon — alpha would auto-reject.

→ **Optional spot-check before upload**: open the 1024×1024 in Preview
and confirm it looks correct as the App Store icon (it'll appear at
that resolution on Apple's web store). Apple adds the rounded-corner
mask, so submit a square icon.

## 3. Privacy descriptions — ✓ done

The user-facing permission strings in `Info.plist`:

| Key | Value |
|---|---|
| `NSBluetoothAlwaysUsageDescription` | "Anchorline uses Bluetooth to import dive logs from your Shearwater dive computer and to print cylinder labels on a Bluetooth label printer." |
| `NSBluetoothPeripheralUsageDescription` | (same) |
| `NSLocationWhenInUseUsageDescription` | "Anchorline uses your location to record where each dive happened." |
| `NSLocationAlwaysAndWhenInUseUsageDescription` | "Anchorline uses your location to record where each dive happened. Background access is only used while a dive import is in progress so the import can complete with the screen off." |
| `NSCameraUsageDescription` | "Anchorline uses the camera to attach photos to your dives — for example, snapshots of buddy logbook pages." |
| `NSPhotoLibraryUsageDescription` | "Anchorline reads photos from your library when you attach images to a dive." |

The Bluetooth string names only Shearwater, while other brands now
import over Bluetooth too.

## 4. Privacy manifest — ✓ done (this commit)

`ios/Runner/PrivacyInfo.xcprivacy` is now in place and wired into the
Runner target via `project.pbxproj`. Required-reason API declarations
cover `UserDefaults` (CA92.1), file timestamp (C617.1), disk space
(E174.1), and system boot time (35F9.1). Collected-data declarations
cover crash data, performance data, email, user content, precise
location, photos, product interaction, and user ID — all marked
**not used for tracking**.

→ **Review before submission**: the manifest's collected-data section
makes specific claims about *why* each data type is collected. Read it
through with your privacy policy alongside and tweak if anything
overstates / understates what Anchorline actually does. The App
Privacy answers in §13 follow the manifest.

## 5. Display name — ✓ done

`CFBundleDisplayName` and `CFBundleName` are **"Anchorline"**. The
bundle ID stays `nl.despaankamer.ccrlogger` — display name and bundle
ID are independent.

## 6. Version + build number

`pubspec.yaml` holds `version: 1.2.1+51` at the time of writing. The
part before `+` becomes `CFBundleShortVersionString` (the marketing
version users see in the App Store); the part after becomes
`CFBundleVersion` (the build number). App Store Connect rejects a
build number it has already seen, so every upload needs a higher one.
How versions are bumped is in [`RELEASING.md`](RELEASING.md).

## 7. Build the IPA — → action

```bash
# Make sure everything still passes
flutter test
flutter analyze

# Clean build for release
flutter clean
flutter pub get
cd ios && pod install --repo-update && cd ..

# Build the release IPA (requires Xcode + a signing identity)
flutter build ipa --release \
  --dart-define=BUILD_CHANNEL=release --dart-define=DISTRIBUTION_CHANNEL=app_store --dart-define=APP_VERSION=<V> --dart-define=APP_BUILD=<N> --dart-define=APP_BUILD_DATE=<yyyy-MM-dd>
```

`<V>+<N>` is the `version:` in `pubspec.yaml`. The five defines label the
build (Settings → About, Sentry release); without them it reports as a
development build.

The artifact lands at `build/ios/ipa/ccrlogger.ipa`.

Common gotchas:
- If `pod install` fails on the macOS-SDK-shadowing issue, see the
  workaround already in
  [`.claude/skills/toolchain-gotchas/SKILL.md`](../.claude/skills/toolchain-gotchas/SKILL.md)
  ("Xcode 26 + Command Line Tools").
- If signing fails, open `ios/Runner.xcworkspace` in Xcode → Runner
  target → Signing & Capabilities → make sure "Automatically manage
  signing" is on and your team is selected. First time only.

## 8. App Store Connect setup — → action

Manual steps in https://appstoreconnect.apple.com (you have the
developer account active):

1. **My Apps → +** → New App
   - Platform: iOS
   - Name: "Anchorline"
   - Primary language: English (UK or US)
   - Bundle ID: `nl.despaankamer.ccrlogger` — pick from the dropdown.
     If it's not there, create it first via Apple Developer →
     Certificates, Identifiers & Profiles → Identifiers → new App ID
     with that bundle ID.
   - SKU: anything unique (e.g. `ccrlog-ios`)
   - User access: Full Access

2. **App Information** tab
   - Category, age rating and Privacy Policy URL: see §13
   - Content rights: "Does not contain, show, or access third-party
     content"

3. **Pricing and Availability**
   - Price: Free
   - Availability: All countries or selected

4. **App Privacy** — answer the questionnaire as in §13, "App
   Privacy".

5. **App Review Information** tab
   - Sign-in required: yes. User name `demo@anchorline.eu`; the password
     is in the maintainer's password manager, never in the repo. The
     account holds a copy of the maintainer's real dives with made-up
     buddy names, made with a one-off SQL copy on 2026-12-24.
   - If the reviewer deletes the account, make a new one the same way
     before the next submission.
   - Notes (paste as is):

```text
Anchorline is a dive logbook for rebreather (CCR) and technical divers. The demo account already holds real logged dives, so no dive computer is needed for review.

- Dives tab: open any dive for its profile, cell readings, deco and the bailout check. Dive #743 (Emergence du Ressel) is a cave dive with an overhead bailout exit.
- Plan tab: the deco and bailout calculator. Gas tab: gas blending; the Analyse screen has a Demo source that simulates the analyzer.
- Import tab: downloads dives from a dive computer over Bluetooth LE. That needs real hardware, so it can be skipped. Bluetooth is used only for this and for an optional label printer (Settings, Gas).
- Location is used only when the user taps "Use current location" for a dive site.
- Account deletion: Settings, Sync, Delete account, then type DELETE. The account and all its data are deleted at once.

The app has no in-app purchases. Cloud sync is free.
```

## 9. Screenshots — → action

Apple requires screenshots for at least one device class. For a
first release the minimum is:

- **iPhone 6.7"** (iPhone 15 Pro Max, 16 Pro Max — 1290 × 2796 portrait)
- **iPhone 6.5"** (iPhone 14 Plus — 1242 × 2688) — optional now;
  Apple's auto-scales from 6.7"
- **iPad 12.9"** (iPad Pro — 2048 × 2732) — only required if your
  app supports iPad (`UISupportedInterfaceOrientations~ipad` is set,
  so yes)

3–10 screenshots per device class. Suggested Anchorline set:

1. **Dive list** — your live import showing real Petrel dives.
2. **Dive detail with profile chart** — the per-dive deep-dive view
   that's the differentiator.
3. **Cell health longitudinal chart** — the feature no other app has.
4. **Dive Plan tab** — Tx 18/45 plan with gas-safety chips visible.
5. **Bailout plan** — bailout section showing tank recommendations.
6. **Blend tab** — Tx 21/35 fill plan with hot-fill banner.
7. **Settings → Gas blending** — show the price + temp configuration.

→ Capture via `flutter run` on a real iPhone 15 Pro Max simulator (the
simulator screenshots match Apple's required pixel sizes). Save them
to `docs/app-store-assets/` (create the dir).

## 10. Privacy policy

Apple **requires** a publicly-accessible privacy policy URL before
your app can go live. The policy is [`PRIVACY.md`](PRIVACY.md),
published at https://anchorline.eu/privacy.

→ Before submitting, check that it still matches what the app sells:
sync is free for now, and the payment section applies once
subscriptions start.

Mandatory contents (Apple's checklist):
- What data is collected (cross-reference the privacy manifest)
- How it's used + retained
- Third parties involved (Supabase, Cloudflare R2 via the
  attachment uploader, PowerSync, Sentry)
- How to request deletion: in the app (Settings → Sync → Delete
  account), or by email; the public page is
  `https://anchorline.eu/delete-account`
- Children's data (we don't target under-13)
- Contact email

## 11. TestFlight (recommended) — → action

Before going to the App Store, ship to TestFlight first:

1. In Xcode: `Product → Archive` (after `flutter build ipa`, the
   archive is in Xcode's Organizer)
2. `Distribute App → App Store Connect → Upload`
3. Wait for the build to appear under App Store Connect → TestFlight
   (usually 15–30 min for processing)
4. Add yourself (and a couple of CCR-diving friends) as internal
   testers
5. Run the app for a week on the real Petrel + a real fill blend
6. Then submit the same build for App Store review

## 12. Submission — → action

App Store Connect → App → "Prepare for Submission":
1. Pick the TestFlight build for this version
2. Fill marketing copy (see §13)
3. Submit for review

Apple's review typically takes 24–48h for a fresh app, sometimes
longer for medical-adjacent apps. Diving isn't classified as medical,
but if the reviewer flags it, your "app description" should
explicitly say "for recreational and technical diving training; not a
substitute for proper dive planning software certified by …".

## 13. Store listing (App Store)

Copy for App Store Connect → App Information and Prepare for Submission
(#260). Each text field is in its own block so it can be copied as is.
The counts are characters as App Store Connect counts them, checked
with a script against this file; check them again after any edit.

The copy describes what the app does today, in the iPhone and iPad
build. It leaves out on purpose:

- Subsurface Cloud sync: not available on iPhone and iPad, and the
  listing names no other app.
- The Divesoft SOLO gas analyzer: on iOS only its Demo source exists.
- Prices and promises of future features: Apple rejects "beta",
  "trial", "demo" and features that aren't in the build. The one
  exception is a single sentence that cloud sync is free now and will
  become an optional subscription (decided 2026-12-24, #262). It names
  no price and no date; if review objects to it, remove that sentence.
- Other phone platforms, and claims about safety.

The Mac App Store version has its own description, further down: it
adds two-way Subsurface Cloud sync and the Divesoft SOLO analyzer.

### App name (30 max): 10

```text
Anchorline
```

### Subtitle (30 max): 28

```text
Rebreather and tech dive log
```

### Promotional text (170 max): 169

```text
Log your rebreather and technical dives with per-cell mV trends, scrubber hours, surface GF, CNS, OTU, gas density and END. Import from Shearwater and many other brands.
```

### Keywords (100 max): 99

No spaces after commas, and no word that is already in the name or
subtitle (Apple indexes those anyway). No brand names: Apple's guideline
2.3.7 forbids trademarks of others in keywords, so "shearwater" is in
the description only.

```text
ccr,divelog,logbook,scuba,diving,trimix,nitrox,deco,decompression,o2 cell,scrubber,blending,bailout
```

### Description (4000 max): 2919

```text
Anchorline is a dive logbook and post-dive analysis app for closed-circuit rebreather (CCR) and technical divers. Setpoints, cell readings, diluent and bailout come first; on an open-circuit dive the fields that do not apply are hidden.

IMPORT YOUR DIVES
- Shearwater dive computers over Bluetooth.
- Bluetooth LE dive computers from many other brands, through the open-source libdivecomputer library. Models we have not yet checked against a real download are marked in the app.
- Garmin dive watches, from FIT files or a Garmin Connect export.
- Dives you already have are skipped, so you can import after every trip. Computers with classic Bluetooth only cannot connect to an iPhone or iPad.

What the computer recorded is never edited. Your notes, buddies, ratings and equipment are kept on top of it.

THE DIVE PROFILE
- Depth against time, with overlays for PPO2, setpoint, individual cells, deco, tank pressure, gas, gas density, END, GF99, ceiling and temperature.
- Readouts for PPO2, CNS, OTU, surface GF, GF99, gas density, END, deco and time to surface, with deco shown in ZHL-16C or VPM-B.
- Cell data, tissue saturation, scrubber time and the computer's settings, as logged.

YOUR EQUIPMENT
- O2 cells: follow each cell's millivolt readings across every dive since you fitted it.
- Scrubber packs: the app adds up the dive time on each pack.
- Cylinders, and the dive computers you imported from.

GAS BLENDING
Fill steps for a target mix: the bar of each gas, the litres used and the cost, with real-gas maths, your fill order and fill temperature.

BAILOUT CHECK
For every logged rebreather dive: would the bailout gas you carried have got you, or your team, to the surface from the worst moment of the dive? In a cave, mine or wreck the exit follows the way you came in, with your stages picked up where you dropped them.

PLANNER
A deco and gas calculator for CC and OC, with ZHL-16C or VPM-B and your gradient factors: the ascent table with CNS, OTU, gas density and gas use, and a bailout ascent on the bottles you pick, also out of an overhead. It is a calculator for use on land, not diving advice.

YOUR LOGBOOK
- Search and filter by dive mode, site, buddy and tag; merge the segments of one dive.
- Dive sites on a map, buddies, ratings, conditions, notes, and photos, PDFs and links per dive.
- Statistics: totals, records, and dives per month and per dive mode.

SYNC
Anchorline works fully offline, without an account. Sign in with an e-mail address and your dives, notes, equipment and attachments stay the same on every device where you sign in. Cloud sync is free for now and will later become an optional subscription; import, the logbook and all analysis stay free.

Anchorline is open-source software under the GNU GPL. It is a logbook and analysis tool: its numbers are for looking back at a dive and for planning on land, and it does not replace your dive computer or your training.
```

### Mac description (4000 max): 3165

For the macOS version in App Store Connect. The same as the iPhone and iPad text, plus the SOLO analyzer over USB and Subsurface Cloud sync, both desktop only. Subsurface sync needs macOS 26 or later.

```text
Anchorline is a dive logbook and post-dive analysis app for closed-circuit rebreather (CCR) and technical divers. Setpoints, cell readings, diluent and bailout come first; on an open-circuit dive the fields that do not apply are hidden.

IMPORT YOUR DIVES
- Shearwater dive computers over Bluetooth.
- Bluetooth LE dive computers from many other brands, through the open-source libdivecomputer library. Models we have not yet checked against a real download are marked in the app.
- Garmin dive watches, from FIT files or a Garmin Connect export.
- Dives you already have are skipped, so you can import after every trip.

What the computer recorded is never edited. Your notes, buddies, ratings and equipment are kept on top of it.

THE DIVE PROFILE
- Depth against time, with overlays for PPO2, setpoint, individual cells, deco, tank pressure, gas, gas density, END, GF99, ceiling and temperature.
- Readouts for PPO2, CNS, OTU, surface GF, GF99, gas density, END, deco and time to surface, with deco shown in ZHL-16C or VPM-B.
- Cell data, tissue saturation, scrubber time and the computer's settings, as logged.

YOUR EQUIPMENT
- O2 cells: follow each cell's millivolt readings across every dive since you fitted it.
- Scrubber packs: the app adds up the dive time on each pack.
- Cylinders, and the dive computers you imported from.

GAS BLENDING
Fill steps for a target mix: the bar of each gas, the litres used and the cost, with real-gas maths, your fill order and fill temperature.

GAS ANALYSIS
Read a Divesoft SOLO analyzer over USB: oxygen, helium, MOD, END and density, saved to your gas log with the cylinder and the blend it closes.

BAILOUT CHECK
For every logged rebreather dive: would the bailout gas you carried have got you, or your team, to the surface from the worst moment of the dive? In a cave, mine or wreck the exit follows the way you came in, with your stages picked up where you dropped them.

PLANNER
A deco and gas calculator for CC and OC, with ZHL-16C or VPM-B and your gradient factors: the ascent table with CNS, OTU, gas density and gas use, and a bailout ascent on the bottles you pick, also out of an overhead. It is a calculator for use on land, not diving advice.

YOUR LOGBOOK
- Search and filter by dive mode, site, buddy and tag; merge the segments of one dive.
- Dive sites on a map, buddies, ratings, conditions, notes, and photos, PDFs and links per dive.
- Statistics: totals, records, and dives per month and per dive mode.

SUBSURFACE
Two-way sync with your Subsurface Cloud logbook: new dives go to Subsurface, and what Subsurface already has is never overwritten.

SYNC
Anchorline works fully offline, without an account. Sign in with an e-mail address and your dives, notes, equipment and attachments stay the same on every device where you sign in. Cloud sync and Subsurface sync are free for now and will later become an optional subscription; import, the logbook and all analysis stay free.

Anchorline is open-source software under the GNU GPL. It is a logbook and analysis tool: its numbers are for looking back at a dive and for planning on land, and it does not replace your dive computer or your training.
```

### URLs

| Field | Value |
|---|---|
| Support URL | https://anchorline.eu/support |
| Marketing URL | https://anchorline.eu |
| Privacy Policy URL | https://anchorline.eu/privacy (the site's copy of [`PRIVACY.md`](PRIVACY.md)) |

### Category

- Primary: **Sports**. There is no diving category; dive logs sit in
  Sports.
- Secondary: **Utilities**. Health & Fitness would also fit, but it
  invites questions about health claims that a logbook doesn't need.

### Age rating

Answer **None** or **No** to every question in the age rating
questionnaire, which gives **4+**:

| Question | Answer | Why |
|---|---|---|
| Violence, sexual content, nudity, profanity, horror, alcohol, tobacco, drugs, weapons | None | Not in the app |
| Mature or suggestive themes | None | |
| Simulated or real gambling, contests | None / No | |
| Medical or treatment information | None | Dive data and calculations, no medical advice; the planner is a calculator |
| Unrestricted web access | No | Media links open in the system browser; there is no in-app browser |
| User-generated content shared with other users | No | Everything stays in the diver's own account |
| Messaging or chat | No | |
| Advertising | No | |
| Parental controls, age assurance | No | |

### App Privacy

Answer **Yes, we collect data**, and the following, matching
`ios/Runner/PrivacyInfo.xcprivacy`. No data type is used for tracking,
and no data is shared with data brokers or advertisers.

| Data type (Apple's label) | Collected | Linked to the user | Tracking | Purposes |
|---|---|---|---|---|
| Contact Info → Email Address | Yes | Yes | No | App Functionality; the account sign-in |
| Location → Precise Location | Yes | Yes | No | App Functionality |
| User Content → Photos or Videos | Yes | Yes | No | App Functionality |
| User Content → Other User Content | Yes | Yes | No | App Functionality |
| Identifiers → User ID | Yes | Yes | No | App Functionality; Analytics |
| Usage Data → Product Interaction | Yes | Yes | No | Analytics |
| Diagnostics → Crash Data | Yes | No | No | App Functionality |
| Diagnostics → Performance Data | Yes | No | No | App Functionality |

Notes for each type:

- **Email**: only when the diver creates an account; used to sign in
  and for account messages.
- **Location**: only when the diver taps "Use current location" on a
  dive site; otherwise sites have only the coordinates typed in.
- **Photos or videos, other user content**: dives, notes, equipment,
  gas analyses and attachments, stored in the diver's account when
  signed in.
- **Crash and performance data**: Sentry, reduced to type, SQLite code
  and stack trace (`lib/diagnostics/sentry_redaction.dart`), with an
  anonymous install ID and no account, so not linked.
- **User ID and product interaction**: usage events recorded with the
  account ID when signed in (`lib/sync/cloud/usage_tracker.dart`,
  `PRIVACY.md` section 6).

## 14. Post-submission

After Apple approves the build, you flip "Release this version" to
either:
- **Manually** — you choose when it goes live
- **Automatically after approval** — Apple releases it immediately

For a first release I'd go manual so you can pick a calm day to
post on Scubaboard / r/ScubaDiving and watch for first-day support
emails.

---

## Quick recovery if something goes wrong at build time

| Symptom | Fix |
|---|---|
| "Library not loaded: @rpath/libgit2-…" at launch | `git2dart_binaries` workaround — see [toolchain-gotchas](../.claude/skills/toolchain-gotchas/SKILL.md) |
| "ld: building for 'iOS' but linking in dylib built for macOS" | CLT SDK shadowing — see [toolchain-gotchas](../.claude/skills/toolchain-gotchas/SKILL.md) |
| Pod install fails on `flutter clean` | `cd ios && rm -rf Pods Podfile.lock && pod install` |
| Archive failed: missing provisioning profile | Open Xcode → Signing & Capabilities → "Try Again" on the team picker |
| App Store rejection: privacy manifest mismatch | Open `ios/Runner/PrivacyInfo.xcprivacy` against the rejection email and adjust |
