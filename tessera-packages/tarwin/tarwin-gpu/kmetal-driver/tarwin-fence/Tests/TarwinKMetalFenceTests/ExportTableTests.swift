import TarwinKMetal
import TarwinKMetalFence
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinGPU
import TarwinSyscall
import XCTest

/// The trap in front of a kernel provider, as in the fence tests.
private struct ExportProviderGate<P: CallProvider>: NativeGate {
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

private func exportDevices(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 5)) }

/// The kernel's side of one exported fence, behind the kernel's own
/// providers for the fence calls.
private final class ExportTimeline: FenceCallContext, FenceDriverCallContext, CallProvider {
  static let signal: UInt64 = 1 << 6
  static let wait: UInt64 = 1 << 7
  static let duplicate: UInt64 = 1 << 0
  var value: UInt64 = 0
  var made: [[UInt64]] = []
  var rights: [UInt64: UInt64] = [:]
  var nextDuplicate: UInt64 = 0x50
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
    guard let held = rights[name] else { return exportDevices(2) }
    guard held & (wait ? Self.wait : Self.signal) != 0 else { return exportDevices(4) }
    if lost { return exportDevices(70) }
    if wait {
      return target <= value ? CallResult() : exportDevices(26)
    }
    guard target > value else { return exportDevices(1) }
    value = target
    return CallResult()
  }

  func argumentCount(for number: UInt64) -> UInt32? {
    if number == TarwinSyscall.TarwinCall.handleDuplicate { return 2 }
    if number == TarwinSyscall.TarwinCall.handleClose { return 1 }
    return nil
  }
  func copyUserWords(from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>)
    -> Bool
  { false }
  func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let held = rights[words[0]] else { return exportDevices(2) }
    if number == TarwinSyscall.TarwinCall.handleClose {
      if refuseClose { return exportDevices(70) }
      rights.removeValue(forKey: words[0])
      return CallResult()
    }
    guard number == TarwinSyscall.TarwinCall.handleDuplicate else { return exportDevices(2) }
    guard held & Self.duplicate != 0, words[1] & ~held == 0 else { return exportDevices(4) }
    let name = nextDuplicate
    nextDuplicate += 1
    rights[name] = words[1]
    return CallResult(first: name)
  }
}

private typealias ExportKernel = CallProviderRouter<
  CallProviderRouter<FenceCalls<ExportTimeline>, FenceDriverCalls<ExportTimeline>>, ExportTimeline
>
private typealias ExportGate = ExportProviderGate<ExportKernel>
private typealias ExportFence = KMetalTarwinFence<ExportGate>

private func exportTessera(_ timeline: ExportTimeline, _ isa: CallISA) -> LibTessera<ExportGate> {
  LibTessera(
    gate: ExportProviderGate(
      isa: isa,
      provider: CallProviderRouter(
        first: CallProviderRouter(
          first: FenceCalls(timeline), second: FenceDriverCalls(timeline)),
        second: timeline)))
}

