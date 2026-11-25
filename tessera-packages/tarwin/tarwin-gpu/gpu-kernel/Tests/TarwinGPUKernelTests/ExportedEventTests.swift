import TarwinKMetal
import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinGPU
import TarwinGPUKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// The fence of an exported KMetal event as the driver's completion handling
/// holds it: the kernel's `Fence.signal`, by its call number.
private struct KernelEventFence: KMetalEventFence {
  var calls: FenceCalls<Fences>
  let name: UInt64
  mutating func signal(_ value: UInt64) -> Bool {
    calls.call(TarwinCall.fenceSignal, [name, value]).status == 0
  }
}

/// A family backend that reports what the test tells it the device did.
private final class Device {
  var events: [KMetalBackendEvent] = []
  var serial: UInt64 = 0
}
private struct DeviceBackend: KMetalPresentationBackend {
  let device: Device
  var width: UInt32 { 4 }
  var height: UInt32 { 4 }
  mutating func submit(
    process: UInt64, epoch: UInt64, now: UInt64, deadline: UInt64, source: KMetalBackendSource
  ) -> KMetalBackendSubmission {
    device.serial += 1
    return .accepted(serial: device.serial)
  }
  mutating func poll() -> KMetalBackendEvent {
    device.events.isEmpty ? .none : device.events.removeFirst()
  }
  mutating func revoke() {}
}

private typealias Queue = KMetalPresentationQueue<
  KMetalExportedPresentation<DeviceBackend, KernelEventFence>
>

/// KMetal's shared event exported as a Tarwin fence (Ember.md sections 11 and
/// 12 over Tarwin section 22.2): the queue's completions are the only thing
/// that moves the fence a client in another process waits on.
final class ExportedEventTests: XCTestCase {
  /// A driver with a fence at `initial` over word 1 of its memory, a client
  /// process holding the fence with Wait alone, and a queue exporting its
  /// event through the fence.
  private func rig(
    initial: UInt64 = 0,
    _ body: (
      Host, inout FenceKernel, _ slot: UInt64, _ word: () -> UInt64, _ client: @escaping (UInt64) -> Running<UInt64>,
      inout Queue, inout KMetalTextureTable, borrowing KMetalContext, Device
    ) -> Void
  ) {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    var driver = FenceKernel(host, host.process(handles: 32))
    driver.installRoots()
    let slot = driver.slot(host.node(1))
    let memory = driver.memory(words: 4)
    let made = driver.createFence(slot: slot, memory: memory.name, offset: 8, initial: initial)
    XCTAssertEqual(made.status, 0)
    let reduced = driver.call(
      TarwinCall.handleDuplicate, [made.first, TarwinRights.wait | TarwinRights.transfer])
    XCTAssertEqual(reduced.status, 0)
    // The transfer itself is IPC's; the launcher's install stands in for it.
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = driver.fences.calls.withObject(named: reduced.first, need: 0) { header = $0 }
    let clientProcess = host.process(handles: 8)
    var client = FenceKernel(host, clientProcess, thread: 1)
    let theirs = client.install(header!, rights: TarwinRights.wait)
    XCTAssertNotEqual(theirs, 0)
    // Export never expands rights: the client cannot signal.
    XCTAssertEqual(client.signal(theirs, initial + 1), status(4))

    let device = Device()
    let fence = KernelEventFence(calls: driver.fenceCalls, name: made.first)
    var slots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 2)
    slots.withUnsafeMutableBufferPointer { slots in
      guard var textures = KMetalTextureTable(slots: slots),
        let context = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.render),
        var queue = Queue(
          context: context,
          exporting: KMetalExportedPresentation(
            base: DeviceBackend(device: device), fence: fence, value: initial))
      else { return XCTFail("queue rejected") }
      body(
        host, &driver, slot, { host.word(memory.object, 1) },
        { value in
          Running { () -> UInt64 in
            var waiter = FenceKernel(host, clientProcess, thread: 1)
            return waiter.wait(theirs, value)
          }
        }, &queue, &textures, context, device)
    }
  }

  func testAClientOfTheExportedFenceWakesOnExactlyTheFramesCompletion() {
    rig(initial: 500) { host, _, _, word, client, queue, textures, context, device in
      guard
        case .submitted(let frame) = queue.present(
          .clear(1), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      let waiter = client(frame.signalValue)
      waitUntil { host.isBlocked(1) }
      // Submitting and polling an empty completion ring move nothing.
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .none)
      usleep(2000)
      XCTAssertTrue(host.isBlocked(1), "the waiter woke before the frame completed")
      XCTAssertEqual(word(), 500)

      device.events = [.rendered(serial: frame.serial)]
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .gpuCompleted(frame, late: false))
      XCTAssertEqual(waiter.result(), 0)
      // One timeline: the client's event, the fence, and the word a device
      // reads.
      XCTAssertEqual(word(), frame.signalValue)
      XCTAssertEqual(queue.event.value, frame.signalValue)

      // The next frame's value is not reached by the compositor's release
      // of this one.
      device.events = [.released(serial: frame.serial)]
      XCTAssertEqual(queue.poll(now: 3, textures: &textures), .released(frame))
      XCTAssertEqual(word(), frame.signalValue)
      guard
        case .submitted(let next) = queue.present(
          .clear(2), deadline: 9, now: 4, context: context, textures: &textures)
      else { return XCTFail() }
      let second = client(next.signalValue)
      waitUntil { host.isBlocked(1) }
      device.events = [.rendered(serial: next.serial)]
      XCTAssertEqual(queue.poll(now: 5, textures: &textures), .gpuCompleted(next, late: false))
      XCTAssertEqual(second.result(), 0)
      XCTAssertEqual(word(), next.signalValue)
    }
  }

  func testAFailedFrameDoesNotLeaveTheClientWaiting() {
    for end in 0..<2 {
      rig { host, _, _, word, client, queue, textures, context, device in
        guard
          case .submitted(let frame) = queue.present(
            .clear(1), deadline: 9, now: 1, context: context, textures: &textures)
        else { return XCTFail() }
        let waiter = client(frame.signalValue)
        waitUntil { host.isBlocked(1) }
        if end == 0 {
          device.events = [.failed(serial: frame.serial)]
          XCTAssertEqual(queue.poll(now: 2, textures: &textures), .failed(frame))
        } else {
          // Reset or teardown: the epoch ends with the frame in flight.
          XCTAssertEqual(queue.epochEnded(textures: &textures), .failed(frame))
        }
        XCTAssertEqual(waiter.result(), 0)
        XCTAssertEqual(word(), frame.signalValue)
        XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
      }
    }
  }

  func testWhenTheDeviceGoesTheKernelEndsTheWaitAndTheFenceTakesNoMore() {
    rig { host, driver, slot, word, client, queue, textures, context, device in
      guard
        case .submitted(let frame) = queue.present(
          .clear(1), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      let waiter = client(frame.signalValue)
      waitUntil { host.isBlocked(1) }
      driver.close(slot)
      host.settleAll()
      XCTAssertEqual(waiter.result(), status(70))
      // The queue's own end of the frame finds the fence gone and stops
      // signaling it; the client's view of the event still ends.
      XCTAssertEqual(queue.epochEnded(textures: &textures), .failed(frame))
      XCTAssertTrue(queue.withBackend { $0.fenceLost })
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
      XCTAssertEqual(word(), 0)
    }
  }
}
