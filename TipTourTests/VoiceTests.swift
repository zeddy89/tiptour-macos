import AppKit
import AVFoundation
import Testing
@testable import TipTour

@MainActor
struct VoiceTests {
    @Test func shortcutFiresOncePerPress() {
        let chord: NSEvent.ModifierFlags = [.control, .option]
        func transition(_ flags: NSEvent.ModifierFlags, alreadyPressed: Bool = false) -> PushToTalkShortcut.ShortcutTransition {
            PushToTalkShortcut.shortcutTransition(for: .flagsChanged, keyCode: 58,
                modifierFlagsRawValue: UInt64(flags.rawValue), wasShortcutPreviouslyPressed: alreadyPressed)
        }
        #expect(transition(.control) == .none)
        #expect(transition(chord) == .pressed)
        #expect(transition(chord, alreadyPressed: true) == .none)
        #expect(transition(.option, alreadyPressed: true) == .released)
        #expect(transition(chord.union(.command)) == .none)
        #expect(transition(chord.union(.shift)) == .none)
    }

    @Test func providersUseTheSameBoundedTools() throws {
        for provider in VoiceProvider.allCases where !provider.selectsControls {
            let settings = LiveVoiceClient(provider: provider).setupMessage(systemPrompt: "Test instructions")
            #expect(JSONSerialization.isValidJSONObject(settings))
            let tools: [[String: Any]]
            if provider == .gemini {
                let setup = try #require(settings["setup"] as? [String: Any])
                #expect(setup["model"] as? String == "models/gemini-4-live")
                let declarations = try #require(setup["tools"] as? [[String: Any]])
                tools = try #require(declarations.first?["functionDeclarations"] as? [[String: Any]])
            } else {
                #expect(provider.modelID == "gpt-realtime-2.1")
                #expect(settings["type"] as? String == "session.update")
                let session = try #require(settings["session"] as? [String: Any])
                #expect(session["instructions"] as? String == "Test instructions")
                tools = try #require(session["tools"] as? [[String: Any]])
                #expect(tools.allSatisfy { $0["type"] as? String == "function" })
            }
            #expect(tools.compactMap { $0["name"] as? String } == ["submit_workflow_plan", "create_note"])
            let parameters = try #require(tools.first?["parameters"] as? [String: Any])
            let properties = try #require(parameters["properties"] as? [String: Any])
            let steps = try #require(properties["steps"] as? [String: Any])
            #expect(steps["maxItems"] as? Int == 1)
        }
    }

