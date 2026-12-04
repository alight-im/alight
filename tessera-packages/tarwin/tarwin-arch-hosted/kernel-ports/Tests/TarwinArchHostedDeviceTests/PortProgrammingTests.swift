import Foundation
import TarwinArchHostedMachine
import TarwinDevice
import XCTest

@testable import TarwinArchHostedDevice

private final class InterruptLines: @unchecked Sendable {
  private let lock = NSLock()
  private var taken: [Int] = []

  func append(_ interrupt: HostedInterrupt) {
    guard case .line(let line) = interrupt.source else { return }
    lock.lock()
    taken.append(line)
    lock.unlock()
  }

  var values: [Int] {
    lock.lock()
    defer { lock.unlock() }
    return taken
  }
}

private final class PortProgrammingCard: HostedDeviceRegisters, @unchecked Sendable {
  func load(offset: UInt64, width: Int) -> UInt64 { 0 }
  func store(offset: UInt64, width: Int, value: UInt64) {}
}

private final class ResetKinds: @unchecked Sendable {
  private let lock = NSLock()
  private var taken: [HostedPCIResetKind] = []

  func append(_ kind: HostedPCIResetKind) {
    lock.lock()
    taken.append(kind)
    lock.unlock()
  }

  var values: [HostedPCIResetKind] {
    lock.lock()
    defer { lock.unlock() }
    return taken
  }
}

private func hostedTestHierarchy(
  machine: HostedMachine, endpoint: inout HostedPCIFunctionDescription
) throws -> (
  bridge: HostedPCIHostBridge, port: HostedPCIFunction, function: HostedPCIFunction,
  portRequester: UInt16, functionRequester: UInt16, access: HostedPCIConfigurationAccess
) {
  let bridge = try XCTUnwrap(
    HostedPCIHostBridge(
      machine: machine, firstBus: 0, lastBus: 7,
      memoryBase: 0x8000_0000, memoryBytes: 0x1000_0000))
  let port = try XCTUnwrap(bridge.addRootPort(device: 1))
  let function = try XCTUnwrap(bridge.insert(endpoint, below: port))
  machine.advanceCounter(by: 100_000_000)

  var access = HostedPCIConfigurationAccess(bridge: bridge)
  let portRequester = try XCTUnwrap(port.address).requester
  // Primary 0, secondary 1, subordinate 1.
  access.write32(
    segment: bridge.segment, requester: portRequester, offset: 0x18,
    value: 0 | 1 << 8 | 1 << 16)
  // The port forwards the first megabyte of the bridge aperture: base and
  // limit are both 0x8000 in the registers' 1 MiB granularity.
  access.write32(
    segment: bridge.segment, requester: portRequester, offset: 0x20,
    value: 0x8000_8000)
  let functionRequester = try XCTUnwrap(function.address).requester
  // Both the function and the port above it may master the bus.
  access.write32(segment: bridge.segment, requester: portRequester, offset: 4, value: 6)
  access.write32(segment: bridge.segment, requester: functionRequester, offset: 4, value: 6)
  return (bridge, port, function, portRequester, functionRequester, access)
}

