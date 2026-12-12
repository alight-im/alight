import TarwinKMetal
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private let read = KMetalBufferAccess.deviceRead
private let write = KMetalBufferAccess.deviceWrite

private func withCommandBuffers(
  capacity: Int = 16, commandSlots: Int = 8, spaceBytes: UInt64 = 1 << 24,
  operations: UInt64 = KMetalOperation.render,
  _ body: (
    inout KMetalBufferTable, inout KMetalAddressAllocator, inout KMetalContext,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: capacity)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: capacity + 4)
  var commands = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: commandSlots)
  bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
    addressSlots.withUnsafeMutableBufferPointer { addressSlots in
      commands.withUnsafeMutableBufferPointer { commands in
        guard var buffers = KMetalBufferTable(slots: bufferSlots),
          var space = KMetalAddressAllocator(
            base: 0x4000_0000_0000, bytes: spaceBytes, granuleBytes: 0x1000, slots: addressSlots),
          var context = KMetalContext(
            process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
        else { return XCTFail("setup refused") }
        body(&buffers, &space, &context, commands)
      }
    }
  }
}

/// A minimal family executor: it runs the frozen private copies of a
/// committed batch over memory it keys by GPU address, the way a device's
/// execution would, and reports the batch done.
private struct MemoryExecutor {
  var memory: [UInt64: UInt8] = [:]

  /// Run every command of the batch in order, then finish it. Returns
  /// false when the batch was not committed or was already finished.
  mutating func execute(
    _ batch: inout KMetalCommandBuffer, buffers: inout KMetalBufferTable
  ) -> Bool {
    guard batch.committed, !batch.finished else { return false }
    for index in 0..<batch.commandCount {
      guard let command = batch.command(index) else { return false }
      switch command.kind {
      case .fill:
        for byte in 0..<command.destination.bytes {
          memory[command.destination.address + byte] = command.value
        }
      case .copy:
        guard let source = command.source else { return false }
        var bytes: [UInt8] = []
        for byte in 0..<source.bytes { bytes.append(memory[source.address + byte] ?? 0) }
        for (offset, value) in bytes.enumerated() {
          memory[command.destination.address + UInt64(offset)] = value
        }
      case .barrier:
        continue
      case .dispatch, .indirectDispatch, .draw, .indexedDraw, .indirectDraw, .indirectIndexedDraw,
        .meshDraw, .indirectMeshDraw, .textureCopy, .bufferTextureCopy, .mipmapGeneration,
        .videoDecode, .videoEncode, .acceleratorInvoke:
        return false
      }
    }
    return batch.finish(buffers: &buffers)
  }

  func byte(at address: UInt64) -> UInt8 { memory[address] ?? 0 }
}

