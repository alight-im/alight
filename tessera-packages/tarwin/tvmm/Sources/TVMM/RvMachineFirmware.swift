// Complete rv64 machine firmware composition. The machine described here is
// an AIA machine: every hart has its local interrupt controller, wired PCI
// interrupts enter one supervisor APLIC domain, that domain delivers them as
// MSIs to the supervisor IMSIC interrupt files, and PCI MSI/MSI-X uses the
// same IMSIC directly. This composer proves those facts as one coherent tree;
// it never publishes a PLIC or a direct-injection controller the hypervisor
// did not put in the machine.

/// The paging mode firmware states for every rv64 hart. There is no svbare
/// case: a Tarwin machine requires supervisor paging evidence rather than a
/// mode in which kernel virtual-memory setup cannot be proven.
public enum Rv64MachineMmuMode: Sendable {
  case sv39, sv48, sv57

  var firmwareName: String {
    switch self {
    case .sv39: return "riscv,sv39"
    case .sv48: return "riscv,sv48"
    case .sv57: return "riscv,sv57"
    }
  }
}

private func rvFirmwareWordValid(_ word: String) -> Bool {
  guard !word.isEmpty, word.count <= 256 else { return false }
  return word.utf8.allSatisfy {
    $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z")
      || $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") || $0 == UInt8(ascii: "_")
  }
}

/// The exact ISA evidence published for each hart. `isa` is the legacy
/// concatenated `riscv,isa` string and `extensions` is the canonical
/// `riscv,isa-extensions` list. The caller supplies both because only the
/// hypervisor's admitted CPU feature set knows which multi-letter extensions
/// are real; the composer validates shape, uniqueness and the extensions
/// needed by the machine it describes rather than deriving ISA facts.
public struct Rv64MachineFirmwareISA: Sendable {
  public let isa: String
  public let extensions: [String]

  public init?(isa: String, extensions: [String]) {
    guard isa.hasPrefix("rv64i"), rvFirmwareWordValid(isa) else { return nil }
    var seen = Set<String>()
    for extensionName in extensions {
      guard rvFirmwareWordValid(extensionName), seen.insert(extensionName).inserted
      else { return nil }
    }
    // The machine below necessarily exposes architectural counters, Sstc
    // timer comparison and supervisor AIA. Omitting any one would make the
    // tree internally false even if every individual node were well formed.
    guard seen.contains("i"), seen.contains("zicntr"), seen.contains("sstc"),
      seen.contains("ssaia")
    else { return nil }
    self.isa = isa
    self.extensions = extensions
  }
}

/// The implemented interrupt identity/source capacities of the machine's
/// AIA. These are hardware facts of the virtual interrupt controller, not
/// quantities firmware may tune independently of the hypervisor.
public struct Rv64MachineAiaGeometry: Sendable {
  public let aplicSourceCount: UInt32
  public let imsicIdentityCount: UInt32

  public init?(aplicSourceCount: UInt32, imsicIdentityCount: UInt32) {
    // APLIC source zero is reserved and the architectural encoding carries
    // at most ten source bits in the device-tree use here. IMSIC identity
    // zero is the never-interrupt identity; the architecture's implemented
    // range is bounded by the eleven-bit message data field.
    guard aplicSourceCount >= 4, aplicSourceCount <= 1023,
      imsicIdentityCount != 0, imsicIdentityCount <= 2047
    else { return nil }
    self.aplicSourceCount = aplicSourceCount
    self.imsicIdentityCount = imsicIdentityCount
  }
}

private func rv64CpuFirmwareNode(
  topology: MachineCpuTopology, index: Int, isa: Rv64MachineFirmwareISA,
  mmuMode: Rv64MachineMmuMode, interruptPhandle: UInt32
) -> FdtNode? {
  guard let identifier = topology.identifier(index),
    case .rv64Hart(let hart) = identifier, hart <= UInt64(UInt32.max)
  else { return nil }
  return FdtNode(
    name: "cpu@\(machineFirmwareHex(hart))",
    properties: [
      FdtProperty(name: "device_type", value: fdtString("cpu")),
      FdtProperty(name: "compatible", value: fdtString("riscv")),
      FdtProperty(name: "reg", value: fdtCells([UInt32(hart)])),
      FdtProperty(name: "riscv,isa", value: fdtString(isa.isa)),
      FdtProperty(name: "riscv,isa-extensions", value: fdtStringList(isa.extensions)),
      FdtProperty(name: "mmu-type", value: fdtString(mmuMode.firmwareName)),
      FdtProperty(name: "status", value: fdtString("okay")),
    ],
    children: [
      FdtNode(
        name: "interrupt-controller",
        properties: [
          FdtProperty(name: "compatible", value: fdtString("riscv,cpu-intc")),
          FdtProperty(name: "#interrupt-cells", value: fdtCells([1])),
          FdtProperty(name: "interrupt-controller", value: []),
          FdtProperty(name: "phandle", value: fdtCells([interruptPhandle])),
        ])
    ])
}

