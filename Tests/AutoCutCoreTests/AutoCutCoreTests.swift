import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import AutoCutCore

#if os(macOS)
final class WhisperIntegrationTests: XCTestCase {
    func testFirstAndRepeatedPromptAlignment() async throws {
        guard let model = ProcessInfo.processInfo.environment["AUTOCUT_TEST_MODEL"] else {
            throw XCTSkip("Set AUTOCUT_TEST_MODEL to download and run Whisper locally")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aiff")
        defer { try? FileManager.default.removeItem(at: file) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", file.path,
                         "Um, I think, uh, we should go to the market. No, not today. Hmm, maybe tomorrow."]
        try say.run()
        say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0)
        let samples = try await AudioLoader.loadMono(url: file, range: TimeRange(0, 15))
        let duration = Double(samples.count) / AudioLoader.sampleRate
        let transcriber = WhisperTranscriber(model: model)
        for _ in 0..<2 {
            let words = try await transcriber.words(for: samples)
            let cuts = CutPlanner.plan(duration: duration, silences: [], words: words, settings: AutoCutSettings()).cuts
            XCTAssertTrue(cuts.contains { $0.range.start < 0.5 && $0.range.end < 0.9 })
            XCTAssertTrue(cuts.contains { $0.range.start > 0.9 && $0.range.end < 2 })
            XCTAssertGreaterThan(try XCTUnwrap(words.last).end, duration - 1.5)
        }
    }
}
#endif

final class RationalTests: XCTestCase {
    func testParseAndFormat() {
        XCTAssertEqual(Rational(fcpxml: "1001/30000s"), Rational(1001, 30000))
        XCTAssertEqual(Rational(fcpxml: "3600s")?.fcpxml, "3600s")
        XCTAssertEqual(Rational(fcpxml: "0s"), .zero)
        XCTAssertEqual((Rational(1, 2) + Rational(1, 3)).fcpxml, "5/6s")
        XCTAssertNil(Rational(fcpxml: "abc"))
    }

    func testSnapToFrames() {
        let frame = Rational(1001, 30000)
        let origin = Rational(3600)
        let t = Rational.snapped(seconds: 3600.51, origin: origin, frame: frame)
        // 0.51 s ≈ 15.28 frames → 15 frames
        XCTAssertEqual(t, origin + frame * 15)
    }
}

final class CutPlannerTests: XCTestCase {
    func testPausesAreCutWithPadding() {
        var s = AutoCutSettings(); s.minPause = 0.5; s.padding = 0.1
        let plan = CutPlanner.plan(duration: 10, silences: [TimeRange(3, 5), TimeRange(7, 7.3)], words: [], settings: s)
        XCTAssertEqual(plan.cuts.count, 1)                       // 0.3 s pause is too short
        XCTAssertEqual(plan.cuts[0].range.start, 3.1, accuracy: 1e-9)
        XCTAssertEqual(plan.cuts[0].range.end, 4.9, accuracy: 1e-9)
        XCTAssertEqual(plan.keep.count, 2)
    }

    func testLeadingAndTrailingSilenceRemovedExceptPadding() {
        // Padding stays only on the speech side; the file's start and end are trimmed fully.
        let plan = CutPlanner.plan(duration: 10, silences: [TimeRange(0, 2), TimeRange(9, 10)], words: [], settings: AutoCutSettings())
        XCTAssertEqual(plan.keep.count, 1)
        XCTAssertEqual(plan.keep[0].start, 1.88, accuracy: 1e-9)
        XCTAssertEqual(plan.keep[0].end, 9.12, accuracy: 1e-9)
    }

    func testFillersCutButNotNeighbours() {
        let words = [Word(" So", 1.0, 1.3), Word(" um,", 1.35, 1.8), Word(" today", 1.82, 2.2)]
        let plan = CutPlanner.plan(duration: 5, silences: [], words: words, settings: AutoCutSettings())
        XCTAssertEqual(plan.fillerCount, 1)
        let cut = plan.cuts[0].range
        XCTAssertGreaterThanOrEqual(cut.start, 1.3)   // doesn't eat "So"
        XCTAssertLessThanOrEqual(cut.end, 1.82)       // doesn't eat "today"
        XCTAssertEqual(cut.start, 1.31, accuracy: 1e-9)
        XCTAssertEqual(cut.end, 1.82, accuracy: 1e-9)
    }

    func testFillersOffKeepsThem() {
        var s = AutoCutSettings(); s.cutFillers = false
        let plan = CutPlanner.plan(duration: 5, silences: [], words: [Word("uh", 1, 1.5)], settings: s)
        XCTAssertTrue(plan.cuts.isEmpty)
    }

