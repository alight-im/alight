import TarwinPowerFirmware
import XCTest

private struct DecodedPowerDomainIdleStates {
  var tables: DeviceTreePowerDomainIdleTables
  var states: [DeviceTreePowerDomainIdleState]
  var references: [DeviceTreePowerDomainIdleReference]
}

private func decodePowerDomainIdleStates(
  _ root: TreeNode,
  stateCapacity: Int = 64,
  referenceCapacity: Int = 64,
  depthCapacity: Int = 16
) -> Result<DecodedPowerDomainIdleStates, DeviceTreePowerDomainIdleFailure> {
  let blob = flatten(root)
  let states = UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleState>.allocate(
    capacity: stateCapacity)
  let references = UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleReference>.allocate(
    capacity: referenceCapacity)
  let depth = UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleScanFrame>.allocate(
    capacity: depthCapacity)
  depth.initialize(repeating: DeviceTreePowerDomainIdleScanFrame())
  defer {
    states.deallocate()
    references.deallocate()
    depth.deallocate()
  }
  return deviceTreePowerDomainIdleStates(
    blob, states: states, references: references, scratchNodes: depth
  ).map { tables in
    DecodedPowerDomainIdleStates(
      tables: tables,
      states: Array(states[0..<tables.stateCount]),
      references: Array(references[0..<tables.referenceCount]))
  }
}

private func domainIdleState(
  _ name: String, handle: UInt32? = nil, entry: UInt32 = 20, exit: UInt32 = 40,
  residency: UInt32 = 80, psci: UInt32? = nil, idleName: String? = nil,
  status: String? = nil, extra: [(String, TreeNode.Value)] = [],
  omitCompatible: Bool = false
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = []
  if let handle { properties.append(("phandle", .cells([handle]))) }
  if !omitCompatible { properties.append(("compatible", .text("domain-idle-state"))) }
  properties.append(("entry-latency-us", .cells([entry])))
  properties.append(("exit-latency-us", .cells([exit])))
  properties.append(("min-residency-us", .cells([residency])))
  if let psci { properties.append(("arm,psci-suspend-param", .cells([psci]))) }
  if let idleName { properties.append(("idle-state-name", .text(idleName))) }
  if let status { properties.append(("status", .text(status))) }
  properties.append(contentsOf: extra)
  return TreeNode(name, properties)
}

