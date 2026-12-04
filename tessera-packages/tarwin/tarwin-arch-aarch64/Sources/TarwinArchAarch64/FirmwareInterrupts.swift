// What firmware says about the machine's interrupts (Tarwin sections 5.2
// and 18.1; decision AA-064).
//
// Section 5.2 takes the hardware description from ACPI on UEFI systems and
// from a device tree otherwise. Either way the kernel needs the same facts
// before it can take an interrupt: where the GICv3 distributor, the
// redistributors and the translation services are, which interrupt each
// generic timer raises and how, and where the watchdog is. This file reads
// them from the MADT and GTDT or from a flattened device tree into one
// description, so that nothing above it depends on which firmware the
// machine has. Nothing here touches a device: the caller maps and programs
// what the description names.

import KCore

/// A wired interrupt as firmware describes it: its INTID and how the source
/// signals it.
public struct ArmFirmwareInterrupt: Equatable, Sendable {
  public let interruptID: UInt32
  public let edgeTriggered: Bool
  public let activeLow: Bool

  @_semantics("tarwin.context.any")
  public init(interruptID: UInt32, edgeTriggered: Bool, activeLow: Bool) {
    self.interruptID = interruptID
    self.edgeTriggered = edgeTriggered
    self.activeLow = activeLow
  }

  /// A private peripheral interrupt, ordinary or of the extended range.
  @_semantics("tarwin.context.any")
  public var isPrivatePeripheral: Bool {
    (16...31).contains(interruptID) || (1056...1119).contains(interruptID)
  }

  /// A shared peripheral interrupt, ordinary or of the extended range.
  @_semantics("tarwin.context.any")
  public var isSharedPeripheral: Bool {
    (32...1019).contains(interruptID) || (4096...5119).contains(interruptID)
  }
}

/// A run of physical addresses holding device registers.
public struct ArmFirmwareRegion: Equatable, Sendable {
  public let base: UInt64
  public let bytes: UInt64

  @_semantics("tarwin.context.any")
  public init(base: UInt64, bytes: UInt64) {
    self.base = base
    self.bytes = bytes
  }
}

/// One interrupt translation service: firmware's identifier for it (the
/// MADT's ITS ID, which the IORT refers to; in a device tree its position
/// among the controller's services) and the base of its registers.
public struct ArmFirmwareTranslationService: Equatable, Sendable {
  public let identifier: UInt32
  public let base: UInt64

  @_semantics("tarwin.context.any")
  public init(identifier: UInt32, base: UInt64) {
    self.identifier = identifier
    self.base = base
  }
}

public enum ArmFirmwareInterruptRefusal: Error, Equatable, Sendable {
  /// The table or tree is not well formed: a wrong signature, checksum or
  /// length, a structure that runs past its container, a `reg` that does not
  /// fit its cells, an address its buses do not translate.
  case malformed
  /// Firmware describes no interrupt controller.
  case noController
  /// The controller is not one GICv3 or later (section 5.1), or there is
  /// more than one distributor.
  case unsupportedController
  /// More redistributor regions or translation services than a description
  /// holds.
  case tooManyRegions
  /// An interrupt is not one its source can raise: a timer or performance
  /// interrupt that is not private to a processor, a watchdog interrupt
  /// that is, an INTID or trigger the architecture does not define.
  case invalidInterrupt
}

/// The GICv3 as firmware lays it out.
public struct ArmFirmwareInterruptController: Sendable {
  public static let maximumRedistributorRegions = 16
  public static let maximumTranslationServices = 16

  /// 3 or 4 when firmware states it; 0 when it leaves the version to the
  /// distributor's identification register (an MADT may).
  public let architectureVersion: UInt8
  public let distributor: UInt64
  /// The MADT names each processor's redistributor in that processor's own
  /// structure instead of giving regions to search; see
  /// `ArmMADTProcessors`.
  public let redistributorsPerProcessor: Bool
  /// The virtual-interface maintenance interrupt, when firmware gives one
  /// that every processor shares.
  public let maintenance: ArmFirmwareInterrupt?
  public let redistributorRegionCount: Int
  public let translationServiceCount: Int
  private let regions: InlineArray<16, ArmFirmwareRegion>
  private let services: InlineArray<16, ArmFirmwareTranslationService>

  @_semantics("tarwin.context.any")
  fileprivate init(_ staged: borrowing StagedController, maintenance: ArmFirmwareInterrupt?) {
    architectureVersion = staged.version
    distributor = staged.distributor
    redistributorsPerProcessor = staged.perProcessor
    self.maintenance = maintenance
    redistributorRegionCount = staged.regionCount
    translationServiceCount = staged.serviceCount
    regions = staged.regions
    services = staged.services
  }

  /// A region of consecutive redistributor frames, searched from its base
  /// until the frame whose `GICR_TYPER` says it is the last.
  @_semantics("tarwin.context.any")
  public func redistributorRegion(_ index: Int) -> ArmFirmwareRegion? {
    index >= 0 && index < redistributorRegionCount ? regions[index] : nil
  }

