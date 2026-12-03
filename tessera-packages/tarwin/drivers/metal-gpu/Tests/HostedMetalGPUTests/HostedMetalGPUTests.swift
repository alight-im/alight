#if canImport(Metal)
import HostedMetalGPU
import IOSurface
import Metal
import Synchronization
import TarwinArchHosted
import TarwinGPU
import TarwinObject
import TarwinSyscall
import TvGpuGuest
import XCTest

@MainActor
private final class Accounting: HostedGPUAccounting {
  var admit = true
  var charged: UInt64 = 0

  func charge(_ allocation: inout GpuAllocation, client: UInt64) -> Bool {
    guard admit, client == 3 else { return false }
    charged += allocation.bytes
    return true
  }

  func release(_ allocation: inout GpuAllocation, client: UInt64) -> Bool {
    guard client == 3, allocation.bytes <= charged else { return false }
    charged -= allocation.bytes
    return true
  }
}

private struct Scheduler: FenceScheduler {
  var wakes = 0
  mutating func park(_ ticket: FenceTicket) {}
  mutating func wake(_ ticket: FenceTicket, _ reason: FenceWake) { wakes += 1 }
  mutating func donate(fence: UInt64, priority: UInt32) {}
}

@MainActor
private final class TestClock {
  var now: UInt64 = 0
}

@MainActor
private final class KernelFence: HostedFenceSink {
  private let header: UnsafeMutablePointer<ObjectHeader>
  private let storage: UnsafeMutableBufferPointer<HandleCell>
  private let waiters: UnsafeMutableBufferPointer<FenceWait>
  private let priorityWaiters: UnsafeMutableBufferPointer<UInt64>
  private let waiterIndex: UnsafeMutableBufferPointer<FenceWaitIndex>
  private let word: UnsafeMutablePointer<Atomic<UInt64>>
  private var table: HandleTable
  private var fence: FenceObject
  private var scheduler = Scheduler()
  private let signalName, waitName: UInt64

  var value: UInt64 { word.pointee.load(ordering: .acquiring) }
  var wakes: Int { scheduler.wakes }

  init() {
    header = .allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: KoidSource(), ownerJob: 1, kind: TarwinKind.fence, maximumRights: 255)!)
    storage = .allocate(capacity: 2)
    table = HandleTable(storage: storage, salt: 18)!
    guard case .installed(let signal) = table.install(header, rights: 64),
      case .installed(let wait) = table.install(header, rights: 128)
    else { preconditionFailure("test fence rights not installed") }
    signalName = signal
    waitName = wait
    waiters = .allocate(capacity: 2)
    waiters.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
    priorityWaiters = .allocate(capacity: 2)
    priorityWaiters.initialize(repeating: 0)
    waiterIndex = .allocate(capacity: 4)
    waiterIndex.initialize(repeating: FenceWaitIndex())
    word = .allocate(capacity: 1)
    word.initialize(to: Atomic(0))
    fence = FenceObject(
      header: header, word: word, waiters: waiters, priorityWaiters: priorityWaiters,
      waiterIndex: waiterIndex)!
  }

  func wait(_ value: UInt64) -> FenceReply {
    fence.invoke(
      number: TarwinCall.fenceWait, name: waitName, value: value, priority: 0,
      table: table.reader, scheduler: &scheduler, retire: { _ in XCTFail("retired too early") })
  }

  func signal(_ value: UInt64) -> Bool {
    HostedRenderFence.signal(
      value, on: &fence, name: signalName, table: table.reader, scheduler: &scheduler,
      retire: { _ in XCTFail("retired too early") })
  }

  func disconnect() {
    fence.disconnect(scheduler: &scheduler, retire: { _ in XCTFail("retired too early") })
  }

  func close() {
    disconnect()
    table.drain { _ in XCTFail("retired too early") }
    XCTAssertEqual(header.pointee.release(), .destroy)
    header.deinitialize(count: 1)
    header.deallocate()
    storage.deinitialize()
    storage.deallocate()
    waiters.deinitialize()
    waiters.deallocate()
    priorityWaiters.deinitialize()
    priorityWaiters.deallocate()
    waiterIndex.deinitialize()
    waiterIndex.deallocate()
    word.deinitialize(count: 1)
    word.deallocate()
  }
}

