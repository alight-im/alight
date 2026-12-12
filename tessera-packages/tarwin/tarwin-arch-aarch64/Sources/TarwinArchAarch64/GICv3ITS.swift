/// GICv3/GICv4.1 Interrupt Translation Service composition facts layered on
/// the exact register and command encodings in GICv3.swift: implementation
/// width validation, both architectural target forms, command-queue offset
/// arithmetic and table read-back interpretation.
///
/// Section 18.1 makes LPIs the MSI delivery mechanism and the ITS is the only
/// architectural translation path for them on GICv3. Section 18.2 requires
/// MSI vectors allocated per DeviceSlot and routed to the CPUs the driver's
/// threads run on; retargeting therefore passes through MAPC/MOVI/MOVALL and
/// their SYNC completion, never through rewriting live tables behind the
/// translator. MMIO access, memory pinning, cache maintenance and command
/// completion waiting remain composition-owned.

// MARK: - Capability widths

extension ArmGICITSTyper {
  /// GITS_TYPER.CIL: when set, collection identifiers are the full 16 bits.
  @_semantics("tarwin.context.any")
  public var collectionIDLimit16: Bool { rawValue & (UInt64(1) << 36) != 0 }

  /// Implemented collection identifier width in bits, applying the
  /// architectural CIL rule. A hardware-collection implementation still
  /// reports its width here; whether a given collection is memory- or
  /// hardware-backed is a placement decision of the composition.
  @_semantics("tarwin.context.any")
  public var collectionIDBits: UInt8 {
    if collectionIDLimit16 { return 16 }
    return UInt8((rawValue >> 32) & 0xf) + 1
  }

  /// GICv4.1 forms of the vPE commands. Tarwin's physical-MSI path does not
  /// depend on them, but they decide which command encodings even exist.
  @_semantics("tarwin.context.any")
  public var supportsVMOVP: Bool { rawValue & (UInt64(1) << 37) != 0 }
  @_semantics("tarwin.context.any")
  public var supportsVMAPP: Bool { rawValue & (UInt64(1) << 40) != 0 }
}

/// The implementation widths a validated command must fit. Tarwin rejects an
/// ITS without physical LPI support rather than constructing untranslatable
/// MSI mappings, so the initializer is fail-closed. The raw encoders in
/// GICv3.swift stay byte-exact and width-agnostic; composition code that
/// knows the machine uses these gates so a device, event or collection that
/// the silicon cannot represent is unrepresentable in software too.
public struct ArmGICITSCapabilities: Equatable, Sendable {
  public let deviceIDBits: UInt8
  public let interruptIDBits: UInt8
  public let collectionIDBits: UInt8
  public let targetsArePhysicalAddresses: Bool

  @_semantics("tarwin.context.any")
  public init?(typer: ArmGICITSTyper) {
    guard typer.supportsPhysicalLPIs else { return nil }
    deviceIDBits = typer.deviceIDBits
    interruptIDBits = typer.interruptIDBits
    collectionIDBits = typer.collectionIDBits
    targetsArePhysicalAddresses = typer.targetsArePhysicalAddresses
  }

  @_semantics("tarwin.context.any")
  public func deviceIDFits(_ device: UInt32) -> Bool {
    deviceIDBits >= 32 || device < (UInt32(1) << deviceIDBits)
  }

  @_semantics("tarwin.context.any")
  public func eventIDFits(_ event: UInt32) -> Bool {
    interruptIDBits >= 32 || event < (UInt32(1) << interruptIDBits)
  }

  @_semantics("tarwin.context.any")
  public func collectionFits(_ collection: UInt16) -> Bool {
    collectionIDBits >= 16 || collection < (UInt16(1) << collectionIDBits)
  }
}

/// Machine evidence for GICv4.1 direct injection of assigned-device MSIs.
/// This is only the architecture package's fail-closed capability boundary:
/// vPE allocation, command serialization, table placement and vCPU residency
/// remain hypervisor-composition policy. `redistributorTyperIntersection`
/// must be the AND-reduction of the capability bits over every redistributor
/// that can run a vCPU; one CPU without virtual-LPI or RVPEID support makes
/// direct injection unavailable machine-wide.
public struct ArmGICv41DirectInjectionCapabilities: Equatable, Sendable {
  /// Implemented vPE identifier width in bits, bounded by the architectural
  /// sixteen-bit command field.
  public let vpeIdentifierBits: UInt8
  /// GITS_TYPER.VMOVP. When absent the architecture's multi-ITS list form is
  /// the movement discipline; this bit is evidence about serialization, not a
  /// separate direct-injection feature.
  public let hasSingleVMOVPCommand: Bool

  @_semantics("tarwin.context.any")
  public init?(
    itsTyper: ArmGICITSTyper,
    distributorTyper2: ArmGICDistributorTyper2,
    redistributorTyperIntersection: ArmGICRedistributorTyper
  ) {
    guard itsTyper.supportsVirtualLPIs,
      itsTyper.supportsVMAPP,
      redistributorTyperIntersection.supportsVirtualLPIs,
      redistributorTyperIntersection.reportsRVPEID,
      let bits = distributorTyper2.vpeIdentifierBits
    else { return nil }
    vpeIdentifierBits = bits
    hasSingleVMOVPCommand = itsTyper.supportsVMOVP
  }

