/// What enumeration learns about one PCI function from its configuration
/// space (Tarwin.md section 19.1): its memory apertures, interrupt pin, power
/// capabilities, and the isolation evidence IOMMU groups are formed from.

import TarwinDevice

/// Configuration access during enumeration, before any slot exists. A read
/// of an absent function, or one the platform reports as faulted, returns all
/// ones. The caller holds the hot-plug and configuration lock across the
/// whole enumeration.
public protocol PciEnumerationAccess {
  mutating func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32
  mutating func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32)
}

/// The PCI Express device/port type of a function; `conventional` when it
/// has no PCI Express capability.
public enum PciPortType: Equatable, Sendable {
  case conventional
  case endpoint
  case legacyEndpoint
  case rootComplexEndpoint
  case rootComplexEventCollector
  case rootPort
  case upstreamPort
  case downstreamPort
  case pcieToPciBridge
  case pciToPcieBridge
  case other
}

/// One assigned memory BAR.
public struct PciMemoryBar: Equatable, Sendable {
  public let index: UInt8
  public let range: DeviceRange
  public let prefetchable: Bool
  public init(index: UInt8, range: DeviceRange, prefetchable: Bool) {
    self.index = index
    self.range = range
    self.prefetchable = prefetchable
  }
}

/// The Access Control Services bits isolation depends on (PCI Express Base
/// 6.0 §7.7.11): source validation, translation blocking, P2P request and
/// completion redirect, and upstream forwarding.
public enum PciAcs {
  public static let sourceValidation: UInt16 = 1 << 0
  public static let translationBlocking: UInt16 = 1 << 1
  public static let requestRedirect: UInt16 = 1 << 2
  public static let completionRedirect: UInt16 = 1 << 3
  public static let upstreamForwarding: UInt16 = 1 << 4
  /// Every control the kernel turns on where the function implements it.
  public static let enabled: UInt16 = 0x1f
  /// What a root or switch downstream port needs so that functions below it
  /// cannot reach each other, or it, without passing the IOMMU.
  public static let port: UInt16 =
    sourceValidation | requestRedirect | completionRedirect | upstreamForwarding
  /// What one function of a multi-function device needs to be separate from
  /// its siblings.
  public static let function: UInt16 = requestRedirect | completionRedirect | upstreamForwarding
}