  @_semantics("tarwin.context.any")
  public func translationService(_ index: Int) -> ArmFirmwareTranslationService? {
    index >= 0 && index < translationServiceCount ? services[index] : nil
  }
}

/// The generic timers' interrupts. A timer firmware does not describe (a
/// secure timer on a machine without EL3, the EL2 virtual timer before
/// FEAT_VHE) is nil.
public struct ArmFirmwareTimers: Equatable, Sendable {
  public let secureEL1: ArmFirmwareInterrupt?
  public let nonSecureEL1: ArmFirmwareInterrupt?
  public let virtualEL1: ArmFirmwareInterrupt?
  public let el2Physical: ArmFirmwareInterrupt?
  public let el2Virtual: ArmFirmwareInterrupt?
  /// Every described timer keeps counting and can wake the processor in
  /// its deepest idle state.
  public let alwaysOn: Bool

  @_semantics("tarwin.context.any")
  public init(
    secureEL1: ArmFirmwareInterrupt?, nonSecureEL1: ArmFirmwareInterrupt?,
    virtualEL1: ArmFirmwareInterrupt?, el2Physical: ArmFirmwareInterrupt?,
    el2Virtual: ArmFirmwareInterrupt?, alwaysOn: Bool
  ) {
    self.secureEL1 = secureEL1
    self.nonSecureEL1 = nonSecureEL1
    self.virtualEL1 = virtualEL1
    self.el2Physical = el2Physical
    self.el2Virtual = el2Virtual
    self.alwaysOn = alwaysOn
  }
}

/// The SBSA generic watchdog: the two register frames `ArmGenericWatchdog`
/// drives and the interrupt of its first stage.
public struct ArmFirmwareWatchdog: Equatable, Sendable {
  public let controlFrame: UInt64
  public let refreshFrame: UInt64
  public let interrupt: ArmFirmwareInterrupt

  @_semantics("tarwin.context.any")
  public init(controlFrame: UInt64, refreshFrame: UInt64, interrupt: ArmFirmwareInterrupt) {
    self.controlFrame = controlFrame
    self.refreshFrame = refreshFrame
    self.interrupt = interrupt
  }
}

public struct ArmFirmwareInterrupts: Sendable {
  public let controller: ArmFirmwareInterruptController
  /// Nil when a device tree has no timer node.
  public let timers: ArmFirmwareTimers?
  /// The first watchdog the non-secure world owns, when there is one.
  public let watchdog: ArmFirmwareWatchdog?
}

// MARK: - Staging

private struct StagedController: ~Copyable {
  var version: UInt8 = 0
  var distributor: UInt64 = 0
  var found = false
  var perProcessor = false
  var regionCount = 0
  var serviceCount = 0
  var regions = InlineArray<16, ArmFirmwareRegion>(repeating: .init(base: 0, bytes: 0))
  var services = InlineArray<16, ArmFirmwareTranslationService>(
    repeating: .init(identifier: 0, base: 0))

  @_semantics("tarwin.context.any")
  init() {}

  @_semantics("tarwin.context.any")
  mutating func append(region: ArmFirmwareRegion) -> ArmFirmwareInterruptRefusal? {
    // Two frames of 64 KiB are the least a redistributor occupies, and a
    // region may not wrap the address space.
    guard region.bytes >= 0x2_0000, region.base & 0xffff == 0,
      region.base <= UInt64.max - region.bytes
    else { return .malformed }
    guard regionCount < ArmFirmwareInterruptController.maximumRedistributorRegions else {
      return .tooManyRegions
    }
    regions[regionCount] = region
    regionCount += 1
    return nil
  }

  @_semantics("tarwin.context.any")
  mutating func append(service: ArmFirmwareTranslationService) -> ArmFirmwareInterruptRefusal? {
    guard service.base & 0xffff == 0 else { return .malformed }
    guard serviceCount < ArmFirmwareInterruptController.maximumTranslationServices else {
      return .tooManyRegions
    }
    services[serviceCount] = service
    serviceCount += 1
    return nil
  }
}

// MARK: - ACPI

/// The length of an ACPI table whose signature, stated length and checksum
/// hold, or nil.
@_semantics("tarwin.context.any")
private func acpiTableLength<S: ByteSource>(_ s: S, signature: UInt32, minimum: UInt64) -> UInt64? {
  guard s.byteCount() >= minimum, little(s, at: 0, bytes: 4) == UInt64(signature) else {
    return nil
  }
  let end = little(s, at: 4, bytes: 4)
  guard end >= minimum, end <= s.byteCount() else { return nil }
  var sum: UInt8 = 0
  var at: UInt64 = 0
  while at < end {
    sum &+= s.byteAt(at)
    at += 1
  }
  return sum == 0 ? end : nil
}

