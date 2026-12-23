import Foundation
import Testing
@testable import Untyped

/// `URLSession.shared`가 speech.test 호스트로 보내는 요청만 가로챈다. 전역 등록이라 순서대로 돈다.
private final class StubSpeechServer: URLProtocol {
    static let host = "speech.test"
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var reply = #"{"text":"한번 확인해 봐"}"#
    nonisolated(unsafe) static var lastRequest: (request: URLRequest, body: Data)?

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest = (request, Self.body(of: request))
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private func transcriber(apiKey: String? = "sk-speech") -> ExternalTranscriber {
    ExternalTranscriber(server: SpeechServer(
        baseURL: URL(string: "http://\(StubSpeechServer.host)/v1")!, model: "org/asr-model", apiKey: apiKey
    ))
}

@Suite(.serialized)
struct ExternalTranscriberTests {
    init() {
        URLProtocol.registerClass(StubSpeechServer.self)
        StubSpeechServer.status = 200
        StubSpeechServer.reply = #"{"text":"한번 확인해 봐"}"#
        StubSpeechServer.lastRequest = nil
    }

    @Test func sendsTheRecordingAsAnOpenAITranscriptionForm() async throws {
        // UTF-8이 아닌 바이트와 줄바꿈이 섞여도 녹음이 그대로 가야 한다.
        let wav = Data([0x52, 0x49, 0xFF, 0x00, 0x0D, 0x0A, 0x2D, 0x2D])
        let text = try await transcriber().transcribe(wav: wav)
        #expect(text == "한번 확인해 봐")

        let sent = try #require(StubSpeechServer.lastRequest)
        #expect(sent.request.httpMethod == "POST")
        // 제한 시간은 requestLLMText가 정한다. URLSession의 기본 60초가 먼저 끊으면 안 된다.
        #expect(sent.request.timeoutInterval >= 3600)
        #expect(sent.request.url?.path == "/v1/audio/transcriptions")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-speech")
        let contentType = try #require(sent.request.value(forHTTPHeaderField: "Content-Type"))
        let prefix = "multipart/form-data; boundary="
        #expect(contentType.hasPrefix(prefix))
        let boundary = String(contentType.dropFirst(prefix.count))

        var expected = Data()
        for (name, value) in [("model", "org/asr-model"), ("language", "ko"), ("response_format", "json")] {
            expected += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        expected += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        expected += wav
        expected += Data("\r\n--\(boundary)--\r\n".utf8)
        #expect(sent.body == expected)
    }

    @Test func omitsAuthorizationWithoutAKey() async throws {
        _ = try await transcriber(apiKey: nil).transcribe(wav: Data([1]))
        #expect(StubSpeechServer.lastRequest?.request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func throwsTheStatusCode() async {
        StubSpeechServer.status = 404
        let result = await requestLLMText(timeout: .seconds(5)) { try await transcriber().transcribe(wav: Data([1])) }
        #expect(result == .failed(.failed(detail: "HTTP 404")))
    }

    @Test func rejectsAReplyWithoutText() async {
        StubSpeechServer.reply = #"{"error":"x"}"#
        await #expect(throws: DecodingError.self) { try await transcriber().transcribe(wav: Data([1])) }
    }
}
