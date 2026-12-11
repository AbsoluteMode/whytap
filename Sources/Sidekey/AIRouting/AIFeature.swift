import Foundation

/// How a feature uses a model. Shown as a small caption next to the feature in
/// Keys & models, and narrows the model list to what fits.
enum AIFeatureMode: String, Codable, Sendable {
    case realtime
    case recorded
    case llm
    case llmWithTools
    case decision

    var label: String {
        switch self {
        case .realtime: return "real-time"
        case .recorded: return "recorded"
        case .llm: return "LLM"
        case .llmWithTools: return "LLM with tools"
        case .decision: return "Decision"
        }
    }
}

/// Every place the app calls an AI model. Each feature has its own route
/// (provider account + model) in `AIRoutingStore`, stored under the raw value,
/// so raw values must not change. Declaration order is the row order in
/// Keys & models.
enum AIFeature: String, CaseIterable, Codable, Sendable {
    case dropFast
    case dropSmart
    case dropSmartCleanup
    // Retained only to decode historical usage and old routing documents.
    case dropSmartDecision
    case meetings
    case meetingNotes
    case agent
    case agentVoice
    // Historical usage IDs only; no runtime, settings row or assignable route.
    case retiredMeetingText = "meetingAssistant"
    case retiredMeetingAudio = "meetingAssistantAudio"
    case voiceSearch
    case translation
    // Historical usage IDs and Costs rows (Subtitles' Audio translate
    // sessions record under subtitlesAudio). Subtitles run only on
    // `SubtitleAudioTranslate`: no Speech or LLM route; saved ones are ignored
    // and kept for a rollback build.
    // WHY: .project-docs/decisions/2026-11-22-subtitle-audio-translate-slot.md
    case subtitlesAudio
    case subtitlesTranslation

    var isActive: Bool {
        switch self {
        // The Agent runs on the user's Claude Code or Codex: its text route is
        // kept (rollback build, Costs history) but nothing assigns or reads it.
        // WHY: .project-docs/decisions/2026-11-27-agent-harness-cli.md
        case .agent,
             .dropSmartDecision, .retiredMeetingText, .retiredMeetingAudio,
             .subtitlesAudio, .subtitlesTranslation: return false
        default: return true
        }
    }
    static var activeCases: [AIFeature] { allCases.filter(\.isActive) }

    var title: String {
        switch self {
        case .dropFast: return "Drop Fast"
        case .dropSmart: return "Drop Smart"
        case .dropSmartCleanup: return "Drop Smart cleanup"
        case .dropSmartDecision: return "Drop Smart decision"
        case .meetings: return "Meetings"
        case .meetingNotes: return "Meeting notes"
        case .agent: return "Agent"
        case .agentVoice: return "Agent voice"
        case .retiredMeetingText: return "Retired meeting text"
        case .retiredMeetingAudio: return "Retired meeting audio"
        case .voiceSearch: return "Voice search"
        case .translation: return "Translation"
        case .subtitlesAudio: return "Subtitles audio"
        case .subtitlesTranslation: return "Subtitles translation"
        }
    }

    var mode: AIFeatureMode {
        switch self {
        case .dropFast, .dropSmart, .agentVoice, .voiceSearch, .subtitlesAudio, .retiredMeetingAudio: return .realtime
        case .meetings: return .recorded
        case .dropSmartCleanup, .meetingNotes, .translation, .subtitlesTranslation: return .llm
        case .agent, .retiredMeetingText: return .llmWithTools
        case .dropSmartDecision: return .decision
        }
    }

    /// Fast and Smart Drop route separately: the feature for a Drop output mode.
    static func drop(_ mode: TranscriptionMode) -> AIFeature {
        switch mode {
        case .fast: return .dropFast
        case .smart: return .dropSmart
        }
    }

