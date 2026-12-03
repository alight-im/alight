import KCore
import TarwinDevice
import TarwinFirmware
import XCTest

private struct InterruptBlob: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ p: UInt64) -> UInt8 { bytes[Int(p)] }
}

private func interruptCellsBE(_ values: UInt32...) -> [UInt8] {
  values.flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
}

private struct InterruptTree {
  var body: [UInt8] = []
  var names: [UInt8] = []

  mutating func pad() { while body.count % 4 != 0 { body.append(0) } }
  mutating func begin(_ name: String) {
    body += interruptCellsBE(1) + name.utf8 + [0]
    pad()
  }
  mutating func end() { body += interruptCellsBE(2) }
  mutating func prop(_ name: String, _ value: [UInt8]) {
    body += interruptCellsBE(3, UInt32(value.count), UInt32(names.count)) + value
    names += Array(name.utf8) + [0]
    pad()
  }
  mutating func root() {
    begin("")
    prop("#address-cells", interruptCellsBE(2))
    prop("#size-cells", interruptCellsBE(1))
    prop("compatible", Array("test,machine\0".utf8))
    prop("interrupt-parent", interruptCellsBE(17))
  }
  func blob() -> InterruptBlob {
    let structure = body + interruptCellsBE(9)
    let strings = 56 + structure.count
    return InterruptBlob(
      bytes: interruptCellsBE(
        0xd00d_feed, UInt32(strings + names.count), 56, UInt32(strings), 40, 17, 16, 0,
        UInt32(names.count), UInt32(structure.count)) + Array(repeating: 0, count: 16) + structure
        + names)
  }
}