  /// One past the largest representable vPE identifier. The width is at most
  /// sixteen bits, so this never overflows a 32-bit word.
  @_semantics("tarwin.context.any")
  public var vpeIdentifierLimit: UInt32 {
    UInt32(1) << UInt32(vpeIdentifierBits)
  }

  @_semantics("tarwin.context.any")
  public func vpeIdentifierFits(_ identifier: UInt16) -> Bool {
    UInt32(identifier) < vpeIdentifierLimit
  }
}

// MARK: - Target forms

/// A MAPC/SYNC/MOVALL target redistributor. The two forms are architecturally
/// exclusive per ITS through GITS_TYPER.PTA; constructing the wrong form for
/// the machine is a composition error, so validation lives in the
/// capabilities-aware encoders below.
public enum ArmGICITSTarget: Equatable, Sendable {
  /// GITS_TYPER.PTA = 1: the redistributor's physical base address, which is
  /// 64 KiB aligned by the architectural redistributor frame layout.
  case physical(UInt64)
  /// GITS_TYPER.PTA = 0: the redistributor processor number read from
  /// GICR_TYPER bits [23:8].
  case processorNumber(UInt16)
}

/// GICR_TYPER processor-number field, the input of a PTA=0 ITS target.
@_semantics("tarwin.context.any")
public func armGICRedistributorProcessorNumber(_ typer: UInt64) -> UInt16 {
  UInt16((typer >> 8) & 0xffff)
}

/// Encode the target field shared by MAPC and SYNC second words and MOVALL's
/// second and third words. Physical addresses occupy command bits [51:16]
/// identity-positioned — the low 16 bits are zero because redistributor
/// frames are 64 KiB aligned. Processor numbers occupy bits [31:16]: the
/// architectural field is the low 16 bits of the target field that begins at
/// command bit 16.
@_semantics("tarwin.context.any")
public func armGICITSTargetField(_ target: ArmGICITSTarget) -> UInt64? {
  switch target {
  case .physical(let address):
    guard address != 0, address & 0xffff == 0, address < UInt64(1) << 52 else { return nil }
    return address & 0x000f_ffff_ffff_0000
  case .processorNumber(let number):
    return UInt64(number) << 16
  }
}

@_semantics("tarwin.context.any")
private func armGICITSTargetMatches(
  _ target: ArmGICITSTarget, capabilities: ArmGICITSCapabilities
) -> Bool {
  switch target {
  case .physical: return capabilities.targetsArePhysicalAddresses
  case .processorNumber: return !capabilities.targetsArePhysicalAddresses
  }
}

// MARK: - Width-validated command construction

extension ArmITSCommand {
  /// MAPD validated against the machine: the device fits the implemented
  /// DeviceID width and the declared EventID width does not exceed what the
  /// ITS accepts. A wider declaration is not a smaller table — it is a
  /// device whose untranslatable events the software pretended away.
  @_semantics("tarwin.context.any")
  public static func validatedMapDevice(
    device: UInt32, interruptTranslationTablePhysical: UInt64, entriesLog2: UInt8,
    valid: Bool, capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.deviceIDFits(device), entriesLog2 <= capabilities.interruptIDBits
    else { return nil }
    return armITSMapDeviceCommand(
      device: device, interruptTranslationTablePhysical: interruptTranslationTablePhysical,
      entriesLog2: entriesLog2, valid: valid)
  }

  /// MAPI validated against the machine: map one (device, event) pair to the
  /// physical LPI numerically equal to the event ID. Tarwin's MSI allocation
  /// does not rely on event-equals-LPI coincidence, but the encoding is
  /// architectural and exact.
  @_semantics("tarwin.context.any")
  public static func validatedMapInterrupt(
    device: UInt32, event: UInt32, collection: UInt16,
    capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.deviceIDFits(device), capabilities.eventIDFits(event),
      capabilities.collectionFits(collection)
    else { return nil }
    var command = ArmITSCommand(word0: ArmITSCommandOpcode.mapInterrupt.rawValue)
    command.word0 |= UInt64(device) << 32
    command.word1 = UInt64(event)
    command.word2 = UInt64(collection)
    return command
  }

  /// MAPC validated against the machine: collection width exact and target
  /// form matching GITS_TYPER.PTA. Mixing the forms is architecturally
  /// meaningless rather than a narrower mapping, so it is unrepresentable.
  @_semantics("tarwin.context.any")
  public static func validatedMapCollection(
    collection: UInt16, target: ArmGICITSTarget, valid: Bool,
    capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.collectionFits(collection),
      armGICITSTargetMatches(target, capabilities: capabilities),
      let field = armGICITSTargetField(target)
    else { return nil }
    var command = ArmITSCommand(word0: ArmITSCommandOpcode.mapCollection.rawValue)
    command.word2 = UInt64(collection) | field
    if valid { command.word2 |= UInt64(1) << 63 }
    return command
  }

