import Foundation
import Testing
@testable import Tembr

// MARK: - Writing in another language, without Google

final class TranslateStub: URLProtocol, @unchecked Sendable {
    struct Step { var delay: Double; var status: Int; var text: String; var body: String? = nil; var retryAfter: String? = nil }

    nonisolated(unsafe) private static var steps: [String: [Step]] = [:]
    nonisolated(unsafe) private static var log: [(model: String, at: Date)] = []
    private static let lock = NSLock()
    private let stopped = NSLock()
    nonisolated(unsafe) private var over = false

    static func reset(_ plan: [String: Step]) { reset(plan.mapValues { [$0] }) }
    static func reset(_ plan: [String: [Step]]) { lock.withLock { steps = plan; log = [] } }
    static var calls: [(model: String, at: Date)] { lock.withLock { log } }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TranslateStub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { stopped.withLock { over = true } }

    override func startLoading() {
        let model = request.url?.absoluteString.contains("3.5") == true ? "first" : "second"
        let step = Self.lock.withLock { () -> Step in
            Self.log.append((model, Date()))
            guard var queue = Self.steps[model], let next = queue.first else { return Step(delay: 0, status: 500, text: "") }
            if queue.count > 1 { queue.removeFirst() }
            Self.steps[model] = queue
            return next
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + step.delay) { [self] in
            guard !stopped.withLock({ over }) else { return }
            let body = step.body ?? #"{"candidates":[{"content":{"parts":[{"text":"\#(step.text)"}]}}]}"#
            let headers = step.retryAfter.map { ["Retry-After": $0] }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: step.status, httpVersion: nil, headerFields: headers)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

// MARK: - The hedged tries, without the network

final class TryLog: @unchecked Sendable {
    private let lock = NSLock()
    private var started: [String] = []

    func add(_ name: String) { lock.withLock { started.append(name) } }
    var all: [String] { lock.withLock { started } }
}

@Suite struct DictationHedgeTests {
    private func step(_ name: String, after: Double, takes: Double, text: String?, log: TryLog) -> DictationTranslation.Try {
        DictationTranslation.Try(after: after, model: name) {
            log.add(name)
            try? await Task.sleep(nanoseconds: UInt64(takes * 1_000_000_000))
            if Task.isCancelled { return .init(model: name, problem: "cancelled", seconds: takes) }
            return .init(text: text, model: name, problem: text == nil ? "HTTP 503" : nil, seconds: takes)
        }
    }

    @Test func aFastFirstTryIsEnough() async {
        let log = TryLog()
        let tried = await DictationTranslation.hedged([step("a", after: 0, takes: 0.02, text: "Hello.", log: log),
                                                       step("b", after: 0.5, takes: 0.02, text: "Hi.", log: log)], deadline: 3)
        #expect(tried.map(\.text) == ["Hello."])
        #expect(log.all == ["a"])
    }

    @Test func aSlowTryBringsInTheNextOnTime() async {
        let log = TryLog()
        let started = Date()
        let tried = await DictationTranslation.hedged([step("a", after: 0, takes: 8, text: "Hello.", log: log),
                                                       step("b", after: 0.2, takes: 0.05, text: "Hi.", log: log)], deadline: 9)
        #expect(tried.compactMap(\.text) == ["Hi."])
        #expect(tried.first?.step == 1)
        #expect(Date().timeIntervalSince(started) < 4.0)
    }

    @Test func aFailedTryBringsInTheNextAtOnce() async {
        let log = TryLog()
        let started = Date()
        let tried = await DictationTranslation.hedged([step("a", after: 0, takes: 0.02, text: nil, log: log),
                                                       step("b", after: 4, takes: 0.02, text: "Hi.", log: log)], deadline: 5)
        #expect(tried.map(\.problem) == ["HTTP 503", nil])
        #expect(Date().timeIntervalSince(started) < 3.0)
    }

    @Test func whenEveryTryHangsTheWaitEndsAtTheDeadline() async {
        let log = TryLog()
        let started = Date()
        let tried = await DictationTranslation.hedged([step("a", after: 0, takes: 10, text: "Hello.", log: log),
                                                       step("b", after: 0.1, takes: 10, text: "Hi.", log: log),
                                                       step("c", after: 0.2, takes: 10, text: "Hey.", log: log)], deadline: 0.5)
        let took = Date().timeIntervalSince(started)
        #expect(tried.compactMap(\.text).isEmpty)
        #expect(tried.map(\.model) == ["a", "b", "c"])
        #expect(tried.allSatisfy { $0.problem?.contains("still waiting") == true })
        #expect(took >= 0.45 && took < 4.0)
    }

    @Test func whenEveryTryFailsTheDeadlineIsNotAwaited() async {
        let log = TryLog()
        let started = Date()
        let tried = await DictationTranslation.hedged([step("a", after: 0, takes: 0.01, text: nil, log: log),
                                                       step("b", after: 4, takes: 0.01, text: nil, log: log),
                                                       step("c", after: 5, takes: 0.01, text: nil, log: log)], deadline: 8)
        #expect(tried.count == 3)
        #expect(tried.compactMap(\.text).isEmpty)
        #expect(log.all == ["a", "b", "c"])
        #expect(Date().timeIntervalSince(started) < 3.0)
    }

    @Test func thePlanTriesBothModelsTwiceAndRacesInTrouble() {
        let calm = DictationTranslation.tries("Salam.", to: "en", key: "k", session: .shared, backupSession: .shared,
                                              retrySession: .shared, race: false)
        #expect(calm.map(\.model) == [DictationTranslation.model, DictationTranslation.backup, DictationTranslation.model, DictationTranslation.backup])
        #expect(calm.map(\.after) == [0, DictationTranslation.hedgeAfter, DictationTranslation.retryAfter, DictationTranslation.lastAfter])
        #expect(calm.allSatisfy { $0.after < DictationTranslation.deadline })
        let racing = DictationTranslation.tries("Salam.", to: "en", key: "k", session: .shared, backupSession: .shared,
                                                retrySession: .shared, race: true)
        #expect(racing.map(\.after).prefix(2) == [0, 0])
    }

    @Test func aModelOutOfQuotaIsLeftOutOfThePlan() {
        func plan(_ out: Set<String>, race: Bool = false) -> [DictationTranslation.Try] {
            DictationTranslation.tries("Salam.", to: "en", key: "k", session: .shared, backupSession: .shared, retrySession: .shared,
                                       race: race, out: out)
        }
        #expect(plan([DictationTranslation.model], race: true).map(\.model) == [DictationTranslation.backup, DictationTranslation.backup])
        #expect(plan([DictationTranslation.model]).map(\.after) == [0, DictationTranslation.retryAfter])
        #expect(plan([DictationTranslation.backup]).map(\.model) == [DictationTranslation.model, DictationTranslation.model])
        #expect(plan(Set(DictationTranslation.models)).isEmpty)
    }

    private func quotaStep(_ name: String, after: Double, takes: Double = 0.02, log: TryLog) -> DictationTranslation.Try {
        DictationTranslation.Try(after: after, model: name) {
            log.add(name)
            try? await Task.sleep(nanoseconds: UInt64(takes * 1_000_000_000))
            return .init(model: name, problem: "HTTP 429", seconds: takes, limit: .init(until: Date().addingTimeInterval(60)))
        }
    }

    @Test func aQuotaAnswerStopsThatModelAndAllowsOneTryOfTheOther() async {
        let log = TryLog()
        let tried = await DictationTranslation.hedged([quotaStep("a", after: 0, log: log),
                                                       step("b", after: 0.8, takes: 0.02, text: nil, log: log),
                                                       quotaStep("a", after: 1.0, log: log),
                                                       step("b", after: 1.2, takes: 0.02, text: "Hi.", log: log)], deadline: 3)
        #expect(log.all == ["a", "b"])
        #expect(tried.map(\.problem) == ["HTTP 429", "HTTP 503"])

        let racing = TryLog()
        let raced = await DictationTranslation.hedged([quotaStep("a", after: 0, log: racing),
                                                       step("b", after: 0, takes: 0.3, text: nil, log: racing),
                                                       quotaStep("a", after: 1.0, log: racing),
                                                       step("b", after: 1.2, takes: 0.02, text: "Hi.", log: racing)], deadline: 3)
        #expect(racing.all == ["a", "b"])
        #expect(raced.count == 2)
    }

    @Test func aFailureDoesNotStartASecondTryOfAModelStillAnswering() async {
        let log = TryLog()
        let started = Date()
        let tried = await DictationTranslation.hedged([step("a", after: 0, takes: 0.3, text: "Hello.", log: log),
                                                       step("b", after: 0, takes: 0.02, text: nil, log: log),
                                                       step("a", after: 2, takes: 0.02, text: "Hello again.", log: log),
                                                       step("b", after: 2.5, takes: 0.02, text: nil, log: log)], deadline: 3)
        #expect(tried.compactMap(\.text) == ["Hello."])
        #expect(log.all.filter { $0 == "a" }.count == 1)
        #expect(Date().timeIntervalSince(started) < 1.5)
    }

    @Test func twoAnswersThatCameBackUnchangedEndTheTries() async {
        let log = TryLog()
        func same(_ name: String, after: Double) -> DictationTranslation.Try {
            DictationTranslation.Try(after: after, model: name) {
                log.add(name)
                return .init(model: name, problem: "the text came back untranslated", seconds: 0.01, same: true)
            }
        }
        let tried = await DictationTranslation.hedged([same("a", after: 0), same("b", after: 0.8), same("a", after: 1.6), same("b", after: 2.2)], deadline: 3)
        #expect(log.all == ["a", "b"])
        #expect(tried.filter(\.same).count == 2)
    }

    @Test func aCancelledRunStartsNoMoreTries() async {
        let log = TryLog()
        let run = Task {
            await DictationTranslation.hedged([step("a", after: 0, takes: 5, text: "Hello.", log: log),
                                               step("b", after: 0.2, takes: 5, text: "Hi.", log: log),
                                               step("a", after: 0.4, takes: 5, text: "Hello.", log: log)], deadline: 3)
        }
        try? await Task.sleep(for: .milliseconds(100))
        run.cancel()
        let started = Date()
        let tried = await run.value
        #expect(Date().timeIntervalSince(started) < 1.0)
        try? await Task.sleep(for: .milliseconds(500))
        #expect(log.all == ["a"])
        #expect(tried.compactMap(\.text).isEmpty)
    }
}

// MARK: - The whole path, with Google stubbed

@Suite(.serialized) struct DictationTranslateTests {
    private func translate(trouble: DictationTranslation.Trouble, quota: DictationTranslation.Quota = DictationTranslation.Quota(),
                           hedge: Double = 3, retry: Double = 3.5, last: Double = 4, deadline: Double = 6) async -> [DictationTranslation.Attempt] {
        await DictationTranslation.translateTrying("Salam.", to: "en", key: "test-key", session: TranslateStub.session(),
                                                   backupSession: TranslateStub.session(), retrySession: TranslateStub.session(),
                                                   timing: .init(hedge: hedge, retry: retry, last: last, deadline: deadline), trouble: trouble,
                                                   quota: quota)
    }

    private func outcome(_ text: String = "Salam.", from spoken: String? = nil, quota: DictationTranslation.Quota,
                         trouble: DictationTranslation.Trouble = DictationTranslation.Trouble()) async -> DictationTranslation.Outcome {
        await DictationTranslation.translate(text, from: spoken, to: "en", key: "test-key", session: TranslateStub.session(),
                                             backupSession: TranslateStub.session(), retrySession: TranslateStub.session(),
                                             timing: .init(hedge: 3, retry: 3.5, last: 4, deadline: 6), trouble: trouble, quota: quota)
    }

    static let dailyLimit = #"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","message":"You exceeded your current quota. * Quota exceeded for metric: generativelanguage.googleapis.com/generate_content_free_tier_requests, limit: 500, model: gemini-3.5-flash-lite","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaMetric":"generativelanguage.googleapis.com/generate_content_free_tier_requests","quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}]},{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"39s"}]}}"#
    static let minuteLimit = #"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","message":"Quota exceeded. Please retry in 12.5s.","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaId":"GenerateRequestsPerMinutePerProjectPerModel"}]},{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"20s"}]}}"#

    @Test func aFastFirstModelIsEnough() async {
        TranslateStub.reset(["first": .init(delay: 0.02, status: 200, text: "Hello."), "second": .init(delay: 0, status: 200, text: "Hi.")])
        let trouble = DictationTranslation.Trouble()
        let tried = await translate(trouble: trouble)
        #expect(tried.map(\.text) == ["Hello."])
        #expect(TranslateStub.calls.map(\.model) == ["first"])
        #expect(!trouble.racing(at: Date()))
    }

    @Test func aSlowFirstModelBringsInTheSecondAndTheNextTryRacesBoth() async {
        TranslateStub.reset(["first": .init(delay: 2.5, status: 200, text: "Hello."), "second": .init(delay: 0.05, status: 200, text: "Hi.")])
        let trouble = DictationTranslation.Trouble()
        let started = Date()
        let tried = await translate(trouble: trouble, hedge: 0.2)
        let took = Date().timeIntervalSince(started)
        #expect(tried.compactMap(\.text) == ["Hi."])
        #expect(tried.first?.model == DictationTranslation.backup)
        #expect(took < 2.0)
        #expect(trouble.racing(at: Date()))

        TranslateStub.reset(["first": .init(delay: 0.3, status: 200, text: "Hello."), "second": .init(delay: 0.6, status: 200, text: "Hi.")])
        let again = await translate(trouble: trouble)
        let calls = TranslateStub.calls
        #expect(calls.count == 2)
        if calls.count == 2 { #expect(abs(calls[1].at.timeIntervalSince(calls[0].at)) < 1.0) }
        #expect(again.compactMap(\.text) == ["Hello."])
        #expect(!trouble.racing(at: Date()))
    }

    @Test func aFirstModelThatHangsIsAskedAgainOnAnotherConnection() async {
        TranslateStub.reset(["first": [.init(delay: 9, status: 200, text: "Late."), .init(delay: 0.05, status: 200, text: "Hello.")],
                             "second": [.init(delay: 9, status: 503, text: "")]])
        let started = Date()
        let tried = await translate(trouble: DictationTranslation.Trouble(), hedge: 0.2, retry: 0.4)
        let took = Date().timeIntervalSince(started)
        #expect(tried.compactMap(\.text) == ["Hello."])
        #expect(tried.last?.step == 2)
        #expect(TranslateStub.calls.map(\.model) == ["first", "second", "first"])
        #expect(took < 2.5)
    }

    @Test func anAnswerInTheSpokenLanguageCountsAsAFailedTry() async {
        TranslateStub.reset(["first": .init(delay: 0.02, status: 200, text: "Bu gün hava çox gözəldir."),
                             "second": .init(delay: 0.02, status: 200, text: "The weather is very nice today.")])
        let tried = await DictationTranslation.translateTrying("Bu gün hava çox gözəldir.", from: "az", to: "en", key: "test-key",
                                                               session: TranslateStub.session(), backupSession: TranslateStub.session(),
                                                               retrySession: TranslateStub.session(), timing: .init(hedge: 3, retry: 3.5, last: 4, deadline: 6),
                                                               trouble: DictationTranslation.Trouble(), quota: DictationTranslation.Quota())
        #expect(tried.map(\.text) == [nil, "The weather is very nice today."])
        #expect(tried.first?.problem == "the text came back untranslated")

        TranslateStub.reset(["first": .init(delay: 0.02, status: 200, text: "Bu gün hava çox gözəldir.")])
        let unknown = await DictationTranslation.translateTrying("Bu gün hava çox gözəldir.", to: "en", key: "test-key",
                                                                 session: TranslateStub.session(), backupSession: TranslateStub.session(),
                                                                 retrySession: TranslateStub.session(), timing: .init(hedge: 3, retry: 3.5, last: 4, deadline: 6),
                                                                 trouble: DictationTranslation.Trouble(), quota: DictationTranslation.Quota())
        #expect(unknown.map(\.text) == ["Bu gün hava çox gözəldir."])
        #expect(DictationTranslation.mustChange("Привет, как дела?", from: "ru-RU", to: "en"))
        #expect(!DictationTranslation.mustChange("Kubernetes 1.30", from: "az", to: "en"))
        #expect(!DictationTranslation.mustChange("Hello there, my friend.", from: "en-US", to: "en"))
    }

    @Test func failuresBringInTheOtherModelAtOnce() async {
        TranslateStub.reset(["first": .init(delay: 0.02, status: 503, text: ""), "second": .init(delay: 0.02, status: 200, text: "Hi.")])
        let started = Date()
        let tried = await translate(trouble: DictationTranslation.Trouble())
        #expect(Date().timeIntervalSince(started) < 2.5)
        #expect(tried.map(\.problem) == ["HTTP 503", nil])
        #expect(tried.last?.text == "Hi.")
    }

    @Test func whenGoogleFailsEveryTryNothingIsReturnedQuickly() async {
        TranslateStub.reset(["first": .init(delay: 0.01, status: 500, text: ""), "second": .init(delay: 0.01, status: 503, text: "")])
        let started = Date()
        let tried = await translate(trouble: DictationTranslation.Trouble())
        #expect(tried.compactMap(\.text).isEmpty)
        #expect(tried.count == 4)
        #expect(Set(tried.compactMap(\.problem)) == ["HTTP 500", "HTTP 503"])
        #expect(Date().timeIntervalSince(started) < 2.5)
    }

    @Test func aQuotaAnswerOnTheBackupStopsTheTries() async {
        TranslateStub.reset(["first": .init(delay: 0.01, status: 500, text: ""), "second": .init(delay: 0.01, status: 429, text: "")])
        let quota = DictationTranslation.Quota()
        let tried = await translate(trouble: DictationTranslation.Trouble(), quota: quota)
        #expect(tried.map(\.problem) == ["HTTP 500", "HTTP 429"])
        #expect(TranslateStub.calls.map(\.model) == ["first", "second"])
        #expect(quota.out(at: Date()) == [DictationTranslation.backup])
    }

    @Test func aDailyLimitIsRememberedUntilGooglesResetAndTheBackupIsAskedOnce() async {
        TranslateStub.reset(["first": .init(delay: 0.01, status: 429, text: "", body: Self.dailyLimit),
                             "second": .init(delay: 0.05, status: 200, text: "Hi.")])
        let quota = DictationTranslation.Quota()
        let trouble = DictationTranslation.Trouble()
        let before = Date()
        let tried = await translate(trouble: trouble, quota: quota)
        #expect(tried.compactMap(\.text) == ["Hi."])
        #expect(TranslateStub.calls.map(\.model) == ["first", "second"])
        #expect(quota.out(at: Date()) == [DictationTranslation.model])
        let limit = tried.first?.limit
        #expect(limit?.daily == true && limit?.free == true)
        #expect(limit?.until == DictationTranslation.dailyReset(after: before) || limit?.until == DictationTranslation.dailyReset(after: Date()))
        #expect(!trouble.racing(at: Date()))

        TranslateStub.reset(["first": .init(delay: 0.01, status: 200, text: "Hello."), "second": .init(delay: 0.05, status: 200, text: "Hi.")])
        let again = await translate(trouble: trouble, quota: quota)
        #expect(again.compactMap(\.text) == ["Hi."])
        #expect(TranslateStub.calls.map(\.model) == ["second"])
    }

    @Test func whenEveryModelIsOutOfQuotaNothingIsSentAndTheReasonComesBack() async {
        TranslateStub.reset(["first": .init(delay: 0.01, status: 429, text: "", body: Self.dailyLimit),
                             "second": .init(delay: 0.01, status: 429, text: "", body: Self.dailyLimit)])
        let quota = DictationTranslation.Quota()
        let started = Date()
        let first = await outcome(quota: quota)
        #expect(TranslateStub.calls.count == 2)
        #expect(Date().timeIntervalSince(started) < 1.0)
        guard case .quota(let limit) = first else { Issue.record("expected the quota outcome, got \(first)"); return }
        #expect(limit.daily && limit.free)

        TranslateStub.reset(["first": .init(delay: 0.01, status: 200, text: "Hello."), "second": .init(delay: 0.01, status: 200, text: "Hi.")])
        let second = await outcome(quota: quota)
        #expect(second == .quota(limit))
        #expect(TranslateStub.calls.isEmpty)
    }

    @Test func aQuotaAnswerDuringTheRaceAsksTheBackupOnlyOnce() async {
        TranslateStub.reset(["first": .init(delay: 0.02, status: 429, text: "", body: Self.minuteLimit),
                             "second": .init(delay: 0.3, status: 503, text: "")])
        let trouble = DictationTranslation.Trouble()
        trouble.mark(at: Date(), for: 60)
        let quota = DictationTranslation.Quota()
        let tried = await translate(trouble: trouble, quota: quota, hedge: 0.2, retry: 0.4, last: 0.6, deadline: 3)
        #expect(tried.compactMap(\.text).isEmpty)
        #expect(TranslateStub.calls.map(\.model).sorted() == ["first", "second"])
        let limit = tried.first { $0.model == DictationTranslation.model }?.limit
        #expect(limit?.daily == false)
        if let until = limit?.until { #expect(abs(until.timeIntervalSinceNow - 20) < 2) }
    }

    @Test func theRaceEndsWhenTheFirstModelAnswersEvenIfTheBackupFailsFirst() async {
        TranslateStub.reset(["first": .init(delay: 0.3, status: 200, text: "Hello."), "second": .init(delay: 0.01, status: 503, text: "")])
        let trouble = DictationTranslation.Trouble()
        trouble.mark(at: Date(), for: 60)
        let tried = await translate(trouble: trouble)
        #expect(tried.compactMap(\.text) == ["Hello."])
        #expect(TranslateStub.calls.filter { $0.model == "first" }.count == 1)
        #expect(!trouble.racing(at: Date()))
    }

    @Test func aRaceTheBackupWinsQuicklyIsNotProlonged() async {
        TranslateStub.reset(["first": .init(delay: 0.5, status: 200, text: "Hello."), "second": .init(delay: 0.05, status: 200, text: "Hi.")])
        let trouble = DictationTranslation.Trouble()
        trouble.mark(at: Date(), for: 1)
        _ = await translate(trouble: trouble, hedge: 0.8)
        try? await Task.sleep(for: .milliseconds(1_100))
        #expect(!trouble.racing(at: Date()))
    }

    @Test func namesThatComeBackUnchangedTwiceGoInAsTheyAre() async {
        let names = "Kubernetes, Docker, Terraform"
        TranslateStub.reset(["first": .init(delay: 0.02, status: 200, text: names), "second": .init(delay: 0.02, status: 200, text: names)])
        let trouble = DictationTranslation.Trouble()
        let result = await outcome(names, from: "az", quota: DictationTranslation.Quota(), trouble: trouble)
        #expect(result == .unchanged)
        #expect(TranslateStub.calls.count == 2)
        #expect(!trouble.racing(at: Date()))
    }

    @Test func cancellingTheTranslationStopsTheTries() async {
        TranslateStub.reset(["first": .init(delay: 9, status: 200, text: "Late."), "second": .init(delay: 9, status: 200, text: "Late.")])
        let quota = DictationTranslation.Quota()
        let run = Task {
            await DictationTranslation.translateTrying("Salam.", to: "en", key: "test-key", session: TranslateStub.session(),
                                                       backupSession: TranslateStub.session(), retrySession: TranslateStub.session(),
                                                       timing: .init(hedge: 0.5, retry: 0.8, last: 1.0, deadline: 3),
                                                       trouble: DictationTranslation.Trouble(), quota: quota)
        }
        try? await Task.sleep(for: .milliseconds(100))
        run.cancel()
        _ = await run.value
        try? await Task.sleep(for: .milliseconds(1_200))
        #expect(TranslateStub.calls.map(\.model) == ["first"])
    }

    @Test func googlesQuotaAnswerSaysHowLongItLasts() {
        let now = Date(timeIntervalSince1970: 1_797_951_924)
        let daily = DictationTranslation.limit(status: 429, body: Data(Self.dailyLimit.utf8), retryAfter: nil, at: now)
        #expect(daily == .init(until: DictationTranslation.dailyReset(after: now), daily: true, free: true))
        let minute = DictationTranslation.limit(status: 429, body: Data(Self.minuteLimit.utf8), retryAfter: nil, at: now)
        #expect(minute == .init(until: now.addingTimeInterval(20)))
        let said = DictationTranslation.limit(status: 429, body: Data(#"{"error":{"message":"Please retry in 12.5s."}}"#.utf8), retryAfter: nil, at: now)
        #expect(said?.until == now.addingTimeInterval(12.5))
        #expect(DictationTranslation.limit(status: 429, body: Data(), retryAfter: "7", at: now)?.until == now.addingTimeInterval(7))
        #expect(DictationTranslation.limit(status: 429, body: Data(), retryAfter: nil, at: now)?.until == now.addingTimeInterval(DictationTranslation.quotaPause))
        #expect(DictationTranslation.limit(status: 503, body: Data(), retryAfter: "7", at: now) == nil)
        #expect(DictationTranslation.limit(status: 400, body: Data(#"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#.utf8), retryAfter: nil, at: now) != nil)
    }

    @Test func googlesDayEndsAtMidnightPacificTime() {
        #expect(DictationTranslation.dailyReset(after: Date(timeIntervalSince1970: 1_797_951_924)) == Date(timeIntervalSince1970: 1_798_012_800))
        #expect(DictationTranslation.dailyReset(after: Date(timeIntervalSince1970: 1_772_949_600)) == Date(timeIntervalSince1970: 1_772_956_800))
        #expect(DictationTranslation.dailyReset(after: Date(timeIntervalSince1970: 1_772_971_200)) == Date(timeIntervalSince1970: 1_773_039_600))
        let quota = DictationTranslation.Quota()
        let now = Date()
        quota.mark(DictationTranslation.model, .init(until: now.addingTimeInterval(100), daily: true))
        #expect(quota.unavailable(at: now) == nil)
        quota.mark(DictationTranslation.backup, .init(until: now.addingTimeInterval(50)))
        #expect(quota.unavailable(at: now) == .init(until: now.addingTimeInterval(50)))
        #expect(quota.unavailable(at: now.addingTimeInterval(60)) == nil)
        quota.clear(DictationTranslation.backup)
        #expect(quota.out(at: now) == [DictationTranslation.model])
    }

    @Test func aDailyLimitIsTriedAgainAfterHalfAnHourButStillShowsUntilTheReset() {
        let quota = DictationTranslation.Quota()
        let now = Date(timeIntervalSince1970: 1_797_951_924)
        let daily = DictationTranslation.Limit(until: DictationTranslation.dailyReset(after: now), daily: true, free: true)
        quota.mark(DictationTranslation.model, daily, at: now)
        quota.mark(DictationTranslation.backup, daily, at: now)
        #expect(quota.unavailable(at: now.addingTimeInterval(60)) == daily)
        #expect(quota.out(at: now.addingTimeInterval(DictationTranslation.dailyRetry - 1)) == Set(DictationTranslation.models))
        #expect(quota.unavailable(at: now.addingTimeInterval(DictationTranslation.dailyRetry + 1)) == nil)
        #expect(quota.out(at: now.addingTimeInterval(DictationTranslation.dailyRetry + 1)).isEmpty)
        #expect(quota.paused(at: now.addingTimeInterval(DictationTranslation.dailyRetry + 1)) == daily)
        #expect(quota.paused(at: daily.until) == nil)

        let soon = DictationTranslation.Limit(until: now.addingTimeInterval(600), daily: true)
        #expect(DictationTranslation.Quota.retry(after: soon, at: now) == soon.until)
        let minute = DictationTranslation.Limit(until: now.addingTimeInterval(20))
        #expect(DictationTranslation.Quota.retry(after: minute, at: now) == minute.until)
    }

    @Test func aClockThatWentBackDoesNotKeepWriteInPaused() throws {
        let name = "quota-\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let now = Date(timeIntervalSince1970: 1_797_951_924)
        let ahead = now.addingTimeInterval(86_400)
        let daily = DictationTranslation.Limit(until: DictationTranslation.dailyReset(after: ahead), daily: true, free: true)
        let quota = DictationTranslation.Quota(store: store, now: ahead)
        quota.mark(DictationTranslation.model, daily, at: ahead)
        quota.mark(DictationTranslation.backup, daily, at: ahead)
        #expect(quota.paused(at: ahead) == daily)

        #expect(DictationTranslation.Quota(store: store, now: now).paused(at: now) == nil)
        #expect(store.data(forKey: DictationTranslation.quotaKey) == nil)
        #expect(quota.unavailable(at: now) == nil)
        #expect(quota.out(at: now).isEmpty)
        #expect(quota.paused(at: now) == nil)

        let hours = now.addingTimeInterval(2 * 3_600)
        let later = DictationTranslation.Limit(until: hours.addingTimeInterval(4 * 3_600), daily: true, free: true)
        quota.mark(DictationTranslation.model, later, at: hours)
        quota.mark(DictationTranslation.backup, later, at: hours)
        #expect(quota.unavailable(at: now) == later)
        #expect(quota.out(at: now.addingTimeInterval(DictationTranslation.dailyRetry - 1)) == Set(DictationTranslation.models))
        #expect(quota.out(at: now.addingTimeInterval(DictationTranslation.dailyRetry + 1)).isEmpty)
        #expect(quota.paused(at: now.addingTimeInterval(DictationTranslation.dailyRetry + 1)) == later)

        quota.mark(DictationTranslation.model, .init(until: now.addingTimeInterval(86_400)), at: now)
        quota.mark(DictationTranslation.backup, .init(until: now.addingTimeInterval(DictationTranslation.Quota.furthest + 60)), at: now)
        #expect(quota.out(at: now) == [DictationTranslation.model])
    }

    @Test func aLimitAnsweredAfterAKeyWasSavedIsNotKept() async {
        TranslateStub.reset(["first": .init(delay: 0.2, status: 429, text: "", body: Self.dailyLimit),
                             "second": .init(delay: 0.2, status: 429, text: "", body: Self.dailyLimit)])
        let quota = DictationTranslation.Quota()
        let started = quota.epoch
        let run = Task { await outcome(quota: quota) }
        try? await Task.sleep(for: .milliseconds(80))
        quota.reset()
        #expect(quota.epoch == started + 1)
        #expect(await run.value == .failed)
        #expect(TranslateStub.calls.count == 2)
        #expect(quota.out(at: Date()).isEmpty && quota.paused(at: Date()) == nil)

        TranslateStub.reset(["first": .init(delay: 0.01, status: 429, text: "", body: Self.dailyLimit),
                             "second": .init(delay: 0.01, status: 429, text: "", body: Self.dailyLimit)])
        let again = await outcome(quota: quota)
        guard case .quota(let limit) = again else { Issue.record("expected the quota outcome, got \(again)"); return }
        #expect(quota.paused(at: Date()) == limit)
    }

    @Test func halfAnHourAfterADailyLimitGoogleIsAskedAgainAndAnAnswerEndsThePause() async {
        TranslateStub.reset(["first": .init(delay: 0.01, status: 200, text: "Hello."), "second": .init(delay: 0.01, status: 200, text: "Hi.")])
        let quota = DictationTranslation.Quota()
        let then = Date().addingTimeInterval(-(DictationTranslation.dailyRetry + 60))
        let daily = DictationTranslation.Limit(until: Date().addingTimeInterval(3_600), daily: true, free: true)
        quota.mark(DictationTranslation.model, daily, at: then)
        quota.mark(DictationTranslation.backup, daily, at: then)
        #expect(quota.paused(at: Date()) == daily)
        let result = await outcome(quota: quota)
        #expect(result == .translated("Hello."))
        #expect(TranslateStub.calls.map(\.model) == ["first"])
        #expect(quota.paused(at: Date()) == nil)
    }

    @Test func aSavedKeyForgetsEveryLimit() async {
        TranslateStub.reset(["first": .init(delay: 0.01, status: 200, text: "Hello."), "second": .init(delay: 0.01, status: 200, text: "Hi.")])
        let quota = DictationTranslation.Quota()
        let daily = DictationTranslation.Limit(until: Date().addingTimeInterval(3_600), daily: true, free: true)
        quota.mark(DictationTranslation.model, daily)
        quota.mark(DictationTranslation.backup, daily)
        #expect(await outcome(quota: quota) == .quota(daily))
        #expect(TranslateStub.calls.isEmpty)
        quota.reset()
        #expect(quota.paused(at: Date()) == nil && quota.out(at: Date()).isEmpty)
        #expect(await outcome(quota: quota) == .translated("Hello."))
        #expect(TranslateStub.calls.map(\.model) == ["first"])
    }

    @Test func limitsAreKeptAcrossLaunchesWithoutTheKey() throws {
        let name = "quota-\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let now = Date(timeIntervalSince1970: 1_797_951_924)
        let daily = DictationTranslation.Limit(until: DictationTranslation.dailyReset(after: now), daily: true, free: true)
        let first = DictationTranslation.Quota(store: store, now: now)
        first.mark(DictationTranslation.model, daily, at: now)
        first.mark(DictationTranslation.backup, daily, at: now)

        let again = DictationTranslation.Quota(store: store, now: now.addingTimeInterval(60))
        #expect(again.unavailable(at: now.addingTimeInterval(60)) == daily)
        #expect(again.out(at: now.addingTimeInterval(60)) == Set(DictationTranslation.models))
        #expect(again.paused(at: now.addingTimeInterval(DictationTranslation.dailyRetry + 1)) == daily)

        let saved = try #require(store.data(forKey: DictationTranslation.quotaKey))
        let text = String(decoding: saved, as: UTF8.self)
        #expect(!text.contains("test-key") && !text.contains("AIza"))
        let fields = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: [String: Any]])
        #expect(Set(fields.keys) == Set(DictationTranslation.models))
        #expect(Set(fields.values.flatMap(\.keys)) == ["limit", "retry"])

        #expect(DictationTranslation.Quota(store: store, now: daily.until).paused(at: daily.until) == nil)
        again.reset()
        #expect(store.data(forKey: DictationTranslation.quotaKey) == nil)
        #expect(DictationTranslation.Quota(store: store, now: now).paused(at: now) == nil)
    }

    @Test func whenGoogleHangsTheWaitEndsAtTheDeadline() async {
        TranslateStub.reset(["first": .init(delay: 9, status: 200, text: "Late."), "second": .init(delay: 9, status: 200, text: "Late.")])
        let started = Date()
        let tried = await translate(trouble: DictationTranslation.Trouble(), hedge: 0.2, retry: 0.4, last: 0.6, deadline: 1.0)
        let took = Date().timeIntervalSince(started)
        #expect(tried.compactMap(\.text).isEmpty)
        #expect(tried.count == 4)
        #expect(took >= 0.95 && took < 4.0)
    }
}
