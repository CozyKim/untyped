import Testing
import Foundation
@testable import Untyped

private let url = URL(string: "http://127.0.0.1:8081/v1")!

@Test func timeoutWithUnreachableServerBlamesTheServer() {
    let cause = fallbackCause(
        reason: .timeout, timeout: .seconds(5), serverReachable: false,
        warmUp: .finished(in: .milliseconds(300)), baseURL: url
    )
    #expect(cause == "로컬 LLM 서버에 연결할 수 없음 (http://127.0.0.1:8081/v1) — 꺼져 있거나 주소가 잘못됨. 대기 상한 5.0초")
}

@Test func timeoutWithWarmUpRunningIsColdStartEvenIfProbeFails() {
    // 모델을 올리는 중인 서버는 연결 확인에도 답을 못 한다. 예열이 대기 중이라는 사실이
    // 서버가 살아 있다는 더 강한 증거다.
    let cause = fallbackCause(
        reason: .timeout, timeout: .seconds(5), serverReachable: false,
        warmUp: .running(for: .seconds(6)), baseURL: url
    )
    #expect(cause == "콜드 스타트 — 예열 요청이 6.0초째 응답 없음(모델 로드 중) · 연결 확인도 응답 없음. 대기 상한 5.0초")
}

@Test func timeoutWhileWarmUpStillRunningIsColdStart() {
    let cause = fallbackCause(
        reason: .timeout, timeout: .milliseconds(6_800), serverReachable: true,
        warmUp: .running(for: .milliseconds(9_300)), baseURL: url
    )
    #expect(cause == "콜드 스타트 — 예열 요청이 9.3초째 응답 없음(모델 로드 중). 대기 상한 6.8초")
}

@Test func timeoutAfterWarmUpFinishedIsNotColdStart() {
    let cause = fallbackCause(
        reason: .timeout, timeout: .seconds(5), serverReachable: true,
        warmUp: .finished(in: .milliseconds(400)), baseURL: url
    )
    #expect(cause == "예열은 0.4초에 끝났으나 다듬기 응답이 5.0초 안에 없음 — 로컬 LLM 과부하 또는 긴 입력")
}

@Test func timeoutWithoutWarmUpReportsOnlyTheLimit() {
    let cause = fallbackCause(
        reason: .timeout, timeout: .seconds(5), serverReachable: true,
        warmUp: .notStarted, baseURL: url
    )
    #expect(cause == "다듬기 응답이 5.0초 안에 없음")
}

@Test func failedReasonUsesItsDetailAndAddsAddressWhenUnreachable() {
    let reachable = fallbackCause(
        reason: .failed(detail: "HTTP 500"), timeout: .seconds(5), serverReachable: true,
        warmUp: .finished(in: .seconds(1)), baseURL: url
    )
    #expect(reachable == "HTTP 500")
    let unreachable = fallbackCause(
        reason: .failed(detail: "연결 거부 — 로컬 LLM 서버가 실행 중이 아님"), timeout: .seconds(5),
        serverReachable: false, warmUp: .finished(in: .seconds(1)), baseURL: url
    )
    #expect(unreachable == "연결 거부 — 로컬 LLM 서버가 실행 중이 아님 (http://127.0.0.1:8081/v1)")
}

@Test(arguments: [FallbackReason.noRefiner, .truncated, .emptyResult, .notTranslated])
func reasonsThatAreSelfExplanatoryHaveNoCause(reason: FallbackReason) {
    let cause = fallbackCause(
        reason: reason, timeout: .seconds(5), serverReachable: true,
        warmUp: .finished(in: .seconds(1)), baseURL: url
    )
    #expect(cause == nil)
}

@Test func timeoutAfterSkippedWarmUpSaysSo() {
    // 서버가 모델이 올라와 있다고 답해 예열을 보내지 않았다. 그래도 늦었다면 예열 생략이
    // 원인 후보(스왑에서 복귀)임을 로그가 숨기면 안 된다.
    let cause = fallbackCause(
        reason: .timeout, timeout: .seconds(5), serverReachable: true,
        warmUp: .skipped, baseURL: url
    )
    #expect(cause == "서버가 모델이 올라와 있다고 답해 예열을 생략했으나 다듬기 응답이 5.0초 안에 없음 — 로컬 LLM 과부하, 스왑에서 복귀 중 또는 긴 입력")
}

@Test func timeoutAfterSkippedWarmUpWithUnreachableServerBlamesTheServer() {
    // 예열이 대기 중이라는 증거가 없으니, 연결 확인 실패는 그대로 "연결할 수 없음"이다.
    let cause = fallbackCause(
        reason: .timeout, timeout: .seconds(5), serverReachable: false,
        warmUp: .skipped, baseURL: url
    )
    #expect(cause == "로컬 LLM 서버에 연결할 수 없음 (http://127.0.0.1:8081/v1) — 꺼져 있거나 주소가 잘못됨. 대기 상한 5.0초")
}

// MARK: - 외부 STT

@Test func transcriptionCauseNamesTheSpeechServerAndModel() {
    let server = SpeechServer(baseURL: URL(string: "http://127.0.0.1:9000/v1")!, model: "asr", apiKey: "sk-secret")
    #expect(transcriptionCause(reason: .failed(detail: "HTTP 404"), timeout: .seconds(8), server: server)
        == "HTTP 404 (http://127.0.0.1:9000/v1 · 모델 asr)")
    #expect(transcriptionCause(reason: .timeout, timeout: .seconds(8), server: server)
        == "음성 인식 응답이 8.0초 안에 없음 — 모델 로드 중 또는 서버 과부하 (http://127.0.0.1:9000/v1 · 모델 asr)")
    #expect(transcriptionCause(reason: .emptyResult, timeout: .seconds(8), server: server)
        == "서버가 빈 전사를 돌려줌 (http://127.0.0.1:9000/v1 · 모델 asr)")
}

@Test func connectionRefusalNamesTheServerThatRefused() async {
    #expect(failureDetail(of: URLError(.cannotConnectToHost)) == "연결 거부 — 로컬 LLM 서버가 실행 중이 아님")
    let result = await requestLLMText(timeout: .seconds(5), server: "음성 인식 서버") {
        throw URLError(.cannotConnectToHost)
    }
    #expect(result == .failed(.failed(detail: "연결 거부 — 음성 인식 서버가 실행 중이 아님")))
}
