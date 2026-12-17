import Foundation
import SwiftData
import Synchronization
import Testing
import UIKit
@testable import MyPapers

/** A stand-in server: queued responses, and the requests it got. */
final class FakeServer: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var body = ""
        var delay: Double = 0
    }

    struct Got: Sendable {
        var method: String
        var path: String
        var auth: String?
        var headers: [String: String] = [:]
        var body: String
    }

    static let state = Mutex<(replies: [Reply], got: [Got])>(([], []))

    static func reset() { state.withLock { $0 = ([], []) } }
    static func enqueue(_ r: Reply) { state.withLock { $0.replies.append(r) } }
    static var got: [Got] { state.withLock { $0.got } }

    private let stopped = Mutex(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            stream.close()
        }
        let got = Got(method: request.httpMethod ?? "GET", path: request.url?.path ?? "", auth: request.value(forHTTPHeaderField: "Authorization"),
                      headers: request.allHTTPHeaderFields ?? [:], body: String(decoding: body, as: UTF8.self))
        let reply = FakeServer.state.withLock { s -> Reply in
            s.got.append(got)
            return s.replies.isEmpty ? Reply(status: 500, body: #"{"error":{"message":"nothing queued"}}"#) : s.replies.removeFirst()
        }
        let url = request.url!
        DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay) { [self] in
            guard !stopped.withLock({ $0 }) else { return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() { stopped.withLock { $0 = true } }

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeServer.self]
        return URLSession(configuration: c)
    }
}

/** The AI through an OpenAI-compatible proxy (LiteLLM…), the stand-in server here. */
@Suite(.serialized)
struct AIProxyTests {
    let config = AIConfig(apiKey: "proxy-key", model: "claude-sonnet", baseUrl: "https://proxy.test/v1/")
    let client = OpenAIClient(session: FakeServer.session(), pollInterval: .milliseconds(50))
    let answer = #"{"id":"r1","status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"{\"text\":\"hello\"}"}]}]}"#

    init() { FakeServer.reset() }

    @Test func requestsGoToTheProxyWithItsKey() async throws {
        FakeServer.enqueue(.init(body: answer))
        #expect(try await client.complete(config, prompt: "p", parts: [], schemaName: "t", schema: Prompts.transcribeSchema) == #"{"text":"hello"}"#)
        let r = FakeServer.got[0]
        #expect(r.path == "/v1/responses")
        #expect(r.auth == "Bearer proxy-key")
        #expect(r.body.contains(#""model":"claude-sonnet""#))
        #expect(config.provider == "proxy.test")
    }

