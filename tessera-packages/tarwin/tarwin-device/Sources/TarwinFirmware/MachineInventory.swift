/// The machine's device inventory (Tarwin.md section 19.1): the
/// firmware-described devices and every PCI hierarchy composed into one
/// parent-first snapshot the hardware registry stages, each device with its
/// identity, resources, power capabilities, IOMMU group and parent.
///
/// Enumeration runs at boot and again on a hot-plug notification, under the
/// registry lock; it is a function of the evidence it is given, so running it
/// again over an unchanged machine yields the same snapshot.

import KCore
import TarwinDevice

/// A wired interrupt as firmware describes it: the controller's interrupt
/// number and how the line signals.
public struct MachineWiredInterrupt: Equatable, Sendable {
  public let number: UInt32
  public let levelTriggered: Bool
  public let activeLow: Bool
  public let shared: Bool
  public let wakeCapable: Bool
  public init(
    number: UInt32, levelTriggered: Bool, activeLow: Bool, shared: Bool, wakeCapable: Bool
  ) {
    self.number = number
    self.levelTriggered = levelTriggered
    self.activeLow = activeLow
    self.shared = shared
    self.wakeCapable = wakeCapable
  }
}

/// One firmware-described device, whichever firmware described it.
public struct MachineFirmwareDevice: Equatable, Sendable {
  /// The device's `DeviceLocation.firmware` value, unique in the inventory.
  public var id: UInt64
  /// The enclosing firmware device; nil, or a device the inventory does not
  /// hold, makes this one a root.
  public var parent: UInt64?
  /// Position evidence: the ACPI namespace path or the device-tree path.
  public var path: [UInt8]
  /// See `firmwareIdentity`.
  public var identity: UInt64
  public var memory: [DeviceRange]
  public var interrupts: [MachineWiredInterrupt]
  public var powerStates: UInt8
  public var wakeCapable: Bool
  /// ACPI `_ADR`: under a PCI bus, the device and function this object
  /// accompanies.
  public var address: UInt64?
  /// The device is a PCI host bridge for this segment and root bus.
  public var pciRoot: AcpiPciRoot?
  /// The kernel drives this device itself (an interrupt controller, a host
  /// bridge, an IOMMU): it is in the registry as a parent and never has a
  /// slot, and nothing else may be granted its registers.
  public var kernelOwned: Bool
  /// Firmware's description failed or could not be decoded: the device is
  /// listed and cannot be handed to a driver.
  public var unusable: Bool
  /// Set by the IOMMU owner on devices it cannot tell apart (they issue DMA
  /// under one stream): devices with the same value form one group. Nil is a
  /// device with a group of its own.
  public var dmaGroup: UInt64?
  /// Textual match evidence, separate from the fixed-size kernel hardware
  /// record. Malformed text makes the device unusable rather than publishing
  /// replacement characters or a partial identifier.
  public var matchEvidence: FirmwareMatchEvidence?

  public init(
    id: UInt64, parent: UInt64?, path: [UInt8], identity: UInt64, memory: [DeviceRange] = [],
    interrupts: [MachineWiredInterrupt] = [], powerStates: UInt8 = DevicePowerState.d0.bit,
    wakeCapable: Bool = false, address: UInt64? = nil, pciRoot: AcpiPciRoot? = nil,
    kernelOwned: Bool = false, unusable: Bool = false, dmaGroup: UInt64? = nil,
    matchEvidence: FirmwareMatchEvidence? = nil
  ) {
    self.id = id
    self.parent = parent
    self.path = path
    self.identity = identity
    self.memory = memory
    self.interrupts = interrupts
    self.powerStates = powerStates
    self.wakeCapable = wakeCapable
    self.address = address
    self.pciRoot = pciRoot
    self.kernelOwned = kernelOwned
    self.unusable = unusable
    self.dmaGroup = dmaGroup
    self.matchEvidence = matchEvidence
  }
}

private func validFirmwareText(_ bytes: [UInt8]) -> Bool {
  !bytes.isEmpty && bytes.withUnsafeBytes { validUTF8($0) }
}

/// The registry's 64-bit identity of a firmware device, from its most
/// specific identifier (`_HID`, or the first `compatible` string). An
/// identifier of at most eight bytes is those bytes, first byte lowest, so
/// every ACPI hardware ID is carried exactly; a longer one is the 64-bit
/// FNV-1a digest of its bytes. An absent identifier is zero.
public func firmwareIdentity(_ identifier: [UInt8]) -> UInt64 {
  if identifier.count <= 8 {
    var value: UInt64 = 0
    for (i, byte) in identifier.enumerated() { value |= UInt64(byte) << (8 * UInt64(i)) }
    return value
  }
  var digest: UInt64 = 0xcbf2_9ce4_8422_2325
  for byte in identifier { digest = (digest ^ UInt64(byte)) &* 0x100_0000_01b3 }
  return digest
}

extension AcpiNodeID {
  /// The interpreter-node key used for ACPI-scoped ancillary tables such as
  /// `_PRT` routing. This is deliberately not the hardware location: ACPI may
  /// renumber namespace nodes across hot-plug re-enumeration even when the
  /// device at one stable absolute path is unchanged.
  public var firmwareLocation: UInt64 {
    UInt64(generation) << 32 | UInt64(UInt32(bitPattern: index))
  }
}

/// The `DeviceLocation.firmware` value of an ACPI device: the 64-bit FNV-1a
/// digest of its canonical namespace path. Hardware identity follows the
/// stable path rather than the interpreter's renumberable node key. A
/// collision is not merged: `enumerateMachine` rejects it as duplicate
/// firmware-device evidence.
public func acpiFirmwareLocation(path: [UInt8]) -> UInt64 {
  var digest: UInt64 = 0xcbf2_9ce4_8422_2325
  for byte in path { digest = (digest ^ UInt64(byte)) &* 0x100_0000_01b3 }
  return digest == 0 ? 1 : digest
}

extension AcpiDevice {
  /// The stable hardware-registry location key of this ACPI device.
  public var firmwareLocation: UInt64 { acpiFirmwareLocation(path: path) }
}

extension MachineFirmwareDevice {
  /// An ACPI device. A host bridge is the kernel's; a motherboard-resource
  /// object (`PNP0C01`, `PNP0C02`) reserves ranges for firmware and decodes
  /// none of them itself, so it claims no memory.
  public init(acpi device: AcpiDevice) {
    let reservation =
      device.hardwareID == Array("PNP0C02".utf8) || device.hardwareID == Array("PNP0C01".utf8)
    var memory: [DeviceRange] = []
    var malformed = false
    if let hardwareID = device.hardwareID, !validFirmwareText(hardwareID) { malformed = true }
    if device.compatibleIDs.contains(where: { !validFirmwareText($0) }) { malformed = true }
    if let uniqueID = device.uniqueID, !validFirmwareText(uniqueID) { malformed = true }
    if !reservation, device.pciRoot == nil {
      for range in device.memory {
        let aperture = DeviceRange(base: range.base, length: range.length)
        if aperture.valid() { memory.append(aperture) } else { malformed = true }
      }
    }
    self.init(
      id: device.firmwareLocation,
      parent: device.parent == nil
        ? nil
        : device.parentPath.map { acpiFirmwareLocation(path: $0) } ?? device.parent?.firmwareLocation,
      path: device.path, identity: firmwareIdentity(device.hardwareID ?? []), memory: memory,
      interrupts: device.interrupts.map {
        MachineWiredInterrupt(
          number: $0.number, levelTriggered: $0.levelTriggered, activeLow: $0.activeLow,
          shared: $0.shared, wakeCapable: $0.wakeCapable)
      },
      powerStates: (device.powerStates & 31) | DevicePowerState.d0.bit,
      wakeCapable: device.wakeCapable, address: device.address, pciRoot: device.pciRoot,
      kernelOwned: device.pciRoot != nil, unusable: device.faulted || malformed,
      matchEvidence: .acpi(
        hardwareID: device.hardwareID, compatibleIDs: device.compatibleIDs,
        uniqueID: device.uniqueID, address: device.address))
  }

  /// Compatibility form for callers which still enumerate one device at a
  /// time. New enumeration uses the shared-map form below; this form parses
  /// the map here rather than leaving the device on its untranslated
  /// child-domain interrupt numbers.
  public init<S: ByteSource>(
    deviceTree node: FirmwarePlatformNode, source: S, controllers: FirmwareInterruptControllerSet
  ) {
    self.init(
      deviceTree: node, source: source, controllers: controllers,
      interruptMaps: FirmwareInterruptMapSet(source) ?? FirmwareInterruptMapSet())
  }

