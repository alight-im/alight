import TRFSBlock
import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import XCTest

/// The production composition of the device owner's link with the machine's
/// thread snapshot: device operations forward unchanged, while the class of
/// each command is resolved from the running thread at the moment it is
/// issued.
final class QosLinkTests: XCTestCase {
  struct ProbeLink: TrfsBlockLink, ~Copyable {
    var granted: (data: UInt64, bytes: Int, deviceWrites: Bool, list: UInt64)?
    var retired: (data: UInt64, bytes: Int, list: UInt64)?
    var notifications: [UInt32] = []
    var faults: [UInt32] = []
    var events: [BlockEvent] = []
    var issuerCalls = 0

    mutating func grant(data: UInt64, bytes: Int, deviceWrites: Bool, list: UInt64) -> Bool {
      granted = (data, bytes, deviceWrites, list)
      return true
    }
    mutating func retire(data: UInt64, bytes: Int, list: UInt64) {
      retired = (data, bytes, list)
    }
    mutating func notify(queue: UInt32) { notifications.append(queue) }
    mutating func wait(queue: UInt32) -> TrfsBlockEvent { .removed }
    mutating func fault(queue: UInt32) { faults.append(queue) }
    mutating func observe(_ event: BlockEvent) { events.append(event) }
    mutating func issuer() -> IoQos? {
      issuerCalls += 1
      return .deadline
    }
  }

  struct ProbeThreading: BlockQosThreading, ~Copyable {
    var effectiveClass = BlockThreadClass.interactive
    var ioCeiling = BlockThreadClass.deadline
    var report = true
    var snapshots = 0
    /// Reading the current report folds one pending accounting update into
    /// the snapshot, as a scheduler implementation may. Only a genuinely
    /// mutable integration can represent this truthfully.
    var pendingCeiling: UInt8?

    mutating func threadReport() -> BlockQosThreadReport? {
      snapshots += 1
      if let pendingCeiling {
        ioCeiling = pendingCeiling
        self.pendingCeiling = nil
      }
      guard report else { return nil }
      return BlockQosThreadReport(effectiveClass: effectiveClass, ioCeiling: ioCeiling)
    }
  }

  func testIssuerIsTheMutableThreadSnapshotUnderItsJobCeiling() {
    var link = TrfsBlockQosLink(base: ProbeLink(), threading: ProbeThreading())
    XCTAssertEqual(link.issuer(), .interactive)
    link.threading.pendingCeiling = BlockThreadClass.utility
    XCTAssertEqual(link.issuer(), .utility)
    link.threading.report = false
    XCTAssertNil(link.issuer())
    XCTAssertEqual(link.threading.snapshots, 3)
    XCTAssertEqual(link.base.issuerCalls, 0)
  }

  func testDeviceOwnershipOperationsForwardUnchanged() {
    var link = TrfsBlockQosLink(base: ProbeLink(), threading: ProbeThreading())
    XCTAssertTrue(link.grant(data: 0x2000, bytes: 4096, deviceWrites: true, list: 0x1000))
    XCTAssertEqual(link.base.granted?.data, 0x2000)
    XCTAssertEqual(link.base.granted?.bytes, 4096)
    XCTAssertEqual(link.base.granted?.deviceWrites, true)
    XCTAssertEqual(link.base.granted?.list, 0x1000)
    link.retire(data: 0x2000, bytes: 4096, list: 0x1000)
    XCTAssertEqual(link.base.retired?.data, 0x2000)
    XCTAssertEqual(link.base.retired?.bytes, 4096)
    XCTAssertEqual(link.base.retired?.list, 0x1000)
    link.notify(queue: 2)
    link.fault(queue: 2)
    XCTAssertEqual(link.base.notifications, [2])
    XCTAssertEqual(link.base.faults, [2])
    let ticket = BlockTicket(
      command: BlockCommand(op: .read, lba: 0, blocks: 1, qos: .standard, queue: 2),
      id: 9, state: .issued, replay: false)
    link.observe(.request(ticket, queue: 2, epoch: 7))
    XCTAssertEqual(link.base.events, [.request(ticket, queue: 2, epoch: 7)])
    guard case .removed = link.wait(queue: 2) else {
      XCTFail("the base link's wait event was not forwarded")
      return
    }
  }
}