  /// MAPTI validated against the machine. The physical ID must be an
  /// architectural LPI; whether it fits the machine's implemented LPI width
  /// is proved when the LPI property table is sized, not here.
  @_semantics("tarwin.context.any")
  public static func validatedMapEvent(
    device: UInt32, event: UInt32, physicalInterrupt: UInt32, collection: UInt16,
    capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.deviceIDFits(device), capabilities.eventIDFits(event),
      capabilities.collectionFits(collection)
    else { return nil }
    return armITSMapEventCommand(
      device: device, event: event, physicalInterrupt: physicalInterrupt, collection: collection)
  }

  /// MOVI validated against the machine: retargeting one mapped interrupt to
  /// another collection without changing its physical LPI is the §18.2 CPU
  /// placement mechanism for a driver whose threads migrate.
  @_semantics("tarwin.context.any")
  public static func validatedMoveInterrupt(
    device: UInt32, event: UInt32, collection: UInt16,
    capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.deviceIDFits(device), capabilities.eventIDFits(event),
      capabilities.collectionFits(collection)
    else { return nil }
    return armITSMoveInterruptCommand(device: device, event: event, collection: collection)
  }

  /// INT validated against the machine. Generating a mapped interrupt through
  /// the translator is the architectural injection form; Tarwin never invents
  /// a non-architectural one for §18.2's bound-interrupt test path.
  @_semantics("tarwin.context.any")
  public static func validatedInterrupt(
    device: UInt32, event: UInt32, capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.deviceIDFits(device), capabilities.eventIDFits(event)
    else { return nil }
    return armITSInterruptCommand(device: device, event: event)
  }

  /// CLEAR validated against the machine.
  @_semantics("tarwin.context.any")
  public static func validatedClear(
    device: UInt32, event: UInt32, capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.deviceIDFits(device), capabilities.eventIDFits(event)
    else { return nil }
    return armITSClearCommand(device: device, event: event)
  }

  /// DISCARD validated against the machine. Teardown order — mask at the
  /// device, complete the bound Interrupt object, then discard — is
  /// composition policy; this is only the exact final command.
  @_semantics("tarwin.context.any")
  public static func validatedDiscard(
    device: UInt32, event: UInt32, capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.deviceIDFits(device), capabilities.eventIDFits(event)
    else { return nil }
    return armITSDiscardCommand(device: device, event: event)
  }

  /// INV validated against the machine. Per the architecture the command
  /// carries only device and event; the collection is whatever the mapping
  /// names, which is exactly why stale-cache invalidation cannot be directed
  /// at the wrong CPU by a retarget in flight.
  @_semantics("tarwin.context.any")
  public static func validatedInvalidate(
    device: UInt32, event: UInt32, capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.deviceIDFits(device), capabilities.eventIDFits(event)
    else { return nil }
    return armITSInvalidateCommand(device: device, event: event)
  }

  /// INVALL validated against the machine.
  @_semantics("tarwin.context.any")
  public static func validatedInvalidateAll(
    collection: UInt16, capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.collectionFits(collection) else { return nil }
    return armITSInvalidateAllCommand(collection: collection)
  }

  /// SYNC validated against the machine. The composition treats a mapping
  /// operation as visible to interrupt delivery only after the matching SYNC
  /// has retired, which is what makes §18.2's acknowledge/mask/complete
  /// ordering exact across MSI translation.
  @_semantics("tarwin.context.any")
  public static func validatedSynchronize(
    target: ArmGICITSTarget, capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard armGICITSTargetMatches(target, capabilities: capabilities),
      let field = armGICITSTargetField(target)
    else { return nil }
    var command = ArmITSCommand(word0: ArmITSCommandOpcode.synchronize.rawValue)
    command.word2 = field
    return command
  }

  /// MOVALL: retarget every interrupt of one redistributor to another, the
  /// architectural CPU-hot-unplug step. Both targets are physical
  /// redistributor bases; the command is architecturally undefined for a
  /// PTA=0 ITS, so the capabilities gate refuses it there rather than
  /// emitting bytes the silicon cannot interpret.
  @_semantics("tarwin.context.any")
  public static func validatedMoveAll(
    from: ArmGICITSTarget, to: ArmGICITSTarget,
    capabilities: ArmGICITSCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.targetsArePhysicalAddresses,
      case .physical = from, case .physical = to,
      let fromField = armGICITSTargetField(from),
      let toField = armGICITSTargetField(to)
    else { return nil }
    var command = ArmITSCommand(word0: ArmITSCommandOpcode.moveAll.rawValue)
    command.word2 = fromField
    command.word3 = toField
    return command
  }
}

// MARK: - Width-validated GICv4.1 direct-injection commands

