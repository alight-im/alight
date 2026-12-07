// Complete aarch64 machine firmware composition. tvmm's device models own
// their individual nodes; this composer is the single place that proves those
// nodes describe one coherent guest physical machine before the tree is
// flattened and pinned for a direct kernel boot.

func machineFirmwareHex(_ value: UInt64) -> String {
  String(value, radix: 16, uppercase: false)
}

func machineApertureValid(_ aperture: GuestAperture, pageAligned: Bool = true) -> Bool {
  aperture.length != 0 && aperture.length <= UInt64.max - aperture.base
    && (!pageAligned
      || (aperture.base & 4095 == 0 && aperture.length & 4095 == 0
        && aperture.gapBase & 4095 == 0 && aperture.gapLength & 4095 == 0))
}

private func machineApertureEnd(_ aperture: GuestAperture) -> UInt64 {
  aperture.base + aperture.length
}

/// Whether the two share a byte. A gap is not part of its aperture, so a
/// window that lies wholly in the gap of RAM does not overlap RAM.
func machineAperturesOverlap(_ left: GuestAperture, _ right: GuestAperture) -> Bool {
  guard left.base < machineApertureEnd(right) && right.base < machineApertureEnd(left) else {
    return false
  }
  if left.gapLength == 0 && right.gapLength == 0 { return true }
  for first in left.extents {
    for second in right.extents
    where first.base < machineApertureEnd(second) && second.base < machineApertureEnd(first) {
      return true
    }
  }
  return false
}

/// The architected timer binding for the virtual timers the hypervisor
/// implements in kernel. The numeric order is the armv8-timer binding's
/// secure-physical, physical, virtual and hypervisor timer order; type 1 is
/// the GIC binding's PPI marker and flag 4 is level-high.
public func armArchitectedTimerFirmwareNode() -> FdtNode {
  var interruptCells: [UInt32] = []
  for number in [UInt32(13), 14, 11, 10] {
    interruptCells.append(contentsOf: [1, number, 4])
  }
  return FdtNode(
    name: "timer",
    properties: [
      FdtProperty(name: "compatible", value: fdtString("arm,armv8-timer")),
      FdtProperty(name: "interrupts", value: fdtCells(interruptCells)),
      FdtProperty(name: "always-on", value: []),
    ])
}

private func armCpuAffinity(_ coordinate: MachineCpuCoordinate) -> UInt64 {
  UInt64(coordinate.thread)
    | UInt64(coordinate.core) << 8
    | UInt64(coordinate.socket & 0xff) << 16
    | UInt64((coordinate.socket >> 8) & 0xff) << 32
}

private func armCpuFirmwareNode(
  topology: MachineCpuTopology, index: Int
) -> FdtNode? {
  guard let coordinate = topology.coordinate(index) else { return nil }
  let affinity = armCpuAffinity(coordinate)
  return FdtNode(
    name: "cpu@\(machineFirmwareHex(affinity))",
    properties: [
      FdtProperty(name: "device_type", value: fdtString("cpu")),
      FdtProperty(name: "compatible", value: fdtString("arm,armv8")),
      FdtProperty(
        name: "reg",
        value: fdtCells([
          UInt32(truncatingIfNeeded: affinity >> 32),
          UInt32(truncatingIfNeeded: affinity),
        ])),
      FdtProperty(name: "enable-method", value: fdtString("psci")),
    ])
}

/// One coherent DTSpec machine description for an aarch64 Tarwin or Linux
/// guest. The tree describes every possible vCPU in the rectangular topology:
/// hot-plug capacity is architectural machine capacity, while the PSCI control
/// plane decides whether each vCPU is present or merely off. Interrupt routing
/// is explicit: the root delegates ordinary interrupt specifiers to the vGIC,
/// the architectural timer uses its PPIs, and the PCI node's map uses the
/// caller-selected architectural SPI base and identity ITS MSI map.
public struct ArmMachineFirmware {
  public let root: FdtNode
  /// The RAM aperture the tree describes. Direct-boot placement uses this
  /// rather than trusting a second, possibly divergent caller input.
  public let ram: GuestAperture
  /// The machine's MMIO apertures: ECAM, PCI memory, vGIC distributor,
  /// vGIC redistributors and ITS. They are typed reservations in the Tarwin
  /// physical-memory map even though they are outside RAM.
  public let machineReservations: [GuestAperture]

