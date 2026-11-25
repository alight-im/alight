import Foundation

/// Paired timing of the reference and KCompression on one cell.
///
/// Each sample runs the operation enough times in a row to last at least a
/// millisecond. Samples alternate between the two implementations, so drift
/// affects both alike, and continue until each side has at least `minimumSamples`
/// and `budget` seconds, or `maximumSamples`. Slow cells (a single run over a
/// second) take three samples each.
struct BenchmarkMeasurement {
    var budget = 0.3
    var minimumSamples = 5
    var maximumSamples = 31

    struct Timing {
        /// Median seconds per operation.
        let platform: Double
        let ours: Double
    }

    private static let clock = ContinuousClock()

    private static func seconds(_ repeats: Int, _ operation: () -> Int) -> (Double, Int) {
        var checksum = 0
        let start = clock.now
        for _ in 0..<repeats { checksum &+= operation() }
        let elapsed = (clock.now - start).components
        return ((Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) / Double(repeats), checksum)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    func measure(platform: () -> Int, ours: () -> Int) -> Timing {
        var sink = 0
        let (platformOnce, platformCheck) = Self.seconds(1, platform)
        let (oursOnce, oursCheck) = Self.seconds(1, ours)
        sink &+= platformCheck &+ oursCheck
        let repeatsPlatform = max(1, Int(0.001 / max(platformOnce, 1e-9)))
        let repeatsOurs = max(1, Int(0.001 / max(oursOnce, 1e-9)))
        let slow = max(platformOnce, oursOnce) > 1
        let wanted = slow ? 3 : minimumSamples
        var platformSamples = [Double]()
        var ourSamples = [Double]()
        var platformTotal = 0.0
        var ourTotal = 0.0
        // A large budget (for profiling) is honored past the usual sample cap.
        let sampleCap = budget > 1 ? Int.max : maximumSamples
        while platformSamples.count < sampleCap {
            let (platformTime, a) = Self.seconds(repeatsPlatform, platform)
            let (ourTime, b) = Self.seconds(repeatsOurs, ours)
            sink &+= a &+ b
            platformSamples.append(platformTime)
            ourSamples.append(ourTime)
            platformTotal += platformTime * Double(repeatsPlatform)
            ourTotal += ourTime * Double(repeatsOurs)
            if platformSamples.count >= wanted && (slow || (platformTotal >= budget && ourTotal >= budget)) { break }
        }
        if sink == Int.min { print("") }
        return Timing(platform: Self.median(platformSamples), ours: Self.median(ourSamples))
    }
}
