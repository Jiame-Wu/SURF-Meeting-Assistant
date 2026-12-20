import SwiftUI
import AppKit
import ScreenCaptureKit
import AVFoundation
import PDFKit
import UniformTypeIdentifiers

final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "research-assistant.audio")
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var pending = Data()
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000,
                                             channels: 1, interleaved: false)!
    var onAudio: ((Data, Double) -> Void)?
    var onError: ((String) -> Void)?

    func prepare(zoomOnly: Bool) async throws {
        // The legacy CoreGraphics preflight can disagree with the effective
        // ScreenCaptureKit grant. Use the real API as the authority; it still
        // enforces macOS permission and never bypasses an OS denial.
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw AssistantError.message(CaptureAccess.failure(error as NSError))
        }
        guard let display = content.displays.first else { throw AssistantError.message("没有找到可用显示器。") }
        let filter: SCContentFilter
        if zoomOnly {
            let zoom = content.applications.filter { $0.bundleIdentifier.lowercased().contains("zoom") }
            guard !zoom.isEmpty else { throw AssistantError.message("请先打开 Zoom 桌面客户端，再点击开始。如果使用浏览器参会，请选择系统音频。") }
            filter = SCContentFilter(display: display, including: zoom, exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display,
                                     excludingApplications: content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier },
                                     exceptingWindows: [])
        }
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 24000
        config.channelCount = 1
        config.width = 8; config.height = 8
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        let candidate = SCStream(filter: filter, configuration: config, delegate: self)
        try candidate.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        // ScreenCaptureKit expects a screen sink. Frames are discarded immediately.
        try candidate.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        stream = candidate
    }

    func start() async throws { try await stream?.startCapture() }
    func stop() async { try? await stream?.stopCapture(); stream = nil }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError?("音频捕获中断：\(error.localizedDescription)")
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        processAudio(sample)
    }
    func processAudio(_ sample: CMSampleBuffer) {
        guard sample.isValid, let desc = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return }
        var description = asbd.pointee
        guard let format = AVAudioFormat(streamDescription: &description) else { return }
        let count = AVAudioFrameCount(sample.numSamples)
        guard count > 0, let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return }
        input.frameLength = count
        var size = 0
        var block: CMBlockBuffer?
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: &size,
            bufferListOut: nil, bufferListSize: 0, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &block)
        guard size > 0 else { return }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        let list = storage.bindMemory(to: AudioBufferList.self, capacity: 1)
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil,
            bufferListOut: list, bufferListSize: size, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &block)
        guard status == noErr else { return }
        let source = UnsafeMutableAudioBufferListPointer(list)
        let target = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
        guard source.count == target.count else { return }
        for i in 0..<source.count {
            if let from = source[i].mData, let to = target[i].mData {
                memcpy(to, from, min(Int(source[i].mDataByteSize), Int(target[i].mDataByteSize)))
            }
        }
        if inputFormat != format {
            inputFormat = format
            converter = AVAudioConverter(from: format, to: outputFormat)
        }
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: outputFormat,
                frameCapacity: AVAudioFrameCount(ceil(Double(count) * 24000 / format.sampleRate)) + 32) else { return }
        var used = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, status in
            if used { status.pointee = .noDataNow; return nil }
            used = true; status.pointee = .haveData; return input
        }
        if result == .error {
            onError?("音频格式转换失败。请停止后重试。")
            return
        }
        guard let samples = output.floatChannelData?[0] else { return }
        for i in 0..<Int(output.frameLength) {
            let value = samples[i].isFinite ? max(-1, min(1, samples[i])) : 0
            var pcm = Int16(value * 32767).littleEndian
            withUnsafeBytes(of: &pcm) { pending.append(contentsOf: $0) }
        }
        while pending.count >= 4800 {
            let bytes = Data(pending.prefix(4800)); pending.removeFirst(4800)
            let energy: Double = bytes.withUnsafeBytes { raw in
                let values = raw.bindMemory(to: Int16.self)
                return values.reduce(0.0) { $0 + pow(Double(Int16(littleEndian: $1)) / 32768, 2) }
            }
            onAudio?(bytes, sqrt(energy / 2400))
        }
    }
}

