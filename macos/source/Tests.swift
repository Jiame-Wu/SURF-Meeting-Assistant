import Foundation
import ScreenCaptureKit

@main
struct CoreTests {
    static func main() throws {
        var checks = 0
        func expect(_ condition: Bool, _ message: String) {
            precondition(condition, message); checks += 1
        }
        let pcm = Data(repeating: 0, count: 4800)
        var gate = SpeechGate()
        for _ in 0..<15 {
            let p = gate.consume(pcm, rms: 0)
            expect(p.audio.isEmpty && !p.commit, "Silence must not be sent or committed")
        }
        let start = gate.consume(pcm, rms: 0.02)
        expect(start.audio.count == 14400 && !start.commit, "Speech includes 300ms preroll")
        for _ in 0..<4 { _ = gate.consume(pcm, rms: 0.02) }
        var commits = 0
        for _ in 0..<12 { if gate.consume(pcm, rms: 0).commit { commits += 1 } }
        expect(commits == 1, "Utterance must commit once after silence")
        expect(!gate.flush(), "Idle flush must not produce an empty commit")
        _ = gate.consume(pcm, rms: 0.1)
        _ = gate.consume(pcm, rms: 0.1)
        expect(gate.flush(), "User can commit an active utterance")
        _ = gate.consume(pcm, rms: 0.1)
        commits = 0
        for _ in 0..<200 { if gate.consume(pcm, rms: 0.1).commit { commits += 1 } }
        expect(commits >= 1, "Continuous speech must be split before buffer overflow")

        var ledger = TranscriptLedger()
        _ = ledger.ingest(["type":"input_audio_buffer.committed","item_id":"first"])
        _ = ledger.ingest(["type":"input_audio_buffer.committed","item_id":"second"])
        expect(ledger.ingest(["type":"conversation.item.input_audio_transcription.completed","item_id":"second","transcript":"Second"]).isEmpty,
               "Later completion must wait for earlier speech")
        expect(ledger.ingest(["type":"conversation.item.input_audio_transcription.completed","item_id":"first","transcript":"First"]) == ["First","Second"],
               "Completions must be delivered in spoken order")
        expect(ledger.ingest(["type":"conversation.item.input_audio_transcription.completed","item_id":"first","transcript":"Duplicate"]).isEmpty,
               "Completion retries must not create duplicate answers")
        _ = ledger.ingest(["type":"input_audio_buffer.committed","item_id":"third"])
        _ = ledger.ingest(["type":"input_audio_buffer.committed","item_id":"fourth"])
        _ = ledger.ingest(["type":"conversation.item.input_audio_transcription.completed","item_id":"fourth","transcript":"Fourth"])
        expect(ledger.ingest(["type":"conversation.item.input_audio_transcription.failed","item_id":"third"]) == ["Fourth"],
               "Failed transcription must not permanently block later turns")
        let body = "QUESTION: Why PbS?\nANSWER:\nPbS absorbs NIR light.\nSUPPORT:\nPaper, page 2."
        let result = AnswerEnvelope(raw: body)
        expect(result.question == "Why PbS?", "Question parsed")
        expect(result.answer == "PbS absorbs NIR light.", "Spoken answer excludes source notes")
        expect(result.support == "Paper, page 2.", "Evidence parsed separately")
        expect(AnswerEnvelope(raw: "NONE\n").none, "Non-question suppressed")
        expect(AnswerEnvelope(raw: "QUESTION: Incomplete").answer.isEmpty, "Partial protocol never shown as answer")
        let event = API.event("data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hello\"}")
        expect(event?["delta"] as? String == "Hello", "Streaming event decoded")
        expect(API.event("data: [DONE]") == nil, "SSE terminator safely ignored")
        let session = API.session(model: "gpt-live-transcribe")
        expect((session["session"] as? [String:Any])?["type"] as? String == "transcription", "Transcription session type")
        _ = try API.json(session)
        let denied = CaptureAccess.failure(NSError(domain: SCStreamErrorDomain, code: -3801))
        expect(denied.contains("⌘Q") && denied.contains("-3801"), "OS permission denial gets restart guidance")
        let other = CaptureAccess.failure(NSError(domain: "audio-test", code: -12))
        expect(other.contains("audio-test") && other.contains("-12") && !other.contains("权限开关"), "Non-permission errors retain actual diagnostic")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let libraryURL = folder.appendingPathComponent("library.json")
        let library = MaterialsStore(url: libraryURL, paper: "SURF_CONTENT", literature: "REFERENCE_CONTENT")
        try library.add(name: "Algorithm.pdf", text: "PAGE 1\nALGORITHM_CONTENT", pages: 1)
        var algorithm = library.docs.last!; algorithm.role = "self"; try library.update(algorithm)
        var surf = library.docs[0]; surf.enabled = false; try library.update(surf)
        var references = library.docs[1]; references.enabled = false; try library.update(references)
        try library.setMode(.interview)
        let reopened = MaterialsStore(url: libraryURL, paper: "replacement seed")
        expect(reopened.docs.count == 3 && reopened.mode == .interview, "Import and scene persist across restart")
        expect(reopened.docs.last!.pages == 1 && reopened.docs.last!.role == "self", "PDF metadata and ownership persist")
        let onlyAlgorithm = try reopened.context()
        expect(onlyAlgorithm.contains("ALGORITHM_CONTENT") && !onlyAlgorithm.contains("SURF_CONTENT") && !onlyAlgorithm.contains("REFERENCE_CONTENT"), "Only enabled sources are sent")
        expect(!onlyAlgorithm.contains("fictional temperature sensor"), "SURF limits do not contaminate other papers")
        expect(onlyAlgorithm.contains("user-provided own work"), "Own-work role is included in prompt")
        try reopened.remove(algorithm.id)
        do { _ = try reopened.context(); preconditionFailure("Empty selection must be rejected") } catch { checks += 1 }
        try reopened.setMode(.retellChinese)
        expect(try reopened.context().contains("[]"), "Retelling works without background")
        try reopened.add(name: "Too many selected chars", text: String(repeating: "x", count: 170000))
        do { _ = try reopened.context(); preconditionFailure("Oversized selection must not truncate") } catch { checks += 1 }
        let brokenURL = folder.appendingPathComponent("broken.json")
        try "BROKEN ORIGINAL".write(to: brokenURL, atomically: true, encoding: .utf8)
        let broken = MaterialsStore(url: brokenURL, paper: "fallback")
        expect(!broken.warning.isEmpty, "Corrupt library alerts the user")
        do { try broken.add(name: "new", text: "new"); preconditionFailure("Corrupt storage must not be overwritten") } catch { checks += 1 }
        expect(try String(contentsOf: brokenURL) == "BROKEN ORIGINAL", "Corrupt file preserved")
        let textURL = folder.appendingPathComponent("resume.md")
        try "# My project\nI implemented an algorithm.".write(to: textURL, atomically: true, encoding: .utf8)
        expect(try LocalDocumentReader.read(textURL).text.contains("implemented"), "Actual local Markdown import works")
        let utf16URL = folder.appendingPathComponent("utf16.txt")
        try Data([255, 254] + Array("背景资料".data(using: .utf16LittleEndian)!)).write(to: utf16URL)
        expect(try LocalDocumentReader.read(utf16URL).text == "背景资料", "UTF16 text import works")
        if CommandLine.arguments.count > 1 {
            let sample = try LocalDocumentReader.read(URL(fileURLWithPath: CommandLine.arguments[1]))
            expect(sample.pages == 14 && sample.text.contains("Trace-based Just-in-Time"), "Actual 14-page PDF imports with text and page boundaries")
        }
        print("Passed \(checks) core checks. Live OpenAI and Zoom integration not exercised.")
    }
}