final class HostedMetalGPUTests: XCTestCase {
  func testRegistersHostedDeviceKindsAndChecksReturnedRights() throws {
    let registry = HostDeviceRegistry()
    final class Service: Sendable {
      let inbox: HostPort
      init() throws { inbox = try HostPort.receive() }
    }
    let service = try Service()
    registry.register(HostedGraphicsDeviceProvider(kind: .metalGPU) { slot in
      guard slot == 1 else { throw HostError("open test slot", code: KERN_INVALID_NAME) }
      return try service.inbox.makeSend()
    })
    registry.register(HostedGraphicsDeviceProvider(kind: .macDisplay) { _ in try HostPort.receive() })
    XCTAssertNotNil(registry.lookup(kind: "gpu"))
    XCTAssertNotNil(registry.lookup(kind: "display"))
    let port = try HostedGraphicsDeviceProvider.Kind.metalGPU.open(in: registry, slot: 1)
    XCTAssertEqual(port.kind, .send)
    XCTAssertEqual(port.rawName, service.inbox.rawName)
    do {
      _ = try HostedGraphicsDeviceProvider.Kind.metalGPU.open(in: registry, slot: 2)
      XCTFail("unbound slot opened")
    } catch let error as HostError {
      XCTAssertEqual(error.code, KERN_INVALID_NAME)
    }
    do {
      _ = try HostedGraphicsDeviceProvider.Kind.macDisplay.open(in: registry, slot: 1)
      XCTFail("receive right escaped the display provider")
    } catch let error as HostError {
      XCTAssertEqual(error.code, KERN_INVALID_RIGHT)
    }
  }

  @MainActor
  func testChargedRenderFenceReleaseAndPresentationAreSeparate() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = Accounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    let sink = KernelFence()
    defer { sink.close() }

    func register() -> (MosaicGrant, HostedRenderFence)? {
      gpu.register(client: 3, context: 4, compositor: 7, epoch: 9, surface: 5, width: 15, height: 16, fence: sink)
    }
    accounting.admit = false
    XCTAssertNil(register())
    XCTAssertEqual(accounting.charged, 0)
    accounting.admit = true
    let (grant, fence) = try XCTUnwrap(register())
    XCTAssertGreaterThan(accounting.charged, 15 * 16 * 4)

    func mode(_ generation: UInt64) throws -> HostedOutputMode {
      try XCTUnwrap(
        HostedOutputMode(output: 1, generation: generation, width: 32, height: 24, scale: 1, refreshHz: 60))
    }
    XCTAssertTrue(gpu.configure(try mode(1), compositor: 7))
    var lane = MetalPresentationLane(grant)
    guard case .parked = sink.wait(1) else { return XCTFail("Fence wait did not park") }
    let command = try XCTUnwrap(lane.present(
      by: 3, epoch: 9, now: 1, deadline: 5, operation: .clear(0xff12_34ab), canRead: { _ in false },
      submit: { gpu.submit($0, client: 3, context: 4, surface: 5, now: 1, deadline: 5) }))
    XCTAssertEqual(fence.completedValue, 0)
    XCTAssertEqual(sink.value, 0)
    let placement = HostedPlacement(client: 3, command: command, x: 1, y: 2)
    XCTAssertFalse(gpu.compose(output: 1, generation: 1, compositor: 7, placements: [placement]))
    let render = try await poll { gpu.pollRenders().first }
    XCTAssertEqual(render.phase, .rendered)
    XCTAssertTrue(lane.complete(render.bytes))
    XCTAssertFalse(lane.reusable)
    XCTAssertEqual(fence.completedValue, 1)
    XCTAssertEqual(sink.value, 1)
    XCTAssertEqual(sink.wakes, 1)