    @Test func captureConvertsStereoToProviderPCM() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        buffer.frameLength = 4800
        let channels = try #require(buffer.floatChannelData)
        for frame in 0..<4800 {
            channels[0][frame] = 0.4
            channels[1][frame] = 0.2
        }
        for provider in VoiceProvider.allCases where !provider.selectsControls {
            let converter = BuddyPCM16AudioConverter(targetSampleRate: provider.inputSampleRate)
            let data = try #require(converter.convertToPCM16Data(from: buffer))
            let expectedBytes = provider == .gemini ? 3200 : 4800
            #expect(abs(data.count - expectedBytes) < 200)
            #expect(data.contains { $0 != 0 })
        }
    }

    @Test func playsProviderAudioThroughOfflineEngine() throws {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let player = GeminiLiveAudioPlayer()
        player.attach(to: engine)
        try engine.start()
        defer { player.detach(); engine.stop() }
        player.startPlaying()
        let samples = [Int16](repeating: 2_000, count: 2_400)
        player.enqueueAudioChunk(samples.withUnsafeBytes { Data($0) })
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        #expect(try engine.renderOffline(1024, to: buffer) == .success)
        let channel = try #require(buffer.floatChannelData?[0])
        #expect(abs(channel[512]) > 0.01)
    }

    @Test func onlyOneCompletedFunctionCanRun() throws {
        let call = ["type": "function_call", "name": "create_note", "arguments": #"{"body":"Hi"}"#, "call_id": "call-1"]
        func parse(_ calls: [[String: String]], status: String = "completed") -> [LiveVoiceEvent] {
            OpenAIRealtime.events(for: ["type": "response.done", "response": ["status": status, "output": calls]])
        }
        guard case .toolCall(let identifier, let name, let arguments) = parse([call]).first else {
            Issue.record("Expected one completed tool call")
            return
        }
        #expect(identifier == "call-1")
        #expect(name == "create_note")
        #expect(arguments["body"] as? String == "Hi")
        let reply = try OpenAIRealtime.toolResult(callID: identifier, response: ["ok": true])
        let item = try #require(reply["item"] as? [String: String])
        #expect(item["call_id"] == identifier)
        #expect(item["type"] == "function_call_output")
        var malformed = call
        malformed["arguments"] = "{"
        for response in [parse([call, call]), parse([malformed]), parse([call], status: "failed")] {
            guard case .error = response.first else { Issue.record("Invalid call accepted"); continue }
        }
        guard case .interrupted = parse([call], status: "cancelled").first else {
            Issue.record("Cancelled call accepted")
            return
        }
        #expect(OpenAIRealtime.events(for: ["type": "response.function_call_arguments.delta"]).isEmpty)
    }

    @Test func openAIStreamsSpeechAndPlayback() {
        let speech = OpenAIRealtime.events(for: ["type": "input_audio_buffer.speech_started"])
        let payload = Data([1, 2, 3, 4])
        let audio = OpenAIRealtime.events(for: ["type": "response.output_audio.delta", "delta": payload.base64EncodedString()])
        guard case .speechStarted = speech.first, case .audioChunk(let decoded) = audio.first else {
            Issue.record("Unexpected audio event")
            return
        }
        #expect(payload == decoded)
    }

    @Test func localSpeechCatalogUsesUniquePathsAndPinnedWeights() {
        let catalog = LocalSpeechModel.catalog
        #expect(catalog.filter(\.isBundled) == [.bundled])
        #expect(Set(catalog.map(\.id)).count == catalog.count)
        #expect(Set(catalog.map(\.fileURL)).count == catalog.count)
        #expect(catalog.contains { $0.id == "parakeet_v3" })
        #expect(catalog.contains { $0.id == "whisper_large_v3_turbo" })
        for model in catalog {
            #expect(model.downloadURL.host == "huggingface.co")
            #expect(model.downloadURL.path.hasSuffix("/resolve/\(model.revision)/\(model.filename)"))
            #expect(model.revision.count == 40 && model.revision.allSatisfy(\.isHexDigit))
            #expect(model.sha256.count == 64 && model.sha256.allSatisfy(\.isHexDigit))
            #expect(model.byteCount > 0)
        }
    }

    @Test func localSpeechModelRejectsTruncatedAndCorruptDownloads() throws {
        let model = LocalSpeechModel(id: "fixture", name: "Fixture", filename: "test.gguf",
            repository: "fixture", revision: "test", byteCount: 3,
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let location = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: location) }
        try Data("abc".utf8).write(to: location)
        try model.verify(at: location)
        for invalid in ["ab", "abd"] {
            try Data(invalid.utf8).write(to: location)
            #expect(throws: VoiceFailure.self) { try model.verify(at: location) }
        }
    }

    @Test func migrationKeepsLocalAudioLocal() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(TipTourDefaults.loadSpeechModel(from: defaults) == nil)
        defaults.set(Data(#"{"id":"parakeet_v3","name":"Old title"}"#.utf8), forKey: "hexSpeechModel")
        #expect(TipTourDefaults.loadSpeechModel(from: defaults)?.id == "parakeet_v3")
        #expect(defaults.string(forKey: "localSpeechModelID") == "parakeet_v3")
        #expect(defaults.data(forKey: "hexSpeechModel") == nil)
        defaults.set("unknown-id", forKey: "localSpeechModelID")
        #expect(TipTourDefaults.loadSpeechModel(from: defaults) == .bundled)
    }

    private func sampleChoices() throws -> VoiceChoices {
        let button = VoiceChoices.Candidate(id: "local-private-id", label: "Save", source: "yolo", box: [8, 12, 24, 60])
        return try VoiceChoices(transcript: "Click Save", candidates: [button, button])
    }

    @Test func commandProvidersRequireLocalSpeech() async {
        for provider in [VoiceProvider.jev, .chatGPT, .basalt] {
            #expect(provider.speechInput(nil) == .bundled)
            #expect(provider.speechInput(LocalSpeechModel.catalog[1]) == LocalSpeechModel.catalog[1])
            await #expect(throws: VoiceFailure.self) {
                try await LiveVoiceClient(provider: provider).connect(apiKey: "", systemPrompt: "")
            }
        }
        #expect(VoiceProvider.gemini.speechInput(nil) == nil)
        #expect(VoiceProvider.openAI.speechInput(nil) == nil)
    }

    @Test func pauseDetectorRejectsTapsAndShortPausesAndOnlySubmitsOnce() {
        var pause = CommandPauseDetector()
        func submit(level: CGFloat, at time: TimeInterval) -> Bool {
            pause.shouldSubmit(level: level, at: time)
        }
        #expect(!submit(level: 0, at: 0))
        #expect(!submit(level: 0.1, at: 0.1))
        #expect(!submit(level: 0.001, at: 1))
        for time in [1.2, 1.24, 1.28] { #expect(!submit(level: 0.05, at: time)) }
        #expect(!submit(level: 0.001, at: 1.6))
        #expect(!submit(level: 0.09, at: 1.7))
        #expect(!submit(level: 0, at: 2.05))
        #expect(submit(level: 0, at: 2.3))
        #expect(!submit(level: 0, at: 2.5))
    }

    @Test func jevUsesNamedChoicesAndSeparateKeysWithoutPixelsOrLocalIDs() throws {
        let choices = try sampleChoices()
        #expect(choices.options.count == 2)
        #expect(JevRoute.typeSafe.keyName == "jevAPIKey")
        #expect(JevRoute.typeSafe.keyName != JevRoute.openRouter.keyName)
        for route in JevRoute.allCases {
            let request = try JevDecision.request(for: choices, route: route, key: "test-key")
            #expect(request.url?.host == (route == .typeSafe ? "api.typesafe.ai" : "openrouter.ai"))
            #expect(request.url?.path == (route == .typeSafe ? "/v1/systemone" : "/api/v1/decisions"))
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
            let body = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(Set(json.keys) == ["model", "state", "questions"])
            #expect(json["state"] as? String == "Click Save")
            #expect(json["model"] as? String == route.modelID)
            #expect(!String(decoding: body, as: UTF8.self).contains("local-private-id"))
            #expect(throws: VoiceFailure.self) { try JevDecision.request(for: choices, route: route, key: "") }
        }
    }

    @Test func jevOnlyAcceptsTheWinningListedControlAndKnownActions() throws {
        let choices = try sampleChoices()
        func resolve(_ choice: String, probabilities: [String: Double], action: String = "click") throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["answers": [
                "target": ["type": "choice", "choice": choice, "probabilities": probabilities],
                "action": ["type": "choice", "choice": action, "probabilities": [action: 1.0]]
            ]])
            return try choices.targetID(for: JevDecision.parse(data, choices: choices))
        }
        #expect(try resolve("item1", probabilities: ["item1": 0.51, "none": 0.49], action: "right_click") == "local-private-id")
        #expect(throws: VoiceFailure.self) { try resolve("none", probabilities: ["none": 1]) }
        #expect(throws: VoiceFailure.self) { try resolve("alien", probabilities: ["alien": 1]) }
        #expect(throws: VoiceFailure.self) { try resolve("item1", probabilities: ["none": 0.8, "item1": 0.2]) }
        #expect(throws: VoiceFailure.self) { try resolve("item1", probabilities: ["item1": 1], action: "type") }
    }

    @Test func codexRequiresChatGPTAndACompletedToolFreeChoice() throws {
        #expect(CodexDecision.signedInWithChatGPT(Data("Logged in using ChatGPT\n".utf8)))
        #expect(!CodexDecision.signedInWithChatGPT(Data("Logged in using an API key".utf8)))
        #expect(!CodexDecision.signedInWithChatGPT(Data("Not logged in using ChatGPT".utf8)))
        #expect(CodexDecision.arguments.contains("--ignore-user-config"))
        #expect(CodexDecision.arguments.contains("read-only"))
        let message = #"{"type":"item.completed","item":{"type":"agent_message","text":"{\"target\":\"item1\",\"action\":\"point\"}"}}"# + "\n"
        let finish = #"{"type":"turn.completed"}"#
        let tool = #"{"type":"item.started","item":{"type":"command_execution"}}"# + "\n"
        let choice = try CodexDecision.parse(Data((message + finish).utf8))
        #expect(choice.action == .point)
        #expect(try sampleChoices().targetID(for: choice) == "local-private-id")
        for invalid in [message, message + message + finish, tool + message + finish, finish] {
            #expect(throws: VoiceFailure.self) { try CodexDecision.parse(Data(invalid.utf8)) }
        }
    }

    @Test func spokenChoiceRequiresAFreshPerceptionPass() throws {
        let cache = LocalPerceptionTargetCache()
        let started = Date()
        cache.update(elements: [["label": "Save", "source": "yolo", "bbox": [10, 20, 90, 60]]],
                     imageSize: CGSize(width: 100, height: 100),
                     displayFrame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let original = try #require(cache.currentTargets(updatedAfter: started).first)
        #expect(original.label == "Save")
        #expect(original.normalizedBox2D == [200, 100, 600, 900])
        #expect(cache.currentTargets(updatedAfter: Date().addingTimeInterval(1)).isEmpty)
        cache.clear()
        #expect(cache.currentTargets().isEmpty)
    }

    @Test func targetContinuityAllowsJitterButRejectsDifferentControls() {
        func matches(_ box: [Double], label: String = "New Tab", source: String = "ocr",
                     display: [Double] = [0, 0, 1512, 982]) -> Bool {
            LocalTargetContinuity.matches(label: label, source: source, box: box, display: display,
                previousLabel: "New Tab", previousSource: "ocr", previousBox: [100, 50, 160, 65],
                previousDisplay: [0, 0, 1512, 982])
        }
        #expect(matches([101, 49, 161, 66]))
        #expect(!matches([500, 50, 560, 65]))
        #expect(!matches([100, 50, 160, 65], label: "Close Tab"))
        #expect(!matches([100, 50, 160, 65], display: [1512, 0, 1512, 982]))
        #expect(!matches([100, 50, 160, 65], source: "yolo"))
        #expect(!matches([100, 50]))
    }
}