public struct PciFunctionEvidence: Equatable {
  public let function: PciFunction
  public let segment: UInt16
  public let subsystem: UInt32
  /// Header type 1: a PCI-to-PCI bridge.
  public let isBridge: Bool
  /// The bus below a bridge, as its configuration says.
  public let secondaryBus: UInt8?
  public let portType: PciPortType
  /// Assigned memory BARs, in BAR order. A BAR firmware left unassigned, an
  /// I/O BAR and a malformed BAR are not apertures.
  public let bars: [PciMemoryBar]
  /// 0 when the function has no interrupt pin, else 1 for INTA to 4 for INTD.
  public let interruptPin: UInt8
  /// `DevicePowerState` bits the function itself supports.
  public let powerStates: UInt8
  /// The validated PCI Power Management capability evidence, including its
  /// offset and PME states. Nil means the capability list or version was
  /// malformed; `powerStates` then fails closed to D0 rather than guessing.
  public let powerFacts: PciPowerFacts?
  /// Function-level reset evidence decoded during enumeration. The
  /// exclusive-bus bit is topology composition and is always clear in this
  /// per-function probe; `MachineInventory.pciResetRoutes` publishes the
  /// complete routes.
  public let resetRoutes: PciResetRoutes?
  /// The function can signal PME from some state.
  public let wakeCapable: Bool
  /// The ACS capability register, nil when the function has none.
  public let acsCapability: UInt16?
  /// The ACS control register read back after enumeration enabled it.
  public let acsControl: UInt16
  /// Where the function's ACS, ATS, PRI, PASID, SR-IOV, Resizable BAR,
  /// VF Resizable BAR and L1 PM Substates capabilities are: the registers a
  /// driver's configuration write may never reach (section 19.2). Nil when the extended capability list is
  /// malformed, so that no filter can be built and the function gets no
  /// configuration access.
  public let securityCapabilities: PciConfigSecurityCapabilityList?
  /// The decoded ATS/PRI/PASID evidence, including the control/status state
  /// enumeration found. Non-nil even when all three capabilities are absent
  /// whenever absence is exact, including a conventional function or one
  /// with no extended space; nil means decoding failed. `svaDiscoveryRejection`
  /// is the exact chain or body decode failure.
  public let svaFacts: PciSvaConfigurationFacts?
  public let svaDiscoveryRejection: PciSvaDiscoveryRejection?
  /// The decoded SR-IOV evidence, including the control, geometry, page-size
  /// and raw VF-BAR state enumeration found. Non-nil even when SR-IOV is
  /// absent whenever absence is exact, including a conventional function or
  /// one with no extended space; nil means decoding failed.
  /// `sriovDiscoveryRejection` is the exact chain or body failure.
  public let sriovFacts: PciSriovConfigurationFacts?
  public let sriovDiscoveryRejection: PciSriovDiscoveryRejection?
  /// The decoded Resizable BAR and VF Resizable BAR evidence, including
  /// supported sizes and the enumeration sample of current size encodings.
  /// Non-nil even when both capabilities are absent whenever the extended
  /// chain was valid, including a conventional function or one with no
  /// extended space; nil means decoding failed.
  /// `resizableBarDiscoveryRejection` is the exact chain or body failure.
  /// Resource composition rereads the mutable control dword before any
  /// mediated resize.
  public let resizableBarFacts: PciResizableBarConfigurationFacts?
  public let resizableBarDiscoveryRejection: PciResizableBarDiscoveryRejection?
  /// The decoded L1 PM Substates evidence, including the exact enable and
  /// timing control state enumeration found. Non-nil even when the
  /// capability is absent whenever the extended chain was valid; nil means
  /// there was no decode or decoding failed. `l1SubstateDiscoveryRejection`
  /// is the exact chain or body failure. Link-power composition rereads or
  /// fences mutable controls before using this trusted discovery sample.
  public let l1SubstateFacts: PciL1SubstateConfigurationFacts?
  public let l1SubstateDiscoveryRejection: PciL1SubstateDiscoveryRejection?
  /// Validated Advanced Error Reporting capability location evidence from
  /// the same extended-chain scan. Non-nil even when AER is absent whenever
  /// absence is exact: a conventional PCI function has no PCI Express
  /// capability through which AER can exist, and an absent extended-capability
  /// space cannot contain the extended AER capability. Nil means the chain
  /// could not be decoded; `advancedErrorDiscoveryRejection` is exact in that
  /// case. Dynamic error state is not retained here: error service rereads it
  /// under the PCI family's serialized configuration access.
  public let advancedErrorFacts: PciAdvancedErrorConfigurationFacts?
  public let advancedErrorDiscoveryRejection: PciAdvancedErrorDiscoveryRejection?
  /// Root Complex Event Collector endpoint association evidence decoded in
  /// the same trusted extended-chain transaction. Nil means the function is
  /// not a collector, the collector has no association capability or the
  /// evidence could not be trusted; the rejection is exact in the last case.
  public let rootComplexAssociation: PciRootComplexEventCollectorAssociation?
  public let rootComplexAssociationRejection: PciRootComplexAssociationDiscoveryRejection?
  /// The root or downstream port's native hot-plug slot evidence, decoded
  /// during the same capability-list scan. Nil for endpoints, ports without
  /// a hot-plug capable implemented slot and conventional functions.
  public let hotplugSlotFacts: PciHotPlugSlotFacts?
  /// Validated MSI/MSI-X capability geometry decoded during enumeration.
  /// A valid function with neither capability carries an exact empty
  /// inventory; nil means decoding failed and
  /// `messageSignaledInterruptRejection` says why.
  public let messageSignaledInterrupts: MessageSignaledInterruptInventory?
  public let messageSignaledInterruptRejection: MessageInterruptInventoryRejection?

