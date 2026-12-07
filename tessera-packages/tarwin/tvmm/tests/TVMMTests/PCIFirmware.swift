import Testing

@testable import TVMM

private func firmwareProperty(_ node: FdtNode, _ name: String) -> [UInt8]? {
  node.properties.first { $0.name == name }?.value
}

private func cells(_ bytes: [UInt8]) -> [UInt32] {
  guard bytes.count % 4 == 0 else { return [] }
  var result: [UInt32] = []
  for offset in stride(from: 0, to: bytes.count, by: 4) {
    result.append(
      UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
        | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3]))
  }
  return result
}

private func pciFixture(_ kind: VirtioPCIFirmwareInterruptKind = .armGicSPI) -> (
  node: FdtNode, interrupts: VirtioPCIFirmwareInterrupts
)? {
  guard let interrupts = VirtioPCIFirmwareInterrupts(
    kind: kind, parentPhandle: 1, base: kind == .armGicSPI ? 32 : 16, msiPhandle: 2),
    let node = virtioPCIFirmwareNode(
      ecam: GuestAperture(base: 0x40000000, length: 0x100000),
      memory: GuestAperture(base: 0x10000000, length: 0x2000000),
      interrupts: interrupts)
  else { return nil }
  return (node, interrupts)
}

@Test func pciFirmwarePublishesExactEcamMemoryAndMsiConfiguration() {
  guard let fixture = pciFixture() else {
    Issue.record("valid PCI firmware description was rejected")
    return
  }
  let node = fixture.node
  #expect(node.name == "pcie@40000000")
  #expect(firmwareProperty(node, "compatible") == fdtString("pci-host-ecam-generic"))
  #expect(firmwareProperty(node, "device_type") == fdtString("pci"))
  #expect(cells(firmwareProperty(node, "#address-cells") ?? []) == [3])
  #expect(cells(firmwareProperty(node, "#size-cells") ?? []) == [2])
  #expect(cells(firmwareProperty(node, "reg") ?? []) == [0, 0x40000000, 0, 0x100000])
  #expect(cells(firmwareProperty(node, "bus-range") ?? []) == [0, 0])
  #expect(
    cells(firmwareProperty(node, "ranges") ?? []) == [
      0x02000000, 0, 0x10000000, 0, 0x10000000, 0, 0x02000000,
    ])
  #expect(firmwareProperty(node, "dma-coherent") == [])
  #expect(cells(firmwareProperty(node, "interrupt-map-mask") ?? []) == [0x1800, 0, 0, 7])
  #expect(cells(firmwareProperty(node, "msi-map") ?? []) == [0, 2, 0, 0x100])
}

@Test func pciFirmwareInterruptMapUsesArchitecturalPinSwizzleForEverySlot() {
  guard let fixture = pciFixture() else {
    Issue.record("valid PCI firmware description was rejected")
    return
  }
  let map = cells(firmwareProperty(fixture.node, "interrupt-map") ?? [])
  #expect(map.count == 32 * 4 * 8)
  #expect(Array(map[..<8]) == [0, 0, 0, 1, 1, 0, 0, 4])
  let slotOnePinFour = 8 * (4 + 3)
  #expect(Array(map[slotOnePinFour..<(slotOnePinFour + 8)]) == [
    1 << 11, 0, 0, 4, 1, 0, 0, 4,
  ])
  let last = map.count - 8
  #expect(Array(map[last...]) == [31 << 11, 0, 0, 4, 1, 0, 2, 4])
}

@Test func pciFirmwareRiscvInterruptCellsUsePlicWireOnly() {
  guard let fixture = pciFixture(.riscvPlic) else {
    Issue.record("valid rv64 PCI firmware description was rejected")
    return
  }
  let map = cells(firmwareProperty(fixture.node, "interrupt-map") ?? [])
  #expect(map.count == 32 * 4 * 6)
  #expect(Array(map[..<6]) == [0, 0, 0, 1, 1, 16])
  #expect(Array(map[(map.count - 6)...]) == [31 << 11, 0, 0, 4, 1, 18])
}

@Test func pciFirmwareRiscvAplicInterruptCellsCarrySourceAndLevelHighTrigger() {
  guard let fixture = pciFixture(.riscvAplic) else {
    Issue.record("valid rv64 AIA PCI firmware description was rejected")
    return
  }
  let map = cells(firmwareProperty(fixture.node, "interrupt-map") ?? [])
  #expect(map.count == 32 * 4 * 7)
  #expect(Array(map[..<7]) == [0, 0, 0, 1, 1, 16, 4])
  #expect(Array(map[(map.count - 7)...]) == [31 << 11, 0, 0, 4, 1, 18, 4])
}

