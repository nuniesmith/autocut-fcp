# AutoCut for Final Cut Pro

AutoCut removes long pauses and filler words ("um", "uh", "er", "hmm") from a Final Cut Pro project. It runs entirely on the Mac: speech recognition uses Whisper through WhisperKit, which runs on the Apple Silicon Neural Engine. Nothing is uploaded.

Your original project is never changed. AutoCut makes a new project called **"<name> (AutoCut)"** next to it. Each cut is an ordinary edit in that project, so you can drag any edit point back out if a cut is too tight.

There are two ways to use it:

- **Part A, the command-line tool.** This takes about 15 minutes to set up and is the quickest way to check that the cuts look right. It needs only Xcode installed.
- **Part B, the Final Cut extension.** This is a panel inside Final Cut: you drag a project onto it, then click "Open in Final Cut Pro". It takes more setup in Xcode.

Do Part A first. If something goes wrong there, it's much easier to fix than inside the extension.

---

## What you need

- A Mac with Apple Silicon (M1 or newer) running macOS 14 Sonoma or later
- Final Cut Pro
- Xcode, free from the Mac App Store. Open it once after installing so it can finish setting up.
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
| `--model large-v3-v20240930_626MB` | Use a more accurate but slower speech model |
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
2. Wait. The first time, the speech model downloads (about 0.5 GB). After that, a 10-minute video usually takes a minute or two on an M4.
3. Read the summary, then click **Open in Final Cut Pro**. The new "(AutoCut)" project appears next to the original.

---

## What it handles and what it doesn't (yet)

- ✅ Regular video or audio clips in the main storyline. This is the usual talking-head setup.
- ✅ **Synchronized clips (camera plus a separate mic).** Cuts are decided from the mic recording, the clean audio. Every cut piece keeps both camera and mic inside, still in sync. If the mic started late or stopped early, the parts it didn't record are left alone.
- ✅ Effects and color on a clip are kept on every cut piece.
- ⚠️ **Run AutoCut first, before adding titles, B-roll, music or markers.** Anything attached to a clip that gets cut is removed, because its timing no longer lines up. On a synchronized clip, titles, markers and clips above it are removed; the mic and anything below it stay.
- ⚠️ Transitions next to a cut are removed.
- ❌ Multicam clips and compound clips are left untouched for now. They're listed in the summary.
- Clips with a speed change (retimed, or a frame rate conformed by changing speed) are left untouched too, because their timing no longer matches the recording.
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
3. **Find fillers.** Whisper transcribes the audio with a time for every word. It's given a prompt full of "um"s so it writes them down instead of tidying them away. Any filler word becomes a cut that stops exactly at the neighbouring words.
4. **Rebuild the timeline.** Each clip is split into the pieces worth keeping. Every edit is snapped to a frame boundary, the pieces are laid end to end, and the result is saved as a new project.

## Automatic build checks (GitHub Actions)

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
Tests/                        Unit tests (swift test)
Extension/                    Files for the Final Cut extension target
.github/workflows/build.yml   macOS + Linux build checks
```
