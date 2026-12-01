import Testing
@testable import MailTransport

struct ContinuationGateTests {
    @Test func secondCompletionIsIgnored() {
        let gate = ContinuationGate()
        var runs = 0
        gate.finish { runs += 1 }
        gate.finish { runs += 1 }
        #expect(runs == 1)
    }
}