extension ArmITSCommand {
  /// VMAPP validated against the machine's implemented vPE identifier width.
  /// The table width and doorbell are validated architecturally by the raw
  /// encoder; sizing and pinning the tables remain composition invariants.
  @_semantics("tarwin.context.any")
  public static func validatedMapVirtualPE(
    vpe: UInt16, target: ArmGICITSTarget, pendingTable: UInt64,
    configurationTable: UInt64, tableBits: UInt8, doorbell: UInt32,
    allocate: Bool, pendingTableZeroed: Bool,
    itsCapabilities: ArmGICITSCapabilities,
    capabilities: ArmGICv41DirectInjectionCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.vpeIdentifierFits(vpe),
      armGICITSTargetMatches(target, capabilities: itsCapabilities)
    else { return nil }
    return armGICv41MapVPECommand(
      vpe: vpe, target: target, pendingTable: pendingTable,
      configurationTable: configurationTable, tableBits: tableBits, doorbell: doorbell,
      allocate: allocate, pendingTableZeroed: pendingTableZeroed)
  }

  /// Final or shared VMAPP-unmap validated against the vPE identifier width.
  @_semantics("tarwin.context.any")
  public static func validatedUnmapVirtualPE(
    vpe: UInt16, deallocate: Bool,
    capabilities: ArmGICv41DirectInjectionCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.vpeIdentifierFits(vpe) else { return nil }
    return armGICv41UnmapVPECommand(vpe: vpe, deallocate: deallocate)
  }

  /// VMAPTI validated against the physical ITS's device/event widths, the
  /// machine's vPE width and the vPE table width chosen at VMAPP. An event
  /// cannot be routed to a vLPI the tables cannot name.
  @_semantics("tarwin.context.any")
  public static func validatedMapVirtualInterrupt(
    device: UInt32, event: UInt32, vpe: UInt16, virtualInterrupt: UInt32,
    tableBits: UInt8,
    itsCapabilities: ArmGICITSCapabilities,
    directCapabilities: ArmGICv41DirectInjectionCapabilities
  ) -> ArmITSCommand? {
    guard itsCapabilities.deviceIDFits(device), itsCapabilities.eventIDFits(event),
      directCapabilities.vpeIdentifierFits(vpe),
      tableBits >= 14, tableBits <= 32,
      armGICInterruptClass(virtualInterrupt) == .lpi,
      UInt64(virtualInterrupt) < UInt64(1) << UInt64(tableBits)
    else { return nil }
    return armGICv41MapVirtualInterruptCommand(
      device: device, event: event, vpe: vpe, virtualInterrupt: virtualInterrupt)
  }

  /// VMOVI validated against the same machine facts. The virtual interrupt
  /// number is unchanged by the move and therefore is not re-interpreted here.
  @_semantics("tarwin.context.any")
  public static func validatedMoveVirtualInterrupt(
    device: UInt32, event: UInt32, vpe: UInt16,
    itsCapabilities: ArmGICITSCapabilities,
    directCapabilities: ArmGICv41DirectInjectionCapabilities
  ) -> ArmITSCommand? {
    guard itsCapabilities.deviceIDFits(device), itsCapabilities.eventIDFits(event),
      directCapabilities.vpeIdentifierFits(vpe)
    else { return nil }
    return armGICv41MoveVirtualInterruptCommand(device: device, event: event, vpe: vpe)
  }

  /// VMOVP validated against the machine's vPE width. `itsList` is carried
  /// exactly because VMOVP serialization differs between GICv4.1
  /// implementations; choosing it is composition policy.
  @_semantics("tarwin.context.any")
  public static func validatedMoveVirtualPE(
    vpe: UInt16, target: ArmGICITSTarget, sequence: UInt16, itsList: UInt16,
    doorbell: UInt32,
    itsCapabilities: ArmGICITSCapabilities,
    capabilities: ArmGICv41DirectInjectionCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.vpeIdentifierFits(vpe),
      armGICITSTargetMatches(target, capabilities: itsCapabilities)
    else { return nil }
    return armGICv41MoveVPECommand(
      vpe: vpe, target: target, sequence: sequence, itsList: itsList,
      doorbell: doorbell)
  }

  /// VSYNC validated against the machine's vPE width.
  @_semantics("tarwin.context.any")
  public static func validatedVirtualSynchronize(
    vpe: UInt16, capabilities: ArmGICv41DirectInjectionCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.vpeIdentifierFits(vpe) else { return nil }
    return armGICv41SynchronizeCommand(vpe: vpe)
  }

  /// VINVALL validated against the machine's vPE width.
  @_semantics("tarwin.context.any")
  public static func validatedInvalidateVirtualAll(
    vpe: UInt16, capabilities: ArmGICv41DirectInjectionCapabilities
  ) -> ArmITSCommand? {
    guard capabilities.vpeIdentifierFits(vpe) else { return nil }
    return armGICv41InvalidateAllCommand(vpe: vpe)
  }
}

// MARK: - Bounded command batches