/// Command buffers: validated private copies, explicit submission and
/// drain-gated destruction (Tarwin.md sections 22.5, 22.6 and 22.8).
final class KMetalCommandBufferTests: XCTestCase {
  func testRecordedCommandsAreValidatedCopiesAnExecutorRunsExactly() {
    withCommandBuffers { buffers, space, context, commands in
      guard
        let source = buffers.create(
          context: context, space: &space, binding: 21, bytes: 0x1000, access: read),
        let destination = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: write),
        let sourceAddress = buffers.resolve(source, context: context)?.address,
        let destinationAddress = buffers.resolve(destination, context: context)?.address,
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      guard
        let readwrite = buffers.create(
          context: context, space: &space, binding: 23, bytes: 0x1000, access: read | write)
      else { return XCTFail() }
      XCTAssertNil(batch.fill(
        destination, offset: 0x100, bytes: 0x40, value: 0xAB,
        context: context, buffers: buffers))
      XCTAssertNil(batch.copy(
        from: readwrite, sourceOffset: 0x100, to: readwrite, destinationOffset: 0x800,
        bytes: 0x40, context: context, buffers: buffers))
      // A copy may read a device-read buffer into a device-write one.
      XCTAssertNil(batch.copy(
        from: source, sourceOffset: 0, to: destination, destinationOffset: 0,
        bytes: 0x80, context: context, buffers: buffers))
      XCTAssertEqual(batch.commandCount, 3)

      // The records are the validated evidence: bindings and GPU addresses,
      // not client restatements.
      let fill = batch.command(0)
      XCTAssertEqual(fill?.kind, .fill)
      XCTAssertEqual(fill?.destination.binding, 22)
      XCTAssertEqual(fill?.destination.address, destinationAddress + 0x100)
      XCTAssertEqual(fill?.destination.bytes, 0x40)
      XCTAssertEqual(fill?.value, 0xAB)
      XCTAssertNil(fill?.source)
      let copy = batch.command(2)
      XCTAssertEqual(copy?.source?.binding, 21)
      XCTAssertEqual(copy?.source?.address, sourceAddress)
      XCTAssertNil(batch.command(3))
      XCTAssertNil(batch.command(-1))

      // Nothing executed because commands were recorded: execution is the
      // explicit submission's.
      var executor = MemoryExecutor()
      XCTAssertEqual(executor.byte(at: destinationAddress + 0x100), 0)
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers))
      XCTAssertEqual(executor.byte(at: destinationAddress + 0x100), 0)
      XCTAssertTrue(executor.execute(&batch, buffers: &buffers))
      XCTAssertEqual(executor.byte(at: destinationAddress + 0x100), 0xAB)
      XCTAssertEqual(executor.byte(at: destinationAddress + 0x13f), 0xAB)
      XCTAssertEqual(executor.byte(at: destinationAddress + 0x140), 0)
      // The zero-filled copy from the read buffer overwrote nothing of the
      // fill: it names other bytes of the destination.
      XCTAssertEqual(executor.byte(at: destinationAddress), 0)
      XCTAssertTrue(batch.finished)
    }
  }

  func testEncodingRefusesWhatTheContractRefuses() {
    withCommandBuffers { buffers, space, context, commands in
      guard
        let reader = buffers.create(
          context: context, space: &space, binding: 21, bytes: 0x1000, access: read),
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: write),
        let readwrite = buffers.create(
          context: context, space: &space, binding: 23, bytes: 0x1000, access: read | write),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      // A fill needs device-write access; a copy source device-read.
      XCTAssertEqual(
        batch.fill(reader, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers),
        .invalidRange)
      XCTAssertEqual(
        batch.copy(
          from: writer, sourceOffset: 0, to: writer, destinationOffset: 0x800, bytes: 8,
          context: context, buffers: buffers),
        .invalidRange)
      // Ranges stay inside their buffer.
      XCTAssertEqual(
        batch.fill(writer, offset: 0xff0, bytes: 0x20, value: 1, context: context, buffers: buffers),
        .invalidRange)
      XCTAssertEqual(
        batch.fill(writer, offset: 0, bytes: 0, value: 1, context: context, buffers: buffers),
        .invalidRange)
      // A copy never overlaps itself under one binding.
      XCTAssertEqual(
        batch.copy(
          from: readwrite, sourceOffset: 0x100, to: readwrite, destinationOffset: 0x108,
          bytes: 0x40, context: context, buffers: buffers),
        .overlapping)
      XCTAssertEqual(
        batch.copy(
          from: readwrite, sourceOffset: 0x108, to: readwrite, destinationOffset: 0x100,
          bytes: 9, context: context, buffers: buffers),
        .overlapping)
      // Exact disjoint neighbours record.
      XCTAssertNil(batch.copy(
        from: readwrite, sourceOffset: 0x100, to: readwrite, destinationOffset: 0x140, bytes: 0x40,
        context: context, buffers: buffers))
      // A foreign context names nothing here.
      guard
        let foreign = KMetalContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.render)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.fill(writer, offset: 0, bytes: 8, value: 1, context: foreign, buffers: buffers),
        .wrongContext)
      // An ended epoch records nothing more.
      context.indicate(.deviceLost)
      XCTAssertEqual(
        batch.fill(writer, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers),
        .contextLost)
      XCTAssertEqual(batch.commandCount, 1)
    }
  }

  func testCreationNeedsALiveContextAndClassIsCheckedPerCommand() {
    // A noncopyable failable creation cannot type-erase to `Any?` for
    // XCTAssertNil; consuming it in a switch answers the same question.
    func refused(_ batch: consuming KMetalCommandBuffer?) -> Bool {
      if case .some = batch { return false }
      return true
    }
    withCommandBuffers(operations: KMetalOperation.compute) { buffers, space, context, commands in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: write),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail("a compute-only context had no command buffer") }
      XCTAssertEqual(
        batch.fill(writer, offset: 0, bytes: 1, value: 0, context: context, buffers: buffers),
        .missingOperationClass)
    }
    withCommandBuffers { _, _, context, commands in
      context.indicate(.reset)
      XCTAssertTrue(refused(KMetalCommandBuffer(context: context, slots: commands)))
    }
  }

  func testFixedStorageBoundsRecording() {
    withCommandBuffers(commandSlots: 2) { buffers, space, context, commands in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: write),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.fill(writer, offset: 0, bytes: 1, value: 0, context: context, buffers: buffers))
      XCTAssertNil(batch.fill(writer, offset: 1, bytes: 1, value: 0, context: context, buffers: buffers))
      XCTAssertEqual(
        batch.fill(writer, offset: 2, bytes: 1, value: 0, context: context, buffers: buffers),
        .full)
      XCTAssertEqual(batch.commandCount, 2)
    }
  }

  func testCommitCountsUsesAndMemoryLeavesOnlyAfterFinish() {
    withCommandBuffers { buffers, space, context, commands in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: write),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.fill(writer, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))

      // Closing before any commit releases as always: no use was counted.
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers))
      XCTAssertTrue(buffers.inUse(writer))
      // Encoding and a second commit are refused once frozen.
      XCTAssertEqual(
        batch.fill(writer, offset: 0, bytes: 1, value: 0, context: context, buffers: buffers),
        .committed)
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))

      // The client closes its reference while the batch is in flight: the
      // reference is gone, the memory and its addresses stay.
      XCTAssertEqual(
        buffers.close(writer, space: &space, drained: { true }, invalidated: { true }),
        .draining)
      XCTAssertTrue(buffers.inUse(writer))
      XCTAssertEqual(buffers.count, 1)
      XCTAssertFalse(space.isEmpty)

      XCTAssertTrue(batch.finish(buffers: &buffers))
      XCTAssertFalse(buffers.inUse(writer))
      XCTAssertFalse(batch.finish(buffers: &buffers))
      // The drain question is asked again and the memory now leaves.
      XCTAssertEqual(
        buffers.close(writer, space: &space, drained: { true }, invalidated: { true }),
        .released)
      XCTAssertEqual(buffers.count, 0)
      XCTAssertTrue(space.isEmpty)
    }
  }

  func testCommitRefusesAWhoseBufferStoppedResolvingWithNothingCounted() {
    withCommandBuffers { buffers, space, context, commands in
      guard
        let first = buffers.create(
          context: context, space: &space, binding: 21, bytes: 0x1000, access: write),
        let second = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: write),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.fill(first, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      XCTAssertNil(
        batch.fill(second, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))

      // The second buffer's memory left before submission: the batch is
      // refused whole and even the first buffer counts no use.
      XCTAssertEqual(
        buffers.close(second, space: &space, drained: { true }, invalidated: { true }),
        .released)
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertFalse(buffers.inUse(first))
      XCTAssertFalse(batch.committed)

      // An ended epoch refuses the same way.
      XCTAssertTrue(batch.discard())
      guard var batch2 = KMetalCommandBuffer(context: context, slots: commands) else {
        return XCTFail()
      }
      XCTAssertNil(
        batch2.fill(first, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      context.indicate(.deviceLost)
      XCTAssertFalse(batch2.commit(context: context, buffers: &buffers))
      XCTAssertFalse(buffers.inUse(first))
      XCTAssertTrue(batch2.discard())
    }
  }

  func testAnUncommittedBatchCountsNoUseAndFinishesNothing() {
    withCommandBuffers { buffers, space, context, commands in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: write),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.fill(writer, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      XCTAssertFalse(batch.finish(buffers: &buffers))
      XCTAssertFalse(buffers.inUse(writer))
      // An empty buffer has no submission.
      XCTAssertTrue(batch.discard())
      guard var empty = KMetalCommandBuffer(context: context, slots: commands) else {
        return XCTFail()
      }
      XCTAssertFalse(empty.commit(context: context, buffers: &buffers))
      XCTAssertEqual(
        buffers.close(writer, space: &space, drained: { true }, invalidated: { true }),
        .released)
    }
  }

  func testEncodeCommitFinishCostDoesNotGrowWithRetiredBatches() {
    withCommandBuffers(capacity: 4, commandSlots: 4) { buffers, space, context, commands in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: write)
      else { return XCTFail() }

      func cycle() {
        guard var batch = KMetalCommandBuffer(context: context, slots: commands)
        else { return XCTFail() }
        for offset: UInt64 in [0, 1, 2, 3] {
          XCTAssertNil(batch.fill(
            writer, offset: offset, bytes: 1, value: 0, context: context, buffers: buffers))
        }
        XCTAssertTrue(batch.commit(context: context, buffers: &buffers))
        XCTAssertTrue(batch.finish(buffers: &buffers))
      }

      func timed(_ repetitions: Int) -> UInt64 {
        let start = nanoseconds()
        for _ in 0..<repetitions { cycle() }
        return nanoseconds() - start
      }

      cycle()
      let before = timed(200)
      for _ in 0..<4_000 { cycle() }
      let after = timed(200)
      // A long history of retired batches leaves the cost of one batch
      // unchanged: recording is one direct slot write, never a scan.
      XCTAssertLessThan(after, before * 4 + 50_000)
    }
  }
}
