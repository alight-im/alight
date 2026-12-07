import TarwinPowerFirmware
import XCTest

private struct DecodedLinks {
  var tables: DeviceTreeFirmwareLinkTables
  var providers: [DeviceTreeFirmwareProvider]
  var references: [DeviceTreeFirmwareReference]
}

private func decodePower(
  _ root: TreeNode, providerCapacity: Int = 16, referenceCapacity: Int = 64,
  scratchCapacity: Int = 16
) -> Result<DecodedLinks, DeviceTreeFirmwareLinkFailure> {
  decode(root, providerCapacity: providerCapacity, referenceCapacity: referenceCapacity,
    scratchCapacity: scratchCapacity, kind: .powerDomains)
}

private func decodeClocks(
  _ root: TreeNode, providerCapacity: Int = 16, referenceCapacity: Int = 64,
  scratchCapacity: Int = 16
) -> Result<DecodedLinks, DeviceTreeFirmwareLinkFailure> {
  decode(root, providerCapacity: providerCapacity, referenceCapacity: referenceCapacity,
    scratchCapacity: scratchCapacity, kind: .clocks)
}

private func decodeResets(
  _ root: TreeNode, providerCapacity: Int = 16, referenceCapacity: Int = 64,
  scratchCapacity: Int = 16
) -> Result<DecodedLinks, DeviceTreeFirmwareLinkFailure> {
  decode(root, providerCapacity: providerCapacity, referenceCapacity: referenceCapacity,
    scratchCapacity: scratchCapacity, kind: .resets)
}

private func decodeInterconnects(
  _ root: TreeNode, providerCapacity: Int = 16, referenceCapacity: Int = 64,
  scratchCapacity: Int = 16
) -> Result<DecodedLinks, DeviceTreeFirmwareLinkFailure> {
  decode(root, providerCapacity: providerCapacity, referenceCapacity: referenceCapacity,
    scratchCapacity: scratchCapacity, kind: .interconnects)
}

private enum LinkKind {
  case powerDomains
  case clocks
  case resets
  case interconnects
}

