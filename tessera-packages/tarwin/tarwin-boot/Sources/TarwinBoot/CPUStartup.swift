/// The standardized transport selected by the architecture implementation.
/// x64 has two spec-permitted transports; inventory alone does not choose one.
public enum CPUStartupTransport: Equatable, Sendable {
  case psciCPUOn
  case x64InitSipiSipi
  case x64AcpiWakeupMailbox
  case sbiHartStart

  func supports(_ family: ProcessorFamily) -> Bool {
    switch (self, family) {
    case (.psciCPUOn, .arm64), (.x64InitSipiSipi, .x64), (.x64AcpiWakeupMailbox, .x64),
      (.sbiHartStart, .rv64):
      return true
    default: return false
    }
  }
}

/// A security feature named by Tarwin §6.7 for secondary-CPU startup.
public enum CPUStartupSecurityFeature: UInt8 {
  case pan = 0
  case bti = 1
  case pacKeys = 2
  case cet = 3
  case zicfiss = 4
  case zicfilp = 5
  case smep = 6
  case smap = 7
  case umip = 8

  fileprivate var bit: UInt32 { UInt32(1) << UInt32(rawValue) }
}

/// A small, non-allocating set of security features reported by one CPU's
/// architecture entry code. This is software evidence, not a wire encoding.
public struct CPUStartupSecurityFeatureSet: Equatable, Sendable {
  /// Bitmask over `CPUStartupSecurityFeature` raw values. Read-only to
  /// callers; mutation happens only through `insert`.
  public private(set) var rawValue: UInt32 = 0

  /// An empty report: no security feature evidence yet.
  public init() {}

  /// Add one feature to the report. Insertion is idempotent; evidence does
  /// not count how many times a feature was reported.
  public mutating func insert(_ feature: CPUStartupSecurityFeature) {
    rawValue |= feature.bit
  }

  /// Whether the report carries evidence of one feature.
  public func contains(_ feature: CPUStartupSecurityFeature) -> Bool {
    rawValue & feature.bit != 0
  }

  /// The feature evidence §6.7 requires before ordinary kernel code runs on
  /// a CPU of this architecture. Tarwin does not support a CPU that cannot
  /// provide the architecture's mandatory security features.
  public static func required(for family: ProcessorFamily) -> Self {
    var features = Self()
    switch family {
    case .arm64:
      features.insert(.pan)
      features.insert(.bti)
      features.insert(.pacKeys)
    case .x64:
      features.insert(.cet)
      features.insert(.smep)
      features.insert(.smap)
      features.insert(.umip)
    case .rv64:
      features.insert(.zicfiss)
      features.insert(.zicfilp)
    }
    return features
  }

  /// The required evidence this report does not carry.
  public func missingFeatures(required: Self) -> Self {
    var missing = Self()
    missing.rawValue = required.rawValue & ~rawValue
    return missing
  }

  /// Evidence outside the architecture's required report. Unknown or extra
  /// evidence is not interchangeable with the mandatory evidence.
  public func unexpectedFeatures(required: Self) -> Self {
    var unexpected = Self()
    unexpected.rawValue = rawValue & ~required.rawValue
    return unexpected
  }
}

/// A validated startup command for one non-boot CPU. Architecture code uses
/// the identities to encode its privileged PSCI, IPI/mailbox or SBI operation.
public struct CPUStartupRequest {
  /// Index into the immutable firmware processor inventory; also the
  /// processor's position in startup order.
  public let inventoryIndex: Int
  /// The architecture hardware identity inventory validated: MPIDR on
  /// arm64, x2APIC identifier on x64, hart ID on rv64.
  public let hardwareID: UInt64
  /// The ACPI processor UID when firmware supplied one; absent on pure
  /// device-tree machines.
  public let acpiUID: UInt32?

  /// Construct one startup token. Only `CPUStartupController.nextStartup`
  /// issues tokens the controller will later accept back; a caller-built
  /// copy names the same processor but the identity check is what binds it.
  public init(inventoryIndex: Int, hardwareID: UInt64, acpiUID: UInt32?) {
    self.inventoryIndex = inventoryIndex
    self.hardwareID = hardwareID
    self.acpiUID = acpiUID
  }
}

private func cpuStartupExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard let base, bytes >= 0 else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