/// On Arm a global system interrupt is the INTID itself.
@_semantics("tarwin.context.any")
private func acpiInterrupt(
  _ gsiv: UInt64, edge: Bool, activeLow: Bool
) -> ArmFirmwareInterrupt? {
  let interrupt = ArmFirmwareInterrupt(
    interruptID: UInt32(truncatingIfNeeded: gsiv), edgeTriggered: edge, activeLow: activeLow)
  return gsiv <= UInt64(UInt32.max) && (interrupt.isPrivatePeripheral || interrupt.isSharedPeripheral)
    ? interrupt : nil
}

/// One processor's GIC CPU interface structure of the MADT.
public struct ArmFirmwareProcessorInterrupts: Equatable, Sendable {
  /// The affinity fields of the processor's MPIDR.
  public let affinity: UInt64
  public let acpiUID: UInt32
  /// Firmware started this processor or left it startable. A structure
  /// with neither is a slot no processor fills.
  public let enabled: Bool
  /// Not started by firmware, but may be brought online later.
  public let onlineCapable: Bool
  /// The processor's redistributor when the controller is described per
  /// processor; zero when it is found in a region.
  public let redistributor: UInt64
  /// The performance monitors' overflow interrupt.
  public let performance: ArmFirmwareInterrupt?
  public let maintenance: ArmFirmwareInterrupt?
  /// The statistical profiling buffer's interrupt.
  public let statisticalProfiling: ArmFirmwareInterrupt?
  /// Relative energy efficiency: a lower class is the more efficient core.
  public let efficiencyClass: UInt8
}

/// A walk over the processors of an MADT in table order, one structure
/// read per step, so a caller filling its per-CPU records reads the table
/// once.
public struct ArmMADTProcessors: Sendable {
  private var position: UInt64
  private let end: UInt64

  /// Nil when the table is not a well-formed MADT.
  @_semantics("tarwin.context.any")
  public init?<S: ByteSource>(_ madt: S) {
    guard let end = acpiTableLength(madt, signature: 0x4349_5041, minimum: 44) else { return nil }
    position = 44
    self.end = end
  }

  /// The next processor structure, enabled or not; nil at the end of the
  /// table or at a structure that is not well formed, after which the walk
  /// stays ended. `armFirmwareInterrupts(madt:gtdt:)` refuses a table with
  /// such a structure, so a caller that admitted the table through it sees
  /// every processor.
  @_semantics("tarwin.context.any")
  public mutating func next<S: ByteSource>(in madt: S) -> ArmFirmwareProcessorInterrupts? {
    while position < end {
      guard end - position >= 2 else { break }
      let length = UInt64(madt.byteAt(position + 1))
      guard length >= 2, length <= end - position else { break }
      let at = position
      if madt.byteAt(at) == 11 {
        guard let processor = armMADTProcessor(madt, at: at, length: length) else { break }
        position = at + length
        return processor
      }
      position = at + length
    }
    position = end
    return nil
  }
}

/// A GIC CPU interface structure. ACPI 5.1 made it 76 bytes, 6.0 added the
/// efficiency class (80), 6.3 the profiling interrupt in what had been
/// reserved, 6.5 a trace buffer interrupt (82).
@_semantics("tarwin.context.any")
private func armMADTProcessor<S: ByteSource>(
  _ s: S, at: UInt64, length: UInt64
) -> ArmFirmwareProcessorInterrupts? {
  guard length >= 76 else { return nil }
  let flags = little(s, at: at + 12, bytes: 4)
  let affinity = little(s, at: at + 68, bytes: 8)
  let enabled = flags & 1 != 0
  let onlineCapable = flags & 8 != 0
  // The two flags exclude each other (ACPI 6.5, table 5.37).
  guard !(enabled && onlineCapable) else { return nil }
  let usable = enabled || onlineCapable
  guard !usable || affinity & ~UInt64(0xff_00ff_ffff) == 0 else { return nil }
  var performance: ArmFirmwareInterrupt?
  var maintenance: ArmFirmwareInterrupt?
  var profiling: ArmFirmwareInterrupt?
  if usable {
    let performanceGSIV = little(s, at: at + 20, bytes: 4)
    if performanceGSIV != 0 {
      guard let interrupt = acpiInterrupt(performanceGSIV, edge: flags & 2 != 0, activeLow: false),
        interrupt.isPrivatePeripheral
      else { return nil }
      performance = interrupt
    }
    let maintenanceGSIV = little(s, at: at + 56, bytes: 4)
    if maintenanceGSIV != 0 {
      guard let interrupt = acpiInterrupt(maintenanceGSIV, edge: flags & 4 != 0, activeLow: false),
        interrupt.isPrivatePeripheral
      else { return nil }
      maintenance = interrupt
    }
    if length >= 80 {
      let profilingGSIV = little(s, at: at + 78, bytes: 2)
      if profilingGSIV != 0 {
        // Always level-triggered; the structure has no mode bit for it.
        guard let interrupt = acpiInterrupt(profilingGSIV, edge: false, activeLow: false),
          interrupt.isPrivatePeripheral
        else { return nil }
        profiling = interrupt
      }
    }
  }
  return .init(
    affinity: affinity, acpiUID: UInt32(little(s, at: at + 8, bytes: 4)),
    enabled: usable, onlineCapable: onlineCapable,
    redistributor: little(s, at: at + 60, bytes: 8),
    performance: performance, maintenance: maintenance, statisticalProfiling: profiling,
    efficiencyClass: length >= 80 ? s.byteAt(at + 76) : 0)
}

