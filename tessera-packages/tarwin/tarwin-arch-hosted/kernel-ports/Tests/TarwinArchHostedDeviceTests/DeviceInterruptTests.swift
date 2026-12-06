import Foundation
import TarwinArchHostedMachine
import TarwinDevice
import TarwinDeviceKernel
import XCTest

@testable import TarwinArchHostedDevice

private final class InterruptRecord: @unchecked Sendable {
  private let lock = NSLock()
  private var interrupts: [HostedInterrupt] = []

  func append(_ interrupt: HostedInterrupt) {
    lock.lock()
    interrupts.append(interrupt)
    lock.unlock()
  }

  var values: [HostedInterrupt] {
    lock.lock()
    defer { lock.unlock() }
    return interrupts
  }
}

private func lease(node: UInt64, process: UInt64 = 20, epoch: UInt64 = 1) -> GroupLease {
  GroupLease(node: node, group: node + 1, process: process, epoch: epoch)
}

private func ownedVectors(_ machine: HostedMachine, slot: UInt64) -> [Int] {
  (machine.lineCount..<(machine.lineCount + machine.messageVectorCount)).filter {
    machine.messageVectorOwner($0) == slot
  }
}

/// The device kernel's interrupt hardware port over real hosted wired lines
/// and interrupt-remapped message vectors.
final class HostedDeviceInterruptTests: XCTestCase {
  func testVectorsAreBornMaskedThenCompleteExactlyOncePerDelivery() throws {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, lineCount: 2, messageVectorCount: 4, counter: .manual(start: 0)))
    let slot: UInt64 = 90
    var port = HostedDeviceInterrupts(
      machine: machine,
      wiring: HostedDeviceInterruptWiring(
        wired: [], messageSlots: [7: slot], processTargets: [20: 0]))
    let deviceLease = lease(node: 7)
    XCTAssertTrue(port.allocateVectors(lease: deviceLease, first: 2, count: 2, route: 30))
    let vectors = ownedVectors(machine, slot: slot)
    XCTAssertEqual(vectors.count, 2)

    let record = InterruptRecord()
    machine.setInterruptHandler { record.append($0) }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      for vector in vectors { XCTAssertTrue(machine.signalMessage(from: slot, vector: vector)) }
      machine.pollInterrupts()
      XCTAssertEqual(record.values.count, 0, "the protocol receives allocation masked")
    }

    let object = DeviceInterruptLine(lease: deviceLease, wired: false, index: 2, route: 30)
    port.unmask(object)
    let first = try XCTUnwrap(vectors.first)
    XCTAssertEqual(port.route(forHardwareLine: first), 30)
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(machine.signalMessage(from: slot, vector: first))
      machine.pollInterrupts()
    }
    XCTAssertEqual(record.values.count, 1)
    let delivery = try XCTUnwrap(record.values.first)
    XCTAssertEqual(delivery.source, .line(first))
    XCTAssertTrue(port.acknowledgeAndMask(delivery))

    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(machine.signalMessage(from: slot, vector: first))
      machine.pollInterrupts()
      XCTAssertEqual(record.values.count, 1, "the machine keeps an acknowledged vector masked")
    }

    // KernelDeviceSpace's completion path calls unmask again. The adapter
    // turns that into completion of the delivery sequence it recorded.
    port.unmask(object)
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(record.values.count, 2, "the message latched while masked is delivered")
    XCTAssertEqual(record.values.last?.source, .line(first))

    port.releaseVectors(lease: deviceLease, first: 2, count: 2)
    XCTAssertTrue(ownedVectors(machine, slot: slot).isEmpty)
    XCTAssertNil(port.route(forHardwareLine: first))
  }

  func testAWiredLineUsesBoardWiringAndSequenceCheckedCompletion() throws {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 2, lineCount: 2, counter: .manual(start: 0)))
    var port = HostedDeviceInterrupts(
      machine: machine,
      wiring: HostedDeviceInterruptWiring(
        wired: [
          HostedDeviceWiredInterrupt(
            node: 3, index: 1, line: 0, target: 1, trigger: .level)
        ],
        messageSlots: [:]))
    let deviceLease = lease(node: 3)
    let object = DeviceInterruptLine(lease: deviceLease, wired: true, index: 1, route: 12)
    port.unmask(object)
    XCTAssertEqual(port.route(forHardwareLine: 0), 12)

    let record = InterruptRecord()
    machine.setInterruptHandler { record.append($0) }
    let cpu = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      while record.values.count < 1 { machine.waitForInterrupt() }
    })
    XCTAssertTrue(machine.setLineLevel(0, asserted: true))
    cpu.join()
    XCTAssertEqual(record.values.first?.source, .line(0))
    XCTAssertEqual(record.values.first?.cpu, 1)

    XCTAssertTrue(machine.setLineLevel(0, asserted: false))
    let delivery = try XCTUnwrap(record.values.first)
    XCTAssertTrue(port.acknowledgeAndMask(delivery))
    port.unmask(object)
    machine.run(cpu: 1) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(record.values.count, 1, "completion alone is not a new interrupt")
    XCTAssertTrue(machine.setLineLevel(0, asserted: true))
    machine.run(cpu: 1) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(record.values.count, 2)
    XCTAssertEqual(record.values.last?.cpu, 1)
  }

  func testRefusalsAllocateNothingAndReleasedSlotsCanBeUsedAgain() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, messageVectorCount: 3))
    var port = HostedDeviceInterrupts(
      machine: machine,
      wiring: HostedDeviceInterruptWiring(
        wired: [], messageSlots: [7: 90, 8: 91], processTargets: [20: 0]),
      allocationCapacity: 1)
    let free = machine.freeMessageVectorCount
    let deviceLease = lease(node: 7)
    XCTAssertFalse(
      port.allocateVectors(lease: lease(node: 9), first: 0, count: 1, route: 0),
      "a node with no interrupt-remapping slot cannot allocate")
    XCTAssertEqual(machine.freeMessageVectorCount, free)
    XCTAssertTrue(port.allocateVectors(lease: deviceLease, first: 0, count: 2, route: 0))
    XCTAssertFalse(
      port.allocateVectors(lease: lease(node: 8), first: 0, count: 1, route: 1),
      "the fixed record capacity refuses growth in the device lock")
    XCTAssertEqual(machine.freeMessageVectorCount, free - 2, "a refusal owns no vector")
    port.releaseVectors(lease: deviceLease, first: 0, count: 2)
    XCTAssertEqual(machine.freeMessageVectorCount, free)
    XCTAssertTrue(port.allocateVectors(lease: lease(node: 8), first: 0, count: 1, route: 1))
  }

  /// Allocation and release metadata costs stay proportional to a batch, not
  /// to the number of devices or vectors already live. The result is printed
  /// rather than turned into a wall-clock pass/fail on the shared host.
  func testBenchmarkVectorAllocationAndReleaseAtScale() throws {
    let batches = 256
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, messageVectorCount: batches, counter: .manual(start: 0)))
    var slots: [UInt64: UInt64] = [:]
    var targets: [UInt64: Int] = [:]
    for index in 0..<batches {
      slots[UInt64(index + 1)] = UInt64(1000 + index)
      targets[UInt64(index + 20)] = 0
    }
    var port = HostedDeviceInterrupts(
      machine: machine,
      wiring: HostedDeviceInterruptWiring(
        wired: [], messageSlots: slots, processTargets: targets),
      allocationCapacity: batches)
    var leases: [GroupLease] = []
    leases.reserveCapacity(batches)
    for index in 0..<batches {
      leases.append(
        GroupLease(
          node: UInt64(index + 1), group: UInt64(index + 100), process: UInt64(index + 20),
          epoch: 1))
    }
    let clock = ContinuousClock()
    let allocation = clock.measure {
      for lease in leases {
        XCTAssertTrue(port.allocateVectors(lease: lease, first: 0, count: 1, route: 0))
      }
    }
    let release = clock.measure {
      for lease in leases {
        port.releaseVectors(lease: lease, first: 0, count: 1)
      }
    }
    func nanoseconds(_ duration: Duration) -> Double {
      Double(duration.components.seconds) * 1e9 + Double(duration.components.attoseconds) / 1e9
    }
    print(
      "hosted-device-interrupts: allocation \(Int(nanoseconds(allocation)) / batches) ns, "
        + "release \(Int(nanoseconds(release)) / batches) ns per vector batch")
    XCTAssertEqual(machine.freeMessageVectorCount, batches)
  }
}