private func rv64AplicFirmwareNode(
  aperture: GuestAperture, phandle: UInt32, imsicPhandle: UInt32, sourceCount: UInt32
) -> FdtNode {
  FdtNode(
    name: "interrupt-controller@\(machineFirmwareHex(aperture.base))",
    properties: [
      FdtProperty(name: "compatible", value: fdtString("riscv,aplic")),
      FdtProperty(name: "interrupt-controller", value: []),
      FdtProperty(name: "#interrupt-cells", value: fdtCells([2])),
      FdtProperty(
        name: "reg",
        value: fdtCells([
          UInt32(truncatingIfNeeded: aperture.base >> 32),
          UInt32(truncatingIfNeeded: aperture.base),
          UInt32(truncatingIfNeeded: aperture.length >> 32),
          UInt32(truncatingIfNeeded: aperture.length),
        ])),
      FdtProperty(name: "msi-parent", value: fdtCells([imsicPhandle])),
      FdtProperty(name: "riscv,num-sources", value: fdtCells([sourceCount])),
      FdtProperty(name: "phandle", value: fdtCells([phandle])),
    ])
}

private func rv64ImsicFirmwareNode(
  aperture: GuestAperture, phandle: UInt32, cpuPhandles: [UInt32], identityCount: UInt32
) -> FdtNode {
  var routes: [UInt32] = []
  for cpuPhandle in cpuPhandles {
    // Cause 9 is the supervisor external interrupt: the route of the
    // supervisor interrupt file belonging to this hart.
    routes.append(contentsOf: [cpuPhandle, 9])
  }
  return FdtNode(
    name: "interrupt-controller@\(machineFirmwareHex(aperture.base))",
    properties: [
      FdtProperty(name: "compatible", value: fdtString("riscv,imsics")),
      FdtProperty(name: "interrupt-controller", value: []),
      FdtProperty(name: "msi-controller", value: []),
      FdtProperty(name: "#msi-cells", value: fdtCells([0])),
      FdtProperty(name: "#interrupt-cells", value: fdtCells([0])),
      FdtProperty(
        name: "reg",
        value: fdtCells([
          UInt32(truncatingIfNeeded: aperture.base >> 32),
          UInt32(truncatingIfNeeded: aperture.base),
          UInt32(truncatingIfNeeded: aperture.length >> 32),
          UInt32(truncatingIfNeeded: aperture.length),
        ])),
      FdtProperty(name: "interrupts-extended", value: fdtCells(routes)),
      FdtProperty(name: "riscv,num-ids", value: fdtCells([identityCount])),
      FdtProperty(name: "phandle", value: fdtCells([phandle])),
    ])
}

/// One coherent DTSpec machine description for an rv64 Tarwin or Linux
/// guest. The tree describes every possible hart in the rectangular topology;
/// hot-plug capacity is machine capacity while the SBI control plane decides
/// whether a hart is started. The PCI node's legacy interrupt map uses the
/// APLIC's two-cell source/trigger form and its MSI map names the IMSIC, so
/// wired and message-signalled routes never diverge.
public struct Rv64MachineFirmware {
  public let root: FdtNode
  /// The RAM aperture the tree describes. Direct-boot placement uses this
  /// rather than trusting a second, possibly divergent caller input.
  public let ram: GuestAperture
  /// The machine's MMIO apertures: ECAM, PCI memory, APLIC and IMSIC. They
  /// are typed reservations in the Tarwin physical-memory map even though
  /// they are outside RAM.
  public let machineReservations: [GuestAperture]