@_semantics("tarwin.context.any")
private func armController<S: ByteSource>(
  madt s: S
) -> Result<ArmFirmwareInterruptController, ArmFirmwareInterruptRefusal> {
  guard let end = acpiTableLength(s, signature: 0x4349_5041, minimum: 44) else {
    return .failure(.malformed)
  }
  var staged = StagedController()
  var processors = 0
  var withoutRedistributor = 0
  var maintenance: ArmFirmwareInterrupt?
  var maintenanceDiffers = false
  var position: UInt64 = 44
  while position < end {
    guard end - position >= 2 else { return .failure(.malformed) }
    let length = UInt64(s.byteAt(position + 1))
    guard length >= 2, length <= end - position else { return .failure(.malformed) }
    switch s.byteAt(position) {
    case 11:
      guard let processor = armMADTProcessor(s, at: position, length: length) else {
        return .failure(.malformed)
      }
      if processor.enabled {
        if processors == 0 {
          maintenance = processor.maintenance
        } else if processor.maintenance != maintenance {
          maintenanceDiffers = true
        }
        processors += 1
        if processor.redistributor == 0 || processor.redistributor & 0xffff != 0 {
          withoutRedistributor += 1
        }
      }
    case 12:  // GIC distributor
      guard length >= 24 else { return .failure(.malformed) }
      guard !staged.found else { return .failure(.unsupportedController) }
      let version = s.byteAt(position + 20)
      guard version == 0 || version == 3 || version == 4 else {
        return .failure(.unsupportedController)
      }
      staged.found = true
      staged.version = version
      staged.distributor = little(s, at: position + 8, bytes: 8)
    case 14:  // GIC redistributor discovery range
      guard length >= 16 else { return .failure(.malformed) }
      let region = ArmFirmwareRegion(
        base: little(s, at: position + 4, bytes: 8), bytes: little(s, at: position + 12, bytes: 4))
      if let refusal = staged.append(region: region) { return .failure(refusal) }
    case 15:  // GIC interrupt translation service
      guard length >= 20 else { return .failure(.malformed) }
      let service = ArmFirmwareTranslationService(
        identifier: UInt32(little(s, at: position + 4, bytes: 4)),
        base: little(s, at: position + 8, bytes: 8))
      var index = 0
      while index < staged.serviceCount {
        guard staged.services[index].identifier != service.identifier else {
          return .failure(.malformed)
        }
        index += 1
      }
      if let refusal = staged.append(service: service) { return .failure(refusal) }
    default: break
    }
    position += length
  }
  guard staged.found else { return .failure(.noController) }
  guard staged.distributor != 0, staged.distributor & 0xffff == 0, processors > 0 else {
    return .failure(.malformed)
  }
  if staged.regionCount == 0 {
    // Without discovery ranges every usable processor names its own
    // redistributor; a version 2 controller, which has none, ends here too.
    guard withoutRedistributor == 0 else {
      return .failure(staged.version == 0 ? .unsupportedController : .malformed)
    }
    staged.perProcessor = true
  }
  return .success(.init(staged, maintenance: maintenanceDiffers ? nil : maintenance))
}