struct BasaltTests {
    private func choices(_ transcript: String) throws -> VoiceChoices {
        try VoiceChoices(transcript: transcript, candidates: [
            .init(id: "private-uuid", label: "Save", source: "OCR", box: [1, 2, 3, 4]),
            .init(id: "file-1", label: "Open", source: "OCR", box: [5, 6, 7, 8]),
            .init(id: "file-2", label: "Open", source: "OCR", box: [5, 10, 7, 15])
        ])
    }

    private func answer(_ content: String, finish: String = "stop") throws -> Data {
        try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": finish, "message": ["content": content]]]])
    }

    @Test func addressAndPayload() throws {
        for suffix in ["", "/", "/v1", "/v1/", "/v1/chat/completions"] {
            let config = try BasaltConfiguration(server: "https://example.org" + suffix, model: " local ")
            let request = try BasaltDecision.request(choices("Where is Save?"), configuration: config)
            #expect(request.url?.absoluteString == "https://example.org/v1/chat/completions")
            let payload = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
            #expect(body["model"] as? String == "local")
            #expect(body["reasoning_effort"] as? String == "none")
            #expect(!String(decoding: payload, as: UTF8.self).contains("private-uuid"))
        }
        for address in ["", "http://example.org", "https://user@host", "https://host?key=foo"] {
            #expect(throws: VoiceFailure.self) { try BasaltConfiguration(server: address, model: "sample") }
        }
    }

