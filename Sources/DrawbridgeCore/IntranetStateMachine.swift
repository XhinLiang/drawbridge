public enum IntranetState: Equatable {
    case onIntranet
    case offIntranet
}

/// Turns a stream of probe-round results into an intranet/off-intranet state
/// with asymmetric hysteresis: drop to off instantly (fail-closed), rise to on
/// only after `successThreshold` consecutive successful rounds.
public struct IntranetStateMachine {
    public let successThreshold: Int
    public private(set) var state: IntranetState
    private var consecutiveSuccesses: Int

    public init(successThreshold: Int = 2) {
        precondition(successThreshold >= 1, "successThreshold must be >= 1")
        self.successThreshold = successThreshold
        self.state = .offIntranet
        self.consecutiveSuccesses = 0
    }

    /// Feed one probe round (`anySucceeded` = at least one endpoint reachable).
    /// Returns the new state iff it changed, else nil.
    @discardableResult
    public mutating func record(anySucceeded: Bool) -> IntranetState? {
        let previous = state
        if anySucceeded {
            consecutiveSuccesses += 1
            if state == .offIntranet, consecutiveSuccesses >= successThreshold {
                state = .onIntranet
            }
        } else {
            consecutiveSuccesses = 0
            state = .offIntranet
        }
        return state == previous ? nil : state
    }
}