  public init(
    function: PciFunction, segment: UInt16, subsystem: UInt32 = 0, isBridge: Bool = false,
    secondaryBus: UInt8? = nil, portType: PciPortType, bars: [PciMemoryBar] = [],
    interruptPin: UInt8 = 0, powerStates: UInt8 = DevicePowerState.d0.bit,
    powerFacts: PciPowerFacts? = nil, resetRoutes: PciResetRoutes? = nil,
    wakeCapable: Bool = false, acsCapability: UInt16? = nil,
    acsControl: UInt16 = 0,
    securityCapabilities: PciConfigSecurityCapabilityList? = PciConfigSecurityCapabilityList(),
    svaFacts: PciSvaConfigurationFacts? = nil,
    svaDiscoveryRejection: PciSvaDiscoveryRejection? = nil,
    sriovFacts: PciSriovConfigurationFacts? = nil,
    sriovDiscoveryRejection: PciSriovDiscoveryRejection? = nil,
    resizableBarFacts: PciResizableBarConfigurationFacts? = nil,
    resizableBarDiscoveryRejection: PciResizableBarDiscoveryRejection? = nil,
    l1SubstateFacts: PciL1SubstateConfigurationFacts? = nil,
    l1SubstateDiscoveryRejection: PciL1SubstateDiscoveryRejection? = nil,
    advancedErrorFacts: PciAdvancedErrorConfigurationFacts? = nil,
    advancedErrorDiscoveryRejection: PciAdvancedErrorDiscoveryRejection? = nil,
    rootComplexAssociation: PciRootComplexEventCollectorAssociation? = nil,
    rootComplexAssociationRejection: PciRootComplexAssociationDiscoveryRejection? = nil,
    hotplugSlotFacts: PciHotPlugSlotFacts? = nil,
    messageSignaledInterrupts: MessageSignaledInterruptInventory? = nil,
    messageSignaledInterruptRejection: MessageInterruptInventoryRejection? = nil
  ) {
    self.function = function
    self.segment = segment
    self.subsystem = subsystem
    self.isBridge = isBridge
    self.secondaryBus = secondaryBus
    self.portType = portType
    self.bars = bars
    self.interruptPin = interruptPin
    self.powerStates = powerStates
    self.powerFacts = powerFacts
    self.resetRoutes = resetRoutes
    self.wakeCapable = wakeCapable
    self.acsCapability = acsCapability
    self.acsControl = acsControl
    self.securityCapabilities = securityCapabilities
    self.svaFacts = svaFacts
    self.svaDiscoveryRejection = svaDiscoveryRejection
    self.sriovFacts = sriovFacts
    self.sriovDiscoveryRejection = sriovDiscoveryRejection
    self.resizableBarFacts = resizableBarFacts
    self.resizableBarDiscoveryRejection = resizableBarDiscoveryRejection
    self.l1SubstateFacts = l1SubstateFacts
    self.l1SubstateDiscoveryRejection = l1SubstateDiscoveryRejection
    self.advancedErrorFacts = advancedErrorFacts
    self.advancedErrorDiscoveryRejection = advancedErrorDiscoveryRejection
    self.rootComplexAssociation = rootComplexAssociation
    self.rootComplexAssociationRejection = rootComplexAssociationRejection
    self.hotplugSlotFacts = hotplugSlotFacts
    self.messageSignaledInterrupts = messageSignaledInterrupts
    self.messageSignaledInterruptRejection = messageSignaledInterruptRejection
  }

  public var requester: UInt16 {
    UInt16(function.bus << 8 | function.device << 3 | function.functionNumber)
  }

  /// The controls in `required` that this function implements are all on.
  /// A control the capability does not list is one the function has no need
  /// of (it cannot forward the traffic the control would redirect), so only
  /// implemented controls are demanded; a function without the capability
  /// gives no assurance at all.
  public func acsEnforces(_ required: UInt16) -> Bool {
    guard let capability = acsCapability else { return false }
    let needed = required & capability
    return acsControl & needed == needed
  }
}