    XCTAssertTrue(gpu.compose(output: 1, generation: 1, compositor: 7, placements: [placement]))
    let copy = try await poll { gpu.collect(output: 1) }
    XCTAssertEqual(copy.receipts.map(\.phase), [.released])
    XCTAssertTrue(lane.complete(try XCTUnwrap(copy.receipts.first).bytes))
    XCTAssertTrue(lane.reusable)
    XCTAssertNil(gpu.hit(output: 1, generation: 1, x: 2, y: 3))
    let old = try XCTUnwrap(copy.frame).id
    XCTAssertTrue(gpu.configure(try mode(2), compositor: 7))
    XCTAssertFalse(gpu.configure(try mode(1), compositor: 7))
    XCTAssertFalse(gpu.finishPresentation(.presented(old, time: 1)))
    XCTAssertNil(gpu.hit(output: 1, generation: 2, x: 2, y: 3))
    XCTAssertEqual(sink.value, 1)
    XCTAssertTrue(gpu.retireSurface(client: 3, context: 4, surface: 5, epoch: 9))
    XCTAssertEqual(accounting.charged, 0)
    XCTAssertNil(register())
    XCTAssertEqual(sink.wait(2), .deviceRemoved)
  }

  @MainActor
  func testOutputGenerationMaySkipWithoutReplayingRetiredModes() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = Accounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    func mode(_ generation: UInt64) throws -> HostedOutputMode {
      try XCTUnwrap(
        HostedOutputMode(output: 1, generation: generation, width: 8, height: 8, scale: 1, refreshHz: 60))
    }
    XCTAssertTrue(gpu.configure(try mode(1), compositor: 7))
    XCTAssertTrue(gpu.configure(try mode(8), compositor: 7))
    XCTAssertFalse(gpu.configure(try mode(7), compositor: 7))
    XCTAssertFalse(gpu.configure(try mode(8), compositor: 7))
    XCTAssertEqual(gpu.requiredInitialGeneration(output: 1), 8)
    XCTAssertTrue(gpu.removeOutput(1, generation: 8))
    XCTAssertEqual(gpu.requiredInitialGeneration(output: 1), 8)
  }

  @MainActor
  func testReadSourceBlocksRewriteOnlyUntilRenderCompletion() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = Accounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    let sourceSink = KernelFence()
    let destinationSink = KernelFence()
    defer {
      sourceSink.close()
      destinationSink.close()
    }
    let (sourceGrant, _) = try XCTUnwrap(gpu.register(
      client: 3, context: 4, compositor: 7, epoch: 9, surface: 5, width: 1, height: 1,
      fence: sourceSink))
    let (destinationGrant, _) = try XCTUnwrap(gpu.register(
      client: 3, context: 4, compositor: 7, epoch: 9, surface: 6, width: 1, height: 1,
      fence: destinationSink))
    let mode = try XCTUnwrap(
      HostedOutputMode(output: 1, generation: 1, width: 2, height: 2, scale: 1, refreshHz: 60))
    XCTAssertTrue(gpu.configure(mode, compositor: 7))

    var sourceLane = MetalPresentationLane(sourceGrant)
    let clear = try XCTUnwrap(sourceLane.present(
      by: 3, epoch: 9, now: 1, deadline: 5, operation: .clear(0xff20_6080),
      canRead: { _ in false },
      submit: { gpu.submit($0, client: 3, context: 4, surface: 5, now: 1, deadline: 5) }))
    let clearRender = try await poll { gpu.pollRenders().first }
    XCTAssertEqual(clearRender.phase, .rendered)
    XCTAssertTrue(sourceLane.complete(clearRender.bytes))
    XCTAssertTrue(gpu.compose(
      output: 1, generation: 1, compositor: 7,
      placements: [HostedPlacement(client: 3, command: clear, x: 0, y: 0)]))
    let copy = try await poll { gpu.collect(output: 1) }
    XCTAssertEqual(copy.receipts.map(\.phase), [.released])
    XCTAssertTrue(sourceLane.complete(try XCTUnwrap(copy.receipts.first).bytes))
    XCTAssertTrue(gpu.finishPresentation(.discarded(try XCTUnwrap(copy.frame).id)))

    var destinationLane = MetalPresentationLane(destinationGrant)
    let blit = try XCTUnwrap(destinationLane.present(
      by: 3, epoch: 9, now: 10, deadline: 15, operation: .blit(5),
      canRead: { $0 == 5 },
      submit: {
        gpu.submit(
          $0, client: 3, context: 4, surface: 6, now: 10, deadline: 15, readable: [5])
      }))
    XCTAssertNotNil(blit)
    XCTAssertNil(sourceLane.present(
      by: 3, epoch: 9, now: 10, deadline: 15, operation: .clear(0xff00_0000),
      canRead: { _ in false },
      submit: { gpu.submit($0, client: 3, context: 4, surface: 5, now: 10, deadline: 15) }))

    let blitRender = try await poll { gpu.pollRenders().first }
    XCTAssertEqual(blitRender.surface, 6)
    XCTAssertEqual(blitRender.phase, .rendered)
    XCTAssertTrue(destinationLane.complete(blitRender.bytes))
    let rewrite = try XCTUnwrap(sourceLane.present(
      by: 3, epoch: 9, now: 20, deadline: 25, operation: .clear(0xff00_0000),
      canRead: { _ in false },
      submit: { gpu.submit($0, client: 3, context: 4, surface: 5, now: 20, deadline: 25) }))
    XCTAssertEqual(rewrite.surface, 5)
    let rewriteRender = try await poll { gpu.pollRenders().first }
    XCTAssertEqual(rewriteRender.surface, 5)
    XCTAssertEqual(rewriteRender.phase, .rendered)
    XCTAssertTrue(sourceLane.complete(rewriteRender.bytes))
    XCTAssertTrue(gpu.retireSurface(client: 3, context: 4, surface: 5, epoch: 9))
    XCTAssertTrue(gpu.retireSurface(client: 3, context: 4, surface: 6, epoch: 9))
    XCTAssertEqual(accounting.charged, 0)
  }

  @MainActor
  func testExpiredWorkIntervalIsRejectedByTrustedExecutionClock() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = Accounting()
    let clock = TestClock()
    let gpu = try XCTUnwrap(HostedMetalGPU(
      device: device, accounting: accounting, executionClock: { clock.now }))
    let sink = KernelFence()
    defer { sink.close() }
    let (grant, fence) = try XCTUnwrap(gpu.register(
      client: 3, context: 4, compositor: 7, epoch: 9, surface: 5, width: 1, height: 1,
      fence: sink))
    var lane = MetalPresentationLane(grant)
    var bytes: [UInt8] = []
    XCTAssertNil(lane.present(
      by: 3, epoch: 9, now: 1, deadline: 10, operation: .clear(0xff20_6080),
      canRead: { _ in false },
      submit: {
        bytes = Array($0)
        return .notSubmitted
      }))
    XCTAssertEqual(bytes.count, 64)

    clock.now = 10
    guard case .notSubmitted = gpu.submit(
      bytes, client: 3, context: 4, surface: 5, now: 1, deadline: 10)
    else {
      XCTFail("a command consumed at its deadline was admitted")
      return
    }
    XCTAssertTrue(gpu.pollRenders().isEmpty)
    XCTAssertEqual(fence.completedValue, 0)
    XCTAssertEqual(sink.value, 0)

    clock.now = 9
    guard case .accepted = gpu.submit(
      bytes, client: 3, context: 4, surface: 5, now: 1, deadline: 10)
    else {
      XCTFail("a provably unsubmitted command could not be retried before its deadline")
      return
    }
    let render = try await poll { gpu.pollRenders().first }
    XCTAssertEqual(render.phase, .rendered)
    XCTAssertEqual(fence.completedValue, 1)
    XCTAssertEqual(sink.value, 1)
    XCTAssertTrue(gpu.retireSurface(client: 3, context: 4, surface: 5, epoch: 9))
    XCTAssertEqual(accounting.charged, 0)
  }

  @MainActor
  func testLatchedCompositionBlocksRetirementUntilGenerationInvalidation() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = Accounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    let sink = KernelFence()
    defer { sink.close() }
    let (grant, _) = try XCTUnwrap(gpu.register(
      client: 3, context: 4, compositor: 7, epoch: 9, surface: 5, width: 8, height: 8, fence: sink))
    func mode(_ generation: UInt64) throws -> HostedOutputMode {
      try XCTUnwrap(
        HostedOutputMode(output: 1, generation: generation, width: 16, height: 16, scale: 1, refreshHz: 60))
    }
    XCTAssertTrue(gpu.configure(try mode(1), compositor: 7))
    var lane = MetalPresentationLane(grant)
    let command = try XCTUnwrap(lane.present(
      by: 3, epoch: 9, now: 1, deadline: 5, operation: .clear(0xff20_40a0),
      canRead: { _ in false },
      submit: { gpu.submit($0, client: 3, context: 4, surface: 5, now: 1, deadline: 5) }))
    let render = try await poll { gpu.pollRenders().first }
    XCTAssertEqual(render.phase, .rendered)
    XCTAssertTrue(lane.complete(render.bytes))
    XCTAssertTrue(gpu.compose(
      output: 1, generation: 1, compositor: 7,
      placements: [HostedPlacement(client: 3, command: command, x: 0, y: 0)]))
    let copy = try await poll { gpu.collect(output: 1) }
    XCTAssertTrue(lane.complete(try XCTUnwrap(copy.receipts.first).bytes))
    let frame = try XCTUnwrap(copy.frame)
    XCTAssertTrue(gpu.finishPresentation(.presented(frame.id, time: 1)))
    XCTAssertEqual(gpu.hit(output: 1, generation: 1, x: 0, y: 0)?.surface, 5)

    XCTAssertFalse(gpu.retireSurface(client: 3, context: 4, surface: 5, epoch: 9))
    XCTAssertGreaterThan(accounting.charged, 0)
    XCTAssertTrue(gpu.configure(try mode(2), compositor: 7))
    XCTAssertTrue(gpu.retireSurface(client: 3, context: 4, surface: 5, epoch: 9))
    XCTAssertEqual(accounting.charged, 0)
  }

  @MainActor
  func testOutputBackingRecyclesOnlyAfterReplacementLatch() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = Accounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    let sink = KernelFence()
    defer { sink.close() }
    let (grant, _) = try XCTUnwrap(gpu.register(
      client: 3, context: 4, compositor: 7, epoch: 9, surface: 5, width: 8, height: 8, fence: sink))
    let mode = try XCTUnwrap(
      HostedOutputMode(output: 1, generation: 1, width: 16, height: 16, scale: 1, refreshHz: 60))
    XCTAssertTrue(gpu.configure(mode, compositor: 7))
    var lane = MetalPresentationLane(grant)

    func present(_ index: UInt64, acknowledge: Bool = true) async throws -> HostedOutputFrame? {
      let now = index * 10
      let deadline = now + 5
      let command = try XCTUnwrap(lane.present(
        by: 3, epoch: 9, now: now, deadline: deadline, operation: .clear(0xff20_40a0),
        canRead: { _ in false },
        submit: { gpu.submit($0, client: 3, context: 4, surface: 5, now: now, deadline: deadline) }))
      let render = try await poll { gpu.pollRenders().first }
      XCTAssertEqual(render.phase, .rendered)
      XCTAssertTrue(lane.complete(render.bytes))
      XCTAssertTrue(gpu.compose(
        output: 1, generation: 1, compositor: 7,
        placements: [HostedPlacement(client: 3, command: command, x: 0, y: 0)]))
      let copy = try await poll { gpu.collect(output: 1) }
      XCTAssertEqual(copy.receipts.map(\.phase), [.released])
      XCTAssertTrue(lane.complete(try XCTUnwrap(copy.receipts.first).bytes))
      let frame = try XCTUnwrap(copy.frame)
      if acknowledge {
        XCTAssertTrue(gpu.finishPresentation(.presented(frame.id, time: Double(index))))
      }
      return frame
    }

    let firstFrame = try await present(1)
    let first = try XCTUnwrap(firstFrame)
    let secondFrame = try await present(2, acknowledge: false)
    let second = try XCTUnwrap(secondFrame)
    XCTAssertTrue(first.surface !== second.surface)
    let probeSink = KernelFence()
    defer { probeSink.close() }
    let (probeGrant, _) = try XCTUnwrap(gpu.register(
      client: 3, context: 4, compositor: 7, epoch: 9, surface: 6, width: 8, height: 8,
      fence: probeSink))
    var probe = MetalPresentationLane(probeGrant)
    let blockedCommand = try XCTUnwrap(probe.present(
      by: 3, epoch: 9, now: 30, deadline: 35, operation: .clear(0xff20_40a0),
      canRead: { _ in false },
      submit: { gpu.submit($0, client: 3, context: 4, surface: 6, now: 30, deadline: 35) }))
    let blockedRender = try await poll { gpu.pollRenders().first }
    XCTAssertEqual(blockedRender.phase, .rendered)
    XCTAssertTrue(probe.complete(blockedRender.bytes))
    XCTAssertFalse(gpu.compose(
      output: 1, generation: 1, compositor: 7,
      placements: [HostedPlacement(client: 3, command: blockedCommand, x: 0, y: 0)]))
    probe.revoke()
    XCTAssertTrue(gpu.retireSurface(client: 3, context: 4, surface: 6, epoch: 9))
    XCTAssertTrue(gpu.finishPresentation(.presented(second.id, time: 2)))
    let thirdFrame = try await present(4)
    let third = try XCTUnwrap(thirdFrame)
    XCTAssertTrue(first.surface === third.surface)
    let fourthFrame = try await present(5)
    let fourth = try XCTUnwrap(fourthFrame)
    XCTAssertTrue(second.surface === fourth.surface)
    withExtendedLifetime([first, second, third, fourth]) {}
  }

  @MainActor
  func testHostImportCopiesCPUBytesAndReleasesBeforePresentation() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = Accounting()
    accounting.admit = false
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    let backing = try XCTUnwrap(IOSurface(properties: [
      .width: 16, .height: 16, .bytesPerElement: 4, .pixelFormat: 0x42475241,
    ]))
    func fill(_ pixel: UInt32) {
      XCTAssertEqual(backing.lock(options: [], seed: nil), KERN_SUCCESS)
      for row in 0..<backing.height {
        for column in 0..<backing.width {
          backing.baseAddress.storeBytes(
            of: pixel, toByteOffset: row * backing.bytesPerRow + column * 4, as: UInt32.self)
        }
      }
      XCTAssertEqual(backing.unlock(options: [], seed: nil), KERN_SUCCESS)
    }

    fill(0xff38_ba52)
    func admit(_ epoch: UInt64) -> HostedImportedSurface? {
      gpu.importSurface(backing, client: 3, context: 4, compositor: 7, epoch: epoch, surface: 5)
    }
    let imported = try XCTUnwrap(admit(1))
    XCTAssertNil(gpu.importSurface(backing, client: 3, context: 4, compositor: 7, epoch: 1, surface: 6))
    XCTAssertEqual(accounting.charged, 0)
    XCTAssertFalse(gpu.retireSurface(client: 3, context: 4, surface: 5, epoch: 1))
    let mode = try XCTUnwrap(
      HostedOutputMode(output: 1, generation: 1, width: 32, height: 24, scale: 1, refreshHz: 60))
    XCTAssertTrue(gpu.configure(mode, compositor: 7))
    let other = try XCTUnwrap(
      HostedOutputMode(output: 2, generation: 1, width: 32, height: 24, scale: 1, refreshHz: 60))
    XCTAssertTrue(gpu.configure(other, compositor: 7))
    let placement = HostedImportedPlacement(surface: imported, x: -2, y: 3)
    XCTAssertFalse(gpu.compose(output: 1, generation: 2, compositor: 7, importedPlacements: [placement]))
    XCTAssertTrue(gpu.compose(output: 1, generation: 1, compositor: 7, importedPlacements: [placement]))
    XCTAssertFalse(gpu.compose(output: 2, generation: 1, compositor: 7, importedPlacements: [placement]))
    XCTAssertFalse(gpu.retireSurface(imported))

    let copy = try await poll { gpu.collect(output: 1) }
    XCTAssertTrue(copy.receipts.isEmpty)
    XCTAssertEqual(copy.importedReceipts.map(\.phase), [.released])
    XCTAssertTrue(copy.importedReceipts.first?.surface === imported)
    XCTAssertNil(gpu.collect(output: 1))
    XCTAssertTrue(gpu.retireSurface(imported))
    XCTAssertNil(admit(1))
    let replacement = try XCTUnwrap(admit(2))
    XCTAssertFalse(gpu.retireSurface(imported))
    XCTAssertFalse(gpu.compose(output: 2, generation: 1, compositor: 7, importedPlacements: [placement]))

    fill(0xff00_0000)
    let frame = try XCTUnwrap(copy.frame)
    XCTAssertNotEqual(frame.surface.surfaceID, backing.surfaceID)
    XCTAssertNil(gpu.importSurface(
      frame.surface, client: 3, context: 4, compositor: 7, epoch: 1, surface: 6),
      "a live scanout backing became an importable copy source")
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: mode.width, height: mode.height, mipmapped: false)
    descriptor.storageMode = .shared
    let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor, iosurface: frame.surface, plane: 0))
    func pixel(_ x: Int, _ y: Int) -> UInt32 {
      var value: UInt32 = 0
      texture.getBytes(&value, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
      return value
    }
    XCTAssertEqual(pixel(0, 2), 0xff00_0000)
    XCTAssertEqual(pixel(0, 3), 0xff38_ba52)
    XCTAssertEqual(pixel(13, 18), 0xff38_ba52)
    XCTAssertEqual(pixel(14, 18), 0xff00_0000)
    XCTAssertFalse(gpu.finishPresentation(.presented(frame.id, time: 0)))

    XCTAssertTrue(gpu.compose(output: 1, generation: 1, compositor: 7, importedPlacements: []))
    let emptyCopy = try await poll { gpu.collect(output: 1) }
    XCTAssertTrue(emptyCopy.receipts.isEmpty)
    XCTAssertTrue(emptyCopy.importedReceipts.isEmpty)
    let emptyFrame = try XCTUnwrap(emptyCopy.frame)
    XCTAssertTrue(emptyFrame.surface === frame.surface)
    let emptyTexture = try XCTUnwrap(device.makeTexture(
      descriptor: descriptor, iosurface: emptyFrame.surface, plane: 0))
    var emptyPixel: UInt32 = 0
    emptyTexture.getBytes(
      &emptyPixel, bytesPerRow: 4, from: MTLRegionMake2D(0, 3, 1, 1), mipmapLevel: 0)
    XCTAssertEqual(emptyPixel, 0xff00_0000)
    XCTAssertTrue(gpu.finishPresentation(.presented(emptyFrame.id, time: 1)))
    XCTAssertNil(gpu.importSurface(
      emptyFrame.surface, client: 3, context: 4, compositor: 7, epoch: 1, surface: 7),
      "a latched scanout backing became an importable copy source")

    let next = HostedImportedPlacement(surface: replacement, x: 0, y: 0)
    XCTAssertTrue(gpu.compose(output: 1, generation: 1, compositor: 7, importedPlacements: [next]))
    let newMode = try XCTUnwrap(
      HostedOutputMode(output: 1, generation: 2, width: 32, height: 24, scale: 1, refreshHz: 60))
    XCTAssertTrue(gpu.configure(newMode, compositor: 7))
    let drainedImport = try XCTUnwrap(gpu.importSurface(
      emptyFrame.surface, client: 3, context: 4, compositor: 7, epoch: 1, surface: 7),
      "a scanout backing whose generation retired stayed import-protected")
    XCTAssertTrue(gpu.retireSurface(drainedImport))
    let stale = try await poll { gpu.collect(output: 1) }
    XCTAssertNil(stale.frame)
    XCTAssertEqual(stale.importedReceipts.map(\.phase), [.released])
    XCTAssertTrue(gpu.retireSurface(replacement))
    XCTAssertEqual(accounting.charged, 0)
  }

  @MainActor
  private func poll<T>(_ body: () -> T?) async throws -> T {
    let end = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < end {
      if let result = body() { return result }
      try await Task.sleep(for: .milliseconds(2))
    }
    return try XCTUnwrap(nil as T?, "Metal operation timed out")
  }
}
#endif
