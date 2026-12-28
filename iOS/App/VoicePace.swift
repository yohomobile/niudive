import Foundation

/// How long the phone took to move after its owner stopped talking. The same
/// measure with and without call memory, so the two can be compared.
struct VoicePace {
    private(set) var samples = [Double]()
    /// Of that, what passed between the command's arrival and the finished gesture.
    private(set) var own = [Double]()
    private var counted = 0.0
    /// Much later, it was no longer the answer to that sentence.
    static let limit = 15.0

    mutating func moved(at now: Double, spokeAt: Double, toldAt: Double = 0) {
        guard spokeAt > counted, now > spokeAt, now - spokeAt < Self.limit else { return }
        counted = now
        samples.append(now - spokeAt)
        if toldAt > spokeAt, toldAt <= now { own.append(now - toldAt) }
    }
    var summary: String? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let whole = String(format: "%.2f s median of %d, %.2f to %.2f", sorted[sorted.count / 2], sorted.count, sorted[0], sorted[sorted.count - 1])
        guard !own.isEmpty else { return whole }
        return whole + String(format: ", of which this iPhone %.2f s in %d", own.sorted()[own.count / 2], own.count)
    }
}