    func testMultiWordFiller() {
        var s = AutoCutSettings(); s.extraFillers = ["you know"]
        let words = [Word("It's", 0, 0.3), Word("you", 0.3, 0.5), Word("know,", 0.5, 0.8), Word("great", 0.8, 1.2)]
        let plan = CutPlanner.plan(duration: 3, silences: [], words: words, settings: s)
        XCTAssertEqual(plan.fillerCount, 1)
        XCTAssertEqual(plan.cuts[0].range.start, 0.3, accuracy: 1e-9)
        XCTAssertEqual(plan.cuts[0].range.end, 0.8, accuracy: 1e-9)
    }

    func testShortRecordingWithoutCutsIsKept() {
        let plan = CutPlanner.plan(duration: 0.2, silences: [], words: [], settings: AutoCutSettings())
        XCTAssertEqual(plan.keep, [TimeRange(0, 0.2)])
        XCTAssertTrue(plan.cuts.isEmpty)
    }

    func testShortWordBetweenFillersSurvivesCleanup() {
        let words = [Word("um", 0, 0.4), Word("no", 0.4, 0.6), Word("uh", 0.6, 1), Word("yes", 1, 2)]
        let plan = CutPlanner.plan(duration: 2, silences: [], words: words, settings: AutoCutSettings())
        XCTAssertEqual(plan.keep, [TimeRange(0.4, 0.6), TimeRange(1, 2)])
        XCTAssertEqual(plan.fillerCount, 2)
    }

    func testMergedGapRetainsFillerReasonWithoutAffectingLaterPauses() {
        var settings = AutoCutSettings(); settings.padding = 0
        let plan = CutPlanner.plan(duration: 6, silences: [TimeRange(1, 2), TimeRange(4, 5)],
                                   words: [Word("uh", 2.1, 2.5)], settings: settings)
        XCTAssertEqual(plan.cuts.map(\.reason), [.filler, .pause])
        XCTAssertEqual(plan.cuts.first?.range, TimeRange(1, 2.54))
    }

    func testTinyKeepPiecesDropped() {
        var s = AutoCutSettings(); s.minPause = 0.5; s.padding = 0; s.minKeep = 0.25
        // A 0.1 s blip between two pauses should disappear into one cut.
        let plan = CutPlanner.plan(duration: 10, silences: [TimeRange(2, 3), TimeRange(3.1, 4)], words: [], settings: s)
        XCTAssertEqual(plan.cuts.count, 1)
        XCTAssertEqual(plan.cuts[0].range.start, 2, accuracy: 1e-9)
        XCTAssertEqual(plan.cuts[0].range.end, 4, accuracy: 1e-9)
    }
}

final class SilenceDetectorTests: XCTestCase {
    func testFindsGapBetweenTones() {
        let sr = 16_000.0
        func tone(_ seconds: Double) -> [Float] {
            (0..<Int(seconds * sr)).map { Float(0.3 * sin(2 * Double.pi * 220 * Double($0) / sr)) }
        }
        func hiss(_ seconds: Double) -> [Float] {
            (0..<Int(seconds * sr)).map { _ in Float.random(in: -0.002...0.002) }
        }
        let audio = tone(1) + hiss(1.2) + tone(1)
        let silences = SilenceDetector.detect(samples: audio, sampleRate: sr, minDuration: 0.3)
        XCTAssertEqual(silences.count, 1)
        XCTAssertEqual(silences[0].start, 1.0, accuracy: 0.03)
        XCTAssertEqual(silences[0].end, 2.2, accuracy: 0.03)
    }
}

