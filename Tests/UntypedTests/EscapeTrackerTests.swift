import Testing
@testable import Untyped

struct EscapeTrackerTests {
    private let esc: UInt16 = 53

    @Test func escapeCancelsOnceAndNeverReachesTheApp() {
        var tracker = EscapeTracker()
        tracker.arm()
        #expect(tracker.handle(.down(isRepeat: false), keyCode: esc) == .init(consume: true, cancels: true))
        #expect(tracker.handle(.down(isRepeat: true), keyCode: esc) == .init(consume: true, cancels: false))
        #expect(tracker.handle(.up, keyCode: esc) == .init(consume: true, cancels: false))
    }

    /// 취소하면 녹음이 끝나 해제되지만, 누르고 있던 Esc의 반복 입력이 터미널로 새면 하던 작업이 멈춘다.
    @Test func aHeldEscapeStaysSwallowedAfterRecordingEnds() {
        var tracker = EscapeTracker()
        tracker.arm()
        _ = tracker.handle(.down(isRepeat: false), keyCode: esc)
        tracker.disarm()
        #expect(tracker.needsTap)
        #expect(tracker.handle(.down(isRepeat: true), keyCode: esc) == .init(consume: true, cancels: false))
        #expect(tracker.handle(.up, keyCode: esc) == .init(consume: true, cancels: false))
        #expect(!tracker.needsTap)
    }

    @Test func everythingElsePassesThrough() {
        var tracker = EscapeTracker()
        let pass = EscapeTracker.Decision(consume: false, cancels: false)
        #expect(tracker.handle(.down(isRepeat: false), keyCode: esc) == pass)
        tracker.arm()
        #expect(tracker.handle(.down(isRepeat: false), keyCode: 0) == pass)
        #expect(tracker.handle(.up, keyCode: esc) == pass)
        // 녹음 전부터 누르고 있던 Esc는 취소하려는 뜻이 아니다.
        #expect(tracker.handle(.down(isRepeat: true), keyCode: esc) == pass)
    }

    /// 화면 잠금처럼 뗌을 놓쳤으면 다음에 새로 누른 Esc는 새 입력이다. 삼키기만 하면 취소가 안 된다.
    @Test func aFreshPressAfterAMissedReleaseCountsAgain() {
        var tracker = EscapeTracker()
        tracker.arm()
        _ = tracker.handle(.down(isRepeat: false), keyCode: esc)
        #expect(tracker.handle(.down(isRepeat: false), keyCode: esc) == .init(consume: true, cancels: true))
        tracker.disarm()
        #expect(tracker.handle(.down(isRepeat: false), keyCode: esc) == .init(consume: false, cancels: false))
        #expect(!tracker.needsTap)
    }

    /// 이벤트 탭이 잠시 꺼진 사이 뗌을 놓치면 Esc를 계속 삼키게 된다.
    @Test func aReleaseMissedWhileTheTapWasOffIsReconciled() {
        var tracker = EscapeTracker()
        tracker.arm()
        _ = tracker.handle(.down(isRepeat: false), keyCode: esc)
        tracker.disarm()
        tracker.resume(keyIsDown: false)
        #expect(!tracker.needsTap)
    }
}
