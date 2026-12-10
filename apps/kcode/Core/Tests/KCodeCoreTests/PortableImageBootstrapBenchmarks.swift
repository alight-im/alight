import Foundation
import Testing
@testable import KCodeCore

@Suite("KiOS portable image bootstrap benchmarks")
struct PortableImageBootstrapBenchmarks {
  private func nanoseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000_000_000
      + Double(duration.components.attoseconds) / 1_000_000_000
  }

  private func report(_ name: String, count: Int, duration: Duration) {
    let total = nanoseconds(duration)
    let milliseconds = (total / 10_000).rounded() / 100
    let perOperation = (total / Double(max(1, count))).rounded()
    print("\(name) count=\(count) total=\(milliseconds)ms perOperation=\(perOperation)ns")
  }

  @Test func archiveSymbolScanningStaysLinearAtScale() {
    let registrationCount = 512
    let clock = ContinuousClock()
    for fillerCount in [1_000, 10_000, 100_000] {
      var lines: [String] = ["KBenchmarkModule.o:"]
      lines.reserveCapacity(fillerCount + registrationCount + 1)
      for index in 0..<registrationCount {
        lines.append("0000000000000000 T _kiosPortableImageLoadKBenchmark\(index)")
      }
      for index in 0..<fillerCount {
        lines.append("0000000000000000 T _kiosUnrelatedSymbol\(index)")
      }

      var discoveredCount = 0
      let duration = clock.measure {
        var discovered = Set<String>()
        for line in lines {
          if let symbol = KiosPortableImageBootstrap.registrationSymbol(
            inNMLine: line, appleObjectFormat: false) {
            discovered.insert(symbol)
          }
        }
        discoveredCount = discovered.count
      }
      #expect(discoveredCount == registrationCount)
      report("portable-image-scan", count: lines.count, duration: duration)
    }
  }

  @Test func dependencyOrderingScalesWithRegistrationsAndEdges() {
    let clock = ContinuousClock()
    for registrationCount in [64, 512, 4_096] {
      let symbols = (0..<registrationCount).map { "_kiosPortableImageLoadKBenchmark\($0)" }
      var packageDependencies: [String: [String]] = [:]
      for index in 1..<registrationCount {
        var dependencies = ["KBenchmark\(index - 1)"]
        if index >= 8 { dependencies.append("KBenchmark\(index - 8)") }
        packageDependencies["KBenchmark\(index)"] = dependencies
      }

      var orderedCount = 0
      let duration = clock.measure {
        orderedCount = KiosPortableImageBootstrap.dependencyOrderedRegistrationSymbols(
          symbols,
          packageDependencies: packageDependencies).count
      }

      #expect(orderedCount == registrationCount)
      report(
        "portable-image-dependency-ordering",
        count: registrationCount,
        duration: duration)
    }
  }

  @Test func bootstrapSourceGenerationStaysLinearInRegistrationCount() {
    let clock = ContinuousClock()
    for registrationCount in [64, 512, 4_096] {
      let symbols = (0..<registrationCount).map { "_kiosPortableImageLoadKBenchmark\($0)" }
      var constructorSource = ""
      var fallbackSource = ""
      let duration = clock.measure {
        constructorSource = KiosPortableImageBootstrap.constructorCSource(registrationSymbols: symbols)
        fallbackSource = KiosPortableImageBootstrap.fallbackCSource(registrationSymbols: symbols)
      }

      #expect(constructorSource.contains("kiosPortableImageEntry\(registrationCount - 1)"))
      #expect(fallbackSource.contains("void _kiosPortableImageLoadKBenchmark0(void) {}"))
      report(
        "portable-image-bootstrap-generation",
        count: registrationCount,
        duration: duration)
    }
  }
}