private func powerDomainProvider(
  _ name: String, handle: UInt32? = nil, cells: UInt32? = 0,
  references: [UInt32] = [], status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = []
  if let handle { properties.append(("phandle", .cells([handle]))) }
  if let cells { properties.append(("#power-domain-cells", .cells([cells]))) }
  if !references.isEmpty { properties.append(("domain-idle-states", .cells(references))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func domainIdleBoard() -> TreeNode {
  TreeNode(
    "", [],
    [
      powerDomainProvider(
        "power-controller@12340000", handle: 5, cells: 0, references: [20, 21]),
      TreeNode(
        "domain-idle-states", [],
        [
          domainIdleState(
            "domain-retention", handle: 20, entry: 20, exit: 40, residency: 80,
            psci: 0x10, idleName: "retention"),
          domainIdleState(
            "domain-off", handle: 21, entry: 90, exit: 250, residency: 1_000,
            idleName: "off"),
        ]),
    ])
}

final class DeviceTreePowerDomainIdleStateTests: XCTestCase {
  func testStatesAndForwardProviderReferencesDecodeExactly() throws {
    let tree = domainIdleBoard()
    let blob = flatten(tree)
    let decoded = try decodePowerDomainIdleStates(tree).get()

    XCTAssertEqual(decoded.tables, DeviceTreePowerDomainIdleTables(stateCount: 2, referenceCount: 2))
    XCTAssertEqual(decoded.states.map(\.handle), [20, 21])
    let retention = decoded.states[0]
    XCTAssertTrue(retention.isNamed("domain-retention", in: blob))
    XCTAssertTrue(retention.idleStateIsNamed("retention", in: blob))
    XCTAssertEqual(retention.entryLatencyMicroseconds, 20)
    XCTAssertEqual(retention.exitLatencyMicroseconds, 40)
    XCTAssertEqual(retention.minimumResidencyMicroseconds, 80)
    XCTAssertEqual(retention.psciSuspendParameter, 0x10)
    XCTAssertTrue(retention.enabled)

    XCTAssertEqual(decoded.references.count, 2)
    let first = decoded.references[0]
    XCTAssertTrue(first.providerIsNamed("power-controller@12340000", in: blob))
    XCTAssertTrue(first.stateIsNamed("domain-retention", in: blob))
    XCTAssertEqual(first.providerHandle, 5)
    XCTAssertEqual(first.powerDomainCells, 0)
    XCTAssertEqual(first.stateHandle, 20)
    XCTAssertEqual(first.referenceIndex, 0)
    XCTAssertNotEqual(first.referenceOffset, 0)
    XCTAssertEqual(decoded.references[1].referenceIndex, 1)
    XCTAssertEqual(decoded.references[1].stateHandle, 21)
    XCTAssertLessThan(first.referenceOffset, decoded.references[1].referenceOffset)
  }

  func testHandlelessStateCanExistButCannotBeReferenced() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "domain-idle-states", [],
          [domainIdleState("domain-retention", idleName: "retention")])
      ])
    let decoded = try decodePowerDomainIdleStates(tree).get()
    XCTAssertEqual(decoded.tables.stateCount, 1)
    XCTAssertEqual(decoded.tables.referenceCount, 0)
    XCTAssertEqual(decoded.states[0].handle, 0)

    let referencedZero = TreeNode(
      "", [],
      [
        powerDomainProvider("power-controller", references: [0]),
        TreeNode(
          "domain-idle-states", [],
          [domainIdleState("domain-retention")]),
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(referencedZero).failure, .malformedReference)
  }

  func testMalformedStateShapeAndClosedVocabularyAreRejected() {
    let missingLatency = TreeNode(
      "", [],
      [
        TreeNode(
          "domain-idle-states", [],
          [
            TreeNode(
              "domain-retention",
              [
                ("phandle", .cells([20])),
                ("compatible", .text("domain-idle-state")),
                ("entry-latency-us", .cells([20])),
                ("exit-latency-us", .cells([40])),
              ])
          ])
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(missingLatency).failure, .malformedState)

    let wrongPrefix = TreeNode(
      "", [],
      [
        TreeNode(
          "domain-idle-states", [],
          [domainIdleState("retention", handle: 20)])
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(wrongPrefix).failure, .malformedState)

    let unknownProperty = TreeNode(
      "", [],
      [
        TreeNode(
          "domain-idle-states", [],
          [
            domainIdleState(
              "domain-retention", handle: 20, extra: [("power-save-level", .cells([1]))])
          ])
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(unknownProperty).failure, .malformedState)

    let nested = TreeNode(
      "", [],
      [
        TreeNode(
          "domain-idle-states", [],
          [
            TreeNode(
              "domain-retention",
              [
                ("phandle", .cells([20])),
                ("compatible", .text("domain-idle-state")),
                ("entry-latency-us", .cells([20])),
                ("exit-latency-us", .cells([40])),
                ("min-residency-us", .cells([80])),
              ],
              [TreeNode("nested")])
          ])
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(nested).failure, .malformedState)
  }

  func testReferencesToUnknownDisabledOrNonProviderTargetsAreRejected() {
    let unknown = TreeNode(
      "", [],
      [
        powerDomainProvider("power-controller", references: [99]),
        TreeNode(
          "domain-idle-states", [],
          [domainIdleState("domain-retention", handle: 20)]),
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(unknown).failure, .malformedReference)

    let disabledTarget = TreeNode(
      "", [],
      [
        powerDomainProvider("power-controller", references: [20]),
        TreeNode(
          "domain-idle-states", [],
          [domainIdleState("domain-retention", handle: 20, status: "disabled")]),
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(disabledTarget).failure, .malformedReference)

    let disabledContainer = TreeNode(
      "", [],
      [
        powerDomainProvider("power-controller", references: [20]),
        TreeNode(
          "domain-idle-states", [("status", .text("disabled"))],
          [domainIdleState("domain-retention", handle: 20)]),
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(disabledContainer).failure, .malformedReference)

    let missingCells = TreeNode(
      "", [],
      [
        powerDomainProvider("power-controller", cells: nil, references: [20]),
        TreeNode(
          "domain-idle-states", [],
          [domainIdleState("domain-retention", handle: 20)]),
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(missingCells).failure, .malformedReference)
  }

  func testDisabledProviderProducesNoRowsAndDoesNotValidateTargets() throws {
    let tree = TreeNode(
      "", [],
      [powerDomainProvider("power-controller", references: [99], status: "disabled")])
    let decoded = try decodePowerDomainIdleStates(tree).get()
    XCTAssertEqual(decoded.tables.stateCount, 0)
    XCTAssertEqual(decoded.tables.referenceCount, 0)
  }

  func testDuplicateStatePhandlesAreRejected() {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "domain-idle-states", [],
          [
            domainIdleState("domain-retention", handle: 20),
            domainIdleState("domain-off", handle: 20),
          ])
      ])
    XCTAssertEqual(decodePowerDomainIdleStates(tree).failure, .malformedState)
  }

  func testOutputAndDepthCapacitiesAreExact() {
    let tree = domainIdleBoard()
    XCTAssertEqual(decodePowerDomainIdleStates(tree, stateCapacity: 1).failure, .capacity)
    XCTAssertEqual(decodePowerDomainIdleStates(tree, referenceCapacity: 1).failure, .capacity)
    XCTAssertEqual(decodePowerDomainIdleStates(tree, depthCapacity: 1).failure, .capacity)
  }

  func testAReferenceFailureLeavesReferenceOutputStorageUntouched() {
    let tree = TreeNode(
      "", [],
      [
        powerDomainProvider("power-controller", references: [99]),
        TreeNode(
          "domain-idle-states", [],
          [domainIdleState("domain-retention", handle: 20)]),
      ])
    let blob = flatten(tree)
    let states = UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleState>.allocate(capacity: 1)
    let output = UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleReference>.allocate(capacity: 1)
    let depth = UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleScanFrame>.allocate(capacity: 4)
    depth.initialize(repeating: DeviceTreePowerDomainIdleScanFrame())
    defer {
      states.deallocate()
      output.deallocate()
      depth.deallocate()
    }
    let bytes = UnsafeMutableRawBufferPointer(
      start: output.baseAddress, count: MemoryLayout<DeviceTreePowerDomainIdleReference>.stride)
    bytes.initializeMemory(as: UInt8.self, repeating: 0xa5)
    XCTAssertEqual(
      deviceTreePowerDomainIdleStates(
        blob, states: states, references: output, scratchNodes: depth
      ).failure,
      .malformedReference)
    XCTAssertEqual(bytes[0], 0xa5)
  }

  /// Reference validation bisects the sorted state table once per reference
  /// rather than scanning every idle state once per provider edge.
  func testDecodeScalesWithPowerDomainIdleReferences() throws {
    func tree(_ referenceCount: Int) -> TreeNode {
      var states: [TreeNode] = []
      var providers: [TreeNode] = []
      for index in 0..<referenceCount {
        let handle = UInt32(index + 1)
        states.append(
          domainIdleState(
            "domain-state-\(index)", handle: handle,
            entry: UInt32(10 + index % 7), exit: UInt32(20 + index % 11),
            residency: UInt32(80 + index % 13)))
        providers.append(
          powerDomainProvider(
            "power-controller-\(index)", handle: UInt32(10_000 + index),
            cells: 0, references: [handle]))
      }
      return TreeNode("", [], providers + [TreeNode("domain-idle-states", [], states)])
    }
    func nanosecondsPerReference(_ referenceCount: Int) throws -> Double {
      let blob = flatten(tree(referenceCount))
      let states = UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleState>.allocate(
        capacity: referenceCount)
      let references = UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleReference>.allocate(
        capacity: referenceCount)
      let depth = UnsafeMutableBufferPointer<DeviceTreePowerDomainIdleScanFrame>.allocate(
        capacity: 4)
      depth.initialize(repeating: DeviceTreePowerDomainIdleScanFrame())
      defer {
        states.deallocate()
        references.deallocate()
        depth.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = deviceTreePowerDomainIdleStates(
          blob, states: states, references: references, scratchNodes: depth)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(try result.get().referenceCount, referenceCount)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(referenceCount))
      }
      return best
    }
    let small = try nanosecondsPerReference(64)
    let large = try nanosecondsPerReference(1_024)
    print("devicetree power-domain idle states: \(small) ns/reference at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 100) * 8)
  }
}
