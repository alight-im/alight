import TarwinKMetal
import XCTest

private func withBarrierCommands(
  operations: UInt64 = KMetalOperation.render,
  _ body: (
    inout KMetalBufferTable, inout KMetalContext,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 4)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 8)
  var commands = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: 4)
  bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
    addressSlots.withUnsafeMutableBufferPointer { addressSlots in
      commands.withUnsafeMutableBufferPointer { commands in
        guard var buffers = KMetalBufferTable(slots: bufferSlots),
          var space = KMetalAddressAllocator(
            base: 0x4000_0000_0000, bytes: 1 << 20, granuleBytes: 0x1000,
            slots: addressSlots),
          var context = KMetalContext(
            process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
        else { return XCTFail("setup refused") }
        _ = space
        body(&buffers, &context, commands)
      }
    }
  }
}

/// Barrier commands: exact execution and memory-ordering evidence in the
/// validated private command copy (Tarwin.md sections 22.5 and 22.8).
final class KMetalBarrierCommandTests: XCTestCase {
  func testABarrierRecordsExactStagesAndVisibilityAndNeedsNoMemoryObject() {
    withBarrierCommands(operations: KMetalOperation.compute) { buffers, context, commands in
      guard var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(batch.barrier(
        afterStages: KMetalStage.dispatch, beforeStages: KMetalStage.blit,
        visibility: KMetalVisibility.device, context: context))
      XCTAssertEqual(batch.commandCount, 1)
      let command = batch.command(0)
      XCTAssertEqual(command?.kind, .barrier)
      XCTAssertEqual(command?.barrier?.afterStages, KMetalStage.dispatch)
      XCTAssertEqual(command?.barrier?.beforeStages, KMetalStage.blit)
      XCTAssertEqual(command?.barrier?.visibility, KMetalVisibility.device)
      XCTAssertEqual(command?.destination.bytes, 0)
      XCTAssertNil(command?.source)

      // A barrier is ordering evidence only: it has no object use to count,
      // yet it is still submitted explicitly and finished exactly once.
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers))
      XCTAssertTrue(batch.finish(buffers: &buffers))
    }
  }

  func testABarrierRefusesEmptyOrderingOrUnknownVisibility() {
    withBarrierCommands { _, context, commands in
      guard var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        batch.barrier(
          afterStages: 0, beforeStages: KMetalStage.blit,
          visibility: KMetalVisibility.device, context: context),
        .invalidBarrier)
      XCTAssertEqual(
        batch.barrier(
          afterStages: KMetalStage.dispatch, beforeStages: 0,
          visibility: KMetalVisibility.device, context: context),
        .invalidBarrier)
      XCTAssertEqual(
        batch.barrier(
          afterStages: KMetalStage.dispatch, beforeStages: KMetalStage.blit,
          visibility: KMetalVisibility.mask + 1, context: context),
        .invalidBarrier)
      XCTAssertEqual(
        batch.barrier(
          afterStages: KMetalStage.dispatch, beforeStages: 1 << 63,
          visibility: KMetalVisibility.device, context: context),
        .invalidBarrier)
      XCTAssertEqual(batch.commandCount, 0)
    }

    // Ordering is stream work, not a video-session operation: a context
    // admitted only for video carries neither render nor compute authority.
    withBarrierCommands(operations: KMetalOperation.videoDecode) { _, context, commands in
      guard var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.barrier(
          afterStages: KMetalStage.dispatch, beforeStages: KMetalStage.blit,
          visibility: KMetalVisibility.device, context: context),
        .missingOperationClass)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testABarrierFollowsContextEpochAndCommitState() {
    withBarrierCommands { _, context, commands in
      guard var batch = KMetalCommandBuffer(context: context, slots: commands),
        let foreign = KMetalContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.render)
      else { return XCTFail() }

      XCTAssertEqual(
        batch.barrier(
          afterStages: KMetalStage.vertex, beforeStages: KMetalStage.fragment,
          visibility: KMetalVisibility.none, context: foreign),
        .wrongContext)
      XCTAssertNil(batch.barrier(
        afterStages: KMetalStage.vertex, beforeStages: KMetalStage.fragment,
        visibility: KMetalVisibility.none, context: context))
      context.indicate(.deviceLost)
      XCTAssertEqual(
        batch.barrier(
          afterStages: KMetalStage.vertex, beforeStages: KMetalStage.fragment,
          visibility: KMetalVisibility.none, context: context),
        .contextLost)
      XCTAssertEqual(batch.commandCount, 1)
    }
  }
}