/// The exact reason a firmware processor inventory cannot drive secondary
/// startup. Memory failures are validated locally before any firmware record
/// is trusted; identity failures name the inventory entry that fails closed.
public enum CPUStartupAdmissionFailure: Error, Equatable {
  case unsupportedTransport
  case emptyInventory
  case inventoryExceedsTarwinLimit
  case stateScratchTooSmall(required: Int, provided: Int)
  case inventoryExceedsAddressSpace
  case invalidInventoryMemory
  case invalidStateMemory
  case inventoryStateOverlap
  case misalignedInventory
  case malformedHardwareID(inventoryIndex: Int, hardwareID: UInt64)
  case duplicateProcessorHardwareID(inventoryIndex: Int, hardwareID: UInt64)
  case duplicateProcessorACPIUID(inventoryIndex: Int, acpiUID: UInt32)
  case bootProcessorAbsent(hardwareID: UInt64)
}

/// The exact refusal of one startup state transition. The request token is
/// checked before its state, and the one-shot state is checked before the
/// feature evidence so a repeated or out-of-order report cannot be mistaken
/// for bad security evidence.
public enum CPUStartupTransitionFailure: Error, Equatable {
  case unknownInventoryIndex(Int)
  case processorIdentityMismatch(inventoryIndex: Int)
  case startupNotIssued(inventoryIndex: Int)
  case securityEvidenceMismatch(
    missing: CPUStartupSecurityFeatureSet, unexpected: CPUStartupSecurityFeatureSet)
  case securityEvidenceAlreadyPublished(inventoryIndex: Int)
  case securityEvidenceNotReady(inventoryIndex: Int)
  case kernelAlreadyEntered(inventoryIndex: Int)
  case startupEvidenceCorrupted(inventoryIndex: Int)
}

/// Whether a published processor is the boot processor or a secondary.
public enum CPUPublicationRole: UInt8, Sendable {
  case boot
  case secondary
}

/// One immutable processor identity published to the kernel after the CPU has
/// entered through the security-first startup path. The inventory index is
/// publication order as well as firmware order.
public struct PublishedCPU: Equatable, Sendable {
  /// Index into the immutable firmware inventory; publication order as
  /// well as firmware order.
  public let inventoryIndex: Int
  /// The architecture hardware identity inventory validated.
  public let hardwareID: UInt64
  /// The ACPI processor UID when firmware supplied one.
  public let acpiUID: UInt32?
  /// Whether this entry is the boot processor or a started secondary.
  public let role: CPUPublicationRole

  /// Record one published processor identity. Kernel publication writes
  /// these; direct construction carries no startup evidence of its own.
  public init(
    inventoryIndex: Int, hardwareID: UInt64, acpiUID: UInt32?, role: CPUPublicationRole
  ) {
    self.inventoryIndex = inventoryIndex
    self.hardwareID = hardwareID
    self.acpiUID = acpiUID
    self.role = role
  }
}

/// The exact reason kernel CPU publication cannot occur. No publication entry
/// is written until scratch, memory ownership and every secondary's terminal
/// startup state have all been validated.
public enum CPUPublicationFailure: Error, Equatable {
  case scratchTooSmall(required: Int, provided: Int)
  case invalidScratchMemory
  case misalignedScratch
  case scratchOverlapsInventory
  case scratchOverlapsStartupState
  case secondaryNotEntered(inventoryIndex: Int, hardwareID: UInt64)
  case startupEvidenceCorrupted(inventoryIndex: Int)
}

/// Identity of the immutable inventory, mutable state memory and startup
/// shape backing one controller inside a boot composition. External callers
/// can copy a controller value and share the proof, but constructing a
/// replacement over the same or different memory never manufactures it.
struct CPUStartupCompositionMemoryIdentity: Equatable {
  var inventoryMemory: Range<UInt>?
  var stateMemory: Range<UInt>?
  var family: ProcessorFamily
  var transport: CPUStartupTransport
  var bootHardwareID: UInt64
}

