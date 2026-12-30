import XCTest
@testable import Sidekey

final class AIUsageTests: XCTestCase {
    private func storeURL() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("usage.sqlite")
    }
    private func event(_ amount: Double?, feature: AIFeature = .dropSmartCleanup,
                       account: ProviderAccount = .openRouter, model: String = "test/model", at date: Date = Date()) -> AIUsageEvent {
        AIUsageEvent(createdAt: date, context: .init(feature: feature, account: account, model: model),
                     currency: account == .elevenLabs ? .elevenLabsCredits : .usd,
                     amount: amount, basis: amount == nil ? .unavailable : .reported)
    }

    func test_persistence_deduplication_and_exclusive_end_boundary() async throws {
        let url = storeURL(), store = AIUsageStore(url: url)
        let start = Date(timeIntervalSince1970: 1_000), end = Date(timeIntervalSince1970: 2_000)
        let first = event(0.004, at: start)
        try await store.insert(first)
        try await store.insert(first)
        try await store.insert(event(0.1, at: end))
        let reopened = AIUsageStore(url: url)
        let rows = try await reopened.events(from: start, to: end)
        XCTAssertEqual(rows, [first])
    }

    @MainActor func test_models_and_features_come_from_history_and_group_paired_routes_once() {
        let rows = AIUsageCostRow.grouped([
            event(0.02, model: "old/model"), event(0.03, model: "new/model"),
            event(nil, feature: .dropSmart, account: .elevenLabs, model: "scribe_v2_realtime"),
            event(0.04, feature: .meetingNotes)
        ])
        XCTAssertEqual(rows.map(\.title), ["Drop Smart", "Meetings"])
        XCTAssertEqual(rows[0].models.count, 3)
        XCTAssertEqual(AIUsageTotal(events: rows[0].events, currency: .usd).text, "$0.05")
        XCTAssertEqual(AIUsageTotal(events: rows[0].events, currency: .elevenLabsCredits).text, "Unavailable")
        XCTAssertEqual(AIUsageTotal(events: rows[1].events, currency: .elevenLabsCredits).text, "—")
    }

    /// The Agent's voice and its answers are one Costs row, as in Models:
    /// nothing spent on either is dropped, and each model stays a line.
    @MainActor func test_agent_voice_and_answer_costs_share_the_agent_row() {
        let rows = AIUsageCostRow.grouped([
            event(0.5, feature: .agent, model: "anthropic/claude-sonnet-5.5"),
            event(0.25, feature: .agentVoice, account: .soniox, model: "stt-rt-v5"),
            event(120, feature: .agentVoice, account: .elevenLabs, model: "scribe_v3_live"),
            event(0.01, feature: .voiceSearch, account: .soniox, model: "stt-rt-v5"),
        ])
        XCTAssertEqual(rows.map(\.title), ["Agent", "Voice search"])
        XCTAssertEqual(rows[0].events.count, 3)
        XCTAssertEqual(rows[0].models.map(\.model), ["anthropic/claude-sonnet-5.5", "scribe_v3_live", "stt-rt-v5"])
        XCTAssertEqual(AIUsageTotal(events: rows[0].events, currency: .usd).text, "$0.75")
        XCTAssertEqual(AIUsagePrice(events: rows[0].events).text, "$0.75\n\(120.formatted()) credits")
        let voiceOnly = AIUsageCostRow.grouped([event(0.25, feature: .agentVoice, account: .soniox, model: "stt-rt-v5")])
        XCTAssertEqual(voiceOnly.map(\.title), ["Agent"])
    }

    func test_every_journal_event_contributes_to_exactly_one_feature_including_retired_routes() {
        let events = AIFeature.allCases.map { event(0.01, feature: $0) }
        let rows = AIUsageCostRow.grouped(events)
        XCTAssertEqual(rows.flatMap(\.events).map(\.id).sorted(), events.map(\.id).sorted())
        let historic = AIUsageCostRow.grouped([
            event(0.02, feature: .dropSmartDecision),
            event(nil, feature: .retiredMeetingText),
            event(12, feature: .retiredMeetingAudio, account: .elevenLabs)
        ])
        XCTAssertEqual(historic.map(\.title), ["Drop Smart", "Meetings"])
        XCTAssertEqual(historic.map { AIUsagePrice(events: $0.events).text },
                       ["$0.02", "USD unavailable. 1 unpriced call\n12 credits"])
    }

    func test_partial_unknown_cost_and_small_nonzero_cost_are_not_free() {
        let events = [event(0.02), event(nil)]
        XCTAssertEqual(AIUsageTotal(events: events, currency: .usd).text, "$0.02")
        XCTAssertEqual(AIUsageTotal(events: events, currency: .usd).detail, "1 unpriced call")
        XCTAssertEqual(AIUsageTotal(events: [event(0.000001)], currency: .usd).text, "< $0.0001")
        XCTAssertEqual(AIUsageTotal(events: [event(0)], currency: .usd).text, "$0.00")
        XCTAssertEqual(AIUsageTotal(events: [event(0.01, account: .elevenLabs)], currency: .elevenLabsCredits).text, "< 0.1")
    }

    func test_one_price_preserves_mixed_units_and_unknown_portions() {
        let events = [event(0.02), event(1234, account: .elevenLabs)]
        XCTAssertEqual(AIUsagePrice(events: events).text, "$0.02\n\(1234.formatted()) credits")
        XCTAssertEqual(AIUsagePrice(events: [event(nil, account: .elevenLabs)]).text, "Credits unavailable. 1 unpriced call")
        XCTAssertEqual(AIUsagePrice(events: [event(0.02), event(nil)]).text, "$0.02. 1 unpriced call")
    }

    func test_each_currency_explains_its_own_estimates_and_excluded_calls() {
        let estimatedCredits = AIUsageEvent(context: .init(feature: .dropFast, account: .elevenLabs, model: "scribe_v2_realtime"),
            currency: .elevenLabsCredits, amount: 1776.5, basis: .estimated)
        let price = AIUsagePrice(events: [event(6.22), event(nil), event(nil),
                                        estimatedCredits, event(nil, account: .elevenLabs)])
        XCTAssertEqual(price.lines.map(\.currency), [.usd, .elevenLabsCredits])
        XCTAssertEqual(price.lines.map(\.value), ["$6.22", 1776.5.formatted(.number.precision(.fractionLength(0...1))) + " credits"])
        XCTAssertEqual(price.lines.map(\.detail), ["2 unpriced calls", "Estimated · 1 unpriced call"])
        XCTAssertTrue(AIUsagePrice(events: []).lines.isEmpty)
        XCTAssertNil(AIUsagePrice(events: [event(0)]).lines.first?.detail)
    }

    func test_elevenlabs_model_details_explain_missing_duration_separately_from_missing_rate() {
        let missingDuration = event(nil, feature: .dropFast, account: .elevenLabs, model: "scribe_v2")
        let missingRate = AIUsageEvent.speech(.init(feature: .dropFast, account: .elevenLabs, model: "scribe_v2"), seconds: 60)
        let unknown = AIUsageModelRow(id: "fixture", events: [missingDuration])
        XCTAssertEqual(unknown.total, "Credits unavailable. 1 unpriced call")
        XCTAssertTrue(unknown.pricingExplanation?.contains("durations were not recorded") == true)
        let unpriced = AIUsageModelRow(id: "fixture", events: [missingRate])
        XCTAssertEqual(unpriced.recordedMinutes, 1)
        XCTAssertEqual(unpriced.pricingExplanation, "Credit rate unavailable for this model.")

        let known = AIUsageEvent(context: missingRate.context, currency: .elevenLabsCredits,
                                amount: 18, basis: .estimated, audioSeconds: 60)
        let complete = AIUsageModelRow(id: "fixture", events: [known])
        XCTAssertNil(complete.pricingExplanation)
        let partial = AIUsageModelRow(id: "fixture", events: [missingDuration, known])
        XCTAssertEqual(partial.total, "18 credits. Estimated · 1 unpriced call")
        XCTAssertEqual(partial.recordedMinutes, 1)
        XCTAssertEqual(partial.pricingExplanation, unknown.pricingExplanation)
        XCTAssertNil(AIUsageModelRow(id: "usd", events: [event(nil)]).pricingExplanation)
    }

    @MainActor func test_each_costs_visit_defaults_to_this_month() {
        let model = AIUsageCostsViewModel(store: AIUsageStore(url: storeURL()))
        XCTAssertEqual(model.period, .month)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        model.period = .custom
        model.provider = .current(.elevenLabs)
        model.beginVisit(now: now)
        XCTAssertEqual(model.period, .month)
        XCTAssertNil(model.provider)
        XCTAssertEqual(model.start, Calendar.current.dateInterval(of: .month, for: now)?.start)
        XCTAssertEqual(model.end, now)
    }

    @MainActor func test_provider_filter_changes_the_total_features_and_models_without_another_lookup() async throws {
        let store = AIUsageStore(url: storeURL())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = event(0.25, model: "shared", at: now)
        let second = event(nil, model: "shared", at: now)
        let credits = event(36, feature: .dropSmart, account: .elevenLabs, model: "shared", at: now)
        let previous = event(1, feature: .translation, at: now.addingTimeInterval(-30))
        for call in [first, second, credits, previous] { try await store.insert(call) }
        var lookups = 0
        let model = AIUsageCostsViewModel(store: store) { events in
            lookups += 1
            return .init(events: events, elevenLabsRateUnavailable: true)
        }
        await model.load(DateInterval(start: now, duration: 1))
        XCTAssertEqual(model.providers, [.current(.elevenLabs), .current(.openRouter)])
        XCTAssertEqual(model.rows.map(\.summary), ["3 calls · 2 models"])
        model.provider = .current(.openRouter)
        XCTAssertEqual(model.rows.map(\.summary), ["2 calls · 1 model"])
        XCTAssertEqual(model.rows.first?.models.first?.provider, "OpenRouter")
        XCTAssertEqual(AIUsagePrice(events: model.pricedEvents).text, "$0.25. 1 unpriced call")
        XCTAssertNil(model.pricingMessage)
        model.provider = .current(.elevenLabs)
        XCTAssertEqual(model.rows.map(\.summary), ["1 call · 1 model"])
        XCTAssertEqual(model.pricedEvents, [credits])
        XCTAssertNotNil(model.pricingMessage)
        XCTAssertEqual(lookups, 1)
        await model.load(DateInterval(start: previous.createdAt, duration: 1))
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertTrue(model.pricedEvents.isEmpty)
        XCTAssertEqual(model.provider, .current(.elevenLabs), "Keep the chosen filter when comparing periods")
        model.provider = nil
        XCTAssertEqual(model.rows.map(\.title), ["Translation"])
        XCTAssertEqual(model.pricedEvents, [previous])
        XCTAssertEqual(lookups, 2)
    }

    @MainActor func test_provider_filter_keeps_historical_google_and_separates_tiers_of_one_model() async throws {
        let store = AIUsageStore(url: storeURL())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let google = try XCTUnwrap(AIUsageContext(feature: .translation, storedAccountID: "google",
                                                 model: "gemini-4-live-translate"))
        let legacy = AIUsageEvent(createdAt: now, context: google, currency: .usd,
                                  amount: 0.03, basis: .estimated, audioSeconds: 60)
        try await store.insert(legacy)
        for tier in [LLMServiceTier.standard, .priority] {
            var call = event(0.02, feature: .dropEdit, model: "fixture", at: now)
            call.id = tier.eventPrefix + UUID().uuidString
            try await store.insert(call)
        }

        let model = AIUsageCostsViewModel(store: store) { .init(events: $0) }
        await model.load(DateInterval(start: now, duration: 1))
        XCTAssertEqual(model.providers.map(\.displayName), ["Google", "OpenRouter"])
        model.provider = model.providers.first
        XCTAssertEqual(model.pricedEvents, [legacy])
        XCTAssertEqual(model.rows.first?.models.first?.provider, "Google")
        model.provider = .current(.openRouter)
        XCTAssertEqual(model.rows.map(\.title), ["Edit"])
        XCTAssertEqual(model.rows.map(\.summary), ["2 calls · 1 model"])
        XCTAssertEqual(model.rows.first?.models.map(\.provider), ["OpenRouter · Priority", "OpenRouter · Standard"])
        XCTAssertEqual(AIUsagePrice(events: model.pricedEvents).text, "$0.04")
    }

    @MainActor func test_invalid_dates_clear_a_previous_price_warning() async throws {
        let store = AIUsageStore(url: storeURL())
        let call = event(0.25)
        try await store.insert(call)
        let model = AIUsageCostsViewModel(store: store) { .init(events: $0, sonioxUnavailable: true) }
        await model.load(DateInterval(start: call.createdAt.addingTimeInterval(-1), duration: 2))
        XCTAssertNotNil(model.pricingMessage)
        await model.load(nil)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertNil(model.loadedInterval)
        XCTAssertNil(model.pricingMessage)
        XCTAssertFalse(model.failed || model.loading || model.pricingLoading)
    }

    @MainActor func test_delayed_prices_cannot_replace_a_newer_period() async throws {
        let store = AIUsageStore(url: storeURL())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let earlier = event(0.5, at: now.addingTimeInterval(-60))
        let current = event(1, feature: .translation, at: now)
        try await store.insert(earlier)
        try await store.insert(current)
        let started = expectation(description: "Checking the earlier period")
        let gate = AsyncStream<Void>.makeStream()
        let model = AIUsageCostsViewModel(store: store) { events in
            if events.first?.id == earlier.id {
                started.fulfill()
                for await _ in gate.stream { break }
                return .init(events: events, sonioxUnavailable: true)
            }
            return .init(events: events)
        }
        let pending = Task { await model.load(DateInterval(start: earlier.createdAt, duration: 60)) }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(model.pricedEvents, [earlier])
        XCTAssertTrue(model.pricingLoading)
        let latest = DateInterval(start: now, duration: 60)
        await model.load(latest)
        gate.continuation.finish()
        await pending.value
        XCTAssertEqual(model.loadedInterval, latest)
        XCTAssertEqual(model.pricedEvents, [current])
        XCTAssertEqual(model.rows.map(\.title), ["Translation"])
        XCTAssertNil(model.pricingMessage)
        XCTAssertFalse(model.loading || model.pricingLoading)
    }

    @MainActor func test_price_save_failure_keeps_readable_history_visible_and_refresh_recovers() async throws {
        let store = AIUsageStore(url: storeURL())
        let call = event(nil, at: Date(timeIntervalSince1970: 1_800_000_000))
        try await store.insert(call)
        let interval = DateInterval(start: call.createdAt, duration: 60)
        var amount = -1.0
        let model = AIUsageCostsViewModel(store: store) { events in
            .init(events: events.map {
                AIUsageEvent(id: $0.id, createdAt: $0.createdAt, context: $0.context,
                             currency: $0.currency, amount: amount, basis: .reported)
            })
        }
        await model.load(interval)
        XCTAssertFalse(model.failed)
        XCTAssertNotNil(model.pricingMessage)
        XCTAssertEqual(model.rows.first?.events, [call])
        amount = 0.67
        await model.load(interval)
        XCTAssertNil(model.pricingMessage)
        XCTAssertEqual(model.pricedEvents.first?.amount, amount)
        XCTAssertEqual(model.rows.first?.events.count, 1)
    }

    func test_invalid_amounts_and_currency_are_rejected() async throws {
        let store = AIUsageStore(url: storeURL())
        for value in [-1.0, Double.nan, .infinity] {
            do { try await store.insert(event(value)); XCTFail("invalid amount accepted") } catch {}
        }
        let wrongCurrency = AIUsageEvent(context: .init(feature: .dropFast, account: .elevenLabs, model: "scribe"),
                                        currency: .usd, amount: 1, basis: .reported)
        do { try await store.insert(wrongCurrency); XCTFail("currency silently converted") } catch {}
    }

    func test_local_calendar_period_includes_today_and_custom_end_day() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        let now = ISO8601DateFormatter().date(from: "2026-10-20T12:00:00Z")!
        let today = AIUsagePeriod.today.interval(now: now, start: now, end: now, calendar: calendar)!
        XCTAssertEqual(today.start, ISO8601DateFormatter().date(from: "2026-10-19T21:00:00Z"))
        XCTAssertEqual(today.duration, 86400)
        let custom = AIUsagePeriod.custom.interval(now: now, start: today.start.addingTimeInterval(-86400), end: now, calendar: calendar)!
        XCTAssertEqual(custom.duration, 2 * 86400)
        XCTAssertNil(AIUsagePeriod.custom.interval(now: now, start: now, end: today.start.addingTimeInterval(-86400), calendar: calendar))
    }

    func test_period_boundaries_when_the_clock_jumps_at_local_midnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
        let iso = ISO8601DateFormatter()
        let now = try XCTUnwrap(iso.date(from: "2026-09-06T12:00:00Z"))
        let nextDay = try XCTUnwrap(iso.date(from: "2026-09-07T03:00:00Z"))
        for period in [AIUsagePeriod.today, .week, .month, .custom] {
            let interval = try XCTUnwrap(period.interval(now: now, start: now, end: now, calendar: calendar))
            XCTAssertEqual(interval.end, nextDay, period.title)
            if period == .week {
                XCTAssertEqual(interval.start, iso.date(from: "2026-08-31T04:00:00Z"))
            }
        }
    }

    func test_previous_day_and_month_handle_leap_years_and_year_boundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let iso = ISO8601DateFormatter()
        let now = try XCTUnwrap(iso.date(from: "2024-02-29T16:00:00Z"))  // March 1 in Tokyo
        let yesterday = try XCTUnwrap(AIUsagePeriod.yesterday.interval(now: now, start: now, end: now, calendar: calendar))
        let february = try XCTUnwrap(AIUsagePeriod.lastMonth.interval(now: now, start: now, end: now, calendar: calendar))
        XCTAssertEqual(yesterday.start, iso.date(from: "2024-02-28T15:00:00Z"))
        XCTAssertEqual(yesterday.end, iso.date(from: "2024-02-29T15:00:00Z"))
        XCTAssertEqual(february.start, iso.date(from: "2024-01-31T15:00:00Z"))
        XCTAssertEqual(february.end, yesterday.end)
        let january = try XCTUnwrap(iso.date(from: "2026-01-31T00:00:00Z"))
        let december = try XCTUnwrap(AIUsagePeriod.lastMonth.interval(now: january, start: now, end: now, calendar: calendar))
        XCTAssertEqual(december.start, iso.date(from: "2025-11-30T15:00:00Z"))
        XCTAssertEqual(december.end, iso.date(from: "2025-12-31T15:00:00Z"))
    }

    func test_audio_estimates_use_actual_transmitted_model_and_never_guess_elevenlabs_credits() {
        let context = AIUsageContext(feature: .dropFast, account: .soniox, model: "stt-rt-v5")
        let estimate = AIUsageEvent.speech(context, seconds: 3600)
        XCTAssertEqual(estimate.amount, 0.12)
        XCTAssertEqual(estimate.basis, .estimated)
        let credits = AIUsageEvent.speech(.init(feature: .dropFast, account: .elevenLabs, model: "scribe_v2_realtime"), seconds: 60)
        XCTAssertNil(credits.amount)
        XCTAssertEqual(credits.currency, .elevenLabsCredits)
        XCTAssertEqual(credits.basis, .unavailable)
        XCTAssertNil(AIUsageEvent.speech(.init(feature: .dropFast, account: .soniox, model: "new-unpriced-model"), seconds: 60).amount)
    }

    func test_missing_duration_is_unpriced_even_with_an_hourly_rate() {
        let context = AIUsageContext(feature: .dropFast, account: .soniox, model: "stt-rt-v6")
        for duration in [0, -1, Double.nan, .infinity] {
            let event = AIUsageEvent.speech(context, seconds: duration)
            XCTAssertEqual(event.audioSeconds, 0)
            XCTAssertNil(event.amount)
            XCTAssertEqual(event.basis, .unavailable)
        }
    }

    func test_legacy_speech_estimates_without_duration_do_not_hide_reported_zeros() {
        for account in [ProviderAccount.soniox, .openAI] {
            let context = AIUsageContext(feature: .dropFast, account: account, model: "speech")
            let legacy = AIUsageEvent(context: context, currency: .usd, amount: 0, basis: .estimated)
            let reported = AIUsageEvent(context: context, currency: .usd, amount: 0, basis: .reported)
            XCTAssertEqual(AIUsagePrice(events: [legacy]).text, "USD unavailable. 1 unpriced call")
            XCTAssertEqual(AIUsagePrice(events: [legacy, reported]).text, "$0.00. 1 unpriced call")
        }
    }

    func test_wav_duration_uses_audio_chunk_and_rejects_invalid_headers() {
        let wav = TurnAudioBuffer.wav(fromPCM16: Data(count: 32_000))
        XCTAssertEqual(AIUsageAudio.wavSeconds(wav), 1)
        XCTAssertNil(AIUsageAudio.wavSeconds(Data(count: 32_000)))
        XCTAssertNil(AIUsageAudio.wavSeconds(wav.prefix(44)))
    }

    func test_agent_deduplicates_step_parts_and_preserves_each_paid_step() {
        var recorded: [AIUsageEvent] = []
        let meter = AIUsageAgentMeter(account: .anthropic, model: "claude-test", record: { recorded.append($0) })
        let first = #"{"type":"step_finish","sessionID":"session-test","part":{"id":"a","cost":0.02}}"#
        meter.consume(first); meter.consume(first)
        meter.consume(#"{"type":"step_finish","sessionID":"session-test","part":{"id":"b","cost":0.03}}"#)
        meter.finish(); meter.finish()
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded.compactMap(\.amount).reduce(0, +), 0.05, accuracy: 0.000001)
        XCTAssertTrue(recorded.allSatisfy { $0.context.account == .anthropic })
        XCTAssertTrue(recorded.allSatisfy { $0.basis == .estimated })
    }

    func test_openai_agent_expenses_keep_the_direct_provider_identity() {
        var events: [AIUsageEvent] = []
        let meter = AIUsageAgentMeter(account: OpenCodeModelProvider.openAI.account, model: "selected-openai-model",
                                      record: { events.append($0) })
        meter.consume(#"{"type":"step_finish","sessionID":"fixture","part":{"id":"one","cost":0.01}}"#)
        meter.finish()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.context.account, .openAI)
        XCTAssertEqual(events.first?.context.model, "selected-openai-model")
    }

    func test_agent_interrupted_later_step_and_child_task_preserve_incomplete_total() {
        for tail in [#"{"type":"step_start"}"#, #"{"type":"tool_use","part":{"tool":"task"}}"#] {
            var events: [AIUsageEvent] = []
            let meter = AIUsageAgentMeter(account: .openRouter, model: "paid-model", record: { events.append($0) })
            meter.consume(#"{"type":"step_finish","part":{"id":"one","cost":0.02}}"#)
            meter.consume(tail); meter.finish(); meter.finish()
            XCTAssertEqual(events.count, 2)
            XCTAssertEqual(AIUsagePrice(events: events).text, "$0.02. Estimated · 1 unpriced call")
        }
    }

    func test_agent_cancel_during_child_work_without_tool_event_remains_incomplete() {
        var events: [AIUsageEvent] = []
        let meter = AIUsageAgentMeter(account: .openRouter, model: "paid-model", record: { events.append($0) })
        meter.consume(#"{"type":"step_finish","part":{"id":"parent","cost":0.02}}"#)
        meter.finish(interrupted: true); meter.finish(interrupted: true)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(AIUsagePrice(events: events).text, "$0.02. Estimated · 1 unpriced call")
    }

    func test_agent_missing_pricing_and_early_exit_remain_unknown() {
        var events: [AIUsageEvent] = []
        let meter = AIUsageAgentMeter(account: .openRouter, model: "not-free", record: { events.append($0) })
        meter.consume(#"{"type":"step_finish","part":{"id":"step","cost":0}}"#)
        meter.finish()
        XCTAssertEqual(events.count, 1); XCTAssertNil(events[0].amount)
        let second = AIUsageAgentMeter(account: .openRouter, model: "other", record: { events.append($0) })
        second.finish(); second.finish()
        XCTAssertEqual(events.count, 2); XCTAssertNil(events[1].amount)
    }

    func test_metered_audio_preserves_final_join_and_records_close_once() async {
        let upstream = Upstream()
        var events: [AIUsageEvent] = []
        let meter = AIUsageMeteredSession(upstream: upstream,
            context: .init(feature: .dropFast, account: .soniox, model: "stt-rt-v5"), record: { events.append($0) })
        XCTAssertEqual(meter.finalsJoin, .verbatim)
        await meter.sendAudio(Data(count: 32_000))
        await meter.endInput(); await meter.close(); await meter.close()
        XCTAssertEqual(events.count, 1); XCTAssertEqual(events[0].audioSeconds, 1)
        XCTAssertEqual(upstream.bytes, 32_000); XCTAssertEqual(upstream.ends, 1)
        var output: [BYOKStreamEvent] = []
        for await item in meter.events { output.append(item) }
        XCTAssertEqual(output, [.done("test")])
    }

    func test_meter_uses_accepted_audio_and_does_not_price_failed_session() async {
        for failed in [false, true] {
            let upstream = Upstream()
            upstream.snapshot = .init(acceptedAudioBytes: 16_000, failed: failed)
            var events: [AIUsageEvent] = []
            let meter = AIUsageMeteredSession(upstream: upstream,
                context: .init(feature: .dropFast, account: .soniox, model: "stt-rt-v5"), record: { events.append($0) })
            await meter.sendAudio(Data(count: 32_000)); await meter.close()
            XCTAssertEqual(events.count, 1); XCTAssertEqual(events[0].audioSeconds, 0.5)
            XCTAssertEqual(events[0].basis, failed ? .unavailable : .estimated)
            if failed { XCTAssertNil(events[0].amount) }
        }
    }

    func test_elevenlabs_meter_retains_exact_session_reference_for_credit_reconciliation() async {
        let upstream = Upstream()
        upstream.snapshot = .init(acceptedAudioBytes: nil, providerReference: "session-fixture")
        var events: [AIUsageEvent] = []
        let meter = AIUsageMeteredSession(upstream: upstream,
            context: .init(feature: .dropFast, account: .elevenLabs, model: "scribe_v2_realtime"), record: { events.append($0) })
        await meter.sendAudio(Data(count: 32_000)); await meter.close()
        XCTAssertEqual(events.first?.id, "elevenlabs:session-fixture")
        XCTAssertNil(events.first?.amount)
    }

    private final class Upstream: BYOKUpstreamSession {
        let events = AsyncStream<BYOKStreamEvent> { c in c.yield(.done("test")); c.finish() }
        var finalsJoin: BYOKTranscriptJoin { .verbatim }
        var bytes = 0, ends = 0
        var snapshot: BYOKUsageSnapshot?
        func usageSnapshot() async -> BYOKUsageSnapshot? { snapshot }
        func sendAudio(_ pcm: Data) async { bytes += pcm.count }
        func endInput() async { ends += 1 }
        func close() async {}
    }
}

final class AIUsageLLMTests: XCTestCase {
    func test_openrouter_cost_and_resolved_model_recorded_without_prompt_or_reply() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.reset() }
        StubURLProtocol.handler = { _ in (200, [:], Data(#"{"model":"actual/model","usage":{"cost":0.0123},"choices":[{"message":{"content":"private-reply"}}]}"#.utf8)) }
        var events: [AIUsageEvent] = []
        let client = OpenRouterLLMClient(session: session, usageSink: { events.append($0) })
        let route = DirectLLMRoute(endpoint: .openRouter(apiKey: "fixture-key"), model: "requested/model",
            usageContext: .init(feature: .translation, account: .openRouter, model: "requested/model"))
        _ = try await client.complete(route: route, messages: [.init(role: "user", content: "private-prompt")])
        XCTAssertEqual(events.count, 1); XCTAssertEqual(events[0].amount, 0.0123)
        XCTAssertEqual(events[0].context.model, "actual/model"); XCTAssertEqual(events[0].context.feature, .translation)
        _ = try await client.complete(endpoint: route.endpoint, model: route.model, messages: [])
        XCTAssertEqual(events.count, 1, "synthetic checks have no feature context")
    }

    func test_billed_empty_content_still_recorded_and_custom_cost_not_assumed_usd() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.reset() }
        StubURLProtocol.handler = { _ in (200, [:], Data(#"{"usage":{"cost":0.01},"choices":[]}"#.utf8)) }
        var events: [AIUsageEvent] = []
        let client = OpenRouterLLMClient(session: session, usageSink: { events.append($0) })
        let context = AIUsageContext(feature: .meetingNotes, account: .openRouter, model: "test")
        do { _ = try await client.complete(route: .init(endpoint: .openRouter(apiKey: "fixture"), model: "test", usageContext: context), messages: []); XCTFail() } catch {}
        XCTAssertEqual(events[0].amount, 0.01)
        let custom = AIUsageContext(feature: .meetingNotes, account: .server(UUID()), model: "test")
        do { _ = try await client.complete(route: .init(endpoint: .custom(baseURL: URL(string: "https://fixture.invalid/v1")!, apiKey: nil), model: "test", usageContext: custom), messages: []); XCTFail() } catch {}
        XCTAssertEqual(events.count, 2); XCTAssertNil(events[1].amount)
    }
}
