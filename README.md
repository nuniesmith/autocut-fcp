# AutoCut for Final Cut Pro

[![Download DMG for Apple Silicon](https://img.shields.io/badge/Download_DMG-Apple_Silicon-007AFF?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/nuniesmith/autocut-fcp/raw/refs/heads/main/dist/AutoCut-Apple-Silicon.dmg)

AutoCut removes long pauses and filler words ("um", "uh", "er", "hmm") from a Final Cut Pro project. It runs entirely on the Mac: speech recognition uses Whisper through WhisperKit, which runs on the Apple Silicon Neural Engine. Nothing is uploaded.

Your original project is never changed. AutoCut makes a new project called **"<name> (AutoCut)"** next to it. Each cut is an ordinary edit in that project, so you can drag any edit point back out if a cut is too tight.

## Quick start: standalone Mac app

[Download the latest Apple Silicon DMG](https://github.com/nuniesmith/autocut-fcp/raw/refs/heads/main/dist/AutoCut-Apple-Silicon.dmg). Open it and drag AutoCut into Applications. It needs neither Xcode nor the Workflow Extensions SDK. Version 1.0.14 and local source builds use ad hoc signing. New GitHub releases require Apple notarization.

To build from source instead, install Xcode, clone this repository and double-click `install.command` in Finder. It builds and opens `~/Applications/AutoCut.app`. To update, quit the app and move the old copy aside first.

1. In Final Cut, select a project and choose **File > Export XML**. Drop the exported file onto AutoCut.
2. Watch progress by source interval. Cancel discards the job; an active model load may take time to stop.
3. Play proposed cuts with half a second of context on each side. Times are seconds from the start of the source file. Uncheck a cut to keep that section in every use of the asset. The summary reflects actual timeline changes after safeguards, which can differ from the proposals.
4. Choose **Save XML…** or **Open in Final Cut Pro**. Test in a scratch library before using the result for delivery.

For automation use Part A below. For a panel embedded in Final Cut, use Part B. The standalone app does not register an extension.

### Updating the standalone app

For an older copy without **AutoCut > Check for Updates…**, install the first [Sparkle-enabled release](https://github.com/nuniesmith/autocut-fcp/releases) manually. Quit AutoCut and replace it in Applications. Eject the DMG and run the installed copy. The app checks GitHub at startup and daily while open. Choose **Install Update**, then **Install and Relaunch**. Finish reviewing cuts and click **Done** before updating. The update replaces the app bundle only, leaving settings and downloaded models in place.

Sparkle verifies the feed and disk image with an Ed25519 public key. This is separate from Apple notarization. No GitHub account is required to receive updates. The embedded extension and CLI do not update themselves.

---

## What you need

- A Mac with Apple Silicon (M1 or newer) running macOS 14 Sonoma or later
- Final Cut Pro
- Only for building from source: Xcode from the Mac App Store. Open it once to finish setup.
- About 1 GB of free space for the speech model

---

## Part A: try it from Terminal

1. Open Terminal and download the code (Xcode includes `git`; if macOS offers to install the command line developer tools, click **Install** and run the command again):
   ```
   mkdir -p ~/Developer && cd ~/Developer
   git clone https://github.com/nuniesmith/autocut-fcp.git
   ```
   This makes a folder called `autocut-fcp`. To get updates later, run `git pull` inside it.
2. Build it:
   ```
   cd ~/Developer/autocut-fcp
   swift build -c release
   ```
   The first build downloads WhisperKit and takes a few minutes.
3. In Final Cut Pro, select the project in the browser, choose **File > Export XML…**, and save it to the Desktop.
4. Back in Terminal, run (change the file name to match yours):
   ```
   swift run -c release autocut ~/Desktop/"My Video.fcpxmld"
   ```
   The first run downloads the speech model (about 0.5 GB). After that it's fast. When it finishes, it prints a summary and the path of the new file.
5. In Final Cut Pro, choose **File > Import > XML…** and pick the file ending in **(AutoCut).fcpxml**. The new project shows up in the same event as the original.

Useful options:

| Option | What it does |
|---|---|
| `--min-pause 0.8` | Cut only pauses longer than 0.8 seconds (the default is 0.6) |
| `--padding 0.2` | Leave more breathing room around speech (the default is 0.12 seconds) |
| `--no-fillers` | Cut pauses only and skip speech recognition (much faster) |
| `--filler "you know"` | Also cut a word or phrase. You can repeat this option. |
| `--model large-v3-v20240930_626MB` | Try the slower multilingual model |
| `--threshold -40` | Set the silence level by hand if pauses aren't being detected |
| `--verbose` | List planned cuts in source time before timeline safeguards |
| `-o edited.fcpxml` | Choose an output file. AutoCut refuses to overwrite the input XML. |

---

## Part B: build the Final Cut extension

### 1. Install Apple's Workflow Extension SDK
Go to https://developer.apple.com/download/all/?q=WorkflowExtensions and sign in with your Apple ID (a free account works). Download the **Workflow Extensions SDK** and run its installer. It adds a project template to Xcode.

### 2. Create the Xcode project
1. In Xcode, choose **File > New > Project… > macOS > App**.
   - Product Name: `AutoCut`
   - Interface: **SwiftUI**, Language: **Swift**
2. Choose **File > New > Target…**, then under **macOS**, scroll to **Workflow Extension** and pick **Final Cut Pro Workflow Extension**.
   - Product Name: `AutoCut Extension`
   - Language: **Swift**, if you're asked
   - Embed in Application: **AutoCut**
   - If Xcode asks to "Activate" a scheme, click **Activate**.

### 3. Add the AutoCut code
1. Choose **File > Add Package Dependencies… > Add Local…**, then select the `autocut-fcp` folder (the one that contains `Package.swift`).
2. When Xcode asks which target gets **AutoCutCore**, pick **AutoCut Extension**. Leave the `autocut` command-line tool unselected.
3. Drag `Extension/AutoCutPanel.swift` into the **AutoCut Extension** group in Xcode's sidebar. Tick **Copy items if needed** and make sure only **AutoCut Extension** is checked under targets.

### 4. Point the extension at AutoCut's panel
Open the extension's **Info.plist**, which is in the AutoCut Extension group. Under **NSExtension**, set this key:

- `ProExtensionPrincipalViewControllerClass` = `AutoCutViewController`

You can leave the template's own view controller file where it is. It just won't be used.

Optionally, add this under the top level to give the panel a sensible minimum size:
```xml
<key>ProExtensionAttributes</key>
<dict>
    <key>ContentViewMinimumWidth</key>
    <integer>340</integer>
    <key>ContentViewMinimumHeight</key>
    <integer>500</integer>
</dict>
```

### 5. Set the extension's permissions (entitlements)
Find the extension's `.entitlements` file (something like `AutoCut_Extension.entitlements`) and replace its contents with `Extension/AutoCutExtension.entitlements`. This grants the extension three things:
- reading your video files wherever they're stored
- downloading the speech model
- saving files when you use the Save XML… button

### 6. Signing
Click the blue project icon at the top of the sidebar. Do the following for **both** targets (AutoCut and AutoCut Extension): open **Signing & Capabilities** and set **Team** to your Apple ID (Personal Team). If no team is available, choose **Sign to Run Locally**.

### 7. Build and install
1. Press **⌘B** to build.
2. Choose **Product > Show Build Folder in Finder**, then open `Products/Debug`.
3. Copy **AutoCut.app** into **/Applications** and open it once. You'll get a blank window, which is fine. Opening it registers the extension.
4. Quit and reopen Final Cut Pro. Open the extension from **Window > Extensions > AutoCut**, or from the extensions button in the toolbar.

### 8. Use it
1. Drag a project from the Final Cut browser onto the AutoCut panel.
2. The first run downloads the speech model (about 0.5 GB for small.en).
3. Review the proposed cuts as in Quick start, then click **Open in Final Cut Pro**.

---

## What it handles and what it doesn't (yet)

- ✅ Regular video or audio clips in the main storyline. This is the usual talking-head setup.
- ✅ **Synchronized clips (camera plus a separate mic).** Cuts are decided from the mic recording, the clean audio. Every cut piece keeps both camera and mic inside, still in sync. If the mic started late or stopped early, the parts it didn't record are left alone.
- ✅ Effects and color on a clip are kept on every cut piece.
- Connected titles, B-roll and markers stay on the piece containing their anchor. If the anchor would disappear, AutoCut leaves the parent clip uncut and warns you. Check items extending across edits: their durations don't shrink with the parent. Synchronized clip internals, including lower audio lanes, stay with each piece.
- ⚠️ Transitions next to a cut are removed.
- ❌ Multicam clips and compound clips are left untouched for now. They're listed in the summary.
- AutoCut supports plain 29.97 fps clips conformed to 30 fps projects. Custom speed maps and other speed-changing conversions are left untouched. Drag the project from the Final Cut browser, not an individual media clip.
- If Whisper fails, AutoCut warns you and continues with pauses only for the rest of that recording. Short recognized words between fillers survive cleanup.
- If cuts would leave no active clips, AutoCut keeps that project's timeline intact. It also warns you when an edit removes at least 80% of a project's duration.

## Troubleshooting

| Problem | Fix |
|---|---|
| Lots of red errors about "concurrency", "Sendable" or "actor" | Click the project, select the **AutoCut Extension** target, open **Build Settings**, search for "Swift Language Version", and set it to **Swift 5**. |
| AutoCut isn't in Final Cut's Extensions menu | Make sure AutoCut.app is in /Applications and you opened it once. Delete any other copies of AutoCut.app, then restart Final Cut. |
| "Couldn't read audio from …" in the extension | Step 5 (entitlements) didn't take effect. Check that **Build Settings > Code Signing Entitlements** points to the file you edited. |
| The model download fails | Check your internet connection, and check that `com.apple.security.network.client` is in the entitlements. |
| "Open in Final Cut Pro" does nothing | Click **Save XML…**, then import the file with **File > Import > XML…**. |
| Cuts are too aggressive or too loose | Raise "Cut pauses longer than" to make it less aggressive, or raise "Keep around speech" for more breathing room. |
| Pauses aren't detected (noisy room) | In Terminal, try `--threshold -35`. Higher numbers (closer to 0) count more sound as silence. |

If something fails, copy the exact error message (from Xcode's error list, or the panel's red text) and send it back so it can be fixed.

## How it works

1. **Read the project.** Final Cut sends the project as FCPXML. AutoCut finds each clip in the main storyline and the video file behind it.
2. **Find pauses.** AutoCut reads only the portions of each recording used in the timeline, one minute at a time. It measures loudness every 20 ms and works out the background-noise level automatically. Quiet stretches longer than the minimum pause are marked to cut, minus the padding.
3. **Find fillers.** Whisper estimates word times with a prompt that encourages literal transcription. AutoCut limits cuts using neighboring word estimates. Review before exporting: Whisper can omit fillers or place a boundary inside speech.
4. **Rebuild the timeline.** Each clip is split into the pieces worth keeping. Every edit is snapped to a frame boundary, the pieces are laid end to end, and the result is saved as a new project.

## Whisper benchmark and release checks

On an Apple Silicon cloud Mac, WhisperKit 1.1.1 processed 27 English clips totaling 174.4 seconds. Each release run loaded a cached model once and transcribed clips sequentially. Transcription time excludes decoding the media and loading the model. CPU time and peak resident memory cover the whole process.

| Model | Load | Transcription | CPU (user + system) | Peak RSS | Human um/uh tokens | Timed synthetic hits | Median boundary error |
|---|---:|---:|---:|---:|---:|---:|---:|
| small.en | 1.78 s | 49.73 s | 63.59 s | 641 MiB | 10/11 | 17/18 | 33 ms |
| large-v3-v20240930_626MB | 6.09 s | 79.51 s | 106.90 s | 2,152 MiB | 10/11 | 15/18 | 170 ms |

The first 20 [DisfluencySpeech](https://huggingface.co/datasets/amaai-lab/DisfluencySpeech) test clips contained 11 um/uh tokens in `transcript_a`. Both models found fillers in all seven positive clips and proposed none in the 13 negatives or the Whisper JFK control. Token counts are per clip, not human-verified word boundaries. Adjacent fillers can merge into one cut.

The six timing clips used macOS Samantha, Daniel and Aman saying isolated phrases with 250 ms gaps, clean and with 10 dB Gaussian noise. A hit means the planned cut overlapped the labeled um, uh or hmm. Errors compare both padded cut edges against trimmed phrase edges for hits only, before frame snapping. A hit can still clip speech. These short samples favor **small.en** for English but don't predict performance on a full production timeline.

Run `AUTOCUT_TEST_MODEL=small.en swift test --filter WhisperIntegrationTests` on macOS to check first and repeat recognition with the Samantha voice. Substitute the large model ID to test it. The test downloads the selected model if needed. Rerun both before changing the WhisperKit pin: word alignment depends on how this version handles prompt tokens.

Sample inputs and outputs passed FCPXML 1.11 and 1.14 DTD validation. Before release, import real exports in Final Cut, check camera/mic sync and connected items across cuts, and test the embedded panel with Apple's SDK. DTD validation cannot establish playback or host compatibility. Public distribution also requires Developer ID signing and notarization.

## Automatic build checks (GitHub Actions)

Release builds require `APPLE_SIGNING_P12_B64`, `APPLE_SIGNING_P12_PASSWORD`, `APPLE_TEAM_ID`, `ASC_KEY_ID` and `ASC_PRIVATE_KEY_B64` as Actions secrets. For a team API key, set `ASC_ISSUER_ID` to the UUID from App Store Connect → Users and Access → Integrations → Team Keys. For an individual API key, remove `ASC_ISSUER_ID` entirely.

The Mac runner imports the Developer ID Application identity into a temporary keychain, signs Sparkle and AutoCut with Hardened Runtime, signs the DMG and submits it to Apple. Only after ticket stapling and Gatekeeper checks does Sparkle sign the final download. A failed submission leaves the previous release available.

For maintainers: before the first release, generate a signing seed once on a trusted Mac with `openssl rand -base64 32 | tr -d '\n' | pbcopy`. Save it in a password manager, then paste it into a [GitHub Actions repository secret](https://github.com/nuniesmith/autocut-fcp/settings/secrets/actions/new) named `SPARKLE_PRIVATE_KEY`. Clear the clipboard with `pbcopy < /dev/null`. Never commit this seed. Start a new [Build run](https://github.com/nuniesmith/autocut-fcp/actions/workflows/build.yml) on `main`. Until setup, tests run but publishing pauses and the existing DMG stays available. The first release pins the public key in `dist/sparkle.pub`. Restore the same secret from backup if necessary; changing keys would strand installed copies.

On pushes to `main` or manual **Build** runs on `main`, the Mac job builds the DMG and signs and verifies both it and the feed. After both test jobs pass, the publish job checks that the tested commit is current, creates a GitHub Release numbered `1.0.<workflow run number>` with the commit subject as release notes, then commits the latest DMG, public key and `dist/appcast.xml`. Each feed points to a versioned release asset. Pull requests cannot publish. Generated-file-only pushes do not trigger another build. The download URL stays the same, but each new binary adds to Git history.

`.github/workflows/build.yml` runs on every push. A GitHub-hosted Mac (macOS 15, newest Xcode) builds the engine, the Terminal tool and the Final Cut panel (`AutoCutPanelCheck`), then runs the tests. A Linux job runs the tests of the core logic. If the Mac job is green, the code compiles. The only part it can't build is the extension wrapper from Apple's template, because that needs the Workflow Extensions SDK.

### Project layout
```
Package.swift                 Swift package (library + command-line tool + tests)
Sources/AutoCutCore/          The engine
  FCPXMLEditor.swift            reads and rewrites Final Cut XML
  SilenceDetector.swift         finds pauses
  CutPlanner.swift              decides what to cut
  Transcriber.swift             Whisper (WhisperKit) speech-to-text
  AudioLoader.swift             pulls audio out of video files
  AutoCutPipeline.swift         runs the whole job
Sources/autocut/main.swift    Command-line tool
Sources/AutoCutDesktop/       Standalone SwiftUI app sharing the extension panel
install.command               Local build and installation
Tests/                        Unit tests (swift test)
Extension/                    Files for the Final Cut extension target
.github/workflows/build.yml   macOS + Linux build checks
```