@MainActor
final class RealtimeClient {
    private let session: URLSession
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var continuation: AsyncStream<String>.Continuation?
    var onEvent: (([String: Any]) -> Void)?
    var onError: ((String) -> Void)?
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 3600
        session = URLSession(configuration: config)
    }
    private func parse(_ message: URLSessionWebSocketTask.Message) throws -> [String: Any] {
        let data: Data
        switch message { case .string(let s): data = Data(s.utf8); case .data(let d): data = d; @unknown default: data = Data() }
        guard let e = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AssistantError.message("转写接口返回了无法识别的数据。")
        }
        if e["type"] as? String == "error" {
            let info = e["error"] as? [String: Any] ?? [:]
            throw AssistantError.message(info["message"] as? String ?? "转写接口失败。")
        }
        return e
    }
    func connect(key: String, model: String, surf: Bool = true) async throws {
        var request = URLRequest(url: API.transcriptionURL)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let ws = session.webSocketTask(with: request)
        socket = ws; ws.resume()
        let timeout = Task { try? await Task.sleep(for: .seconds(20)); if !Task.isCancelled { ws.cancel(with: .goingAway, reason: nil) } }
        defer { timeout.cancel() }
        _ = try parse(await ws.receive())
        try await ws.send(.string(API.json(API.session(model: model, surf: surf))))
        while true {
            let e = try parse(await ws.receive())
            if ["session.updated", "transcription_session.updated"].contains(e["type"] as? String ?? "") { break }
        }
        let (messages, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingOldest(120))
        self.continuation = continuation
        sendTask = Task { [weak self] in
            do {
                for await message in messages { try Task.checkCancellation(); try await ws.send(.string(message)) }
            } catch { if !Task.isCancelled { self?.onError?("音频发送失败，已停止监听。\(error.localizedDescription)") } }
        }
        receiveTask = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await ws.receive()
                    guard let self else { return }
                    let e = try self.parse(message)
                    self.onEvent?(e)
                }
            } catch { if !Task.isCancelled { self?.onError?("实时转写连接中断，已停止监听。\(error.localizedDescription)") } }
        }
    }
    func enqueue(_ value: [String: Any]) {
        guard let s = try? API.json(value) else { return }
        if let result = continuation?.yield(s), case .dropped = result {
            onError?("网络速度不足，音频队列已满。请停止后重试。")
        }
    }
    func close() {
        continuation?.finish(); continuation = nil
        sendTask?.cancel(); receiveTask?.cancel()
        socket?.cancel(with: .normalClosure, reason: nil); socket = nil
        session.invalidateAndCancel()
    }
}

struct TranscriptLine: Identifiable {
    let id = UUID()
    let text: String
    let time = Date()
    var revision = 0
}
struct AnswerCard: Identifiable {
    let id = UUID()
    var question: String
    var answer: String
    var support: String
    let time = Date()
    var revision = 0
}

@MainActor
final class MeetingModel: ObservableObject {
    @Published var key = ""
    @Published var responseModel = "gpt-5.5"
    @Published var transcriptionModel = "gpt-live-transcribe"
    @Published var zoomOnly = true
    @Published var autoAnswer = true
    @Published var liveWeb = false
    @Published var alwaysOnTop = false
    @Published var running = false
    @Published var connecting = false
    @Published var answering = false
    @Published var demo = false
    @Published var status = "准备就绪 · 尚未监听"
    @Published var error = ""
    @Published var level = 0.0
    @Published var threshold = 0.004
    @Published var partial = ""
    @Published var lines: [TranscriptLine] = []
    @Published var cards: [AnswerCard] = []
    @Published var currentQuestion = ""
    @Published var currentAnswer = ""
    @Published var currentSupport = ""
    @Published var manual = ""
    @Published var importing = false
    @Published var libraryRevision = 0
    @Published var importProgress = ""
    @Published var libraryError = ""
    let materials: MaterialsStore
    private let generalInstructions: String
    @Published var showSettings = true
    private var capture: AudioCapture?
    private var client: RealtimeClient?
    private var gate = SpeechGate()
    private var ledger = TranscriptLedger()
    private var generation = UUID()
    private var answerTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var pendingPassages: [String] = []
    private var jobs: [(String, Bool)] = []
    private var demoTask: Task<Void, Never>?
    private var lastAudio = Date()
    private var meterTask: Task<Void, Never>?
    private var responseSession: URLSession?