final class FirmwareInterruptDecodingTests: XCTestCase {
  private func gicV3Tree(cells: UInt32 = 3) -> InterruptTree {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(cells))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    return tree
  }

  private func inventory(_ tree: InterruptTree) -> (InterruptBlob, [FirmwarePlatformNode]) {
    let blob = tree.blob()
    guard let nodes = firmwarePlatformNodes(blob) else {
      XCTFail("interrupt inventory rejected")
      return (blob, [])
    }
    return (blob, nodes)
  }

  func testInheritedGicV3ParentDecodesPlainInterrupts() {
    var tree = gicV3Tree()
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("interrupts", interruptCellsBE(0, 42, 1, 1, 7, 4))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.first(where: { !$0.interruptController }) else { return XCTFail() }
    XCTAssertEqual(device.interruptParent, 17)
    let controllers = firmwareInterruptControllers(blob, nodes)
    XCTAssertEqual(controllers?.count, 1)
    XCTAssertEqual(controllers?.descriptions.first?.binding, .armGicV3)
    switch decodeFirmwareInterrupts(blob, node: device, controllers: controllers!) {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts, [
        .armGic(
          FirmwareGicInterrupt(
            interruptClass: .spi, number: 42, intid: 74, trigger: .lowToHighEdge)),
        .armGic(
          FirmwareGicInterrupt(
            interruptClass: .ppi, number: 7, intid: 23, trigger: .activeHighLevel)),
      ])
    default:
      XCTFail("plain interrupts did not decode")
    }
  }

  func testNearestInterruptParentOverrideWinsOverRootDefault() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("plic@a000000")
    tree.prop("compatible", Array("riscv,plic0\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(33))
    tree.prop("riscv,ndev", interruptCellsBE(1024))
    tree.end()
    tree.begin("bus")
    tree.prop("compatible", Array("simple-bus\0".utf8))
    tree.prop("interrupt-parent", interruptCellsBE(33))
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("interrupts", interruptCellsBE(9))
    tree.end()
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.last else { return XCTFail() }
    XCTAssertEqual(device.interruptParent, 33)
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts, [.riscvPlic(source: 9)])
    default:
      XCTFail("nearest parent did not select the PLIC")
    }
  }

  func testInterruptsExtendedPreservesControllerAndEntryOrder() {
    var tree = gicV3Tree()
    tree.begin("plic@a000000")
    tree.prop("compatible", Array("riscv,plic0\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(33))
    tree.prop("riscv,ndev", interruptCellsBE(1024))
    tree.end()
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("interrupts-extended", interruptCellsBE(33, 9, 17, 0, 5, 4))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.last else { return XCTFail() }
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts, [
        .riscvPlic(source: 9),
        .armGic(
          FirmwareGicInterrupt(
            interruptClass: .spi, number: 5, intid: 37, trigger: .activeHighLevel)),
      ])
    default:
      XCTFail("extended interrupts did not decode in order")
    }
  }

  func testGicV3ExtendedRangesAndPpiAffinityDecodeExactly() {
    var tree = gicV3Tree(cells: 4)
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop(
      "interrupts",
      interruptCellsBE(
        2, 1023, 1, 0,
        3, 63, 4, 77))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.last else { return XCTFail() }
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts, [
        .armGic(
          FirmwareGicInterrupt(
            interruptClass: .extendedSpi, number: 1023, intid: 5119,
            trigger: .lowToHighEdge)),
        .armGic(
          FirmwareGicInterrupt(
            interruptClass: .extendedPpi, number: 63, intid: 1119,
            trigger: .activeHighLevel, affinityPhandle: 77)),
      ])
    default:
      XCTFail("extended GIC interrupt did not decode")
    }
  }

  func testGicV2PpiCpuMaskAndPolarityDecode() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@1000")
    tree.prop("compatible", Array("arm,cortex-a9-gic\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("interrupts", interruptCellsBE(1, 3, (3 << 8) | 8))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.last else { return XCTFail() }
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts, [
        .armGic(
          FirmwareGicInterrupt(
            interruptClass: .ppi, number: 3, intid: 19, trigger: .activeLowLevel,
            cpuMask: 3))
      ])
    default:
      XCTFail("GICv2 PPI did not decode")
    }
  }

  func testInterruptsExtendedTakesPrecedenceWhenBothFormsExist() {
    var tree = gicV3Tree()
    tree.begin("plic@a000000")
    tree.prop("compatible", Array("riscv,plic0\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(33))
    tree.prop("riscv,ndev", interruptCellsBE(1024))
    tree.end()
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    // The inherited parent would decode this as a one-cell PLIC interrupt;
    // the authoritative extended form instead selects the GIC SPI.
    tree.prop("interrupt-parent", interruptCellsBE(33))
    tree.prop("interrupts", interruptCellsBE(9))
    tree.prop("interrupts-extended", interruptCellsBE(17, 0, 5, 4))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.last else { return XCTFail() }
    switch decodeFirmwareInterrupts(
      blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!)
    {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts, [
        .armGic(
          FirmwareGicInterrupt(
            interruptClass: .spi, number: 5, intid: 37, trigger: .activeHighLevel))
      ])
    default:
      XCTFail("extended form did not take precedence")
    }
  }

  func testMalformedInterruptShapesFailClosed() {
    struct Shape {
      let interrupts: [UInt32]?
      let extended: [UInt32]?
      let controllerCells: UInt32
    }
    let shapes = [
      Shape(interrupts: [0, 0, 0], extended: nil, controllerCells: 3),  // no trigger
      Shape(interrupts: [4, 0, 1], extended: nil, controllerCells: 3),  // reserved type
      Shape(interrupts: [0, 988, 1], extended: nil, controllerCells: 3),  // SPI range
      Shape(interrupts: [0, 1, 1, 5], extended: nil, controllerCells: 3),  // wrong size
      Shape(interrupts: nil, extended: [99, 0, 1, 1], controllerCells: 3),  // unknown parent
      Shape(interrupts: [0, 1, 1, 5], extended: nil, controllerCells: 4),  // affinity on SPI
    ]
    for (index, shape) in shapes.enumerated() {
      var tree = gicV3Tree(cells: shape.controllerCells)
      tree.begin("device")
      tree.prop("compatible", Array("vendor,device\0".utf8))
      if let interrupts = shape.interrupts {
        tree.prop("interrupts", interruptCellsBE(contentsOf: interrupts))
      }
      if let extended = shape.extended {
        tree.prop("interrupts-extended", interruptCellsBE(contentsOf: extended))
      }
      tree.end()
      tree.end()
      let (blob, nodes) = inventory(tree)
      guard let device = nodes.last else { return XCTFail("case \(index)") }
      XCTAssertEqual(
        decodeFirmwareInterrupts(
          blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!),
        .malformed, "case \(index)")
    }
  }

  private func aplicTree(sources: UInt32 = 63, cells: UInt32 = 2) -> InterruptTree {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@c000000")
    tree.prop("compatible", Array("qemu,aplic\0riscv,aplic\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(cells))
    tree.prop("phandle", interruptCellsBE(17))
    tree.prop("riscv,num-sources", interruptCellsBE(sources))
    tree.end()
    return tree
  }

  func testRiscvPlicSourceBeyondNdevIsMalformed() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("plic@a000000")
    tree.prop("compatible", Array("riscv,plic0\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.prop("phandle", interruptCellsBE(33))
    tree.prop("riscv,ndev", interruptCellsBE(10))
    tree.end()
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("interrupt-parent", interruptCellsBE(33))
    tree.prop("interrupts", interruptCellsBE(11))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.last else { return XCTFail() }
    XCTAssertEqual(
      decodeFirmwareInterrupts(
        blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!),
      .malformed)
  }

  func testRiscvPlicNdevIsInclusiveAndMandatory() {
    for missingNdev in [false, true] {
      var tree = InterruptTree()
      tree.root()
      tree.begin("plic@a000000")
      tree.prop("compatible", Array("riscv,plic0\0".utf8))
      tree.prop("interrupt-controller", [])
      tree.prop("#interrupt-cells", interruptCellsBE(1))
      tree.prop("phandle", interruptCellsBE(33))
      if !missingNdev { tree.prop("riscv,ndev", interruptCellsBE(10)) }
      tree.end()
      tree.begin("device")
      tree.prop("compatible", Array("vendor,device\0".utf8))
      tree.prop("interrupt-parent", interruptCellsBE(33))
      tree.prop("interrupts", interruptCellsBE(10))
      tree.end()
      tree.end()
      let (blob, nodes) = inventory(tree)
      if missingNdev {
        XCTAssertNil(firmwareInterruptControllers(blob, nodes))
      } else {
        guard let device = nodes.last else { return XCTFail() }
        XCTAssertEqual(
          decodeFirmwareInterrupts(
            blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!),
          .decoded([.riscvPlic(source: 10)]))
      }
    }
  }

  func testTwoCellTHeadPlicDecodesExplicitTriggerExactly() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("plic@a000000")
    tree.prop("compatible", Array("thead,th1520-plic\0thead,c900-plic\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(2))
    tree.prop("phandle", interruptCellsBE(33))
    tree.prop("riscv,ndev", interruptCellsBE(32))
    tree.end()
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("interrupt-parent", interruptCellsBE(33))
    tree.prop("interrupts", interruptCellsBE(9, 2, 32, 8))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.last else { return XCTFail() }
    XCTAssertEqual(
      decodeFirmwareInterrupts(
        blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!),
      .decoded([
        .riscvPlicWithTrigger(source: 9, trigger: .highToLowEdge),
        .riscvPlicWithTrigger(source: 32, trigger: .activeLowLevel),
      ]))
  }

  func testPlicSpecifierWidthMustMatchItsBindingFamily() {
    for (compatible, cells) in [
      ("sifive,fu540-c000-plic\0sifive,plic-1.0.0\0", UInt32(2)),
      ("thead,th1520-plic\0thead,c900-plic\0", UInt32(1)),
    ] {
      var tree = InterruptTree()
      tree.root()
      tree.begin("plic@a000000")
      tree.prop("compatible", Array(compatible.utf8))
      tree.prop("interrupt-controller", [])
      tree.prop("#interrupt-cells", interruptCellsBE(cells))
      tree.prop("phandle", interruptCellsBE(33))
      tree.prop("riscv,ndev", interruptCellsBE(32))
      tree.end()
      tree.end()
      let (blob, nodes) = inventory(tree)
      XCTAssertNil(firmwareInterruptControllers(blob, nodes), compatible)
    }
  }

  func testMalformedRiscvNdevRejectsWholeInventory() {
    for ndev in [UInt32(0), UInt32(1025)] {
      var tree = InterruptTree()
      tree.root()
      tree.begin("plic@a000000")
      tree.prop("compatible", Array("riscv,plic0\0".utf8))
      tree.prop("interrupt-controller", [])
      tree.prop("#interrupt-cells", interruptCellsBE(1))
      tree.prop("phandle", interruptCellsBE(33))
      tree.prop("riscv,ndev", interruptCellsBE(ndev))
      tree.end()
      tree.end()
      XCTAssertNil(firmwarePlatformNodes(tree.blob()), "ndev \(ndev)")
    }
  }

  func testRiscvAplicDecodesExactSourceAndSenseWithinFirmwareCapacity() {
    var tree = aplicTree()
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("interrupts", interruptCellsBE(9, 4, 63, 8))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.last else { return XCTFail() }
    let controllers = firmwareInterruptControllers(blob, nodes)
    XCTAssertEqual(controllers?.descriptions.first?.binding, .riscvAplic)
    switch decodeFirmwareInterrupts(blob, node: device, controllers: controllers!) {
    case .decoded(let interrupts):
      XCTAssertEqual(interrupts, [
        .riscvAplic(source: 9, trigger: .activeHighLevel),
        .riscvAplic(source: 63, trigger: .activeLowLevel),
      ])
    default:
      XCTFail("APLIC interrupts did not decode")
    }
  }

  func testRiscvAplicMalformedSourceAndFlagsFailClosed() {
    let shapes: [[UInt32]] = [
      [0, 4],  // source zero is never a wired interrupt
      [64, 4],  // outside this domain's 63 implemented sources
      [9, 0],  // no sense
      [9, 3],  // not one exact sense encoding
      [9, 4 | 0x100],  // reserved flag bits must not be masked away
    ]
    for (index, interrupt) in shapes.enumerated() {
      var tree = aplicTree()
      tree.begin("device")
      tree.prop("compatible", Array("vendor,device\0".utf8))
      tree.prop("interrupts", interruptCellsBE(contentsOf: interrupt))
      tree.end()
      tree.end()
      let (blob, nodes) = inventory(tree)
      guard let device = nodes.last else { return XCTFail("case \(index)") }
      XCTAssertEqual(
        decodeFirmwareInterrupts(
          blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!),
        .malformed, "case \(index)")
    }
  }

  func testRiscvAplicRequiresNumSourcesAndTwoCells() {
    for kind in 0...1 {
      var tree = InterruptTree()
      tree.root()
      tree.begin("interrupt-controller@c000000")
      tree.prop("compatible", Array("riscv,aplic\0".utf8))
      tree.prop("interrupt-controller", [])
      tree.prop("#interrupt-cells", interruptCellsBE(kind == 1 ? 3 : 2))
      tree.prop("phandle", interruptCellsBE(17))
      if kind == 1 { tree.prop("riscv,num-sources", interruptCellsBE(63)) }
      tree.end()
      tree.end()
      let (blob, nodes) = inventory(tree)
      XCTAssertNil(firmwareInterruptControllers(blob, nodes), "case \(kind)")
    }
  }

  func testBindingSpecificControllerIsUnsupportedRatherThanGuessed() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller")
    tree.prop("compatible", Array("vendor,interrupt-controller\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(2))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("device")
    tree.prop("compatible", Array("vendor,device\0".utf8))
    tree.prop("interrupts", interruptCellsBE(1, 2))
    tree.end()
    tree.end()
    let (blob, nodes) = inventory(tree)
    guard let device = nodes.last else { return XCTFail() }
    XCTAssertEqual(
      decodeFirmwareInterrupts(
        blob, node: device, controllers: firmwareInterruptControllers(blob, nodes)!),
      .unsupportedBinding(controller: 17))
  }

  /// Enumeration-scale shape: decoding one maximum-length wired-interrupt
  /// inventory must follow the device's interrupt count, not the number of
  /// unrelated controllers present in firmware. The controller index is built
  /// once outside the timed decode, as it is during platform enumeration.
  func testDecodeBenchmarkIsIndependentOfControllerPopulation() {
    var bytes: [UInt8] = []
    for index in 0..<UInt32(maximumFirmwareInterruptsPerDevice) {
      bytes += interruptCellsBE(0, index, 4)
    }
    let blob = InterruptBlob(bytes: bytes)
    let node = FirmwarePlatformNode(
      node: 2, parent: 1, name: FdtBytes(at: 0, length: 0), path: [],
      compatible: FdtBytes(at: 0, length: 0), registers: [], interruptParent: 1,
      interrupts: FdtBytes(at: 0, length: UInt64(bytes.count)), interruptsExtended: nil,
      power: FirmwarePowerResources(), iommus: nil, iommuMap: nil, iommuMapMask: nil,
      dmaCoherent: nil, isSimpleBus: false, isVirtioMmio: false)
    func controllers(_ count: Int) -> FirmwareInterruptControllerSet {
      var descriptions = [
        FirmwareInterruptControllerDescription(phandle: 1, node: 1, cells: 3, binding: .armGicV3)!
      ]
      for phandle in 2...UInt32(count) {
        descriptions.append(
          FirmwareInterruptControllerDescription(
            phandle: phandle, node: UInt64(phandle), cells: 1, binding: .bindingSpecific)!)
      }
      return FirmwareInterruptControllerSet(descriptions)!
    }
    func measure(_ count: Int, iterations: Int) -> UInt64 {
      let set = controllers(count)
      var decodedCount = 0
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      let start = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
      for _ in 0..<iterations {
        if case .decoded(let interrupts) = decodeFirmwareInterrupts(blob, node: node, controllers: set) {
          decodedCount += interrupts.count
        }
      }
      clock_gettime(CLOCK_MONOTONIC, &time)
      let end = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
      XCTAssertEqual(decodedCount, maximumFirmwareInterruptsPerDevice * iterations)
      return end - start
    }
    let iterations = 32
    let small = measure(16, iterations: iterations)
    let large = measure(4096, iterations: iterations)
    print(
      "firmware interrupt decode benchmark: \(small) ns with 16 controllers, \(large) ns with 4,096 for \(iterations) decodes")
  }

  func testControllerMetadataIsValidatedAcrossWholeInventory() {
    for kind in 0...3 {
      var tree = InterruptTree()
      tree.root()
      tree.begin("interrupt-controller")
      tree.prop("compatible", Array("arm,gic-v3\0".utf8))
      tree.prop("interrupt-controller", [])
      if kind != 0 { tree.prop("#interrupt-cells", interruptCellsBE(kind == 3 ? 0 : 3)) }
      switch kind {
      case 1:
        tree.prop("phandle", interruptCellsBE(17))
        tree.prop("linux,phandle", interruptCellsBE(18))
      case 2:
        tree.prop("phandle", interruptCellsBE(17))
      default:
        break
      }
      tree.end()
      if kind == 2 {
        tree.begin("second-controller")
        tree.prop("compatible", Array("arm,gic-v3\0".utf8))
        tree.prop("interrupt-controller", [])
        tree.prop("#interrupt-cells", interruptCellsBE(3))
        tree.prop("phandle", interruptCellsBE(17))
        tree.end()
      }
      tree.end()
      XCTAssertNil(firmwarePlatformNodes(tree.blob()), "case \(kind)")
    }
  }

  func testMalformedRiscvNumSourcesRejectsWholeInventory() {
    for sources in [UInt32(0), UInt32(1024)] {
      var tree = InterruptTree()
      tree.root()
      tree.begin("interrupt-controller@c000000")
      tree.prop("compatible", Array("riscv,aplic\0".utf8))
      tree.prop("interrupt-controller", [])
      tree.prop("#interrupt-cells", interruptCellsBE(2))
      tree.prop("phandle", interruptCellsBE(17))
      tree.prop("riscv,num-sources", interruptCellsBE(sources))
      tree.end()
      tree.end()
      XCTAssertNil(firmwarePlatformNodes(tree.blob()), "sources \(sources)")
    }
  }

  func testInterruptCellsWithoutControllerRemainValidNexusEvidence() {
    var tree = InterruptTree()
    tree.root()
    tree.begin("pci")
    tree.prop("compatible", Array("vendor,pci-host\0".utf8))
    tree.prop("#interrupt-cells", interruptCellsBE(1))
    tree.end()
    tree.end()
    let nodes = firmwarePlatformNodes(tree.blob())
    XCTAssertEqual(nodes?.count, 1)
    XCTAssertEqual(nodes?.first?.interruptCells, 1)
    XCTAssertEqual(nodes?.first?.interruptController, false)
  }

}

private func interruptCellsBE(contentsOf values: [UInt32]) -> [UInt8] {
  values.flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
}
