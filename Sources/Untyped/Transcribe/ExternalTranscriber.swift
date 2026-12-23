import Foundation

/// 녹음(WAV 바이트)을 전사문으로 바꾼다. 다듬지 않는다.
protocol SpeechToText: Sendable {
    func transcribe(wav: Data) async throws -> String
}

/// 외부 STT 요청을 보낼 곳.
struct SpeechServer: Equatable, Sendable {
    let baseURL: URL
    let model: String
    let apiKey: String?
}

/// OpenAI 호환 `/audio/transcriptions`로 전사한다. oMLX 같은 로컬 서버와 클라우드 서비스가 같은 형식을 쓴다.
struct ExternalTranscriber: SpeechToText {
    let server: SpeechServer

    private struct Response: Decodable { let text: String }

    func transcribe(wav: Data) async throws -> String {
        let boundary = "untyped-\(UUID().uuidString)"
        var request = URLRequest(url: server.baseURL.appendingPathComponent("audio/transcriptions"))
        request.httpMethod = "POST"
        // 제한 시간은 호출자가 녹음 길이에 맞춰 정한다. 기본값 60초를 두면 긴 녹음이나 모델 로드가 먼저 끊긴다.
        request.timeoutInterval = 3600
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let apiKey = server.apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = form(wav: wav, boundary: boundary)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RefinerError.badStatus(0) }
        guard http.statusCode == 200 else { throw RefinerError.badStatus(http.statusCode) }
        return try JSONDecoder().decode(Response.self, from: data).text
    }

    private func form(wav: Data, boundary: String) -> Data {
        var body = Data(capacity: wav.count + 1024)
        // 언어를 알려 주지 않으면 짧은 발화를 다른 언어로 잘못 짚는 모델이 있다. Apple 전사도 한국어로 고정돼 있다.
        for (name, value) in [("model", server.model), ("language", "ko"), ("response_format", "json")] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}
