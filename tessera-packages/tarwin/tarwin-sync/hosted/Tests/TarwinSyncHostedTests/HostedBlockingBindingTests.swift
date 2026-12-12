import Foundation
import TarwinSync
import TarwinSyncHosted
import XCTest

private final class HostedBindingResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?

  func store(_ value: Value) {
    lock.lock()
    stored = value
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

/// Run one short-lived host thread and return its result after it has at
/// least completed the body. Tests that need the thread-exit destructor poll
/// past this point rather than assuming the body end and pthread exit are the
/// same instant.
private func runHostedBindingThread<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> Value? {
  let box = HostedBindingResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
  let thread = Thread {
    box.store(body())
    done.signal()
  }
  thread.start()
  guard done.wait(timeout: .now() + 10) == .success else { return nil }
  return box.load()
}

final class HostedBlockingBindingTests: XCTestCase {
  /// Automatic allocation chooses the lowest free nonzero identity, is a
  /// successful no-op while already bound on the same host thread, and recycles
  /// identities only after their owners explicitly unbind.
  func testAutomaticBindingUsesLowestFreeIdentityAndRecyclesIt() {
    let machine = HostedBlockingMachine(automaticThreadCapacity: 2)
    XCTAssertEqual(machine.bindCurrentThread(), 1)
    XCTAssertEqual(machine.bindCurrentThread(), 1)
    XCTAssertEqual(machine.currentBoundThread(), 1)

    let other = runHostedBindingThread { () -> (UInt64?, Bool) in
      let identity = machine.bindCurrentThread()
      let repeated = machine.bindCurrentThread()
      let unbound = repeated == identity ? machine.unbindCurrentThread() : false
      return (identity, unbound)
    }
    XCTAssertEqual(other?.0, 2)
    XCTAssertEqual(other?.1, true)
    XCTAssertEqual(machine.currentBoundThread(), 1)

    XCTAssertTrue(machine.unbindCurrentThread())
    XCTAssertNil(machine.currentBoundThread())
    XCTAssertEqual(machine.bindCurrentThread(), 1)
    XCTAssertTrue(machine.unbindCurrentThread())
  }

  /// The configured automatic capacity is exact: while its only identity is
  /// live another host thread receives nil rather than an unbounded identity,
  /// and the identity becomes available after the first owner unbinds.
  func testAutomaticBindingCapacityIsExact() {
    let machine = HostedBlockingMachine(automaticThreadCapacity: 1)
    XCTAssertEqual(machine.bindCurrentThread(), 1)

    let refused = runHostedBindingThread { machine.bindCurrentThread() ?? UInt64.max }
    XCTAssertEqual(refused, UInt64.max)

    XCTAssertTrue(machine.unbindCurrentThread())
    let recycled = runHostedBindingThread { () -> (UInt64?, Bool) in
      guard let identity = machine.bindCurrentThread() else { return (nil, false) }
      return (identity, machine.unbindCurrentThread())
    }
    XCTAssertEqual(recycled?.0, 1)
    XCTAssertEqual(recycled?.1, true)
  }

  /// Binding ownership is host-thread lifetime, not a numeric convention. A
  /// thread that exits without explicitly unbinding releases its automatic
  /// identity through the pthread destructor before a later thread can use it.
  func testThreadExitRecyclesAnUnunboundAutomaticIdentity() {
    let machine = HostedBlockingMachine(automaticThreadCapacity: 1)
    let bound = runHostedBindingThread { machine.bindCurrentThread() ?? UInt64.max }
    XCTAssertEqual(bound, 1)

    var recycled = false
    for _ in 0..<500 {
      if machine.bindCurrentThread() == 1 {
        recycled = true
        break
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertTrue(recycled)
    XCTAssertEqual(machine.currentBoundThread(), 1)
    XCTAssertTrue(machine.unbindCurrentThread())
  }

  /// Explicit bindings have the same thread-exit ownership edge as automatic
  /// bindings; otherwise a reused numeric host identifier could inherit exact
  /// wake and cancellation state from the dead execution context.
  func testThreadExitReleasesAnUnunboundExplicitIdentity() {
    let machine = HostedBlockingMachine()
    let bound = runHostedBindingThread { machine.bindCurrentThread(9) }
    XCTAssertEqual(bound, true)

    var recycled = false
    for _ in 0..<500 {
      if machine.bindCurrentThread(9) {
        recycled = true
        break
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertTrue(recycled)
    XCTAssertEqual(machine.currentBoundThread(), 9)
    XCTAssertTrue(machine.unbindCurrentThread())
  }

  /// Automatic identity recycling is a lifecycle edge. Cancellation published
  /// while the identity has no owner belongs to the dead or absent execution
  /// context and is cleared before allocation; it cannot consume the first
  /// park of the successor context.
  func testAutomaticAllocationRetiresCancellationOfFreeIdentity() {
    let machine = HostedBlockingMachine(automaticThreadCapacity: 1)
    XCTAssertEqual(machine.bindCurrentThread(), 1)
    XCTAssertTrue(machine.unbindCurrentThread())

    machine.cancelPark(thread: 1)
    XCTAssertEqual(machine.bindCurrentThread(), 1)
    XCTAssertFalse(machine.clearCancellation(thread: 1))
    XCTAssertTrue(machine.unbindCurrentThread())
  }

  /// A cancellation already pending when an automatic lifecycle ends is
  /// retired with that lifecycle rather than being inherited by the next host
  /// thread that receives the same identity.
  func testAutomaticUnbindRetiresPendingCancellation() {
    let machine = HostedBlockingMachine(automaticThreadCapacity: 1)
    XCTAssertEqual(machine.bindCurrentThread(), 1)
    machine.cancelPark(thread: 1)
    XCTAssertTrue(machine.unbindCurrentThread())

    XCTAssertEqual(machine.bindCurrentThread(), 1)
    XCTAssertFalse(machine.clearCancellation(thread: 1))
    XCTAssertTrue(machine.unbindCurrentThread())
  }

  /// A completed address park is not fully absent from machine state until
  /// `finishAddressPark` consumes it. Unbinding between those edges is refused;
  /// otherwise the identity could be recycled while scheduler-side cleanup for
  /// the old admission was still outstanding.
  func testCompletedAddressAdmissionPreventsUnbindUntilFinish() throws {
    let queueOwner = try XCTUnwrap(
      HostedAddressQueue(bucketCount: 1, sleeperCount: 1, pageBytes: 4096))
    let machine = HostedBlockingMachine(automaticThreadCapacity: 1)
    XCTAssertEqual(machine.bindCurrentThread(), 1)

    let admissionDeadline = HostedBlockingMachine.monotonicNow() + 50_000_000
    var ticket: SleepTicket?
    switch queueOwner.queue.pointee.armSleep(
      slot: 0,
      deadline: admissionDeadline,
      now: { HostedBlockingMachine.monotonicNow() },
      change: { machine.publishAddressChange($0) }
    ) {
    case .blocked(let admitted):
      ticket = admitted
    case .invalidArgument, .badState, .timeout, .fault:
      XCTFail("private sleep admission was not committed")
    }
    let admittedTicket = try XCTUnwrap(ticket)

    let end = machine.parkAddress(
      admittedTicket, deadline: HostedBlockingMachine.monotonicNow() + 1_000_000)
    XCTAssertEqual(end, .timeout)
    XCTAssertFalse(machine.unbindCurrentThread())

    XCTAssertTrue(
      queueOwner.queue.pointee.finish(admittedTicket, reason: .timeout) {
        machine.publishAddressChange($0)
      })
    XCTAssertFalse(machine.unbindCurrentThread())

    machine.finishAddressPark(admittedTicket)
    XCTAssertTrue(machine.unbindCurrentThread())
  }

  /// Zero automatic capacity disables only the allocating convenience. The
  /// explicit nonzero kernel-thread binding protocol remains available.
  func testZeroAutomaticCapacityDisablesOnlyAutomaticBinding() {
    let machine = HostedBlockingMachine(automaticThreadCapacity: 0)
    XCTAssertNil(machine.bindCurrentThread())
    XCTAssertTrue(machine.bindCurrentThread(7))
    XCTAssertEqual(machine.bindCurrentThread(), 7)
    XCTAssertTrue(machine.unbindCurrentThread())
  }
}