/// Validated secondary-CPU startup order and security-first admission state.
///
/// The controller does not issue a PSCI call, x64 IPI/mailbox write or SBI
/// call; those privileged transports belong to architecture code. It validates
/// the immutable firmware inventory, emits every non-boot CPU exactly once in
/// inventory order, and enforces the software transition started → security
/// features ready → kernel entered. The secondary entry trampoline must enable
/// the architecture's required security features before reporting readiness;
/// reporting readiness is evidence that those instructions have already run.
/// `states` is private caller-owned storage, one byte per inventory entry, and
/// must remain disjoint from the inventory for the controller's lifetime.
public struct CPUStartupController {
  private let processors: UnsafeBufferPointer<FirmwareProcessor>
  private let states: UnsafeMutableBufferPointer<UInt8>
  /// The processor architecture this controller drives.
  public let family: ProcessorFamily
  /// The standardized startup transport architecture code selected; the
  /// controller validates that it supports `family` but never issues it.
  public let transport: CPUStartupTransport
  /// The exact feature evidence every secondary must publish before kernel
  /// entry, derived from `family` at admission.
  public let requiredSecurityFeatures: CPUStartupSecurityFeatureSet
  /// Inventory index of the boot processor, which is never issued for
  /// startup and publishes as `.boot`.
  public let bootIndex: Int
  /// Firmware hardware identifier of the boot processor the controller was
  /// admitted over. It is immutable inventory evidence, not a caller-selected
  /// startup target.
  public var bootHardwareID: UInt64 { processors[bootIndex].hardwareID }
  /// Count of startup tokens issued so far; equals the number of
  /// secondaries the architecture has been asked to start.
  public private(set) var issued = 0
  private var scan = 0
  /// Proof that the controller was admitted through the boot composition
  /// after the composition proved its mutable state memory disjoint from the
  /// immutable boot artifacts that memory could otherwise destroy. It is
  /// internal rather than public evidence: callers may copy the controller
  /// value, but only composition admission can admit the proof into it.
  var compositionAdmissionIdentity: CPUStartupCompositionMemoryIdentity?
  /// Proof written by the one composition drive that consumed this controller.
  /// It is internal rather than public evidence: callers may copy the
  /// controller value, but only the composition transition can admit the
  /// proof into a controller it drives.
  var compositionDriveIdentity: CPUStartupCompositionMemoryIdentity?

  public var processorCount: Int { processors.count }
  public var issueComplete: Bool { scan == processors.count }

  /// The virtual-memory extent of the controller's immutable inventory,
  /// or nothing when its pointer arithmetic is not representable. Admission
  /// already proves representability, so an admitted controller always
  /// answers; the optional form keeps the evidence total rather than
  /// trapping. These addresses are used only for overlap refusal; they
  /// never confer ownership.
  public var inventoryMemory: Range<UInt>? {
    cpuStartupExtent(
      UnsafeRawPointer(processors.baseAddress),
      processors.count * MemoryLayout<FirmwareProcessor>.stride)
  }

  /// The virtual-memory extent of the controller's mutable startup-state
  /// scratch, or nothing when its pointer arithmetic is not representable.
  /// Boot composition binds this extent against immutable boot evidence
  /// before any transition it drives or publishes: startup-state writes
  /// must never destroy the handoff, memory-map, memory-inventory or
  /// processor-inventory evidence the machine is being driven over.
  public var stateMemory: Range<UInt>? {
    cpuStartupExtent(
      UnsafeRawPointer(states.baseAddress),
      states.count * MemoryLayout<UInt8>.stride)
  }

  /// True when one immutable inventory index carries exactly the hardware
  /// and ACPI identities presented by a caller. Composition uses this to
  /// bind publication to inventory evidence without copying the inventory.
  public func inventoryEntryMatches(
    _ inventoryIndex: Int, hardwareID: UInt64, acpiUID: UInt32?
  ) -> Bool {
    guard inventoryIndex >= 0, inventoryIndex < processors.count else { return false }
    let processor = processors[inventoryIndex]
    return processor.hardwareID == hardwareID && processor.acpiUID == acpiUID
  }

