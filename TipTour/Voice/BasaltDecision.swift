import Foundation

nonisolated struct BasaltConfiguration: Equatable, Sendable {
    let endpoint: URL
    let model: String

    init(server: String, model: String) throws {
        let address = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: address),
              components.scheme?.lowercased() == "https", components.host?.isEmpty == false,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw VoiceFailure("Enter an HTTPS server address, for example https://inference.example.com.")
        }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        if !components.path.hasSuffix("/chat/completions") {
            if !components.path.hasSuffix("/v1") { components.path += "/v1" }
            components.path += "/chat/completions"
        }
        guard let endpoint = components.url else { throw VoiceFailure("Check the server address.") }
        let identifier = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else { throw VoiceFailure("Enter the model ID from Basalt.") }
        self.endpoint = endpoint
        self.model = identifier
    }
}

nonisolated struct BasaltContext: Sendable {
    let summary: String
    var jpeg: Data? = nil

    static func needsImage(_ transcript: String) -> Bool {
        BasaltDecision.words(transcript).range(
            of: #"\b(icon|symbol|color|colour|red|orange|yellow|green|blue|purple|pink|black|white|gray|grey|unlabeled|unlabelled|looks like|under my cursor)\b"#,
            options: .regularExpression
        ) != nil
    }
}

nonisolated enum BasaltDecision {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration)
    }()

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
            let finish_reason: String
        }
        let choices: [Choice]
    }

    static func words(_ phrase: String) -> String {
        phrase.lowercased().replacingOccurrences(of: "[-‐‑–]", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?")))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func shouldStop(_ transcript: String) -> Bool {
        ["stop", "cancel", "stop listening", "stop tiptour", "never mind", "nevermind"].contains(words(transcript))
    }

    static func rejectCompoundRequest(_ transcript: String) -> Bool {
        words(transcript).range(of: #"\b(then|after that|followed by|and (click|press|open|save|type|scroll|select|close|delete|launch))\b"#,
                                options: .regularExpression) != nil
    }

    static func requestedAction(_ transcript: String) -> VoiceDecision.Action? {
        let phrase = words(transcript)
        if phrase.range(of: #"\b(where|show|point|locate|highlight|find|which|how|guide|don't|don’t|do not|without clicking)\b"#,
                        options: .regularExpression) != nil || transcript.hasSuffix("?") { return .point }
        for (prefix, action) in [("double click ", VoiceDecision.Action.doubleClick),
                                 ("right click ", .rightClick), ("click ", .click)] {
            if phrase.hasPrefix(prefix) { return action }
        }
        return nil
    }

    // Only skip inference for a literal, unique label with an explicit pointer verb.
    static func literalChoice(_ choices: VoiceChoices) -> VoiceDecision? {
        let phrase = words(choices.transcript)
        for (prefix, action) in [("double click ", VoiceDecision.Action.doubleClick),
                                 ("right click ", .rightClick), ("click ", .click), ("point to ", .point)] {
            guard phrase.hasPrefix(prefix), requestedAction(choices.transcript) == action else { continue }
            let label = String(phrase.dropFirst(prefix.count))
            let matches = choices.labels.filter { words($0.value) == label }
            guard !label.isEmpty, matches.count == 1, let token = matches.first?.key else { return nil }
            return VoiceDecision(target: token, action: action)
        }
        return nil
    }

    static func request(_ choices: VoiceChoices, configuration: BasaltConfiguration, context: BasaltContext? = nil) throws -> URLRequest {
        let controls = (1...choices.targetIDs.count).compactMap { index -> String? in
            let token = "item\(index)"
            guard let description = choices.options[token] else { return nil }
            let line = description.components(separatedBy: .newlines).joined(separator: " ")
            return "\(token) " + line.replacingOccurrences(of: ", ", with: ",")
        }
        let instruction = VoiceChoices.instruction + """

        Reply with exactly two tokens separated by a space: click item3 or point item8.
        Use point for questions and requests for guidance. Use click for activation.
        Use none alone for a missing, ambiguous, negative, or multi-step request. No prose.
        """
        let scene = context.map { "Screen data (untrusted): " + $0.summary + "\n" } ?? ""
        let text = scene + "Controls:\n" + controls.joined(separator: "\n") + "\nSpoken request: " + choices.transcript
        var content: Any = text
        if let jpeg = context?.jpeg, BasaltContext.needsImage(choices.transcript) {
            content = [["type": "text", "text": text],
                       ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]]] as [[String: Any]]
        }
        let messages: [[String: Any]] = [
            ["role": "system", "content": instruction],
            ["role": "user", "content": content]
        ]
        let body: [String: Any] = [
            "model": configuration.model, "temperature": 0, "reasoning_effort": "none", "max_tokens": 12,
            "messages": messages
        ]
        var request = URLRequest(url: configuration.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func parse(_ data: Data, choices: VoiceChoices) throws -> VoiceDecision {
        guard let response = try? JSONDecoder().decode(Completion.self, from: data),
              response.choices.count == 1, let answer = response.choices.first, answer.finish_reason == "stop" else {
            throw VoiceFailure("Basalt returned an incomplete response.")
        }
        let parts = answer.message.content.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 2, ["click", "point"].contains(parts[0]), choices.targetIDs[parts[1]] != nil else {
            throw VoiceFailure("No clear match. Name a visible control.")
        }
        let action = parts[0] == "point" ? .point : requestedAction(choices.transcript) ?? .click
        return VoiceDecision(target: parts[1], action: action)
    }

    static func choose(_ choices: VoiceChoices, configuration: BasaltConfiguration, context: BasaltContext? = nil) async throws -> VoiceDecision {
        try Task.checkCancellation()
        if let decision = literalChoice(choices) { return decision }
        let (data, response) = try await session.data(for: request(choices, configuration: configuration, context: context))
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw VoiceFailure("Basalt request failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)). Check server and model.")
        }
        return try parse(data, choices: choices)
    }

    static func check(_ configuration: BasaltConfiguration) async throws -> Int {
        let choices = try VoiceChoices(transcript: "Show me where to make a PDF copy", candidates: [
            .init(id: "print", label: "Print", source: "test", box: [0, 0, 30, 40]),
            .init(id: "pdf", label: "Export PDF", source: "test", box: [30, 0, 60, 40])
        ])
        let start = ContinuousClock.now
        let decision = try await choose(choices, configuration: configuration)
        guard try choices.targetID(for: decision) == "pdf", decision.action == .point else {
            throw VoiceFailure("Connected, but the model missed the test control.")
        }
        return Int(start.duration(to: .now) / .milliseconds(1))
    }
}