  public init?(
    ram: GuestAperture,
    topology: MachineCpuTopology,
    ecam: GuestAperture,
    pciMemory: GuestAperture,
    gicDistributor: GuestAperture,
    gicRedistributor: GuestAperture,
    its: GuestAperture,
    pciInterruptBase: UInt32,
    bootArguments: String? = nil
  ) {
    guard topology.architecture == .aarch64, topology.identifiersAreUnique(),
      machineApertureValid(ram), machineApertureValid(ecam),
      machineApertureValid(pciMemory), machineApertureValid(gicDistributor),
      machineApertureValid(gicRedistributor), machineApertureValid(its),
      gicRedistributor.length == UInt64(topology.maximumCount) * 0x20000
    else { return nil }

    // The MMIO windows are fixed machine composition inputs. None may claim
    // bytes that firmware simultaneously publishes as RAM, and no two MMIO
    // windows may claim each other. The window count is architecturally fixed,
    // so admission never scans machine or device history.
    let mmio = [ecam, pciMemory, gicDistributor, gicRedistributor, its]
    for index in mmio.indices {
      guard !machineAperturesOverlap(ram, mmio[index]) else { return nil }
      for other in 0..<index {
        guard !machineAperturesOverlap(mmio[other], mmio[index]) else { return nil }
      }
    }

    if let bootArguments {
      guard !bootArguments.utf8.contains(0) else { return nil }
    }

    let gicPhandle: UInt32 = 1
    let itsPhandle: UInt32 = 2
    guard let interrupts = VirtioPCIFirmwareInterrupts(
      kind: .armGicSPI, parentPhandle: gicPhandle, base: pciInterruptBase,
      msiPhandle: itsPhandle),
      let pci = virtioPCIFirmwareNode(
        ecam: ecam, memory: pciMemory, interrupts: interrupts),
      let gic = armGicFirmwareNode(
        distributor: gicDistributor, redistributor: gicRedistributor, its: its,
        distributorPhandle: gicPhandle, itsPhandle: itsPhandle)
    else { return nil }

    var cpuNodes: [FdtNode] = []
    cpuNodes.reserveCapacity(topology.maximumCount)
    for index in 0..<topology.maximumCount {
      guard let node = armCpuFirmwareNode(topology: topology, index: index)
      else { return nil }
      cpuNodes.append(node)
    }

    var children = [
      FdtNode(
        name: "memory@\(machineFirmwareHex(ram.base))",
        properties: [
          FdtProperty(name: "device_type", value: fdtString("memory")),
          FdtProperty(
            name: "reg",
            value: fdtCells(
              ram.extents.flatMap { extent in
                [
                  UInt32(truncatingIfNeeded: extent.base >> 32),
                  UInt32(truncatingIfNeeded: extent.base),
                  UInt32(truncatingIfNeeded: extent.length >> 32),
                  UInt32(truncatingIfNeeded: extent.length),
                ]
              })),
        ]),
      FdtNode(
        name: "cpus",
        properties: [
          FdtProperty(name: "#address-cells", value: fdtCells([2])),
          FdtProperty(name: "#size-cells", value: fdtCells([0])),
        ],
        children: cpuNodes),
      gic,
      armPsciFirmwareNode(),
      pci,
      armArchitectedTimerFirmwareNode(),
    ]
    if let bootArguments {
      children.append(
        FdtNode(
          name: "chosen",
          properties: [
            FdtProperty(name: "bootargs", value: fdtString(bootArguments))
          ]))
    }

    self.ram = ram
    machineReservations = mmio
    root = FdtNode(
      name: "",
      properties: [
        FdtProperty(name: "compatible", value: fdtString("tessera,tvmm")),
        FdtProperty(name: "model", value: fdtString("Tessera tvmm virtual machine")),
        FdtProperty(name: "#address-cells", value: fdtCells([2])),
        FdtProperty(name: "#size-cells", value: fdtCells([2])),
        FdtProperty(name: "interrupt-parent", value: fdtCells([gicPhandle])),
      ],
      children: children)
  }

  /// Serialize the composed tree through the one deterministic writer.
  /// Virtual CPU zero is always coordinate (0,0,0) in tvmm's rectangular
  /// topology, so its affinity value and DTSpec boot CPU physical ID are zero.
  public func flattened(memoryReservations: [FdtMemoryReservation] = []) -> [UInt8]? {
    flattenedDeviceTree(
      root: root, memoryReservations: memoryReservations, bootCpu: 0)
  }
}