  private static func validateInventory(
    family: ProcessorFamily, transport: CPUStartupTransport,
    processors: UnsafeBufferPointer<FirmwareProcessor>,
    states: UnsafeMutableBufferPointer<UInt8>, bootHardwareID: UInt64
  ) -> Result<Int, CPUStartupAdmissionFailure> {
    guard transport.supports(family) else { return .failure(.unsupportedTransport) }
    guard processors.count > 0 else { return .failure(.emptyInventory) }
    guard processors.count <= Int.max / MemoryLayout<FirmwareProcessor>.stride else {
      return .failure(.inventoryExceedsAddressSpace)
    }
    guard processors.count <= FirmwareProcessor.maximumCount else {
      return .failure(.inventoryExceedsTarwinLimit)
    }
    guard states.count >= processors.count else {
      return .failure(.stateScratchTooSmall(required: processors.count, provided: states.count))
    }
    guard let processorMemory = cpuStartupExtent(
      UnsafeRawPointer(processors.baseAddress),
      processors.count * MemoryLayout<FirmwareProcessor>.stride)
    else { return .failure(.invalidInventoryMemory) }
    guard let stateMemory = cpuStartupExtent(
      UnsafeRawPointer(states.baseAddress),
      states.count * MemoryLayout<UInt8>.stride)
    else { return .failure(.invalidStateMemory) }
    guard !processorMemory.overlaps(stateMemory) else {
      return .failure(.inventoryStateOverlap)
    }
    guard let processorBase = processors.baseAddress,
      UInt(bitPattern: processorBase) % UInt(MemoryLayout<FirmwareProcessor>.alignment) == 0
    else { return .failure(.misalignedInventory) }

    // Validation must stay proportional at the section 32 processor
    // ceiling. The immutable inventory cannot carry parser links and the
    // state scratch is only one byte per CPU, so duplicate detection uses
    // this fixed 16,384-slot open-addressed index: at most two keys (the
    // hardware identity and ACPI UID) are inserted for each of at most
    // 4,096 processors, keeping the table at most half full. A slot carries
    // the inventory index plus the key namespace, and every hit is confirmed
    // against the inventory because equal hashes are not duplicate evidence.
    var duplicateSlots = InlineArray<16384, UInt16>(repeating: 0)
    func duplicateProbe(_ key: UInt64, tag: UInt16, inventoryIndex: Int) -> Bool {
      var probe = Int(processorIdentityProbeHash(key, tag: tag) & 16_383)
      while true {
        let stored = duplicateSlots[probe]
        if stored == 0 {
          duplicateSlots[probe] = processorIdentitySlotValue(inventoryIndex: inventoryIndex, tag: tag)
          return false
        }
        let other = processorIdentitySlotInventoryIndex(stored)
        if processorIdentitySlotTag(stored) == tag {
          if tag == processorIdentityHardwareTag {
            if processors[other].hardwareID == key { return true }
          } else if processors[other].acpiUID == UInt32(key) {
            return true
          }
        }
        probe = probe + 1 == 16_384 ? 0 : probe + 1
      }
    }

    var boot: Int?
    for i in processors.indices {
      let processor = processors[i]
      let validHardwareID: Bool
      switch family {
      case .arm64: validHardwareID = processor.hardwareID & ~UInt64(0xff00_ffffff) == 0
      case .x64: validHardwareID = processor.hardwareID < UInt32.max
      case .rv64: validHardwareID = processor.hardwareID != .max
      }
      guard validHardwareID else {
        return .failure(
          .malformedHardwareID(inventoryIndex: i, hardwareID: processor.hardwareID))
      }
      if duplicateProbe(processor.hardwareID, tag: processorIdentityHardwareTag, inventoryIndex: i) {
        return .failure(
          .duplicateProcessorHardwareID(inventoryIndex: i, hardwareID: processor.hardwareID))
      }
      if let uid = processor.acpiUID, duplicateProbe(UInt64(uid), tag: processorIdentityACPIUIDTag, inventoryIndex: i) {
        return .failure(.duplicateProcessorACPIUID(inventoryIndex: i, acpiUID: uid))
      }
      if processor.hardwareID == bootHardwareID { boot = i }
    }
    guard let boot else { return .failure(.bootProcessorAbsent(hardwareID: bootHardwareID)) }
    return .success(boot)
  }

  private init(
    validatedFamily family: ProcessorFamily, transport: CPUStartupTransport,
    processors: UnsafeBufferPointer<FirmwareProcessor>,
    states: UnsafeMutableBufferPointer<UInt8>, bootIndex boot: Int
  ) {
    for i in 0..<processors.count { states[i] = 0 }
    self.processors = processors
    self.states = states
    self.family = family
    self.transport = transport
    requiredSecurityFeatures = .required(for: family)
    bootIndex = boot
  }