private func decode(
  _ root: TreeNode, providerCapacity: Int, referenceCapacity: Int, scratchCapacity: Int,
  kind: LinkKind
) -> Result<DecodedLinks, DeviceTreeFirmwareLinkFailure> {
  let blob = flatten(root)
  let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(
    capacity: providerCapacity)
  let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(
    capacity: referenceCapacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(
    capacity: scratchCapacity)
  scratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
  defer {
    providers.deallocate()
    references.deallocate()
    scratch.deallocate()
  }
  let result: Result<DeviceTreeFirmwareLinkTables, DeviceTreeFirmwareLinkFailure>
  switch kind {
  case .powerDomains:
    result = deviceTreePowerDomains(
      blob, providers: providers, references: references, scratchNodes: scratch)
  case .clocks:
    result = deviceTreeClocks(
      blob, providers: providers, references: references, scratchNodes: scratch)
  case .resets:
    result = deviceTreeResets(
      blob, providers: providers, references: references, scratchNodes: scratch)
  case .interconnects:
    result = deviceTreeInterconnects(
      blob, providers: providers, references: references, scratchNodes: scratch)
  }
  return result.map {
    DecodedLinks(
      tables: $0, providers: Array(providers[0..<$0.providerCount]),
      references: Array(references[0..<$0.referenceCount]))
  }
}

private func powerProvider(_ name: String, handle: UInt32?, cells: UInt32, status: String? = nil)
  -> TreeNode
{
  var properties: [(String, TreeNode.Value)] = [("#power-domain-cells", .cells([cells]))]
  if let handle { properties.append(("phandle", .cells([handle]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func clockProvider(_ name: String, handle: UInt32?, cells: UInt32, status: String? = nil)
  -> TreeNode
{
  var properties: [(String, TreeNode.Value)] = [("#clock-cells", .cells([cells]))]
  if let handle { properties.append(("phandle", .cells([handle]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func powerConsumer(
  _ name: String, references: [UInt32], names: [String]? = nil, status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("power-domains", .cells(references))]
  if let names { properties.append(("power-domain-names", .texts(names))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func clockConsumer(
  _ name: String, references: [UInt32], names: [String]? = nil, status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("clocks", .cells(references))]
  if let names { properties.append(("clock-names", .texts(names))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func resetProvider(_ name: String, handle: UInt32?, cells: UInt32, status: String? = nil)
  -> TreeNode
{
  var properties: [(String, TreeNode.Value)] = [("#reset-cells", .cells([cells]))]
  if let handle { properties.append(("phandle", .cells([handle]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func resetConsumer(
  _ name: String, references: [UInt32], names: [String]? = nil, status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("resets", .cells(references))]
  if let names { properties.append(("reset-names", .texts(names))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func interconnectProvider(_ name: String, handle: UInt32?, cells: UInt32, status: String? = nil)
  -> TreeNode
{
  var properties: [(String, TreeNode.Value)] = [("#interconnect-cells", .cells([cells]))]
  if let handle { properties.append(("phandle", .cells([handle]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func interconnectConsumer(
  _ name: String, references: [UInt32], names: [String]? = nil, status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("interconnects", .cells(references))]
  if let names { properties.append(("interconnect-names", .texts(names))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

final class DeviceTreePowerLinkTests: XCTestCase {
  func testPowerDomainsDecodeProvidersReferencesSpecifiersAndNames() throws {
    let blob = flatten(
      TreeNode(
        "", [],
        [
          powerProvider("pd-main", handle: 8, cells: 1),
          powerProvider("pd-always", handle: 2, cells: 0),
          TreeNode(
            "soc", [],
            [
              powerConsumer("usb@1", references: [8, 3, 2], names: ["main", "always"]),
              powerConsumer("broken@1", references: [99], status: "disabled"),
            ]),
        ]))
    let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 4)
    let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(capacity: 4)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(capacity: 8)
    scratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
    defer {
      providers.deallocate()
      references.deallocate()
      scratch.deallocate()
    }
    let decoded = try deviceTreePowerDomains(
      blob, providers: providers, references: references, scratchNodes: scratch
    ).get()
    XCTAssertTrue(
      decoded.providerCount == 2 && decoded.referenceCount == 2 && providers[0].handle == 2
        && providers[1].handle == 8 && references[0].specifierCell(blob, at: 0) == 3
        && references[1].specifierCells == 0)
  }

  func testPowerReferencesKeepTheirConsumerAndNamePositions() throws {
    let tree = TreeNode(
      "", [],
      [
        powerProvider("pd", handle: 8, cells: 1),
        powerConsumer("net@0", references: [8, 7], names: ["power"]),
      ])
    let decoded = try decodePower(tree).get()
    XCTAssertTrue(
      decoded.references[0].consumerIsNamed("net@0", in: flatten(tree))
        && decoded.references[0].isNamed("power", in: flatten(tree))
        && decoded.references[0].referenceIndex == 0)
  }

  func testClocksDecodeVariableWidthSpecifiersInTreeOrder() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("fixed", handle: 5, cells: 1),
        clockProvider("mux", handle: 9, cells: 2),
        clockConsumer("gpu@0", references: [5, 7, 9, 1, 2], names: ["bus", "core"]),
      ])
    let decoded = try decodeClocks(tree).get()
    let blob = flatten(tree)
    XCTAssertTrue(
      decoded.references.count == 2 && decoded.references[0].providerHandle == 5
        && decoded.references[0].specifierCells == 1
        && decoded.references[0].specifierCell(blob, at: 0) == 7
        && decoded.references[0].specifierCell(blob, at: 1) == nil
        && decoded.references[1].providerHandle == 9
        && decoded.references[1].specifierCells == 2
        && decoded.references[1].specifierCell(blob, at: 0) == 1
        && decoded.references[1].specifierCell(blob, at: 1) == 2)
  }

  func testAProviderWithoutAPhandleIsReportedButCannotBeReferenced() throws {
    let tree = TreeNode(
      "", [],
      [
        powerProvider("anonymous", handle: nil, cells: 0),
        powerConsumer("device@0", references: [1]),
      ])
    XCTAssertEqual(decodePower(tree).failure, .malformedReference)
  }

  func testADuplicateProviderHandleIsMalformed() throws {
    let tree = TreeNode(
      "", [],
      [
        powerProvider("first", handle: 4, cells: 0),
        powerProvider("second", handle: 4, cells: 1),
      ])
    XCTAssertEqual(decodePower(tree).failure, .malformedProvider)
  }

  func testAReferenceToADisabledProviderIsMalformed() throws {
    let tree = TreeNode(
      "", [],
      [
        powerProvider("off", handle: 4, cells: 0, status: "disabled"),
        powerConsumer("device@0", references: [4]),
      ])
    XCTAssertEqual(decodePower(tree).failure, .malformedReference)
  }

  func testATruncatedSpecifierIsMalformed() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("mux", handle: 9, cells: 2),
        clockConsumer("device@0", references: [9, 1]),
      ])
    XCTAssertEqual(decodeClocks(tree).failure, .malformedReference)
  }

  func testANamesListMustMatchTheReferenceCount() throws {
    let tree = TreeNode(
      "", [],
      [
        powerProvider("pd", handle: 4, cells: 0),
        powerConsumer("device@0", references: [4], names: ["one", "two"]),
      ])
    XCTAssertEqual(decodePower(tree).failure, .malformedReference)
  }

  func testShortReferenceStorageIsCapacityFailure() throws {
    let tree = TreeNode(
      "", [],
      [
        powerProvider("pd", handle: 4, cells: 0),
        powerConsumer("device@0", references: [4]),
      ])
    XCTAssertEqual(decodePower(tree, referenceCapacity: 0).failure, .capacity)
  }

  func testShortNodeDepthScratchIsCapacityFailure() throws {
    let tree = TreeNode(
      "", [],
      [TreeNode("soc", [], [powerConsumer("device@0", references: [4])])])
    XCTAssertEqual(decodePower(tree, scratchCapacity: 1).failure, .capacity)
  }

  func testClockAndPowerNamespacesDoNotCross() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("clock", handle: 4, cells: 0),
        powerConsumer("device@0", references: [4]),
      ])
    XCTAssertEqual(decodePower(tree).failure, .malformedReference)
  }

  func testDeeplyNestedConsumersDecode() throws {
    let tree = TreeNode(
      "", [],
      [
        powerProvider("pd", handle: 4, cells: 0),
        TreeNode(
          "soc", [],
          [TreeNode("bus@0", [], [TreeNode("slot@1", [], [powerConsumer("device@0", references: [4])])])]),
      ])
    let decoded = try decodePower(tree, scratchCapacity: 5).get()
    XCTAssertEqual(decoded.references.count, 1)
  }

  func testManyProvidersAndConsumersStayExact() throws {
    var children: [TreeNode] = []
    for index in 0..<128 {
      children.append(powerProvider("pd\(index)", handle: UInt32(index + 1), cells: 1))
    }
    for index in 0..<256 {
      let provider = UInt32(index % 128 + 1)
      children.append(
        powerConsumer(
          "device\(index)", references: [provider, UInt32(index & 0xffff)],
          names: ["supply"]))
    }
    let decoded = try decodePower(
      TreeNode("", [], children), providerCapacity: 128, referenceCapacity: 256,
      scratchCapacity: 4
    ).get()
    XCTAssertTrue(
      decoded.tables.providerCount == 128 && decoded.tables.referenceCount == 256
        && decoded.references[255].providerHandle == 128
        && decoded.references[255].specifierCell(flatten(TreeNode("", [], children)), at: 0)
          == UInt32(255 & 0xffff))
  }
  func testDependenciesCollapseSeveralReferencesToTheSameProvider() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("clock", handle: 4, cells: 1),
        clockConsumer("device@0", references: [4, 0, 4, 1], names: ["bus", "core"]),
      ])
    let decoded = try decodeClocks(tree).get()
    let edges = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkDependency>.allocate(capacity: 2)
    defer { edges.deallocate() }
    let count = decoded.references.withUnsafeBufferPointer { references in
      decoded.providers.withUnsafeBufferPointer { providers in
        deviceTreeFirmwareLinkDependencies(
          references: references, providers: providers, into: edges)
      }
    }
    XCTAssertTrue(
      count == 1 && edges[0].providerHandle == 4
        && deviceTreeFirmwareProvider(handle: 4, providers: UnsafeBufferPointer(start: nil, count: 0)) == nil)
  }

  func testDependenciesRefuseAReferenceOutsideTheProviderPrefix() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("clock", handle: 4, cells: 1),
        clockConsumer("device@0", references: [4, 0], names: ["bus"]),
      ])
    let decoded = try decodeClocks(tree).get()
    let edges = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkDependency>.allocate(capacity: 1)
    defer { edges.deallocate() }
    let count = decoded.references.withUnsafeBufferPointer { references in
      deviceTreeFirmwareLinkDependencies(
        references: references, providers: UnsafeBufferPointer(start: nil, count: 0), into: edges)
    }
    XCTAssertNil(count)
  }

  func testNamesWithoutAReferencePropertyAreMalformed() throws {
    let tree = TreeNode(
      "", [],
      [
        powerProvider("pd", handle: 4, cells: 0),
        TreeNode("device@0", [("power-domain-names", .texts(["supply"]))]),
      ])
    XCTAssertEqual(decodePower(tree).failure, .malformedReference)
  }

  func testResetsDecodeVariableWidthSpecifiersNamesAndTreeOrder() throws {
    let tree = TreeNode(
      "", [],
      [
        resetProvider("reset-simple", handle: 6, cells: 0),
        resetProvider("reset-wide", handle: 11, cells: 2),
        resetConsumer(
          "storage@0", references: [6, 11, 3, 4], names: ["power", "link"]),
      ])
    let decoded = try decodeResets(tree).get()
    let blob = flatten(tree)
    XCTAssertTrue(
      decoded.tables.providerCount == 2 && decoded.tables.referenceCount == 2
        && decoded.references[0].providerHandle == 6
        && decoded.references[0].specifierCells == 0
        && decoded.references[0].isNamed("power", in: blob)
        && decoded.references[1].providerHandle == 11
        && decoded.references[1].specifierCell(blob, at: 0) == 3
        && decoded.references[1].specifierCell(blob, at: 1) == 4
        && decoded.references[1].isNamed("link", in: blob))
  }

  func testResetNamespaceDoesNotCrossClocksOrPowerDomains() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("clock", handle: 4, cells: 0),
        powerProvider("domain", handle: 5, cells: 0),
        resetConsumer("device@0", references: [4]),
      ])
    XCTAssertEqual(decodeResets(tree).failure, .malformedReference)
  }

  func testResetDecodeScalesWithReferences() throws {
    func tree(count: Int) -> TreeNode {
      var children = [resetProvider("reset", handle: 1, cells: 1)]
      for index in 0..<count {
        children.append(
          resetConsumer(
            "device\(index)", references: [1, UInt32(index & 0xffff)],
            names: ["reset"]))
      }
      return TreeNode("", [], children)
    }
    func nanosecondsPerReference(_ count: Int) throws -> Double {
      let blob = flatten(tree(count: count))
      let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 1)
      let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(
        capacity: count)
      let scratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(
        capacity: 4)
      scratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
      defer {
        providers.deallocate()
        references.deallocate()
        scratch.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<4 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try deviceTreeResets(
          blob, providers: providers, references: references, scratchNodes: scratch
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.referenceCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerReference(64)
    let large = try nanosecondsPerReference(1_024)
    print("devicetree reset decode: \(small) ns/reference at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 100) * 8)
  }

  func testInterconnectsDecodePathSpecifiersNamesAndDependencyFacts() throws {
    let tree = TreeNode(
      "", [],
      [
        interconnectProvider("noc-a", handle: 7, cells: 2),
        interconnectProvider("noc-b", handle: 12, cells: 1),
        interconnectConsumer(
          "video@0", references: [7, 3, 4, 12, 9], names: ["dma-mem", "cpu-mem"]),
      ])
    let decoded = try decodeInterconnects(tree).get()
    let blob = flatten(tree)
    XCTAssertTrue(
      decoded.tables.providerCount == 2 && decoded.tables.referenceCount == 2
        && decoded.references[0].providerHandle == 7
        && decoded.references[0].specifierCell(blob, at: 0) == 3
        && decoded.references[0].specifierCell(blob, at: 1) == 4
        && decoded.references[0].isNamed("dma-mem", in: blob)
        && decoded.references[1].providerHandle == 12
        && decoded.references[1].specifierCell(blob, at: 0) == 9
        && decoded.references[1].isNamed("cpu-mem", in: blob))

    let edges = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkDependency>.allocate(capacity: 2)
    defer { edges.deallocate() }
    let count = decoded.references.withUnsafeBufferPointer { references in
      decoded.providers.withUnsafeBufferPointer { providers in
        deviceTreeFirmwareLinkDependencies(
          references: references, providers: providers, into: edges)
      }
    }
    XCTAssertTrue(
      count == 2 && edges[0].providerHandle == 7 && edges[1].providerHandle == 12)
  }

  func testInterconnectNamespaceDoesNotCrossClocksOrResets() throws {
    let tree = TreeNode(
      "", [],
      [
        clockProvider("clock", handle: 4, cells: 0),
        resetProvider("reset", handle: 5, cells: 0),
        interconnectConsumer("device@0", references: [4]),
      ])
    XCTAssertEqual(decodeInterconnects(tree).failure, .malformedReference)
  }

  func testInterconnectNamesMustMatchPathCount() throws {
    let tree = TreeNode(
      "", [],
      [
        interconnectProvider("noc", handle: 4, cells: 1),
        interconnectConsumer("device@0", references: [4, 0], names: ["dma-mem", "extra"]),
      ])
    XCTAssertEqual(decodeInterconnects(tree).failure, .malformedReference)
  }

  func testInterconnectDecodeScalesWithReferences() throws {
    func tree(count: Int) -> TreeNode {
      var children = [interconnectProvider("noc", handle: 1, cells: 2)]
      for index in 0..<count {
        children.append(
          interconnectConsumer(
            "device\(index)", references: [1, UInt32(index & 0xff), UInt32(index >> 8 & 0xff)],
            names: ["dma-mem"]))
      }
      return TreeNode("", [], children)
    }
    func nanosecondsPerReference(_ count: Int) throws -> Double {
      let blob = flatten(tree(count: count))
      let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 1)
      let references = UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>.allocate(
        capacity: count)
      let scratch = UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>.allocate(
        capacity: 4)
      scratch.initialize(repeating: DeviceTreeFirmwareLinkScanFrame())
      defer {
        providers.deallocate()
        references.deallocate()
        scratch.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<4 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try deviceTreeInterconnects(
          blob, providers: providers, references: references, scratchNodes: scratch
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.referenceCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerReference(64)
    let large = try nanosecondsPerReference(1_024)
    print("devicetree interconnect decode: \(small) ns/reference at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 100) * 8)
  }
}