final class FCPXMLTests: XCTestCase {
    /// Shaped like a real Final Cut Pro 11 export of a one-clip project.
    static let sample = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE fcpxml>
    <fcpxml version="1.11">
        <resources>
            <format id="r1" name="FFVideoFormat1080p2997" frameDuration="1001/30000s" width="1920" height="1080" colorSpace="1-1-1 (Rec. 709)"/>
            <asset id="r2" name="IMG_0420" uid="ABC" start="3600s" duration="600600/30000s" hasVideo="1" format="r1" hasAudio="1" audioSources="1" audioChannels="2" audioRate="48000">
                <media-rep kind="original-media" sig="ABC" src="file:///Users/me/Movies/IMG_0420.MOV"/>
            </asset>
        </resources>
        <library location="file:///Users/me/Movies/Untitled.fcpbundle/">
            <event name="12-11-26" uid="EV1">
                <project name="My Video" uid="PRJ1" modDate="2026-12-11 20:00:00 -0600">
                    <sequence format="r1" duration="600600/30000s" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                        <spine>
                            <asset-clip ref="r2" offset="0s" name="IMG_0420" start="3600s" duration="600600/30000s" format="r1" tcFormat="NDF" audioRole="dialogue">
                                <adjust-volume amount="2dB"/>
                                <title ref="r9" lane="1" offset="3602s" name="Lower third" duration="60060/30000s"/>
                                <marker start="3610s" duration="1001/30000s" value="Marker 1"/>
                            </asset-clip>
                        </spine>
                    </sequence>
                </project>
            </event>
        </library>
    </fcpxml>
    """

    func testFindsMedia() throws {
        let project = try FCPXMLProject(data: Data(Self.sample.utf8))
        let media = project.mediaToAnalyze()
        XCTAssertEqual(media.count, 1)
        XCTAssertEqual(media[0].url?.path, "/Users/me/Movies/IMG_0420.MOV")
        XCTAssertEqual(media[0].assetStart, Rational(3600))
    }

    func testSplitsClipAndRelaysTimeline() throws {
        let project = try FCPXMLProject(data: Data(Self.sample.utf8))
        // Keep 0–5 s and 8–20 s of the 20.02 s clip.
        let plan = CutPlan(keep: [TimeRange(0, 5), TimeRange(8, 20)], cuts: [])
        let report = project.applyCuts(["r2": plan])

        XCTAssertEqual(report.clipsCut, 1)
        XCTAssertEqual(report.piecesCreated, 2)
        XCTAssertEqual(report.projectNames, ["My Video (AutoCut)"])

        let doc = try XMLDocument(data: project.xmlData(), options: [])
        let clips = try doc.nodes(forXPath: "//spine/asset-clip").compactMap { $0 as? XMLElement }
        XCTAssertEqual(clips.count, 2)

        let frame = Rational(1001, 30000)
        let s0 = Rational(fcpxml: clips[0].attr("start"))!
        let d0 = Rational(fcpxml: clips[0].attr("duration"))!
        let o1 = Rational(fcpxml: clips[1].attr("offset"))!
        let s1 = Rational(fcpxml: clips[1].attr("start"))!
        XCTAssertEqual(s0, Rational(3600))
        XCTAssertEqual(clips[0].attr("offset"), "0s")
        XCTAssertEqual(o1, d0)                                   // second piece follows the first
        XCTAssertEqual((s1 - Rational(3600)).roundedMultiples(of: frame), 240) // 8 s ≈ 239.76 frames → 240
        // Everything stays on the frame grid.
        for c in clips {
            let st = Rational(fcpxml: c.attr("start"))! - Rational(3600)
            let du = Rational(fcpxml: c.attr("duration"))!
            XCTAssertEqual(st, frame * st.roundedMultiples(of: frame))
            XCTAssertEqual(du, frame * du.roundedMultiples(of: frame))
            XCTAssertEqual(c.elements(forName: "adjust-volume").count, 1)  // effects kept
        }
        XCTAssertEqual(clips.map { $0.elements(forName: "marker").count }, [0, 1])
        XCTAssertEqual(clips.map { $0.elements(forName: "title").count }, [1, 0])
        XCTAssertEqual(clips[1].elements(forName: "marker").first?.attr("start"), "3610s")

        let project2 = try doc.nodes(forXPath: "//project").first as! XMLElement
        XCTAssertNil(project2.attr("uid"))
        let seq = try doc.nodes(forXPath: "//sequence").first as! XMLElement
        let total = Rational(fcpxml: seq.attr("duration"))!
        XCTAssertEqual(total, d0 + Rational(fcpxml: clips[1].attr("duration"))!)
        XCTAssertEqual(total.seconds, 17.0, accuracy: 0.05)
    }

    func testLaterItemsShiftAndTransitionsNextToCutsDrop() throws {
        let extra = """
            <transition name="Cross Dissolve" offset="585585/30000s" duration="30030/30000s"/>
            <gap name="Gap" offset="600600/30000s" duration="150150/30000s"/>
            </spine>
            """
        let xml = Self.sample.replacingOccurrences(of: "</spine>", with: extra)
        XCTAssertTrue(xml.contains("<gap"))
        let project = try FCPXMLProject(data: Data(xml.utf8))
        let report = project.applyCuts(["r2": CutPlan(keep: [TimeRange(0, 5), TimeRange(8, 20)], cuts: [])])
        XCTAssertEqual(report.droppedTransitions, 1)

        let doc = try XMLDocument(data: project.xmlData(), options: [])
        let items = try doc.nodes(forXPath: "//spine/*").compactMap { $0 as? XMLElement }
        XCTAssertEqual(items.map { $0.name ?? "" }, ["asset-clip", "asset-clip", "gap"])
        let endOfClips = Rational(fcpxml: items[1].attr("offset"))! + Rational(fcpxml: items[1].attr("duration"))!
        XCTAssertEqual(Rational(fcpxml: items[2].attr("offset")), endOfClips)
    }

    /// A camera clip synced with a separate mic recording (audio-only asset),
    /// the way Final Cut writes "Synchronize Clips".
    static let syncSample = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE fcpxml>
    <fcpxml version="1.11">
        <resources>
            <format id="r1" frameDuration="1001/30000s" width="1920" height="1080"/>
            <asset id="r2" name="Camera" start="3600s" duration="600600/30000s" hasVideo="1" hasAudio="1" format="r1">
                <media-rep kind="original-media" src="file:///Users/me/Movies/CAM.MOV"/>
            </asset>
            <asset id="r3" name="Mic" start="0s" duration="30s" hasAudio="1" audioSources="1" audioChannels="1">
                <media-rep kind="original-media" src="file:///Users/me/Movies/MIC.WAV"/>
            </asset>
        </resources>
        <library>
            <event name="E">
                <project name="Synced Video">
                    <sequence format="r1" duration="600600/30000s" tcStart="0s">
                        <spine>
                            <sync-clip offset="0s" name="CAM - Synchronized Clip" start="3600s" duration="600600/30000s" format="r1" tcFormat="NDF">
                                <spine>
                                    <asset-clip ref="r2" offset="3600s" name="Camera" start="3600s" duration="600600/30000s" format="r1">
                                        <asset-clip ref="r3" lane="-1" offset="3600s" name="Mic" start="2s" duration="600600/30000s" audioRole="dialogue"/>
                                    </asset-clip>
                                </spine>
                                <sync-source sourceID="storyline">
                                    <audio-role-source role="dialogue" active="0"/>
                                </sync-source>
                            </sync-clip>
                        </spine>
                    </sequence>
                </project>
            </event>
        </library>
    </fcpxml>
    """

