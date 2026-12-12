import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinStreamKernel
import TarwinSyscall
import XCTest

/// LibTessera error codes the stream calls answer.
private enum Code {
  static let invalidArgument: UInt32 = 1
  static let wrongType: UInt32 = 3
  static let accessDenied: UInt32 = 4
  static let outOfRange: UInt32 = 6
  static let badState: UInt32 = 23
  static let cancelled: UInt32 = 26
  static let peerClosed: UInt32 = 27
  static let outOfMemory: UInt32 = 30
  static let deviceLost: UInt32 = 70
  static let formatUnsupported: UInt32 = 72
  static let overrun: UInt32 = 73
  static let underrun: UInt32 = 74
}
private let slotEvent: UInt32 = 1
private let stateEvent: UInt32 = 2
private let flushEvent: UInt32 = 4
private let reconfigureEvent: UInt32 = 5

final class StreamTests: XCTestCase {
  /// An input stream's buffer travels client → device → client, and the
  /// completion says which slot was filled, when, and with how much.
  func testASlotTravelsToTheDeviceAndBack() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream()
    XCTAssertNotEqual(stream.device, stream.client)

    let key = caller.enqueue(stream.client, 2)
    // Nothing reaches the device before the stream runs.
    XCTAssertNil(caller.next(stream.device))
    let started = caller.submit(TarwinCall.streamStart, [stream.client])
    // A stream's completions come in the order its operations were
    // submitted: the start's follows the slot's.
    XCTAssertNil(caller.take())
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    let event = caller.next(stream.device)
    XCTAssertEqual(event?.kind, slotEvent)
    XCTAssertEqual(event?.slot, 2)
    XCTAssertNil(caller.next(stream.device))
    XCTAssertNil(caller.take())

