import TarwinDevice
import XCTest

@testable import TarwinArchHostedDevice

/// The hosted mediated-firmware port: fixed enumeration tables, exact lease
/// admission, scalar input and output shape, malformed-answer failure and
/// direct-index behavior at scale.
final class DeviceFirmwareTests: XCTestCase {
  private func node(_ id: UInt64) -> RegistryNode {
    RegistryNode(
      id: id, parentID: 0,
      device: HardwareDevice(
        location: .firmware(id), parent: nil,
        stable: StableDeviceID(high: 0, low: id), identity: id, deviceClass: 0,
        group: nil, mmio: MmioApertureList(), wiredInterrupts: 0, powerStates: 0,
        wakeCapable: false))
  }

  private func lease(_ node: UInt64, epoch: UInt64 = 1) -> GroupLease {
    GroupLease(node: node, group: node + 100, process: node + 200, epoch: epoch)
  }

  private func service(_ inputs: UInt8, _ outputs: UInt8) throws -> FirmwareService {
    try XCTUnwrap(FirmwareService(inputs: inputs, outputs: outputs))
  }

  private func invoke(
    _ firmware: HostedDeviceFirmware, node: UInt64, lease: GroupLease, service: UInt32,
    input: [UInt64]
  ) -> FirmwareInvocation {
    input.withUnsafeBufferPointer { words in
      firmware.invoke(node: self.node(node), lease: lease, service: service, input: words)
    }
  }

  func testServiceTablesAreExactStableAndUnknownNodesAreEmpty() throws {
    let first = try service(2, 1)
    let second = try service(0, 0)
    let operation: HostedFirmwareOperation = { _, _, _, _ in .completed([]) }
    let firmware = try XCTUnwrap(
      HostedDeviceFirmware(nodes: [
        try XCTUnwrap(
          HostedFirmwareNodeServices(node: 7, services: [
            HostedFirmwareServiceBinding(service: first, operation: operation),
            HostedFirmwareServiceBinding(service: second, operation: operation),
          ]))
      ]))

    let table = firmware.services(of: node(7))
    XCTAssertEqual(Array(table), [first, second])
    XCTAssertEqual(firmware.services(of: node(7)).baseAddress, table.baseAddress)
    XCTAssertEqual(firmware.services(of: node(8)).count, 0)
    XCTAssertNil(firmware.services(of: node(8)).baseAddress)
  }

  func testDuplicateNodesAndOversizedTablesAreRefused() throws {
    let row = try service(0, 0)
    let operation: HostedFirmwareOperation = { _, _, _, _ in .completed([]) }
    let binding = HostedFirmwareServiceBinding(service: row, operation: operation)
    let first = try XCTUnwrap(HostedFirmwareNodeServices(node: 7, services: [binding]))
    let second = try XCTUnwrap(HostedFirmwareNodeServices(node: 7, services: [binding]))
    XCTAssertNil(HostedDeviceFirmware(nodes: [first, second]))
    XCTAssertNil(HostedFirmwareNodeServices(node: 8, services: []))
    XCTAssertNil(
      HostedFirmwareNodeServices(
        node: 8, services: [HostedFirmwareServiceBinding](repeating: binding, count: 257)))
  }

  func testInvocationPassesNodeLeaseServiceAndInputsExactly() throws {
    let contract = try service(2, 1)
    var observedNode: UInt64?
    var observedService: UInt32?
    var observedLease: GroupLease?
    var observedInput: [UInt64] = []
    let operation: HostedFirmwareOperation = { node, service, lease, input in
      observedNode = node
      observedService = service
      observedLease = lease
      observedInput = Array(input)
      return .completed([input[0] + input[1]])
    }
    let firmware = try XCTUnwrap(
      HostedDeviceFirmware(nodes: [
        try XCTUnwrap(
          HostedFirmwareNodeServices(node: 7, services: [
            HostedFirmwareServiceBinding(service: contract, operation: operation)
          ]))
      ]))
    let lease = lease(7, epoch: 9)
    XCTAssertTrue(firmware.publishLease(node: 7, epoch: 9))

    let answer = invoke(firmware, node: 7, lease: lease, service: 0, input: [40, 2])
    guard case .completed(let words) = answer else {
      XCTFail("a valid invocation completes")
      return
    }
    XCTAssertEqual(words.count, 1)
    XCTAssertEqual(words[0], 42)
    XCTAssertEqual(observedNode, 7)
    XCTAssertEqual(observedService, 0)
    XCTAssertEqual(observedLease, lease)
    XCTAssertEqual(observedInput, [40, 2])
    XCTAssertEqual(firmware.invocationCount(node: 7, service: 0), 1)
    XCTAssertEqual(firmware.malformedAnswerCount, 0)
    XCTAssertEqual(firmware.rejectedInvocationCount, 0)
  }