    func testSyncClipUsesMicAndKeepsContents() throws {
        let project = try FCPXMLProject(data: Data(Self.syncSample.utf8))
        let media = project.mediaToAnalyze()
        XCTAssertEqual(media.map(\.assetID), ["r3"])            // listens to the mic, not the camera
        XCTAssertEqual(media[0].url?.lastPathComponent, "MIC.WAV")

        // Mic file 2 s lines up with the start of the clip (local 3600 s).
        // Keep mic 2–7 s and 10–22 s  →  clip time 3600–3605 and 3608–3620.
        let plan = CutPlan(keep: [TimeRange(2, 7), TimeRange(10, 22)], cuts: [], duration: 30)
        let report = project.applyCuts(["r3": plan])
        XCTAssertEqual(report.clipsCut, 1)
        XCTAssertEqual(report.piecesCreated, 2)
        XCTAssertTrue(report.skippedClips.isEmpty)

        let doc = try XMLDocument(data: project.xmlData(), options: [])
        let pieces = try doc.nodes(forXPath: "/fcpxml/library/event/project/sequence/spine/sync-clip")
            .compactMap { $0 as? XMLElement }
        XCTAssertEqual(pieces.count, 2)
        let frame = Rational(1001, 30000)
        XCTAssertEqual(pieces[0].attr("start"), "3600s")
        let s1 = Rational(fcpxml: pieces[1].attr("start"))! - Rational(3600)
        XCTAssertEqual(s1.roundedMultiples(of: frame), 240)     // ≈ 8 s in
        for p in pieces {
            // Camera and mic are still inside every piece.
            XCTAssertEqual(try p.nodes(forXPath: ".//asset-clip").count, 2)
            XCTAssertEqual(p.elements(forName: "sync-source").count, 1)
        }
    }

    func testSyncClipKeepsPartsTheMicDidNotRecord() throws {
        let project = try FCPXMLProject(data: Data(Self.syncSample.utf8))
        // Pretend the mic file is only 6 s long (covers clip 3600–3604): a pause the
        // planner found at mic 3–5 s is cut, but everything after the mic ends stays.
        let plan = CutPlan(keep: [TimeRange(0, 3), TimeRange(5, 6)], cuts: [], duration: 6)
        project.applyCuts(["r3": plan])
        let doc = try XMLDocument(data: project.xmlData(), options: [])
        let seq = try doc.nodes(forXPath: "//project/sequence").first as! XMLElement
        // 20.02 s clip minus the 2 s pause.
        XCTAssertEqual(Rational(fcpxml: seq.attr("duration"))!.seconds, 18.02, accuracy: 0.05)
    }

    func testTrimmedMicDoesNotCutOutsideItsTimelineUse() throws {
        let xml = Self.syncSample.replacingOccurrences(of: "start=\"2s\" duration=\"600600/30000s\"",
                                                       with: "start=\"2s\" duration=\"1s\"")
        let project = try FCPXMLProject(data: Data(xml.utf8))
        let plan = CutPlan(keep: [TimeRange(0, 3), TimeRange(5, 30)], cuts: [], duration: 30)
        XCTAssertEqual(project.applyCuts(["r3": plan]).clipsCut, 0)
    }

    func testMutedConnectedSourceFallsBackToCamera() throws {
        let xml = Self.syncSample.replacingOccurrences(of: "sourceID=\"storyline\"", with: "sourceID=\"connected\"")
        let project = try FCPXMLProject(data: Data(xml.utf8))
        XCTAssertEqual(project.mediaToAnalyze().map(\.assetID), ["r2"])
    }

    func testDisabledMicIsNotUsed() throws {
        let xml = Self.syncSample.replacingOccurrences(of: "lane=\"-1\"", with: "lane=\"-1\" enabled=\"0\"")
        let project = try FCPXMLProject(data: Data(xml.utf8))
        XCTAssertFalse(project.mediaToAnalyze().contains { $0.assetID == "r3" })
        XCTAssertEqual(project.applyCuts(["r3": CutPlan(keep: [], cuts: [])]).clipsCut, 0)
    }