@_semantics("tarwin.context.any")
private func armTimers<S: ByteSource>(
  gtdt s: S
) -> Result<(ArmFirmwareTimers, ArmFirmwareWatchdog?), ArmFirmwareInterruptRefusal> {
  guard let end = acpiTableLength(s, signature: 0x5444_5447, minimum: 96) else {
    return .failure(.malformed)
  }
  var alwaysOn = true
  var invalid = false
  // A timer's GSIV and flag words; zero is a timer the machine lacks.
  @_semantics("tarwin.context.any")
  func timer(_ at: UInt64) -> ArmFirmwareInterrupt? {
    let gsiv = little(s, at: at, bytes: 4)
    let flags = little(s, at: at + 4, bytes: 4)
    guard gsiv != 0 else { return nil }
    guard let interrupt = acpiInterrupt(gsiv, edge: flags & 1 != 0, activeLow: flags & 2 != 0),
      interrupt.isPrivatePeripheral
    else {
      invalid = true
      return nil
    }
    if flags & 4 == 0 { alwaysOn = false }
    return interrupt
  }
  let timers = ArmFirmwareTimers(
    secureEL1: timer(48), nonSecureEL1: timer(56), virtualEL1: timer(64), el2Physical: timer(72),
    // Revision 3 (ACPI 6.3) added the EL2 virtual timer after the platform
    // timer fields.
    el2Virtual: end >= 104 && s.byteAt(8) >= 3 ? timer(96) : nil, alwaysOn: alwaysOn)
  guard !invalid else { return .failure(.invalidInterrupt) }
  // The EL1 timers exist on every processor Tarwin runs on.
  guard timers.nonSecureEL1 != nil, timers.virtualEL1 != nil else {
    return .failure(.invalidInterrupt)
  }

  var watchdog: ArmFirmwareWatchdog?
  var remaining = little(s, at: 88, bytes: 4)
  var position = little(s, at: 92, bytes: 4)
  if remaining != 0 {
    guard position >= (end >= 104 && s.byteAt(8) >= 3 ? 104 : 96), position <= end else {
      return .failure(.malformed)
    }
  }
  while remaining != 0 {
    guard end - position >= 4 else { return .failure(.malformed) }
    let length = little(s, at: position + 1, bytes: 2)
    guard length >= 4, length <= end - position else { return .failure(.malformed) }
    if s.byteAt(position) == 1 {  // Arm generic watchdog
      guard length >= 28 else { return .failure(.malformed) }
      let flags = little(s, at: position + 24, bytes: 4)
      // A secure watchdog belongs to firmware.
      if flags & 4 == 0 && watchdog == nil {
        guard
          let interrupt = acpiInterrupt(
            little(s, at: position + 20, bytes: 4), edge: flags & 1 != 0,
            activeLow: flags & 2 != 0),
          interrupt.isSharedPeripheral
        else { return .failure(.invalidInterrupt) }
        let refresh = little(s, at: position + 4, bytes: 8)
        let control = little(s, at: position + 12, bytes: 8)
        guard refresh != 0, control != 0, refresh != control, (refresh | control) & 0xfff == 0
        else { return .failure(.malformed) }
        watchdog = .init(controlFrame: control, refreshFrame: refresh, interrupt: interrupt)
      }
    }
    position += length
    remaining -= 1
  }
  return .success((timers, watchdog))
}

/// The interrupt description of a machine with ACPI: the controller from
/// the MADT (signature `APIC`), the timers and the watchdog from the GTDT.
/// Each source holds exactly one table, from its header on.
@_semantics("tarwin.context.any")
public func armFirmwareInterrupts<M: ByteSource, G: ByteSource>(
  madt: M, gtdt: G
) -> Result<ArmFirmwareInterrupts, ArmFirmwareInterruptRefusal> {
  let controller: ArmFirmwareInterruptController
  switch armController(madt: madt) {
  case .success(let found): controller = found
  case .failure(let refusal): return .failure(refusal)
  }
  switch armTimers(gtdt: gtdt) {
  case .success(let (timers, watchdog)):
    return .success(.init(controller: controller, timers: timers, watchdog: watchdog))
  case .failure(let refusal): return .failure(refusal)
  }
}

// MARK: - Device tree

@_semantics("tarwin.context.any")
private func big<S: ByteSource>(_ s: S, _ at: UInt64, cells: UInt64 = 1) -> UInt64 {
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < cells * 4 {
    value = value << 8 | UInt64(s.byteAt(at + index))
    index += 1
  }
  return value
}

private enum TreeNodeKind { case other, controller, translationService, timer, watchdog }

/// What the walk keeps of one open node: how its children's `reg` is read
/// and translated, and, for a node of interest, where its properties are.
private struct TreeLevel {
  var addressCells: UInt64 = 2
  var sizeCells: UInt64 = 1
  var hasRanges = false
  var rangesAt: UInt64 = 0
  var rangesLength: UInt64 = 0
  var kind = TreeNodeKind.other
  var disabled = false
  var registersAt: UInt64 = 0
  var registersLength: UInt64 = 0
  var interruptsAt: UInt64 = 0
  var interruptsLength: UInt64 = 0
  var namesAt: UInt64 = 0
  var namesLength: UInt64 = 0
  var interruptCells: UInt64 = 0
  var regionCount: UInt64 = 1
  var alwaysOn = false

  @_semantics("tarwin.context.any")
  init() {}
}

private struct Tree<S: ByteSource> {
  let s: S
  let structure: UInt64
  let structureEnd: UInt64
  let strings: UInt64
  let stringsEnd: UInt64

  /// Version 17 of the flattened format (DTSpec 0.4, section 5), with both
  /// blocks inside the blob.
  @_semantics("tarwin.context.any")
  init?(_ s: S) {
    guard s.byteCount() >= 40, big(s, 0) == 0xd00d_feed, big(s, 20) >= 17, big(s, 24) <= 17 else {
      return nil
    }
    let total = big(s, 4)
    let structure = big(s, 8)
    let strings = big(s, 12)
    let stringsBytes = big(s, 32)
    let structureBytes = big(s, 36)
    guard total <= s.byteCount(), structure % 4 == 0, structureBytes % 4 == 0,
      structure <= total, structureBytes <= total - structure,
      strings <= total, stringsBytes <= total - strings
    else { return nil }
    self.s = s
    self.structure = structure
    structureEnd = structure + structureBytes
    self.strings = strings
    stringsEnd = strings + stringsBytes
  }

