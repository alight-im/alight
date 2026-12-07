// Firmware description of tvmm's single PCIe host bridge. The guest-visible
// topology is architectural and immutable for the machine generation: one
// ECAM bus, 32 single-function slots, INTx swizzling for legacy pins and an
// identity requester-ID MSI map for MSI/MSI-X. The hypervisor's in-kernel
// interrupt controller owns actual delivery; this encoding only tells the
// guest how the wires are connected.

public enum VirtioPCIFirmwareInterruptKind: Sendable {
  /// GIC SPI parent cells are (0, interrupt number, level-high flags).
  case armGicSPI
  /// PLIC interrupt cells are the interrupt number alone.
  case riscvPlic
  /// APLIC interrupt cells are (interrupt number, level-high flags). An AIA
  /// machine uses this wired domain beside its IMSIC message controller.
  case riscvAplic
}

public struct VirtioPCIFirmwareInterrupts: Sendable {
  public let kind: VirtioPCIFirmwareInterruptKind
  public let parentPhandle: UInt32
  /// First of four consecutive architectural interrupt wires. For a GIC this
  /// is the architectural SPI INTID (32...1019), not the zero-based number
  /// placed in the device tree; encoding performs that binding conversion.
  public let base: UInt32
  /// MSI/MSI-X controller phandle. When present the bridge publishes an
  /// identity `msi-map` for the requester IDs possible on bus zero.
  public let msiPhandle: UInt32?
  /// Number of controller-specific MSI cells in each `msi-map` row. GIC ITS
  /// uses one device-ID cell; IMSIC uses none because message data is the
  /// interrupt identity itself.
  public let msiCells: UInt32

  public init?(
    kind: VirtioPCIFirmwareInterruptKind, parentPhandle: UInt32, base: UInt32,
    msiPhandle: UInt32?, msiCells: UInt32 = 1
  ) {
    guard parentPhandle != 0, msiPhandle != 0, msiCells <= 1 else { return nil }
    switch kind {
    case .armGicSPI:
      // Architectural SPIs occupy 32...1019; four pin wires are published.
      guard base >= 32, base <= 1016 else { return nil }
    case .riscvPlic, .riscvAplic:
      guard base != 0, base <= UInt32.max - 3 else { return nil }
    }
    self.kind = kind
    self.parentPhandle = parentPhandle
    self.base = base
    self.msiPhandle = msiPhandle
    self.msiCells = msiCells
  }
}

private func pciHex(_ value: UInt64) -> String {
  String(value, radix: 16, uppercase: false)
}

/// The device-tree node for the PCIe host bridge. tvmm's present PCI function
/// model decodes a 32-bit MMIO aperture, so this node publishes exactly that
/// aperture in PCI memory space rather than fabricating a 64-bit window. The
/// ECAM extent must cover the architectural one-megabyte bus-zero space the
/// bridge decoder implements.
public func virtioPCIFirmwareNode(
  ecam: GuestAperture,
  memory: GuestAperture,
  interrupts: VirtioPCIFirmwareInterrupts
) -> FdtNode? {
  guard ecam.length == 1 << 20, ecam.base & 4095 == 0,
    ecam.length <= UInt64(0xffff_ffff_ffff_ffff) - ecam.base,
    memory.length != 0, memory.base & 4095 == 0, memory.length & 4095 == 0,
    memory.length <= UInt64(UInt32.max),
    memory.base <= UInt64(UInt32.max),
    memory.length <= UInt64(UInt32.max) - memory.base + 1
  else { return nil }

  var properties = [
    FdtProperty(name: "compatible", value: fdtString("pci-host-ecam-generic")),
    FdtProperty(name: "device_type", value: fdtString("pci")),
    FdtProperty(name: "#address-cells", value: fdtCells([3])),
    FdtProperty(name: "#size-cells", value: fdtCells([2])),
    FdtProperty(
      name: "reg",
      value: fdtCells([
        UInt32(truncatingIfNeeded: ecam.base >> 32), UInt32(truncatingIfNeeded: ecam.base),
        UInt32(truncatingIfNeeded: ecam.length >> 32), UInt32(truncatingIfNeeded: ecam.length),
      ])),
    FdtProperty(name: "bus-range", value: fdtCells([0, 0])),
    FdtProperty(
      name: "ranges",
      value: fdtCells([
        0x02000000, 0, UInt32(truncatingIfNeeded: memory.base),
        0, UInt32(truncatingIfNeeded: memory.base),
        0, UInt32(truncatingIfNeeded: memory.length),
      ])),
    FdtProperty(name: "dma-coherent", value: []),
    FdtProperty(name: "interrupt-map-mask", value: fdtCells([0x1800, 0, 0, 7])),
  ]

  var interruptMap: [UInt32] = []
  interruptMap.reserveCapacity(32 * 4 * 8)
  for slot in 0..<32 {
    for pin in 1...4 {
      interruptMap.append(UInt32(slot << 11))
      interruptMap.append(0)
      interruptMap.append(0)
      interruptMap.append(UInt32(pin))
      interruptMap.append(interrupts.parentPhandle)
      let wire = interrupts.base + UInt32((slot + pin - 1) & 3)
      switch interrupts.kind {
      case .armGicSPI:
        interruptMap.append(0)  // SPI
        interruptMap.append(wire - 32)  // the binding numbers SPIs from zero
        interruptMap.append(4)  // level-high
      case .riscvPlic:
        interruptMap.append(wire)
      case .riscvAplic:
        interruptMap.append(wire)
        interruptMap.append(4)  // level-high
      }
    }
  }
  properties.append(FdtProperty(name: "interrupt-map", value: fdtCells(interruptMap)))
  if let msi = interrupts.msiPhandle {
    var map: [UInt32] = [0, msi]
    if interrupts.msiCells == 1 { map.append(0) }
    map.append(0x100)
    properties.append(FdtProperty(name: "msi-map", value: fdtCells(map)))
  }

  return FdtNode(name: "pcie@\(pciHex(ecam.base))", properties: properties)
}