@Test func pciFirmwareRejectsUnsupportedAperturesAndInterruptFacts() {
  guard let interrupts = VirtioPCIFirmwareInterrupts(
    kind: .armGicSPI, parentPhandle: 1, base: 32, msiPhandle: 2)
  else {
    Issue.record("valid interrupt description was rejected")
    return
  }
  #expect(
    virtioPCIFirmwareNode(
      ecam: GuestAperture(base: 0x40000000, length: 0x80000),
      memory: GuestAperture(base: 0x10000000, length: 0x2000000),
      interrupts: interrupts) == nil)
  #expect(
    virtioPCIFirmwareNode(
      ecam: GuestAperture(base: 0x40000000, length: 0x100000),
      memory: GuestAperture(base: 0xfffff000, length: 0x2000),
      interrupts: interrupts) == nil)
  #expect(
    virtioPCIFirmwareNode(
      ecam: GuestAperture(base: 0x40000000, length: 0x200000),
      memory: GuestAperture(base: 0x10000000, length: 0x2000000),
      interrupts: interrupts) == nil)
  #expect(
    virtioPCIFirmwareNode(
      ecam: GuestAperture(base: 0x40000000, length: 0x100000),
      memory: GuestAperture(base: 0x10000001, length: 0x2000000),
      interrupts: interrupts) == nil)
  #expect(
    VirtioPCIFirmwareInterrupts(kind: .armGicSPI, parentPhandle: 1, base: 31, msiPhandle: 2)
      == nil)
  #expect(
    VirtioPCIFirmwareInterrupts(kind: .armGicSPI, parentPhandle: 1, base: 32, msiPhandle: 0)
      == nil)
}

@Test func armGicFirmwareNodePublishesExactFramesAndPhandles() {
  guard let node = armGicFirmwareNode(
    distributor: GuestAperture(base: 0x8000000, length: 0x10000),
    redistributor: GuestAperture(base: 0x80a0000, length: 0x40000),
    its: GuestAperture(base: 0x8100000, length: 0x20000))
  else {
    Issue.record("valid GIC firmware description was rejected")
    return
  }
  #expect(node.name == "interrupt-controller@8000000")
  #expect(firmwareProperty(node, "compatible") == fdtString("arm,gic-v3"))
  #expect(cells(firmwareProperty(node, "#interrupt-cells") ?? []) == [3])
  #expect(cells(firmwareProperty(node, "#address-cells") ?? []) == [2])
  #expect(cells(firmwareProperty(node, "#size-cells") ?? []) == [2])
  #expect(firmwareProperty(node, "ranges") == [])
  #expect(cells(firmwareProperty(node, "reg") ?? []) == [
    0, 0x8000000, 0, 0x10000, 0, 0x80a0000, 0, 0x40000,
  ])
  #expect(cells(firmwareProperty(node, "phandle") ?? []) == [1])
  #expect(node.children.count == 1)
  let its = node.children[0]
  #expect(its.name == "msi-controller@8100000")
  #expect(firmwareProperty(its, "compatible") == fdtString("arm,gic-v3-its"))
  #expect(firmwareProperty(its, "msi-controller") == [])
  #expect(cells(firmwareProperty(its, "#msi-cells") ?? []) == [1])
  #expect(cells(firmwareProperty(its, "reg") ?? []) == [0, 0x8100000, 0, 0x20000])
  #expect(cells(firmwareProperty(its, "phandle") ?? []) == [2])

  #expect(
    armGicFirmwareNode(
      distributor: GuestAperture(base: 0x8000000, length: 0x8000),
      redistributor: GuestAperture(base: 0x80a0000, length: 0x20000),
      its: nil) == nil)
  #expect(
    armGicFirmwareNode(
      distributor: GuestAperture(base: 0x8000000, length: 0x10000),
      redistributor: GuestAperture(base: 0x80a0000, length: 0x30000),
      its: nil) == nil)
}

@Test func pciFirmwareTreeSerializesThroughTheFlattenedWriter() {
  guard let fixture = pciFixture(),
    let gic = armGicFirmwareNode(
      distributor: GuestAperture(base: 0x8000000, length: 0x10000),
      redistributor: GuestAperture(base: 0x80a0000, length: 0x20000),
      its: GuestAperture(base: 0x8100000, length: 0x20000))
  else {
    Issue.record("valid firmware nodes were rejected")
    return
  }
  let root = FdtNode(
    name: "",
    properties: [
      FdtProperty(name: "#address-cells", value: fdtCells([2])),
      FdtProperty(name: "#size-cells", value: fdtCells([2])),
    ],
    children: [gic, fixture.node])
  guard let blob = flattenedDeviceTree(root: root) else {
    Issue.record("valid PCI firmware tree was not encodable")
    return
  }
  #expect(blob.count > 4096)
}