/// The export table driving real Tarwin fences through the kernel's fence
/// providers: initial values, monotonic publication, drain-gated unbinding
/// and the positive exactly-once close of the driver's signaling handle.
final class KMetalDriverEventExportTableTests: XCTestCase {
  private func withExports(
    _ isa: CallISA,
    _ body: (
      inout KMetalDriverEventTable, inout KMetalDriverEventFenceTable<ExportFence>,
      UnsafeMutableBufferPointer<KMetalDriverEventFenceSlot<ExportFence>>
    ) throws -> Void
  ) {
    var eventSlots = [KMetalDriverEventSlot](repeating: KMetalDriverEventSlot(), count: 2)
    var listenerSlots = [KMetalEventListenerSlot](repeating: KMetalEventListenerSlot(), count: 1)
    var fenceSlots = [KMetalDriverEventFenceSlot<ExportFence>](
      repeating: KMetalDriverEventFenceSlot<ExportFence>(), count: 2)
    eventSlots.withUnsafeMutableBufferPointer { eventSlots in
      listenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
        fenceSlots.withUnsafeMutableBufferPointer { fenceSlots in
          guard var events = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots),
            var exports = KMetalDriverEventFenceTable(slots: fenceSlots, events: events)
          else { return XCTFail("export tables rejected pristine storage") }
          do {
            try body(&events, &exports, fenceSlots)
          } catch {
            XCTFail("export composition threw \(error)")
          }
        }
      }
    }
  }

  func testExportCompositionOverRealKernelFenceProviders() {
    for isa in [CallISA.aarch64, .x64, .rv64] {
      withExports(isa) { events, exports, _ in
        guard let event = events.create() else { return XCTFail() }
        XCTAssertEqual(events.signal(event, value: 4, fire: { _ in }), .advanced)

        var timelines: [ExportTimeline] = []
        var nextObject: UInt64 = 0x41
        let makeFence: (UInt64) -> ExportFence? = { initial in
          let timeline = ExportTimeline()
          timelines.append(timeline)
          let slot = nextObject
          nextObject += 2
          return try? KMetalTarwinFence(
            tessera: exportTessera(timeline, isa), slot: Handle(raw: slot),
            memory: Handle(raw: slot + 1), offset: 32, initialValue: initial)
        }

        // Binding makes the fence at the event's exact current value: no
        // advancement the event already reached is re-signaled, and none is
        // missed.
        XCTAssertEqual(exports.bind(event, events: &events, makeFence: makeFence), .bound)
        XCTAssertEqual(timelines.count, 1)
        XCTAssertEqual(timelines[0].made, [[0x41, 0x42, 32, 4]])

        // The client handle is a rights-reduced duplicate of the one kernel
        // object the binding owns.
        var client = Handle.invalid
        var exportFailed = false
        _ = exports.withFence(timelineIdentity: event.timelineIdentity, events: events) { fence in
          do {
            client = try fence.export(rights: .wait)
          } catch {
            exportFailed = true
          }
        }
        XCTAssertFalse(exportFailed)
        XCTAssertEqual(timelines[0].rights[client.raw], ExportTimeline.wait)
        var clientTessera = exportTessera(timelines[0], isa)
        XCTAssertThrowsError(try clientTessera.fenceSignal(client, value: 5))
        XCTAssertThrowsError(try clientTessera.fenceWait(client, value: 5))

        // One combined CPU-write signal operation advances the event and
        // publishes the same advancement to the kernel fence. A listener
        // fired by that operation observes the fence value already visible:
        // the export is the same timeline, never a second edge behind event
        // notification.
        guard case .registered = events.notify(event, target: 5)
        else { return XCTFail("listener registration failed") }
        var fenceValuesAtListener: [UInt64] = []
        let signaled = exports.signal(
          timelineIdentity: event.timelineIdentity, value: 5, events: &events,
          fire: { notification in
            XCTAssertEqual(notification.value, 5)
            fenceValuesAtListener.append(timelines[0].value)
          })
        XCTAssertEqual(signaled.event, .advanced)
        XCTAssertEqual(signaled.fence, .advanced)
        XCTAssertEqual(timelines[0].value, 5)
        XCTAssertEqual(fenceValuesAtListener, [5])
        XCTAssertNoThrow(try clientTessera.fenceWait(client, value: 5))
        XCTAssertEqual(
          exports.publish(
            timelineIdentity: event.timelineIdentity, value: 5, events: events),
          .alreadyReached)
        XCTAssertEqual(exports.publish(event, value: 6, events: events), .unreachedValue)
        XCTAssertEqual(timelines[0].value, 5)

        // A refused close leaves the binding, the driver handle and the
        // event pin exactly live for retry.
        XCTAssertTrue(events.close(event))
        timelines[0].refuseClose = true
        XCTAssertFalse(exports.unbind(event, events: &events, close: {
          (try? $0.close()) != nil
        }))
        XCTAssertTrue(exports.exported(event, events: events))
        XCTAssertEqual(events.state(of: event)?.uses, 1)
        XCTAssertNotNil(timelines[0].rights[0x40])

        // The positive close consumes the driver reference exactly once.
        // The wait-only duplicate keeps the kernel timeline alive, so a
        // client wait on the final value is still served after unbinding.
        timelines[0].refuseClose = false
        XCTAssertTrue(
          exports.unbind(timelineIdentity: event.timelineIdentity, events: &events, close: {
            (try? $0.close()) != nil
          }))
        XCTAssertNil(timelines[0].rights[0x40], "the driver reference remained open")
        XCTAssertNotNil(timelines[0].rights[client.raw])
        XCTAssertEqual(events.state(of: event)?.uses, 0)
        XCTAssertEqual(exports.count, 0)
        XCTAssertNoThrow(try clientTessera.fenceWait(client, value: 5))

        // Closing the driver's handle does not make a second export of this
        // same closed event generation a first export. No kernel fence-create
        // call runs behind the duplicates already issued.
        XCTAssertEqual(exports.bind(event, events: &events, makeFence: makeFence), .alreadyExported)
        XCTAssertEqual(timelines.count, 1)
        XCTAssertEqual(timelines[0].made.count, 1)
        XCTAssertTrue(events.retire(event, drained: { true }))
      }
    }
  }

  func testKernelDeviceSlotLossAllowsExportDrainWithoutAFinalSignal() {
    for isa in [CallISA.aarch64, .x64, .rv64] {
      withExports(isa) { events, exports, _ in
        guard let event = events.create() else { return XCTFail() }
        var timelines: [ExportTimeline] = []
        let makeFence: (UInt64) -> ExportFence? = { initial in
          let timeline = ExportTimeline()
          timelines.append(timeline)
          return try? KMetalTarwinFence(
            tessera: exportTessera(timeline, isa), slot: Handle(raw: 0x71),
            memory: Handle(raw: 0x72), offset: 16, initialValue: initial)
        }
        XCTAssertEqual(exports.bind(event, events: &events, makeFence: makeFence), .bound)

        // The event advances through a device-completion path whose export
        // publication has not yet run, then the device slot is revoked before
        // that completion can finish. An initial value of zero is already a
        // reached final value, so the advancement is necessary to test loss
        // rather than ordinary positive drain.
        XCTAssertEqual(events.signal(event, value: 3, fire: { _ in }), .advanced)
        XCTAssertTrue(events.close(event))
        XCTAssertFalse(exports.unbind(event, events: &events, close: {
          (try? $0.close()) != nil
        }))
        timelines[0].lost = true
        XCTAssertTrue(
          exports.disconnect(timelineIdentity: event.timelineIdentity, events: events))
        XCTAssertEqual(events.signaledValue(of: event), 3)
        XCTAssertEqual(timelines[0].value, 0, "loss fabricated a positive fence signal")
        XCTAssertTrue(
          exports.unbind(timelineIdentity: event.timelineIdentity, events: &events, close: {
            (try? $0.close()) != nil
          }))
        XCTAssertEqual(events.state(of: event)?.uses, 0)
        XCTAssertTrue(events.retire(event, drained: { true }))
      }
    }
  }

  func testKernelFenceLossIsTerminalForTheBinding() {
    for isa in [CallISA.aarch64, .x64, .rv64] {
      withExports(isa) { events, exports, _ in
        guard let event = events.create() else { return XCTFail() }
        var timelines: [ExportTimeline] = []
        let makeFence: (UInt64) -> ExportFence? = { initial in
          let timeline = ExportTimeline()
          timelines.append(timeline)
          return try? KMetalTarwinFence(
            tessera: exportTessera(timeline, isa), slot: Handle(raw: 0x61),
            memory: Handle(raw: 0x62), offset: 8, initialValue: initial)
        }
        XCTAssertEqual(exports.bind(event, events: &events, makeFence: makeFence), .bound)

        XCTAssertEqual(exports.signal(event, value: 2, events: &events, fire: { _ in }).fence, .advanced)
        timelines[0].lost = true
        XCTAssertEqual(
          exports.signal(event, value: 3, events: &events, fire: { _ in }).fence, .fenceLost)
        XCTAssertEqual(events.signaledValue(of: event), 3, "fence loss never holds the event back")
        XCTAssertEqual(
          exports.signal(event, value: 4, events: &events, fire: { _ in }).fence, .fenceLost)
        XCTAssertEqual(timelines[0].value, 2, "a lost fence was signaled again")
        XCTAssertEqual(exports.state(of: event, events: events)?.lost, true)

        // Tarwin has ended every wait on the lost fence with device loss,
        // so the export may close without the final value ever having been
        // accepted as a positive signal.
        XCTAssertTrue(events.close(event))
        XCTAssertTrue(exports.unbind(event, events: &events, close: {
          (try? $0.close()) != nil
        }))
        XCTAssertEqual(events.state(of: event)?.uses, 0)
        XCTAssertTrue(events.retire(event, drained: { true }))
      }
    }
  }
}