  /// Validate an immutable firmware inventory and caller-owned state
  /// scratch into a startup controller, or fail without evidence. Every
  /// entry must carry a well-formed unique hardware identity and ACPI UID,
  /// the boot processor must be present, and the two buffers must be
  /// representable, aligned and disjoint. `states` is zeroed on success and
  /// borrowed for the controller's lifetime; use `admit` when the exact
  /// refusal must be preserved.
  public init?(
    family: ProcessorFamily, transport: CPUStartupTransport,
    processors: UnsafeBufferPointer<FirmwareProcessor>,
    states: UnsafeMutableBufferPointer<UInt8>, bootHardwareID: UInt64
  ) {
    guard case .success(let boot) = Self.validateInventory(
      family: family, transport: transport, processors: processors, states: states,
      bootHardwareID: bootHardwareID)
    else { return nil }
    self.init(
      validatedFamily: family, transport: transport, processors: processors, states: states,
      bootIndex: boot)
  }

  /// Admission with exact public failure evidence. This validates the
  /// controller itself; it does not know the composition's immutable boot
  /// artifacts, so controllers used for machine startup or publication must
  /// come from `EarlyBootComposition.admitStartupController`, which performs
  /// that overlap proof before this initializer writes state. The optional
  /// initializer remains for callers that already collapse every refusal into
  /// a terminal bad-boot path.
  public static func admit(
    family: ProcessorFamily, transport: CPUStartupTransport,
    processors: UnsafeBufferPointer<FirmwareProcessor>,
    states: UnsafeMutableBufferPointer<UInt8>, bootHardwareID: UInt64
  ) -> Result<Self, CPUStartupAdmissionFailure> {
    switch validateInventory(
      family: family, transport: transport, processors: processors, states: states,
      bootHardwareID: bootHardwareID)
    {
    case .success(let boot):
      return .success(Self(
        validatedFamily: family, transport: transport, processors: processors, states: states,
        bootIndex: boot))
    case .failure(let failure): return .failure(failure)
    }
  }

  /// Issue the next secondary in immutable inventory order. Nil means no
  /// validated secondary remains; `issueComplete` distinguishes completion
  /// from a not-yet-drained controller.
  public mutating func nextStartup() -> CPUStartupRequest? {
    while scan < processors.count {
      let index = scan
      scan += 1
      if index == bootIndex { continue }
      guard states[index] == 0 else { return nil }
      states[index] = 1
      issued += 1
      let processor = processors[index]
      return CPUStartupRequest(
        inventoryIndex: index, hardwareID: processor.hardwareID, acpiUID: processor.acpiUID)
    }
    return nil
  }

  private func transitionRequestFailure(
    _ request: CPUStartupRequest
  ) -> CPUStartupTransitionFailure? {
    guard request.inventoryIndex >= 0, request.inventoryIndex < processors.count else {
      return .unknownInventoryIndex(request.inventoryIndex)
    }
    guard processors[request.inventoryIndex].hardwareID == request.hardwareID,
      processors[request.inventoryIndex].acpiUID == request.acpiUID
    else { return .processorIdentityMismatch(inventoryIndex: request.inventoryIndex) }
    return nil
  }

  /// Publish that the started CPU has already enabled its required security
  /// features, preserving the exact refusal when publication cannot occur.
  public mutating func admitSecurityFeatures(
    _ request: CPUStartupRequest, features: CPUStartupSecurityFeatureSet
  ) -> Result<Void, CPUStartupTransitionFailure> {
    if let failure = transitionRequestFailure(request) { return .failure(failure) }
    let index = request.inventoryIndex
    switch states[index] {
    case 0: return .failure(.startupNotIssued(inventoryIndex: index))
    case 1: break
    case 2: return .failure(.securityEvidenceAlreadyPublished(inventoryIndex: index))
    case 3: return .failure(.kernelAlreadyEntered(inventoryIndex: index))
    default: return .failure(.startupEvidenceCorrupted(inventoryIndex: index))
    }
    let missing = features.missingFeatures(required: requiredSecurityFeatures)
    let unexpected = features.unexpectedFeatures(required: requiredSecurityFeatures)
    guard missing.rawValue == 0, unexpected.rawValue == 0 else {
      return .failure(.securityEvidenceMismatch(missing: missing, unexpected: unexpected))
    }
    states[index] = 2
    return .success(())
  }

  /// Publish that the started CPU has already enabled its required security
  /// features. Incomplete or incorrect evidence leaves the CPU outside the
  /// kernel; valid evidence is consumed by this one-shot transition.
  public mutating func securityFeaturesReady(
    _ request: CPUStartupRequest, features: CPUStartupSecurityFeatureSet
  ) -> Bool {
    if case .success = admitSecurityFeatures(request, features: features) { return true }
    return false
  }