    @Test func localRoutingRequiresUnambiguousCommands() throws {
        #expect(try BasaltDecision.literalChoice(choices("Click Save."))?.target == "item1")
        #expect(try BasaltDecision.literalChoice(choices("Double-click Save"))?.action == .doubleClick)
        #expect(try BasaltDecision.literalChoice(choices("Right click save"))?.action == .rightClick)
        #expect(try BasaltDecision.literalChoice(choices("Click Open")) == nil)
        #expect(try BasaltDecision.literalChoice(choices("Save")) == nil)
        #expect(BasaltDecision.shouldStop("Stop listening."))
        #expect(!BasaltDecision.shouldStop("Click cancel"))
        #expect(BasaltCommand.parse("Type Good morning!", applicationNames: []) == .type("Good morning!"))
        #expect(BasaltCommand.parse("Open Notes.", applicationNames: ["Notes"]) == .openApp("Notes"))
        #expect(BasaltCommand.parse("Open Notes and scroll down", applicationNames: ["Notes"]) == nil)
        #expect(BasaltCommand.parse("Scroll down.", applicationNames: []) == .scroll("down"))
    }

    @Test func guidanceCannotBecomeClick() throws {
        for phrase in ["Where is Save", "Show me Save", "point to Save", "Don't click Save"] {
            let result = try BasaltDecision.parse(answer("click item1"), choices: choices(phrase))
            #expect(result.action == .point)
        }
        let result = try BasaltDecision.parse(answer("point item1"), choices: choices("Click Save"))
        #expect(result.action == .point)
    }