/// A fixed-capacity physical ITS command batch. Publication is transactional:
/// either every live command becomes visible to the ITS in order, or none
/// does. Four commands cover the architecture composition's longest bounded
/// sequence (device/collection/event construction followed by the matching
/// synchronization, and the direct-injection command/VSYNC pairs) without
/// allocation on interrupt-management paths.
///
/// The batch does not impose one completion discipline. Physical translation
/// sequences complete through SYNC and GICv4.1 virtual sequences through
/// VSYNC; `endsInSynchronize` is machine-readable evidence for composition
/// policy, not a constraint on what may be queued.
public struct ArmGICITSCommandBatch: Equatable, Sendable {
  public static let capacity: UInt8 = 4

  private var commands: InlineArray<4, ArmITSCommand>
  public private(set) var count: UInt8

  @_semantics("tarwin.context.any")
  public init() {
    commands = InlineArray(repeating: ArmITSCommand())
    count = 0
  }

  /// Append one command in publication order. False means the fixed capacity
  /// is full; that is a caller construction error rather than queue
  /// backpressure because these sequences are statically bounded.
  @_semantics("tarwin.context.any")
  public mutating func append(_ command: ArmITSCommand) -> Bool {
    guard count < Self.capacity else { return false }
    commands[Int(count)] = command
    count += 1
    return true
  }

  /// One live command, or nil outside the publication prefix. Unused capacity
  /// is not a command and is never copied to the queue.
  @_semantics("tarwin.context.any")
  public func command(at index: Int) -> ArmITSCommand? {
    guard index >= 0, index < Int(count) else { return nil }
    return commands[index]
  }

  /// Whether the final live command is one of the architecture's two command
  /// completion markers: physical SYNC or GICv4.1 VSYNC.
  @_semantics("tarwin.context.any")
  public var endsInSynchronize: Bool {
    guard count != 0, let last = command(at: Int(count) - 1) else { return false }
    let opcode = last.word0 & 0xff
    return opcode == ArmITSCommandOpcode.synchronize.rawValue
      || opcode == ArmITSCommandOpcode.virtualSynchronize.rawValue
  }

  /// Batches compare only their live publication prefix. Bytes beyond `count`
  /// are unused capacity, not input consumed by the ITS.
  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    guard left.count == right.count else { return false }
    for index in 0..<Int(left.count) {
      if left.commands[index] != right.commands[index] { return false }
    }
    return true
  }
}

extension ArmGICITSCommandBatch {
  /// Construct the complete creation sequence for one physical MSI route:
  /// valid MAPD, valid MAPC, MAPTI and SYNC for the collection's target.
  /// MAPD and MAPC precede the dependent MAPTI; SYNC is last. Device, event and
  /// collection widths and the ITS target form are validated before the
  /// batch exists, so nil means no partial command sequence was created.
  /// The SYNC target is deliberately the same target written by MAPC: passing
  /// an independent value here would let software prove completion of a
  /// different redistributor while believing this route was visible.
  ///
  /// The LPI property table's implemented-width proof and the collection's
  /// backing placement remain composition invariants. This constructor only
  /// makes the already bounded command ordering impossible to split or
  /// reorder before transactional publication.
  @_semantics("tarwin.context.any")
  public static func physicalMapping(
    device: UInt32, interruptTranslationTablePhysical: UInt64, entriesLog2: UInt8,
    collection: UInt16, target: ArmGICITSTarget,
    event: UInt32, physicalInterrupt: UInt32,
    capabilities: ArmGICITSCapabilities
  ) -> Self? {
    guard let mapDevice = ArmITSCommand.validatedMapDevice(
      device: device,
      interruptTranslationTablePhysical: interruptTranslationTablePhysical,
      entriesLog2: entriesLog2, valid: true, capabilities: capabilities),
      let mapCollection = ArmITSCommand.validatedMapCollection(
        collection: collection, target: target, valid: true, capabilities: capabilities),
      let mapEvent = ArmITSCommand.validatedMapEvent(
        device: device, event: event, physicalInterrupt: physicalInterrupt,
        collection: collection, capabilities: capabilities),
      let synchronize = ArmITSCommand.validatedSynchronize(
        target: target, capabilities: capabilities)
    else { return nil }
    var batch = Self()
    guard batch.append(mapDevice), batch.append(mapCollection),
      batch.append(mapEvent), batch.append(synchronize)
    else { return nil }
    return batch
  }

  /// Construct MOVI followed by SYNC for the redistributor target of the new
  /// collection. The collection operand and target operand are separate
  /// because MOVI names only the collection while SYNC names a redistributor;
  /// the caller must already know that the collection is mapped to that
  /// target. Keeping them adjacent in one transaction prevents the common
  /// split sequence in which MOVI is published but its completion proof is
  /// lost or accidentally targets the old CPU.
  @_semantics("tarwin.context.any")
  public static func physicalRetarget(
    device: UInt32, event: UInt32, collection: UInt16,
    synchronizationTarget target: ArmGICITSTarget,
    capabilities: ArmGICITSCapabilities
  ) -> Self? {
    guard let move = ArmITSCommand.validatedMoveInterrupt(
      device: device, event: event, collection: collection, capabilities: capabilities),
      let synchronize = ArmITSCommand.validatedSynchronize(
        target: target, capabilities: capabilities)
    else { return nil }
    var batch = Self()
    guard batch.append(move), batch.append(synchronize) else { return nil }
    return batch
  }

