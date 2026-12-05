import Testing

@testable import TarwinTrace

private final class SnapshotReads {
  var count = 0
}

private struct CountingFrozen: PanicSnapshots {
  let reads: SnapshotReads
  var cpuCount: UInt32 {
    reads.count += 1
    return 2
  }
  func registerByteCount(cpu: UInt32) -> UInt32 {
    reads.count += 1
    return 2
  }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    reads.count += 1
    if offset == 0 { return cpu == 0 ? 1 : 2 }
    return UInt8(truncatingIfNeeded: cpu + offset)
  }
  func frameCount(cpu: UInt32) -> UInt16 {
    reads.count += 1
    return 1
  }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 {
    reads.count += 1
    return UInt64(cpu + 77)
  }
  var logBytes: UInt64 {
    reads.count += 1
    return 1
  }
  var traceBytes: UInt64 {
    reads.count += 1
    return 1
  }
  func logByte(_ offset: UInt64) -> UInt8 {
    reads.count += 1
    return UInt8(offset)
  }
  func traceByte(_ offset: UInt64) -> UInt8 {
    reads.count += 1
    return UInt8(offset + 20)
  }
}

@Test func panicStopsEveryCpuBeforeCaptureAndResetsAfterMirroring() {
  let reads = SnapshotReads()
  var bytes = [UInt8](repeating: 0, count: 101)
  var events: [String] = []
  let result = panicKernel(
    .lockupDetected,
    stopOtherCPUs: {
      events.append("stop")
      return true
    },
    snapshots: CountingFrozen(reads: reads),
    capacity: 101,
    put: { bytes[Int($0)] = $1 },
    persist: {},
    mirrorCommitted: { size in
      events.append("mirror")
      #expect(size == 97)
      return true
    },
    reset: { events.append("reset") })

  #expect(result == .ramAndFirmware)
  #expect(events.first == "stop")
  #expect(events.last == "reset")
  #expect(events.count { $0 == "reset" } == 1)
  #expect(events.firstIndex(of: "mirror")! < events.firstIndex(of: "reset")!)
  #expect(reads.count != 0)
  #expect(panicRecordCause(101, { bytes[Int($0)] }) == .lockupDetected)
}

@Test func panicDoesNotReadUnstableSnapshotsWhenCpuStopFails() {
  let reads = SnapshotReads()
  var bytes = [UInt8](repeating: 0, count: 101)
  var resets = 0
  let result = panicKernel(
    .kernelAssertionFailed,
    stopOtherCPUs: { false },
    snapshots: CountingFrozen(reads: reads),
    capacity: 101,
    put: { bytes[Int($0)] = $1 },
    persist: {},
    mirrorCommitted: { _ in
      Issue.record("mirror without capture")
      return true
    },
    reset: { resets += 1 })

  #expect(result == .unavailable)
  #expect(resets == 1)
  #expect(reads.count == 0)
  #expect(bytes.allSatisfy { $0 == 0 })
}

@Test func panicEntryCannotLoseTheCauseWhenGivenANonpanicDiagnostic() {
  var bytes = [UInt8](repeating: 0, count: 101)
  var resets = 0
  let result = panicKernel(
    .entitlementMissing,
    stopOtherCPUs: { true },
    snapshots: CountingFrozen(reads: SnapshotReads()),
    capacity: 101,
    put: { bytes[Int($0)] = $1 },
    persist: {},
    mirrorCommitted: { _ in false },
    reset: { resets += 1 })

  #expect(result == .ramOnly)
  #expect(resets == 1)
  #expect(panicRecordCause(101, { bytes[Int($0)] }) == .unexpectedKernelFault)
}