  /// A device-tree node. Its interrupts are translated through the tree's
  /// interrupt nexus nodes and decoded through the tree's controllers; a
  /// specifier that cannot be decoded makes the device unusable rather than
  /// granting it fewer interrupts than it can raise. The caller builds one
  /// interrupt-map set for a whole inventory so enumeration cost does not
  /// repeat the tree parse for every device. A node with `power-domains` can
  /// be powered off entirely.
  public init<S: ByteSource>(
    deviceTree node: FirmwarePlatformNode, source: S, controllers: FirmwareInterruptControllerSet,
    interruptMaps: FirmwareInterruptMapSet
  ) {
    self.init(
      deviceTree: node, source: source, controllers: controllers,
      interruptMaps: interruptMaps as FirmwareInterruptMapSet?)
  }

  private init<S: ByteSource>(
    deviceTree node: FirmwarePlatformNode, source: S, controllers: FirmwareInterruptControllerSet,
    interruptMaps: FirmwareInterruptMapSet?
  ) {
    var compatibleIDs: [[UInt8]] = []
    var stringStart: UInt64 = 0
    while stringStart < node.compatible.length {
      var end = stringStart
      while end < node.compatible.length, source.byteAt(node.compatible.at + end) != 0 { end += 1 }
      var identifier: [UInt8] = []
      var at = stringStart
      while at < end {
        identifier.append(source.byteAt(node.compatible.at + at))
        at += 1
      }
      compatibleIDs.append(identifier)
      stringStart = end + 1
    }
    let identifier = compatibleIDs.first ?? []
    var interrupts: [MachineWiredInterrupt] = []
    var undecoded = false
    switch decodeFirmwareInterrupts(
      source, node: node, controllers: controllers, interruptMaps: interruptMaps)
    {
    case .none: break
    case .malformed, .unsupportedBinding: undecoded = true
    case .decoded(let decoded):
      for interrupt in decoded {
        var number: UInt32
        var trigger = FirmwareInterruptTrigger.activeHighLevel
        switch interrupt {
        case .armGic(let gic):
          number = gic.intid
          trigger = gic.trigger
        case .riscvPlic(let source): number = source
        case .riscvPlicWithTrigger(let source, let how):
          number = source
          trigger = how
        case .riscvAplic(let source, let how):
          number = source
          trigger = how
        }
        interrupts.append(
          MachineWiredInterrupt(
            number: number,
            levelTriggered: trigger == .activeHighLevel || trigger == .activeLowLevel,
            activeLow: trigger == .activeLowLevel || trigger == .highToLowEdge, shared: false,
            wakeCapable: node.power.wakeupSource))
      }
    }
    var powerStates = DevicePowerState.d0.bit
    if node.power.powerDomains != nil { powerStates |= DevicePowerState.d3cold.bit }
    let malformedText =
      !validFirmwareText(node.path) || compatibleIDs.contains { !validFirmwareText($0) }
    self.init(
      id: node.node, parent: node.parent, path: node.path,
      identity: firmwareIdentity(identifier), memory: node.registers, interrupts: interrupts,
      powerStates: powerStates, wakeCapable: node.power.wakeupSource,
      kernelOwned: node.interruptController || node.isProcessor || node.iommuCells != nil,
      unusable: undecoded || malformedText,
      matchEvidence: .deviceTree(path: node.path, compatibleIDs: compatibleIDs))
  }
}

/// Where the interrupt pins of the devices on one PCI bus are wired: ACPI
/// `_PRT`, or a device tree's `interrupt-map`.
public struct MachinePciRouting: Equatable, Sendable {
  private var wired: [MachineWiredInterrupt?]
  private var described: [Bool]

  public init() {
    wired = Array(repeating: nil, count: 32 * 4)
    described = Array(repeating: false, count: 32 * 4)
  }

  public init(acpi routing: AcpiPciRouting) {
    self.init()
    for route in routing.routes {
      set(
        device: route.device, pin: route.pin,
        route.interrupt.map {
          MachineWiredInterrupt(
            number: $0.number, levelTriggered: $0.levelTriggered, activeLow: $0.activeLow,
            shared: $0.shared, wakeCapable: $0.wakeCapable)
        })
    }
  }

  /// `pin` is 0 for INTA to 3 for INTD; a nil interrupt is a pin firmware
  /// lists and left without one.
  public mutating func set(device: UInt8, pin: UInt8, _ interrupt: MachineWiredInterrupt?) {
    guard device < 32, pin < 4 else { return }
    wired[Int(device) * 4 + Int(pin)] = interrupt
    described[Int(device) * 4 + Int(pin)] = true
  }

  public func interrupt(device: UInt8, pin: UInt8) -> MachineWiredInterrupt? {
    guard device < 32, pin < 4 else { return nil }
    return wired[Int(device) * 4 + Int(pin)]
  }
}

/// What one PCI host bridge's firmware says about DMA translation in front
/// of its requesters. `unspecified` is the historical ACPI composition case:
/// another firmware table owns coverage and this value neither groups nor
/// refuses anything. `none` is affirmative device-tree evidence that the
/// host has no translation unit, so no function behind it may receive a
/// slot. `map` is the host's validated scalar `iommu-map`; covered
/// requesters arriving under one stream identifier are inseparable, and a
/// requester the map does not translate has no DMA coverage. `iort` is the
/// ACPI equivalent for Arm machines: the machine's validated I/O remapping
/// table, resolved per host segment, where the same stream-coincidence and
/// coverage rules apply and a malformed table or root complex uncovers the
/// whole host. `vtd` is x64 ACPI DMAR evidence: legacy VT-d translation
/// keeps the requester identifier itself, so coverage joins no additional
/// aliases, while uncovered or malformed coverage still fails closed. `ivrs`
/// is x64 ACPI AMD IOMMU evidence: aliases firmware names are device-table
/// identities, so requesters arriving under one index are inseparable.
public enum MachinePciIommu: Equatable, Sendable {
  case unspecified
  case none
  case map(FirmwareIommuNexus)
  case iort(FirmwareIortSet)
  case vtd(FirmwareVtdSet)
  case ivrs(FirmwareIvrsSet)
}

/// One PCI host bridge: an ECAM segment window and what firmware says of it.
public struct MachinePciHost: Equatable, Sendable {
  public var segment: UInt16
  public var firstBus: UInt8
  public var lastBus: UInt8
  /// The host bridge's firmware device, parent of the root bus's functions.
  public var firmware: UInt64?
  /// The memory windows the bridge forwards. A BAR outside all of them is
  /// not an address the function can decode and is withheld; an empty list
  /// states no windows: nothing is withheld on that account and bus
  /// addresses are processor addresses.
  public var windows: [MachinePciWindow]
  /// Requester pairs the IOMMU owner cannot tell apart.
  public var aliases: [PciRequesterAlias]
  /// Translation evidence firmware gives for the host's requesters.
  public var iommu: MachinePciIommu

  public init(
    segment: UInt16, firstBus: UInt8, lastBus: UInt8, firmware: UInt64? = nil,
    windows: [MachinePciWindow] = [], aliases: [PciRequesterAlias] = [],
    iommu: MachinePciIommu = .unspecified
  ) {
    self.segment = segment
    self.firstBus = firstBus
    self.lastBus = lastBus
    self.firmware = firmware
    self.windows = windows
    self.aliases = aliases
    self.iommu = iommu
  }
}

/// A range of PCI bus addresses a host bridge forwards, and what to add to
/// one to get the processor's address for it (ACPI `_TRA`, a device tree's
/// `ranges`).
public struct MachinePciWindow: Equatable, Sendable {
  public let bus: DeviceRange
  public let translation: UInt64
  public init(bus: DeviceRange, translation: UInt64 = 0) {
    self.bus = bus
    self.translation = translation
  }
}

extension MachinePciHost {
  /// An ACPI host bridge. Its segment and root bus are firmware's (`_SEG`,
  /// `_BBN`), its windows the memory ranges its `_CRS` produces; `lastBus`
  /// is the end of its ECAM allocation in the MCFG table. Its firmware key
  /// is the stable namespace-path hardware location, so `_PRT` routing is
  /// keyed by the same identity across hot-plug namespace renumbering.
  public init?(acpi device: AcpiDevice, lastBus: UInt8, aliases: [PciRequesterAlias] = []) {
    guard let root = device.pciRoot, root.bus <= lastBus else { return nil }
    var windows: [MachinePciWindow] = []
    for resource in device.resources ?? [] {
      if case .address(.memory, let base, let length, let translation, true) = resource {
        let range = DeviceRange(base: base, length: length)
        if range.valid() { windows.append(MachinePciWindow(bus: range, translation: translation)) }
      }
    }
    self.init(
      segment: root.segment, firstBus: root.bus, lastBus: lastBus,
      firmware: device.firmwareLocation, windows: windows, aliases: aliases)
  }
}