    @Test func rejectsUntrustedOrIncompleteOutput() throws {
        let options = try choices("Save this document")
        for invalid in ["none", "type item1", "click item99", "click item1 click item2", "click none", "click private-uuid"] {
            #expect(throws: VoiceFailure.self) { try BasaltDecision.parse(answer(invalid), choices: options) }
        }
        #expect(throws: VoiceFailure.self) { try BasaltDecision.parse(answer("click item1", finish: "length"), choices: options) }
        let result = try BasaltDecision.parse(answer("click item1"), choices: options)
        #expect(try options.targetID(for: result) == "private-uuid")
    }

    @Test func submitsOneCommandAfterShortPause() {
        var detector = CommandPauseDetector(silenceDuration: 0.36)
        func submit(level: CGFloat, at time: TimeInterval) -> Bool {
            detector.shouldSubmit(level: level, at: time)
        }
        for time in [0.1, 0.14, 0.18] { #expect(!submit(level: 0.15, at: time)) }
        #expect(!submit(level: 0, at: 0.51))
        #expect(submit(level: 0, at: 0.55))
        #expect(!submit(level: 0, at: 0.65))
    }
}

struct ScreenRecordingGrantTests {
    @Test func previouslyGrantedAccessDoesNotPromptOnLaunchOrRestart() {
        var tracker = ScreenRecordingGrantTracker()
        let first = tracker.observe(currentAccess: true)
        let next = tracker.observe(currentAccess: true)
        #expect(!first && !next)
        #expect(!tracker.needsRestart)
    }

    @Test func freshProcessCanDetectAGrantWhileCurrentProcessIsStale() {
        var tracker = ScreenRecordingGrantTracker()
        let initial = tracker.observe(currentAccess: false)
        let denied = tracker.observe(currentAccess: false, freshAccess: false)
        let failed = tracker.observe(currentAccess: false, freshAccess: nil)
        #expect(!initial && !denied && !failed)
        let granted = tracker.observe(currentAccess: false, freshAccess: true)
        #expect(granted && tracker.needsRestart)
        let afterLater = tracker.observe(currentAccess: false)
        #expect(!afterLater && tracker.needsRestart)
        let sameGrant = tracker.observe(currentAccess: false, freshAccess: true)
        #expect(!sameGrant)
        let caughtUp = tracker.observe(currentAccess: true)
        #expect(!caughtUp && !tracker.needsRestart)
    }

    @Test func directGrantOnlyPromptsOnce() {
        var tracker = ScreenRecordingGrantTracker()
        _ = tracker.observe(currentAccess: false)
        let granted = tracker.observe(currentAccess: true)
        let duplicate = tracker.observe(currentAccess: true)
        #expect(granted && !duplicate)
        _ = tracker.observe(currentAccess: false)
        let regranted = tracker.observe(currentAccess: true)
        #expect(regranted)
    }

    @Test func freshProbesAreLimitedToThePermissionFlow() {
        var tracker = ScreenRecordingGrantTracker()
        let now = Date()
        let idle = tracker.shouldProbe(at: now, settingsActive: false)
        tracker.requested(at: now)
        let requested = tracker.shouldProbe(at: now, settingsActive: false)
        let throttled = tracker.shouldProbe(at: now.addingTimeInterval(1), settingsActive: false)
        let expired = tracker.shouldProbe(at: now.addingTimeInterval(100), settingsActive: false)
        let opened = tracker.shouldProbe(at: now.addingTimeInterval(101), settingsActive: true)
        let returned = tracker.shouldProbe(at: now.addingTimeInterval(200), settingsActive: false)
        #expect(!idle && requested && !throttled && !expired && opened && returned)
    }
}

struct BasaltSceneTests {
    @Test func changesAndFreshness() {
        let empty = [UInt8](repeating: 0, count: 120 * 80)
        var changed = empty
        changed[120 * 40 + 60] = 250
        #expect(BasaltScene.changes(from: empty, to: empty) == nil)
        let region = BasaltScene.changes(from: empty, to: changed)
        #expect(region?.minX == 0.5 && region?.minY == 0.5)
        let now = Date()
        let scene = BasaltScene(pid: 2, frame: CGRect(x: -1000, y: 0, width: 1000, height: 500),
            captured: now, detected: now, thumbnail: empty, change: region, changedAt: now,
            focus: "AXButton", targets: [], image: nil)
        let point = CGPoint(x: -750, y: 400)
        #expect(scene.matches(2, cursor: point, at: now))
        #expect(!scene.matches(3, cursor: point, at: now))
        #expect(!scene.matches(2, cursor: point, at: now.addingTimeInterval(2)))
        #expect(!scene.matches(2, cursor: CGPoint(x: 30, y: 40), at: now))
        let context = scene.context(app: "Test", cursor: point, previous: "point Save succeeded", includeCrop: true)
        #expect(context.jpeg == nil)
        #expect(context.summary.contains("cursor(y,x)=200,250"))
        #expect(context.summary.contains("point Save succeeded"))
        #expect(context.summary.contains("changed="))
    }