  func testServiceAdmissionFailsClosedBeforeTouchingFirmware() throws {
    let contract = try service(2, 1)
    var entered = 0
    let operation: HostedFirmwareOperation = { _, _, _, _ in
      entered += 1
      return .completed([0])
    }
    let firmware = try XCTUnwrap(
      HostedDeviceFirmware(nodes: [
        try XCTUnwrap(
          HostedFirmwareNodeServices(node: 7, services: [
            HostedFirmwareServiceBinding(service: contract, operation: operation)
          ]))
      ]))
    let activeLease = lease(7, epoch: 9)

    XCTAssertEqual(
      invoke(firmware, node: 7, lease: activeLease, service: 0, input: [1, 2]), .unsupported,
      "no lease is published yet")
    XCTAssertTrue(firmware.publishLease(node: 7, epoch: 9))
    XCTAssertEqual(
      invoke(firmware, node: 7, lease: activeLease, service: 1, input: [1, 2]), .unsupported,
      "a row outside the table is unknown")
    XCTAssertEqual(
      invoke(firmware, node: 7, lease: lease(8, epoch: 9), service: 0, input: [1, 2]),
      .unsupported, "the lease must name the invoked node")
    XCTAssertEqual(
      invoke(firmware, node: 7, lease: lease(7, epoch: 8), service: 0, input: [1, 2]),
      .unsupported, "a stale lease epoch is closed")
    XCTAssertEqual(
      invoke(firmware, node: 7, lease: activeLease, service: 0, input: [1]), .fault,
      "a scalar input count is exact")
    XCTAssertEqual(entered, 0)
    XCTAssertEqual(firmware.invocationCount(node: 7, service: 0), 0)
    XCTAssertEqual(firmware.rejectedInvocationCount, 5)
  }

  func testLeaseWithdrawalIsEpochExactAndReplacementCannotBeClosedByTheOldEpoch() throws {
    let contract = try service(0, 0)
    let operation: HostedFirmwareOperation = { _, _, _, _ in .completed([]) }
    let firmware = try XCTUnwrap(
      HostedDeviceFirmware(nodes: [
        try XCTUnwrap(
          HostedFirmwareNodeServices(node: 7, services: [
            HostedFirmwareServiceBinding(service: contract, operation: operation)
          ]))
      ]))

    XCTAssertFalse(firmware.publishLease(node: 9, epoch: 1))
    XCTAssertFalse(firmware.publishLease(node: 7, epoch: 0))
    XCTAssertTrue(firmware.publishLease(node: 7, epoch: 1))
    XCTAssertFalse(firmware.publishLease(node: 7, epoch: 2), "leases cannot overlap")
    XCTAssertEqual(firmware.publishedEpoch(node: 7), 1)
    XCTAssertFalse(firmware.withdrawLease(node: 7, epoch: 2))
    XCTAssertEqual(firmware.publishedEpoch(node: 7), 1)
    XCTAssertTrue(firmware.withdrawLease(node: 7, epoch: 1))
    XCTAssertNil(firmware.publishedEpoch(node: 7))
    XCTAssertTrue(firmware.publishLease(node: 7, epoch: 2))
    XCTAssertFalse(firmware.withdrawLease(node: 7, epoch: 1))
    XCTAssertEqual(firmware.publishedEpoch(node: 7), 2)
  }