    /// What kind of model this feature needs from a provider of `kind`, or
    /// `nil` when that provider cannot serve it. The answer follows from the
    /// feature's mode; the switches are exhaustive on purpose, so a new
    /// provider kind or mode cannot be added without deciding every cell.
    ///
    /// Meetings send the finished recording to the provider's pre-recorded
    /// API with speaker labels: Soniox's file API, ElevenLabs speech-to-text
    /// and Deepgram pre-recorded, so they offer recorded (async) models. A
    /// user's own server and On this Mac still run the recording through a
    /// real-time adapter in chunks, without speakers
    /// (`docs/specs/api-and-models.md`, the recorded mode of meetings).
    // WHY: .project-docs/decisions/2026-11-21-recorded-meeting-models.md
    func modelUse(on kind: AIProviderKind) -> ModelUse? {
        guard isActive else { return nil }
        // Gemini (`.google`) is nil in every cell: its key serves Voice
        // translation alone, which has no feature route, so no picker,
        // proposal or resolver may offer it.
        // WHY: .project-docs/decisions/2026-12-01-gemini-provider-key.md
        switch mode {
        case .realtime:
            switch kind {
            // On this Mac serves every speech feature: the microphone ones
            // through their own session, Subtitles audio through
            // `OnDeviceStreamingAdapter`.
            // WHY: .project-docs/decisions/2026-11-21-on-device-everywhere.md
            // OpenAI transcribes live speech on the shared OpenAI key; its
            // live speech translation stays Subtitles' own Audio translate
            // slot (`SubtitleAudioTranslate`), which is no feature route.
            // WHY: .project-docs/decisions/2026-11-22-openai-speech-provider.md
            case .soniox, .deepgram, .elevenLabs, .openAI, .openAICompatible, .onDevice: return .realtimeSTT
            case .openRouter, .anthropic, .google: return nil
            }
        case .recorded:
            switch kind {
            case .soniox, .deepgram, .elevenLabs: return .asyncSTT
            case .openAICompatible: return .realtimeSTT
            // The recording fed through `OnDeviceStreamingAdapter` in phrases,
            // like a user's own server: a transcript without speaker labels.
            // WHY: .project-docs/decisions/2026-11-21-on-device-everywhere.md
            case .onDevice: return .realtimeSTT
            // No OpenAI model labels speakers (the diarizing one is retired by
            // OpenAI) and its file endpoint takes 25 MB, under 15 minutes.
            // WHY: .project-docs/decisions/2026-11-22-openai-speech-provider.md
            case .openRouter, .openAI, .anthropic, .google: return nil
            }
        case .llm:
            switch kind {
            case .openRouter, .openAI, .anthropic, .openAICompatible: return .chat
            case .soniox, .deepgram, .elevenLabs, .onDevice, .google: return nil
            }
        case .decision:
            switch kind {
            case .openRouter, .openAI: return .decision
            case .soniox, .deepgram, .elevenLabs, .anthropic, .openAICompatible, .onDevice, .google: return nil
            }
        case .llmWithTools:
            switch kind {
            case .openRouter, .openAI, .anthropic: return .chatWithTools
            case .soniox, .deepgram, .elevenLabs, .openAICompatible, .onDevice, .google: return nil
            }
        }
    }
}

/// The kind of model a provider offers a feature.
enum ModelUse: String, Codable, Sendable {
    /// Streaming speech-to-text over a live connection.
    case realtimeSTT
    /// Speech-to-text of a finished recording.
    case asyncSTT
    /// Text in, text out.
    case chat
    /// Text in, text out, with tool calls (the agent).
    case chatWithTools
    /// Typed decisions and probabilities, with no generated text.
    case decision
    /// Live speech in, its translation (and the heard original) out.
    case speechTranslation
}

/// What a provider can do. Which key it runs on is the account's business
/// (`ProviderAccount`): several user servers share the one kind.
enum AIProviderKind: String, CaseIterable, Codable, Sendable {
    case soniox
    case deepgram
    case elevenLabs
    case openRouter
    case openAI
    /// Anthropic's own Messages API and OpenCode's `anthropic` provider.
    case anthropic
    /// Google AI Studio (Gemini API). Key only: `modelUse` offers it for no
    /// feature, so no route, picker or onboarding step can choose it; Voice
    /// translation reads its key directly.
    // WHY: .project-docs/decisions/2026-12-01-gemini-provider-key.md
    case google
    case openAICompatible
    /// Speech recognition by a model downloaded to this Mac: no key, no network.
    case onDevice

    var displayName: String {
        switch self {
        case .soniox: return "Soniox"
        case .deepgram: return "Deepgram"
        case .elevenLabs: return "ElevenLabs"
        case .openRouter: return "OpenRouter"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        // The company, as on the other tiles; its models keep their names.
        // WHY: .project-docs/decisions/2026-12-01-gemini-provider-key.md
        case .google: return "Google"
        case .openAICompatible: return "OpenAI-compatible server"
        case .onDevice: return "On this Mac"
        }
    }
}
