import Foundation
import Testing
@testable import Tembr

// MARK: - Writing in another language, without Google

final class TranslateStub: URLProtocol, @unchecked Sendable {
    struct Step { var delay: Double; var status: Int; var text: String }

    nonisolated(unsafe) private static var steps: [String: Step] = [:]
    nonisolated(unsafe) private static var log: [(model: String, at: Date)] = []
    private static let lock = NSLock()
    private let stopped = NSLock()
    nonisolated(unsafe) private var over = false

    static func reset(_ plan: [String: Step]) { lock.withLock { steps = plan; log = [] } }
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
            return Self.steps[model] ?? Step(delay: 0, status: 500, text: "")
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + step.delay) { [self] in
            guard !stopped.withLock({ over }) else { return }
            let body = #"{"candidates":[{"content":{"parts":[{"text":"\#(step.text)"}]}}]}"#
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: step.status, httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@Suite(.serialized) struct DictationTranslateTests {
    private func translate(hedge: Double = 0.2, trouble: DictationTranslation.Trouble) async -> [DictationTranslation.Attempt] {
        await DictationTranslation.translateTrying("Salam.", to: "en", key: "test-key", session: TranslateStub.session(),
                                                   backupSession: TranslateStub.session(), hedge: hedge, trouble: trouble)
    }

    @Test func aFastFirstModelIsEnough() async {
        TranslateStub.reset(["first": .init(delay: 0.02, status: 200, text: "Hello."), "second": .init(delay: 0, status: 200, text: "Hi.")])
        let trouble = DictationTranslation.Trouble()
        let tried = await translate(hedge: 3, trouble: trouble)
        #expect(tried.map(\.text) == ["Hello."])
        #expect(TranslateStub.calls.map(\.model) == ["first"])
        #expect(!trouble.racing(at: Date()))
    }

    @Test func aSlowFirstModelBringsInTheSecondAndTheNextTryRacesBoth() async {
        TranslateStub.reset(["first": .init(delay: 1.5, status: 200, text: "Hello."), "second": .init(delay: 0.05, status: 200, text: "Hi.")])
        let trouble = DictationTranslation.Trouble()
        let started = Date()
        let tried = await translate(trouble: trouble)
        let took = Date().timeIntervalSince(started)
        #expect(tried.compactMap(\.text) == ["Hi."])
        #expect(tried.first?.model == DictationTranslation.backup)
        #expect(took < 1.0)
        #expect(trouble.racing(at: Date()))

        TranslateStub.reset(["first": .init(delay: 0.3, status: 200, text: "Hello."), "second": .init(delay: 0.6, status: 200, text: "Hi.")])
        let again = await translate(hedge: 5, trouble: trouble)
        let calls = TranslateStub.calls
        #expect(calls.count == 2)
        if calls.count == 2 { #expect(abs(calls[1].at.timeIntervalSince(calls[0].at)) < 0.25) }
        #expect(again.compactMap(\.text) == ["Hello."])
        #expect(!trouble.racing(at: Date()))
    }

    @Test func aFailingFirstModelDoesNotWaitForTheHedge() async {
        TranslateStub.reset(["first": .init(delay: 0.02, status: 503, text: ""), "second": .init(delay: 0.02, status: 200, text: "Hi.")])
        let started = Date()
        let tried = await translate(hedge: 3, trouble: DictationTranslation.Trouble())
        #expect(Date().timeIntervalSince(started) < 1.0)
        #expect(tried.map(\.problem) == ["HTTP 503", nil])
        #expect(tried.last?.text == "Hi.")
    }

    @Test func whenBothFailNothingIsReturned() async {
        TranslateStub.reset(["first": .init(delay: 0.01, status: 500, text: ""), "second": .init(delay: 0.01, status: 429, text: "")])
        let tried = await translate(trouble: DictationTranslation.Trouble())
        #expect(tried.compactMap(\.text).isEmpty)
        #expect(Set(tried.compactMap(\.problem)) == ["HTTP 500", "HTTP 429"])
    }
}
