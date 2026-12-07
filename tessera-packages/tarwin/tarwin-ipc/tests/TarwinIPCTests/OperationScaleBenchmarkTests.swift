import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// §34.2 makes IPC cost a conformance gate and the workspace rules require
/// every operation to stay constant as history grows. These benchmarks prove
/// the channel write/read and port reserve/finish/take state machines do not
/// degrade as operations accrue: the circular queue and the fixed slab reuse
/// storage, so the last batch of iterations must cost what the first did.
final class OperationScaleBenchmarkTests: XCTestCase {

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private static func checkScale(
    _ batchTimes: [UInt64], batch: Int, iterations: Int, _ name: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(batchTimes.count, iterations / batch, file: file, line: line)
    guard let (first, last) = steadyEnds(batchTimes) else { return }
    let perOp = Double(last) / Double(batch)
    print("\(name): \(perOp) ns per operation")
    print("\(name) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(name) cost grew from \(first) to \(last) ns per batch over \(iterations) iterations",
      file: file, line: line)
    XCTAssertLessThan(
      perOp, 200_000,
      "\(name) cost \(perOp) ns exceeds the constant-time bound for the state machine",
      file: file, line: line)
  }

  /// One operation is a 64-byte channel message written and read back. The
  /// circular byte buffer and per-slot grant storage must wrap without any
  /// cost growth; a scan over consumed messages or bytes would diverge.
  func testChannelWriteReadCostDoesNotGrowAtScale() {
    let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 8)
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 8)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 8 * 64)
    let sendCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    let receiveCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    lengths.initialize(repeating: ChannelSize())
    defer {
      lengths.deinitialize()
      lengths.deallocate()
      payload.deallocate()
      grants.deallocate()
      sendCells.deinitialize()
      sendCells.deallocate()
      receiveCells.deinitialize()
      receiveCells.deallocate()
    }
    var src = HandleTable(storage: sendCells, salt: 41)!
    var dst = HandleTable(storage: receiveCells, salt: 42)!
    defer {
      src.drain { _ in XCTFail() }
      dst.drain { _ in XCTFail() }
    }
    var queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants)!
    defer { queue.closeReceiver { _ in XCTFail() } }

    let iterations = 4000
    let batch = 200
    var batchTimes: [UInt64] = []
    var failures = 0
    let message = [UInt8](repeating: 0x33, count: 64)
    var output = [UInt8](repeating: 0, count: 64)
    message.withUnsafeBytes { messageBytes in
      output.withUnsafeMutableBytes { outputBytes in
        var size = ChannelSize()
        var start = Self.nanoseconds()
        for iteration in 0..<iterations {
          if queue.write(
            messageBytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0),
            from: &src, invalidate: { _ in failures &+= 1 }, retire: { _ in failures &+= 1 })
            != .ok
          { failures &+= 1 }
          if queue.read(
            into: outputBytes, names: UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0),
            to: &dst, size: &size) != .ok
          { failures &+= 1 }
          if size.bytes != 64 { failures &+= 1 }
          if (iteration + 1) % batch == 0 {
            let end = Self.nanoseconds()
            batchTimes.append(end - start)
            start = end
          }
        }
      }
    }
    XCTAssertEqual(failures, 0)
    Self.checkScale(batchTimes, batch: batch, iterations: iterations, "channel write+read")
  }

  /// One operation is a one-shot completion reserved, finished and taken.
  /// The slot must recycle through the free list in constant time regardless
  /// of how many operations the port has already completed.
  func testPortCompletionCostDoesNotGrowAtScale() {
    var slab = [PortSlot](repeating: PortSlot(), count: 64)
    let iterations = 4000
    let batch = 200
    var batchTimes: [UInt64] = []
    var failures = 0
    slab.withUnsafeMutableBufferPointer { storage in
      var port = CompletionPort(storage: storage)!
      var start = Self.nanoseconds()
      for iteration in 0..<iterations {
        guard let op = port.reserve(object: 9, key: 1, kind: 2) else {
          failures &+= 1
          continue
        }
        var packet = PortPacket()
        packet.result0 = UInt64(iteration)
        if port.finish(op, at: UInt64(iteration), result: { packet }) != 1 { failures &+= 1 }
        guard let taken = port.take() else {
          failures &+= 1
          continue
        }
        if taken.result0 != UInt64(iteration) { failures &+= 1 }
        if (iteration + 1) % batch == 0 {
          let end = Self.nanoseconds()
          batchTimes.append(end - start)
          start = end
        }
      }
      port.close()
    }
    XCTAssertEqual(failures, 0)
    Self.checkScale(batchTimes, batch: batch, iterations: iterations, "port reserve+finish+take")
  }

  /// One operation cancels and completes one target while increasingly many
  /// unrelated operations remain pending in the same port. Cancellation must
  /// use the live key chain, not scan the slot slab; the target slot is
  /// recycled every iteration so the later stages also prove chain
  /// unlink/relink stability. Each stage uses its best batch to reject host
  /// scheduling noise rather than hide a complexity regression.
  func testPortCancellationCostDoesNotGrowWithUnrelatedOperations() {
    var slab = [PortSlot](repeating: PortSlot(), count: 4096)
    let stages = 6
    let decoysPerStage = 512
    let rounds = 3
    let iterations = 150
    var stageTimes: [UInt64] = []
    var failures = 0
    slab.withUnsafeMutableBufferPointer { storage in
      var port = CompletionPort(storage: storage)!
      let decoyOwner = OperationHandle(process: 9, name: 99)!
      let targetOwner = OperationHandle(process: 9, name: 100)!
      var nextDecoy = 0
      func runBatch(_ iterationBase: Int) -> UInt64 {
        let start = Self.nanoseconds()
        for iteration in 0..<iterations {
          guard let op = port.reserve(object: 5000, key: 42, kind: 2, owner: targetOwner) else {
            failures &+= 1
            continue
          }
          var scheduled = 0
          let cancelCount = port.cancel(key: 42) { cancelOp in
            if cancelOp == op { scheduled &+= 1 }
          }
          if cancelCount != 1 || scheduled != 1 { failures &+= 1 }
          if port.finish(op, at: UInt64(iterationBase + iteration), result: { PortPacket() }) != 1 {
            failures &+= 1
          }
          guard let packet = port.take(), packet.error == 26 else {
            failures &+= 1
            continue
          }
        }
        return Self.nanoseconds() - start
      }
      for stage in 0..<stages {
        for _ in 0..<decoysPerStage {
          nextDecoy += 1
          guard port.reserve(
            object: UInt64(nextDecoy), key: UInt64(1000 + nextDecoy), kind: 2,
            owner: decoyOwner
          ) != nil else {
            failures &+= 1
            break
          }
        }
        var best = UInt64.max
        for round in 0..<rounds {
          best = min(best, runBatch((stage * rounds + round) * iterations))
        }
        stageTimes.append(best)
      }
      port.close()
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(stageTimes.count, stages)
    guard let first = stageTimes.first, let last = stageTimes.last else { return }
    let perOperation = Double(last) / Double(iterations)
    print("port cancel+finish+take: \(perOperation) ns per operation")
    print("port cancellation stage times (best ns per \(iterations)): \(stageTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "cancellation cost grew from \(first) to \(last) ns as unrelated operations occupied the port")
    XCTAssertLessThan(
      perOperation, 200_000,
      "cancellation cost \(perOperation) ns exceeds the constant-time bound for the state machine")
  }


  /// Closing a port must disarm the signal operations a backend still owns,
  /// not scan spare capacity or unrelated asynchronous work. Each round
  /// builds its port, completes its history and leaves non-signal operations
  /// pending before the clock starts, so the measured operation is only the
  /// close. A scan would grow with slab capacity or pending decoys; the
  /// signal close chain keeps the two populations level.
  func testPortCloseCostDoesNotScanUnusedCapacity() {
    func closeOnce(capacity: Int, completed: Int, liveNonSignals: Int) -> UInt64 {
      var slab = [PortSlot](repeating: PortSlot(), count: capacity)
      var elapsed: UInt64 = 0
      slab.withUnsafeMutableBufferPointer { storage in
        var port = CompletionPort(storage: storage)!
        for iteration in 0..<completed {
          guard let operation = port.reserve(object: 9, key: 1, kind: 2) else {
            XCTFail("port capacity exhausted before the measured close")
            return
          }
          _ = port.finish(operation, at: UInt64(iteration)) { PortPacket() }
          _ = port.take()
        }
        for index in 0..<liveNonSignals {
          guard port.reserve(object: 10_000, key: UInt64(2_000 + index), kind: 2) != nil else {
            XCTFail("port capacity exhausted before the measured close")
            return
          }
        }
        let start = Self.nanoseconds()
        port.close()
        elapsed = Self.nanoseconds() - start
      }
      return elapsed
    }

    let rounds = 12
    var small: [UInt64] = []
    var large: [UInt64] = []
    for _ in 0..<rounds {
      small.append(closeOnce(capacity: 256, completed: 64, liveNonSignals: 64))
      large.append(closeOnce(capacity: 4096, completed: 64, liveNonSignals: 2_048))
    }
    guard let smallBest = small.min(), let largeBest = large.min() else { return }
    print("port close at capacity 256/4096: \(smallBest)/\(largeBest) ns")
    print("port close samples: \(small) versus \(large)")
    XCTAssertLessThanOrEqual(
      largeBest, smallBest * 5 + 1_000,
      "closing a port scanned capacity or unrelated live work: \(smallBest) ns at 256 slots versus \(largeBest) ns at 4096")
  }

  /// One operation is a 64-byte ring record published by the producer and
  /// consumed by its peer. The shared cursors must wrap by mask in constant
  /// time; scanning records or revalidating the header on every operation
  /// would diverge as the logical indices grow.
  func testRingPublicationCostDoesNotGrowAtScale() {
    let memory = SharedMemory(stride: 64)
    defer { withExtendedLifetime(memory) {} }
    var producer = RingEndpoint(fresh: memory.view, completion: true, producer: true)!
    var consumer = RingEndpoint(fresh: memory.view, completion: true, producer: false)!
    let iterations = 4000
    let batch = 200
    var batchTimes: [UInt64] = []
    var failures = 0
    var outgoing = RingRecord()
    var incoming = RingRecord()
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      outgoing.words[0] = UInt32(truncatingIfNeeded: iteration)
      guard case .transferred = producer.push(outgoing) else {
        failures &+= 1
        continue
      }
      guard case .transferred = consumer.pop(into: &incoming) else {
        failures &+= 1
        continue
      }
      if incoming.words[0] != UInt32(truncatingIfNeeded: iteration) { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    Self.checkScale(batchTimes, batch: batch, iterations: iterations, "ring push+pop")
  }

  /// One operation is copying no additional state while validating one fixed
  /// submission record. Parsing must remain a constant-size decode even after
  /// millions of logical submissions; the ring never scans entries backward.
  func testPortSubmissionParsingCostDoesNotGrowAtScale() {
    var record = PortSubmissionFrame(
      key: 1, opcode: 3, object: 9, deadline: 0,
      argument0: 100, argument1: 7, argument2: 50, argument3: 1
    ).record()
    let iterations = 4000
    let batch = 200
    var batchTimes: [UInt64] = []
    var failures = 0
    var checksum: UInt64 = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      record.words[0] = UInt32(truncatingIfNeeded: iteration)
      guard let submission = PortSubmission(record: record),
        case .timer(let timer, periodic: true) = submission.payload,
        timer.first == 100, timer.period == 50, timer.wake
      else {
        failures &+= 1
        continue
      }
      checksum &+= submission.key &+ submission.object &+ timer.slack
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertGreaterThan(checksum, 0)
    Self.checkScale(batchTimes, batch: batch, iterations: iterations, "port submission parse")
  }

  /// One operation is validating and encoding one fixed submission record.
  /// Userspace producers must be able to use the canonical spelling with the
  /// same constant-size cost after any amount of submission history.
  func testPortSubmissionEncodingCostDoesNotGrowAtScale() {
    let iterations = 4000
    let batch = 200
    var batchTimes: [UInt64] = []
    var failures = 0
    var checksum: UInt64 = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      guard let submission = PortSubmission.timerSetPeriodic(
        key: UInt64(iteration + 1), object: 9, first: 100, slack: 7, period: 50,
        wake: true)
      else {
        failures &+= 1
        continue
      }
      let record = submission.record()
      checksum &+= UInt64(record.words[0]) &+ UInt64(record.words[2])
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertGreaterThan(checksum, 0)
    Self.checkScale(batchTimes, batch: batch, iterations: iterations, "port submission encode")
  }
}
