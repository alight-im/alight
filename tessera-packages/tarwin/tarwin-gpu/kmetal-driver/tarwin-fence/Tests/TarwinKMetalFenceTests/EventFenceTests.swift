import TarwinKMetal
import TarwinKMetalFence
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinGPU
import TarwinSyscall
import XCTest

/// The trap in front of a kernel provider.
private struct ProviderGate<P: CallProvider>: NativeGate {
  let isa: CallISA
  var provider: P
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: 0x1000..<0x1_0000_0000, number: number, registers: registers,
        scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private func devices(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 5)) }

/// The kernel's side of one fence, behind the kernel's own providers for
/// the fence calls: handles with rights over one timeline.
private final class Timeline: FenceCallContext, FenceDriverCallContext, CallProvider {
  static let signal: UInt64 = 1 << 6
  static let wait: UInt64 = 1 << 7
  static let duplicate: UInt64 = 1 << 0
  var value: UInt64 = 0
  var made: [[UInt64]] = []
  var rights: [UInt64: UInt64] = [:]
  var nextDuplicate: UInt64 = 0x50
  var waits: [UInt64] = []
  var lost = false
  var refuseClose = false

  func createFence(slot: UInt64, memory: UInt64, offset: UInt64, initial: UInt64) -> CallResult {
    made.append([slot, memory, offset, initial])
    value = initial
    rights[0x40] = Self.signal | Self.wait | Self.duplicate
    return CallResult(first: 0x40)
  }
  func setCompletionThread(slot: UInt64, register: Bool) -> CallResult { CallResult() }
  func fenceCall(wait: Bool, name: UInt64, value target: UInt64) -> CallResult {
    guard let held = rights[name] else { return devices(2) }
    guard held & (wait ? Self.wait : Self.signal) != 0 else { return devices(4) }
    if lost { return devices(70) }
    if wait {
      waits.append(target)
      return target <= value ? CallResult() : devices(26)
    }
    guard target > value else { return devices(1) }
    value = target
    return CallResult()
  }

  // `Handle.duplicate` and `Handle.close`, as far as rights go.
  func argumentCount(for number: UInt64) -> UInt32? {
    if number == TarwinSyscall.TarwinCall.handleDuplicate { return 2 }
    if number == TarwinSyscall.TarwinCall.handleClose { return 1 }
    return nil
  }
  func copyUserWords(from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>)
    -> Bool
  { false }
  func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let held = rights[words[0]] else { return devices(2) }
    if number == TarwinSyscall.TarwinCall.handleClose {
      if refuseClose { return devices(70) }
      rights.removeValue(forKey: words[0])
      return CallResult()
    }
    guard number == TarwinSyscall.TarwinCall.handleDuplicate else { return devices(2) }
    guard held & Self.duplicate != 0, words[1] & ~held == 0 else { return devices(4) }
    let name = nextDuplicate
    nextDuplicate += 1
    rights[name] = words[1]
    return CallResult(first: name)
  }
}

private struct Frames: KMetalPresentationBackend {
  var width: UInt32 { 4 }
  var height: UInt32 { 4 }
  var events: [KMetalBackendEvent] = []
  var serial: UInt64 = 0
  mutating func submit(
    process: UInt64, epoch: UInt64, now: UInt64, deadline: UInt64, source: KMetalBackendSource
  ) -> KMetalBackendSubmission {
    serial += 1
    return .accepted(serial: serial)
  }
  mutating func poll() -> KMetalBackendEvent { events.isEmpty ? .none : events.removeFirst() }
  mutating func revoke() {}
}

private typealias Kernel = CallProviderRouter<
  CallProviderRouter<FenceCalls<Timeline>, FenceDriverCalls<Timeline>>, Timeline
>

final class KMetalTarwinFenceTests: XCTestCase {
  private func tessera(_ timeline: Timeline, _ isa: CallISA) -> LibTessera<ProviderGate<Kernel>> {
    LibTessera(
      gate: ProviderGate(
        isa: isa,
        provider: CallProviderRouter(
          first: CallProviderRouter(
            first: FenceCalls(timeline), second: FenceDriverCalls(timeline)),
          second: timeline)))
  }

