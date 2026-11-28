/// Sends `wanted()` until what was last sent matches it, one request at a time, starting from `confirmed`, which
/// the other side has already. Changes made while a request is out go in the next one, as the latest only.
/// Returns what the other side has at the end, and the error that stopped it, if one did.
public func sendLatest(
    from confirmed: Bool, wanted: () -> Bool, send: (Bool) async throws -> Void,
    isolation: isolated (any _Concurrency.Actor)? = #isolation
) async -> (confirmed: Bool, error: Error?) {
    var confirmed = confirmed
    while wanted() != confirmed {
        let next = !confirmed
        do {
            try await send(next)
        } catch {
            return (confirmed, error)
        }
        confirmed = next
    }
    return (confirmed, nil)
}
