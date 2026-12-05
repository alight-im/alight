import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import TarwinIPC
import TarwinIoCompletion
import XCTest

private final class QosTestPortSlab {
  let slots: UnsafeMutableBufferPointer<PortSlot>
  init(count: Int) {
    slots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: count)
    slots.initialize(repeating: PortSlot())
  }
  deinit {
    slots.deinitialize()
    slots.deallocate()
  }
}

private struct QosTestPorts: IoPorts, ~Copyable {
  var port: CompletionPort
  var retained = 0

  mutating func retainPort(_ number: UInt64) -> Bool {
    guard number == 7 else { return false }
    retained += 1
    return true
  }

  mutating func withLockedPort(_ number: UInt64, _ visit: (inout CompletionPort) -> Void) {
    precondition(number == 7)
    visit(&port)
  }

  mutating func wakePort(_ number: UInt64, count: Int) {
    precondition(number == 7)
  }

  mutating func releasePort(_ number: UInt64) {
    precondition(number == 7)
    retained -= 1
  }
}

/// Port submission is the client boundary the enforcement rule exists for:
/// the same step chooses the class and binds exactly that command to the
/// caller's completion operation. These tests observe the boundary's own
/// outcomes — whether work was admitted and whether port authority was
/// retained — while the scheduler-order consequences of the class are
/// covered through the raw-queue integration tests.
final class PortSubmissionTests: XCTestCase {
  func makeQueue(_ slab: QosTestSlotSlab) -> PortBlockQueue {
    PortBlockQueue(
      limits: BlockLimits(
        capacity: 4096, blockBytes: 512, maxVectors: 64, flush: true, fua: true,
        discard: true, zero: true, readOnly: false, atomicUnit: 1)!,
      queueCount: 1, depth: 4, slots: slab.slots)!
  }

  private func makePorts(_ slab: QosTestPortSlab) -> QosTestPorts {
    QosTestPorts(port: CompletionPort(storage: slab.slots)!)
  }

  func cmd(_ lba: UInt64, _ qos: IoQos) -> BlockCommand {
    BlockCommand(op: .read, lba: lba, blocks: 1, qos: qos, queue: 0)
  }

  func testAuthenticatedClientSubmissionReservesItsCompletionOperation() {
    let queueSlab = QosTestSlotSlab(count: 16)
    let portSlab = QosTestPortSlab(count: 2)
    var q = makeQueue(queueSlab)
    var ports = makePorts(portSlab)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)

    let result = BlockQosSubmission.stamped(
      &q, cmd(0, .background), requested: nil,
      object: 9, key: 11, port: 7, ports: &ports, threading: &threading)
    XCTAssertNotEqual(result ?? 0, 0)
    XCTAssertEqual(ports.retained, 1)
  }

  func testThreadlessClientPortSubmissionReservesNothing() {
    let queueSlab = QosTestSlotSlab(count: 16)
    let portSlab = QosTestPortSlab(count: 2)
    var q = makeQueue(queueSlab)
    var ports = makePorts(portSlab)
    var threading = ModelThreading(
      effective: nil, ceiling: BlockThreadClass.deadline)

    XCTAssertNil(
      BlockQosSubmission.stamped(
        &q, cmd(0, .interactive), requested: nil,
        object: 9, key: 11, port: 7, ports: &ports, threading: &threading))
    XCTAssertEqual(ports.retained, 0)
  }

  func testPortQueueRefusalIsPresentZeroAndReservesNothing() {
    let queueSlab = QosTestSlotSlab(count: 16)
    let portSlab = QosTestPortSlab(count: 2)
    var q = makeQueue(queueSlab)
    var ports = makePorts(portSlab)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)

    let result = BlockQosSubmission.stamped(
      &q, cmd(4096, .interactive), requested: nil,
      object: 9, key: 11, port: 7, ports: &ports, threading: &threading)
    guard case .some(0) = result else {
      XCTFail("stamped port-queue refusal was \(String(describing: result))")
      return
    }
    XCTAssertEqual(ports.retained, 0)
  }

  func testWireShapedPortSubmissionEntersThePortQueue() {
    let queueSlab = QosTestSlotSlab(count: 16)
    let portSlab = QosTestPortSlab(count: 2)
    var q = makeQueue(queueSlab)
    var ports = makePorts(portSlab)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)

    let result = BlockQosSubmission.stamped(
      &q, cmd(0, .background),
      object: 9, key: 11, port: 7, ports: &ports, threading: &threading)
    XCTAssertNotEqual(result ?? 0, 0)
    XCTAssertEqual(ports.retained, 1)
  }

  func testAuthenticatedSubmissionCarriesOwnerToPortCancellation() {
    let queueSlab = QosTestSlotSlab(count: 16)
    let portSlab = QosTestPortSlab(count: 2)
    var q = makeQueue(queueSlab)
    var ports = makePorts(portSlab)
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    let owner = OperationHandle(process: 44, name: 91)!

    let result = BlockQosSubmission.stamped(
      &q, cmd(0, .background), requested: nil,
      object: 9, key: 11, owner: owner, port: 7, ports: &ports, threading: &threading)
    guard let id = result, id != 0 else {
      XCTFail("authenticated owner submission was refused")
      return
    }
    var token: PortOperation?
    XCTAssertEqual(ports.port.cancel(owner: owner) { token = $0 }, 1)
    XCTAssertEqual(q.cancel(port: 7, operation: token!), id)
  }
}