    func testRetimedClipIsLeftAlone() throws {
        let xml = Self.sample.replacingOccurrences(of: "<adjust-volume amount=\"2dB\"/>", with: """
            <timeMap><timept time="0s" value="3600s" interp="smooth2"/><timept time="10s" value="3620s" interp="smooth2"/></timeMap>
            """)
        XCTAssertTrue(xml.contains("<timeMap>"))
        let project = try FCPXMLProject(data: Data(xml.utf8))
        XCTAssertTrue(project.mediaToAnalyze().isEmpty)        // not worth transcribing
        let report = project.applyCuts(["r2": CutPlan(keep: [TimeRange(0, 5), TimeRange(8, 20)], cuts: [])])
        XCTAssertEqual(report.clipsCut, 0)
        XCTAssertEqual(report.skippedClips, ["IMG_0420"])
        let doc = try XMLDocument(data: project.xmlData(), options: [])
        XCTAssertEqual(try doc.nodes(forXPath: "//spine/asset-clip").count, 1)
    }

    static let sony = """
    <fcpxml version="1.11"><resources>
      <format id="p" frameDuration="1/30s"/><format id="s" frameDuration="1001/30000s"/>
      <asset id="a" name="C9647" format="s" start="3600s" duration="900s" hasAudio="1">
        <media-rep kind="original-media" src="file:///C9647.MP4"/>
      </asset></resources><project name="RAW"><sequence format="p" duration="600s"><spine>
        <asset-clip ref="a" start="361001/100s" duration="600s"><conform-rate srcFrameRate="29.97"/></asset-clip>
      </spine></sequence></project></fcpxml>
    """

    func testSonyConformKeepsSourceAndProjectFrameGridsSeparate() throws {
        for tag in ["srcFrameRate=\"29.97\"", "scaleEnabled=\"1\""] {
            let xml = Self.sony.replacingOccurrences(of: "srcFrameRate=\"29.97\"", with: tag)
            let project = try FCPXMLProject(data: Data(xml.utf8))
            XCTAssertEqual(project.mediaToAnalyze().first?.ranges, [TimeRange(10.01, 610.61)])
            // Remove project seconds 300 through 302, 60 Sony frames.
            let plan = CutPlan(keep: [TimeRange(0, 310.31), TimeRange(312.312, 610.61)], cuts: [], duration: 610.61)
            let report = project.applyCuts(["a": plan])
            XCTAssertEqual(report.newSeconds, 598)
            let pieces = try project.document.nodes(forXPath: "//spine/asset-clip").compactMap { $0 as? XMLElement }
            XCTAssertEqual(pieces.map { $0.attr("duration") }, ["300s", "298s"])
            XCTAssertEqual(pieces.last?.attr("offset"), "300s")
            XCTAssertEqual(Rational(fcpxml: pieces.last?.attr("start")), Rational(3912312, 1000))
            XCTAssertEqual(try project.document.nodes(forXPath: "//asset-clip/conform-rate").count, 2)
        }
    }

