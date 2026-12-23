import AppKit

/// 키보드 이벤트를 앞 앱보다 먼저 받는 이벤트 탭. handler가 true를 돌려주면 앞 앱에 전달하지 않는다.
/// 해제되면 탭도 사라진다. 손쉬운 사용 권한이 없으면 만들 수 없다.
final class KeyEventTap {
    /// The callback context is kept alive exactly as long as its port;
    /// invalidation precedes context destruction.
    private final class Context {
        let handler: @MainActor (CGEventType, CGEvent) -> Bool
        init(handler: @escaping @MainActor (CGEventType, CGEvent) -> Bool) { self.handler = handler }
    }

    private let tap: CFMachPort
    private let source: CFRunLoopSource
    private let context: Context

    @MainActor
    init?(events: [CGEventType], handler: @escaping @MainActor (CGEventType, CGEvent) -> Bool) {
        let context = Context(handler: handler)
        let mask = events.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                // This port is attached exclusively to CFRunLoopGetMain().
                let consume = MainActor.assumeIsolated {
                    Unmanaged<Context>.fromOpaque(userInfo).takeUnretainedValue().handler(type, event)
                }
                return consume ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(context).toOpaque()
        ) else { return nil }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return nil
        }
        self.tap = tap
        self.source = source
        self.context = context
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        enable()
    }

    /// 시스템이 응답이 늦은 탭을 끄면 다시 켠다.
    func enable() { CGEvent.tapEnable(tap: tap, enable: true) }

    deinit {
        CFMachPortInvalidate(tap)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
    }
}