/// tarwin-device's reset, MSI and MSI-X hardware sequencers over the hosted
/// PCI hierarchy. The hardware is not scripted: the sequencers make the
/// accesses, the hosted function answers as its registers dictate, and the
/// machine's interrupt remapper either receives the message or it does not.
final class HostedPortProgrammingTests: XCTestCase {
  func testMsiProgrammingAndActivationDeliverTheRemappedVector() throws {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, lineCount: 4, messageVectorCount: 8, counter: .manual(start: 0)))
    var description = HostedPCIFunctionDescription(
      vendor: 0x1af4, device: 0x1001, classCode: 0x01_0802)
    description.messageVectors = 4
    let (bridge, _, endpoint, _, requester, _) = try hostedTestHierarchy(
      machine: machine, endpoint: &description)

    let slot = bridge.messageSlot(requester: requester)
    let vectors = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 4, target: 0))
    let capability = MsiCapability(
      offset: 0x50, capableVectorCount: 4, uses64BitAddress: true,
      perVectorMasking: true, maskOffset: 0x60, pendingOffset: 0x64)
    let assignment = try XCTUnwrap(
      MsiVectorAssignment(
        count: 4, messageAddress: HostedPCIHostBridge.messageAddress,
        messageData: UInt16(vectors[0])))
    var platform = try XCTUnwrap(HostedPCIMsiConfig(bridge: bridge, requester: requester))
    var programming = try XCTUnwrap(
      MsiVectorProgramming(capability: capability, assignment: assignment))
    XCTAssertTrue(programming.advance(platform: &platform))

    // Every allocated vector starts masked. Vector two's message waits in
    // the function's pending bits until activation clears exactly its mask.
    XCTAssertEqual(endpoint.signalMessage(2), .pending)
    var activation = try XCTUnwrap(
      MsiVectorActivation(capability: capability, assignment: assignment, vector: 2))
    XCTAssertTrue(activation.advance(platform: &platform))

    let seen = InterruptLines()
    machine.setInterruptHandler { seen.append($0) }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(seen.values, [vectors[2]])

    // Another vector is still masked, and a substituted message is not
    // unmasked by mistake: activation verifies first and leaves the bit set.
    XCTAssertEqual(endpoint.signalMessage(1), .pending)
    var access = HostedPCIConfigurationAccess(bridge: bridge)
    access.write32(
      segment: bridge.segment, requester: requester, offset: 0x5c, value: 0)
    var wrong = try XCTUnwrap(
      MsiVectorActivation(capability: capability, assignment: assignment, vector: 1))
    XCTAssertFalse(wrong.advance(platform: &platform))
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(seen.values, [vectors[2]])
  }

  func testMsiXProgrammingWritesEntriesMaskedAndActivationPublishesOne() throws {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, lineCount: 4, messageVectorCount: 8, counter: .manual(start: 0)))
    var description = HostedPCIFunctionDescription(
      vendor: 0x1af4, device: 0x1002, classCode: 0x01_0802)
    description.messageTableVectors = 4
    description.messageTableBar = 0
    let hierarchy = try hostedTestHierarchy(
      machine: machine, endpoint: &description)
    let (bridge, _, endpoint, _, requester, initialAccess) = hierarchy
    var access = initialAccess

    // Enumeration's BAR assignment: the table BAR is inside the bridge's
    // memory aperture, and the command write already made memory decode and
    // bus mastering possible.
    access.write32(
      segment: bridge.segment, requester: requester, offset: 0x10, value: 0x8000_2000)
    let table = MsiXBarStructure(barIndex: 0, offset: 0, bytes: 64)
    let capability = MsiXCapability(
      offset: 0x70, tableSize: 4, table: table,
      pendingBits: MsiXBarStructure(barIndex: 0, offset: 4096, bytes: 8))
    let slot = bridge.messageSlot(requester: requester)
    let vectors = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 2, target: 0))
    let first = try XCTUnwrap(
      MsiXVectorAssignment(
        vector: 0, messageAddress: HostedPCIHostBridge.messageAddress,
        messageData: UInt32(vectors[0])))
    let third = try XCTUnwrap(
      MsiXVectorAssignment(
        vector: 2, messageAddress: HostedPCIHostBridge.messageAddress,
        messageData: UInt32(vectors[1])))
    var platform = try XCTUnwrap(
      HostedPCIMsiXTable(bridge: bridge, requester: requester, capability: capability))

    var assignments = [third, first]
    try assignments.withUnsafeMutableBufferPointer { buffer in
      var programming = try XCTUnwrap(
        MsiXVectorProgramming(capability: capability, assignments: buffer))
      XCTAssertTrue(programming.advance(platform: &platform), "stopped in \(programming.phase)")
    }

    // The batch leaves entries masked even though the function itself is
    // enabled. Activation proves the exact entry before publishing it.
    XCTAssertEqual(endpoint.signalMessage(0), .pending)
    var activation = try XCTUnwrap(
      MsiXEntryActivation(capability: capability, assignment: first))
    XCTAssertTrue(activation.advance(platform: &platform))

    let seen = InterruptLines()
    machine.setInterruptHandler { seen.append($0) }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(seen.values, [vectors[0]])

    XCTAssertEqual(endpoint.signalMessage(2), .pending)
    var thirdActivation = try XCTUnwrap(
      MsiXEntryActivation(capability: capability, assignment: third))
    XCTAssertTrue(thirdActivation.advance(platform: &platform))
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(seen.values, [vectors[0], vectors[1]])
  }

  func testPciFunctionResetRunsTarwinDevicesSequenceOnTheHostedHierarchy() throws {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let resets = ResetKinds()
    var description = HostedPCIFunctionDescription(
      vendor: 0x1af4, device: 0x1003, classCode: 0x01_0802)
    description.onReset = { resets.append($0) }
    description.bars[0] = try XCTUnwrap(
      HostedPCIBar(byteCount: 0x1000, registers: PortProgrammingCard()))
    let hierarchy = try hostedTestHierarchy(
      machine: machine, endpoint: &description)
    let (bridge, _, endpoint, portRequester, requester, initialAccess) = hierarchy
    var access = initialAccess

    access.write32(
      segment: bridge.segment, requester: requester, offset: 0x10, value: 0x8000_2000)
    let bus = try XCTUnwrap(
      HostedPCIResetBus(
        machine: machine, bridge: bridge,
        functionRequester: requester, bridgeRequester: portRequester))
    let routes = PciResetRoutes(express: 0x80, advanced: 0, exclusiveBus: true)
    var reset = PciFunctionReset(bus: bus, routes: routes)

    XCTAssertEqual(reset.startReset(.function), .uncertain)
    XCTAssertEqual(resets.values, [.functionLevel])
    XCTAssertEqual(endpoint.resetCount, 1)
    machine.advanceCounter(by: 100_000_000)
    XCTAssertEqual(reset.pollReset(.function), .complete)

    // The sequence restores what the function decoded before the reset, but
    // bus mastering stays off for the next driver instance to enable inside
    // its IOMMU confinement.
    let commandAndStatus = access.read32(
      segment: bridge.segment, requester: requester, offset: 4)
    XCTAssertEqual(commandAndStatus & 6, 2)
    let bar = access.read32(segment: bridge.segment, requester: requester, offset: 0x10)
    XCTAssertEqual(bar & 0xffff_fff0, 0x8000_2000)

    // Platform reset is not a PCI function reset and remains unsupported by
    // tarwin-device's PCI sequence.
    XCTAssertEqual(reset.startReset(.platform), .unsupported)
  }

  private func best(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<repetitions {
      let start = DispatchTime.now().uptimeNanoseconds
      body()
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    return best
  }

  /// Nanoseconds for repeatedly writing and verifying one MSI-X table entry
  /// through the adapter in a table of `tableVectors` entries.
  private func msiXEntryCost(tableVectors: Int, operations: Int) throws -> UInt64 {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, lineCount: 4, messageVectorCount: 8, counter: .manual(start: 0)))
    var description = HostedPCIFunctionDescription(
      vendor: 0x1af4, device: 0x1005, classCode: 0x01_0802)
    description.messageTableVectors = tableVectors
    description.messageTableBar = 0
    let hierarchy = try hostedTestHierarchy(machine: machine, endpoint: &description)
    let (bridge, _, _, _, requester, initialAccess) = hierarchy
    var access = initialAccess

    // Sixty-four kilobytes covers the largest architected table plus its
    // pending bits here and is a valid alignment for the small table too.
    access.write32(
      segment: bridge.segment, requester: requester, offset: 0x10, value: 0x8001_0000)
    let tableBytes = UInt64(tableVectors) * 16
    let pendingOffset = (tableBytes + 4095) & ~4095
    let table = MsiXBarStructure(barIndex: 0, offset: 0, bytes: tableBytes)
    let capability = MsiXCapability(
      offset: 0x70, tableSize: UInt16(tableVectors), table: table,
      pendingBits: MsiXBarStructure(barIndex: 0, offset: pendingOffset, bytes: 256))
    let slot = bridge.messageSlot(requester: requester)
    let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 1, target: 0))[0]
    let entry = UInt16(tableVectors / 2)
    let assignment = try XCTUnwrap(
      MsiXVectorAssignment(
        vector: entry, messageAddress: HostedPCIHostBridge.messageAddress,
        messageData: UInt32(vector)))
    var platform = try XCTUnwrap(
      HostedPCIMsiXTable(bridge: bridge, requester: requester, capability: capability))

    var successes = 0
    let elapsed = best(5) {
      for _ in 0..<operations {
        if platform.writeMaskedEntry(table: table, assignment: assignment),
          platform.verifyMaskedEntry(table: table, assignment: assignment)
        {
          successes += 1
        }
      }
    }
    XCTAssertEqual(successes, operations * 5)
    return elapsed
  }

  /// Writing and verifying one table entry is indexed arithmetic and one
  /// BAR access, never a scan of the table.
  func testBenchmarkMsiXEntryProgrammingDoesNotGrowWithTableSize() throws {
    let operations = 200
    _ = try msiXEntryCost(tableVectors: 4, operations: operations)
    let small = try msiXEntryCost(tableVectors: 4, operations: operations)
    let large = try msiXEntryCost(tableVectors: 2048, operations: operations)
    print(
      "MSI-X entry programming, \(operations) write/verify pairs:",
      "\(small) ns in 4 entries, \(large) ns in 2048")
    XCTAssertLessThan(large, small * 4 + 1_000_000)
  }

  func testConfigurationCompletionIsDistinctFromAnAllOnesRegister() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    var description = HostedPCIFunctionDescription(
      vendor: 0x1af4, device: 0x1004, classCode: 0x01_0802)
    let hierarchy = try hostedTestHierarchy(machine: machine, endpoint: &description)
    let (bridge, _, _, portRequester, requester, initialAccess) = hierarchy
    var access = initialAccess

    func ecamOffset(_ requester: UInt16) -> UInt64 {
      UInt64(requester >> 8) << 20 | UInt64((requester >> 3) & 0x1f) << 15
        | UInt64(requester & 7) << 12
    }

    // A present function's register may genuinely read as all ones.
    access.write32(
      segment: bridge.segment, requester: portRequester, offset: 0x28, value: 0xffff_ffff)
    XCTAssertEqual(
      bridge.configuration.loadIfPresent(offset: ecamOffset(portRequester) + 0x28, width: 4),
      0xffff_ffff)

    // The neighboring function is absent: the plain load is all ones, while
    // the completion-aware load and reset bus say that no function answered.
    let absent = requester + 1
    XCTAssertEqual(
      bridge.configuration.load(offset: ecamOffset(absent), width: 4), 0xffff_ffff)
    XCTAssertNil(bridge.configuration.loadIfPresent(offset: ecamOffset(absent), width: 4))
    var bus = try XCTUnwrap(
      HostedPCIResetBus(
        machine: machine, bridge: bridge, functionRequester: absent,
        bridgeRequester: portRequester))
    XCTAssertNil(bus.read32(.function, 0))
  }
}