    init() {
        func resource(_ name: String, _ ext: String) -> String {
            Bundle.main.url(forResource: name, withExtension: ext).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        materials = MaterialsStore(url: base.appendingPathComponent("SURF Meeting Assistant/background-library.json"), paper: resource("paper", "txt"), literature: resource("literature", "md"))
        generalInstructions = resource("general-instructions", "txt")
        error = materials.warning; libraryError = materials.warning
        if let env = ProcessInfo.processInfo.environment["OPENAI_API_KEY"] { key = env }
    }
    var latest: AnswerCard? { cards.last }
    var active: Bool { running || connecting }

    func start() {
        guard !active, !answering, !importing else { return }
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = "请在设置中填写 OpenAI API 密钥。密钥仅保留在本次运行内存中。"; showSettings = true; return
        }
        do { _ = try materials.context() } catch { self.error = error.localizedDescription; return }
        stopDemo(); error = ""; demo = false; connecting = true; status = "正在检查音频权限…"
        generation = UUID(); let token = generation
        ledger = TranscriptLedger(); gate = SpeechGate(); gate.threshold = threshold
        pendingPassages.removeAll(); jobs.removeAll()
        let capture = AudioCapture(); self.capture = capture
        let client = RealtimeClient(); self.client = client
        capture.onAudio = { [weak self] data, rms in Task { @MainActor in
            guard let self, self.generation == token, self.running else { return }
            self.consumeAudio(data, rms: rms)
        } }
        let failure: (String) -> Void = { [weak self] message in Task { @MainActor in
            guard let self, self.generation == token else { return }
            self.error = message; self.stop()
        } }
        capture.onError = failure; client.onError = failure
        client.onEvent = { [weak self] e in
            guard let self, self.generation == token else { return }
            let ready = self.ledger.ingest(e)
            self.partial = self.ledger.partialText
            if e["type"] as? String == "conversation.item.input_audio_transcription.failed" {
                self.error = "一段音频转写失败，已跳过。后续语音将继续处理。"
            }
            for text in ready { self.acceptTranscript(text) }
        }
        startTask = Task {
            do {
                try await capture.prepare(zoomOnly: zoomOnly)
                try Task.checkCancellation()
                status = "音频来源已就绪 · 正在连接转写接口…"
                try await client.connect(key: key.trimmingCharacters(in: .whitespacesAndNewlines), model: transcriptionModel, surf: materials.surf)
                try Task.checkCancellation()
                try await capture.start()
                guard generation == token else { await capture.stop(); return }
                connecting = false; running = true; showSettings = false
                lastAudio = Date(); status = "正在监听 · 等待英文语音"
                meterTask = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled, generation == token, running else { return }
                        if Date().timeIntervalSince(lastAudio) > 3 { level = 0; status = "正在监听 · 暂无音频，请确认已加入电脑音频" }
                    }
                }
            } catch {
                if generation == token { self.error = "无法开始：\(error.localizedDescription)"; stop() }
            }
        }
    }

    func stop() {
        if answering {
            currentQuestion = cards.last?.question ?? ""
            currentAnswer = cards.last?.answer ?? ""
            currentSupport = cards.last?.support ?? ""
        }
        generation = UUID()
        startTask?.cancel(); startTask = nil
        debounceTask?.cancel(); meterTask?.cancel()
        answerTask?.cancel(); answerTask = nil
        responseSession?.invalidateAndCancel(); responseSession = nil
        client?.close(); client = nil
        if let capture { Task { await capture.stop() } }
        capture = nil
        running = false; connecting = false; answering = false; level = 0; partial = ""
        pendingPassages.removeAll(); jobs.removeAll()
        status = "已停止 · 音频接入已关闭"
    }
    private func consumeAudio(_ data: Data, rms: Double) {
        lastAudio = Date(); level = min(1, rms * 18)
        gate.threshold = threshold
        let packet = gate.consume(data, rms: rms)
        if !packet.audio.isEmpty { client?.enqueue(["type": "input_audio_buffer.append", "audio": packet.audio.base64EncodedString()]) }
        if packet.commit { client?.enqueue(["type": "input_audio_buffer.commit"]) }
        status = rms >= threshold ? "正在监听 · 收到语音" : "正在监听 · 等待英文语音"
    }
    func commitNow() {
        guard running, gate.flush() else { return }
        client?.enqueue(["type": "input_audio_buffer.commit"])
    }
    private func acceptTranscript(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lines.append(TranscriptLine(text: text, revision: libraryRevision))
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
        guard autoAnswer else { return }
        pendingPassages.append(text)
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: .seconds(1.1))
            guard !Task.isCancelled else { return }
            let passage = pendingPassages.joined(separator: " "); pendingPassages.removeAll()
            queueAnswer(passage, forced: false)
        }
    }
    func askManual() {
        let question = manual.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        stopDemo(); demo = false
        queueAnswer(question, forced: true); manual = ""
    }
    func answerLast() {
        guard let last = lines.last(where: { $0.revision == libraryRevision }) else { return }
        queueAnswer(last.text, forced: true)
    }
    private func queueAnswer(_ text: String, forced: Bool) {
        guard !key.isEmpty else { error = "请先填写 API 密钥。"; showSettings = true; return }
        guard !importing else { error = "请等待资料导入完成。"; return }
        do { _ = try materials.context() } catch { self.error = error.localizedDescription; return }
        // Combine adjacent automatic turns while a response is in flight so
        // the assistant does not accumulate a stale per-sentence backlog.
        if !forced, let last = jobs.indices.last, !jobs[last].1 {
            jobs[last].0 += "\n" + text
        } else if forced {
            jobs.insert((text, true), at: 0)
        } else {
            jobs.append((text, false))
        }
        runNext()
    }
    private func instructions(forced: Bool) -> String {
        let policy = materials.mode.retell ? "Retell the LATEST passage. Do not require a question." : forced ? "The latest passage is a request that must be answered." : "Determine whether the LATEST passage contains a completed question or an implicit request addressed to the presenter. If it is only a statement, noise, an unfinished question, or repeats an already answered question without new detail, return exactly NONE. Use earlier context for follow-ups, never answer an earlier question just because it appears in context."
        return policy + "\n" + generalInstructions + "\n" + materials.mode.style + ((try? materials.context()) ?? "")
    }
    private func runNext() {
        guard !answering, !jobs.isEmpty else { return }
        let (text, forced) = jobs.removeFirst()
        answering = true; error = ""
        let previousQuestion = currentQuestion, previousAnswer = currentAnswer, previousSupport = currentSupport
        let recent = lines.filter { $0.revision == libraryRevision }.suffix(10).map(\.text).joined(separator: "\n")
        let answered = cards.filter { $0.revision == libraryRevision }.suffix(6).map(\.question).joined(separator: "\n")
        let instruction = instructions(forced: forced)
        let token = generation, apiKey = key, model = responseModel, useWeb = liveWeb
        answerTask = Task {
            var didShow = false
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60; config.timeoutIntervalForResource = 150
            let session = URLSession(configuration: config); responseSession = session
            defer { session.invalidateAndCancel() }
            do {
                var body: [String: Any] = ["model": model, "instructions": instruction,
                    "input": "EARLIER MEETING CONTEXT:\n\(recent)\nALREADY ANSWERED:\n\(answered)\nLATEST PASSAGE:\n\(text)",
                    "stream": true, "store": false, "max_output_tokens": 3500,
                    "reasoning": ["effort": "low"]]
                if useWeb { body["tools"] = [["type": "web_search"]] }
                var request = URLRequest(url: API.responseURL)
                request.httpMethod = "POST"
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else { throw AssistantError.message("接口没有返回 HTTP 响应。") }
                guard http.statusCode == 200 else { throw AssistantError.message(API.friendly(http.statusCode)) }
                var raw = "", completed = false
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard generation == token else { return }
                    guard let e = API.event(line), let type = e["type"] as? String else { continue }
                    if type == "response.output_text.delta", let delta = e["delta"] as? String {
                        raw += delta
                        let view = AnswerEnvelope(raw: raw)
                        if !view.answer.isEmpty {
                            didShow = true; currentQuestion = view.question
                            currentAnswer = view.answer; currentSupport = view.support
                        }
                    }
                    if type == "response.failed" || type == "error" {
                        throw AssistantError.message("回答生成失败，请重试或检查模型访问权限。")
                    }
                    if type == "response.incomplete" {
                        throw AssistantError.message("回答未完整生成，请重试。")
                    }
                    if type == "response.completed" { completed = true }
                }
                guard completed else { throw AssistantError.message("连接提前结束，回答未完成。") }
                let result = AnswerEnvelope(raw: raw)
                if !result.none {
                    guard !result.question.isEmpty, !result.answer.isEmpty else { throw AssistantError.message("回答格式异常，请重试。") }
                    currentQuestion = result.question; currentAnswer = result.answer; currentSupport = result.support
                    cards.append(AnswerCard(question: result.question, answer: result.answer, support: result.support, revision: libraryRevision))
                    if cards.count > 100 { cards.removeFirst(cards.count - 100) }
                }
            } catch {
                if generation == token, !Task.isCancelled {
                    self.error = error.localizedDescription
                    if didShow { currentQuestion = previousQuestion; currentAnswer = previousAnswer; currentSupport = previousSupport }
                }
            }
            guard generation == token else { return }
            responseSession = nil; answering = false; answerTask = nil; runNext()
        }
    }
    func cancelAnswer() {
        stop()
    }
    func changeMaterials(_ action: () throws -> Void) {
        guard !active, !answering, !importing else { libraryError = "请先停止监听和回答，再修改资料。"; return }
        do { try action(); materialsChanged() } catch { libraryError = error.localizedDescription }
    }
    private func materialsChanged() {
        if demo { clear() }
        stopDemo(); demo = false; libraryRevision += 1
        currentQuestion = ""; currentAnswer = ""; currentSupport = ""
        libraryError = materials.warning; error = materials.warning
    }
    func importDocuments(role: String) {
        guard !active, !answering, !importing else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.pdf, .plainText, UTType(filenameExtension: "md") ?? .plainText]; panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        guard urls.count <= 10 else { libraryError = "一次最多添加 10 份资料。"; return }
        importing = true; libraryError = ""; importProgress = "正在本机读取资料…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                var imported: [(String, String, Int)] = []; var failures: [String] = []
                for url in urls {
                    do { let doc = try LocalDocumentReader.read(url); imported.append((url.lastPathComponent, doc.text, doc.pages)) }
                    catch { failures.append(url.lastPathComponent + "：" + error.localizedDescription) }
                }
                return (imported, failures)
            }.value
            var failures = result.1; var count = 0
            for (name, text, pages) in result.0 {
                do { try materials.add(name: name, text: text, role: role, pages: pages); count += 1 }
                catch { failures.append(name + "：" + error.localizedDescription) }
            }
            importing = false
            if count > 0 { materialsChanged() }
            importProgress = "已添加 \(count) / \(urls.count) 份资料。请点击“预览”核对内容。"
            libraryError = failures.joined(separator: "\n")
        }
    }
    func clear() {
        guard !active, !answering, !importing else { return }
        stopDemo(); demo = false; lines.removeAll(); cards.removeAll()
        currentQuestion = ""; currentAnswer = ""; currentSupport = ""; error = ""
    }
    func export() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "SURF-meeting-notes.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var text = "SURF Meeting Assistant\nScene: \(materials.mode.title)\nEnabled background: \(materials.selected.map(\.name).joined(separator: ", "))\n\(demo ? "OFFLINE DEMO — scripted example, not live output\n" : "")\nTRANSCRIPT\n"
        text += lines.map { $0.time.formatted(date: .omitted, time: .standard) + " " + $0.text }.joined(separator: "\n")
        text += "\n\nANSWERS\n" + cards.map { "QUESTION: \($0.question)\n\($0.answer)\nSUPPORT: \($0.support)" }.joined(separator: "\n\n")
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { self.error = error.localizedDescription }
    }
    func stopDemo() { demoTask?.cancel(); demoTask = nil }
    func showDemo() {
        guard !active, !answering, !importing else { return }
        clear(); demo = true; showSettings = false; status = "离线演示 · 未捕获音频，未调用接口"
        let question = "Does the smoothing filter improve accuracy?"
        let answer = "We only tested how much the readings fluctuate. In a short bench test, a five-sample moving average reduced the standard deviation from 0.6 to 0.3 degrees Celsius. That tells us the readings were steadier. We did not compare them with a calibrated thermometer, so we cannot say whether they were closer to the true temperature."
        lines.append(TranscriptLine(text: question)); currentQuestion = question; currentAnswer = ""
        currentSupport = "Illustrative bench notes, section 1. Scripted offline example."
        demoTask = Task {
            for word in answer.split(separator: " ") {
                try? await Task.sleep(for: .milliseconds(35)); guard !Task.isCancelled else { return }
                currentAnswer += (currentAnswer.isEmpty ? "" : " ") + word
            }
            cards.append(AnswerCard(question: question, answer: answer, support: currentSupport))
        }
    }
    func setWindowLevel() {
        for window in NSApp.windows where window.title == "SURF Meeting Assistant" {
            window.level = alwaysOnTop ? .floating : .normal
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: MeetingModel
    private let ink = Color(red: 0.07, green: 0.14, blue: 0.20)
    private let teal = Color(red: 0.06, green: 0.46, blue: 0.43)
    @State private var fontSize = 26.0
    @State private var showHistory = false
    @State private var showMaterials = false
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "waveform.circle.fill").font(.system(size: 36)).foregroundStyle(teal)
                VStack(alignment: .leading, spacing: 4) {
                    Text("SURF Meeting Assistant").font(.system(size: 22, weight: .semibold))
                    Text(model.materials.mode.title + " · 多份背景资料").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("置顶", isOn: $model.alwaysOnTop).toggleStyle(.checkbox).onChange(of: model.alwaysOnTop) { _, _ in model.setWindowLevel() }
                Button("背景资料") { showMaterials = true }.disabled(model.active || model.answering || model.importing)
                Button { model.showSettings.toggle() } label: { Label("设置", systemImage: "slider.horizontal.3") }
                Button(model.active ? "停止监听" : "开始监听") { model.active ? model.stop() : model.start() }
                    .buttonStyle(.borderedProminent).tint(model.active ? .red : teal).keyboardShortcut("r", modifiers: [.command])
                    .disabled(model.importing || (model.answering && !model.active))
            }.padding(22)
            HStack(spacing: 10) {
                Circle().fill(model.running ? teal : model.demo ? .orange : Color.gray).frame(width: 8, height: 8)
                Text(model.status).font(.system(size: 12, weight: .medium))
                Spacer()
                if model.answering {
                    ProgressView().controlSize(.small); Text("识别提问 / 生成回答…").font(.system(size: 12))
                    if !model.active { Button("取消生成") { model.cancelAnswer() }.font(.system(size: 12)) }
                }
                Text("音量").font(.system(size: 11)).foregroundStyle(.secondary)
                ProgressView(value: model.level).frame(width: 70).tint(teal)
            }.padding(.horizontal, 22).padding(.vertical, 11).background(teal.opacity(0.07))
            if !model.error.isEmpty {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text(model.error).textSelection(.enabled)
                    Spacer(); Button("关闭") { model.error = "" }
                }.font(.system(size: 12)).foregroundStyle(.red).padding(12).background(Color.red.opacity(0.06))
            }
            if model.showSettings { settings.padding(18).background(Color(nsColor: .controlBackgroundColor)); Divider() }
            HSplitView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Label("MEETING TRANSCRIPT", systemImage: "text.bubble").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                        Spacer()
                        Button { model.commitNow() } label: { Image(systemName: "checkmark.bubble") }.help("立即结束当前语音段并转写").disabled(!model.running)
                    }
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                if model.lines.isEmpty {
                                    Text("英文会议字幕将在这里显示。\n先在设置中填写 API 密钥，再打开 Zoom 并开始监听。").font(.system(size: 14)).foregroundStyle(.secondary).padding(.top, 20)
                                }
                                ForEach(model.lines) { line in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(line.time.formatted(date: .omitted, time: .shortened)).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                                        Text(line.text).font(.system(size: 15)).textSelection(.enabled).lineSpacing(4)
                                    }.id(line.id)
                                }
                                if !model.partial.isEmpty { Text(model.partial).font(.system(size: 15)).foregroundStyle(teal).italic().id("partial") }
                                Color.clear.frame(height: 1).id("bottom")
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.onChange(of: model.lines.count) { _, _ in scroll.scrollTo("bottom", anchor: .bottom) }
                         .onChange(of: model.partial) { _, _ in scroll.scrollTo("bottom", anchor: .bottom) }
                    }
                    Toggle(model.materials.mode.retell ? "自动转述新的语音段" : "自动识别提问并生成回答", isOn: $model.autoAnswer).toggleStyle(.checkbox).font(.system(size: 12))
                    Button(model.materials.mode.retell ? "转述最近一段" : "回答最近一段") { model.answerLast() }.disabled(model.lines.isEmpty || model.demo)
                }.padding(22).frame(minWidth: 260, idealWidth: 310, maxWidth: 390)
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Label(model.demo ? "OFFLINE DEMO · SCRIPTED" : model.materials.mode.retell ? "YOUR RETELLING" : "YOUR SPOKEN ANSWER", systemImage: "sparkle")
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(model.demo ? .orange : teal)
                        Spacer()
                        Button { fontSize = max(18, fontSize - 2) } label: { Image(systemName: "textformat.size.smaller") }
                        Button { fontSize = min(38, fontSize + 2) } label: { Image(systemName: "textformat.size.larger") }
                        Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(model.currentAnswer, forType: .string) }
                            label: { Label("复制", systemImage: "doc.on.doc") }.disabled(model.currentAnswer.isEmpty)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            if model.currentAnswer.isEmpty {
                                Image(systemName: "quote.bubble").font(.system(size: 42)).foregroundStyle(teal.opacity(0.35)).padding(.top, 38)
                                Text(model.materials.mode.retell ? "Ready when the next passage comes." : "Ready when the question comes.").font(.system(size: 29, weight: .medium))
                                Text("在“背景资料”中添加论文、简历或项目说明，勾选本次使用的资料，并选择回答场景。").font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(5)
                                Button("查看 SURF 离线演示") { model.showDemo() }.disabled(model.active || model.answering || model.importing)
                            } else {
                                Text(model.currentQuestion).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary).textSelection(.enabled)
                                Text(model.currentAnswer).font(.system(size: fontSize, weight: .medium)).lineSpacing(9).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                if !model.currentSupport.isEmpty {
                                    DisclosureGroup("来源与限制（不用口述）") {
                                        Text(model.currentSupport).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                                    }.font(.system(size: 12))
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                    HStack {
                        Button("问答记录 \(model.cards.count)") { showHistory.toggle() }
                        Button("导出") { model.export() }.disabled(model.lines.isEmpty && model.cards.isEmpty)
                        Spacer()
                        Button("清空") { model.clear() }.disabled(model.active || model.answering || model.importing)
                    }.font(.system(size: 12))
                    HStack {
                        TextField(model.materials.mode.retell ? "输入需要转述的内容…" : "手动输入英文问题…", text: $model.manual, axis: .vertical).lineLimit(1...3).textFieldStyle(.roundedBorder).onSubmit { model.askManual() }
                        Button(model.materials.mode.retell ? "转述" : "回答") { model.askManual() }.buttonStyle(.borderedProminent).tint(teal).disabled(model.manual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }.padding(26).frame(minWidth: 450, maxWidth: .infinity).background(Color.white.opacity(0.45))
            }
            Divider()
            HStack {
                Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0") · 已启用 \(model.materials.selected.count) / \(model.materials.docs.count) 份资料").lineLimit(1)
                Spacer()
                Text("转写发送音频；生成回答发送勾选资料 · API 按量计费")
            }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 22).padding(.vertical, 10)
        }.foregroundStyle(ink).background(Color(red: 0.97, green: 0.98, blue: 0.97))
         .frame(minWidth: 900, minHeight: 650)
         .sheet(isPresented: $showHistory) { history }
         .sheet(isPresented: $showMaterials) { MaterialsView(model: model) }
    }
    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("API 密钥").frame(width: 70, alignment: .leading)
                SecureField("sk-…（仅保留在本次运行内存中）", text: $model.key).textFieldStyle(.roundedBorder)
                Link("获取密钥", destination: URL(string: "https://platform.openai.com/api-keys")!)
            }
            HStack(spacing: 18) {
                Picker("音频来源", selection: $model.zoomOnly) { Text("Zoom 桌面客户端").tag(true); Text("系统音频（含浏览器会议）").tag(false) }.frame(width: 300)
                Toggle("需要时联网查文献", isOn: $model.liveWeb).toggleStyle(.checkbox)
                Spacer()
                Button("管理背景资料") { showMaterials = true }
            }
            HStack {
                Text("回答模型"); TextField("model", text: $model.responseModel).textFieldStyle(.roundedBorder).frame(width: 130)
                Text("转写模型"); TextField("model", text: $model.transcriptionModel).textFieldStyle(.roundedBorder).frame(width: 180)
                Spacer()
                Text("语音阈值"); Slider(value: $model.threshold, in: 0.0005...0.015).frame(width: 110)
            }
            HStack {
                Text("屏幕录制权限用于捕获应用音频；不保存录音。只捕获对方播放的声音，不包含你的麦克风。联网检索会增加等待时间。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("权限设置") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
            }
        }.font(.system(size: 12)).disabled(model.active || model.answering || model.importing)
    }
    private var history: some View {
        VStack(alignment: .leading) {
            HStack { Text("问答记录").font(.title2); Spacer(); Button("关闭") { showHistory = false } }.padding()
            List(model.cards.reversed()) { card in
                VStack(alignment: .leading, spacing: 12) {
                    Text(card.question).font(.headline)
                    Text(card.answer).textSelection(.enabled)
                    Text(card.support).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("显示此回答") { model.currentQuestion = card.question; model.currentAnswer = card.answer; model.currentSupport = card.support; showHistory = false }
                }.padding(.vertical, 12)
            }
        }.frame(width: 760, height: 560)
    }
}

#if !AUDIO_TEST
@main
struct ResearchAssistantApp: App {
    @StateObject private var model = MeetingModel()
    var body: some Scene {
        Window("SURF Meeting Assistant", id: "main") {
            ContentView(model: model).preferredColorScheme(.light)
                .onAppear { NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.stop(); model.stopDemo() }
        }.defaultSize(width: 1120, height: 800)
         .commands { CommandGroup(replacing: .newItem) {} }
    }
}
#endif
