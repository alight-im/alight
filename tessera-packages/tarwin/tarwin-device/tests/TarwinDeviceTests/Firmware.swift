import KCore
import TarwinDevice
import TarwinFirmware
import TarwinDeviceKit
import XCTest

private struct Blob: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ p: UInt64) -> UInt8 { bytes[Int(p)] }
}
private func cells(_ values: UInt32...) -> [UInt8] {
  values.flatMap { v in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) } }
}
private struct Tree {
  var body: [UInt8] = [], names: [UInt8] = []
  mutating func pad() { while body.count % 4 != 0 { body.append(0) } }
  mutating func begin(_ name: String) {
    body += cells(1) + name.utf8 + [0]
    pad()
  }
  mutating func end() { body += cells(2) }
  mutating func prop(_ name: String, _ value: [UInt8]) {
    body += cells(3, UInt32(value.count), UInt32(names.count)) + value
    names += Array(name.utf8) + [0]
    pad()
  }
  mutating func bus(_ name: String, a: UInt32 = 1, z: UInt32 = 1) {
    begin(name)
    prop("#address-cells", cells(a))
    prop("#size-cells", cells(z))
  }
  mutating func device(_ address: UInt32, _ length: UInt32, malformed: Bool = false) {
    begin("virtio@100")
    prop("compatible", Array("virtio,mmio".utf8) + (malformed ? [] : [0]))
    prop("reg", cells(address, length))
    prop("interrupts", cells(5))
    end()
  }
  func blob(badEnd: Bool = false) -> Blob {
    let structure = body + cells(badEnd ? 11 : 9)
    let strings = 56 + structure.count
    return Blob(
      bytes: cells(
        0xd00d_feed, UInt32(strings + names.count), 56, UInt32(strings), 40, 17, 16, 0,
        UInt32(names.count), UInt32(structure.count)) + Array(repeating: 0, count: 16) + structure
        + names)
  }
}
final class FirmwareMmioTests: XCTestCase {
  private func root() -> Tree {
    var t = Tree()
    t.bus("", a: 2)
    t.prop("interrupt-parent", cells(17))
    return t
  }
  func testNestedTranslationAndPerNodeInterruptParent() {
    var t = root()
    t.bus("outer")
    t.prop("compatible", Array("simple-bus".utf8) + [0])
    t.prop("ranges", cells(0, 1, 0x2000, 0x10000))
    t.bus("inner")
    t.prop("compatible", Array("vendor,custom\0simple-bus\0".utf8))
    t.prop("ranges", cells(0, 0x1000, 0x1000))
    t.device(0x100, 0x200)
    t.end()
    t.end()
    t.end()
    let blob = t.blob()
    let actual = firmwareVirtioMmio(blob)
    XCTAssertEqual(actual?.count, 1)
    let d = actual?.first
    XCTAssertEqual(d?.registers, DeviceRange(base: 0x1_0000_3100, length: 0x200))
    XCTAssertEqual(d?.path, Array("/outer/inner/virtio@100".utf8))
    // DTSpec: interrupt-parent is inherited. The device has no override of
    // its own, so the root's controller phandle is its effective parent.
    XCTAssertEqual(d?.interruptParent, 17)
    XCTAssertNotEqual(d?.node, d?.parent)
    XCTAssertEqual(d?.interrupts?.length, 4)
    XCTAssertEqual(blob.byteAt((d?.interrupts?.at ?? 0) + 3), 5)
    XCTAssertNil(firmwareVirtioMmio(t.blob(badEnd: true)))
  }
  func testDisabledAncestorAndMissingTranslation() {
    for disabled in [false, true] {
      var t = root()
      t.bus("soc")
      t.prop("compatible", Array("simple-bus\0".utf8))
      if disabled { t.prop("status", Array("disabled\0".utf8)) }
      t.device(0x100, 0x200)
      t.end()
      t.end()
      if disabled {
        XCTAssertEqual(firmwareVirtioMmio(t.blob())?.count, 0)
      } else {
        XCTAssertNil(firmwareVirtioMmio(t.blob()))
      }
    }
  }
  func testRejectsCrossingAliasedAndMalformedMappings() {
    for kind in 0...4 {
      var t = root()
      t.bus("soc")
      t.prop("compatible", Array("simple-bus\0".utf8))
      switch kind {
      case 0: t.prop("ranges", cells(0, 0, 0x2000, 0x200))
      case 1: t.prop("ranges", cells(0, 0, 0x2000, 0x400, 0, 0, 0x5000, 0x400))
      case 2: t.prop("ranges", cells(0, .max, .max - 15, 1024))
      default: t.prop("ranges", [])
      }
      t.device(0x100, 0x200, malformed: kind == 3)
      if kind == 4 { t.device(0x200, 0x200) }
      t.end()
      t.end()
      XCTAssertNil(firmwareVirtioMmio(t.blob()), "case \(kind)")
    }
  }
}

final class FirmwarePlatformInventoryTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  private func text(_ blob: Blob, _ bytes: FdtBytes) -> String {
    String(
      decoding: (0..<bytes.length).map { blob.byteAt(bytes.at + $0) }, as: UTF8.self)
  }

  private func rootNoBusCells() -> Tree {
    var t = Tree()
    t.bus("", a: 2, z: 1)
    t.prop("compatible", Array("test,machine\0".utf8))
    t.prop("interrupt-parent", cells(17))
    return t
  }

  func testInventoryIsParentFirstAndCarriesResourcesAndBusCells() {
    var t = rootNoBusCells()
    t.begin("soc")
    t.prop("#address-cells", cells(1))
    t.prop("#size-cells", cells(1))
    t.prop("compatible", Array("simple-bus\0".utf8))
    t.prop("ranges", cells(0, 0, 0x4000_0000, 0x1_0000))
    t.prop("iommu-map", cells(1, 77, 1, 1))
    t.prop("iommu-map-mask", cells(0xff))
    t.begin("device@1000")
    t.prop("compatible", Array("vendor,device\0".utf8))
    t.prop("reg", cells(0x1000, 0x200, 0x2000, 0x100))
    t.prop("interrupts", cells(5))
    t.prop("interrupt-parent", cells(17))
    t.prop("power-domains", cells(99, 1))
    t.prop("clocks", cells(44, 0, 44, 1))
    t.prop("resets", cells(45, 2))
    t.prop("interconnects", cells(46, 3))
    t.prop("iommus", cells(77, 9))
    t.prop("wakeup-source", [])
    t.prop("dma-noncoherent", [])
    t.end()
    t.end()
    t.end()
    let blob = t.blob()
    let nodes = firmwarePlatformNodes(blob)
    XCTAssertEqual(nodes?.count, 2)
    guard let bus = nodes?.first, let device = nodes?.last else { return XCTFail() }
    XCTAssertTrue(bus.isSimpleBus)
    XCTAssertLessThan(bus.parent, bus.node)  // the parent is the earlier root-node offset.
    XCTAssertEqual(bus.iommuMap?.length, 16)
    XCTAssertEqual(bus.iommuMapMask, 0xff)
    XCTAssertFalse(device.isSimpleBus)
    XCTAssertEqual(device.parent, bus.node)
    XCTAssertEqual(bus.path, Array("/soc".utf8))
    XCTAssertEqual(device.path, Array("/soc/device@1000".utf8))
    // The inventory path is already in the exact evidence form consumed by
    // DeviceKit stable identity derivation; no shell-side reencoding exists.
    let salt = DeviceSalt(Array(repeating: 0x5a, count: 32))!
    switch (deriveHardwareStableNodeID(busPath: bus.path, salt: salt),
      deriveHardwareStableNodeID(busPath: device.path, salt: salt)) {
    case (.success(let busID), .success(let deviceID)):
      XCTAssertNotEqual(busID, deviceID)
    case (.failure(let rejection), _), (_, .failure(let rejection)):
      XCTFail("canonical inventory path rejected: \(rejection)")
    }
    XCTAssertEqual(text(blob, device.compatible), "vendor,device\0")
    XCTAssertEqual(
      device.registers,
      [DeviceRange(base: 0x4000_1000, length: 0x200), DeviceRange(base: 0x4000_2000, length: 0x100)])
    // The device declares the same controller explicitly; the bus has no
    // override and therefore inherits the root's controller phandle.
    XCTAssertEqual(device.interruptParent, 17)
    XCTAssertEqual(bus.interruptParent, 17)
    XCTAssertEqual(device.power.powerDomains?.length, 8)
    XCTAssertEqual(device.power.clocks?.length, 16)
    XCTAssertEqual(device.power.resets?.length, 8)
    XCTAssertEqual(device.power.interconnects?.length, 8)
    XCTAssertTrue(device.power.wakeupSource)
    XCTAssertEqual(device.dmaCoherent, false)
    XCTAssertEqual(device.iommus?.length, 8)
  }

  func testMissingBusCellsUseSpecDefaultsRatherThanAncestorCells() {
    var t = Tree()
    // The root uses one-cell addresses. If cells were inherited, soc and its
    // child would also use one cell; DTSpec instead defaults the missing soc
    // cells to two address cells and one size cell.
    t.bus("", a: 1, z: 1)
    t.begin("soc")
    t.prop("compatible", Array("simple-bus\0".utf8))
    t.prop("ranges", cells(0, 0, 0x4000_0000, 0x1_0000))
    t.begin("device")
    t.prop("compatible", Array("vendor,device\0".utf8))
    t.prop("reg", cells(0, 0x1000, 0x200))
    t.end()
    t.end()
    t.end()
    let nodes = firmwarePlatformNodes(t.blob())
    XCTAssertEqual(nodes?.last?.registers, [DeviceRange(base: 0x4000_1000, length: 0x200)])
  }

  func testCanonicalPathRejectsAmbiguousEmptySeparatorAndOverlongNames() {
    // Duplicate full paths make position evidence ambiguous even when the
    // compatible strings differ.
    do {
      var t = rootNoBusCells()
      for compatible in ["vendor,one\0", "vendor,two\0"] {
        t.begin("device@1000")
        t.prop("compatible", Array(compatible.utf8))
        t.end()
      }
      t.end()
      XCTAssertNil(firmwarePlatformNodes(t.blob()))
    }
    // `/` is the canonical separator and cannot appear inside a component.
    do {
      var t = rootNoBusCells()
      t.begin("bad/name")
      t.prop("compatible", Array("vendor,device\0".utf8))
      t.end()
      t.end()
      XCTAssertNil(firmwarePlatformNodes(t.blob()))
    }
    // Only the root may have an empty node name.
    do {
      var t = rootNoBusCells()
      t.begin("")
      t.prop("compatible", Array("vendor,device\0".utf8))
      t.end()
      t.end()
      XCTAssertNil(firmwarePlatformNodes(t.blob()))
    }
    // Stable identity uses a bounded canonical bus path. Eighteen 30-byte
    // components exceed that bound before the leaf can be emitted.
    do {
      var t = rootNoBusCells()
      for index in 0..<18 {
        t.begin("verylongdevicenode\(index)-0123456789abcdef")
      }
      t.prop("compatible", Array("vendor,device\0".utf8))
      for _ in 0...18 { t.end() }
      XCTAssertNil(firmwarePlatformNodes(t.blob()))
    }
  }

  /// Firmware-scale shape: nearly the inventory's 4,096-node bound, with a
  /// canonical path allocation and duplicate-path insertion for every node.
  /// Parsing remains linear in the already bounded boot-tree bytes; it does
  /// not compare sibling names pairwise or rescan ancestors per node.
  func testInventoryBenchmarkAtFirmwareNodeLimit() {
    var t = rootNoBusCells()
    let devices = 4_094
    for index in 0..<devices {
      t.begin("device\(index)")
      t.prop("compatible", Array("vendor,device\(index)\0".utf8))
      t.end()
    }
    t.end()
    let blob = t.blob()
    let iterations = 8
    var decoded = 0
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      decoded += firmwarePlatformNodes(blob)?.count ?? 0
    }
    let elapsed = Self.nanoseconds() - start
    print(
      "firmware inventory benchmark: \(elapsed) ns for \(iterations) parses of \(devices) devices")
    XCTAssertEqual(decoded, devices * iterations)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  func testMalformedPowerAndCoherencePropertiesRejectWholeInventory() {
    for kind in 0...3 {
      var t = rootNoBusCells()
      t.begin("device")
      t.prop("compatible", Array("vendor,device\0".utf8))
      switch kind {
      case 0: t.prop("clocks", [1, 0])
      case 1: t.prop("power-domains", [])
      case 2:
        t.prop("dma-coherent", [])
        t.prop("dma-noncoherent", [])
      default: t.prop("wakeup-source", [1, 0])
      }
      t.end()
      t.end()
      XCTAssertNil(firmwarePlatformNodes(t.blob()), "case \(kind)")
    }
  }

  func testOverlappingInventoryAperturesRejectWholeSnapshot() {
    var t = rootNoBusCells()
    for name in ["first", "second"] {
      t.begin(name)
      t.prop("compatible", Array("vendor,\(name)\0".utf8))
      t.prop("reg", cells(0, 0x1000, 0x200))
      t.end()
    }
    t.end()
    XCTAssertNil(firmwarePlatformNodes(t.blob()))
  }

  func testVirtioRequiresExactlyOneTranslatedRegisterRange() {
    var t = rootNoBusCells()
    t.begin("virtio@1000")
    t.prop("compatible", Array("virtio,mmio\0".utf8))
    t.prop("reg", cells(0, 0x1000, 0x100, 0, 0x2000, 0x100))
    t.end()
    t.end()
    let blob = t.blob()
    XCTAssertNotNil(firmwarePlatformNodes(blob))
    XCTAssertNil(firmwareVirtioMmio(blob))
  }
}