/// Read one function's evidence. BARs are sized with memory and I/O decode
/// off and the command register restored afterwards; ACS is switched on
/// (every isolation control the function implements, nothing else) and read
/// back, so the evidence is what the hardware accepted, not what was asked.
public func probePciFunction<A: PciEnumerationAccess>(
  _ function: PciFunction, segment: UInt16, access: inout A
) -> PciFunctionEvidence {
  let requester = UInt16(function.bus << 8 | function.device << 3 | function.functionNumber)
  func read(_ access: inout A, _ offset: UInt32) -> UInt32 {
    access.read32(segment: segment, requester: requester, offset: offset)
  }
  func write(_ access: inout A, _ offset: UInt32, _ value: UInt32) {
    access.write32(segment: segment, requester: requester, offset: offset, value: value)
  }

  let header = (read(&access, 0x0c) >> 16) & 0x7f
  let commandStatus = read(&access, 0x04)
  let command = commandStatus & 0xffff
  let status = commandStatus >> 16
  let barCount: UInt32 = header == 0 ? 6 : header == 1 ? 2 : 0
  let subsystem = header == 0 ? read(&access, 0x2c) : 0
  var secondary: UInt8?
  if header == 1 { secondary = UInt8((read(&access, 0x18) >> 8) & 0xff) }
  var pin: UInt8 = 0
  if header <= 1 {
    let value = (read(&access, 0x3c) >> 8) & 0xff
    if (1...4).contains(value) { pin = UInt8(value) }
  }

  var bars: [PciMemoryBar] = []
  if barCount > 0 {
    // The status half is write-one-to-clear: writing zeros there leaves it.
    write(&access, 0x04, command & ~UInt32(3))
    var index: UInt32 = 0
    while index < barCount {
      let at = 0x10 + index * 4
      let original = read(&access, at)
      let kind = (original >> 1) & 3
      if original & 1 != 0 || kind == 1 || kind == 3 {
        index += 1
        continue
      }
      let wide = kind == 2
      if wide && index + 1 >= barCount { break }
      write(&access, at, 0xffff_ffff)
      let sizeLow = read(&access, at)
      write(&access, at, original)
      var implemented = sizeLow & ~UInt32(0xf) != 0
      var mask = UInt64(sizeLow & ~UInt32(0xf)) | 0xffff_ffff_0000_0000
      var base = UInt64(original & ~UInt32(0xf))
      if wide {
        let originalHigh = read(&access, at + 4)
        write(&access, at + 4, 0xffff_ffff)
        let sizeHigh = read(&access, at + 4)
        write(&access, at + 4, originalHigh)
        mask = UInt64(sizeHigh) << 32 | UInt64(sizeLow & ~UInt32(0xf))
        implemented = mask != 0
        base |= UInt64(originalHigh) << 32
      }
      let size = ~mask &+ 1
      let range = DeviceRange(base: base, length: size)
      if implemented, size >= 16, size & (size - 1) == 0,
        base != 0, base & (size - 1) == 0, range.valid()
      {
        bars.append(
          PciMemoryBar(index: UInt8(index), range: range, prefetchable: original & 8 != 0))
      }
      index += wide ? 2 : 1
    }
    write(&access, 0x04, command)
  }

  // Power evidence is validated by the kernel module's one parser. This
  // scan still reads the same bounded capability chain for the PCI Express
  // port type, but never interprets power bytes itself: a malformed chain or
  // unknown PM version leaves `powerFacts` nil and the exposed states at D0.
  let powerFacts = PciPowerFacts.discover { offset in
    let word = read(&access, offset)
    return word == 0xffff_ffff ? nil : word
  }
  let powerStates = powerFacts?.busSupported ?? DevicePowerState.d0.bit
  let wake = powerFacts.map { $0.pmeSupport != 0 } ?? false
  let resetRoutes = PciResetRoutes.discover(exclusiveBus: false) { offset in
    let word = read(&access, offset)
    return word == 0xffff_ffff ? nil : word
  }
  var portType = PciPortType.conventional
  var hotplugSlotFacts: PciHotPlugSlotFacts?
  if status & 0x10 != 0, status != 0xffff {
    var pointer = read(&access, 0x34) & 0xfc
    var steps = 0
    while pointer >= 0x40, steps < 48 {
      let word = read(&access, pointer)
      if word == 0xffff_ffff { break }
      if word & 0xff == 0x10 {
        let capabilities = word >> 16
        switch (capabilities >> 4) & 0xf {
        case 0: portType = .endpoint
        case 1: portType = .legacyEndpoint
        case 4: portType = .rootPort
        case 5: portType = .upstreamPort
        case 6: portType = .downstreamPort
        case 7: portType = .pcieToPciBridge
        case 8: portType = .pciToPcieBridge
        case 9: portType = .rootComplexEndpoint
        case 10: portType = .rootComplexEventCollector
        default: portType = .other
        }
        if capabilities & 0x100 != 0, pointer <= 0xe4 {
          let link = read(&access, pointer + 0x0c)
          let slot = read(&access, pointer + 0x14)
          // All ones is the faulted/absent configuration answer of the
          // enumeration contract, never slot evidence.
          if link != 0xffff_ffff, slot != 0xffff_ffff {
            hotplugSlotFacts = PciHotPlugSlotFacts(
              express: UInt8(pointer), expressCapabilities: capabilities,
              linkCapabilities: link, slotCapabilities: slot)
          }
        }
      }
      pointer = (word >> 8) & 0xfc
      steps += 1
    }
  }

  var acsCapability: UInt16?
  var acsControl: UInt16 = 0
  var security: PciConfigSecurityCapabilityList? = PciConfigSecurityCapabilityList()
  var svaFacts: PciSvaConfigurationFacts?
  var svaRejection: PciSvaDiscoveryRejection?
  var sriovFacts: PciSriovConfigurationFacts?
  var sriovRejection: PciSriovDiscoveryRejection?
  var resizableBarFacts: PciResizableBarConfigurationFacts?
  var resizableBarRejection: PciResizableBarDiscoveryRejection?
  var l1SubstateFacts: PciL1SubstateConfigurationFacts?
  var l1SubstateRejection: PciL1SubstateDiscoveryRejection?
  var advancedErrorFacts: PciAdvancedErrorConfigurationFacts?
  var advancedErrorRejection: PciAdvancedErrorDiscoveryRejection?
  var rootComplexAssociation: PciRootComplexEventCollectorAssociation?
  var rootComplexAssociationRejection: PciRootComplexAssociationDiscoveryRejection?
  if portType == .conventional {
    // A conventional PCI function has no PCI Express capability and therefore
    // cannot implement the PCI Express extended capabilities decoded by this
    // pass. That absence is exact empty scan evidence, not missing scan rows.
    svaFacts = PciSvaConfigurationFacts(ats: nil, pri: nil, pasid: nil)
    sriovFacts = PciSriovConfigurationFacts(capability: nil)
    resizableBarFacts = PciResizableBarConfigurationFacts(capability: nil)
    l1SubstateFacts = PciL1SubstateConfigurationFacts(capability: nil)
    advancedErrorFacts = PciAdvancedErrorConfigurationFacts(capability: nil)
  } else {
    let head = read(&access, 0x100)
    // All ones: the function implements no extended space, which is exact
    // empty evidence for every extended capability decoded by this pass.
    if head == 0xffff_ffff {
      svaFacts = PciSvaConfigurationFacts(ats: nil, pri: nil, pasid: nil)
      sriovFacts = PciSriovConfigurationFacts(capability: nil)
      resizableBarFacts = PciResizableBarConfigurationFacts(capability: nil)
      l1SubstateFacts = PciL1SubstateConfigurationFacts(capability: nil)
      advancedErrorFacts = PciAdvancedErrorConfigurationFacts(capability: nil)
    } else {
      // The scan bounds the chain, refuses a cycle and admits a capability
      // only where its fixed protected register block lies inside the 4 KiB
      // space.
      switch PciConfigWriteFilter.scanSecurityCapabilities(
        read: { offset, _ in
          read(&access, offset)
        },
        rootErrorRegisters: portType == .rootPort
          || portType == .rootComplexEventCollector)
      {
      case .success(let found):
        security = found
        switch PciSvaConfigurationFacts.decode(capabilities: found, read: { offset in
          read(&access, offset)
        }) {
        case .success(let facts): svaFacts = facts
        case .failure(let rejection): svaRejection = rejection
        }
        switch PciSriovConfigurationFacts.decode(capabilities: found, read: { offset in
          read(&access, offset)
        }) {
        case .success(let facts): sriovFacts = facts
        case .failure(let rejection): sriovRejection = rejection
        }
        switch PciResizableBarConfigurationFacts.decode(capabilities: found, read: { offset in
          read(&access, offset)
        }) {
        case .success(let facts): resizableBarFacts = facts
        case .failure(let rejection): resizableBarRejection = rejection
        }
        switch PciL1SubstateConfigurationFacts.decode(capabilities: found, read: { offset in
          read(&access, offset)
        }) {
        case .success(let facts): l1SubstateFacts = facts
        case .failure(let rejection): l1SubstateRejection = rejection
        }
        switch PciAdvancedErrorConfigurationFacts.decode(capabilities: found, read: { offset in
          read(&access, offset)
        }) {
        case .success(let facts): advancedErrorFacts = facts
        case .failure(let rejection): advancedErrorRejection = rejection
        }
        if portType == .rootComplexEventCollector {
          switch PciRootComplexEventCollectorAssociation.decode(read: { offset in
            read(&access, offset)
          }) {
          case .success(let association): rootComplexAssociation = association
          case .failure(let rejection): rootComplexAssociationRejection = rejection
          }
        }
        for index in 0..<found.count where found[index].kind == .acs {
          let offset = found[index].offset
          let capability = UInt16(read(&access, offset + 4) & 0xffff)
          let wanted = capability & PciAcs.enabled
          write(&access, offset + 4, UInt32(capability) | UInt32(wanted) << 16)
          acsCapability = capability
          acsControl = UInt16(read(&access, offset + 4) >> 16)
          break
        }
      case .failure(let chainRejection):
        // A chain the kernel cannot parse proves nothing: no ACS assurance,
        // and no configuration write filter can be built for the function.
        security = nil
        switch chainRejection {
        case .malformedConfigurationRead:
          svaRejection = .malformedConfigurationRead
          sriovRejection = .malformedConfigurationRead
          resizableBarRejection = .malformedConfigurationRead
          l1SubstateRejection = .malformedConfigurationRead
          advancedErrorRejection = .malformedConfigurationRead
          if portType == .rootComplexEventCollector {
            rootComplexAssociationRejection = .malformedConfigurationRead
          }
        case .malformedExtendedCapabilityList:
          svaRejection = .malformedExtendedCapabilityList
          sriovRejection = .malformedExtendedCapabilityList
          resizableBarRejection = .malformedExtendedCapabilityList
          l1SubstateRejection = .malformedExtendedCapabilityList
          advancedErrorRejection = .malformedExtendedCapabilityList
          if portType == .rootComplexEventCollector {
            rootComplexAssociationRejection = .malformedExtendedCapabilityList
          }
        case .capabilityListCycle:
          svaRejection = .capabilityListCycle
          sriovRejection = .capabilityListCycle
          resizableBarRejection = .capabilityListCycle
          l1SubstateRejection = .capabilityListCycle
          advancedErrorRejection = .capabilityListCycle
          if portType == .rootComplexEventCollector {
            rootComplexAssociationRejection = .capabilityListCycle
          }
        case .duplicateCapabilities:
          svaRejection = .duplicateCapabilities
          sriovRejection = .duplicateCapabilities
          resizableBarRejection = .duplicateCapabilities
          l1SubstateRejection = .duplicateCapabilities
          advancedErrorRejection = .duplicateCapabilities
          if portType == .rootComplexEventCollector {
            // Association evidence is not a protected security capability,
            // but the chain carrying it is just as unusable.
            rootComplexAssociationRejection = .malformedExtendedCapabilityList
          }
        }
      }
    }
  }

  // Message-signaled interrupt geometry is enumeration evidence too: later
  // vector allocation must never rescan a mutable capability list. The
  // kernel parser wants naturally aligned byte/word/dword reads; the
  // enumeration accessor supplies aligned dwords, so narrow fields are
  // extracted from their containing dword under the same transaction.
  func configRead(_ offset: UInt32, _ width: UInt32) -> UInt32? {
    let aligned = offset & ~UInt32(3)
    let word = read(&access, aligned)
    guard word != 0xffff_ffff else { return nil }
    let shift = (offset & 3) * 8
    switch width {
    case 1: return (word >> shift) & 0xff
    case 2: return (word >> shift) & 0xffff
    case 4: return word
    default: return nil
    }
  }
  var barExtents = PciBarExtents()
  var validBarExtents = true
  for bar in bars {
    guard let extent = PciBarExtent(index: bar.index, bytes: bar.range.length),
      barExtents.insert(extent)
    else {
      validBarExtents = false
      break
    }
  }
  var messageSignaledInterrupts: MessageSignaledInterruptInventory?
  var messageSignaledInterruptRejection: MessageInterruptInventoryRejection?
  if !validBarExtents {
    messageSignaledInterruptRejection = .invalidBarInventory
  } else {
    switch MessageSignaledInterruptInventory.inspect(read: configRead, bars: barExtents) {
    case .success(let inventory): messageSignaledInterrupts = inventory
    case .failure(let rejection): messageSignaledInterruptRejection = rejection
    }
  }

  return PciFunctionEvidence(
    function: function, segment: segment, subsystem: subsystem, isBridge: header == 1,
    secondaryBus: secondary, portType: portType, bars: bars, interruptPin: pin,
    powerStates: powerStates, powerFacts: powerFacts, resetRoutes: resetRoutes, wakeCapable: wake,
    acsCapability: acsCapability, acsControl: acsControl, securityCapabilities: security,
    svaFacts: svaFacts, svaDiscoveryRejection: svaRejection,
    sriovFacts: sriovFacts, sriovDiscoveryRejection: sriovRejection,
    resizableBarFacts: resizableBarFacts,
    resizableBarDiscoveryRejection: resizableBarRejection,
    l1SubstateFacts: l1SubstateFacts,
    l1SubstateDiscoveryRejection: l1SubstateRejection,
    advancedErrorFacts: advancedErrorFacts,
    advancedErrorDiscoveryRejection: advancedErrorRejection,
    rootComplexAssociation: rootComplexAssociation,
    rootComplexAssociationRejection: rootComplexAssociationRejection,
    hotplugSlotFacts: hotplugSlotFacts,
    messageSignaledInterrupts: messageSignaledInterrupts,
    messageSignaledInterruptRejection: messageSignaledInterruptRejection)
}

