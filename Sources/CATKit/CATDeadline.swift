import Foundation
import ToolContract

@MainActor
final class CATDeadline {
    private var action: (@MainActor () -> Void)?
    private(set) var seconds = 0
    var isArmed: Bool { action != nil }

    func schedule(timeout: Int, action: @escaping @MainActor () -> Void) {
        arm(seconds: min(1800, max(1, timeout)), action: action)
    }

    func schedule(for request: InferenceRequest, action: @escaping @MainActor () -> Void) {
        let extended = request.operation.isExtendedChat
        let limit = extended ? InferenceCapabilities.extendedSeconds : 1800
        let timeout = min(limit, max(1, request.timeoutSeconds)) + 15
        arm(seconds: extended ? timeout : min(limit, timeout), action: action)
    }

    private func arm(seconds: Int, action: @escaping @MainActor () -> Void) {
        self.seconds = seconds
        self.action = action
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) { [self] in fire() }
    }

    func disable() { action = nil }

    func fire() {
        let pending = action
        disable()
        pending?()
    }
}