/// Stream identifiers name isolation only inside one translation unit. Two
/// units may use the same numeric identifier without making their requesters
/// able to reach one another.
private struct MachinePciStreamKey: Hashable, Sendable {
  let controllerNode: UInt64
  let streamId: UInt32
}

/// One exact direct device-tree stream specifier. The cells after the
/// phandle are binding-specific, so aliasing compares the whole specifier
/// rather than guessing which cell is a stream number.
private struct MachineFirmwareStreamKey: Hashable, Sendable {
  let controllerNode: UInt64
  let cells: [UInt32]
}

private func pciHostCell<S: ByteSource>(_ source: S, at: UInt64) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<UInt64(4) {
    value = value << 8 | UInt32(source.byteAt(at + index))
  }
  return value
}

private func pciHostNumber<S: ByteSource>(_ source: S, at: UInt64, cells: UInt32) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<UInt64(cells) {
    value = value << 32 | UInt64(pciHostCell(source, at: at + index * 4))
  }
  return value
}

private func pciHostCompatible<S: ByteSource>(_ source: S, strings: FdtBytes) -> Bool {
  let wanted = Array("pci-host-ecam-generic".utf8)
  var start: UInt64 = 0
  while start < strings.length {
    var end = start
    while end < strings.length, source.byteAt(strings.at + end) != 0 { end += 1 }
    if end - start == wanted.count {
      var same = true
      for index in 0..<UInt64(wanted.count) {
        if source.byteAt(strings.at + start + index) != wanted[Int(index)] { same = false }
      }
      if same { return true }
    }
    start = end + 1
  }
  return false
}

extension MachinePciHost {
  /// A validated generic ECAM host bridge of a flattened device tree. The
  /// accepted shape is the PCI binding's `device_type = "pci"`,
  /// `pci-host-ecam-generic` compatible, three child address cells, two size
  /// cells, an optional exact two-cell `bus-range` (the binding's absent
  /// form means buses zero through 255), an optional `linux,pci-domain`
  /// segment and non-empty well-formed memory rows of `ranges`. Rows for I/O
  /// space are validated but are not memory windows. A malformed tree, a
  /// host with no memory window, overlapping memory rows, a translating row
  /// whose parent address lies below its bus address, or an `iommu-map` the
  /// resolver cannot produce yields nil rather than enumerating functions
  /// whose resources or DMA coverage would be guessed. When the host carries
  /// no `iommu-map`, its evidence is `.none`: the device tree has affirmed
  /// no translation unit in front of its requesters.
  public init?<S: ByteSource>(
    deviceTree node: FirmwarePlatformNode, source: S, iommus: FirmwareIommuSet
  ) {
    guard node.isPciBus, pciHostCompatible(source, strings: node.compatible),
      node.addressCells == 3, node.sizeCells == 2,
      (1...2).contains(node.parentAddressCells)
    else { return nil }
    var firstBus: UInt32 = 0
    var lastBus: UInt32 = 255
    if let busRange = node.pciBusRange {
      guard busRange.length == 8 else { return nil }
      firstBus = pciHostCell(source, at: busRange.at)
      lastBus = pciHostCell(source, at: busRange.at + 4)
    }
    guard firstBus <= lastBus, lastBus <= 255 else { return nil }
    var segment: UInt16 = 0
    if let domain = node.pciDomain {
      guard domain <= UInt32(UInt16.max) else { return nil }
      segment = UInt16(domain)
    }
    guard let rows = node.busRanges else { return nil }
    self.init(
      deviceTreeRows: rows, source: source, node: node, segment: segment,
      firstBus: firstBus, lastBus: lastBus, iommus: iommus)
  }

  private init?<S: ByteSource>(
    deviceTreeRows rows: FdtBytes, source: S, node: FirmwarePlatformNode,
    segment: UInt16, firstBus: UInt32, lastBus: UInt32, iommus: FirmwareIommuSet
  ) {
    let parentCells = UInt64(node.parentAddressCells)
    let stride = 4 * (3 + parentCells + 2)
    guard rows.length != 0, rows.length % stride == 0, rows.length / stride <= 64
    else { return nil }
    var windows: [(base: UInt64, length: UInt64, translation: UInt64, parentBase: UInt64)] = []
    var offset: UInt64 = 0
    while offset < rows.length {
      let at = rows.at + offset
      let flags = pciHostCell(source, at: at)
      // PCI address-cell flags are n/p/t in bits 31...29 and the space code
      // in bits 25...24. Bus/device/function/register bits name no memory
      // window and reject the row rather than being ignored.
      guard flags & ~UInt32(0xe300_0000) == 0 else { return nil }
      let space = (flags >> 24) & 3
      if space == 2 || space == 3 {
        let busBase = UInt64(pciHostCell(source, at: at + 4)) << 32
          | UInt64(pciHostCell(source, at: at + 8))
        let parentAt = at + 12
        let parentBase = pciHostNumber(source, at: parentAt, cells: node.parentAddressCells)
        let lengthAt = parentAt + 4 * parentCells
        let length = pciHostNumber(source, at: lengthAt, cells: 2)
        let bus = DeviceRange(base: busBase, length: length)
        guard bus.valid(), parentBase >= busBase else { return nil }
        let translation = parentBase - busBase
        let parent = DeviceRange(base: parentBase, length: length)
        guard parent.valid() else { return nil }
        if node.parentAddressCells == 1 {
          guard DeviceRange(base: 0, length: 1 << 32).contains(parent) else { return nil }
        }
        windows.append((base: busBase, length: length, translation: translation, parentBase: parentBase))
      }
      offset += stride
    }
    guard !windows.isEmpty else { return nil }
    windows.sort { $0.base != $1.base ? $0.base < $1.base : $0.length < $1.length }
    if windows.count > 1 {
      for index in 1..<windows.count {
        let before = windows[index - 1]
        let row = windows[index]
        // Memory rows describe one bus-address space for this inventory;
        // overlapping rows make the translation of one BAR ambiguous.
        guard row.base - before.base >= before.length else { return nil }
      }
      let parents = windows.sorted {
        $0.parentBase != $1.parentBase ? $0.parentBase < $1.parentBase : $0.length < $1.length
      }
      for index in 1..<parents.count {
        let before = parents[index - 1]
        let row = parents[index]
        // Distinct bus rows which land in one parent range alias the same
        // machine memory; enumeration cannot tell which translation a
        // physical aperture came from.
        guard row.parentBase - before.parentBase >= before.length else { return nil }
      }
    }
    let iommu: MachinePciIommu
    if node.iommuMap == nil {
      iommu = .none
    } else if let nexus = iommus.nexus(forNode: node.node) {
      iommu = .map(nexus)
    } else {
      return nil
    }
    self.init(
      segment: segment, firstBus: UInt8(firstBus), lastBus: UInt8(lastBus),
      firmware: node.node,
      windows: windows.map {
        MachinePciWindow(bus: DeviceRange(base: $0.base, length: $0.length), translation: $0.translation)
      },
      iommu: iommu)
  }
}

public struct PciRequesterAlias: Equatable, Sendable {
  public let first: UInt16, second: UInt16
  public init(_ first: UInt16, _ second: UInt16) {
    self.first = first
    self.second = second
  }
}

public enum MachineWithheldReason: Equatable, Sendable {
  /// Two devices, or a device and a kernel-owned range, claim the same bytes.
  case overlap
  /// A BAR outside the host bridge's forwarded windows.
  case outsideBridgeWindow
  /// The device describes more apertures than a registry node holds; all of
  /// them are withheld and the device has no slot.
  case tooManyApertures
}

/// A resource firmware or the device described that no driver is given.
public struct MachineWithheld: Equatable {
  public let location: DeviceLocation
  public let range: DeviceRange
  public let reason: MachineWithheldReason
}

public enum MachineEnumerationError: Error, Equatable, Sendable {
  /// Two firmware devices with one identifier or one path.
  case duplicateFirmwareDevice(UInt64)
  /// The firmware parent links do not form a forest.
  case firmwareParentCycle
  /// A host's bus range is malformed, two hosts claim one bus, or the walk
  /// of its configuration space did not finish.
  case pciHost(segment: UInt16)
  /// More devices than the registry holds.
  case tooManyDevices
  /// The identity owner gave a device no stable identifier, or gave two
  /// devices the same one.
  case stableIdentity
  /// Two distinct groups came out with one group number.
  case groupCollision
}

