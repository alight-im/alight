import TarwinPowerFirmware
import XCTest

private struct DecodedRegulators {
  var tables: DeviceTreeFirmwareLinkTables
  var providers: [DeviceTreeFirmwareProvider]
  var references: [DeviceTreeFirmwareReference]
}

private func decodeRegulators(
  _ root: TreeNode, providerCapacity: Int = 32, referenceCapacity: Int = 128,
  scratchCapacity: Int = 16
) -> Result<DecodedRegulators, DeviceTreeFirmwareLinkFailure> {
  let blob = flatten(root)
  let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(
    capacity: providerCapacity)
  let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(
    capacity: referenceCapacity)
  let referenceScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(
    capacity: referenceCapacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreeRegulatorScanFrame>.allocate(
    capacity: scratchCapacity)
  scratch.initialize(repeating: DeviceTreeRegulatorScanFrame())
  defer {
    providers.deallocate()
    references.deallocate()
    referenceScratch.deallocate()
    scratch.deallocate()
  }
  let result = deviceTreeRegulators(
    blob, providers: providers, references: references,
    scratchReferences: referenceScratch, scratchNodes: scratch)
  return result.map {
    DecodedRegulators(
      tables: $0, providers: Array(providers[0..<$0.providerCount]),
      references: Array(references[0..<$0.referenceCount]))
  }
}

private func regulator(
  _ name: String, handle: UInt32?, status: String? = nil,
  supplies: [(String, UInt32)] = [], extraProperties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("regulator-name", .text(name))]
  if let handle { properties.append(("phandle", .cells([handle]))) }
  for (supply, target) in supplies {
    properties.append(("\(supply)-supply", .cells([target])))
  }
  properties += extraProperties
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func supplyConsumer(
  _ name: String, supplies: [(String, UInt32)], status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = supplies.map {
    ("\($0)-supply", .cells([$1]))
  }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

final class DeviceTreeRegulatorLinkTests: XCTestCase {
  func testSuppliesDecodeInTreeOrderWithExactRolesAndProviderChain() throws {
    let tree = TreeNode(
      "", [],
      [
        regulator("vdd-main", handle: 3),
        regulator("vdd-io", handle: 7, supplies: [("vin", 3)]),
        supplyConsumer("soc@0", supplies: [("vdd", 3), ("vddio", 7)]),
      ])
    let decoded = try decodeRegulators(tree).get()
    let blob = flatten(tree)
    XCTAssertTrue(
      decoded.tables.providerCount == 2 && decoded.tables.referenceCount == 3
        && decoded.providers.map(\.handle) == [3, 7]
        && decoded.references.map(\.providerHandle) == [3, 3, 7]
        && decoded.references[0].isNamed("vin", in: blob)
        && decoded.references[0].consumerIsNamed("vdd-io", in: blob)
        && decoded.references[1].isNamed("vdd", in: blob)
        && decoded.references[2].isNamed("vddio", in: blob)
        && decoded.references.allSatisfy { $0.specifierCells == 0 })
  }

  func testSupplyNamesWithHyphensKeepTheWholeRole() throws {
    let tree = TreeNode(
      "", [],
      [
        regulator("rail", handle: 4),
        supplyConsumer("device@0", supplies: [("vdd-io", 4)]),
      ])
    let decoded = try decodeRegulators(tree).get()
    XCTAssertTrue(decoded.references[0].isNamed("vdd-io", in: flatten(tree)))
  }

  func testUnreferencedRegulatorEvidenceIsAProviderButAPlainPhandleIsNot() throws {
    let tree = TreeNode(
      "", [],
      [
        regulator("idle-rail", handle: 5),
        TreeNode("clock", [("phandle", .cells([UInt32(9)]))]),
        regulator("rail", handle: 4),
        supplyConsumer("device@0", supplies: [("vdd", 4)]),
      ])
    let decoded = try decodeRegulators(tree).get()
    XCTAssertTrue(
      decoded.providers.count == 2 && decoded.providers.contains { $0.handle == 5 }
        && !decoded.providers.contains { $0.handle == 9 })
  }

  func testAPlainPhandleNodeCanBeAProviderWhenASupplyTargetsIt() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode("fixed-rail", [("phandle", .cells([UInt32(4)]))]),
        supplyConsumer("device@0", supplies: [("vdd", 4)]),
      ])
    let decoded = try decodeRegulators(tree).get()
    XCTAssertTrue(decoded.providers.count == 1 && decoded.providers[0].handle == 4)
  }

  func testASuspendStateChildIsNotEvidenceForAnotherRegulatorProvider() throws {
    var rail = regulator("rail", handle: 4)
    rail.children.append(
      TreeNode("regulator-state-mem", [("regulator-on-in-suspend", .empty)]))
    let tree = TreeNode("", [], [rail])
    let decoded = try decodeRegulators(tree).get()
    XCTAssertTrue(decoded.providers.count == 1 && decoded.providers[0].handle == 4)
  }

  func testDisabledConsumersProduceNoLinksAndDoNotValidateTheirTargets() throws {
    let tree = TreeNode(
      "", [],
      [
        regulator("rail", handle: 4),
        supplyConsumer("off@0", supplies: [("vdd", 99)], status: "disabled"),
        supplyConsumer("on@0", supplies: [("vdd", 4)]),
      ])
    let decoded = try decodeRegulators(tree, referenceCapacity: 1).get()
    XCTAssertTrue(
      decoded.tables.referenceCount == 1 && decoded.references[0].consumerIsNamed("on@0", in: flatten(tree)))
  }

  func testADisabledParentRollsBackOnlyItsOwnSupplies() throws {
    let tree = TreeNode(
      "", [],
      [
        regulator("rail", handle: 4),
        TreeNode(
          "bus@0",
          [("vdd-supply", .cells([UInt32(99)])), ("status", .text("disabled"))],
          [supplyConsumer("child@0", supplies: [("vdd", 4)])]),
      ])
    let decoded = try decodeRegulators(tree, referenceCapacity: 1).get()
    XCTAssertTrue(
      decoded.tables.referenceCount == 1
        && decoded.references[0].consumerIsNamed("child@0", in: flatten(tree)))
  }

  func testAReferenceToAnUnknownOrDisabledProviderIsMalformed() throws {
    let unknown = TreeNode(
      "", [],
      [supplyConsumer("device@0", supplies: [("vdd", 99)])])
    XCTAssertEqual(decodeRegulators(unknown).failure, .malformedReference)

    let disabled = TreeNode(
      "", [],
      [
        regulator("rail", handle: 4, status: "disabled"),
        supplyConsumer("device@0", supplies: [("vdd", 4)]),
      ])
    XCTAssertEqual(decodeRegulators(disabled).failure, .malformedReference)
  }

  func testASupplyMustBeExactlyOneValidPhandle() throws {
    let badLength = TreeNode(
      "", [],
      [
        regulator("rail", handle: 4),
        TreeNode("device@0", [("vdd-supply", .cells([4, 0]))]),
      ])
    XCTAssertEqual(decodeRegulators(badLength).failure, .malformedReference)

    let zero = TreeNode(
      "", [],
      [
        regulator("rail", handle: 4),
        TreeNode("device@0", [("vdd-supply", .cells([0]))]),
      ])
    XCTAssertEqual(decodeRegulators(zero).failure, .malformedReference)
  }

  func testADuplicateSupplyPositionIsMalformed() throws {
    let tree = TreeNode(
      "", [],
      [
        regulator("rail", handle: 4),
        TreeNode(
          "device@0",
          [("vdd-supply", .cells([4])), ("vdd-supply", .cells([4]))]),
      ])
    XCTAssertEqual(decodeRegulators(tree).failure, .malformedReference)
  }

  func testDuplicateProviderHandlesAreMalformedAcrossTheRegulatorNamespace() throws {
    let tree = TreeNode(
      "", [],
      [
        regulator("first", handle: 4),
        regulator("second", handle: 4),
      ])
    XCTAssertEqual(decodeRegulators(tree).failure, .malformedProvider)
  }

  func testShortStorageAndNodeDepthScratchAreCapacityFailures() throws {
    let tree = TreeNode(
      "", [],
      [
        regulator("rail", handle: 4),
        TreeNode("soc", [], [supplyConsumer("device@0", supplies: [("vdd", 4)])]),
      ])
    XCTAssertEqual(decodeRegulators(tree, referenceCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeRegulators(tree, providerCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeRegulators(tree, scratchCapacity: 2).failure, .capacity)
  }

  func testDependenciesCollapseSeveralSuppliesFromOneProvider() throws {
    let tree = TreeNode(
      "", [],
      [
        regulator("rail", handle: 4),
        supplyConsumer("device@0", supplies: [("vdd", 4),("vddio", 4)]),
      ])
    let decoded = try decodeRegulators(tree).get()
    let edges = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkDependency>.allocate(capacity: 2)
    defer { edges.deallocate() }
    let count = decoded.references.withUnsafeBufferPointer { references in
      decoded.providers.withUnsafeBufferPointer { providers in
        deviceTreeFirmwareLinkDependencies(
          references: references, providers: providers, into: edges)
      }
    }
    XCTAssertTrue(count == 1 && edges[0].providerHandle == 4)
  }

  /// Decoding is a constant number of tree passes plus reference/provider
  /// heapsorts: cost stays proportional to supplies rather than growing with
  /// the square of consumers.
  func testDecodeScalesWithSuppliesNotWithConsumersSquared() throws {
    func tree(_ consumers: Int) -> TreeNode {
      var children = [regulator("rail", handle: 1)]
      for index in 0..<consumers {
        children.append(supplyConsumer("device\(index)@0", supplies: [("vdd", 1)]))
      }
      return TreeNode("", [], children)
    }
    func nanosecondsPerSupply(_ consumers: Int) throws -> Double {
      let root = tree(consumers)
      let blob = flatten(root)
      let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 2)
      let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(
        capacity: consumers)
      let referenceScratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(
        capacity: consumers)
      let scratch = UnsafeMutableBufferPointer<DeviceTreeRegulatorScanFrame>.allocate(capacity: 4)
      scratch.initialize(repeating: DeviceTreeRegulatorScanFrame())
      defer {
        providers.deallocate()
        references.deallocate()
        referenceScratch.deallocate()
        scratch.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = deviceTreeRegulators(
          blob, providers: providers, references: references,
          scratchReferences: referenceScratch, scratchNodes: scratch)
        clock_gettime(CLOCK_MONOTONIC, &end)
        let tables = try result.get()
        XCTAssertEqual(tables.referenceCount, consumers)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(consumers))
      }
      return best
    }
    let small = try nanosecondsPerSupply(64)
    let large = try nanosecondsPerSupply(4_096)
    print("devicetree regulator links: \(small) ns/supply at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
