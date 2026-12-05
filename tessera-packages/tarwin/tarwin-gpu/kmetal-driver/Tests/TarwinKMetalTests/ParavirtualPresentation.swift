import TarwinKMetal
import TarwinKMetalTvGpu
import TarwinGPU
import TvGpuGuest
import XCTest

/// KMetal on the paravirtual GPU: a client using the KMetal API, the
/// `tessera.tvgpu` queue pair as the only connection, the device model
/// executing copied commands, and the host compositor path producing the
/// pixels that are checked.
final class KMetalParavirtualPresentationTests: XCTestCase {
  func testFramesReachTheHostCompositorWithSeparateCompletionAndRelease() {
    withParavirtualGpu { queue, lane, context, textures, memory, grant in
      var interrupt = CountingInterrupt()
      let color: UInt32 = 0xff20_1040

      guard
        case .submitted(let frame) = queue.present(
          .clear(color), deadline: 20, now: 1, context: context, textures: &textures)
      else { return XCTFail("present refused") }
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .pending)
      XCTAssertEqual(
        queue.poll(now: 2, textures: &textures), .none, "submission produced a completion")

      XCTAssertEqual(
        lane.pollCommand(now: 2, resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
      XCTAssertEqual(interrupt.raises, 0)
      XCTAssertEqual(
        queue.poll(now: 3, textures: &textures), .none,
        "work the device accepted was reported complete")
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .pending)

      XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .published)
      XCTAssertEqual(interrupt.raises, 1)
      XCTAssertEqual(
        queue.poll(now: 4, textures: &textures), .gpuCompleted(frame, late: false))
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .completed)
      XCTAssertEqual(queue.event.value, frame.signalValue)

      // The compositor owns the frame; the producer may not reuse it.
      XCTAssertFalse(queue.drawableAvailable)
      XCTAssertEqual(
        queue.present(.clear(0), deadline: 30, now: 5, context: context, textures: &textures),
        .refused(.drawableBusy))
      XCTAssertEqual(queue.poll(now: 5, textures: &textures), .none)

      hostCompose(&lane, memory, x: 2, y: 3, interrupt: &interrupt)
      for y in 0..<8 {
        for x in 0..<8 {
          let inside = (2..<6).contains(x) && (3..<7).contains(y)
          XCTAssertEqual(
            memory.outputPixel(x: x, y: y), inside ? color : 0xff00_0000, "pixel \(x),\(y)")
        }
      }
      XCTAssertEqual(queue.poll(now: 6, textures: &textures), .released(frame))
      XCTAssertTrue(queue.drawableAvailable)