/// The exact translation-unit identity firmware gives one covered PCI
/// requester or firmware-described device. The unit identifier is
/// table-relative for ACPI evidence and the controller's device-tree node
/// for device-tree evidence; it is scoped to its evidence kind and machine,
/// never a cross-boot identity. The stream or device-table index is what
/// the unit programs for the device's DMA. A direct device-tree `iommus`
/// value keeps every specifier exactly: its cell meaning belongs to the
/// unit's binding and is not reinterpreted here.
public enum MachineIommuTranslation: Equatable, Sendable {
  case deviceTreeStream(controllerNode: UInt64, streamId: UInt32)
  case deviceTreeSpecifiers([FirmwareIommuSpecifier])
  case iortStream(unit: UInt64, streamId: UInt32)
  case iortPlatformStreams([MachineIortPlatformStream])
  case vtdRequester(unit: UInt64, requester: UInt16)
  case ivrsDeviceIndex(unit: UInt64, deviceIndex: UInt16)
}

/// One output stream an IORT named component may generate: the
/// table-relative unit and the exact stream identifier the unit programs
/// for the platform device's DMA. Platform bindings cannot name which
/// device-local input identifier a transaction used, so enumeration
/// attaches the complete output evidence of the component's validated DMA
/// rows rather than one translated input.
public struct MachineIortPlatformStream: Equatable, Hashable, Sendable {
  public let unit: UInt64
  public let streamId: UInt32

  public init(unit: UInt64, streamId: UInt32) {
    self.unit = unit
    self.streamId = streamId
  }
}

/// The most output streams enumeration expands for one IORT named
/// component. Real platform devices carry a handful of rows; this separate
/// bound keeps one bloated table row from sizing kernel memory beyond a
/// dense machine's plausible stream population. A component whose rows
/// would expand past it publishes no translation evidence at all, because
/// partial stream coverage would grant fewer requesters than the device
/// can use.
public let maximumMachineIortPlatformStreams = 4096

/// The sorted, duplicate-free output streams of one validated IORT named
/// component, or nil when the component is malformed or would expand past
/// the expansion bound. A usable component with no DMA rows expands to an
/// empty list: affirmative firmware evidence that the device has no
/// translated DMA, exactly as a decoded empty device-tree specifier list
/// is. Coincident output streams of disjoint input rows are one stream:
/// they are the same transaction identity at the same unit.
func machineIortPlatformStreams(_ component: FirmwareIortNamedComponent)
  -> [MachineIortPlatformStream]?
{
  guard !component.malformed else { return nil }
  var total: UInt64 = 0
  for row in component.rows {
    total += row.single ? 1 : UInt64(row.idCount)
    guard total <= UInt64(maximumMachineIortPlatformStreams) else { return nil }
  }
  var streams = Set<MachineIortPlatformStream>()
  for row in component.rows {
    let count: UInt32 = row.single ? 1 : row.idCount
    for displacement in 0..<count {
      streams.insert(
        MachineIortPlatformStream(unit: row.unit, streamId: row.outputBase &+ displacement))
    }
  }
  return streams.sorted {
    if $0.unit != $1.unit { return $0.unit < $1.unit }
    return $0.streamId < $1.streamId
  }
}

public struct MachineInventory: Equatable {
  /// Parents before children: what `HardwareRegistry.stage` takes.
  public let devices: [HardwareDevice]
  /// For `devices[i]`, its `wiredInterrupts` interrupts in slot order.
  public let interrupts: [[MachineWiredInterrupt]]
  /// The ACPI or device-tree object accompanying a PCI function, by the
  /// function's location: where its firmware methods and power resources are.
  public let companions: [DeviceLocation: UInt64]
  /// Textual match evidence by hardware location. Evidence of a firmware
  /// object accompanying a PCI function is carried under that function's PCI
  /// location because the object itself is not a separate hardware node.
  public let matchEvidence: [DeviceLocation: FirmwareMatchEvidence]
  /// The translation-unit programming identity of every covered PCI
  /// function or direct-specifier firmware device, by the device's location.
  /// Aliased devices of one inseparable group normally carry the same stream
  /// or device-table index; uncovered and malformed devices have no entry.
  public let iommuTranslations: [DeviceLocation: MachineIommuTranslation]
  /// Decoded ATS/PRI/PASID evidence of PCI functions whose extended
  /// capability chain was valid, including functions with none of the three
  /// capabilities. A conventional function or one with no extended space
  /// carries exact empty facts because these PCIe extended capabilities
  /// cannot exist there. Chain and body-decode failures are instead exact
  /// entries in `pciSvaDiscoveryRejections`.
  public let pciSvaFacts: [DeviceLocation: PciSvaConfigurationFacts]
  public let pciSvaDiscoveryRejections: [DeviceLocation: PciSvaDiscoveryRejection]
  /// Decoded SR-IOV evidence of PCI functions whose extended capability chain
  /// was valid, including functions without the capability. Chain and
  /// register-decode failures are instead exact entries in
  /// `pciSriovDiscoveryRejections`. A conventional function or one with no
  /// extended space carries exact empty facts because the PCIe extended
  /// capability cannot exist there. SR-IOV composition uses
  /// this trusted sample only as discovery evidence: it rereads the mutable
  /// NumVFs-dependent geometry under serialized configuration access before
  /// enablement.
  public let pciSriovFacts: [DeviceLocation: PciSriovConfigurationFacts]
  public let pciSriovDiscoveryRejections: [DeviceLocation: PciSriovDiscoveryRejection]
  /// Decoded Resizable BAR and VF Resizable BAR evidence of PCI functions
  /// whose extended capability chain was valid, including functions without
  /// either capability.
  /// Chain and register-decode failures are instead exact entries in
  /// `pciResizableBarDiscoveryRejections`. A conventional function or one
  /// with no extended space carries exact empty facts because the PCIe
  /// extended capability cannot exist there. Resource composition uses this
  /// trusted sample as discovery evidence and rereads
  /// the mutable control dword in the same serialized transaction as a
  /// mediated resize.
  public let pciResizableBarFacts: [DeviceLocation: PciResizableBarConfigurationFacts]
  public let pciResizableBarDiscoveryRejections: [DeviceLocation: PciResizableBarDiscoveryRejection]
  /// Decoded L1 PM Substates evidence of PCI functions whose extended
  /// capability chain was valid, including functions without the capability.
  /// Chain and register-decode failures are instead exact entries in
  /// `pciL1SubstateDiscoveryRejections`. A conventional function or one
  /// with no extended space carries exact empty facts because the PCIe
  /// extended capability cannot exist there. Link-power composition uses this
  /// trusted sample as discovery evidence and fences
  /// or reprograms the mutable controls under serialized configuration
  /// access before changing either end of a link.
  public let pciL1SubstateFacts: [DeviceLocation: PciL1SubstateConfigurationFacts]
  public let pciL1SubstateDiscoveryRejections: [DeviceLocation: PciL1SubstateDiscoveryRejection]
  /// Validated Advanced Error Reporting capability location evidence of PCI
  /// functions, including exact empty evidence when AER is absent. A
  /// conventional function or one with no extended-capability space carries
  /// empty facts because the extended AER capability cannot exist there;
  /// chain and register-decode failures are instead exact entries in
  /// `pciAdvancedErrorDiscoveryRejections`. Every PCI function of the
  /// inventory generation therefore has either facts or a rejection: a
  /// missing row is composition damage, never proof of absence. Error service
  /// uses the enumeration offset and then rereads dynamic state under
  /// serialized configuration access.
  public let pciAdvancedErrorFacts: [DeviceLocation: PciAdvancedErrorConfigurationFacts]
  public let pciAdvancedErrorDiscoveryRejections: [DeviceLocation: PciAdvancedErrorDiscoveryRejection]
  /// Validated Root Complex Event Collector endpoint association evidence,
  /// by the collector's own function location. The bitmap and bus range are
  /// read-only enumeration evidence used to route collector error requesters;
  /// no entry means the collector has no association capability or is not a
  /// validated collector, while a malformed capability or chain carries an
  /// exact rejection instead.
  public let pciRootComplexEventCollectorAssociations: [DeviceLocation: PciRootComplexEventCollectorAssociation]
  public let pciRootComplexEventCollectorAssociationRejections: [DeviceLocation: PciRootComplexAssociationDiscoveryRejection]
  /// Validated PCI power-management evidence of every function whose
  /// capability list enumeration could trust, by function location. A valid
  /// function with no power capability carries an exact zero-capability entry;
  /// no entry means malformed, unreadable, duplicated or unknown-version power
  /// evidence and composition must fail power access closed rather than
  /// rescanning configuration space a device may mutate.
  public let pciPowerFacts: [DeviceLocation: PciPowerFacts]
  /// Native hot-plug slot evidence of root and downstream ports, by the
  /// port's own location. The slot owner uses this long-lived enumeration
  /// evidence to construct `PciHotPlugSlot` controllers rather than
  /// rescanning configuration space a device or hot-plug event may have
  /// changed since the inventory transaction.
  public let pciHotPlugSlotFacts: [DeviceLocation: PciHotPlugSlotFacts]
  /// The reset routes of PCI functions, by function location. Function-level
  /// capability offsets were decoded in the same enumeration transaction;
  /// the exclusive-bus bit is the inventory's topology and IOMMU-group
  /// decision, so restart composition never rescans a failed function's
  /// capability list to learn how it may be reset.
  public let pciResetRoutes: [DeviceLocation: PciResetRoutes]
  /// Validated MSI/MSI-X capability geometry of PCI functions, by function
  /// location. A valid function with neither capability carries an exact empty
  /// inventory; malformed, duplicated or unreadable interrupt-capability
  /// evidence instead carries an exact rejection. Interrupt allocation uses
  /// these enumeration facts rather than rescanning a capability list a device
  /// or reset may mutate.
  public let pciMessageSignaledInterrupts: [DeviceLocation: MessageSignaledInterruptInventory]
  public let pciMessageSignaledInterruptRejections: [DeviceLocation: MessageInterruptInventoryRejection]
  /// Every valid MMIO range enumeration knows the kernel owns: the caller's
  /// reserved ranges, kernel-owned firmware devices and the register windows
  /// of validated translation units carried by the PCI hosts. The memory-map
  /// owner uses this as reservation evidence; enumeration has already used
  /// it to withhold overlapping driver apertures.
  public let kernelRanges: [DeviceRange]
  public let withheld: [MachineWithheld]
}