  /// Construct VMAPP and the VSYNC that completes it for `vpe`. VMAPP is
  /// not self-synchronizing; Tarwin therefore closes the vPE mapping
  /// interval before publishing dependent VMAPTI state as its own
  /// synchronized pair.
  ///
  /// Table memory, vPE allocation, vCPU residency and the decision whether
  /// the pending table is architecturally zeroed remain hypervisor
  /// composition invariants; this batch carries the exact validated command
  /// ordering only.
  @_semantics("tarwin.context.any")
  public static func directInjectionVPEMapping(
    vpe: UInt16, target: ArmGICITSTarget,
    pendingTable: UInt64, configurationTable: UInt64, tableBits: UInt8,
    doorbell: UInt32,
    allocate: Bool, pendingTableZeroed: Bool,
    itsCapabilities: ArmGICITSCapabilities,
    directCapabilities: ArmGICv41DirectInjectionCapabilities
  ) -> Self? {
    guard let mapVPE = ArmITSCommand.validatedMapVirtualPE(
      vpe: vpe, target: target, pendingTable: pendingTable,
      configurationTable: configurationTable, tableBits: tableBits,
      doorbell: doorbell, allocate: allocate,
      pendingTableZeroed: pendingTableZeroed,
      itsCapabilities: itsCapabilities, capabilities: directCapabilities),
      let synchronize = ArmITSCommand.validatedVirtualSynchronize(
        vpe: vpe, capabilities: directCapabilities)
    else { return nil }
    var batch = Self()
    guard batch.append(mapVPE), batch.append(synchronize) else { return nil }
    return batch
  }

  /// Construct VMAPTI and VSYNC for adding another directly injected route
  /// to an already mapped vPE. Completion of the pair, not merely queue
  /// acceptance, is the point at which composition may treat the translation
  /// as visible to the device.
  @_semantics("tarwin.context.any")
  public static func directInjectionRoute(
    device: UInt32, event: UInt32, vpe: UInt16, virtualInterrupt: UInt32,
    tableBits: UInt8,
    itsCapabilities: ArmGICITSCapabilities,
    directCapabilities: ArmGICv41DirectInjectionCapabilities
  ) -> Self? {
    guard let map = ArmITSCommand.validatedMapVirtualInterrupt(
      device: device, event: event, vpe: vpe, virtualInterrupt: virtualInterrupt,
      tableBits: tableBits,
      itsCapabilities: itsCapabilities, directCapabilities: directCapabilities),
      let synchronize = ArmITSCommand.validatedVirtualSynchronize(
        vpe: vpe, capabilities: directCapabilities)
    else { return nil }
    var batch = Self()
    guard batch.append(map), batch.append(synchronize) else { return nil }
    return batch
  }

  /// Construct VMOVI and VSYNC for moving one directly injected route to
  /// `vpe`. The virtual interrupt number is unchanged architecturally and is
  /// therefore not an input here; guest interrupt ownership and the decision
  /// that this move is the right serialization point remain composition
  /// policy.
  @_semantics("tarwin.context.any")
  public static func directInjectionMoveRoute(
    device: UInt32, event: UInt32, vpe: UInt16,
    itsCapabilities: ArmGICITSCapabilities,
    directCapabilities: ArmGICv41DirectInjectionCapabilities
  ) -> Self? {
    guard let move = ArmITSCommand.validatedMoveVirtualInterrupt(
      device: device, event: event, vpe: vpe,
      itsCapabilities: itsCapabilities, directCapabilities: directCapabilities),
      let synchronize = ArmITSCommand.validatedVirtualSynchronize(
        vpe: vpe, capabilities: directCapabilities)
    else { return nil }
    var batch = Self()
    guard batch.append(move), batch.append(synchronize) else { return nil }
    return batch
  }

  /// Construct DISCARD and VSYNC for removing one directly injected route.
  /// Device masking, bound-interrupt completion and guest-visible teardown
  /// ordering are deliberately outside this architecture primitive; once
  /// those proofs exist, the translation removal and the completion marker
  /// are one indivisible publication sequence.
  @_semantics("tarwin.context.any")
  public static func directInjectionDiscard(
    device: UInt32, event: UInt32, vpe: UInt16,
    itsCapabilities: ArmGICITSCapabilities,
    directCapabilities: ArmGICv41DirectInjectionCapabilities
  ) -> Self? {
    guard let discard = ArmITSCommand.validatedDiscard(
      device: device, event: event, capabilities: itsCapabilities),
      directCapabilities.vpeIdentifierFits(vpe),
      let synchronize = ArmITSCommand.validatedVirtualSynchronize(
        vpe: vpe, capabilities: directCapabilities)
    else { return nil }
    var batch = Self()
    guard batch.append(discard), batch.append(synchronize) else { return nil }
    return batch
  }