      // A second frame copies a texture whose every pixel is distinct.
      for index in 0..<16 {
        let value = 0xff00_0000 | UInt32(index) << 16 | UInt32(255 - index) << 8 | UInt32(index * 3)
        for byte in 0..<4 {
          memory.sourcePixels[index * 4 + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte))
        }
      }
      guard
        let texture = textures.create(
          context: context, binding: sourceBinding, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource),
        case .submitted(let second) = queue.present(
          .texture(texture), deadline: 40, now: 7, context: context, textures: &textures)
      else { return XCTFail("texture present refused") }
      XCTAssertGreaterThan(second.serial, frame.serial)
      XCTAssertGreaterThan(second.signalValue, frame.signalValue)
      XCTAssertTrue(textures.inUse(texture))
      XCTAssertFalse(
        textures.destroy(texture, drained: { true }),
        "a texture was destroyed under a copy that had not completed")
      XCTAssertNil(
        textures.resolve(texture, context: context),
        "a destroyed in-flight texture still admitted new work")
      XCTAssertEqual(
        lane.pollCommand(now: 8, resolveRead: sourceGrant(memory, grant), interrupt: &interrupt),
        .accepted)
      XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .published)
      XCTAssertEqual(
        queue.poll(now: 9, textures: &textures), .gpuCompleted(second, late: false))
      XCTAssertFalse(textures.inUse(texture), "a completed copy still held its source")
      hostCompose(&lane, memory, x: 0, y: 0, interrupt: &interrupt)
      for index in 0..<16 {
        XCTAssertEqual(
          memory.outputPixel(x: index % 4, y: index / 4), memory.pixel(memory.sourcePixels, index))
      }
      XCTAssertEqual(memory.outputPixel(x: 5, y: 5), 0xff00_0000)
      XCTAssertEqual(queue.poll(now: 10, textures: &textures), .released(second))
      XCTAssertTrue(textures.destroy(texture, drained: { true }))
    }
  }

  func testATextureOutsideProfileOneNeverReachesTheRing() {
    withParavirtualGpu { queue, lane, context, textures, memory, grant in
      guard
        let wrongFormat = textures.create(
          context: context, binding: sourceBinding, width: 4, height: 4, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: KMetalTvGpuTextureProfile.bgra8Unorm + 1,
          layout: KMetalTvGpuTextureProfile.linear, compression: 0,
          usage: KMetalTextureUsage.presentSource)
      else { return XCTFail() }
      XCTAssertEqual(
        queue.present(
          .texture(wrongFormat), deadline: 20, now: 1, context: context, textures: &textures),
        .refused(.invalidSource))
      var interrupt = CountingInterrupt()
      XCTAssertEqual(
        lane.pollCommand(now: 2, resolveRead: sourceGrant(memory, grant), interrupt: &interrupt),
        .empty)
      XCTAssertEqual(interrupt.raises, 0)
    }
  }

  func testTheDoorbellRingsOncePerPublishedCommandOnly() {
    withParavirtualGpu { queue, lane, context, textures, _, _ in
      var interrupt = CountingInterrupt()
      // Refused before encoding: nothing reaches the device.
      XCTAssertEqual(
        queue.present(.clear(1), deadline: 5, now: 5, context: context, textures: &textures),
        .refused(.deadlinePassed))
      XCTAssertEqual(
        lane.pollCommand(now: 5, resolveRead: { _ in nil }, interrupt: &interrupt), .empty,
        "a refused presentation reached the command ring")
      XCTAssertEqual(queue.event.reserved, queue.event.value)
      guard
        case .submitted = queue.present(
          .clear(1), deadline: 9, now: 5, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertEqual(
        lane.pollCommand(now: 6, resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
      XCTAssertEqual(
        lane.pollCommand(now: 6, resolveRead: { _ in nil }, interrupt: &interrupt), .empty,
        "one presentation published two commands")
    }
  }

  func testAFrameTheDeviceCannotPresentInTimeFailsExplicitly() {
    withParavirtualGpu { queue, lane, context, textures, memory, _ in
      var interrupt = CountingInterrupt()
      guard
        case .submitted(let frame) = queue.present(
          .clear(0xffff_ffff), deadline: 20, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      // The device reaches the command after its deadline.
      XCTAssertEqual(
        lane.pollCommand(now: 25, resolveRead: { _ in nil }, interrupt: &interrupt), .rejected)
      XCTAssertEqual(interrupt.raises, 1)
      XCTAssertEqual(queue.poll(now: 26, textures: &textures), .failed(frame))
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
      XCTAssertEqual(
        queue.event.value, frame.signalValue, "a failed frame left its waiters pending")
      for index in 0..<16 {
        XCTAssertEqual(memory.pixel(memory.surface, index), 0x7f7f_7f7f, "pixels were written")
      }
      XCTAssertTrue(queue.isLost)
      XCTAssertEqual(
        queue.present(.clear(0), deadline: 90, now: 30, context: context, textures: &textures),
        .refused(.queueLost))
      XCTAssertEqual(queue.outstanding, frame, "a failed frame's memory was given up early")
      XCTAssertFalse(queue.retire(textures: &textures, drained: { false }))
      XCTAssertTrue(queue.retire(textures: &textures, drained: { true }))
      XCTAssertNil(queue.outstanding)
    }
  }

  func testALateCompletionIsAMissNotADropOrReorder() {
    withParavirtualGpu { queue, lane, context, textures, memory, _ in
      var interrupt = CountingInterrupt()
      guard
        case .submitted(let frame) = queue.present(
          .clear(0xff00_00ff), deadline: 20, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertEqual(
        lane.pollCommand(now: 19, resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
      XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .published)
      XCTAssertEqual(queue.poll(now: 50, textures: &textures), .gpuCompleted(frame, late: true))
      XCTAssertFalse(queue.isLost)
      hostCompose(&lane, memory, x: 0, y: 0, interrupt: &interrupt)
      XCTAssertEqual(memory.outputPixel(x: 1, y: 1), 0xff00_00ff)
      XCTAssertEqual(queue.poll(now: 51, textures: &textures), .released(frame))
    }
  }

  func testAKernelFenceWaiterWakesOnlyOnTheExactCompletion() {
    withParavirtualGpu { queue, lane, context, textures, _, _ in
      var waiters = [FenceWait](repeating: FenceWait(key: 0, target: 0, priority: 0), count: 2)
      var priorities = [UInt64](repeating: 0, count: 2)
      var index = [FenceWaitIndex](repeating: FenceWaitIndex(), count: 4)
      waiters.withUnsafeMutableBufferPointer { waiters in
        priorities.withUnsafeMutableBufferPointer { priorities in
          index.withUnsafeMutableBufferPointer { index in
            guard var fence = GpuTimeline(storage: waiters, priorities: priorities, index: index)
            else { return XCTFail() }
            var interrupt = CountingInterrupt()
            var donated: UInt32 = 0
            var woken: [UInt64] = []
            var visible: UInt64 = 0
            guard
              case .submitted(let frame) = queue.present(
                .clear(3), deadline: 20, now: 1, context: context, textures: &textures)
            else { return XCTFail() }
            // A thread waits on the exported event for this frame.
            XCTAssertEqual(
              fence.waitFor(
                true, FenceWait(key: 600, target: frame.signalValue, priority: 4),
                { donated = $0 }), .queued)
            XCTAssertEqual(donated, 4, "the waiter's priority did not reach completion handling")
            XCTAssertEqual(
              lane.pollCommand(now: 2, resolveRead: { _ in nil }, interrupt: &interrupt),
              .accepted)
            XCTAssertTrue(woken.isEmpty)
            XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .published)
            // The driver's completion handling runs on the interrupt: it reads
            // the exact completion and signals the fence with that frame's
            // point.
            XCTAssertEqual(interrupt.raises, 1)
            guard case .gpuCompleted(let done, _) = queue.poll(now: 3, textures: &textures)
            else { return XCTFail() }
            XCTAssertTrue(
              fence.advance(
                true, done.signalValue, { visible = $0 }, { woken.append($0) },
                { donated = $0 }))
            XCTAssertEqual(woken, [600])
            XCTAssertEqual(visible, queue.event.value, "the fence and the event disagree")
            XCTAssertEqual(donated, 0, "a donation outlived its waiter")
          }
        }
      }
    }
  }

  func testAResetFailsTheFrameInFlightAndOnlyANewEpochPresentsAgain() {
    var members = [GpuRecoveryMember](repeating: GpuRecoveryMember(), count: 2)
    members.withUnsafeMutableBufferPointer { members in
      struct Drained: GpuRecoveryEvidence {
        var deviceQuiet = false
        mutating func complete(_ stage: GpuRecoveryStage) -> Bool { deviceQuiet }
      }
      guard
        let adapter = GpuAdapterFacts(
          adapter: testAdapter, device: testAdapter, slotEpoch: 7,
          supportedOperations: GpuOperationClass.render, capabilities: 0, replacing: false),
        var recovery = GpuDeviceRecovery(adapter: adapter, members: members)
      else { return XCTFail() }
      var drained = Drained()
      var staleTexture: KMetalTexture?

      withParavirtualGpu(epoch: 7) { queue, lane, context, textures, memory, _ in
        XCTAssertTrue(recovery.enroll(context: 0, epoch: context.epoch))
        guard
          let texture = textures.create(
            context: context, binding: sourceBinding, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
            sampleCount: 1, format: 1, layout: 1, compression: 0,
            usage: KMetalTextureUsage.presentSource),
          case .submitted(let frame) = queue.present(
            .clear(0xff11_2233), deadline: 20, now: 1, context: context, textures: &textures)
        else { return XCTFail() }
        staleTexture = texture
        XCTAssertTrue(recovery.acceptsWork(context: 0, epoch: context.epoch))

        // The device hangs before executing the frame and is reset.
        XCTAssertTrue(recovery.begin(scope: .device, reconstructible: false))
        XCTAssertFalse(recovery.acceptsWork(context: 0, epoch: context.epoch))
        var interrupt = CountingInterrupt()
        _ = lane.revoke(kind: .reset, recoveryPossible: true, interrupt: &interrupt)
        XCTAssertEqual(recovery.advance(evidence: &drained), .quarantine)

        // The exact failure arrives on the frame's timeline.
        XCTAssertEqual(queue.poll(now: 2, textures: &textures), .failed(frame))
        XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
        for index in 0..<16 { XCTAssertEqual(memory.pixel(memory.surface, index), 0x7f7f_7f7f) }

        // The client is told before any new epoch exists.
        XCTAssertFalse(recovery.rebind(newEpoch: 8))
        guard let indication = recovery.indicate(context: 0) else { return XCTFail() }
        context.indicate(indication == .reset ? .reset : .deviceLost)
        XCTAssertEqual(context.state, .lost)
        XCTAssertEqual(
          queue.present(.clear(0), deadline: 90, now: 3, context: context, textures: &textures),
          .refused(.contextLost))
        XCTAssertNil(textures.resolve(texture, context: context))
        XCTAssertNil(
          textures.create(
            context: context, binding: 5, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
            sampleCount: 1, format: 1, layout: 1, compression: 0,
            usage: KMetalTextureUsage.presentSource), "an ended epoch created an object")
        drained.deviceQuiet = true
        XCTAssertTrue(queue.retire(textures: &textures, drained: { drained.deviceQuiet }))
      }

      XCTAssertEqual(recovery.advance(evidence: &drained), .rebind)
      XCTAssertTrue(recovery.rebind(newEpoch: 8))

      withParavirtualGpu(epoch: 8) { queue, lane, context, textures, memory, _ in
        XCTAssertTrue(recovery.enroll(context: 0, epoch: context.epoch))
        XCTAssertTrue(recovery.acceptsWork(context: 0, epoch: context.epoch))
        if let staleTexture {
          XCTAssertEqual(
            queue.present(
              .texture(staleTexture), deadline: 20, now: 1, context: context,
              textures: &textures), .refused(.invalidSource),
            "an object of the old epoch was used in the new one")
        }
        var interrupt = CountingInterrupt()
        guard
          case .submitted(let frame) = queue.present(
            .clear(0xff44_5566), deadline: 20, now: 1, context: context, textures: &textures)
        else { return XCTFail("the new epoch refused work") }
        XCTAssertEqual(
          lane.pollCommand(now: 2, resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
        XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .published)
        XCTAssertEqual(queue.poll(now: 3, textures: &textures), .gpuCompleted(frame, late: false))
        hostCompose(&lane, memory, x: 4, y: 4, interrupt: &interrupt)
        XCTAssertEqual(memory.outputPixel(x: 4, y: 4), 0xff44_5566)
        XCTAssertEqual(memory.outputPixel(x: 3, y: 3), 0xff00_0000)
        XCTAssertEqual(queue.poll(now: 4, textures: &textures), .released(frame))
      }
    }
  }

  func testACommandFromAnEndedEpochDoesNotReachANewDevice() {
    // The client still believes in epoch 7; the queue pair and device are of
    // epoch 8. Nothing it encodes is executed.
    let memory = ParavirtualMemory(width: 4, height: 4)
    func negotiation(_ epoch: UInt64) -> TvGpuQueueNegotiation? {
      guard
        let capabilities = TvGpuParavirtualCapabilities(
          device: testAdapter, slotEpoch: epoch, features: TvGpuParavirtualFeature.validMask,
          maximumCommandCapacity: 65_536, maximumReceiptCapacity: 65_536)
      else { return nil }
      return TvGpuQueueNegotiation.negotiate(
        capabilities: capabilities, client: testProcess, context: 44, profileVersion: 1,
        requestedFeatures: 0, commandCapacity: 64, receiptCapacity: 64)
    }
    guard let old = negotiation(7), let new = negotiation(8),
      let guest = TvGpuGuestEndpoint.initialize(
        commandMemory: memory.commandRing, receiptMemory: memory.receiptRing, negotiation: old),
      let oldGrant = MosaicGrant(
        client: testProcess, context: 44, compositor: testCompositor, epoch: 7,
        surface: testSurface, width: 4, height: 4, chargedBytes: 64),
      let newGrant = MosaicGrant(
        client: testProcess, context: 44, compositor: testCompositor, epoch: 8,
        surface: testSurface, width: 4, height: 4, chargedBytes: 64),
      let backend = KMetalTvGpuPresentation(
        grant: oldGrant, endpoint: guest, commandScratch: memory.scratch[0],
        receiptScratch: memory.scratch[1], doorbell: CountingBell()),
      let context = KMetalContext(
        process: testProcess, adapter: testAdapter, id: 44, epoch: 7,
        operations: KMetalOperation.render),
      var queue = KMetalPresentationQueue(context: context, backend: backend),
      let device = TvGpuDeviceEndpoint(
        openingCommandMemory: memory.commandRing, receiptMemory: memory.receiptRing,
        negotiation: new),
      let target = TvGpuSoftwareImage(bytes: memory.surface, width: 4, height: 4),
      let surface = TvGpuSoftwareSurface(grant: newGrant, target: target),
      var lane = TvGpuSoftwareDeviceLane(
        surface: surface, endpoint: device,
        identity: TvGpuLaneIdentity(adapter: testAdapter, queue: 41)!,
        commandScratch: memory.scratch[2], completionScratch: memory.scratch[3])
    else { return XCTFail("setup rejected") }
    var slots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 1)
    slots.withUnsafeMutableBufferPointer { slots in
      guard var textures = KMetalTextureTable(slots: slots),
        case .submitted = queue.present(
          .clear(0xffff_ffff), deadline: 20, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      let poll = lane.pollCommand(now: 2, resolveRead: { _ in nil })
      XCTAssertNotEqual(poll, .accepted, "a stale-epoch command was executed")
      for index in 0..<16 { XCTAssertEqual(memory.pixel(memory.surface, index), 0x7f7f_7f7f) }
    }
  }
}
