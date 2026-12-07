import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private func sampleRingBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class BenchmarkSampleRing {
  let storage: RingStorage
  private var producer: PerformanceSampleRingProducer

  init?(capacity: UInt64) {
    guard let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity) else {
      return nil
    }
    let storage = RingStorage(bytes: bytes)
    guard let memory = PerformanceSampleRingMemory(region: storage.buffer, capacity: capacity)
    else { return nil }
    self.storage = storage
    producer = PerformanceSampleRingProducer(memory: memory)
  }

  func publishDetailed(length: UInt64, bytes: [UInt8]) -> PerformanceSampleRingWrite {
    producer.publishRecordDetailed(cpu: 0, length: length) { bytes[Int($0)] }
  }

  func publish(length: UInt64, bytes: [UInt8]) -> PerformanceSampleRingWriteResult {
    publishDetailed(length: length, bytes: bytes).result
  }
}

private func benchmarkSample(time: UInt64) -> (bytes: [UInt8], length: UInt64)? {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  var frames: UInt64 = 0
  let length = writePerformanceSample(
    time, 44, backend: .framePointer, firstFrame: 1,
    frameStep: { _ in
      guard frames < 4 else { return nil }
      frames += 1
      return (next: frames == 4 ? 0 : 1, pc: 0x1000 + frames * 0x20)
    },
    shadowPC: { _ in nil },
    capacity: UInt64(bytes.count),
    write: {
      bytes[Int($0)] = $1
      return true
    })
  return length == 0 ? nil : (bytes, length)
}

/// Scale benchmark for §28.3 sample-ring transport. Publication validates one
/// bounded record, copies it byte-circularly and performs bounded atomic cursor
/// operations; service drain copies and validates the same bounded record.
/// Neither may scan capacity or prior history.
@Test func performanceSampleRingCostDoesNotGrowWithCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let box = try #require(BenchmarkSampleRing(capacity: capacity))
    guard var service = PerformanceSampleServiceRing(mapping: box.storage.buffer),
      let sample = benchmarkSample(time: 1)
    else {
      Issue.record("benchmark sample ring did not initialize")
      return .infinity
    }
    // Carry a long wrapped history through the ring first, always consuming
    // before capacity pressure makes the steady-state measurement about flow
    // control rather than transport cost.
    for _ in 0..<history {
      #expect(box.publish(length: sample.length, bytes: sample.bytes) == .stored)
      #expect(service.step(sink: { _, _ in true }) == .progress)
    }

    let batch = 512
    var best = UInt64.max
    for _ in 0..<4 {
      let start = sampleRingBenchmarkNanoseconds()
      for _ in 0..<batch {
        #expect(box.publish(length: sample.length, bytes: sample.bytes) == .stored)
        #expect(service.step(sink: { _, _ in true }) == .progress)
      }
      best = min(best, sampleRingBenchmarkNanoseconds() - start)
    }
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 4096, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print(
    "performance sample ring: small transport pair \(small) ns; largest after history \(large) ns")
  // The two cases execute the same bounded publish/copy/validate/release
  // operations. The allowance distinguishes a capacity or history scan from
  // noise on the shared machine.
  #expect(large <= small * 8 + 20_000)
}

/// Wake publication adds two fixed shared-word operations after the same
/// bounded record write. It must stay flat across capacity and publication
/// history rather than scan the ring or the service population.
@Test func performanceSampleWaitingPublicationCostDoesNotGrowWithScale() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let box = try #require(BenchmarkSampleRing(capacity: capacity))
    guard var service = PerformanceSampleServiceRing(mapping: box.storage.buffer),
      let sample = benchmarkSample(time: 1)
    else {
      Issue.record("benchmark sample ring did not initialize")
      return .infinity
    }
    for _ in 0..<history {
      #expect(box.publish(length: sample.length, bytes: sample.bytes) == .stored)
      #expect(service.step(sink: { _, _ in true }) == .progress)
    }

    let batch = 256
    var best = UInt64.max
    for _ in 0..<4 {
      let start = sampleRingBenchmarkNanoseconds()
      for _ in 0..<batch {
        service.announceWaiting()
        let write = box.publishDetailed(length: sample.length, bytes: sample.bytes)
        #expect(write.result == .stored && write.wakeReader)
        #expect(service.step(sink: { _, _ in true }) == .progress)
      }
      best = min(best, sampleRingBenchmarkNanoseconds() - start)
    }
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 4096, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print("performance sample waiting publication: small \(small) ns; large after history \(large) ns")
  #expect(large <= small * 8 + 20_000)
}