  /// Construct VMOVP and VSYNC for one vPE migration. `sequence` and
  /// `itsList` are exact architectural serialization operands rather than
  /// policy the command constructor may invent. Completion of the VSYNC is
  /// what closes the movement interval before the new residency value may be
  /// relied on.
  @_semantics("tarwin.context.any")
  public static func directInjectionMoveVPE(
    vpe: UInt16, target: ArmGICITSTarget, sequence: UInt16, itsList: UInt16,
    doorbell: UInt32,
    itsCapabilities: ArmGICITSCapabilities,
    directCapabilities: ArmGICv41DirectInjectionCapabilities
  ) -> Self? {
    guard let move = ArmITSCommand.validatedMoveVirtualPE(
      vpe: vpe, target: target, sequence: sequence, itsList: itsList,
      doorbell: doorbell,
      itsCapabilities: itsCapabilities, capabilities: directCapabilities),
      let synchronize = ArmITSCommand.validatedVirtualSynchronize(
        vpe: vpe, capabilities: directCapabilities)
    else { return nil }
    var batch = Self()
    guard batch.append(move), batch.append(synchronize) else { return nil }
    return batch
  }

  /// Construct VINVALL and VSYNC after wholesale replacement of one vPE's
  /// virtual LPI configuration. The invalidation is scoped by vPE, so the
  /// completion marker necessarily names the same identifier.
  @_semantics("tarwin.context.any")
  public static func directInjectionInvalidateAll(
    vpe: UInt16,
    directCapabilities: ArmGICv41DirectInjectionCapabilities
  ) -> Self? {
    guard let invalidate = ArmITSCommand.validatedInvalidateVirtualAll(
      vpe: vpe, capabilities: directCapabilities),
      let synchronize = ArmITSCommand.validatedVirtualSynchronize(
        vpe: vpe, capabilities: directCapabilities)
    else { return nil }
    var batch = Self()
    guard batch.append(invalidate), batch.append(synchronize) else { return nil }
    return batch
  }

  /// Construct VSGI and VSYNC for one virtual-SGI configuration or pending-
  /// bit clearing operation. CPU-interface GICv4.1 evidence is part of
  /// `capabilities`; an ITS that merely accepts the byte encoding is not
  /// enough to admit this sequence.
  @_semantics("tarwin.context.any")
  public static func directInjectionVirtualSGI(
    vpe: UInt16, configuration: ArmGICv41VirtualSGIConfiguration,
    clearPending: Bool,
    capabilities: ArmGICv41VirtualSGICapabilities
  ) -> Self? {
    guard let command = ArmITSCommand.validatedVirtualSGI(
      vpe: vpe, configuration: configuration, clearPending: clearPending,
      capabilities: capabilities),
      let synchronize = ArmITSCommand.validatedVirtualSynchronize(
        vpe: vpe, capabilities: capabilities.directInjection)
    else { return nil }
    var batch = Self()
    guard batch.append(command), batch.append(synchronize) else { return nil }
    return batch
  }

  /// Construct INVDB and VSYNC after changing state that can make a vPE's
  /// default-doorbell cache stale. The completion evidence is scoped to the
  /// same vPE; publication order is fixed and cannot be reordered by the
  /// caller.
  @_semantics("tarwin.context.any")
  public static func directInjectionInvalidateDoorbell(
    vpe: UInt16,
    directCapabilities: ArmGICv41DirectInjectionCapabilities
  ) -> Self? {
    guard let invalidate = ArmITSCommand.validatedInvalidateDoorbell(
      vpe: vpe, capabilities: directCapabilities),
      let synchronize = ArmITSCommand.validatedVirtualSynchronize(
        vpe: vpe, capabilities: directCapabilities)
    else { return nil }
    var batch = Self()
    guard batch.append(invalidate), batch.append(synchronize) else { return nil }
    return batch
  }
}

// MARK: - Command queue offsets

/// Encode a GITS_CWRITER write placing the tail at a whole-command byte
/// offset. The architectural field stores the offset in bits [19:5] with the
/// low five bits zero because commands are 32 bytes; bit 0 is the Retry flag
/// the ITS reports on a backed-off read, never something software writes
/// into an advancing tail.
@_semantics("tarwin.context.any")
public func armGICITSCommandWriterValue(byteOffset: UInt32, queueBytes: UInt32) -> UInt64? {
  guard queueBytes >= 32, queueBytes & 31 == 0, queueBytes <= 256 * 4096,
    byteOffset & 31 == 0, byteOffset < queueBytes
  else { return nil }
  return UInt64(byteOffset)
}

/// Decode GITS_CREADR. Bit 0 is the Stalled report flag; the byte offset
/// occupies bits [19:5]. A reserved upper bit or a non-command-aligned low
/// nibble makes the value unusable fail-closed because an implementation
/// error report must never be mistaken for forward progress.
@_semantics("tarwin.context.any")
public func armGICITSCommandReaderValue(_ raw: UInt64) -> (byteOffset: UInt32, stalled: Bool)? {
  guard (raw & ~UInt64(0xf_ffff)) == 0, (raw & 0x1e) == 0 else { return nil }
  return (UInt32(raw & 0x000f_ffe0), raw & 1 != 0)
}

