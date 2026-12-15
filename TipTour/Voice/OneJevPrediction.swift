import Foundation

/// One speculative text decision. Only the final-transcript path can consume it.
@MainActor
final class OneJevPrediction {
    struct Input {
        let turn: UUID
        let pid: Int32
        let display: CGRect
        let choices: VoiceChoices
        let context: BasaltContext

        func matches(_ other: Input) -> Bool {
            turn == other.turn && pid == other.pid && display == other.display &&
            choices.transcript == other.choices.transcript &&
            choices.options == other.choices.options && choices.targetIDs == other.choices.targetIDs &&
            context.summary == other.context.summary && context.jpeg == nil && other.context.jpeg == nil
        }
    }

    typealias Inference = @MainActor (Input) async throws -> VoiceDecision?
    enum Hit: String { case ready, joined }

    private var active: Input?
    // An explicit abstention is final for matching input. Only a failed request needs a retry.
    private struct Answer { let selection: VoiceDecision? }
    private var job: Task<Answer?, Never>?
    private var started = false
    private var completed = false
    private var turnID: UUID?
    private(set) var sent = 0
    private(set) var hit: Hit?

    func reset() {
        discard()
        turnID = nil
        sent = 0
        hit = nil
    }

    private func discard() {
        job?.cancel()
        job = nil
        active = nil
        started = false
        completed = false
    }

    /// Invalidate an old request immediately, even if the new partial isn't eligible yet.
    func revise(_ text: String) {
        if active?.choices.transcript != text { discard() }
    }

    static func hasCorrection(_ text: String) -> Bool {
        let words = BasaltDecision.words(text).split(separator: " ")
        return words.dropFirst(2).contains { ["actually", "no", "instead", "scratch"].contains($0) }
    }

    static func eligible(_ text: String) -> Bool {
        let phrase = BasaltDecision.words(text)
        let words = phrase.split(separator: " ").map(String.init)
        guard words.count >= 3, let first = words.first, let last = words.last,
              !["type", "open", "launch", "scroll", "switch", "stop", "cancel", "dictate"].contains(first),
              !["the","a","an","to","for","is","it","and","of","me","this","that","my","where","how","no","actually","click","view"].contains(last),
              !hasCorrection(phrase), !BasaltDecision.shouldStop(phrase), !BasaltDecision.rejectCompoundRequest(phrase),
              !BasaltContext.needsImage(phrase) else { return false }
        return true
    }

    func offer(_ input: Input, infer: @escaping Inference) {
        if turnID != input.turn { reset(); turnID = input.turn }
        if active?.matches(input) == true { return }
        discard()
        let choices = input.choices
        guard sent < 2, input.context.jpeg == nil, Self.eligible(choices.transcript),
              BasaltDecision.literalChoice(choices) == nil else { return }
        let last = BasaltDecision.words(choices.transcript).split(separator: " ").last ?? ""
        // Complete control words can start earlier. Debounce token fragments and filler.
        let words = choices.labels.values.flatMap { $0.lowercased().split(separator: " ") }
        let complete = words.contains(last)
        if !complete && words.contains(where: { $0.hasPrefix(last) }) { return }
        active = input
        job = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(complete ? 35 : 110))
                try Task.checkCancellation()
                guard let self, self.active?.matches(input) == true else { return nil }
                self.started = true
                self.sent += 1
                let answer = try await infer(input)
                try Task.checkCancellation()
                guard self.active?.matches(input) == true else { return nil }
                self.completed = true
                return Answer(selection: answer)
            } catch {
                // Transient failures retain the normal final decision path.
                return nil
            }
        }
    }

    /// Never delay a final request to finish a debounce. A changed turn cannot receive an old answer.
    func consume(_ final: Input) async throws -> VoiceDecision? {
        try Task.checkCancellation()
        guard let job, started, active?.matches(final) == true else { discard(); return nil }
        let state: Hit = completed ? .ready : .joined
        let result = await job.value
        try Task.checkCancellation()
        guard active?.matches(final) == true else { throw CancellationError() }
        discard()
        guard let result else { return nil }
        hit = state
        let selection = try OneJevDecision.requireMatch(result.selection)
        _ = try final.choices.targetID(for: selection)
        return selection
    }
}
