/// A count an observation's `onChange` can raise. The closure is `@Sendable`, so it cannot mutate a captured local; it bumps this
/// reference instead. Only the test that makes one uses it, on the thread that test runs on.
final class ObservationCount: @unchecked Sendable {
    var value = 0
}
