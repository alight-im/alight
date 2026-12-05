import KCore
import TarwinDevice
import TarwinFirmware
import XCTest

final class FirmwareIommuMapTests: XCTestCase {
  private func smmuNode(_ tree: inout InterruptTree, phandle: UInt32 = 31, cells: UInt32 = 1) {
    tree.begin("iommu@fd800000")
    tree.prop("compatible", Array("arm,smmu-v3\0".utf8))
    tree.prop("phandle", interruptCellsBE(phandle))
    tree.prop("#iommu-cells", interruptCellsBE(cells))
    tree.end()
  }

  private func inventory(
    _ tree: InterruptTree
  ) -> (blob: InterruptBlob, nodes: [FirmwarePlatformNode], iommus: FirmwareIommuSet)? {
    let blob = tree.blob()
    guard let nodes = firmwarePlatformNodes(blob), let set = FirmwareIommuSet(blob)
    else { return nil }
    return (blob, nodes, set)
  }

  /// A PCI host bridge carrying one iommu-map, with a device function below
  /// it. Rows and mask are supplied by the case.
  private func pciTree(
    rows: [UInt8], mask: UInt32? = nil, deviceIommus: [UInt8]? = nil,
    smmuPhandle: UInt32 = 31, smmuCells: UInt32 = 1
  ) -> InterruptTree {
    var tree = InterruptTree()
    tree.root()
    smmuNode(&tree, phandle: smmuPhandle, cells: smmuCells)
    tree.begin("pcie@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    if let mask { tree.prop("iommu-map-mask", interruptCellsBE(mask)) }
    tree.prop("iommu-map", rows)
    tree.begin("ethernet@0,0")
    tree.prop("compatible", Array("vendor,ethernet\0".utf8))
    if let deviceIommus { tree.prop("iommus", deviceIommus) }
    tree.end()
    tree.end()
    tree.end()
    return tree
  }

  func testIommuCellsWidthIsInventoryEvidence() throws {
    let tree = pciTree(rows: interruptCellsBE(0, 31, 0, 0x10000))
    let (_, nodes, _) = try XCTUnwrap(inventory(tree))
    let smmu = try XCTUnwrap(nodes.first { $0.phandle == 31 })
    XCTAssertEqual(smmu.iommuCells, 1)
  }

  func testDirectIommusDecodeToTheNamedUnitAndExactWidth() throws {
    let tree = pciTree(
      rows: interruptCellsBE(0, 31, 0, 0x10000),
      deviceIommus: interruptCellsBE(31, 0x3400))
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.iommus != nil })
    let smmu = try XCTUnwrap(nodes.first { $0.phandle == 31 })
    switch set.specifiers(forNode: device.node) {
    case .decoded(let specifiers):
      XCTAssertEqual(specifiers, [
        FirmwareIommuSpecifier(phandle: 31, controllerNode: smmu.node, cells: [0x3400])
      ])
    default:
      XCTFail("direct iommus did not decode")
    }
  }

  func testWideSpecifiersUseTheUnitCellWidth() throws {
    let tree = pciTree(
      rows: interruptCellsBE(0, 31, 0, 0x10000),
      deviceIommus: interruptCellsBE(31, 0x3400, 3), smmuCells: 2)
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.iommus != nil })
    switch set.specifiers(forNode: device.node) {
    case .decoded(let specifiers):
      XCTAssertEqual(specifiers.first?.cells, [0x3400, 3])
    default:
      XCTFail("two-cell iommus did not decode")
    }
  }

  func testDeviceWithoutIommusIsAbsent() throws {
    let tree = pciTree(rows: interruptCellsBE(0, 31, 0, 0x10000))
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.compatible.length > 0 && $0.phandle == nil && !$0.interruptController })
    XCTAssertEqual(set.specifiers(forNode: device.node), .absent)
  }

  func testIommusNamingAnUnknownPhandleIsMalformed() throws {
    let tree = pciTree(
      rows: interruptCellsBE(0, 31, 0, 0x10000),
      deviceIommus: interruptCellsBE(99, 0x3400))
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.iommus != nil })
    XCTAssertEqual(set.specifiers(forNode: device.node), .malformed)
  }

  func testIommusTruncatedInsideASpecifierIsMalformed() throws {
    let tree = pciTree(
      rows: interruptCellsBE(0, 31, 0, 0x10000),
      deviceIommus: interruptCellsBE(31, 0x3400), smmuCells: 2)
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let device = try XCTUnwrap(nodes.first { $0.iommus != nil })
    XCTAssertEqual(set.specifiers(forNode: device.node), .malformed)
  }

  func testIommuMapTranslatesRequesterByRowDisplacement() throws {
    // Two disjoint rows: requesters 0...0xff arrive as streams 0x8000 plus
    // displacement, requesters 0x1000...0x10ff as streams 0x400 plus theirs.
    let tree = pciTree(
      rows: interruptCellsBE(0, 31, 0x8000, 0x100) + interruptCellsBE(0x1000, 31, 0x400, 0x100))
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let host = try XCTUnwrap(nodes.first { $0.iommuMap != nil })
    let smmu = try XCTUnwrap(nodes.first { $0.phandle == 31 })
    let nexus = try XCTUnwrap(set.nexus(forNode: host.node))
    XCTAssertEqual(
      nexus.translation(for: 0x10),
      .stream(phandle: 31, controllerNode: smmu.node, streamId: 0x8010))
    XCTAssertEqual(
      nexus.translation(for: 0x1010),
      .stream(phandle: 31, controllerNode: smmu.node, streamId: 0x410))
  }

  func testRequesterOutsideEveryRowIsUntranslated() throws {
    let tree = pciTree(rows: interruptCellsBE(0, 31, 0x8000, 0x100))
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let host = try XCTUnwrap(nodes.first { $0.iommuMap != nil })
    let nexus = try XCTUnwrap(set.nexus(forNode: host.node))
    XCTAssertEqual(nexus.translation(for: 0x100), .untranslated)
    XCTAssertEqual(nexus.translation(for: 0xffff), .untranslated)
  }

  func testMaskAppliesToTheRequesterBeforeLookup() throws {
    // QEMU's arm virt host masks requesters to sixteen bits. High bits of a
    // requester identifier therefore cannot escape translation.
    let tree = pciTree(rows: interruptCellsBE(0, 31, 0, 0x10000), mask: 0xffff)
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let host = try XCTUnwrap(nodes.first { $0.iommuMap != nil })
    let smmu = try XCTUnwrap(nodes.first { $0.phandle == 31 })
    let nexus = try XCTUnwrap(set.nexus(forNode: host.node))
    XCTAssertEqual(
      nexus.translation(for: 0xffff_0300),
      .stream(phandle: 31, controllerNode: smmu.node, streamId: 0x300))
  }

  func testTruncatedMapIsMalformed() throws {
    // Twelve bytes are not a whole row.
    let tree = pciTree(rows: interruptCellsBE(0, 31, 0x8000))
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let host = try XCTUnwrap(nodes.first { $0.iommuMap != nil })
    let nexus = try XCTUnwrap(set.nexus(forNode: host.node))
    XCTAssertEqual(nexus.translation(for: 0), .malformed)
  }

  func testOverlappingRowsAreMalformed() throws {
    let tree = pciTree(
      rows: interruptCellsBE(0, 31, 0, 0x200) + interruptCellsBE(0x100, 31, 0x400, 0x100))
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let host = try XCTUnwrap(nodes.first { $0.iommuMap != nil })
    let nexus = try XCTUnwrap(set.nexus(forNode: host.node))
    XCTAssertEqual(nexus.translation(for: 0x150), .malformed)
  }

  func testZeroLengthRowIsMalformed() throws {
    let tree = pciTree(rows: interruptCellsBE(0, 31, 0, 0))
    let (_, nodes, set) = try XCTUnwrap(inventory(tree))
    let host = try XCTUnwrap(nodes.first { $0.iommuMap != nil })
    let nexus = try XCTUnwrap(set.nexus(forNode: host.node))
    XCTAssertEqual(nexus.translation(for: 0), .malformed)
  }

  func testRowNamingANonTranslationUnitIsMalformed() throws {
    // Phandle 17 belongs to the root's interrupt-parent evidence here; no
    // node with that phandle carries #iommu-cells, so the row chains
    // translation nowhere this resolver may guess.
    var tree = InterruptTree()
    tree.root()
    tree.begin("bus")
    tree.prop("compatible", Array("simple-bus\0".utf8))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("pcie@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("iommu-map", interruptCellsBE(0, 17, 0, 0x10000))
    tree.end()
    tree.end()
    let (blob, nodes, set) = try XCTUnwrap(inventory(tree))
    _ = blob
    let host = try XCTUnwrap(nodes.first { $0.iommuMap != nil })
    let nexus = try XCTUnwrap(set.nexus(forNode: host.node))
    XCTAssertEqual(nexus.translation(for: 0), .malformed)
  }

  func testControllerLookupIsIndexedAcrossUnrelatedUnits() throws {
    // 512 translation units with dense phandles: every lookup must still
    // resolve exactly, and dense adversarial values cannot make lookup
    // scan linearly.
    var tree = InterruptTree()
    tree.root()
    for index: UInt32 in 0..<512 {
      tree.begin("iommu@\(String(0x1000_0000 + index * 0x20000, radix: 16))")
      tree.prop("compatible", Array("arm,smmu-v3\0".utf8))
      tree.prop("phandle", interruptCellsBE(100 + index))
      tree.prop("#iommu-cells", interruptCellsBE(1))
      tree.end()
    }
    tree.end()
    let (_, _, set) = try XCTUnwrap(inventory(tree))
    XCTAssertEqual(set.controllers.count, 512)
    for index: UInt32 in 0..<512 {
      XCTAssertEqual(set.controller(forPhandle: 100 + index)?.cells, 1)
    }
    XCTAssertNil(set.controller(forPhandle: 99))
    XCTAssertNil(set.controller(forPhandle: 100 + 512))
  }
}
