import TarwinTrace
import Testing

@testable import PerfettoExport

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func drainBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for the §28.2 Perfetto export drain. Each step copies one
/// canonical 32-byte slot, validates it and emits one self-contained packet;
/// neither validation nor emission may scan prior events or become slower as
/// exported stream history grows.
@Test func kernelTraceExportDrainCostDoesNotGrowWithStreamHistory() {
  guard var producer = KernelTraceProducer(cpu: 0, capacity: 64) else {
    Issue.record("kernel trace producer")
    return
  }
  guard var drain = TraceDrain(source: .kernelCPU, capacity: 64, track: 7) else {
    Issue.record("drain")
    return
  }
  var slots = [UInt8](repeating: 0, count: 64 * Int(KernelTraceWireLayout.recordBytes))
  var head: UInt64 = 0
  var releasedTail: UInt64 = 0
  var packetBytes: UInt64 = 0
  let iterations = 80_000
  let batch = 10_000
  var batchTimes: [UInt64] = []
  var unexpected = 0
  var start = drainBenchmarkNanoseconds()
  for iteration in 0..<iterations {
    let written = producer.recordBytes(
      currentCpu: 0,
      KernelEvent.systemCall(thread: 1, number: 2, phase: .entry, status: 0)
        .record(monotonicNanos: UInt64(iteration + 1))!,
      consumed: releasedTail,
      writeByte: { slot, index, byte in
        slots[Int(slot) * Int(KernelTraceWireLayout.recordBytes) + Int(index)] = byte
      },
      releaseHead: { head = $0 })
    if written != .stored { unexpected += 1 }
    let drained = drain.stepKernel(
      head: head,
      copyByte: { slot, index in
        slots[Int(slot) * Int(KernelTraceWireLayout.recordBytes) + Int(index)]
      },
      sink: { packet in
        packetBytes &+= UInt64(packet.count)
        return true
      },
      releaseTail: { releasedTail = $0 })
    if drained != .progress { unexpected += 1 }
    if (iteration + 1) % batch == 0 {
      let end = drainBenchmarkNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(unexpected == 0)
  #expect(drain.consumed == UInt64(iterations))
  #expect(packetBytes != 0)
  #expect(batchTimes.count == iterations / batch)
  guard let first = batchTimes.prefix(2).min(), let last = batchTimes.suffix(2).min(),
    let finalBatch = batchTimes.last
  else { return }
  let perOperation = Double(finalBatch) / Double(batch)
  print("perfetto export drain: \(perOperation) ns per event in the final batch")
  print("perfetto export drain batch times (ns per \(batch)): \(batchTimes)")
  // Compare least-interrupted batches on this shared machine. Interning scans,
  // incremental-state replays or history-dependent emission would diverge far
  // beyond this noise allowance. The absolute ceiling is generous because
  // packet emission allocates in an unoptimized test build.
  #expect(last <= first * 5)
  #expect(perOperation < 100_000)
}