    @Test func imageRequiresVisualRequestAndOptIn() throws {
        let canvas = try #require(CGContext(data: nil, width: 2000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(canvas.makeImage())
        let scene = BasaltScene(pid: 2, frame: CGRect(x: 0, y: 0, width: 1000, height: 500), captured: Date(),
            detected: Date(), thumbnail: [], change: nil, changedAt: nil, focus: "AXButton", targets: [], image: image)
        let config = try BasaltConfiguration(server: "https://example.org", model: "mock")
        for (phrase, optIn, expected) in [("Show the icon", false, false), ("Show Save", true, false),
                                          ("Show the blue icon", true, true)] {
            let choices = try VoiceChoices(transcript: phrase, candidates: [
                .init(id: "private", label: "Save", source: "OCR", box: [1, 2, 3, 4])])
            let context = scene.context(app: "Test", cursor: CGPoint(x: 500, y: 250), previous: nil, includeCrop: optIn)
            let request = try BasaltDecision.request(choices, configuration: config, context: context)
            let text = String(decoding: try #require(request.httpBody), as: UTF8.self)
            #expect(text.contains("image_url") == expected)
            #expect(!text.contains("private"))
            if expected {
                let jpeg = try #require(context.jpeg)
                let decoded = try #require(NSBitmapImageRep(data: jpeg))
                #expect(decoded.pixelsWide == 704)
                #expect(decoded.pixelsHigh < 500)
            }
        }
    }
}

@MainActor
struct BasaltTurnTests {
    @Test func interruptionsRejectDuplicatesAndLateDecisions() async throws {
        let turns = BasaltTurns()
        var delivered = [String]()
        var resume: CheckedContinuation<Void, Never>?
        turns.begin()
        let first = try #require(turns.submit { id in
            await withCheckedContinuation { resume = $0 }
            guard !Task.isCancelled, turns.current == id else { return }
            delivered.append("stale")
        })
        while resume == nil { await Task.yield() }
        let duplicate = turns.submit { _ in delivered.append("duplicate") }
        #expect(duplicate == nil)
        turns.begin()
        #expect(first.isCancelled)
        let replacement = try #require(turns.submit { _ in delivered.append("new") })
        resume?.resume()
        await first.value
        await replacement.value
        #expect(delivered == ["new"])
        turns.cancel()
        #expect(turns.current == nil)
    }
}

struct OneJevTests {
    let endpoint = URL(string: "http://127.0.0.1:12345/v1/systemone")!
    func choices(_ phrase: String) throws -> VoiceChoices {
        try VoiceChoices(transcript: phrase, candidates: [
            .init(id: "local-secret", label: "Print", source: "OCR", box: [0,10,20,40]),
            .init(id: "other", label: "Save", source: "OCR", box: [0,60,20,90])
        ])
    }

