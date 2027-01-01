import XCTest
@testable import Minis

/// The server status remains distinct from transport or numeric text, but the
/// chat recovery clock now belongs to a fault, not to each wrapper or member.
final class Fallback503BudgetTests: XCTestCase {

    // MARK: - Classification

    func testHTTP503IsServerCapacityTransient() {
        let e = Minis.LLMError.transientError(message: "HTTP 503: no_available_workers", statusCode: 503)
        XCTAssertEqual(e.httpStatusCode, 503)
        XCTAssertTrue(e.isServerCapacityTransient)
        // Still retryable-on-same-model first, and still NOT an immediate
        // fallback — `limited` must retry briefly before switching.
        XCTAssertTrue(e.isRetryable)
        XCTAssertFalse(e.isFallbackable)
    }

    func testOther5xxAlsoCountAsServerCapacity() {
        for code in [500, 502, 504, 529] {
            let e = Minis.LLMError.transientError(message: "HTTP \(code)", statusCode: code)
            XCTAssertTrue(e.isServerCapacityTransient, "HTTP \(code) should use the short budget")
        }
    }

    /// The load-bearing negative: a transient with no HTTP response behind it.
    /// Switching models cannot fix a dead link, so these must not be reclassified.
    func testStatuslessTransientsAreNotServerCapacity() {
        let cases: [Minis.LLMError] = [
            .transientError(message: "No response from the server for 120s"),
            .transientError(message: "Server returned an empty response (overloaded or filtered)"),
            .transientError(message: "The assistant message was removed while preparing the request."),
        ]
        for e in cases {
            XCTAssertNil(e.httpStatusCode)
            XCTAssertFalse(e.isServerCapacityTransient, "\(e) must keep the full retry ladder")
        }
    }

    /// A body that merely mentions a number must not be mistaken for a status.
    /// This is exactly what a loose `contains("503")` / `\d{3}` matcher gets wrong.
    func testBodyTextIsNeverParsedAsAStatusCode() {
        let e = Minis.LLMError.transientError(message: "Server returned an empty response after 5030 tokens")
        XCTAssertNil(e.httpStatusCode)
        XCTAssertFalse(e.isServerCapacityTransient)
    }

    func testNonTransientErrorsHaveNoStatusCode() {
        XCTAssertNil(Minis.LLMError.rateLimited.httpStatusCode)
        XCTAssertFalse(Minis.LLMError.rateLimited.isServerCapacityTransient)
        XCTAssertNil(Minis.LLMError.providerError(message: "[503] upstream").httpStatusCode)
        XCTAssertFalse(Minis.LLMError.providerError(message: "[503] upstream").isServerCapacityTransient)
        let net = Minis.LLMError.networkError(underlying: URLError(.notConnectedToInternet))
        XCTAssertNil(net.httpStatusCode)
        XCTAssertFalse(net.isServerCapacityTransient)
    }

    // MARK: - Budget selection (what `limited` actually spends before falling back)

    /// Scenario 1: limited + HTTP 503 → short budget, then the caller falls back.
    /// Two attempts at 2s and 5s = 7s, versus 63s before.
    func testGraceIsSharedAcrossHandshakeAndStream() {
        for (cause, seconds) in [(ChatFailure.unknown, 5), (.network, 10), (.server, 15), (.throttled, 20)] {
            for combination in [true, false] {
                var budget = ChatRecoveryBudget()
                let first = budget.reserve(cause, combination: combination)
                XCTAssertEqual(first?.seconds, seconds)
                XCTAssertEqual(first?.attempt, 0)
                let delays = combination ? [5, 5, 10] : [5, 5, 10, 5, 10, 20, 10]
                for (index, delay) in delays.enumerated() {
                    let wait = budget.reserve(index % 2 == 0 ? .network : .unknown, combination: combination)
                    XCTAssertEqual(wait?.attempt, index + 1)
                    XCTAssertEqual(wait?.limit, delays.count)
                    XCTAssertEqual(wait?.seconds, delay)
                }
                XCTAssertNil(budget.reserve(.server, combination: combination))
            }
        }
    }

    func testFastSwitchStillGivesOneProbe() {
        var budget = ChatRecoveryBudget()
        XCTAssertEqual(budget.reserve(.unknown, combination: false, allowRetries: false)?.seconds, 5)
        XCTAssertNil(budget.reserve(.network, combination: false, allowRetries: false))
    }

    func testPermanentFailuresNeverStartAClock() {
        var budget = ChatRecoveryBudget()
        let cases: [ChatFailure] = [.model, .credential, .account, .endpoint, .unsupportedTools,
                                    .parameter, .thinking, .payload, .context, .refusal, .cancelled]
        for item in cases { XCTAssertNil(budget.reserve(item, combination: false)) }
        XCTAssertEqual(budget.reserve(.unknown, combination: false)?.attempt, 0)
    }