  /// Whether the NUL-terminated string at `at`, inside `limit`, is `name`.
  // Invariant: `index` is below `name.utf8CodeUnitCount`, the length of the
  // immutable literal `utf8Start` points to.
  @_semantics("tarwin.context.any")
  func isString(_ at: UInt64, limit: UInt64, _ name: StaticString) -> Bool {
    let count = UInt64(name.utf8CodeUnitCount)
    guard at <= limit, count < limit - at else { return false }
    var index: UInt64 = 0
    while index < count {
      guard unsafe s.byteAt(at + index) == name.utf8Start[Int(index)] else { return false }
      index += 1
    }
    return s.byteAt(at + count) == 0
  }

  @_semantics("tarwin.context.any")
  func isName(_ offset: UInt64, _ name: StaticString) -> Bool {
    offset < stringsEnd - strings && isString(strings + offset, limit: stringsEnd, name)
  }

  /// Whether a string-list property holds `name`.
  @_semantics("tarwin.context.any")
  func lists(_ at: UInt64, _ length: UInt64, _ name: StaticString) -> Bool {
    position(of: name, at, length) != nil
  }

  /// The index of `name` in a string-list property.
  @_semantics("tarwin.context.any")
  func position(of name: StaticString, _ at: UInt64, _ length: UInt64) -> UInt64? {
    var start = at
    var index: UInt64 = 0
    let end = at + length
    while start < end {
      if isString(start, limit: end, name) { return index }
      while start < end && s.byteAt(start) != 0 { start += 1 }
      start += 1
      index += 1
    }
    return nil
  }
}

/// A physical address of a node's `reg`, carried through the `ranges` of
/// every bus between the node's parent (`levels[parent]`) and the root. A
/// bus without `ranges` does not map its children into its parent's space.
@_semantics("tarwin.context.any")
private func translate<S: ByteSource>(
  _ tree: borrowing Tree<S>, _ levels: borrowing InlineArray<8, TreeLevel>, parent: Int,
  address: UInt64, bytes: UInt64
) -> UInt64? {
  var address = address
  var level = parent
  while level > 0 {
    let bus = levels[level]
    let upper = levels[level - 1]
    guard bus.hasRanges else { return nil }
    if bus.rangesLength != 0 {
      guard (1...2).contains(bus.addressCells), (1...2).contains(upper.addressCells),
        (1...2).contains(bus.sizeCells)
      else { return nil }
      let entry = (bus.addressCells + upper.addressCells + bus.sizeCells) * 4
      guard bus.rangesLength % entry == 0 else { return nil }
      var at = bus.rangesAt
      var translated: UInt64?
      while at < bus.rangesAt + bus.rangesLength {
        let child = big(tree.s, at, cells: bus.addressCells)
        let parentAddress = big(tree.s, at + bus.addressCells * 4, cells: upper.addressCells)
        let size = big(
          tree.s, at + (bus.addressCells + upper.addressCells) * 4, cells: bus.sizeCells)
        if address >= child, address - child < size, bytes <= size - (address - child),
          parentAddress <= UInt64.max - (address - child)
        {
          translated = parentAddress + (address - child)
          break
        }
        at += entry
      }
      guard let translated else { return nil }
      address = translated
    }
    level -= 1
  }
  return address
}

/// Entry `index` of a node's `reg`, translated to a physical region.
@_semantics("tarwin.context.any")
private func region<S: ByteSource>(
  _ tree: borrowing Tree<S>, _ levels: borrowing InlineArray<8, TreeLevel>, node: Int,
  index: UInt64
) -> ArmFirmwareRegion? {
  guard node >= 1 else { return nil }
  let bus = levels[node - 1]
  let own = levels[node]
  guard (1...2).contains(bus.addressCells), (1...2).contains(bus.sizeCells) else { return nil }
  let entry = (bus.addressCells + bus.sizeCells) * 4
  guard own.registersLength % entry == 0, index < own.registersLength / entry else { return nil }
  let at = own.registersAt + index * entry
  let address = big(tree.s, at, cells: bus.addressCells)
  let bytes = big(tree.s, at + bus.addressCells * 4, cells: bus.sizeCells)
  guard
    let base = translate(tree, levels, parent: node - 1, address: address, bytes: bytes)
  else { return nil }
  return .init(base: base, bytes: bytes)
}