    @Test func tunnelAndPrivacy() throws {
        #expect(OneJevTunnel.validHost("decision-box.local"))
        #expect(OneJevTunnel.validHost("192.0.2.50"))
        for host in ["", "-oProxyCommand", "one two", "user@host", "ssh://host", "host\n"] {
            #expect(!OneJevTunnel.validHost(host))
        }
        let options = try choices("Point to the print button")
        let request = try OneJevDecision.request(options, endpoint: endpoint, context: .init(summary: "Example"))
        let text = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(text.contains("Example") && text.contains("Print"))
        #expect(!text.contains("local-secret"))
        #expect(throws: VoiceFailure.self) {
            try OneJevDecision.request(options, endpoint: endpoint, context: .init(summary: "", jpeg: Data([1])))
        }
        #expect(throws: VoiceFailure.self) {
            try OneJevDecision.request(options, endpoint: URL(string: "http://example.org:80/v1/systemone")!, context: nil)
        }
    }

    @Test func modelMustChooseOneUnambiguousKnownTarget() throws {
        func response(_ winner: String, _ scores: [String: Double]) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "model": OneJevDecision.model, "answers": ["target": ["type": "choice", "choice": winner, "probabilities": scores]]
            ])
        }
        let clear = ["item1": 0.9, "item2": 0.08, "none": 0.02]
        let reply = try response("item1", clear)
        for (request, action) in [("Show me how to print", VoiceDecision.Action.point),
                                  ("Right click the print button", .rightClick), ("Print the page", .click)] {
            let decision = try OneJevDecision.parse(reply, choices: choices(request))
            #expect(decision.target == "item1" && decision.action == action)
        }
        let options = try choices("Print this")
        for bad in [try response("item1", ["item1":0.5,"item2":0.5,"none":0]),
                    try response("item1", ["item1":0.4,"item2":0.3,"none":0.3]),
                    try response("item2", clear), try response("item3", clear),
                    try response("none", ["none":1,"item1":0,"item2":0]),
                    try response("item1", ["item1":1]),
                    try response("item1", ["item1":1,"item2":1,"none":0])] {
            #expect(throws: VoiceFailure.self) { try OneJevDecision.parse(bad, choices: options) }
        }
        #expect(BasaltDecision.rejectCompoundRequest("Click Print and then Save"))
        #expect(!BasaltDecision.rejectCompoundRequest("Show me how to print"))
    }
}

@MainActor
struct PredictionTests {
    private let turn = UUID()
    private let result = VoiceDecision(target: "item1", action: .point)

    private func input(_ text: String = "Where is print", turn: UUID? = nil, pid: Int32 = 99,
                       context: String = "Preview", target: String = "print",
                       x: Int = 10, origin: CGFloat = 0, image: Data? = nil) throws -> OneJevPrediction.Input {
        let choices = try VoiceChoices(transcript: text, candidates: [
            .init(id: target, label: "Print", source: "ocr", box: [20,x,50,80])
        ])
        return .init(turn: turn ?? self.turn, pid: pid, display: CGRect(x: origin, y: 0, width: 1000, height: 800),
                     choices: choices, context: .init(summary: context, jpeg: image))
    }

    @Test func requiresExactFinalInput() throws {
        let original = try input()
        #expect(original.matches(try input()))
        for changed in [try input("Where is print?"), try input("Where is save"), try input(turn: UUID()),
                        try input(pid: 42), try input(context: "different window"), try input(target: "new-control"),
                        try input(x: 15), try input(origin: 1000), try input(image: Data([1]))] {
            #expect(!original.matches(changed))
        }
    }

    @Test func locallyHandledPhrasesNeverStartRequests() async throws {
        let prediction = OneJevPrediction()
        for text in ["Type a private note", "Open Activity Monitor", "stop listening", "click print", "where is",
                     "Where is the blue icon", "Show me print then save", "Click print actually undo",
                     "click print no save", "Switch to Activity Monitor", "show me where to"] {
            #expect(!OneJevPrediction.eligible(text))
        }
        prediction.offer(try input("Point to Print")) { _ in Issue.record("Literal command was sent"); return nil }
        prediction.offer(try input(image: Data([1]))) { _ in Issue.record("Image was sent"); return nil }
        try await Task.sleep(for: .milliseconds(130))
        #expect(prediction.sent == 0)
    }

    @Test func reusesOnlyOnceAndDoesNotWaitForDebounce() async throws {
        let prediction = OneJevPrediction()
        let match = try input()
        prediction.offer(match) { _ in result }
        let early = try await prediction.consume(match)
        #expect(early == nil)
        #expect(prediction.sent == 0)
        prediction.offer(match) { _ in result }
        prediction.offer(match) { _ in Issue.record("Duplicate launched"); return nil }
        try await Task.sleep(for: .milliseconds(150))
        let answer = try await prediction.consume(match)
        #expect(answer == result)
        #expect(prediction.sent == 1)
        #expect(prediction.hit == .ready)
        let duplicate = try await prediction.consume(match)
        #expect(duplicate == nil)
    }