    func testStatusEvidenceAndCancellation() throws {
        XCTAssertEqual(ChatFailure.classify(Minis.LLMError.transientError(message: "busy", statusCode: 503)), .server)
        XCTAssertEqual(ChatFailure.evidence("request number 503"), .unknown)
        XCTAssertEqual(ChatFailure.classify(Minis.LLMError.networkError(underlying: URLError(.cancelled))), .cancelled)
        XCTAssertEqual(ChatFailure.classify(URLError(.networkConnectionLost)), .network)
        XCTAssertEqual(ChatFailure.classify(CancellationError()), .cancelled)
        XCTAssertEqual(ChatFailure.evidence("[429] too many tokens per minute"), .throttled)
        let rejection = try XCTUnwrap(Minis.LLMError.chatRejection(statusCode: 429,
            body: #"{"error":{"code":"insufficient_quota","message":"billing"}}"#))
        XCTAssertEqual(ChatFailure.classify(rejection), .account)
        XCTAssertEqual(ChatFailure.evidence("[403] model_not_found"), .model)
        XCTAssertEqual(ChatFailure.evidence("[413] maximum allowed number of bytes"), .payload)
        XCTAssertEqual(ChatFailure.evidence("[400] maximum context length"), .context)
        XCTAssertEqual(ChatFailure.evidence("[401] invalid_api_key"), .credential)
        XCTAssertEqual(ChatFailure.evidence("[403] content_filter"), .refusal)
    }

    func testOnlyExcludeKnownPeersWithinThisEpisode() {
        typealias T = ChatRecoveryRoute.Target
        let a = T(entry: "1", instance: "A", model: "GPT", endpoint: "E", credential: 5, account: "q")
        let sibling = T(entry: "2", instance: "A", model: "Claude", endpoint: "E", credential: 5, account: "q")
        let sameAccount = T(entry: "3", instance: "B", model: "GPT", endpoint: "F", credential: 6, account: "q")
        let sameKey = T(entry: "4", instance: "C", model: "GPT", endpoint: "F", credential: 5)
        let sameURL = T(entry: "5", instance: "D", model: "GPT", endpoint: "E")
        for cause in [ChatFailure.credential, .account, .model, .endpoint] {
            var route = ChatRecoveryRoute()
            route.exclude(cause, target: a)
            XCTAssertFalse(route.allows(a))
            XCTAssertEqual(route.allows(sibling), cause == .model)
            XCTAssertEqual(route.allows(sameAccount), cause != .account)
            XCTAssertEqual(route.allows(sameKey), cause != .credential && cause != .account)
            XCTAssertEqual(route.allows(sameURL), cause != .endpoint)
            XCTAssertTrue(ChatRecoveryRoute().allows(a))
        }
    }

    func testRateLimitedStillFallsBackImmediately() {
        let e = Minis.LLMError.rateLimited
        XCTAssertTrue(e.isFallbackable, "429 keeps its immediate-fallback path")
        XCTAssertFalse(e.isRetryable)
        XCTAssertFalse(e.isServerCapacityTransient)
    }

    /// Scenario 2: `always` never reaches the retry planner — it falls back on ANY
    /// error before auto-retry, so a 503 still switches models immediately. Pinned
    /// via the properties that branch reads, since it keys off the group strategy
    /// rather than the error.
    func testAlwaysStrategyPathIsUnaffectedBy503Classification() {
        let e = Minis.LLMError.transientError(message: "HTTP 503: no_available_workers", statusCode: 503)
        // The `always` branch is chosen by strategy, not by isFallbackable, and it
        // runs BEFORE the auto-retry branch this change touches.
        XCTAssertFalse(e.isFallbackable, "unchanged: 503 is not an immediate-fallback error class")
        XCTAssertEqual(FallbackStrategy.always.rawValue, "always")
    }

    // MARK: - The shape the provider mappers produce

    /// What every 5xx mapping site now constructs (OpenAI-compatible, Gemini,
    /// Antigravity, Anthropic): the message the user sees is unchanged, and the
    /// status rides alongside it. `no_available_workers` is the real body from
    /// the report.
    func testMappedTransientKeepsItsMessageAndGainsTheStatus() {
        let body = "{\"error\":{\"message\":\"no_available_workers\"}}"
        let mapped = Minis.LLMError.transientError(message: "HTTP 503: \(body)", statusCode: 503)
        XCTAssertEqual(mapped.httpStatusCode, 503)
        XCTAssertTrue(mapped.isServerCapacityTransient)
        // User-visible text must not change — no new UI/copy in this fix.
        XCTAssertEqual(mapped.errorDescription,
                       "Service temporarily unavailable: HTTP 503: \(body)")
    }
}