/// The canonical bus path of a PCI function: `PCI`, a zero byte, the
/// segment (little-endian), the root bus, then one byte (device in the high
/// five bits, function in the low three) for each bridge from the root bus
/// down, ending with the function itself. Bus numbers below the root are
/// firmware's choice at each boot and are not part of a position.
public func pciBusPath(segment: UInt16, rootBus: UInt8, hops: [UInt8]) -> [UInt8] {
  [0x50, 0x43, 0x49, 0, UInt8(segment & 0xff), UInt8(segment >> 8), rootBus] + hops
}

private let groupPci: UInt64 = 1 << 56
private let groupFirmware: UInt64 = 2 << 56
private let groupShared: UInt64 = 3 << 56
private let groupMask: UInt64 = (1 << 56) - 1

private struct Draft {
  var location: DeviceLocation
  var parent: DeviceLocation?
  var stable: StableDeviceID
  var identity: UInt64
  var deviceClass: UInt32
  var revision: UInt8
  var group: UInt64?
  var apertures: [MmioAperture]
  var interrupts: [MachineWiredInterrupt]
  var powerStates: UInt8
  var wakeCapable: Bool
}

/// Compose the machine's inventory. `reserved` lists additional register
/// ranges the kernel keeps for itself (ECAM windows, interrupt controllers
/// and timers); translation-unit windows of the hosts' validated firmware
/// evidence are added by enumeration itself, so a caller cannot forget the
/// units it is about to program. `routing` gives, by the firmware device
/// that owns a bus (a host bridge, or the object accompanying a PCI-to-PCI
/// bridge), where that bus's interrupt pins are wired.
///
/// `stableIdentity` turns a device's canonical bus path into its stable
/// identifier (DeviceKit.md section 5.1); the derivation and the device salt
/// belong to the identity owner, the position evidence is made here. A
/// firmware device's bus path is its firmware path, byte for byte (an ACPI
/// path starts with `\`, a device-tree path with `/`). A PCI function's is
/// `pciBusPath`.
///
/// The cost is linear in the devices, plus one sort of their apertures and
/// one of the kernel-owned ranges.
public func enumerateMachine<A: PciEnumerationAccess>(
  firmware: [MachineFirmwareDevice], hosts: [MachinePciHost],
  routing: [UInt64: MachinePciRouting] = [:], reserved: [DeviceRange] = [],
  deviceTreeIommus: FirmwareIommuSet? = nil,
  limit: Int = HardwareRegistry.maximumLimit, access: inout A,
  stableIdentity: ([UInt8]) -> StableDeviceID?
) throws(MachineEnumerationError) -> MachineInventory {
  guard firmware.count <= limit else { throw .tooManyDevices }

  // Firmware devices, parents first.
  var firmwareIndex: [UInt64: Int] = [:]
  var paths: Set<[UInt8]> = []
  for (index, device) in firmware.enumerated() {
    guard firmwareIndex.updateValue(index, forKey: device.id) == nil,
      paths.insert(device.path).inserted
    else { throw .duplicateFirmwareDevice(device.id) }
  }
  var firmwareChildren = [[Int]](repeating: [], count: firmware.count)
  var firmwareRoots: [Int] = []
  for (index, device) in firmware.enumerated() {
    if let parent = device.parent, let above = firmwareIndex[parent], above != index {
      firmwareChildren[above].append(index)
    } else if device.parent == device.id {
      throw .firmwareParentCycle
    } else {
      firmwareRoots.append(index)
    }
  }
  var firmwareOrder: [Int] = []
  var stack = Array(firmwareRoots.reversed())
  while let index = stack.popLast() {
    firmwareOrder.append(index)
    for child in firmwareChildren[index].reversed() { stack.append(child) }
  }
  guard firmwareOrder.count == firmware.count else { throw .firmwareParentCycle }

  // PCI functions, one walk per host.
  var functions: [PciFunctionEvidence] = []
  var functionHost: [Int] = []
  var functionParent: [Int] = []
  var functionGroup: [Int] = []
  var functionIommuCovered: [Bool] = []
  var functionAt: [UInt64: Int] = [:]
  var iommuTranslations: [DeviceLocation: MachineIommuTranslation] = [:]
  var pciSvaFacts: [DeviceLocation: PciSvaConfigurationFacts] = [:]
  var pciSvaRejections: [DeviceLocation: PciSvaDiscoveryRejection] = [:]
  var pciSriovFacts: [DeviceLocation: PciSriovConfigurationFacts] = [:]
  var pciSriovRejections: [DeviceLocation: PciSriovDiscoveryRejection] = [:]
  var pciResizableBarFacts: [DeviceLocation: PciResizableBarConfigurationFacts] = [:]
  var pciResizableBarRejections: [DeviceLocation: PciResizableBarDiscoveryRejection] = [:]
  var pciL1SubstateFacts: [DeviceLocation: PciL1SubstateConfigurationFacts] = [:]
  var pciL1SubstateRejections: [DeviceLocation: PciL1SubstateDiscoveryRejection] = [:]
  var pciAdvancedErrorFacts: [DeviceLocation: PciAdvancedErrorConfigurationFacts] = [:]
  var pciAdvancedErrorRejections: [DeviceLocation: PciAdvancedErrorDiscoveryRejection] = [:]
  var pciRootComplexAssociations: [DeviceLocation: PciRootComplexEventCollectorAssociation] = [:]
  var pciRootComplexAssociationRejections: [DeviceLocation: PciRootComplexAssociationDiscoveryRejection] = [:]
  var pciPowerFacts: [DeviceLocation: PciPowerFacts] = [:]
  var pciHotPlugSlotFacts: [DeviceLocation: PciHotPlugSlotFacts] = [:]
  var pciResetRoutes: [DeviceLocation: PciResetRoutes] = [:]
  var pciMessageSignaledInterrupts: [DeviceLocation: MessageSignaledInterruptInventory] = [:]
  var pciMessageSignaledInterruptRejections: [DeviceLocation: MessageInterruptInventoryRejection] = [:]
  func functionKey(_ segment: UInt16, _ bus: UInt32, _ device: UInt32, _ function: UInt32)
    -> UInt64
  {
    UInt64(segment) << 16 | UInt64(bus << 8 | device << 3 | function)
  }
  var claimedBuses: Set<UInt32> = []
  for (hostIndex, host) in hosts.enumerated() {
    guard host.firstBus <= host.lastBus else { throw .pciHost(segment: host.segment) }
    for bus in UInt32(host.firstBus)...UInt32(host.lastBus) {
      guard claimedBuses.insert(UInt32(host.segment) << 8 | bus).inserted else {
        throw .pciHost(segment: host.segment)
      }
    }
    var found: [PciFunction] = []
    var scratch = PciWalkScratch()
    let room = limit - firmware.count - functions.count
    let first = UInt32(host.firstBus)
    let finished = visitEcam(
      first, UInt32(host.lastBus), scratch: &scratch,
      read32: { offset in
        access.read32(
          segment: host.segment, requester: UInt16((offset >> 12) + (first << 8)),
          offset: offset & 0xfff)
      },
      visit: { function in
        guard found.count < room else { return false }
        found.append(function)
        return true
      })
    guard finished else {
      if found.count >= room { throw .tooManyDevices }
      throw .pciHost(segment: host.segment)
    }
    let base = functions.count
    var evidence: [PciFunctionEvidence] = []
    for function in found {
      evidence.append(probePciFunction(function, segment: host.segment, access: &access))
    }
    // The exact root-to-target device/function path ACPI DMAR bridge scopes
    // name, with the target's bridge/endpoint header fact retained for the
    // firmware scope type. Bus numbers are deliberately absent after the
    // first step: the firmware path and this topology both identify the
    // bridge chain, while later bus renumbering does not change which path a
    // function is on.
    func pciTopologyPath(of index: Int) -> FirmwareVtdPciTopologyPath? {
      var outward: [UInt8] = []
      var at = index
      while evidence.indices.contains(at) {
        let function = evidence[at].function
        guard function.device < 32, function.functionNumber < 8 else { return nil }
        outward.append(UInt8(function.device << 3 | function.functionNumber))
        if function.parent < 0 {
          guard function.bus <= 255 else { return nil }
          return FirmwareVtdPciTopologyPath(
            startBus: UInt8(function.bus), deviceFunctionSteps: Array(outward.reversed()),
            targetIsBridge: evidence[index].isBridge)
        }
        // visitEcam's parent indices always refer to an earlier function. Keep
        // the malformed non-earlier shape fail-closed rather than looping on
        // configuration evidence this composition does not control.
        guard function.parent < at else { return nil }
        at = function.parent
      }
      return nil
    }
    let pciTopologyPaths = evidence.indices.map { pciTopologyPath(of: $0) }
    var aliasPairs = host.aliases.map { ($0.first, $0.second) }
    var directCoverage = [Bool](repeating: true, count: evidence.count)
    if case .none = host.iommu {
      directCoverage = [Bool](repeating: false, count: evidence.count)
    } else if case .map(let nexus) = host.iommu {
      var firstStreamRequester: [MachinePciStreamKey: Int] = [:]
      for (index, item) in evidence.enumerated() {
        switch nexus.translation(for: UInt32(item.requester)) {
        case .stream(_, let controllerNode, let streamId):
          iommuTranslations[.pci(segment: host.segment, requester: item.requester)] =
            .deviceTreeStream(controllerNode: controllerNode, streamId: streamId)
          let key = MachinePciStreamKey(controllerNode: controllerNode, streamId: streamId)
          if let first = firstStreamRequester[key] {
            aliasPairs.append((evidence[first].requester, item.requester))
          } else {
            firstStreamRequester[key] = index
          }
        case .untranslated, .malformed:
          directCoverage[index] = false
        }
      }
    } else if case .iort(let table) = host.iommu {
      var firstStreamRequester: [MachinePciStreamKey: Int] = [:]
      for (index, item) in evidence.enumerated() {
        switch table.translation(segment: host.segment, requester: UInt32(item.requester)) {
        case .stream(let unit, let streamId):
          iommuTranslations[.pci(segment: host.segment, requester: item.requester)] =
            .iortStream(unit: unit, streamId: streamId)
          let key = MachinePciStreamKey(controllerNode: unit, streamId: streamId)
          if let first = firstStreamRequester[key] {
            aliasPairs.append((evidence[first].requester, item.requester))
          } else {
            firstStreamRequester[key] = index
          }
        case .untranslated, .malformed:
          directCoverage[index] = false
        }
      }
    } else if case .vtd(let table) = host.iommu {
      for (index, item) in evidence.enumerated() {
        switch table.translation(
          segment: host.segment, requester: item.requester,
          topologyPath: pciTopologyPaths[index])
        {
        case .covered(let unit):
          iommuTranslations[.pci(segment: host.segment, requester: item.requester)] =
            .vtdRequester(unit: unit, requester: item.requester)
        case .untranslated, .malformed:
          directCoverage[index] = false
        }
      }
    } else if case .ivrs(let table) = host.iommu {
      var firstStreamRequester: [MachinePciStreamKey: Int] = [:]
      for (index, item) in evidence.enumerated() {
        switch table.translation(segment: host.segment, requester: item.requester) {
        case .translated(let unit, let deviceIndex):
          iommuTranslations[.pci(segment: host.segment, requester: item.requester)] =
            .ivrsDeviceIndex(unit: unit, deviceIndex: deviceIndex)
          let key = MachinePciStreamKey(controllerNode: unit, streamId: UInt32(deviceIndex))
          if let first = firstStreamRequester[key] {
            aliasPairs.append((evidence[first].requester, item.requester))
          } else {
            firstStreamRequester[key] = index
          }
        case .untranslated, .malformed:
          directCoverage[index] = false
        }
      }
    }
    let groups = pciIsolationGroups(evidence, aliases: aliasPairs)
    let resetExclusiveBuses = pciResetExclusiveBuses(evidence, groups: groups)
    var groupCoverage = [Bool](repeating: true, count: evidence.count)
    for index in evidence.indices where !directCoverage[index] {
      groupCoverage[groups[index]] = false
    }
    for (index, item) in evidence.enumerated() {
      functionAt[
        functionKey(
          host.segment, item.function.bus, item.function.device, item.function.functionNumber)] =
        base + index
      let location = DeviceLocation.pci(segment: item.segment, requester: item.requester)
      if let facts = item.svaFacts { pciSvaFacts[location] = facts }
      if let rejection = item.svaDiscoveryRejection { pciSvaRejections[location] = rejection }
      if let facts = item.sriovFacts { pciSriovFacts[location] = facts }
      if let rejection = item.sriovDiscoveryRejection { pciSriovRejections[location] = rejection }
      if let facts = item.resizableBarFacts { pciResizableBarFacts[location] = facts }
      if let rejection = item.resizableBarDiscoveryRejection {
        pciResizableBarRejections[location] = rejection
      }
      if let facts = item.l1SubstateFacts { pciL1SubstateFacts[location] = facts }
      if let rejection = item.l1SubstateDiscoveryRejection {
        pciL1SubstateRejections[location] = rejection
      }
      if let facts = item.advancedErrorFacts { pciAdvancedErrorFacts[location] = facts }
      if let rejection = item.advancedErrorDiscoveryRejection {
        pciAdvancedErrorRejections[location] = rejection
      }
      if let association = item.rootComplexAssociation {
        pciRootComplexAssociations[location] = association
      }
      if let rejection = item.rootComplexAssociationRejection {
        pciRootComplexAssociationRejections[location] = rejection
      }
      if let facts = item.powerFacts { pciPowerFacts[location] = facts }
      if let facts = item.hotplugSlotFacts { pciHotPlugSlotFacts[location] = facts }
      if let facts = item.messageSignaledInterrupts { pciMessageSignaledInterrupts[location] = facts }
      if let rejection = item.messageSignaledInterruptRejection {
        pciMessageSignaledInterruptRejections[location] = rejection
      }
      var resetRoutes = item.resetRoutes
      if resetExclusiveBuses[index] {
        resetRoutes = PciResetRoutes(
          express: resetRoutes?.express ?? 0, advanced: resetRoutes?.advanced ?? 0,
          exclusiveBus: true)
      }
      if let resetRoutes, resetRoutes.functionLevel || resetRoutes.exclusiveBus {
        pciResetRoutes[location] = resetRoutes
      }
      functions.append(item)
      functionHost.append(hostIndex)
      functionParent.append(item.function.parent >= 0 ? base + item.function.parent : -1)
      functionGroup.append(base + groups[index])
      functionIommuCovered.append(groupCoverage[groups[index]])
    }
  }

  // Firmware objects that accompany a PCI function. Only an object directly
  // under a host bridge, or under the object of a PCI-to-PCI bridge, has a
  // PCI address; under any other device `_ADR` is that bus's own numbering.
  var companionOf: [Int: Int] = [:]  // firmware index -> function index
  var companionFirmware: [Int: Int] = [:]  // function index -> firmware index
  var absent = [Bool](repeating: false, count: firmware.count)
  var hostOfFirmware: [UInt64: Int] = [:]
  for (index, host) in hosts.enumerated() {
    if let id = host.firmware, firmwareIndex[id] != nil { hostOfFirmware[id] = index }
  }
  for index in firmwareOrder {
    let device = firmware[index]
    guard let parent = device.parent, let above = firmwareIndex[parent] else { continue }
    if absent[above] {
      absent[index] = true
      continue
    }
    guard let address = device.address, device.pciRoot == nil else { continue }
    var bus: (segment: UInt16, number: UInt32)?
    if let host = hostOfFirmware[parent] {
      bus = (hosts[host].segment, UInt32(hosts[host].firstBus))
    } else if let bridge = companionOf[above], functions[bridge].isBridge,
      let secondary = functions[bridge].secondaryBus
    {
      bus = (functions[bridge].segment, UInt32(secondary))
    }
    guard let bus else { continue }
    let number = UInt32(truncatingIfNeeded: address >> 16)
    var function = UInt32(truncatingIfNeeded: address & 0xffff)
    if function == 0xffff { function = 0 }
    if address >> 32 == 0, number < 32, function < 8,
      let match = functionAt[functionKey(bus.segment, bus.number, number, function)],
      companionFirmware[match] == nil
    {
      companionOf[index] = match
      companionFirmware[match] = index
    } else {
      // Firmware describes a slot nothing answers in: neither the object
      // nor what it encloses is a device of this machine.
      absent[index] = true
    }
  }

  func pciLocation(_ index: Int) -> DeviceLocation {
    .pci(segment: functions[index].segment, requester: functions[index].requester)
  }
  func firmwareParentLocation(_ device: MachineFirmwareDevice) -> DeviceLocation? {
    guard let parent = device.parent, let above = firmwareIndex[parent] else { return nil }
    if let function = companionOf[above] { return pciLocation(function) }
    return .firmware(parent)
  }

  // Direct device-tree `iommus` evidence is per-device rather than per
  // host. Decode it once, publish exact specifiers and form the union of
  // devices which can issue the same (unit, specifier) transaction. Several
  // specifiers of one device are aliases of each other because that device
  // may use any of them; explicit `dmaGroup` evidence joins the same union
  // so a conservative caller-supplied alias cannot split a stream pair.
  var directSpecifiers: [Int: [FirmwareIommuSpecifier]] = [:]
  var malformedSpecifiers = Set<Int>()
  if let deviceTreeIommus {
    for (index, device) in firmware.enumerated() {
      switch deviceTreeIommus.specifiers(forNode: device.id) {
      case .absent:
        break
      case .malformed:
        malformedSpecifiers.insert(index)
      case .decoded(let specifiers):
        directSpecifiers[index] = specifiers
        iommuTranslations[.firmware(device.id)] = .deviceTreeSpecifiers(specifiers)
      }
    }
  }

  // IORT named components are the ACPI platform-device form of the same
  // per-device evidence: the component's object name is the device's
  // canonical namespace path byte for byte, and a platform binding cannot
  // name which device-local input identifier a transaction used, so the
  // complete validated output streams of the component are the device's
  // coverage. One machine carries one IORT, carried here by every host the
  // table covers; the first host's copy is the same validated evidence.
  // Objects accompanying a PCI function are not platform devices and never
  // match. A malformed component, one covering nothing and one expanding
  // past the stream bound all publish no translation evidence, so the
  // attachment composition refuses the device rather than granting fewer
  // requesters than it can use.
  var iortStreams: [Int: [MachineIortPlatformStream]] = [:]
  var malformedIortStreams = Set<Int>()
  var firstIortTable: FirmwareIortSet?
  for host in hosts {
    if case .iort(let table) = host.iommu {
      firstIortTable = table
      break
    }
  }
  if let table = firstIortTable {
    // The set's own index excludes malformed components so consumers never
    // attach partial evidence; enumeration instead needs the distinction,
    // because malformed evidence of coverage is a stricter refusal than no
    // evidence at all. Names are unique table-wide, so one exact pass
    // indexes every component, malformed or not.
    var componentByName: [[UInt8]: FirmwareIortNamedComponent] = [:]
    componentByName.reserveCapacity(table.namedComponents.count)
    for component in table.namedComponents where !component.objectName.isEmpty {
      componentByName[component.objectName] = component
    }
    for (index, device) in firmware.enumerated() {
      guard !absent[index], companionOf[index] == nil,
        let component = componentByName[device.path]
      else { continue }
      guard let streams = machineIortPlatformStreams(component) else {
        malformedIortStreams.insert(index)
        continue
      }
      iortStreams[index] = streams
      iommuTranslations[.firmware(device.id)] = .iortPlatformStreams(streams)
    }
  }

  var unionParent = Array(firmware.indices)
  func unionFind(_ index: Int) -> Int {
    if unionParent[index] == index { return index }
    var root = index
    while unionParent[root] != root { root = unionParent[root] }
    var compress = index
    while unionParent[compress] != compress {
      let next = unionParent[compress]
      unionParent[compress] = root
      compress = next
    }
    return root
  }
  func unionDevices(_ first: Int, _ second: Int) {
    let firstRoot = unionFind(first)
    let secondRoot = unionFind(second)
    if firstRoot != secondRoot { unionParent[secondRoot] = firstRoot }
  }

  var firstSharedGroupDevice: [UInt64: Int] = [:]
  for (index, device) in firmware.enumerated() {
    guard let shared = device.dmaGroup else { continue }
    if let first = firstSharedGroupDevice[shared] {
      unionDevices(first, index)
    } else {
      firstSharedGroupDevice[shared] = index
    }
  }
  var firstStreamDevice: [MachineFirmwareStreamKey: Int] = [:]
  for (index, specifiers) in directSpecifiers {
    for specifier in specifiers {
      let key = MachineFirmwareStreamKey(
        controllerNode: specifier.controllerNode, cells: specifier.cells)
      if let first = firstStreamDevice[key] {
        unionDevices(first, index)
      } else {
        firstStreamDevice[key] = index
      }
    }
  }
  // Two platform devices firmware delivers as one stream of one unit are
  // inseparable however the rest of their evidence looks, exactly as for
  // device-tree specifiers: either may generate the transaction, so the
  // translation unit cannot tell their DMA apart.
  var firstIortStreamDevice: [MachineIortPlatformStream: Int] = [:]
  for (index, streams) in iortStreams.sorted(by: { $0.key < $1.key }) {
    for stream in streams {
      if let first = firstIortStreamDevice[stream] {
        unionDevices(first, index)
      } else {
        firstIortStreamDevice[stream] = index
      }
    }
  }
  var componentSharedGroup: [Int: UInt64] = [:]
  for (index, device) in firmware.enumerated() {
    guard let shared = device.dmaGroup else { continue }
    let root = unionFind(index)
    if let existing = componentSharedGroup[root] {
      componentSharedGroup[root] = min(existing, shared)
    } else {
      componentSharedGroup[root] = shared
    }
  }
  var componentGroup: [Int: UInt64] = [:]

  var drafts: [Draft] = []
  var matchEvidence: [DeviceLocation: FirmwareMatchEvidence] = [:]
  // In device order within each reason, so the same machine reports the same list.
  var withheld: [MachineWithheld] = []
  var kernelRanges = reserved
  for host in hosts {
    switch host.iommu {
    case .iort(let table):
      for unit in table.units { kernelRanges.append(unit.registers) }
    case .vtd(let table):
      for unit in table.units { kernelRanges.append(unit.registers) }
    case .ivrs(let table):
      for unit in table.units { kernelRanges.append(unit.registers) }
    case .unspecified, .none, .map:
      break
    }
  }
  var firmwareGroups: Set<UInt64> = []
  var stables: Set<StableDeviceID> = []
  for index in firmwareOrder where !absent[index] && companionOf[index] == nil {
    let device = firmware[index]
    if let evidence = device.matchEvidence { matchEvidence[.firmware(device.id)] = evidence }
    guard let stable = stableIdentity(device.path), stable.high != 0 || stable.low != 0,
      stables.insert(stable).inserted
    else { throw .stableIdentity }
    let usable = !device.kernelOwned && !device.unusable
    if device.kernelOwned { kernelRanges.append(contentsOf: device.memory) }
    var group: UInt64?
    if usable && !malformedSpecifiers.contains(index) && !malformedIortStreams.contains(index) {
      let root = unionFind(index)
      if let existing = componentGroup[root] {
        group = existing
      } else {
        let number: UInt64
        if let shared = componentSharedGroup[root] {
          guard shared <= groupMask else { throw .groupCollision }
          number = groupShared | shared
        } else {
          number = groupFirmware | (stable.low & groupMask)
          guard firmwareGroups.insert(number).inserted else { throw .groupCollision }
        }
        componentGroup[root] = number
        group = number
      }
    }
    drafts.append(
      Draft(
        location: .firmware(device.id), parent: firmwareParentLocation(device), stable: stable,
        identity: device.identity, deviceClass: 0, revision: 0, group: group,
        apertures: usable
          ? device.memory.map { MmioAperture(range: $0, frameBuffer: false) } : [],
        interrupts: usable ? device.interrupts : [],
        powerStates: device.powerStates, wakeCapable: device.wakeCapable))
  }

  var companions: [DeviceLocation: UInt64] = [:]
  for (index, evidence) in functions.enumerated() {
    let host = hosts[functionHost[index]]
    // Position: the root bus, then the device and function at each bridge
    // on the way down. Bus numbers below the root are firmware's choice and
    // are not part of it.
    var hops: [UInt8] = []
    var cursor = index
    var rootBus = evidence.function.bus
    while cursor >= 0 {
      let step = functions[cursor].function
      hops.append(UInt8(step.device << 3 | step.functionNumber))
      rootBus = step.bus
      cursor = functionParent[cursor]
    }
    guard
      let stable = stableIdentity(
        pciBusPath(segment: host.segment, rootBus: UInt8(rootBus & 0xff), hops: hops.reversed())),
      stable.high != 0 || stable.low != 0, stables.insert(stable).inserted
    else { throw .stableIdentity }

    var apertures: [MmioAperture] = []
    let location = pciLocation(index)
    for bar in evidence.bars {
      var range = bar.range
      if !host.windows.isEmpty {
        var translated: DeviceRange?
        for window in host.windows where window.bus.contains(bar.range) {
          let (base, overflow) = bar.range.base.addingReportingOverflow(window.translation)
          let candidate = DeviceRange(base: base, length: bar.range.length)
          if !overflow, candidate.valid() { translated = candidate }
          break
        }
        guard let translated else {
          withheld.append(
            MachineWithheld(location: location, range: bar.range, reason: .outsideBridgeWindow))
          continue
        }
        range = translated
      }
      // A prefetchable aperture of a display controller is the one kind a
      // driver may map write-combining (section 19.3).
      let display = evidence.function.classRevision >> 24 == 0x03
      apertures.append(MmioAperture(range: range, frameBuffer: display && bar.prefetchable))
    }

    // The wired interrupt: the pin, rotated at each bridge that has no
    // routing of its own, looked up where firmware first describes it.
    var interrupts: [MachineWiredInterrupt] = []
    if evidence.interruptPin != 0 {
      var pin = evidence.interruptPin - 1
      var device = UInt8(evidence.function.device)
      var bridge = functionParent[index]
      while true {
        let owner = bridge >= 0 ? companionFirmware[bridge].map { firmware[$0].id } : host.firmware
        if let owner, let table = routing[owner] {
          if let interrupt = table.interrupt(device: device, pin: pin) {
            interrupts.append(interrupt)
          }
          break
        }
        guard bridge >= 0 else { break }
        pin = pciBridgePin(device: device, pin: pin)
        device = UInt8(functions[bridge].function.device)
        bridge = functionParent[bridge]
      }
    }

    var powerStates = evidence.powerStates
    var wake = evidence.wakeCapable
    if let companion = companionFirmware[index] {
      powerStates |= firmware[companion].powerStates & 31
      wake = wake || firmware[companion].wakeCapable
      companions[location] = firmware[companion].id
      if let evidence = firmware[companion].matchEvidence { matchEvidence[location] = evidence }
    }
    let leader = functions[functionGroup[index]]
    var parent: DeviceLocation?
    if functionParent[index] >= 0 {
      parent = pciLocation(functionParent[index])
    } else if let id = host.firmware, let above = firmwareIndex[id], !absent[above] {
      parent = .firmware(id)
    }
    drafts.append(
      Draft(
        location: location, parent: parent, stable: stable,
        identity: UInt64(evidence.subsystem) << 32 | UInt64(evidence.function.identity),
        deviceClass: evidence.function.classRevision >> 8,
        revision: UInt8(evidence.function.classRevision & 0xff),
        group: functionIommuCovered[index]
          ? groupPci | UInt64(leader.segment) << 16 | UInt64(leader.requester) : nil,
        apertures: apertures, interrupts: interrupts, powerStates: powerStates,
        wakeCapable: wake))
  }
  guard drafts.count <= limit else { throw .tooManyDevices }

  // Publish one canonical kernel-owned range list. Exact duplicates arise
  // legitimately when several hosts carry the same table or when legacy and
  // extended descriptions name one AMD unit; they are one reservation, not
  // independent evidence. Invalid caller evidence was never a claim and is
  // not published as one.
  kernelRanges.sort {
    $0.base != $1.base ? $0.base < $1.base : $0.length < $1.length
  }
  var uniqueKernelRanges: [DeviceRange] = []
  for range in kernelRanges where range.valid() && range != uniqueKernelRanges.last {
    uniqueKernelRanges.append(range)
  }
  kernelRanges = uniqueKernelRanges

  // An aperture more than one owner claims goes to none of them.
  var claims: [(base: UInt64, last: UInt64, draft: Int, aperture: Int)] = []
  for range in kernelRanges where range.valid() {
    claims.append((range.base, range.base + (range.length - 1), -1, 0))
  }
  for (index, draft) in drafts.enumerated() {
    if draft.apertures.count > MmioApertureList.capacity {
      for aperture in draft.apertures {
        withheld.append(
          MachineWithheld(
            location: draft.location, range: aperture.range, reason: .tooManyApertures))
      }
      drafts[index].apertures = []
      drafts[index].interrupts = []
      drafts[index].group = nil
      continue
    }
    for (slot, aperture) in draft.apertures.enumerated() {
      guard aperture.range.valid() else { continue }
      let range = aperture.range
      claims.append((range.base, range.base + (range.length - 1), index, slot))
    }
  }
  claims.sort { $0.base != $1.base ? $0.base < $1.base : $0.last < $1.last }
  var contested = [Bool](repeating: false, count: claims.count)
  var holder = 0
  if claims.count > 1 {
    for index in 1..<claims.count {
      if claims[index].base <= claims[holder].last {
        contested[index] = true
        contested[holder] = true
      }
      if claims[index].last > claims[holder].last { holder = index }
    }
  }
  var dropped: [Int: Set<Int>] = [:]
  for (index, claim) in claims.enumerated() where contested[index] && claim.draft >= 0 {
    dropped[claim.draft, default: []].insert(claim.aperture)
  }
  for index in drafts.indices {
    guard let slots = dropped[index] else { continue }
    var kept: [MmioAperture] = []
    for (slot, aperture) in drafts[index].apertures.enumerated() {
      if slots.contains(slot) {
        withheld.append(
          MachineWithheld(location: drafts[index].location, range: aperture.range, reason: .overlap)
        )
      } else {
        kept.append(aperture)
      }
    }
    drafts[index].apertures = kept
  }
  for index in drafts.indices {
    let valid = drafts[index].apertures.filter { $0.range.valid() }
    drafts[index].apertures = valid
  }

  // Parents first across both kinds of device.
  var children: [DeviceLocation: [Int]] = [:]
  var roots: [Int] = []
  for (index, draft) in drafts.enumerated() {
    if let parent = draft.parent { children[parent, default: []].append(index) } else {
      roots.append(index)
    }
  }
  var order: [Int] = []
  stack = Array(roots.reversed())
  while let index = stack.popLast() {
    order.append(index)
    for child in (children[drafts[index].location] ?? []).reversed() { stack.append(child) }
  }
  guard order.count == drafts.count else { throw .firmwareParentCycle }

  var devices: [HardwareDevice] = []
  var interrupts: [[MachineWiredInterrupt]] = []
  for index in order {
    let draft = drafts[index]
    var list = MmioApertureList()
    for aperture in draft.apertures { list.append(aperture) }
    devices.append(
      HardwareDevice(
        location: draft.location, parent: draft.parent, stable: draft.stable,
        identity: draft.identity, deviceClass: draft.deviceClass, revision: draft.revision,
        group: draft.group, mmio: list,
        wiredInterrupts: UInt16(min(draft.interrupts.count, Int(UInt16.max))),
        powerStates: draft.powerStates, wakeCapable: draft.wakeCapable))
    interrupts.append(draft.interrupts)
  }
  return MachineInventory(
    devices: devices, interrupts: interrupts, companions: companions,
    matchEvidence: matchEvidence, iommuTranslations: iommuTranslations,
    pciSvaFacts: pciSvaFacts, pciSvaDiscoveryRejections: pciSvaRejections,
    pciSriovFacts: pciSriovFacts, pciSriovDiscoveryRejections: pciSriovRejections,
    pciResizableBarFacts: pciResizableBarFacts,
    pciResizableBarDiscoveryRejections: pciResizableBarRejections,
    pciL1SubstateFacts: pciL1SubstateFacts,
    pciL1SubstateDiscoveryRejections: pciL1SubstateRejections,
    pciAdvancedErrorFacts: pciAdvancedErrorFacts,
    pciAdvancedErrorDiscoveryRejections: pciAdvancedErrorRejections,
    pciRootComplexEventCollectorAssociations: pciRootComplexAssociations,
    pciRootComplexEventCollectorAssociationRejections: pciRootComplexAssociationRejections,
    pciPowerFacts: pciPowerFacts,
    pciHotPlugSlotFacts: pciHotPlugSlotFacts,
    pciResetRoutes: pciResetRoutes,
    pciMessageSignaledInterrupts: pciMessageSignaledInterrupts,
    pciMessageSignaledInterruptRejections: pciMessageSignaledInterruptRejections,
    kernelRanges: kernelRanges, withheld: withheld)
}
