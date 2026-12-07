import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func crashBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private struct LargeCrashFixture: CrashSnapshot {
  let process: UInt64 = 7
  let thread: UInt64 = 8
  let runtimeCode: UInt32 = 0x8000_0001
  let crashCause: CrashReportCause = .exception
  let faultAddress: UInt64 = 0x1000
  let retiredMemoryPage: UInt64 = 0
  let signingSource: UInt8 = 1
  let developerMode: UInt8 = 1
  let applicationIdentifierBytes: UInt16 = 128
  let developerTeamBytes: UInt16 = 128
  func applicationIdentifierByte(_ offset: UInt16) -> UInt8 { UInt8(truncatingIfNeeded: offset) }
  func developerTeamByte(_ offset: UInt16) -> UInt8 { UInt8(truncatingIfNeeded: offset &+ 1) }
  let registerBytes: UInt32 = 4096
  func registerByte(_ offset: UInt32) -> UInt8 { UInt8(truncatingIfNeeded: offset) }
  let frameCount: UInt16 = 256
  func frame(_ index: UInt16) -> UInt64 { 0x1000 + UInt64(index) * 16 }
}

/// Scale benchmark for the structured crash-report proof. Validation must do
/// exactly one bounded pass for the CRC and fixed additional section reads;
/// it may not accumulate state or become slower as validation history grows.
@Test func crashReportValidationCostDoesNotGrowWithValidationHistory() {
  let capacity: UInt64 = 6481
  var bytes = [UInt8](repeating: 0, count: Int(capacity))
  guard captureCrashReport(
    LargeCrashFixture(), capacity: capacity,
    put: { bytes[Int($0)] = $1 }, persist: {})
  else {
    Issue.record("large crash report capture")
    return
  }
  let iterations = 4_000
  let batch = 1_000
  var batchTimes: [UInt64] = []
  var validated: UInt64 = 0
  var start = crashBenchmarkNanoseconds()
  for iteration in 0..<iterations {
    if validateCrashReport(capacity, { bytes[Int($0)] })?.storedFrameCount == 256 {
      validated += 1
    }
    if (iteration + 1) % batch == 0 {
      let end = crashBenchmarkNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }
  #expect(validated == UInt64(iterations))
  guard let first = batchTimes.prefix(2).min(), let last = batchTimes.suffix(2).min(),
    let finalBatch = batchTimes.last
  else { return }
  let perValidation = Double(finalBatch) / Double(batch)
  print("crash-report validation: \(perValidation) ns per validation in the final batch")
  print("crash-report validation batch times (ns per \(batch)): \(batchTimes)")
  #expect(last <= first * 5)
}