/// The IOMMU groups of one host bridge's functions (section 19.2: a slot is
/// one device, or one group when the hardware cannot isolate its members).
/// The answer is, for each function, the index of the first function of its
/// group; `functions` is one `visitEcam` walk, so a parent index is smaller
/// than its children's.
///
/// Two functions share a group when the hardware gives no assurance that a
/// transaction from one cannot reach the other without passing the IOMMU:
///
/// 1. A function joins the bridge above it unless every bridge from there
///    to the root isolates: a root or downstream port enforcing
///    `PciAcs.port`, or an upstream port (which only forwards) that is
///    single-function or enforces `PciAcs.function`. A conventional bridge
///    and a PCI Express to PCI bridge never isolate, and behind the latter
///    transactions carry the bridge's requester.
/// 2. Functions of one multi-function device share a group except those
///    that enforce the controls of their kind.
/// 3. Functions the IOMMU owner says arrive under one requester (`aliases`,
///    pairs of requesters) share a group.
public func pciIsolationGroups(
  _ functions: [PciFunctionEvidence], aliases: [(UInt16, UInt16)] = []
) -> [Int] {
  var parent = Array(0..<functions.count)
  func find(_ start: Int) -> Int {
    var root = start
    while parent[root] != root { root = parent[root] }
    var node = start
    while parent[node] != root {
      let next = parent[node]
      parent[node] = root
      node = next
    }
    return root
  }
  func union(_ a: Int, _ b: Int) {
    let x = find(a), y = find(b)
    if x != y { parent[max(x, y)] = min(x, y) }
  }

  var slotSize: [UInt32: Int] = [:]
  var slotFirstOpen: [UInt32: Int] = [:]
  var byRequester: [UInt16: Int] = [:]
  for (index, evidence) in functions.enumerated() {
    slotSize[UInt32(evidence.requester) >> 3, default: 0] += 1
    byRequester[evidence.requester] = index
  }
  func separate(_ evidence: PciFunctionEvidence) -> Bool {
    switch evidence.portType {
    case .rootPort, .downstreamPort: return evidence.acsEnforces(PciAcs.port)
    case .conventional, .pcieToPciBridge, .pciToPcieBridge: return false
    default: return evidence.acsEnforces(PciAcs.function)
    }
  }
  func multifunction(_ evidence: PciFunctionEvidence) -> Bool {
    (slotSize[UInt32(evidence.requester) >> 3] ?? 1) > 1
  }
  func isolates(_ bridge: PciFunctionEvidence) -> Bool {
    switch bridge.portType {
    case .rootPort, .downstreamPort: return bridge.acsEnforces(PciAcs.port)
    case .upstreamPort: return !multifunction(bridge) || bridge.acsEnforces(PciAcs.function)
    default: return false
    }
  }

  var pathIsolates = [Bool](repeating: false, count: functions.count)
  for (index, evidence) in functions.enumerated() {
    let above = evidence.function.parent
    if above >= 0, above < index {
      if !pathIsolates[above] { union(index, above) }
      pathIsolates[index] = isolates(evidence) && pathIsolates[above]
    } else {
      pathIsolates[index] = isolates(evidence)
    }
    if multifunction(evidence), !separate(evidence) {
      let slot = UInt32(evidence.requester) >> 3
      if let first = slotFirstOpen[slot] { union(index, first) } else { slotFirstOpen[slot] = index }
    }
  }
  for (a, b) in aliases {
    if let x = byRequester[a], let y = byRequester[b] { union(x, y) }
  }
  return (0..<functions.count).map { find($0) }
}