    @Test func joinedAndFailedRequests() async throws {
        let prediction = OneJevPrediction()
        let match = try input()
        var resume: CheckedContinuation<VoiceDecision?, Never>?
        prediction.offer(match) { _ in await withCheckedContinuation { resume = $0 } }
        while resume == nil { await Task.yield() }
        let continuation = resume
        Task { continuation?.resume(returning: result) }
        let joined = try await prediction.consume(match)
        #expect(prediction.hit == .joined)
        #expect(joined == result)
        prediction.reset()
        prediction.offer(match) { _ in throw URLError(.timedOut) }
        try await Task.sleep(for: .milliseconds(140))
        let failed = try await prediction.consume(match)
        #expect(failed == nil)
        #expect(prediction.hit == nil)
    }

    @Test func staleAnswersAndRetriesAreBounded() async throws {
        let prediction = OneJevPrediction()
        let match = try input()
        var resume: CheckedContinuation<VoiceDecision?, Never>?
        prediction.offer(match) { _ in await withCheckedContinuation { resume = $0 } }
        while resume == nil { await Task.yield() }
        prediction.revise("Where is print actually save")
        resume?.resume(returning: result)
        let stale = try await prediction.consume(match)
        #expect(stale == nil)
        prediction.offer(match) { _ in result }
        try await Task.sleep(for: .milliseconds(140))
        let afterMove = try await prediction.consume(input(x: 11))
        #expect(afterMove == nil)
        prediction.offer(match) { _ in Issue.record("Exceeded the turn budget"); return result }
        try await Task.sleep(for: .milliseconds(140))
        #expect(prediction.sent == 2)
        prediction.reset()
        #expect(prediction.sent == 0)
    }

    @Test func explicitAbstentionDoesNotRetry() async throws {
        let prediction = OneJevPrediction()
        let match = try input()
        prediction.offer(match) { _ in nil }
        try await Task.sleep(for: .milliseconds(140))
        await #expect(throws: VoiceFailure.self) { try await prediction.consume(match) }
        #expect(prediction.hit == .ready)
    }

    @Test func differentButtonsStayDistinct() {
        let label = VoiceChoices.Candidate(id: "a", label: "Save", source: "ocr", box: [10,10,30,30])
        let button = VoiceChoices.Candidate(id: "b", label: "Save", source: "yolo", box: [0,0,40,40])
        let other = VoiceChoices.Candidate(id: "c", label: "Save", source: "yolo", box: [50,0,80,50])
        let extra = VoiceChoices.Candidate(id: "d", label: "Other", source: "ocr", box: [31,1,38,39])
        #expect(OneJevDecision.distinctControls([label,button,other]).map(\.id) == ["a","c"])
        #expect(OneJevDecision.distinctControls([label,button,other,extra]).count == 4)
    }
}

@MainActor
struct AdaptiveGuidanceTests {
    @Test func localGuidanceOnlyPointsAtAnExactUniqueLabel() async throws {
        #expect(OneJevPrediction.hasCorrection("click the print button backually undo"))
        #expect(OneJevPrediction.hasCorrection("click print actually, undo"))
        let printLabel = VoiceChoices.Candidate(id: "print", label: "Print", source: "ocr", box: [0,0,10,10])
        let other = VoiceChoices.Candidate(id: "other", label: "Print", source: "ocr", box: [20,0,30,10])
        for phrase in ["Where is print?", "Show me where to Print", "Show me Print"] {
            let unique = try VoiceChoices(transcript: phrase, candidates: [printLabel])
            let result = OneJevPrediction.exactGuidance(unique)
            #expect(result == VoiceDecision(target: "item1", action: .point))
            let ambiguous = try VoiceChoices(transcript: phrase, candidates: [printLabel, other])
            #expect(OneJevPrediction.exactGuidance(ambiguous) == nil)
            let prediction = OneJevPrediction()
            prediction.offer(.init(turn: UUID(), pid: 1, display: .zero, choices: unique, context: .init(summary: "")),
                             localGuidance: true) { _ in Issue.record("Unneeded prediction"); return nil }
            try await Task.sleep(for: .milliseconds(130))
            #expect(prediction.sent == 0)
        }
        for phrase in ["Click Print", "Where is printer", "Show me where to print this document",
                       "Type where is print", "Where is print then save", "Where is print actually save"] {
            let choices = try VoiceChoices(transcript: phrase, candidates: [printLabel])
            #expect(OneJevPrediction.exactGuidance(choices) == nil)
        }
    }
}