/// Interrupt specifier `index` of an `interrupts` property under the GIC
/// binding: the kind (0 shared, 1 private, 2 and 3 their extended ranges),
/// the number within the kind and the trigger. `cells` is the controller's
/// `#interrupt-cells`; a fourth cell (a private interrupt's partition) is
/// not read.
@_semantics("tarwin.context.any")
private func treeInterrupt<S: ByteSource>(
  _ tree: borrowing Tree<S>, at: UInt64, length: UInt64, cells: UInt64, index: UInt64
) -> ArmFirmwareInterrupt? {
  guard cells >= 3, cells <= 4, length % (cells * 4) == 0, index < length / (cells * 4) else {
    return nil
  }
  let start = at + index * cells * 4
  let number = big(tree.s, start + 4)
  let interruptID: UInt64
  switch big(tree.s, start) {
  case 0:
    guard number < 988 else { return nil }
    interruptID = 32 + number
  case 1:
    guard number < 16 else { return nil }
    interruptID = 16 + number
  case 2:
    guard number < 1024 else { return nil }
    interruptID = 4096 + number
  case 3:
    guard number < 64 else { return nil }
    interruptID = 1056 + number
  default: return nil
  }
  let edge: Bool
  let low: Bool
  switch big(tree.s, start + 8) & 0xf {
  case 1: (edge, low) = (true, false)
  case 2: (edge, low) = (true, true)
  case 4: (edge, low) = (false, false)
  case 8: (edge, low) = (false, true)
  default: return nil
  }
  return .init(interruptID: UInt32(interruptID), edgeTriggered: edge, activeLow: low)
}

