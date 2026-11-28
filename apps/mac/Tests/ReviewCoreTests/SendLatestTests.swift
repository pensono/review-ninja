import Testing

@testable import ReviewCore

private struct Refused: Error {}

@Suite struct SendLatestTests {
    @Test func sendsNothingWhenToggledBackBeforeSending() async {
        var sent: [Bool] = []
        let result = await sendLatest(from: false, wanted: { false }, send: { sent.append($0) })
        #expect(sent.isEmpty)
        #expect(result.confirmed == false)
        #expect(result.error == nil)
    }

    @Test func sendsOnlyTheLatestOfTogglesMadeWhileARequestIsOut() async {
        // Viewed, then three more presses while the first request is out: the file should end up not viewed.
        var wanted = true
        var sent: [Bool] = []
        let result = await sendLatest(from: false, wanted: { wanted }) { value in
            sent.append(value)
            if sent.count == 1 {
                wanted = false
                wanted = true
                wanted = false
            }
        }
        #expect(sent == [true, false])
        #expect(result.confirmed == false)
    }

    @Test func stopsAtTheLastConfirmedStateWhenARequestFails() async {
        var wanted = true
        var sent = 0
        let result = await sendLatest(from: false, wanted: { wanted }) { _ in
            sent += 1
            if sent == 1 {
                wanted = false
            } else {
                throw Refused()
            }
        }
        #expect(sent == 2)
        #expect(result.confirmed == true)
        #expect(result.error is Refused)
    }
}
