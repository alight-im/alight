import Testing

@testable import TarwinTrace

private func kernelRecord(_ time: UInt64, kind: TraceKind = .contextSwitch) -> TraceRecord {
  TraceRecord(monotonicNanos: time, kind: kind, subject: 1, value: 2)
}

@Test func kernelTraceRingAdmitsOnlyItsCpuAndKernelRecordsInMonotonicOrder() {
  guard var ring = KernelTraceProducer(cpu: 1, capacity: 64) else {
    Issue.record("init")
    return
  }
  switch KernelTraceProducer(cpu: 4096, capacity: 64) {
  case .some: Issue.record("out-of-range CPU accepted")
  case .none: break
  }
  switch KernelTraceProducer(cpu: 1, capacity: 63) {
  case .some: Issue.record("invalid kernel trace capacity accepted")
  case .none: break
  }
  var stores = 0
  var heads = [UInt64]()
  func write(_ cpu: UInt64, _ record: TraceRecord, tail: UInt64 = 0) -> KernelTraceWriteResult {
    ring.record(
      currentCpu: cpu, record, consumed: tail,
      store: { _, _ in stores += 1 },
      releaseHead: { heads.append($0) })
  }
  #expect(write(0, kernelRecord(1)) == .wrongCPU)
  #expect(write(1, kernelRecord(1, kind: .userInstant)) == .userRecord)
  #expect(stores == 0 && heads.isEmpty)
  #expect(write(1, kernelRecord(10, kind: .wake)) == .stored)
  #expect(write(1, kernelRecord(10, kind: .interrupt)) == .stored)
  #expect(write(1, kernelRecord(9, kind: .syscall)) == .nonMonotonic)
  #expect(write(1, kernelRecord(11, kind: .power)) == .stored)
  #expect(stores == 3 && heads == [1, 2, 3] && ring.produced == 3 && ring.dropped == 0)
}

@Test func kernelTraceRingFullDoesNotOverwriteARecordTheServiceHasNotConsumed() {
  guard var ring = KernelTraceProducer(cpu: 0, capacity: 64) else {
    Issue.record("init")
    return
  }
  var heads: UInt64 = 0
  for index in 0..<64 {
    #expect(
      ring.record(
        currentCpu: 0, kernelRecord(UInt64(index + 1)), consumed: 0,
        store: { _, _ in }, releaseHead: { heads = $0 }) == .stored)
  }
  #expect(heads == 64 && ring.produced == 64)
  #expect(
    ring.record(
      currentCpu: 0, kernelRecord(65), consumed: 0,
      store: { _, _ in Issue.record("overwrote a full ring") },
      releaseHead: { _ in Issue.record("published a full ring") }) == .full)
  #expect(ring.produced == 64 && ring.dropped == 1)
  #expect(
    ring.record(
      currentCpu: 0, kernelRecord(65), consumed: 1,
      store: { _, _ in }, releaseHead: { heads = $0 }) == .stored)
  #expect(heads == 65)
}