/// Advance one command-queue byte offset by one 32-byte entry with wrap at
/// the queue end. Returns nil for a malformed queue shape or a misaligned
/// offset rather than silently corrupting the ring arithmetic.
@_semantics("tarwin.context.any")
public func armGICITSCommandQueueAdvance(byteOffset: UInt32, queueBytes: UInt32) -> UInt32? {
  guard queueBytes >= 32, queueBytes & 31 == 0, byteOffset & 31 == 0,
    byteOffset < queueBytes
  else { return nil }
  let next = byteOffset + 32
  return next == queueBytes ? 0 : next
}

/// Free command bytes between a writer tail and reader head of the circular
/// queue. A queue whose writer equals its reader is architecturally empty,
/// so usable capacity is the whole queue minus one entry; the composition
/// enforces that backpressure before writing and this helper only computes
/// exact distances.
@_semantics("tarwin.context.any")
public func armGICITSCommandQueueFreeBytes(
  writer: UInt32, reader: UInt32, queueBytes: UInt32
) -> UInt32? {
  guard queueBytes >= 32, queueBytes & 31 == 0,
    writer & 31 == 0, writer < queueBytes,
    reader & 31 == 0, reader < queueBytes
  else { return nil }
  if reader > writer { return reader - writer - 32 }
  return queueBytes - writer + reader - 32
}

/// Preflight one bounded batch against the circular queue and return the
/// writer offset after its final command. Nil means the batch is empty or
/// over fixed capacity, either register offset is malformed, or free space is
/// insufficient. Performing this calculation before the first queue-memory
/// write is what makes publication all-or-none: memory writes alone are not
/// visible to the ITS because only the final GITS_CWRITER update commits the
/// batch.
@_semantics("tarwin.context.any")
public func armGICITSCommandQueueBatchWriter(
  writer: UInt32, reader: UInt32, queueBytes: UInt32, commandCount: UInt8
) -> UInt32? {
  guard commandCount != 0, commandCount <= ArmGICITSCommandBatch.capacity,
    let free = armGICITSCommandQueueFreeBytes(
      writer: writer, reader: reader, queueBytes: queueBytes),
    free >= UInt32(commandCount) * UInt32(ArmITSCommand.byteCount)
  else { return nil }
  var tail = writer
  var remaining = commandCount
  while remaining != 0 {
    guard let next = armGICITSCommandQueueAdvance(byteOffset: tail, queueBytes: queueBytes)
    else { return nil }
    tail = next
    remaining -= 1
  }
  return tail
}

// MARK: - Table read-back

/// Decoded read-back of one GITS_BASER<n>. The composition sizes its table
/// walks from these facts after writing — implementations may round the
/// entry size up — never from the values it wrote.
public struct ArmGICITSTableBaseReadback: Equatable, Sendable {
  public let valid: Bool
  public let indirect: Bool
  public let type: UInt64
  public let entrySize: UInt8
  public let pageSize: ArmGICPageSize
  public let pages: UInt16
  public let physical: UInt64

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    valid = rawValue & (UInt64(1) << 63) != 0
    indirect = rawValue & (UInt64(1) << 62) != 0
    type = (rawValue >> 56) & 7
    entrySize = UInt8((rawValue >> 48) & 0x1f) + 1
    switch (rawValue >> 8) & 3 {
    case 0: pageSize = .page4K
    case 1: pageSize = .page16K
    case 2: pageSize = .page64K
    default: return nil
    }
    pages = UInt16(rawValue & 0xff) + 1
    // With 64 KiB pages the architectural encoding steals register bits
    // [15:12] — naturally zero in a 64 KiB-aligned address — for physical
    // bits [51:48]. With 4/16 KiB pages the address is limited to 48 bits in
    // register bits [47:12]; bits above bit 47 are other BASER fields and
    // must never be mistaken for address bits.
    if pageSize == .page64K {
      physical = (rawValue & 0x0000_ffff_ffff_0000) | ((rawValue >> 12) & 0xf) << 48
    } else {
      physical = rawValue & 0x0000_ffff_ffff_f000
    }
  }

  /// Whole bytes of table memory the register describes.
  @_semantics("tarwin.context.any")
  public var tableBytes: UInt64 { UInt64(pages) * pageSize.bytes }

  /// Number of entries the table holds at the read-back entry size, or nil
  /// when the read-back entry size exceeds the table itself — a malformed or
  /// hostile implementation, never a table Tarwin walks.
  @_semantics("tarwin.context.any")
  public var entryCount: UInt64? {
    let bytes = tableBytes
    let size = UInt64(entrySize)
    guard bytes >= size else { return nil }
    return bytes / size
  }
}

/// Number of device-table entries a flat table needs to cover every DeviceID
/// an ITS accepting `deviceIDBits` can receive. The composition compares the
/// allocation against the read-back `entryCount` and only then treats the
/// table as covering every representable device.
@_semantics("tarwin.context.any")
public func armGICITSDeviceTableEntries(deviceIDBits: UInt8) -> UInt64 {
  UInt64(1) << min(deviceIDBits, 32)
}