  func testMalformedCompletedAnswersAreFaultsAndOtherOutcomesPassThrough() throws {
    let twoOutputs = try service(0, 2)
    let oneOutput = try service(0, 1)
    let shortOperation: HostedFirmwareOperation = { _, _, _, _ in .completed([1]) }
    var overflowing = FirmwareWords()
    for index in 0...maximumFirmwareServiceWords { overflowing.append(UInt64(index)) }
    let overflowOperation: HostedFirmwareOperation = { _, _, _, _ in .completed(overflowing) }
    let uncertainOperation: HostedFirmwareOperation = { _, _, _, _ in .uncertain }
    let unsupportedOperation: HostedFirmwareOperation = { _, _, _, _ in .unsupported }
    let faultOperation: HostedFirmwareOperation = { _, _, _, _ in .fault }
    let exactOperation: HostedFirmwareOperation = { _, _, _, _ in .completed([1, 2]) }
    let firmware = try XCTUnwrap(
      HostedDeviceFirmware(nodes: [
        try XCTUnwrap(
          HostedFirmwareNodeServices(node: 7, services: [
            HostedFirmwareServiceBinding(service: twoOutputs, operation: shortOperation),
            HostedFirmwareServiceBinding(service: twoOutputs, operation: overflowOperation),
            HostedFirmwareServiceBinding(service: twoOutputs, operation: uncertainOperation),
            HostedFirmwareServiceBinding(service: twoOutputs, operation: unsupportedOperation),
            HostedFirmwareServiceBinding(service: twoOutputs, operation: faultOperation),
            HostedFirmwareServiceBinding(service: twoOutputs, operation: exactOperation),
            HostedFirmwareServiceBinding(service: oneOutput, operation: { _, _, _, _ in
              .completed([])
            }),
          ]))
      ]))
    XCTAssertTrue(firmware.publishLease(node: 7, epoch: 1))
    let lease = lease(7)

    XCTAssertEqual(invoke(firmware, node: 7, lease: lease, service: 0, input: []), .fault)
    XCTAssertEqual(invoke(firmware, node: 7, lease: lease, service: 1, input: []), .fault)
    XCTAssertEqual(invoke(firmware, node: 7, lease: lease, service: 2, input: []), .uncertain)
    XCTAssertEqual(invoke(firmware, node: 7, lease: lease, service: 3, input: []), .unsupported)
    XCTAssertEqual(invoke(firmware, node: 7, lease: lease, service: 4, input: []), .fault)
    guard case .completed(let exact) = invoke(
      firmware, node: 7, lease: lease, service: 5, input: [])
    else {
      XCTFail("an exact answer completes")
      return
    }
    XCTAssertEqual(exact.count, 2)
    XCTAssertEqual(exact[0], 1)
    XCTAssertEqual(exact[1], 2)
    XCTAssertEqual(invoke(firmware, node: 7, lease: lease, service: 6, input: []), .fault)

    XCTAssertEqual(firmware.invocationCount(node: 7, service: 0), 1)
    XCTAssertEqual(firmware.invocationCount(node: 7, service: 5), 1)
    XCTAssertEqual(firmware.malformedAnswerCount, 3)
    XCTAssertEqual(firmware.rejectedInvocationCount, 0)
  }

  /// Service lookup and invocation are a node lookup plus direct row indexing,
  /// never a scan of the nodes or rows already bound. The exact durations are
  /// printed because this shared host is not a timing oracle.
  func testBenchmarkServiceLookupAndInvocationAtScale() throws {
    let nodeCount = 512
    let contract = try service(1, 1)
    let operation: HostedFirmwareOperation = { node, _, _, input in
      .completed([node + input[0]])
    }
    var nodes: [HostedFirmwareNodeServices] = []
    nodes.reserveCapacity(nodeCount)
    for index in 0..<nodeCount {
      nodes.append(
        try XCTUnwrap(
          HostedFirmwareNodeServices(node: UInt64(index + 1), services: [
            HostedFirmwareServiceBinding(service: contract, operation: operation)
          ])))
    }
    let firmware = try XCTUnwrap(HostedDeviceFirmware(nodes: nodes))
    var leases: [GroupLease] = []
    leases.reserveCapacity(nodeCount)
    for index in 0..<nodeCount {
      let node = UInt64(index + 1)
      XCTAssertTrue(firmware.publishLease(node: node, epoch: 1))
      leases.append(lease(node))
    }
    let input: [UInt64] = [3]
    let clock = ContinuousClock()
    var rows = 0
    let lookup = clock.measure {
      for index in 0..<nodeCount {
        rows += firmware.services(of: node(UInt64(index + 1))).count
      }
    }
    XCTAssertEqual(rows, nodeCount)
    let invocation = input.withUnsafeBufferPointer { words in
      clock.measure {
        for lease in leases {
          for _ in 0..<2 {
            _ = firmware.invoke(node: node(lease.node), lease: lease, service: 0, input: words)
          }
        }
      }
    }
    func nanoseconds(_ duration: Duration) -> Double {
      Double(duration.components.seconds) * 1e9 + Double(duration.components.attoseconds) / 1e9
    }
    print(
      "hosted-device-firmware: lookup \(Int(nanoseconds(lookup)) / nodeCount) ns, "
        + "invocation \(Int(nanoseconds(invocation)) / (nodeCount * 2)) ns per operation")
    for index in 0..<nodeCount {
      XCTAssertEqual(firmware.invocationCount(node: UInt64(index + 1), service: 0), 2)
    }
    XCTAssertEqual(firmware.rejectedInvocationCount, 0)
  }
}