/// The interrupt description of a machine with a flattened device tree: the
/// `arm,gic-v3` node wherever it is, its `arm,gic-v3-its` children, the
/// `arm,armv8-timer` node and the first `arm,sbsa-gwdt` node. A node whose
/// `status` is not `okay` is not there. The timer's, the watchdog's and the
/// controller's own interrupts are read as specifiers of that controller,
/// the interrupt parent of every such node on a machine with one GIC.
@_semantics("tarwin.context.any")
public func armFirmwareInterrupts<S: ByteSource>(
  deviceTree s: S
) -> Result<ArmFirmwareInterrupts, ArmFirmwareInterruptRefusal> {
  guard let tree = Tree(s) else { return .failure(.malformed) }
  var levels = InlineArray<8, TreeLevel>(repeating: TreeLevel())
  var staged = StagedController()
  var controllerCells: UInt64 = 0
  var maintenanceAt: UInt64 = 0
  var maintenanceLength: UInt64 = 0
  var timer: TreeLevel?
  var watchdog: TreeLevel?
  var watchdogControl: UInt64 = 0
  var watchdogRefresh: UInt64 = 0
  var depth = -1
  var ended = false
  var position = tree.structure
  while !ended {
    guard tree.structureEnd - position >= 4 else { return .failure(.malformed) }
    let token = big(s, position)
    position += 4
    switch token {
    case 1:  // a node begins: its name, padded to a word
      var nameEnd = position
      while nameEnd < tree.structureEnd && s.byteAt(nameEnd) != 0 { nameEnd += 1 }
      guard nameEnd < tree.structureEnd else { return .failure(.malformed) }
      position = (nameEnd + 4) & ~3
      depth += 1
      if depth < 8 { levels[depth] = TreeLevel() }
    case 2:  // a node ends
      guard depth >= 0 else { return .failure(.malformed) }
      if depth < 8, !levels[depth].disabled {
        let node = levels[depth]
        switch node.kind {
        case .controller:
          guard !staged.found else { return .failure(.unsupportedController) }
          guard let distributor = region(tree, levels, node: depth, index: 0),
            distributor.base != 0, distributor.base & 0xffff == 0, distributor.bytes >= 0x1_0000
          else { return .failure(.malformed) }
          staged.found = true
          staged.version = 3
          staged.distributor = distributor.base
          var index: UInt64 = 0
          while index < node.regionCount {
            guard let found = region(tree, levels, node: depth, index: 1 + index) else {
              return .failure(.malformed)
            }
            if let refusal = staged.append(region: found) { return .failure(refusal) }
            index += 1
          }
          guard node.regionCount >= 1 else { return .failure(.malformed) }
          controllerCells = node.interruptCells
          maintenanceAt = node.interruptsAt
          maintenanceLength = node.interruptsLength
        case .translationService:
          // Only a child of the controller is one of its services.
          if depth >= 1, levels[depth - 1].kind == .controller, !levels[depth - 1].disabled {
            guard let found = region(tree, levels, node: depth, index: 0) else {
              return .failure(.malformed)
            }
            let service = ArmFirmwareTranslationService(
              identifier: UInt32(staged.serviceCount), base: found.base)
            if let refusal = staged.append(service: service) { return .failure(refusal) }
          }
        case .timer:
          guard timer == nil else { return .failure(.malformed) }
          timer = node
        case .watchdog:
          if watchdog == nil {
            guard let control = region(tree, levels, node: depth, index: 0),
              let refresh = region(tree, levels, node: depth, index: 1),
              control.base != refresh.base, (control.base | refresh.base) & 0xfff == 0
            else { return .failure(.malformed) }
            watchdog = node
            watchdogControl = control.base
            watchdogRefresh = refresh.base
          }
        case .other: break
        }
      }
      depth -= 1
    case 3:  // a property: its length, its name's offset, its value
      guard depth >= 0, tree.structureEnd - position >= 8 else { return .failure(.malformed) }
      let length = big(s, position)
      let name = big(s, position + 4)
      let at = position + 8
      guard length <= tree.structureEnd - at, name < tree.stringsEnd - tree.strings else {
        return .failure(.malformed)
      }
      position = (at + length + 3) & ~3
      guard depth < 8 else { break }
      if tree.isName(name, "#address-cells"), length == 4 {
        levels[depth].addressCells = big(s, at)
      } else if tree.isName(name, "#size-cells"), length == 4 {
        levels[depth].sizeCells = big(s, at)
      } else if tree.isName(name, "#interrupt-cells"), length == 4 {
        levels[depth].interruptCells = big(s, at)
      } else if tree.isName(name, "#redistributor-regions"), length == 4 {
        levels[depth].regionCount = big(s, at)
      } else if tree.isName(name, "ranges") {
        levels[depth].hasRanges = true
        levels[depth].rangesAt = at
        levels[depth].rangesLength = length
      } else if tree.isName(name, "reg") {
        levels[depth].registersAt = at
        levels[depth].registersLength = length
      } else if tree.isName(name, "interrupts") {
        levels[depth].interruptsAt = at
        levels[depth].interruptsLength = length
      } else if tree.isName(name, "interrupt-names") {
        levels[depth].namesAt = at
        levels[depth].namesLength = length
      } else if tree.isName(name, "always-on") {
        levels[depth].alwaysOn = true
      } else if tree.isName(name, "status") {
        levels[depth].disabled = !(tree.lists(at, length, "okay") || tree.lists(at, length, "ok"))
      } else if tree.isName(name, "compatible") {
        if tree.lists(at, length, "arm,gic-v3") {
          levels[depth].kind = .controller
        } else if tree.lists(at, length, "arm,gic-v3-its") {
          levels[depth].kind = .translationService
        } else if tree.lists(at, length, "arm,armv8-timer") {
          levels[depth].kind = .timer
        } else if tree.lists(at, length, "arm,sbsa-gwdt") {
          levels[depth].kind = .watchdog
        }
      }
    case 4: break  // no operation
    case 9:
      guard depth == -1 else { return .failure(.malformed) }
      ended = true
    default: return .failure(.malformed)
    }
  }
  guard staged.found else { return .failure(.noController) }

  var maintenance: ArmFirmwareInterrupt?
  if maintenanceLength != 0 {
    guard
      let interrupt = treeInterrupt(
        tree, at: maintenanceAt, length: maintenanceLength, cells: controllerCells, index: 0),
      interrupt.isPrivatePeripheral
    else { return .failure(.invalidInterrupt) }
    maintenance = interrupt
  }

  var timers: ArmFirmwareTimers?
  if let timer {
    var invalid = false
    // The binding's order, unless `interrupt-names` gives another.
    @_semantics("tarwin.context.any")
    func named(_ name: StaticString, _ ordinary: UInt64) -> ArmFirmwareInterrupt? {
      let index: UInt64
      if timer.namesLength != 0 {
        guard let found = tree.position(of: name, timer.namesAt, timer.namesLength) else {
          return nil
        }
        index = found
      } else {
        guard controllerCells != 0, ordinary < timer.interruptsLength / (controllerCells * 4)
        else { return nil }
        index = ordinary
      }
      guard
        let interrupt = treeInterrupt(
          tree, at: timer.interruptsAt, length: timer.interruptsLength, cells: controllerCells,
          index: index),
        interrupt.isPrivatePeripheral
      else {
        invalid = true
        return nil
      }
      return interrupt
    }
    let found = ArmFirmwareTimers(
      secureEL1: named("sec-phys", 0), nonSecureEL1: named("phys", 1), virtualEL1: named("virt", 2),
      el2Physical: named("hyp-phys", 3), el2Virtual: named("hyp-virt", 4),
      alwaysOn: timer.alwaysOn)
    guard !invalid, found.nonSecureEL1 != nil, found.virtualEL1 != nil else {
      return .failure(.invalidInterrupt)
    }
    timers = found
  }

  var guardDog: ArmFirmwareWatchdog?
  if let watchdog {
    guard
      let interrupt = treeInterrupt(
        tree, at: watchdog.interruptsAt, length: watchdog.interruptsLength, cells: controllerCells,
        index: 0),
      interrupt.isSharedPeripheral
    else { return .failure(.invalidInterrupt) }
    guardDog = .init(
      controlFrame: watchdogControl, refreshFrame: watchdogRefresh, interrupt: interrupt)
  }
  return .success(
    .init(
      controller: .init(staged, maintenance: maintenance), timers: timers, watchdog: guardDog))
}