  /// Admit the CPU to ordinary kernel code only after its security-ready
  /// transition, preserving the exact refusal when ordering is violated.
  public mutating func admitKernelEntry(
    _ request: CPUStartupRequest
  ) -> Result<Void, CPUStartupTransitionFailure> {
    if let failure = transitionRequestFailure(request) { return .failure(failure) }
    let index = request.inventoryIndex
    switch states[index] {
    case 0: return .failure(.startupNotIssued(inventoryIndex: index))
    case 1: return .failure(.securityEvidenceNotReady(inventoryIndex: index))
    case 2:
      states[index] = 3
      return .success(())
    case 3: return .failure(.kernelAlreadyEntered(inventoryIndex: index))
    default: return .failure(.startupEvidenceCorrupted(inventoryIndex: index))
    }
  }

  /// Admit the CPU to ordinary kernel code only after its security-ready
  /// transition. This does not represent scheduler admission.
  public mutating func enterKernel(_ request: CPUStartupRequest) -> Bool {
    if case .success = admitKernelEntry(request) { return true }
    return false
  }

  /// True only when every firmware-enabled secondary has entered the kernel.
  /// A single-processor inventory satisfies this before any startup request.
  public func allSecondaryKernelsEntered() -> Bool {
    for i in processors.indices where i != bootIndex && states[i] != 3 { return false }
    return true
  }

  /// Publish the complete CPU population in immutable firmware order for
  /// scheduler admission. Publication is all-or-nothing: it writes nothing
  /// unless caller-owned output is disjoint, large enough and every secondary
  /// has already completed security-first kernel entry. The boot processor is
  /// published as `.boot`; architectural entry code is responsible for having
  /// enabled its mandatory features before the first kernel call.
  public func publishKernelEnteredCPUs(
    into publication: UnsafeMutableBufferPointer<PublishedCPU>
  ) -> Result<Int, CPUPublicationFailure> {
    guard publication.count >= processors.count else {
      return .failure(.scratchTooSmall(required: processors.count, provided: publication.count))
    }
    guard let publicationBase = publication.baseAddress else {
      return .failure(.invalidScratchMemory)
    }
    guard UInt(bitPattern: publicationBase) % UInt(MemoryLayout<PublishedCPU>.alignment) == 0
    else { return .failure(.misalignedScratch) }
    guard let publicationMemory = cpuStartupExtent(
      UnsafeRawPointer(publicationBase),
      processors.count * MemoryLayout<PublishedCPU>.stride)
    else { return .failure(.invalidScratchMemory) }
    guard let processorMemory = cpuStartupExtent(
      UnsafeRawPointer(processors.baseAddress),
      processors.count * MemoryLayout<FirmwareProcessor>.stride),
      let stateMemory = cpuStartupExtent(
        UnsafeRawPointer(states.baseAddress), processors.count * MemoryLayout<UInt8>.stride)
    else { return .failure(.startupEvidenceCorrupted(inventoryIndex: 0)) }
    guard !publicationMemory.overlaps(processorMemory) else {
      return .failure(.scratchOverlapsInventory)
    }
    guard !publicationMemory.overlaps(stateMemory) else {
      return .failure(.scratchOverlapsStartupState)
    }

    for i in processors.indices where i != bootIndex {
      // A state can leave zero only after the one-shot issuer has passed this
      // inventory entry. Preloaded or otherwise unissued nonzero evidence is
      // corruption, never proof that the CPU started.
      if scan <= i {
        if states[i] == 0 {
          return .failure(
            .secondaryNotEntered(inventoryIndex: i, hardwareID: processors[i].hardwareID))
        }
        return .failure(.startupEvidenceCorrupted(inventoryIndex: i))
      }
      switch states[i] {
      case 0, 1, 2:
        return .failure(
          .secondaryNotEntered(inventoryIndex: i, hardwareID: processors[i].hardwareID))
      case 3: break
      default: return .failure(.startupEvidenceCorrupted(inventoryIndex: i))
      }
    }
    for i in processors.indices {
      let processor = processors[i]
      publication[i] = PublishedCPU(
        inventoryIndex: i, hardwareID: processor.hardwareID, acpiUID: processor.acpiUID,
        role: i == bootIndex ? .boot : .secondary)
    }
    return .success(processors.count)
  }
}