  public init?(
    ram: GuestAperture,
    topology: MachineCpuTopology,
    isa: Rv64MachineFirmwareISA,
    mmuMode: Rv64MachineMmuMode,
    timebaseFrequency: UInt32,
    ecam: GuestAperture,
    pciMemory: GuestAperture,
    aplic: GuestAperture,
    imsic: GuestAperture,
    aia: Rv64MachineAiaGeometry,
    pciInterruptBase: UInt32,
    bootArguments: String? = nil
  ) {
    guard topology.architecture == .rv64, topology.identifiersAreUnique(),
      timebaseFrequency != 0,
      machineApertureValid(ram), machineApertureValid(ecam),
      machineApertureValid(pciMemory), machineApertureValid(aplic),
      machineApertureValid(imsic),
      aplic.length >= 0x4000,
      imsic.length == UInt64(topology.maximumCount) * 4096,
      pciInterruptBase != 0,
      UInt64(pciInterruptBase) + 3 <= UInt64(aia.aplicSourceCount)
    else { return nil }

    let mmio = [ecam, pciMemory, aplic, imsic]
    for index in mmio.indices {
      guard !machineAperturesOverlap(ram, mmio[index]) else { return nil }
      for other in 0..<index {
        guard !machineAperturesOverlap(mmio[other], mmio[index]) else { return nil }
      }
    }
    if let bootArguments {
      guard !bootArguments.utf8.contains(0) else { return nil }
    }

    let aplicPhandle: UInt32 = 1
    let imsicPhandle: UInt32 = 2
    guard let interrupts = VirtioPCIFirmwareInterrupts(
      kind: .riscvAplic, parentPhandle: aplicPhandle, base: pciInterruptBase,
      msiPhandle: imsicPhandle, msiCells: 0),
      let pci = virtioPCIFirmwareNode(
        ecam: ecam, memory: pciMemory, interrupts: interrupts)
    else { return nil }

    var cpuNodes: [FdtNode] = []
    var cpuPhandles: [UInt32] = []
    cpuNodes.reserveCapacity(topology.maximumCount)
    cpuPhandles.reserveCapacity(topology.maximumCount)
    for index in 0..<topology.maximumCount {
      let phandle = UInt32(0x100 + index)
      guard let node = rv64CpuFirmwareNode(
        topology: topology, index: index, isa: isa, mmuMode: mmuMode,
        interruptPhandle: phandle)
      else { return nil }
      cpuNodes.append(node)
      cpuPhandles.append(phandle)
    }

    let memory = FdtNode(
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
      ])
    let cpus = FdtNode(
      name: "cpus",
      properties: [
        FdtProperty(name: "#address-cells", value: fdtCells([1])),
        FdtProperty(name: "#size-cells", value: fdtCells([0])),
        FdtProperty(name: "timebase-frequency", value: fdtCells([timebaseFrequency])),
      ],
      children: cpuNodes)
    let soc = FdtNode(
      name: "soc",
      properties: [
        FdtProperty(name: "compatible", value: fdtString("simple-bus")),
        FdtProperty(name: "#address-cells", value: fdtCells([2])),
        FdtProperty(name: "#size-cells", value: fdtCells([2])),
        // An empty ranges property is the device-tree identity translation
        // for the machine's MMIO apertures.
        FdtProperty(name: "ranges", value: []),
      ],
      children: [
        rv64AplicFirmwareNode(
          aperture: aplic, phandle: aplicPhandle, imsicPhandle: imsicPhandle,
          sourceCount: aia.aplicSourceCount),
        rv64ImsicFirmwareNode(
          aperture: imsic, phandle: imsicPhandle, cpuPhandles: cpuPhandles,
          identityCount: aia.imsicIdentityCount),
        pci,
      ])

    var children = [memory, cpus, soc]
    if let bootArguments {
      children.append(
        FdtNode(
          name: "chosen",
          properties: [FdtProperty(name: "bootargs", value: fdtString(bootArguments))]))
    }
    self.ram = ram
    machineReservations = mmio
    root = FdtNode(
      name: "",
      properties: [
        FdtProperty(name: "compatible", value: fdtString("tessera,tvmm")),
        FdtProperty(name: "model", value: fdtString("Tessera tvmm rv64 virtual machine")),
        FdtProperty(name: "#address-cells", value: fdtCells([2])),
        FdtProperty(name: "#size-cells", value: fdtCells([2])),
        FdtProperty(name: "interrupt-parent", value: fdtCells([aplicPhandle])),
      ],
      children: children)
  }

  /// Serialize the composed tree through the one deterministic writer.
  /// rv64 hart zero is always topology index zero in tvmm's rectangular
  /// topology, so its DTSpec boot CPU physical ID is zero.
  public func flattened(memoryReservations: [FdtMemoryReservation] = []) -> [UInt8]? {
    flattenedDeviceTree(root: root, memoryReservations: memoryReservations, bootCpu: 0)
  }
}
