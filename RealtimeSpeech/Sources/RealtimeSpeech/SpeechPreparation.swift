import Foundation

/// Only unused recognizers can be held here. Each session gets exclusive decoder state.
@MainActor
public final class SpeechPreparation {
    private let directory: URL
    private var pending: (id: UUID, adaptive: Bool, task: Task<StreamingRecognizer, Error>)?

    public init(directory: URL) {
        self.directory = directory
    }

    public func cancel() {
        pending?.task.cancel()
        pending = nil
    }

    public func prepare(adaptive: Bool) {
        guard pending?.adaptive != adaptive else { return }
        cancel()
        let task = Task(priority: .userInitiated) { [directory] in
            let recognizer = StreamingRecognizer(adaptive: adaptive)
            try Task.checkCancellation()
            try await recognizer.load(directory: directory)
            try Task.checkCancellation()
            return recognizer
        }
        pending = (UUID(), adaptive, task)
    }

    public func take(adaptive: Bool) async throws -> StreamingRecognizer {
        try Task.checkCancellation()
        prepare(adaptive: adaptive)
        guard let current = pending else { throw CancellationError() }
        let result = await current.task.result
        try Task.checkCancellation()
        guard pending?.id == current.id else { throw CancellationError() }
        pending = nil
        return try result.get()
    }
}