/// Whether a secondary-bus reset of the bridge directly above each function
/// disturbs only functions of that function's own IOMMU group. `groups` is
/// the answer of `pciIsolationGroups` for the same walk. The computation is
/// one bottom-up pass over the parent tree: a bridge remembers whether every
/// function below it has one group, and the function admits the bus route
/// only when that uniform group is its own.
func pciResetExclusiveBuses(
  _ functions: [PciFunctionEvidence], groups: [Int]
) -> [Bool] {
  guard functions.count == groups.count, !functions.isEmpty else { return [] }
  var children = [[Int]](repeating: [], count: functions.count)
  for (index, evidence) in functions.enumerated() {
    let parent = evidence.function.parent
    if parent >= 0, parent < index { children[parent].append(index) }
  }

  var descendantGroup = [Int?](repeating: nil, count: functions.count)
  var descendantMixed = [Bool](repeating: false, count: functions.count)
  func include(_ candidate: Int, into group: inout Int?, mixed: inout Bool) {
    if let existing = group {
      if existing != candidate { mixed = true }
    } else {
      group = candidate
    }
  }
  for index in stride(from: functions.count - 1, through: 0, by: -1) {
    var group: Int?
    var mixed = false
    for child in children[index] {
      include(groups[child], into: &group, mixed: &mixed)
      if descendantMixed[child] {
        mixed = true
      } else if let nested = descendantGroup[child] {
        include(nested, into: &group, mixed: &mixed)
      }
    }
    descendantGroup[index] = group
    descendantMixed[index] = mixed
  }

  return functions.enumerated().map { index, evidence in
    let parent = evidence.function.parent
    guard parent >= 0, parent < index, functions[parent].isBridge, !descendantMixed[parent]
    else { return false }
    return descendantGroup[parent] == groups[index]
  }
}
