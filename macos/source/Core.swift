import Foundation
import ScreenCaptureKit

struct SpeechGate {
    var threshold: Double = 0.004
    var silenceLimit: Double = 0.9
    private(set) var active = false
    private var elapsed = 0.0
    private var quiet = 0.0
    private var preroll = Data()

    mutating func consume(_ pcm: Data, rms: Double) -> (audio: Data, commit: Bool) {
        let duration = Double(pcm.count) / 48000.0
        if !active {
            preroll.append(pcm)
            if preroll.count > 14400 { preroll.removeFirst(preroll.count - 14400) }
            guard rms >= threshold else { return (Data(), false) }
            active = true
            elapsed = Double(preroll.count) / 48000.0
            quiet = 0
            let audio = preroll
            preroll = Data()
            return (audio, false)
        }
        elapsed += duration
        quiet = rms < threshold ? quiet + duration : 0
        let commit = (quiet >= silenceLimit && elapsed >= 0.3) || elapsed >= 18
        if commit { active = false; elapsed = 0; quiet = 0 }
        return (pcm, commit)
    }

    mutating func flush() -> Bool {
        let shouldCommit = active && elapsed >= 0.12
        active = false; elapsed = 0; quiet = 0; preroll = Data()
        return shouldCommit
    }
}

// Commit acknowledgements arrive in input order; final transcriptions may not.
struct TranscriptLedger {
    var order: [String] = []
    var partials: [String: String] = [:]
    var finals: [String: String] = [:]
    var delivered = Set<String>()
    var failures = Set<String>()

    mutating func ingest(_ e: [String: Any]) -> [String] {
        let type = e["type"] as? String ?? ""
        guard let id = e["item_id"] as? String else { return [] }
        if type == "input_audio_buffer.committed", !order.contains(id) { order.append(id) }
        if type == "conversation.item.input_audio_transcription.delta" {
            partials[id, default: ""] += e["delta"] as? String ?? ""
        }
        if type == "conversation.item.input_audio_transcription.completed" {
            finals[id] = e["transcript"] as? String ?? ""
            partials.removeValue(forKey: id)
        }
        if type == "conversation.item.input_audio_transcription.failed" {
            failures.insert(id); partials.removeValue(forKey: id)
        }
        var ready: [String] = []
        for id in order where !delivered.contains(id) {
            if failures.contains(id) { delivered.insert(id); continue }
            guard let final = finals[id] else { break }
            ready.append(final); delivered.insert(id)
        }
        return ready
    }
    var partialText: String { order.compactMap { partials[$0] }.joined(separator: " ") }
}

struct AnswerEnvelope {
    let raw: String
    var none: Bool { raw.trimmingCharacters(in: .whitespacesAndNewlines) == "NONE" }
    var question: String {
        guard let start = raw.range(of: "QUESTION:"), let end = raw.range(of: "\nANSWER:") else { return "" }
        return String(raw[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var answer: String {
        guard let start = raw.range(of: "\nANSWER:") else { return "" }
        let tail = raw[start.upperBound...]
        let end = tail.range(of: "\nSUPPORT:")?.lowerBound ?? tail.endIndex
        return String(tail[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var support: String {
        guard let start = raw.range(of: "\nSUPPORT:") else { return "" }
        return String(raw[start.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum AssistantError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let s) = self { return s }; return nil }
}

enum CaptureAccess {
    static func failure(_ error: NSError) -> String {
        if error.domain == SCStreamErrorDomain, error.code == -3801 {
            return "macOS 拒绝了当前应用版本的捕获请求（-3801）。如果权限开关已开启，请用 ⌘Q 完全退出应用再重新打开；若仍失败，在录屏权限列表中仅移除旧的 SURF Meeting Assistant 条目，再用 + 添加当前应用并授权。"
        }
        return "无法获取可捕获的音频来源：\(error.localizedDescription)（\(error.domain)，\(error.code)）。"
    }
}

enum API {
    static let responseURL = URL(string: "https://api.openai.com/v1/responses")!
    static let transcriptionURL = URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!
    static func session(model: String, surf: Bool = true) -> [String: Any] {
        ["type": "session.update", "session": ["type": "transcription", "audio": ["input": [
            "format": ["type": "audio/pcm", "rate": 24000],
            "transcription": ["model": model, "languages": ["en"], "delay": "low",
                "prompt": surf ? "English research discussion on temperature sensing, calibration and moving averages." : "English meeting, technical interview and research discussion.",
                "keywords": surf ? ["temperature", "calibration", "moving average", "standard deviation"] : []],
            "turn_detection": NSNull()
        ]]]]
    }
    static func json(_ value: [String: Any]) throws -> String {
        String(data: try JSONSerialization.data(withJSONObject: value), encoding: .utf8)!
    }
    static func event(_ dataLine: String) -> [String: Any]? {
        guard dataLine.hasPrefix("data: "), let data = dataLine.dropFirst(6).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    static func friendly(_ code: Int) -> String {
        switch code {
        case 401: return "API 密钥无效，请检查后重试。"
        case 403: return "当前账号或网络没有接口访问权限。"
        case 429: return "接口限流或余额不足，请检查 API 账单，稍后重试。"
        default: return "接口请求失败（HTTP \(code)）。请检查网络和模型名称。"
        }
    }
}