/// The corresponding aarch64 interrupt-controller node for a machine whose
/// PCI firmware uses `.armGicSPI` and optional ITS MSI delivery. The caller
/// owns the guest-physical frames and passes only addresses it has placed in
/// the same machine description; this builder never invents a hardware
/// address. The distributor frame is exactly 64 KiB, each redistributor uses
/// the architectural 128 KiB RD+SGI pair, and an ITS uses its 128 KiB frame.
/// The ITS is a child because the binding interprets its `reg` through the
/// GIC node's address translation.
public func armGicFirmwareNode(
  distributor: GuestAperture,
  redistributor: GuestAperture,
  its: GuestAperture?,
  distributorPhandle: UInt32 = 1,
  itsPhandle: UInt32 = 2
) -> FdtNode? {
  guard distributor.length == 0x10000,
    redistributor.length >= 0x20000, redistributor.length & 0x1ffff == 0,
    distributor.base & 0xffff == 0, redistributor.base & 0xffff == 0,
    distributorPhandle != 0, itsPhandle != 0, distributorPhandle != itsPhandle
  else { return nil }
  func reg(_ extents: [GuestAperture]) -> [UInt8] {
    var cells: [UInt32] = []
    for extent in extents {
      cells.append(UInt32(truncatingIfNeeded: extent.base >> 32))
      cells.append(UInt32(truncatingIfNeeded: extent.base))
      cells.append(UInt32(truncatingIfNeeded: extent.length >> 32))
      cells.append(UInt32(truncatingIfNeeded: extent.length))
    }
    return fdtCells(cells)
  }
  var children: [FdtNode] = []
  if let its {
    guard its.length == 0x20000, its.base & 0xffff == 0 else { return nil }
    children.append(
      FdtNode(
        name: "msi-controller@\(pciHex(its.base))",
        properties: [
          FdtProperty(name: "compatible", value: fdtString("arm,gic-v3-its")),
          FdtProperty(name: "msi-controller", value: []),
          FdtProperty(name: "#msi-cells", value: fdtCells([1])),
          FdtProperty(name: "reg", value: reg([its])),
          FdtProperty(name: "phandle", value: fdtCells([itsPhandle])),
        ]))
  }
  return FdtNode(
    name: "interrupt-controller@\(pciHex(distributor.base))",
    properties: [
      FdtProperty(name: "compatible", value: fdtString("arm,gic-v3")),
      FdtProperty(name: "#interrupt-cells", value: fdtCells([3])),
      FdtProperty(name: "#address-cells", value: fdtCells([2])),
      FdtProperty(name: "#size-cells", value: fdtCells([2])),
      FdtProperty(name: "ranges", value: []),
      FdtProperty(name: "interrupt-controller", value: []),
      FdtProperty(name: "reg", value: reg([distributor, redistributor])),
      FdtProperty(name: "phandle", value: fdtCells([distributorPhandle])),
    ],
    children: children)
}
