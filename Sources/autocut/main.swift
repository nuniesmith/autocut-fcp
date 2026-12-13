// autocut — command-line version of AutoCut, for testing without the Final Cut extension.
//
//   1. In Final Cut Pro, select the project and choose File > Export XML…
//   2. swift run autocut ~/Desktop/MyVideo.fcpxml
//   3. In Final Cut Pro, choose File > Import > XML… and pick MyVideo (AutoCut).fcpxml
//
// Options:
//   -o, --output <file>   where to write the result (default: next to the input)
//   --min-pause <sec>     shortest pause to cut (default 0.6)
//   --padding <sec>       silence kept around speech (default 0.12)
//   --no-fillers          only cut pauses, skip the speech model
//   --filler <phrase>     also cut this word/phrase (repeatable), e.g. --filler "you know"
//   --model <name>        Whisper model (default small.en)
//   --threshold <dB>      fixed silence threshold, e.g. -40 (default: automatic)
//   --verbose             list every cut

import Foundation
import AutoCutCore

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

var settings = AutoCutSettings()
var input: URL?
var output: URL?
var verbose = false

var args = Array(CommandLine.arguments.dropFirst())
func next(_ flag: String) -> String {
    guard !args.isEmpty else { fail("\(flag) needs a value") }
    return args.removeFirst()
}
func number(_ flag: String) -> Double {
    guard let v = Double(next(flag)) else { fail("\(flag) needs a number") }
    return v
}

while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "-o", "--output": output = URL(fileURLWithPath: (next(a) as NSString).expandingTildeInPath)
    case "--min-pause": settings.minPause = number(a)
    case "--padding": settings.padding = number(a)
    case "--no-fillers": settings.cutFillers = false
    case "--filler": settings.extraFillers.append(next(a))
    case "--model": settings.model = next(a)
    case "--threshold": settings.silenceThresholdDB = number(a)
    case "--verbose", "-v": verbose = true
    case "-h", "--help":
        print("usage: autocut <project.fcpxml> [-o out.fcpxml] [--min-pause 0.6] [--padding 0.12] [--no-fillers] [--filler \"you know\"] [--model small.en] [--threshold -40] [--verbose]")
        exit(0)
    default:
        if a.hasPrefix("-") { fail("unknown option \(a) (try --help)") }
        input = URL(fileURLWithPath: (a as NSString).expandingTildeInPath)
    }
}

guard let input else { fail("usage: autocut <project.fcpxml> [options]   (try --help)") }

// Newer Final Cut versions export a .fcpxmld bundle (a folder) instead of a single file.
let xmlFile = input.pathExtension == "fcpxmld" ? input.appendingPathComponent("Info.fcpxml") : input

let data: Data
do { data = try Data(contentsOf: xmlFile) } catch { fail("Can't read \(xmlFile.path): \(error.localizedDescription)") }

let outURL = output ?? input.deletingLastPathComponent()
    .appendingPathComponent(input.deletingPathExtension().lastPathComponent + " (AutoCut).fcpxml")

// Compare file identities so symlinks, hard links and case aliases are covered.
var source = stat(), destination = stat()
if stat(xmlFile.path, &source) == 0, stat(outURL.path, &destination) == 0,
   source.st_dev == destination.st_dev, source.st_ino == destination.st_ino {
    fail("Choose a different output file. AutoCut won't overwrite the input XML.")
}

#if canImport(WhisperKit)
let pipeline = settings.cutFillers ? AutoCutPipeline.withWhisper(settings: settings) : AutoCutPipeline(settings: settings)
#else
let pipeline = AutoCutPipeline(settings: settings)
if settings.cutFillers { print("Note: speech model not available on this platform, cutting pauses only.") }
#endif

do {
    let result = try await pipeline.run(fcpxml: data) { fraction, message in
        print("\(Int(fraction * 100))% \(message)")
    }
    try result.fcpxml.write(to: outURL, options: .atomic)
    print("")
    print(result.summary)
    if verbose {
        for (asset, plan) in result.plans.sorted(by: { $0.key < $1.key }) {
            print("\nPlanned cuts in \(asset) (before timeline safeguards):")
            for c in plan.cuts { print("  \(c.range)  \(c.reason.rawValue)") }
        }
    }
    print("\nWrote \(outURL.path)")
    print("Import it in Final Cut Pro with File > Import > XML…")
} catch {
    fail("Error: \(error.localizedDescription)")
}
