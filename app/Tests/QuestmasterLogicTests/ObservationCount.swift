/// A count an observation's `onChange` can raise. The closure is `@Sendable`, so it cannot mutate a captured local; it bumps this
/// reference instead. The tests run on one thread.
final class ObservationCount: @unchecked Sendable {
    var value = 0
}