    /** Test is a tiny real request to /responses (LiteLLM keeps /models/{id} for its admins). */
    @Test func checkAsksTheModel() async throws {
        FakeServer.enqueue(.init(body: answer))
        try await client.check(config)
        #expect(FakeServer.got[0].path == "/v1/responses")
        FakeServer.enqueue(.init(status: 401, body: #"{"error":{"message":"Authentication Error, Invalid proxy server token passed."}}"#))
        await #expect {
            try await client.check(config)
        } throws: { ($0 as? AIError)?.localizedDescription.contains("Invalid proxy server token") == true }
    }

    /** No background mode at the proxy: asked again as one ordinary request. */
    @Test func longAnswerWithoutBackgroundMode() async throws {
        FakeServer.enqueue(.init(status: 400, body: #"{"error":{"message":"Unsupported parameter: background"}}"#))
        FakeServer.enqueue(.init(body: answer))
        #expect(try await client.completeLong(config, prompt: "p", parts: [], schemaName: "t", schema: Prompts.transcribeSchema, effort: "medium") == #"{"text":"hello"}"#)
        #expect(FakeServer.got[0].body.contains(#""background":true"#))
        #expect(!FakeServer.got[1].body.contains("background"))
    }

    /** A proxy that answers a background request at once. */
    @Test func longAnswerGivenAtOnce() async throws {
        FakeServer.enqueue(.init(body: answer))
        #expect(try await client.completeLong(config, prompt: "p", parts: [], schemaName: "t", schema: Prompts.transcribeSchema, effort: "medium") == #"{"text":"hello"}"#)
    }

    /** A model that doesn't reason turns down the effort: asked again without it, and from then on. */
    @Test func modelWithoutReasoning() async throws {
        FakeServer.enqueue(.init(status: 400, body: #"{"error":{"message":"litellm.BadRequestError: Unsupported parameter: 'reasoning.effort' is not supported with this model."}}"#))
        FakeServer.enqueue(.init(body: answer))
        FakeServer.enqueue(.init(body: answer))
        _ = try await client.complete(config, prompt: "p", parts: [], schemaName: "t", schema: Prompts.transcribeSchema)
        _ = try await client.complete(config, prompt: "p", parts: [], schemaName: "t", schema: Prompts.transcribeSchema)
        let got = FakeServer.got
        #expect(got[0].body.contains(#""reasoning""#))
        #expect(!got[1].body.contains("reasoning"))
        #expect(!got[2].body.contains("reasoning"))
    }

    /** Stopped while the AI works in the background: it's told to stop too. */
    @Test func stoppingCancelsTheBackgroundResponse() async throws {
        FakeServer.enqueue(.init(body: #"{"id":"r9","status":"in_progress"}"#))
        for _ in 0..<200 { FakeServer.enqueue(.init(body: #"{"id":"r9","status":"in_progress"}"#)) }
        let client = self.client, config = self.config
        let job = Task { try await client.completeLong(config, prompt: "p", parts: [], schemaName: "t", schema: Prompts.transcribeSchema, effort: "medium") }
        // Once it has looked at how it's going, its id is known.
        while FakeServer.got.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        job.cancel()
        _ = await job.result
        #expect(FakeServer.got.contains { $0.method == "POST" && $0.path == "/v1/responses/r9/cancel" })
    }

    /** Stopped while waiting for an ordinary answer: the request is dropped, not waited out. */
    @Test func stoppingDropsTheRequest() async throws {
        FakeServer.enqueue(.init(body: answer, delay: 30))
        let client = self.client, config = self.config
        let job = Task { try await client.complete(config, prompt: "p", parts: [], schemaName: "t", schema: Prompts.transcribeSchema) }
        while FakeServer.got.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let started = ContinuousClock.now
        job.cancel()
        _ = await job.result
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    /** A photo added to an open list, through the job: the list goes in the prompt, the duplicate comes back as its number. */
    @Test @MainActor func photoAddedToAShoppingList() async throws {
        let container = try ModelContainer(for: Paper.self, ShoppingList.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let lists = ShoppingStore(context: ModelContext(container))
        let settings = AISettings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
        settings.save(config)
        defer { settings.save(AIConfig(apiKey: "", model: "")) }
        let jobs = AIJobs(service: AIService(store: PaperStore(context: lists.context), settings: settings, client: client), conversations: Conversations())
        let l = ShoppingList()
        l.items = [ShopItem(name: "ביצים", area: .dairy)]
        l.state = .ready
        lists.context.insert(l)
        lists.save()
        let photo = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400)).jpegData(withCompressionQuality: 0.8) { _ in }.write(to: photo)
        let p = try lists.add(photo: photo, appendTo: l.id).id
        let text = #"{"title":null,"date":null,"items":[{"name":"Eggs","quantity":"12","area":"dairy","question":null,"choices":[],"sameAs":1},{"name":"Bread","quantity":"","area":"bakery","question":null,"choices":[],"sameAs":null}]}"#
        let reply: [String: Any] = ["id": "r1", "status": "completed", "output": [["type": "message", "content": [["type": "output_text", "text": text]]]]]
        FakeServer.enqueue(.init(body: String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)))

        jobs.readShopping(p, in: lists)
        while jobs.isRunning(AIJobs.shoppingKey(p)) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(lists.rows().map(\.id) == [l.id])
        #expect(l.items.map(\.name) == ["ביצים", "Bread"] && l.items[0].quantity == "12")
        let body = try #require(FakeServer.got.first?.body)
        #expect(body.contains("1. ביצים") && body.contains("input_image") && body.contains("with the grid") && body.contains("sameAs"))
    }

    /** Items typed by hand: under Other, then all sorted in one request; one put in an area by hand meanwhile stays there. */
    @Test @MainActor func typedItemsAreSorted() async throws {
        let container = try ModelContainer(for: Paper.self, ShoppingList.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let lists = ShoppingStore(context: ModelContext(container))
        let settings = AISettings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
        settings.save(config)
        defer { settings.save(AIConfig(apiKey: "", model: "")) }
        let jobs = AIJobs(service: AIService(store: PaperStore(context: lists.context), settings: settings, client: client), conversations: Conversations())
        let l = ShoppingList()
        l.items = [ShopItem(name: "Milk", area: .dairy, done: true)]
        l.state = .ready
        lists.context.insert(l)
        lists.save()
        // Already there, ticked: to buy again instead of twice.
        #expect(lists.addItem(l.id, "milk", skipDuplicates: true) == nil)
        #expect(l.items.count == 1 && !l.items[0].done)
        let ids = ["Bread", "2 במבה", "Soap", "3 Milk"].compactMap { lists.addItem(l.id, $0, skipDuplicates: true) }
        #expect(ids.count == 4 && l.items.suffix(4).allSatisfy { $0.area == .other })

        let reply: [String: Any] = ["id": "r1", "status": "completed", "output": [["type": "message", "content": [["type": "output_text", "text": #"{"items":[{"name":"Bread","quantity":"","area":"bakery"},{"name":"במבה","quantity":"2","area":"snacks"},{"name":"Soap","quantity":"","area":"cleaning"},{"name":"Milk","quantity":"3","area":"dairy"}]}"#]]]]]
        FakeServer.enqueue(.init(body: String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self), delay: 0.3))
        let job = jobs.sortShopping(l.id, items: ids, in: lists)
        lists.change(l.id, ids[2]) { $0.area = .toiletries }
        #expect(await job?.value == true)
        // The amount goes apart from the name; what is then on the list already joins it.
        #expect(l.items.map(\.area) == [.dairy, .bakery, .snacks, .toiletries])
        #expect(l.items.map(\.name) == ["Milk", "Bread", "במבה", "Soap"] && l.items.map(\.quantity) == ["3", "", "2", ""])
        #expect(FakeServer.got.count == 1)
        // The AI can't be asked: they stay under Other.
        FakeServer.enqueue(.init(status: 401, body: "{}"))
        let late = try #require(lists.addItem(l.id, "Tea", skipDuplicates: true))
        #expect(await jobs.sortShopping(l.id, items: [late], in: lists)?.value == false)
        #expect(l.items.last?.area == .other)
    }

    // MARK: Claude directly

    private let claude = AIConfig(apiKey: "ant-key", model: "claude-opus-5-5", baseUrl: "https://proxy.test/v1", claude: true)

    /** An answer as Claude streams it, the text in [pieces]. */
    private func stream(_ pieces: [String], stop: String = "end_turn") -> String {
        var events: [[String: Any]] = [["type": "message_start", "message": ["id": "m1"]],
                                       ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "hm"]], ["type": "ping"]]
        events += pieces.map { ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": $0]] }
        events += [["type": "message_delta", "delta": ["stop_reason": stop]], ["type": "message_stop"]]
        return events.map { "event: \($0["type"]!)\ndata: \(String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self))\n\n" }.joined()
    }

    @Test func claudeGetsItsOwnRequest() async throws {
        FakeServer.enqueue(.init(body: stream([#"{"text":"#, #""שלום"}"#])))
        let parts: [AIPart] = [["type": "input_text", "text": "Page 1:"], ["type": "input_image", "detail": "high", "image_url": "data:image/jpeg;base64,QUJD"],
                               ["type": "input_file", "filename": "a.pdf", "file_data": "data:application/pdf;base64,REVG"]]
        #expect(try await client.completeLong(claude, prompt: "the request", parts: parts, schemaName: "t", schema: Prompts.transcribeSchema, effort: "medium") == #"{"text":"שלום"}"#)
        let r = FakeServer.got[0]
        #expect(FakeServer.got.count == 1 && r.path == "/v1/messages" && r.auth == nil)
        #expect(r.headers["x-api-key"] == "ant-key" && r.headers["anthropic-version"] == "2026-10-21")
        let body = try OpenAIClient.object(Data(r.body.utf8))
        #expect(body["model"] as? String == "claude-opus-5-5" && body["stream"] as? Bool == true)
        let output = try #require(body["output_config"] as? [String: Any])
        #expect(output["effort"] as? String == "medium" && (output["format"] as? [String: Any])?["type"] as? String == "json_schema")
        let content = try #require((body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["text", "image", "document", "text"])
        #expect(content[3]["text"] as? String == "the request")
        #expect(content[1]["source"] as? [String: String] == ["type": "base64", "media_type": "image/jpeg", "data": "QUJD"])
        #expect(content[2]["source"] as? [String: String] == ["type": "base64", "media_type": "application/pdf", "data": "REVG"])
    }

    @Test func claudeErrors() async throws {
        func failure() async -> AIError? {
            do { _ = try await client.complete(claude, prompt: "p", parts: [], schemaName: "t", schema: Prompts.transcribeSchema); return nil } catch { return error as? AIError }
        }
        FakeServer.enqueue(.init(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#))
        var e = await failure()
        #expect(e?.localizedDescription == "Claude refused the key: invalid x-api-key" && e?.retryable == false)
        FakeServer.enqueue(.init(status: 529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#))
        e = await failure()
        #expect(e?.retryable == true)
        // Cut short, declined, or broken off midway: never taken for a whole answer.
        FakeServer.enqueue(.init(body: stream([#"{"text":"#], stop: "max_tokens")))
        e = await failure()
        #expect(e != nil && e?.retryable == false)
        FakeServer.enqueue(.init(body: stream([], stop: "refusal")))
        e = await failure()
        #expect(e?.localizedDescription.contains("declined") == true)
        FakeServer.enqueue(.init(body: "data: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}\n\n"))
        e = await failure()
        #expect(e?.retryable == true)
        FakeServer.enqueue(.init(body: "data: {\"type\":\"message_start\",\"message\":{}}\n\n"))
        e = await failure()
        #expect(e?.retryable == true)
    }

    /** An older Claude model without effort: asked again without it. */
    @Test func claudeModelWithoutEffort() async throws {
        FakeServer.enqueue(.init(status: 400, body: #"{"error":{"message":"This model does not support the effort parameter."}}"#))
        FakeServer.enqueue(.init(body: stream([#"{"text":"a"}"#])))
        var old = claude
        old.model = "claude-haiku-4-5"
        #expect(try await client.complete(old, prompt: "p", parts: [], schemaName: "t", schema: Prompts.transcribeSchema) == #"{"text":"a"}"#)
        #expect(FakeServer.got[0].body.contains("effort") && !FakeServer.got[1].body.contains("effort"))
        #expect(!FakeServer.got[1].body.contains("fallbacks"))
    }

    /** Claude turns down a schema with over 16 nullable fields, or number and length limits. */
    @Test func schemasFitClaude() {
        for schema in [Prompts.schema, Prompts.askSchema, Prompts.transcribeSchema, AskAll.pickSchema, AskAll.answerSchema, ShoppingPrompts.readSchema, ShoppingPrompts.sortSchema, OpenAIClient.checkSchema] {
            #expect((try? JSONSerialization.jsonObject(with: Data(schema.utf8))) != nil)
            #expect(schema.components(separatedBy: #""type":["#).count - 1 <= 16)
            for word in ["minimum", "maximum", "maxItems", "minLength", "maxLength", "oneOf"] { #expect(!schema.contains("\"\(word)\"")) }
        }
    }

    /** Each service keeps its own key and model; the one saved last is used. */
    @Test @MainActor func claudeAndOpenAIKeepTheirOwnKeys() {
        let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        let settings = AISettings(defaults: defaults)
        defer { for c in [true, false] { settings.save(AIConfig(apiKey: "", model: "", claude: c)) } }
        settings.save(config)
        #expect(settings.stored(claude: true).model == "claude-opus-5-5" && !settings.stored(claude: true).isSet)
        settings.save(AIConfig(apiKey: "ant-key", model: "", claude: true))
        #expect(settings.config.claude && settings.config.model == "claude-opus-5-5" && settings.config.endpoint == "https://api.anthropic.com/v1")
        #expect(AISettings(defaults: defaults).config == settings.config)
        #expect(settings.stored(claude: false) == config)
    }
}