  func testAQueuesCompletionsReachTheKernelsFenceThroughLibTessera() throws {
    for isa in [CallISA.aarch64, .x64, .rv64] {
      let timeline = Timeline()
      var fence = try KMetalTarwinFence(
        tessera: tessera(timeline, isa), slot: Handle(raw: 0x21), memory: Handle(raw: 0x22),
        offset: 16, initialValue: 300)
      XCTAssertEqual(timeline.made, [[0x21, 0x22, 16, 300]])

      // Export reduces rights and cannot add one.
      let waitOnly = try fence.export(rights: .wait)
      XCTAssertEqual(timeline.rights[waitOnly.raw], Timeline.wait)
      var client = tessera(timeline, isa)
      XCTAssertThrowsError(try client.fenceSignal(waitOnly, value: 301))
      XCTAssertThrowsError(try client.handleDuplicate(waitOnly, rights: [.wait, .signal]))

      var slots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 2)
      try slots.withUnsafeMutableBufferPointer { slots in
        guard var textures = KMetalTextureTable(slots: slots),
          let context = KMetalContext(
            process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.render),
          var queue = KMetalPresentationQueue(
            context: context, exporting: KMetalExportedPresentation(base: Frames(), fence: fence))
        else { return XCTFail("queue rejected") }
        guard
          case .submitted(let frame) = queue.present(
            .clear(1), deadline: 9, now: 1, context: context, textures: &textures)
        else { return XCTFail() }
        XCTAssertGreaterThan(frame.signalValue, 300)
        // Nothing has completed: the client's wait is not served.
        XCTAssertThrowsError(try client.fenceWait(waitOnly, value: frame.signalValue))
        XCTAssertEqual(timeline.value, 300)
        queue.withBackend { $0.withBase { $0.events = [.rendered(serial: frame.serial)] } }
        XCTAssertEqual(
          queue.poll(now: 2, textures: &textures), .gpuCompleted(frame, late: false))
        XCTAssertEqual(timeline.value, frame.signalValue)
        try client.fenceWait(waitOnly, value: frame.signalValue)

        // The device goes: the kernel refuses the signal and the queue
        // stops sending them.
        queue.withBackend { $0.withBase { $0.events = [.released(serial: frame.serial)] } }
        _ = queue.poll(now: 3, textures: &textures)
        guard
          case .submitted(let next) = queue.present(
            .clear(2), deadline: 9, now: 4, context: context, textures: &textures)
        else { return XCTFail() }
        timeline.lost = true
        XCTAssertEqual(queue.epochEnded(textures: &textures), .failed(next))
        XCTAssertTrue(queue.withBackend { $0.fenceLost })
        XCTAssertEqual(timeline.value, frame.signalValue)
      }
    }
  }
  func testClosingTheDriverFenceIsPositiveAndExactlyOnce() throws {
    for isa in [CallISA.aarch64, .x64, .rv64] {
      let timeline = Timeline()
      var tessera = tessera(timeline, isa)
      var fence = try KMetalTarwinFence(
        tessera: tessera, slot: Handle(raw: 0x31), memory: Handle(raw: 0x32),
        offset: 24, initialValue: 900)
      let driverHandle = fence.handle
      let client = try fence.export(rights: .wait)
      XCTAssertTrue(timeline.rights[driverHandle.raw] != nil)
      XCTAssertTrue(timeline.rights[client.raw] != nil)

      timeline.refuseClose = true
      XCTAssertThrowsError(try fence.close())
      XCTAssertEqual(fence.handle, driverHandle, "a refused close consumed the retryable handle")
      XCTAssertTrue(timeline.rights[driverHandle.raw] != nil)
      timeline.refuseClose = false

      try fence.close()
      XCTAssertEqual(fence.handle, .invalid)
      XCTAssertNil(timeline.rights[driverHandle.raw], "the driver reference remained open")
      XCTAssertTrue(timeline.rights[client.raw] != nil, "an exported duplicate was closed with it")
      try tessera.fenceWait(client, value: 900)
      XCTAssertFalse(fence.signal(901), "a closed driver reference signaled again")
      XCTAssertThrowsError(try fence.close(), "close was consumable twice")
      XCTAssertThrowsError(try tessera.handleDuplicate(client, rights: [.wait, .signal]),
        "the wait-only duplicate outliving the driver reference did not gain rights")
    }
  }

}
