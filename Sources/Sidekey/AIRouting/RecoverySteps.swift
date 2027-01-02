import Foundation

/// Capture the recipient of a model request, never its credentials. Editing a
/// custom endpoint while a card is parked must not redirect the old input.
struct RecoveryDestination: Equatable, Sendable {
    let route: FeatureRoute?
    let server: String?

    @MainActor init(_ feature: AIFeature, routing source: AIRoutingStore? = nil) {
        let routing = source ?? .shared
        route = routing.route(for: feature)
        if case .server(let id) = route?.account { server = routing.server(id)?.baseURL }
        else { server = nil }
    }
}

extension ModelRecovery {
    /// A new model or server needs a separate, explicit decision. Opening
    /// Settings or billing never approves sending a saved transcript.
    func checkCleanup(_ original: RecoveryDestination, current: RecoveryDestination) throws {
        guard current != (confirmedDestination ?? original) else { return }
        guard let route = current.route else { throw ModelFailure(.configuration) }
        confirmedDestination = current
        caption = "Use \(route.model) for this text? Your audio stays on its original route."
        action = "Use model"
        account = route.account
        throw ModelFailure(.destination)
    }

    /// The recording checkpoint advances to text before any cleanup starts.
    /// Failure of the next operation leaves the transcript, not an audio retry.
    func resumeText(recognize: (Data) async throws -> String,
                    cleanup: (String) async throws -> String) async throws -> String {
        if original == nil, let audio {
            let text = try await recognize(audio)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ModelFailure(.empty) }
            original = text
            self.audio = nil
            caption = nil
        }
        guard let original else { throw ModelFailure(.empty) }
        return try await cleanup(original)
    }

    static func voice(_ feature: AIFeature, error: Error, audio: Data, partial: String,
                      destination: RecoveryDestination, again: @escaping () -> Void) -> ModelRecovery {
        let item = ModelRecovery(feature, failure: ModelFailure(error: error), account: destination.route?.account)
        if audio.isEmpty {
            let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            item.original = text.isEmpty ? nil : text
            item.caption = text.isEmpty ? "No recording was saved. Speak again or type your request."
                : "Only part of your speech was recognized. No request was sent."
            item.action = "Speak again"
            item.operation = { _ in again(); return nil }
        } else {
            item.audio = audio
            let language = PrivacyPreferences.shared.selectedLanguage?.code
            item.caption = "Recording kept until you quit. Review the text before using it."
            item.operation = { item in
                guard destination == RecoveryDestination(feature) else { throw ModelFailure(.configuration) }
                return try await item.resumeText(recognize: { audio in
                    let transcriber = ProviderBatchTranscriber.forFeature(feature)
                    guard await transcriber.isAvailable() else { throw ModelFailure(.configuration) }
                    return try await transcriber.transcribe(audio: audio, language: language)
                }, cleanup: { $0 })
            }
        }
        return item
    }
}
