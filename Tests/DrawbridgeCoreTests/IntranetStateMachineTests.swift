import Testing
@testable import DrawbridgeCore

struct IntranetStateMachineTests {
    @Test func defaultsToOffIntranet() {
        #expect(IntranetStateMachine(successThreshold: 2).state == .offIntranet)
    }

    @Test func needsThresholdConsecutiveSuccessesToTurnOn() {
        var sm = IntranetStateMachine(successThreshold: 2)
        #expect(sm.record(anySucceeded: true) == nil)            // 1st success: still off
        #expect(sm.state == .offIntranet)
        #expect(sm.record(anySucceeded: true) == .onIntranet)    // 2nd: flip
        #expect(sm.state == .onIntranet)
    }

    @Test func noTransitionEmittedWhenStayingOn() {
        var sm = IntranetStateMachine(successThreshold: 1)
        #expect(sm.record(anySucceeded: true) == .onIntranet)
        #expect(sm.record(anySucceeded: true) == nil)            // already on → no transition
    }

    @Test func failureFlipsToOffImmediately() {
        var sm = IntranetStateMachine(successThreshold: 1)
        _ = sm.record(anySucceeded: true)                        // on
        #expect(sm.record(anySucceeded: false) == .offIntranet)
        #expect(sm.state == .offIntranet)
    }

    @Test func failureResetsSuccessCounter() {
        var sm = IntranetStateMachine(successThreshold: 2)
        _ = sm.record(anySucceeded: true)                        // 1 success
        _ = sm.record(anySucceeded: false)                       // reset, still off
        #expect(sm.record(anySucceeded: true) == nil)            // only 1 success again → off
        #expect(sm.state == .offIntranet)
    }

    @Test func failureWhileOffEmitsNoTransition() {
        var sm = IntranetStateMachine(successThreshold: 2)
        #expect(sm.record(anySucceeded: false) == nil)           // off → off, no transition
    }
}