    XCTAssertEqual(caller.complete(stream.device, 2, timestamp: 777, length: 480), 0)
    let done = caller.take()
    XCTAssertEqual(done?.key, key)
    XCTAssertEqual(done?.error, 0)
    XCTAssertEqual(done?.result0, 2)
    XCTAssertEqual(done?.result1, 777)
    XCTAssertEqual(done?.aux, 480)
    XCTAssertEqual(caller.take()?.key, started)
    XCTAssertNil(caller.take())
  }

  /// The kernel decides who holds a slot: neither end can act on one that
  /// is in the other's hands.
  func testOnlyTheHolderOfASlotCanPassItOn() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream()
    _ = caller.submit(TarwinCall.streamStart, [stream.client])
    // The device cannot return what it was never handed.
    XCTAssertEqual(caller.complete(stream.device, 1), Code.badState)
    caller.enqueue(stream.client, 1)
    XCTAssertEqual(caller.complete(stream.device, 1), Code.badState)
    // The client cannot enqueue a slot twice.
    let packet = caller.put([0, 0, 0, 0], at: 512)
    XCTAssertEqual(
      caller.code(TarwinCall.streamEnqueue, [stream.client, 1, packet, caller.port, 9]),
      Code.badState)
    XCTAssertEqual(
      caller.code(TarwinCall.streamEnqueue, [stream.client, 4, packet, caller.port, 9]),
      Code.outOfRange)
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertEqual(caller.next(stream.device)?.slot, 1)
    XCTAssertEqual(
      caller.code(TarwinCall.streamEnqueue, [stream.client, 1, packet, caller.port, 9]),
      Code.badState)
    XCTAssertEqual(caller.complete(stream.device, 1), 0)
    // Returned once, not twice.
    XCTAssertEqual(caller.complete(stream.device, 1), Code.badState)
    // In the client's hands again.
    caller.enqueue(stream.client, 1)
  }

  /// Each end's handle carries only its own end's authority, and the
  /// rights on it gate the calls.
  func testEndsAndRightsAreEnforced() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(class: Device.audioOutput)
    let packet = caller.put([0, 0, 0, 0], at: 512)
    // The device end is not a client end, nor the reverse.
    XCTAssertEqual(
      caller.code(TarwinCall.streamStart, [stream.device, caller.port, 1]), Code.accessDenied)
    XCTAssertEqual(
      caller.code(TarwinCall.streamEnqueue, [stream.device, 0, packet, caller.port, 1]),
      Code.accessDenied)
    XCTAssertEqual(
      caller.code(TarwinCall.streamNext, [stream.client, caller.address(1024)]), Code.accessDenied)
    XCTAssertEqual(caller.complete(stream.client, 0), Code.accessDenied)
    XCTAssertEqual(caller.code(TarwinCall.streamNext, [caller.port, caller.address(1024)]), Code.wrongType)

    // A client handle without WRITE can neither start an output stream nor
    // feed it.
    let weak = caller.call(
      TarwinCall.handleDuplicate, [stream.client, TarwinRights.read | TarwinRights.inspect]
    ).first
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [weak, caller.port, 1]), Code.accessDenied)
    XCTAssertEqual(
      caller.code(TarwinCall.streamEnqueue, [weak, 0, packet, caller.port, 1]), Code.accessDenied)
    XCTAssertEqual(
      caller.code(TarwinCall.streamReconfigure, [weak, packet, caller.port, 1]), Code.accessDenied)
    // A device handle without WRITE can watch but not return slots.
    let watcher = caller.call(TarwinCall.handleDuplicate, [stream.device, TarwinRights.read]).first
    XCTAssertEqual(caller.complete(watcher, 0), Code.accessDenied)
    XCTAssertEqual(caller.code(TarwinCall.streamLost, [watcher, 1, 0]), Code.accessDenied)
    XCTAssertNil(caller.take())
  }

  /// `Stream.buffer` hands the client the ring's Memory: writable for an
  /// output stream, read-only for an input stream.
  func testBufferHandsOutTheRingMemoryWithTheDirectionsRights() {
    let host = Host()
    var caller = Caller(host)
    for (deviceClass, writable) in [(Device.audioInput, false), (Device.audioOutput, true)] {
      let stream = caller.stream(class: deviceClass)
      let result = caller.call(TarwinCall.streamBuffer, [stream.client, 3])
      XCTAssertEqual(result.status, 0)
      // The handle names a Memory with MAP, and WRITE only when the client
      // fills the buffers.
      XCTAssertTrue(caller.holds(result.first, TarwinKind.memory, TarwinRights.map | TarwinRights.read))
      XCTAssertEqual(caller.holds(result.first, TarwinKind.memory, TarwinRights.write), writable)
      // It is the slot's Memory, not the client's to hand on.
      XCTAssertFalse(caller.holds(result.first, TarwinKind.memory, TarwinRights.transfer))
      XCTAssertFalse(caller.holds(result.first, TarwinKind.memory, TarwinRights.duplicate))
      XCTAssertEqual(caller.code(TarwinCall.streamBuffer, [stream.client, 4]), Code.outOfRange)
      XCTAssertEqual(caller.code(TarwinCall.streamBuffer, [stream.device, 0]), Code.accessDenied)
    }
  }

  /// Stop returns every enqueued slot with `Cancelled`, then completes:
  /// once the device has let go of the slots it holds, so that a completed
  /// stop means the device touches no buffer any more.
  func testStopCancelsEveryEnqueuedSlot() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream()
    _ = caller.submit(TarwinCall.streamStart, [stream.client])
    _ = caller.take()
    let first = caller.enqueue(stream.client, 0)
    let second = caller.enqueue(stream.client, 1)
    let third = caller.enqueue(stream.client, 2)
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertEqual(caller.next(stream.device)?.slot, 0)

    let stopped = caller.submit(TarwinCall.streamStop, [stream.client])
    // The device learns of the stop and is handed nothing more.
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertNil(caller.next(stream.device))
    XCTAssertNil(caller.take())
    XCTAssertEqual(caller.complete(stream.device, 0, timestamp: 5, length: 9), 0)
    var seen: [UInt64: Completion] = [:]
    var order: [UInt64] = []
    while let done = caller.take() {
      seen[done.key] = done
      order.append(done.key)
    }
    XCTAssertEqual(order, [first, second, third, stopped])
    XCTAssertEqual(seen[first]?.error, Code.cancelled)
    XCTAssertEqual(seen[second]?.error, Code.cancelled)
    XCTAssertEqual(seen[third]?.error, Code.cancelled)
    XCTAssertEqual(seen[stopped]?.error, 0)
    // The slot index of a failed completion is in its detail.
    XCTAssertEqual(seen[third]?.detail, 2)


    // A slot enqueued while stopped waits for the next start.
    let again = caller.enqueue(stream.client, 1)
    XCTAssertNil(caller.next(stream.device))
    _ = caller.submit(TarwinCall.streamStart, [stream.client])
    _ = caller.take()
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertEqual(caller.next(stream.device)?.slot, 1)
    XCTAssertEqual(caller.complete(stream.device, 1), 0)
    XCTAssertEqual(caller.take()?.key, again)
  }

  /// Start and stop are state changes: repeating one is refused.
  func testStartAndStopFollowTheState() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream()
    XCTAssertEqual(caller.code(TarwinCall.streamStop, [stream.client, 0, 0]), Code.badState)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), Code.badState)
    XCTAssertEqual(caller.code(TarwinCall.streamStop, [stream.client, 0, 0]), 0)
    XCTAssertEqual(caller.code(TarwinCall.streamStop, [stream.client, 0, 0]), Code.badState)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    // A synchronous form posts nothing.
    XCTAssertNil(caller.take())
  }

  /// The device is handed slots in the order the client enqueued them.
  func testSlotsReachTheDeviceInEnqueueOrder() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(count: 8)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    let order: [UInt64] = [5, 0, 7, 3, 1]
    for slot in order { caller.enqueue(stream.client, slot) }
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    var handed: [UInt64] = []
    while let event = caller.next(stream.device) { handed.append(UInt64(event.slot)) }
    XCTAssertEqual(handed, order)
  }

  /// The packet the client enqueued reaches the device with the slot.
  func testTheClientsPacketReachesTheDevice() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(class: Device.audioOutput)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    caller.enqueue(stream.client, 1, timestamp: 4242, length: 960)
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    let event = caller.next(stream.device)
    XCTAssertEqual(event?.words[2], 4242)
    XCTAssertEqual(event?.words[3], 960)
    // A packet with a reserved metadata flag or its reserved word set is refused.
    let badFlags = caller.put([0, UInt64(1) << 36, 0, 0], at: 512)
    XCTAssertEqual(
      caller.code(TarwinCall.streamEnqueue, [stream.client, 2, badFlags, caller.port, 1]),
      Code.invalidArgument)
    let bad = caller.put([0, 0, 0, 1], at: 576)
    XCTAssertEqual(
      caller.code(TarwinCall.streamEnqueue, [stream.client, 2, bad, caller.port, 1]),
      Code.invalidArgument)
  }

  /// Flush completes when everything enqueued has been consumed.
  func testFlushCompletesWhenTheDeviceHasDrained() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(class: Device.audioOutput)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    let a = caller.enqueue(stream.client, 0)
    let b = caller.enqueue(stream.client, 1)
    let flush = caller.submit(TarwinCall.streamFlush, [stream.client])
    XCTAssertNil(caller.take())
    // A second flush while one is pending is refused.
    XCTAssertEqual(caller.code(TarwinCall.streamFlush, [stream.client, caller.port, 1]), Code.badState)
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertEqual(caller.next(stream.device)?.kind, flushEvent)
    XCTAssertEqual(caller.next(stream.device)?.slot, 0)
    XCTAssertEqual(caller.next(stream.device)?.slot, 1)
    XCTAssertEqual(caller.complete(stream.device, 0), 0)
    XCTAssertEqual(caller.take()?.key, a)
    XCTAssertNil(caller.take())
    XCTAssertEqual(caller.complete(stream.device, 1), 0)
    XCTAssertEqual(caller.take()?.key, b)
    XCTAssertEqual(caller.take()?.key, flush)
    // With nothing outstanding a flush completes at once.
    let idle = caller.submit(TarwinCall.streamFlush, [stream.client])
    XCTAssertEqual(caller.take()?.key, idle)
  }

  /// A gap the device reports raises OVERRUN on the client end until a
  /// completion has carried it, and counts in the stream's statistics.
  func testALostBufferRaisesOverrunUntilACompletionCarriesIt() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream()
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    caller.enqueue(stream.client, 0)
    caller.enqueue(stream.client, 1)
    XCTAssertEqual(caller.signals(stream.client) & TarwinSignal.overrun, 0)
    XCTAssertEqual(caller.code(TarwinCall.streamLost, [stream.device, 3, 0]), 0)
    XCTAssertNotEqual(caller.signals(stream.client) & TarwinSignal.overrun, 0)

    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertEqual(caller.next(stream.device)?.slot, 0)
    XCTAssertEqual(caller.next(stream.device)?.slot, 1)
    XCTAssertEqual(caller.complete(stream.device, 0, timestamp: 1, length: 2), 0)
    let gap = caller.take()
    XCTAssertEqual(gap?.error, Code.overrun)
    // The slot is still returned: the client can enqueue it again.
    XCTAssertEqual(gap?.detail, 0)
    caller.enqueue(stream.client, 0)
    XCTAssertEqual(caller.signals(stream.client) & TarwinSignal.overrun, 0)
    XCTAssertEqual(caller.complete(stream.device, 1), 0)
    XCTAssertEqual(caller.take()?.error, 0)

    let info = caller.call(
      TarwinCall.objectInfo, [stream.client, UInt64(TarwinKind.stream), 1, caller.address(2048), 64])
    XCTAssertEqual(info.status, 0)
    let words = caller.words(at: 2048, 8)
    XCTAssertEqual(words[2], 3, "dropped")
    XCTAssertEqual(words[3], 2, "delivered")
  }

  /// An output stream reports its gap as an underrun, and the device may
  /// report one on a single buffer.
  func testAnOutputStreamReportsUnderruns() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(class: Device.audioOutput)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    caller.enqueue(stream.client, 0)
    caller.enqueue(stream.client, 1)
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    _ = caller.next(stream.device)
    _ = caller.next(stream.device)
    XCTAssertEqual(caller.complete(stream.device, 0, status: UInt64(Code.underrun)), 0)
    XCTAssertEqual(caller.take()?.error, Code.underrun)
    XCTAssertEqual(caller.code(TarwinCall.streamLost, [stream.device, 1, 0]), 0)
    XCTAssertEqual(caller.complete(stream.device, 1), 0)
    XCTAssertEqual(caller.take()?.error, Code.underrun)
    // Only the stream's own statuses are a device's to report.
    caller.enqueue(stream.client, 0)
    _ = caller.next(stream.device)
    XCTAssertEqual(caller.complete(stream.device, 0, status: 4), Code.invalidArgument)
    XCTAssertEqual(caller.complete(stream.device, 0, flags: 0x10), Code.invalidArgument)
    XCTAssertEqual(caller.complete(stream.device, 0), 0)
  }

  /// A restarted driver gets the slots its predecessor held again, in the
  /// order the client enqueued them, and the client sees the gap.
  func testARestartedDriverIsHandedItsSlotsAgainInOrder() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(count: 6)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    var keys: [UInt64] = []
    for slot: UInt64 in [4, 2, 0, 5] { keys.append(caller.enqueue(stream.client, slot)) }
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertEqual(caller.next(stream.device)?.slot, 4)
    XCTAssertEqual(caller.next(stream.device)?.slot, 2)
    XCTAssertEqual(caller.next(stream.device)?.slot, 0)
    // The driver dies holding three; one it had finished.
    XCTAssertEqual(caller.complete(stream.device, 2), 0)
    XCTAssertEqual(caller.code(TarwinCall.streamLost, [stream.device, 0, 1]), 0)
    XCTAssertNotEqual(caller.signals(stream.client) & TarwinSignal.overrun, 0)
    // No request was failed.
    XCTAssertNil(caller.take())
    var handed: [Int] = []
    while let event = caller.next(stream.device) { handed.append(event.slot) }
    XCTAssertEqual(handed, [4, 0, 5])
    XCTAssertEqual(caller.complete(stream.device, 4), 0)
    let first = caller.take()
    XCTAssertEqual(first?.key, keys[0])
    XCTAssertEqual(first?.error, Code.overrun)
    // The slot the first driver finished was not disturbed.
    let second = caller.take()
    XCTAssertEqual(second?.key, keys[1])
    XCTAssertEqual(second?.error, 0)
  }

  /// The signals each end waits on follow the stream.
  func testSignalsFollowTheStream() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(count: 2)
    // The client holds every slot; the device has nothing to do.
    XCTAssertNotEqual(caller.signals(stream.client) & TarwinSignal.writable, 0)
    XCTAssertEqual(caller.signals(stream.device) & TarwinSignal.readable, 0)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    XCTAssertNotEqual(caller.signals(stream.device) & TarwinSignal.readable, 0)
    _ = caller.next(stream.device)
    XCTAssertEqual(caller.signals(stream.device) & TarwinSignal.readable, 0)
    let before = host.signalChanges
    caller.enqueue(stream.client, 0)
    caller.enqueue(stream.client, 1)
    XCTAssertGreaterThan(host.signalChanges, before)
    XCTAssertEqual(caller.signals(stream.client) & TarwinSignal.writable, 0)
    XCTAssertNotEqual(caller.signals(stream.device) & TarwinSignal.readable, 0)
    _ = caller.next(stream.device)
    _ = caller.next(stream.device)
    XCTAssertEqual(caller.signals(stream.device) & TarwinSignal.readable, 0)
    XCTAssertNotEqual(caller.signals(stream.device) & TarwinSignal.writable, 0)
    XCTAssertEqual(caller.complete(stream.device, 1), 0)
    XCTAssertNotEqual(caller.signals(stream.client) & TarwinSignal.readable, 0)
    XCTAssertNotEqual(caller.signals(stream.client) & TarwinSignal.writable, 0)
  }

  /// When the device end goes, the client's pending operations complete
  /// with `DeviceLost`, its end raises ERROR and its calls are refused.
  func testClosingTheDeviceEndFailsTheClient() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream()
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    let queued = caller.enqueue(stream.client, 0)
    let held = caller.enqueue(stream.client, 1)
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertEqual(caller.next(stream.device)?.slot, 0)
    let flush = caller.submit(TarwinCall.streamFlush, [stream.client])
    XCTAssertTrue(caller.close(stream.device))

    var failed: [UInt64: UInt32] = [:]
    while let done = caller.take() { failed[done.key] = done.error }
    XCTAssertEqual(failed, [queued: Code.deviceLost, held: Code.deviceLost, flush: Code.deviceLost])
    XCTAssertNotEqual(caller.signals(stream.client) & TarwinSignal.error, 0)
    let packet = caller.put([0, 0, 0, 0], at: 512)
    XCTAssertEqual(
      caller.code(TarwinCall.streamEnqueue, [stream.client, 2, packet, caller.port, 1]),
      Code.deviceLost)
    XCTAssertEqual(caller.code(TarwinCall.streamStop, [stream.client, 0, 0]), Code.deviceLost)
    XCTAssertEqual(caller.code(TarwinCall.streamBuffer, [stream.client, 0]), Code.deviceLost)
    // The statistics stay readable and say the stream failed.
    XCTAssertEqual(
      caller.code(
        TarwinCall.objectInfo, [stream.client, UInt64(TarwinKind.stream), 1, caller.address(2048), 64]),
      0)
    XCTAssertEqual(caller.words(at: 2048, 1)[0] & 0xffff_ffff, 3)
  }

  /// When the client end goes, the device end learns it.
  func testClosingTheClientEndTellsTheDevice() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream()
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    caller.enqueue(stream.client, 0)
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertEqual(caller.next(stream.device)?.slot, 0)
    XCTAssertTrue(caller.close(stream.client))
    // The client's own operation ends cancelled; nobody is left to care.
    XCTAssertEqual(caller.take()?.error, Code.cancelled)
    XCTAssertNotEqual(caller.signals(stream.device) & TarwinSignal.error, 0)
    XCTAssertEqual(
      caller.code(TarwinCall.streamNext, [stream.device, caller.address(1024)]), Code.peerClosed)
    XCTAssertEqual(caller.complete(stream.device, 0), Code.peerClosed)
  }

  /// A stream and its ring go back to the kernel when both ends are closed.
  func testAClosedStreamReturnsItsRingAndItsRecord() {
    let host = Host(streams: 2)
    var caller = Caller(host)
    for _ in 0..<6 {
      let first = caller.stream(count: 3)
      let second = caller.stream(count: 3)
      // The pool is exhausted, and says so.
      let ring = caller.ring(count: 2, bytes: 4096)
      XCTAssertEqual(
        caller.code(
          TarwinCall.streamCreate,
          [caller.descriptor(class: Device.audioInput, count: 2, size: 4096), ring.address]),
        Code.outOfMemory)
      for name in ring.names { XCTAssertTrue(caller.close(name)) }
      let before = host.destroyedMemories
      for name in first.ring + second.ring { XCTAssertTrue(caller.close(name)) }
      // The streams keep their rings.
      XCTAssertEqual(host.destroyedMemories, before)
      for name in [first.device, first.client, second.device, second.client] {
        XCTAssertTrue(caller.close(name))
      }
      var back = 0
      for _ in 0..<4 where back < 2 { back += host.reclaim() }
      XCTAssertEqual(back, 2)
      XCTAssertEqual(host.destroyedMemories, before + 6)
    }
  }

  /// A failed `Stream.create` leaves nothing behind.
  func testCreateRefusesWhatItCannotUse() {
    let host = Host()
    var caller = Caller(host)
    let ring = caller.ring(count: 4, bytes: 4096)
    func create(_ descriptor: UInt64, _ names: UInt64? = nil) -> UInt32 {
      caller.code(TarwinCall.streamCreate, [descriptor, names ?? ring.address])
    }
    // Too few buffers, an unknown class, an unknown flag, no size.
    XCTAssertEqual(create(caller.descriptor(class: 1, count: 1, size: 4096)), Code.invalidArgument)
    XCTAssertEqual(create(caller.descriptor(class: 9, count: 4, size: 4096)), Code.invalidArgument)
    XCTAssertEqual(
      create(caller.descriptor(class: 1, count: 4, size: 4096, flags: 1 << 9)), Code.invalidArgument)
    XCTAssertEqual(create(caller.descriptor(class: 1, count: 4, size: 0)), Code.invalidArgument)
    // The fixed stream ceiling is exact: one byte past it is out of range,
    // while a ring at the ceiling itself can be created.
    let ceiling: UInt64 = 64 * 1024 * 1024
    XCTAssertEqual(
      create(caller.descriptor(class: 1, count: 4, size: ceiling + 1)), Code.outOfRange)
    let ceilingRing = caller.ring(count: 2, bytes: ceiling, at: 3_136)
    XCTAssertEqual(
      create(caller.descriptor(class: 1, count: 2, size: ceiling), ceilingRing.address), 0)
    // Buffers shorter than the slot size.
    XCTAssertEqual(create(caller.descriptor(class: 1, count: 4, size: 8192)), Code.invalidArgument)
    // A name that is no Memory.
    let mixed = caller.put([ring.names[0], caller.port], at: 3000)
    XCTAssertEqual(create(caller.descriptor(class: 1, count: 2, size: 4096), mixed), Code.wrongType)
    // An output ring needs writable buffers.
    let readOnly = caller.ring(
      count: 2, bytes: 4096, rights: TarwinRights.read | TarwinRights.map | TarwinRights.transfer,
      at: 3104)
    XCTAssertEqual(
      create(caller.descriptor(class: Device.audioOutput, count: 2, size: 4096), readOnly.address),
      Code.accessDenied)
    XCTAssertEqual(
      create(caller.descriptor(class: Device.audioInput, count: 2, size: 4096), readOnly.address), 0)
    // An unreadable descriptor.
    XCTAssertEqual(create(Host.userBase + UInt64(host.user.count)), Code.invalidArgument)
    // Nothing of the refused creations is held: the ring dies with its handles.
    let before = host.destroyedMemories
    for name in ring.names { XCTAssertTrue(caller.close(name)) }
    XCTAssertEqual(host.destroyedMemories, before + 4)
  }

  /// Reconfiguration: only while stopped with every slot in hand; the
  /// device end answers it, and the ring is replaced.
  func testReconfigureReplacesTheRing() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(count: 2)
    let wanted = caller.descriptor(class: Device.audioInput, count: 3, size: 8192, at: 128)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    XCTAssertEqual(
      caller.code(TarwinCall.streamReconfigure, [stream.client, wanted, caller.port, 1]),
      Code.badState)
    XCTAssertEqual(caller.code(TarwinCall.streamStop, [stream.client, 0, 0]), 0)
    let key = caller.submit(TarwinCall.streamReconfigure, [stream.client, wanted])
    XCTAssertNil(caller.take())
    // Until the device answers, the ring is not usable.
    XCTAssertEqual(caller.code(TarwinCall.streamBuffer, [stream.client, 0]), Code.badState)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), Code.badState)

    var event = caller.next(stream.device)
    while event?.kind == stateEvent { event = caller.next(stream.device) }
    XCTAssertEqual(event?.kind, reconfigureEvent)
    // The device sees the descriptor the client asked for.
    XCTAssertEqual(event.map { Array($0.words[2..<6]) }, caller.words(at: 128, 4))

    let ring = caller.ring(count: 3, bytes: 8192, at: 3200)
    // An accepted ring beyond the fixed stream ceiling is out of range and
    // does not consume the pending reconfiguration.
    let beyond = caller.descriptor(class: Device.audioInput, count: 3, size: 64 * 1024 * 1024 + 1)
    XCTAssertEqual(
      caller.code(TarwinCall.streamConfigure, [stream.device, beyond, ring.address, 0]),
      Code.outOfRange)
    XCTAssertNil(caller.take())
    let before = host.destroyedMemories
    for name in stream.ring { XCTAssertTrue(caller.close(name)) }
    XCTAssertEqual(
      caller.code(TarwinCall.streamConfigure, [stream.device, wanted, ring.address, 0]), 0)
    // The old ring is released.
    XCTAssertEqual(host.destroyedMemories, before + 2)
    let done = caller.take()
    XCTAssertEqual(done?.key, key)
    XCTAssertEqual(done?.error, 0)
    XCTAssertEqual(done?.result1, 8192)
    XCTAssertEqual(done?.aux, 3)
    // The new ring has three slots.
    XCTAssertEqual(caller.code(TarwinCall.streamBuffer, [stream.client, 2]), 0)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    caller.enqueue(stream.client, 2)
    // No second answer.
    XCTAssertEqual(
      caller.code(TarwinCall.streamConfigure, [stream.device, wanted, ring.address, 0]),
      Code.badState)
  }

  /// A zero size in a client's reconfiguration request asks the device to
  /// compute it; only the ring the device accepts must carry the nonzero
  /// negotiated size.
  func testAZeroReconfigureSizeAsksTheDeviceToComputeIt() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(count: 2)
    let wanted = caller.descriptor(class: Device.audioInput, count: 3, size: 0, at: 128)
    let key = caller.submit(TarwinCall.streamReconfigure, [stream.client, wanted])
    let event = caller.next(stream.device)
    XCTAssertEqual(event?.kind, reconfigureEvent)
    XCTAssertEqual(event.map { Array($0.words[2..<6]) }, caller.words(at: 128, 4))
    let answer = caller.descriptor(class: Device.audioInput, count: 3, size: 8192, at: 256)
    let ring = caller.ring(count: 3, bytes: 8192, at: 3200)
    XCTAssertEqual(
      caller.code(TarwinCall.streamConfigure, [stream.device, answer, ring.address, 0]), 0)
    let done = caller.take()
    XCTAssertEqual(done?.key, key)
    XCTAssertEqual(done?.error, 0)
    XCTAssertEqual(done?.result1, 8192)
    XCTAssertEqual(done?.aux, 3)
  }

  /// A device that cannot take the new format refuses, and the stream
  /// keeps its ring.
  func testARefusedReconfigurationKeepsTheStream() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(count: 2)
    let wanted = caller.descriptor(class: Device.audioInput, count: 3, size: 8192, at: 128)
    let key = caller.submit(TarwinCall.streamReconfigure, [stream.client, wanted])
    XCTAssertEqual(caller.next(stream.device)?.kind, reconfigureEvent)
    XCTAssertEqual(
      caller.code(
        TarwinCall.streamConfigure, [stream.device, 0, 0, UInt64(Code.formatUnsupported)]), 0)
    let done = caller.take()
    XCTAssertEqual(done?.key, key)
    XCTAssertEqual(done?.error, Code.formatUnsupported)
    XCTAssertEqual(caller.code(TarwinCall.streamBuffer, [stream.client, 1]), 0)
    XCTAssertEqual(caller.code(TarwinCall.streamBuffer, [stream.client, 2]), Code.outOfRange)
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
  }

  /// An event the device could not be handed is not lost.
  func testAnEventThatCannotBeWrittenStaysNext() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream()
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    caller.enqueue(stream.client, 3)
    caller.enqueue(stream.client, 1)
    let nowhere = Host.userBase + UInt64(host.user.count)
    XCTAssertEqual(caller.code(TarwinCall.streamNext, [stream.device, nowhere]), Code.invalidArgument)
    XCTAssertEqual(caller.next(stream.device)?.kind, stateEvent)
    XCTAssertEqual(caller.code(TarwinCall.streamNext, [stream.device, nowhere]), Code.invalidArgument)
    XCTAssertEqual(caller.next(stream.device)?.slot, 3)
    XCTAssertEqual(caller.next(stream.device)?.slot, 1)
  }

  /// A port with no room refuses the submission and the slot stays in the
  /// client's hands.
  func testAFullPortRefusesTheSubmission() {
    let host = Host(portSlots: 2)
    var caller = Caller(host)
    let stream = caller.stream(count: 4)
    let packet = caller.put([0, 0, 0, 0], at: 512)
    var accepted: [UInt64] = []
    var refused: UInt64?
    for slot: UInt64 in 0..<4 {
      let code = caller.code(TarwinCall.streamEnqueue, [stream.client, slot, packet, caller.port, slot])
      if code == 0 { accepted.append(slot) } else if refused == nil {
        XCTAssertEqual(code, Code.outOfMemory)
        refused = slot
      }
    }
    XCTAssertFalse(accepted.isEmpty)
    guard let refused else { return XCTFail("the port never filled") }
    // Room comes back when a completion is taken.
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    _ = caller.next(stream.device)
    XCTAssertEqual(caller.next(stream.device)?.slot, Int(accepted[0]))
    XCTAssertEqual(caller.complete(stream.device, accepted[0]), 0)
    XCTAssertNotNil(caller.take())
    XCTAssertEqual(
      caller.code(TarwinCall.streamEnqueue, [stream.client, refused, packet, caller.port, 9]), 0)
  }

  /// `Device.list`, `Stream.open` and `Stream.control` go to the Devices
  /// service with the port and the stream proved.
  func testServiceCallsAreForwardedWithProvedObjects() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream()
    let descriptor = caller.descriptor(class: Device.audioInput, count: 4, size: 0)
    XCTAssertEqual(caller.code(TarwinCall.streamOpen, [descriptor, caller.port, 11]), 0)
    XCTAssertEqual(host.forwarded.last?.number, TarwinCall.streamOpen)
    XCTAssertEqual(host.forwarded.last?.port, host.portHeader.pointee.koid)
    XCTAssertEqual(
      caller.code(TarwinCall.streamControl, [stream.client, 5, 0, 0, 0, 0, caller.port, 12]), 0)
    XCTAssertEqual(host.forwarded.last?.stream, caller.header(stream.client)?.pointee.koid)
    // The service's answer is the call's.
    host.serviceAnswer = .unsupported
    XCTAssertEqual(
      caller.code(TarwinCall.streamControl, [stream.client, 5, 0, 0, 0, 0, caller.port, 12]), 10)
    // A device end is not a stream the service controls, and a non-port is
    // no port.
    let count = host.forwarded.count
    XCTAssertEqual(
      caller.code(TarwinCall.streamControl, [stream.device, 5, 0, 0, 0, 0, caller.port, 12]),
      Code.accessDenied)
    XCTAssertEqual(caller.code(TarwinCall.streamOpen, [descriptor, stream.client, 11]), Code.wrongType)
    XCTAssertEqual(host.forwarded.count, count)
  }

  /// `Object.info` reports the stream's state and the latency the kernel
  /// measured between a slot's enqueue and its completion.
  func testInfoReportsStateAndMeasuredLatency() {
    let host = Host()
    var caller = Caller(host)
    let stream = caller.stream(count: 5, size: 2048)
    func info() -> [UInt64] {
      XCTAssertEqual(
        caller.code(
          TarwinCall.objectInfo,
          [stream.client, UInt64(TarwinKind.stream), 1, caller.address(2048), 64]), 0)
      return caller.words(at: 2048, 8)
    }
    let configured = info()[0] & 0xffff_ffff
    XCTAssertEqual(caller.code(TarwinCall.streamStart, [stream.client, 0, 0]), 0)
    let running = info()[0] & 0xffff_ffff
    XCTAssertNotEqual(configured, running)
    caller.enqueue(stream.client, 0)
    _ = caller.next(stream.device)
    _ = caller.next(stream.device)
    host.clock += 2500
    XCTAssertEqual(caller.complete(stream.device, 0), 0)
    let words = info()
    XCTAssertEqual(words[1], 2500)
    XCTAssertEqual(words[5] & 0xffff_ffff, Device.audioInput)
    XCTAssertEqual(words[6], 7)
    XCTAssertEqual(words[7], 5 | 2048 << 32)
    // An unknown version and a short buffer are told apart.
    XCTAssertEqual(
      caller.code(
        TarwinCall.objectInfo, [stream.client, UInt64(TarwinKind.stream), 2, caller.address(2048), 64]),
      10)
    let short = caller.call(
      TarwinCall.objectInfo, [stream.client, UInt64(TarwinKind.stream), 1, caller.address(2048), 8])
    XCTAssertEqual(UInt32(truncatingIfNeeded: short.status), 7)
    XCTAssertEqual(short.detail, 64)
  }

  /// The root job's resident bytes as `Object.info` reports them. Installing
  /// and closing this handle uses capacity the process already owns; it does
  /// not change the measured memory.
  private func rootResidentBytes(_ caller: inout Caller) -> UInt64 {
    let root = caller.install(
      UnsafePointer(caller.host.tasks.pointee.rootJob), rights: TarwinRights.inspect)
    XCTAssertNotEqual(root, 0)
    XCTAssertEqual(
      caller.code(
        TarwinCall.objectInfo, [root, UInt64(TarwinKind.job), 1, caller.address(4096), 256]), 0)
    let resident = caller.words(at: 4096, 5)[4]
    XCTAssertTrue(caller.close(root))
    return resident
  }

  /// A stream's fixed object memory is one record-lifetime charge: both end
  /// headers, the shared record and the whole dedicated ring-slot slice stay
  /// in the owner job while either end or a read epoch can still name them,
  /// and disappear exactly when `reclaim` returns the record.
  func testStreamObjectMemoryIsChargedAndReclaimedExactly() {
    let host = Host()
    var caller = Caller(host)
    let streamBytes = KernelStreamSpace.memoryPerStream
    let baseline = rootResidentBytes(&caller)

    let stream = caller.stream(count: 2)
    XCTAssertEqual(rootResidentBytes(&caller), baseline + streamBytes)
    for name in stream.ring { XCTAssertTrue(caller.close(name)) }
    XCTAssertEqual(rootResidentBytes(&caller), baseline + streamBytes)

    XCTAssertTrue(caller.close(stream.device))
    XCTAssertEqual(rootResidentBytes(&caller), baseline + streamBytes)
    XCTAssertTrue(caller.close(stream.client))
    XCTAssertEqual(rootResidentBytes(&caller), baseline + streamBytes)

    var reclaimed = 0
    for _ in 0..<4 where reclaimed == 0 { reclaimed += host.reclaim() }
    XCTAssertEqual(reclaimed, 1)
    XCTAssertEqual(rootResidentBytes(&caller), baseline)
  }

  /// Stream creation consumes the recursive job memory ceiling before either
  /// end's koid is issued. One missing byte refuses the stream and leaves the
  /// resident bytes unchanged; the exact byte admits the complete charge.
  func testStreamObjectMemoryConsumesTheJobMemoryCeilingExactly() {
    let registrationBytes = UInt64(
      MemoryLayout<ObjectHeader>.stride + MemoryLayout<ProcessSlot>.stride
        + MemoryLayout<ProcessCallState>.stride + MemoryLayout<Int>.stride)
    let processFootprint = registrationBytes + UInt64(
      2 * MemoryLayout<ThreadSlot>.stride + 16 * MemoryLayout<HandleCell>.stride)
    let residentWithoutStream = processFootprint + UInt64(MemoryLayout<JobMember>.stride)
    let streamBytes = KernelStreamSpace.memoryPerStream

    var narrow = Host.wide
    narrow.footprint = residentWithoutStream + streamBytes - 1
    let refusedHost = Host(handles: 16, rootLimits: narrow)
    var refusedCaller = Caller(refusedHost)
    XCTAssertEqual(rootResidentBytes(&refusedCaller), residentWithoutStream)
    let ring = refusedCaller.ring(count: 2, bytes: 4096)
    XCTAssertEqual(
      refusedCaller.code(
        TarwinCall.streamCreate,
        [refusedCaller.descriptor(class: Device.audioInput, count: 2, size: 4096), ring.address]),
      Code.outOfMemory)
    XCTAssertEqual(rootResidentBytes(&refusedCaller), residentWithoutStream)

    var exact = Host.wide
    exact.footprint = residentWithoutStream + streamBytes
    let exactHost = Host(handles: 16, rootLimits: exact)
    var exactCaller = Caller(exactHost)
    _ = exactCaller.stream(count: 2)
    XCTAssertEqual(rootResidentBytes(&exactCaller), residentWithoutStream + streamBytes)
  }
}