    func testUnsupportedTimingNamesSkippedSource() async throws {
        for (tag, reason) in [("<conform-rate srcFrameRate=\"24\"/>", "frame-rate"), ("<timeMap/>", "speed change")] {
            let xml = Self.sony.replacingOccurrences(of: "<conform-rate srcFrameRate=\"29.97\"/>", with: tag)
            do {
                _ = try await AutoCutPipeline().run(fcpxml: Data(xml.utf8))
                XCTFail("Unexpected edit")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("C9647"))
                XCTAssertTrue(error.localizedDescription.contains(reason))
            }
        }
    }

    func testConformRateWithoutSpeedChangeIsStillCut() throws {
        let xml = Self.sample.replacingOccurrences(of: "<adjust-volume amount=\"2dB\"/>",
                                                   with: "<conform-rate scaleEnabled=\"0\" srcFrameRate=\"29.97\"/>")
        let project = try FCPXMLProject(data: Data(xml.utf8))
        XCTAssertEqual(project.mediaToAnalyze().count, 1)
        let report = project.applyCuts(["r2": CutPlan(keep: [TimeRange(0, 5), TimeRange(8, 20)], cuts: [])])
        XCTAssertEqual(report.clipsCut, 1)
        XCTAssertTrue(report.skippedClips.isEmpty)
    }

    func testFadeInAtStartStaysAtStart() throws {
        // A cross dissolve between two gaps, away from the clip that gets cut.
        let xml = Self.sample
            .replacingOccurrences(of: "<spine>", with: """
                <spine>
                <gap name="Gap" offset="0s" duration="60060/30000s"/>
                <transition name="Fade" offset="30030/30000s" duration="30030/30000s"/>
                <gap name="Gap" offset="60060/30000s" duration="60060/30000s"/>
                """)
            .replacingOccurrences(of: "offset=\"0s\" name=\"IMG_0420\"", with: "offset=\"120120/30000s\" name=\"IMG_0420\"")
        let project = try FCPXMLProject(data: Data(xml.utf8))
        let report = project.applyCuts(["r2": CutPlan(keep: [TimeRange(0, 5), TimeRange(8, 20)], cuts: [])])
        XCTAssertEqual(report.droppedTransitions, 0)
        let doc = try XMLDocument(data: project.xmlData(), options: [])
        let transition = try doc.nodes(forXPath: "//spine/transition").first as! XMLElement
        // Originally 1 s before the end of the first gap (centred on the edit): still there.
        XCTAssertEqual(Rational(fcpxml: transition.attr("offset")), Rational(30030, 30000))

        // And one at the very start of the timeline keeps offset 0, not -half its length.
        let xml2 = Self.sample.replacingOccurrences(of: "<spine>", with: """
            <spine>
            <transition name="Fade In" offset="0s" duration="30030/30000s"/>
            """)
        let project2 = try FCPXMLProject(data: Data(xml2.utf8))
        let fresh = project2.applyCuts([:])
        XCTAssertEqual(fresh.droppedTransitions, 0)
        let doc2 = try XMLDocument(data: project2.xmlData(), options: [])
        let fade = try doc2.nodes(forXPath: "//spine/transition").first as! XMLElement
        XCTAssertEqual(fade.attr("offset"), "0s")
    }

    func testSyncClipKeepsOneTitleAndMarkerAndMicInEachPiece() throws {
        // Mic as a direct child of the synced clip (lane -1), plus a title and a
        // marker the user added on top.
        let inner = """
            <spine>
                <asset-clip ref="r2" offset="3600s" name="Camera" start="3600s" duration="600600/30000s" format="r1"/>
            </spine>
            <asset-clip ref="r3" lane="-1" offset="3600s" name="Mic" start="2s" duration="600600/30000s" audioRole="dialogue"/>
            <title ref="r9" lane="1" offset="3602s" name="Lower third" duration="60060/30000s"/>
            <marker start="3605s" duration="1001/30000s" value="Marker 1"/>
            <sync-source sourceID="storyline"/>
            """
        let open = Self.syncSample.range(of: "<spine>", range: Self.syncSample.range(of: "<sync-clip")!.upperBound..<Self.syncSample.endIndex)!
        let close = Self.syncSample.range(of: "</sync-clip>")!
        let xml = Self.syncSample.replacingCharacters(in: open.lowerBound..<close.lowerBound, with: inner)
        XCTAssertTrue(xml.contains("<title"))
        let project = try FCPXMLProject(data: Data(xml.utf8))
        XCTAssertEqual(project.mediaToAnalyze().map(\.assetID), ["r3"])
        let report = project.applyCuts(["r3": CutPlan(keep: [TimeRange(2, 7), TimeRange(10, 22)], cuts: [], duration: 30)])
        XCTAssertEqual(report.piecesCreated, 2)

        let doc = try XMLDocument(data: project.xmlData(), options: [])
        let pieces = try doc.nodes(forXPath: "//project/sequence/spine/sync-clip").compactMap { $0 as? XMLElement }
        XCTAssertEqual(pieces.count, 2)
        for p in pieces {
            XCTAssertEqual(p.elements(forName: "asset-clip").map { $0.attr("ref") }, ["r3"])   // mic kept
            XCTAssertEqual(p.elements(forName: "spine").count, 1)
            XCTAssertEqual(p.elements(forName: "sync-source").count, 1)
        }
        XCTAssertEqual(pieces.map { $0.elements(forName: "title").count }, [1, 0])
        XCTAssertEqual(pieces.map { $0.elements(forName: "marker").count }, [1, 0])
    }

    func testRejectsNonProject() {
        XCTAssertThrowsError(try FCPXMLProject(data: Data("<fcpxml version=\"1.11\"><resources/></fcpxml>".utf8)))
        XCTAssertThrowsError(try FCPXMLProject(data: Data("hello".utf8)))
    }

    func testSummaryCountsOnlyPausesInEachTimelineUse() async throws {
        let pipeline = AutoCutPipeline()
        pipeline.audioLoader = { _, _ in
            [Float](repeating: 0.3, count: 32_000) + [Float](repeating: 0, count: 16_000)
        }
        for copies in 0...2 {
            let clips = String(repeating: #"<asset-clip ref="a" start="11s" duration="2s"/>"#, count: copies)
            let xml = """
            <fcpxml><resources><format id="f" frameDuration="1/25s"/>
            <asset id="a" start="10s" duration="3s" src="file:///speech.wav"/></resources>
            <project><sequence format="f"><spine>
              <asset-clip ref="a" start="10s" duration="1s"/>
              \(clips)
            </spine></sequence></project></fcpxml>
            """
            let result = try await pipeline.run(fcpxml: Data(xml.utf8))
            XCTAssertEqual(result.report.clipsCut, copies)
            XCTAssertTrue(result.summary.hasPrefix("Removed \(copies) pause"), result.summary)
        }
    }

    func testRemovedAnchorProtectsConnectedFootage() throws {
        let xml = Self.sample.replacingOccurrences(of: "<title ref=\"r9\"", with: "<asset-clip ref=\"r2\"")
        let project = try FCPXMLProject(data: Data(xml.utf8))
        let report = project.applyCuts(["r2": CutPlan(keep: [TimeRange(3, 20)], cuts: [])])
        XCTAssertEqual(report.clipsCut, 0)
        XCTAssertTrue(report.warnings.first?.contains("anchor") == true)
        XCTAssertEqual(try project.document.nodes(forXPath: "//asset-clip/asset-clip").count, 1)
    }

    static let plain = sample.split(separator: "\n").filter { !$0.contains("<marker") && !$0.contains("<title") }.joined(separator: "\n")

    func testEmptyEditRestoresOriginalAndWarns() async throws {
        let pipeline = AutoCutPipeline()
        pipeline.audioLoader = { _, _ in [Float](repeating: 0.001, count: 320_320) }
        let result = try await pipeline.run(fcpxml: Data(Self.plain.utf8))
        XCTAssertEqual(result.report.newSeconds, 20.02, accuracy: 0.001)
        XCTAssertEqual(result.report.clipsCut, 0)
        XCTAssertTrue(result.summary.contains("⚠️"))
        XCTAssertTrue(String(decoding: result.fcpxml, as: UTF8.self).contains("adjust-volume"))
    }

    func testTranscriptionFailureKeepsPauseAnalysis() async throws {
        final class Offline: SpeechTranscriber {
            func words(for samples: [Float]) async throws -> [Word] { throw URLError(.notConnectedToInternet) }
        }
        let pipeline = AutoCutPipeline(transcriber: Offline())
        pipeline.audioLoader = { _, _ in [Float](repeating: 0.3, count: 32_000) + [Float](repeating: 0, count: 16_000) }
        let result = try await pipeline.run(fcpxml: Data(Self.sample.utf8))
        XCTAssertEqual(result.report.pausesRemoved, 1)
        XCTAssertTrue(result.summary.contains("pauses only"))
    }

    func testBoundedReadsPreservePauseAcrossChunksAndFileOffsets() async throws {
        let xml = """
        <fcpxml><resources><format id="f" frameDuration="1/25s"/>
        <asset id="a" start="3600s" duration="3600s" src="file:///speech.wav"/></resources>
        <project><sequence format="f" duration="64s"><spine>
          <asset-clip ref="a" start="3700s" duration="62s"/>
          <asset-clip ref="a" start="3701s" duration="1s"/>
          <asset-clip ref="a" start="5400s" duration="1s"/>
        </spine></sequence></project></fcpxml>
        """
        let pipeline = AutoCutPipeline()
        pipeline.settings.padding = 0
        var reads: [TimeRange] = []
        pipeline.audioLoader = { _, range in
            reads.append(range)
            var samples = [Float](repeating: 0.3, count: Int(range.duration * 16_000))
            if range.end == 160 {
                samples.replaceSubrange((samples.count - 6400)..., with: repeatElement(0, count: 6400))
                samples.removeLast(6) // AVFoundation resampling 48 kHz AAC to 16 kHz
            }
            if range.start == 160 { samples.replaceSubrange(0..<6400, with: repeatElement(0, count: 6400)) }
            return samples
        }
        var progress: [Double] = []
        let result = try await pipeline.run(fcpxml: Data(xml.utf8)) { value, _ in progress.append(value) }
        XCTAssertEqual(progress.first, 0)
        XCTAssertEqual(progress.last, 1)
        XCTAssertEqual(progress, progress.sorted())
        XCTAssertTrue(progress.contains { $0 > 0.5 && $0 < 0.98 })
        XCTAssertEqual(reads, [TimeRange(100, 160), TimeRange(160, 162), TimeRange(1800, 1801)])
        XCTAssertEqual(result.plans["a"]?.cuts.first?.range, TimeRange(159.6, 160.4))
        XCTAssertEqual(result.report.newSeconds, 63.2, accuracy: 0.001)
    }

    func testOverlappingTranscriptWindowsKeepOneBoundaryWord() async throws {
        final class Boundary: SpeechTranscriber {
            func words(for samples: [Float]) async throws -> [Word] {
                samples.count == 61 * 16_000 ? [Word("um", 59.8, 60.2)] : [Word("um", 0.8, 1.2)]
            }
        }
        let xml = Self.sample.replacingOccurrences(of: "600600/30000s", with: "63s")
        let pipeline = AutoCutPipeline(transcriber: Boundary())
        var reads: [TimeRange] = []
        pipeline.audioLoader = { _, range in
            reads.append(range)
            return [Float](repeating: 0.3, count: Int(range.duration * 16_000))
        }
        let result = try await pipeline.run(fcpxml: Data(xml.utf8))
        XCTAssertEqual(reads, [TimeRange(0, 61), TimeRange(59, 63)])
        XCTAssertEqual(result.report.fillersRemoved, 1)
        let cut = try XCTUnwrap(result.plans["r2"]?.cuts.first)
        XCTAssertEqual(cut.range.start, 59.76, accuracy: 0.001)
        XCTAssertEqual(cut.range.end, 60.24, accuracy: 0.001)
    }

    func testLargeEditWarnsButKeepsRemainingFootage() throws {
        let project = try FCPXMLProject(data: Data(Self.plain.utf8))
        let report = project.applyCuts(["r2": CutPlan(keep: [TimeRange(0, 0.4)], cuts: [])])
        XCTAssertEqual(report.newSeconds, 0.4004, accuracy: 0.001)
        let result = AutoCutResult(fcpxml: project.xmlData(), report: report, plans: [:], problems: [], media: [], original: Data(Self.plain.utf8))
        XCTAssertTrue(result.summary.contains("→ <1s"))
        XCTAssertTrue(report.warnings.first?.contains("80%") == true)
    }

    func testCLIRejectsInputAliasesBeforeAnalysis() throws {
        let files = FileManager.default
        let bundle = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".fcpxmld")
        try files.createDirectory(at: bundle, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: bundle) }
        let xml = bundle.appendingPathComponent("Info.fcpxml")
        let alias = bundle.appendingPathComponent("alias.fcpxml")
        try Data(Self.sample.utf8).write(to: xml)
        try files.linkItem(at: xml, to: alias)
        #if os(macOS)
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        #else
        let products = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
        for input in [xml, bundle] {
            let task = Process(), errors = Pipe()
            task.executableURL = products.appendingPathComponent("autocut")
            task.arguments = [input.path, "--no-fillers", "-o", input == xml ? xml.path : alias.path]
            task.standardError = errors
            try task.run()
            task.waitUntilExit()
            XCTAssertEqual(task.terminationStatus, 1)
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertTrue(message.contains("won't overwrite"), message)
            XCTAssertEqual(try Data(contentsOf: xml), Data(Self.sample.utf8))
        }
    }

    func testCancellationDuringDecodeDoesNotExport() async throws {
        let pipeline = AutoCutPipeline()
        pipeline.audioLoader = { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return [Float](repeating: 0, count: 32_000)
        }
        let job = Task { try await pipeline.run(fcpxml: Data(Self.plain.utf8)) }
        do { _ = try await job.value; XCTFail("Cancelled edit returned XML") }
        catch is CancellationError {}
    }

    func testPipelineWithFakeAudioAndTranscript() async throws {
        final class FakeTranscriber: SpeechTranscriber {
            func words(for samples: [Float]) async throws -> [Word] {
                [Word("Hey", 0.2, 0.6), Word("um", 0.7, 1.2), Word("guys", 1.25, 1.7)]
            }
        }
        let sr = 16_000.0
        let speech = (0..<Int(2 * sr)).map { Float(0.3 * sin(Double($0) * 0.1)) }
        let quiet = [Float](repeating: 0, count: Int(3 * sr))
        let pipeline = AutoCutPipeline(transcriber: FakeTranscriber())
        pipeline.audioLoader = { _, _ in speech + quiet + speech }   // 7 s total, 3 s pause in the middle

        let result = try await pipeline.run(fcpxml: Data(Self.sample.utf8))
        XCTAssertEqual(result.plans["r2"]?.fillerCount, 1)
        XCTAssertEqual(result.plans["r2"]?.pauseCount, 1)
        XCTAssertTrue(result.summary.contains("1 filler word"))
        let cuts = try XCTUnwrap(result.plans["r2"]?.cuts)
        let reviewed = try await result.reviewed(excluding: ["r2": [cuts[0].range]])
        XCTAssertEqual(reviewed.report.fillersRemoved, 0)
        XCTAssertEqual(reviewed.report.pausesRemoved, 1)
        let restored = try await result.reviewed(excluding: ["r2": Set(cuts.map(\.range))])
        XCTAssertEqual(restored.report.clipsCut, 0)
        XCTAssertEqual(restored.report.projectNames, ["My Video (AutoCut)"])
        XCTAssertEqual(restored.report.newSeconds, 20.02, accuracy: 0.001)
    }
}

final class SettingsTests: XCTestCase {
    func testOldSavedSettingsMissingKeysStillLoad() throws {
        let s = try JSONDecoder().decode(AutoCutSettings.self, from: Data(#"{"minPause": 1.0}"#.utf8))
        XCTAssertEqual(s.minPause, 1.0)
        XCTAssertEqual(s.padding, AutoCutSettings().padding)
        XCTAssertEqual(s.model, AutoCutSettings().model)
    }

    func testRoundTrip() throws {
        var s = AutoCutSettings(); s.extraFillers = ["you know"]; s.silenceThresholdDB = -40; s.cutFillers = false
        let back = try JSONDecoder().decode(AutoCutSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }
}
