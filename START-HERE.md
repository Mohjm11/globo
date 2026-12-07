> **No Mac? Read START-HERE-NO-MAC.md instead. It builds the app for free on GitHub from Windows.**

# START HERE: getting Blobo running (simple version)

You need a Mac with Xcode (free from the Mac App Store). Do the steps in order and stop at each
"CHECK". Don't skip ahead to the cloud stuff until the app runs.

---------------------------------------------------------------------------
## PART 1: Make the project (15 minutes)
---------------------------------------------------------------------------

1. Open Xcode. Choose **File > New > Project > iOS > App**.
   - Product Name: `Globo`
   - Interface: **SwiftUI**. Language: **Swift**.
   - Organization Identifier: something like `com.yourname`. Set the app bundle ID to `com.yourname.blobo` and the widget bundle ID to `com.yourname.blobo.widget`. Set the display names to **Blobo** and **Blobo Widget**, respectively.
   - Save it somewhere easy (Desktop is fine).
2. In the left panel, **delete** `ContentView.swift` and `GloboApp.swift` (choose "Move to Trash").
3. Click the blue project icon > select the **Globo** target > **General** > set
   **Minimum Deployments to iOS 17.0**.
4. Add the widget: **File > New > Target > Widget Extension**.
   - Product Name: `GloboWidget`
   - **Tick** "Include Configuration App Intent". Untick "Include Live Activity" and "Include Control".
   - If Xcode asks "Activate scheme?", click Activate.
5. In the left panel, open the `GloboWidget` folder and **delete every file inside it** except
   `Info.plist` / `Assets.xcassets` (move the generated .swift files to the Trash).
   Also set the widget's **Minimum Deployment to iOS 17.0**.

CHECK: you have two targets, `Globo` and `GloboWidget`, and no leftover template .swift files.

---------------------------------------------------------------------------
## PART 2: Add my files (10 minutes)
---------------------------------------------------------------------------

Drag folders from `globo` into the Xcode left panel. In the dialog that appears,
choose **"Create groups"** and tick the targets shown below.

| Folder to drag | Tick these targets |
|---|---|
| `1-Shared-BOTH-targets` (the whole folder, including Vocab-JSON) | **Globo AND GloboWidget** |
| `2-App-only` (the whole folder, including Resources) | **Globo only** |
| `3-Widget-only` | **GloboWidget only** |

Then fix two small things:
- Click each of the 4 `.json` files in `Vocab-JSON` > open the right panel (File Inspector) > make sure
  **both** Globo and GloboWidget are ticked under "Target Membership".
- In `2-App-only/Resources`, the `.txt` files (terms, privacy) must be ticked for **Globo only**.
  `PrivacyInfo.xcprivacy` too.

CHECK: no red warnings about missing files.

---------------------------------------------------------------------------
## PART 3: Switch on the capabilities (10 minutes)
---------------------------------------------------------------------------

The generated project includes separate entitlements for the app and widget and an AppIcon
catalog for iOS. Simulator CI builds without signing. For a device or App Store archive:

1. Set `BLOBO_BUNDLE_ID` and, if needed, `BLOBO_APP_GROUP_ID` in `project.yml` to the identifiers you registered.
   The widget bundle identifier adds `.widget`. Both targets expand the same App Group into their
   entitlements and Info.plists. Regenerate with `xcodegen generate`.
2. Register and enable App Groups on both App IDs. Enable Sign in with Apple and Push Notifications
   on the app ID. Use that same app bundle ID in Supabase and App Store Connect.
3. Set your Apple Developer Team (`DEVELOPMENT_TEAM`) for both targets. With automatic signing,
   select your team in Xcode. With manual signing, set each target's `PROVISIONING_PROFILE_SPECIFIER`
   and signing certificate for the configuration. Use production APNs for a distribution archive.
4. Archive the Release scheme for a generic iOS device and use Xcode Organizer's **Validate App**
   with your own team and profiles. CI verifies unsigned simulator packaging but does not validate an
   App Store submission.

---------------------------------------------------------------------------
## PART 4: Build it (the important one)
---------------------------------------------------------------------------

1. Pick the **Globo** scheme and an iPhone simulator (iOS 17+) at the top of Xcode.
2. Press **Cmd + B** to build.
3. I wrote all this code without being able to run it, so **you will probably see some red errors.**
   That is normal. Do this:
   - Open the Issue Navigator (the red triangle in the left panel).
   - Copy the error text (right-click > Copy) for the first 10-15 errors.
   - **Paste them to me in the chat.** I'll send back fixes. Repeat until it builds.
4. Also build the widget: change the scheme to **GloboWidget**, press Cmd + B, and send me any errors.

CHECK: both schemes say "Build Succeeded".

---------------------------------------------------------------------------
## PART 5: Run it on your iPhone (15 minutes)
---------------------------------------------------------------------------

1. Plug in your iPhone. At the top of Xcode pick your phone, scheme **Globo**, press **Play**.
   (First time: on the phone go to Settings > General > VPN & Device Management > trust yourself.)
2. Walk through the app: birthday > agree box > pick a language > adopt your blob.
3. Try the 4 tabs: Living Room (poke, drag a snack onto the blob), Boutique, Passport (Practice and Speed Feed),
   Share.
4. Add the widget: long-press the Home Screen > **+** > search "Blobo" > add it. Tap an answer.
   The widget's setup guide is also inside the app (Living Room).

CHECK: you can answer a question on the widget and your streak/coins go up in the app.
Tell me what looks wrong (screenshots help a lot).

---------------------------------------------------------------------------
## PART 6: Billing test (later, 30 minutes)
---------------------------------------------------------------------------

1. In `1-Shared-BOTH-targets/AnswerIntent.swift` change the 3 `ProProduct` IDs from `com.example.blobapp...`
   to `com.yourname.blobo.pro.annual`, `.monthly`, `.lifetime`.
2. Do the same in `2-App-only/Resources/Blob.storekit`.
3. In Xcode: **Product > Scheme > Edit Scheme > Run > Options > StoreKit Configuration** > pick `Blob.storekit`.
4. Run the app and try buying on the paywall (it's fake money in the simulator).

Real products go in **App Store Connect** later (one subscription group: annual with 7-day free trial,
monthly, and a lifetime non-consumable) using the same three IDs.

---------------------------------------------------------------------------
## PART 7: Co-Parenting / cloud (only after Parts 1-6 work)
---------------------------------------------------------------------------

Everything else works without this. Do it when you're ready:
1. Follow `5-Backend-later/README.md` (create a free Supabase project, run `schema.sql`, deploy the functions).
2. Put your Supabase URL + anon key into `2-App-only/BackendConfig.swift`.
3. Google sign-in: create a Google Cloud project, add the GoogleSignIn package, add your client ID.

You do NOT need to send me any keys. Paste them only into Xcode / Supabase yourself.

---------------------------------------------------------------------------
## PART 8: Before you publish (don't skip)
---------------------------------------------------------------------------

- Have a lawyer review `2-App-only/Resources/terms.txt` and `privacy.txt` and fill in every [BRACKET].
- Get native speakers to proofread the vocab files and review the outfits/snacks.
- Test on real phones, including a second phone for Co-Parenting.
- The full checklist is in `6-Docs/TODO.txt`.

---------------------------------------------------------------------------
## If you get stuck
---------------------------------------------------------------------------
Copy the exact error or take a screenshot and paste it to me. I'll fix the code.

Small things you may notice:
- Tests: Add `4-Tests/CoreLogicTests.swift` to the `GloboTests` unit test target. Set the
  `Globo` target's Product Module Name to `BlobApp` to match the test import.