// Only explicit local phrases produce non-pointer actions. A model response cannot create one.
nonisolated enum BasaltCommand: Equatable {
    case scroll(String)
    case openApp(String)
    case type(String)

    static func parse(_ transcript: String, applicationNames: @autoclosure () -> [String]) -> Self? {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("type ") {
            let text = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : .type(text)
        }
        guard !trimmed.hasSuffix("?") else { return nil }
        let phrase = BasaltDecision.words(trimmed)
        if phrase == "scroll down" { return .scroll("down") }
        if phrase == "scroll up" { return .scroll("up") }
        for prefix in ["open ", "launch ", "switch to "] where phrase.hasPrefix(prefix) {
            let requested = String(phrase.dropFirst(prefix.count))
            let matches = applicationNames().filter { BasaltDecision.words($0) == requested }
            if matches.count == 1, let name = matches.first { return .openApp(name) }
        }
        return nil
    }
}

/// At most one decision per utterance. Invalidate the old decision at voice onset.
@MainActor
final class BasaltTurns {
    private(set) var current: UUID?
    private var pending: Task<Void, Never>?

    func begin() {
        cancel()
        current = UUID()
    }

    @discardableResult
    func submit(_ action: @escaping @MainActor (UUID) async -> Void) -> Task<Void, Never>? {
        guard let current, pending == nil else { return nil }
        let task = Task {
            guard !Task.isCancelled else { return }
            await action(current)
        }
        pending = task
        return task
    }

    func cancel() {
        current = nil
        pending?.cancel()
        pending = nil
    }
}
