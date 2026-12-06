// §24.4 live-migration machine admission. The data streams can move only a
// machine whose shape both hosts already agree they are moving. This file is
// the canonical admission boundary before key provisioning or confidential
// transport setup: the source offers one immutable machine plan and present
// CPU population, the destination proves architecture/feature/configuration
// compatibility before answering, and the machine identity digest binds the
// admitted machine into the attempt transcript of MigrationKeyProvisioning.
//
// The opaque creation configuration is deliberate. tvmm's portable migration
// layer cannot know every host machine composer option — firmware selection,
// physical memory apertures, device backing identities and shared-storage
// placement among them — but those facts are still machine identity. The
// monitor's composer owns their meaning; this layer carries one bounded exact
// byte string so unlike creation configurations can never collapse into the
// same migration offer. Mutable runtime facts are not in the identity.

public enum MigrationMachineAdmissionError: Error, Equatable, Sendable {
  /// The byte string ended before the complete fixed header or declared
  /// configuration bytes.
  case truncated
  /// Magic, arithmetic, reserved fields, topology, memory shape or the
  /// exact-length boundary failed validation.
  case malformed
  /// The offer or answer names a nonzero revision other than one.
  case unsupportedVersion
  /// Bytes followed an otherwise complete offer or answer.
  case trailingBytes
  /// A second answer arrived for a source admission that was already decided.
  case duplicateAnswer
  /// The answer's machine identity is not the outstanding offer's identity.
  case wrongMachine
}

/// The destination's admission verdict. A refusal is deliberately coarse:
/// detailed machine configuration belongs to operator diagnostics on the
/// host control plane, while the wire answer needs only the exact ownership
/// fact of whether this destination can install the offered machine.
public enum MigrationMachineAdmissionDecision: UInt8, Equatable, Sendable {
  case accepted = 1
  case unsupportedStateRevision = 2
  case incompatibleArchitecture = 3
  case insufficientCpuFeatures = 4
  case machineRefused = 5
}

/// The destination-independent machine plan one migration moves. Geometry is
/// the guest-visible rectangular topology, not host topology evidence:
/// host CPU counts and host rectangles can differ between source and
/// destination provided both compose this exact guest topology. `presentCpus`
/// is the stopped machine's current population after hot-plug; it is part of
/// the transfer shape but not of machine identity. `configuration` is the
/// monitor's immutable opaque machine-creation description.
public struct MigrationMachinePlan: Equatable, Sendable {
  public static let stateRevision: UInt16 = 1
  public static let configurationByteLimit = 16 * 1024

  public let architecture: MachineCpuArchitecture
  public let memoryBytes: UInt64
  public let pageShift: UInt8
  public let sockets: Int
  public let coresPerSocket: Int
  public let threadsPerCore: Int
  /// vCPUs present in the stopped machine, including every hot-added CPU.
  public let presentCpus: Int
  /// The exact guest-visible processor feature mask the machine was created
  /// with. A destination host must offer every bit; the recreated guest mask
  /// remains this exact mask rather than widening to unrelated host bits.
  public let featureMask: UInt64
  public let requiredDevices: UInt64
  /// Machine-state record format revision. Revision one is the CPU/device
  /// payload contract of MigrationStateWire; other nonzero revisions decode
  /// only so admission can refuse them explicitly.
  public let stateRevision: UInt16
  /// The monitor-owned opaque machine-creation description inside immutable
  /// machine identity.
  public let configuration: [UInt8]

  public var maximumCpus: Int { sockets * coresPerSocket * threadsPerCore }

  public init?(
    architecture: MachineCpuArchitecture,
    memoryBytes: UInt64,
    pageShift: UInt8,
    sockets: Int,
    coresPerSocket: Int,
    threadsPerCore: Int,
    presentCpus: Int,
    featureMask: UInt64,
    requiredDevices: UInt64,
    stateRevision: UInt16 = MigrationMachinePlan.stateRevision,
    configuration: [UInt8]
  ) {
    guard stateRevision != 0,
      let geometry = MachineCpuGeometry(
        sockets: sockets, coresPerSocket: coresPerSocket, threadsPerCore: threadsPerCore),
      MachineCpuTopology.representationValid(geometry, architecture: architecture),
      presentCpus > 0, presentCpus <= geometry.count,
      pageShift == 12 || pageShift == 14,
      memoryBytes != 0, memoryBytes & ((UInt64(1) << UInt64(pageShift)) - 1) == 0,
      configuration.count <= Self.configurationByteLimit
    else { return nil }

    // Constructing a topology here is validation only. Using the guest
    // rectangle as its own host rectangle proves representability and exact
    // identifier uniqueness without pretending anything about either host's
    // physical topology, which admission checks separately.
    guard
      let topology = MachineCpuTopology(
        architecture: architecture,
        hostCount: geometry.count,
        hostGeometry: geometry,
        hostCommonFeatures: featureMask,
        geometry: geometry,
        bootCount: presentCpus,
        selectedFeatures: featureMask),
      topology.identifiersAreUnique()
    else { return nil }

    self.architecture = architecture
    self.memoryBytes = memoryBytes
    self.pageShift = pageShift
    self.sockets = sockets
    self.coresPerSocket = coresPerSocket
    self.threadsPerCore = threadsPerCore
    self.presentCpus = presentCpus
    self.featureMask = featureMask
    self.requiredDevices = requiredDevices
    self.stateRevision = stateRevision
    self.configuration = configuration
  }

  /// The migration transfer shape implied by the stopped machine's current
  /// population. Revision mismatch produces nil rather than a transfer that
  /// would interpret state payloads under the wrong contract.
  public func makeSourceTransfer(epoch: UInt64) -> MigrationSourceTransfer? {
    guard stateRevision == Self.stateRevision else { return nil }
    return MigrationSourceTransfer(
      epoch: epoch, memoryBytes: memoryBytes, pageShift: pageShift,
      cpuCount: presentCpus, requiredDevices: requiredDevices)
  }

  public func makeDestinationTransfer(epoch: UInt64) -> MigrationDestinationTransfer? {
    guard stateRevision == Self.stateRevision else { return nil }
    return MigrationDestinationTransfer(
      epoch: epoch, memoryBytes: memoryBytes, pageShift: pageShift,
      cpuCount: presentCpus, requiredDevices: requiredDevices)
  }

  /// Canonical immutable machine-identity bytes. The present CPU population
  /// is deliberately absent: hot-plug changes the migration transfer shape,
  /// not which machine the operator is moving. Everything that changes guest
  /// creation semantics — architecture, memory size, maximum topology,
  /// feature mask, device shape and the monitor's opaque creation
  /// configuration — is inside the digest input.
  public func identityBytes() -> [UInt8] {
    var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x49]  // "TVMI"
    migrationAdmissionAppend(&bytes, 1, 2)
    migrationAdmissionAppend(&bytes, UInt64(stateRevision), 2)
    bytes.append(migrationAdmissionArchitectureCode(architecture))
    bytes.append(pageShift)
    migrationAdmissionAppend(&bytes, memoryBytes, 8)
    migrationAdmissionAppend(&bytes, UInt64(sockets), 2)
    migrationAdmissionAppend(&bytes, UInt64(coresPerSocket), 2)
    migrationAdmissionAppend(&bytes, UInt64(threadsPerCore), 2)
    migrationAdmissionAppend(&bytes, featureMask, 8)
    migrationAdmissionAppend(&bytes, requiredDevices, 8)
    migrationAdmissionAppend(&bytes, UInt64(configuration.count), 4)
    migrationAdmissionAppend(&bytes, 0, 4)
    bytes.append(contentsOf: configuration)
    return bytes
  }

  /// SHA-256 of the exact immutable machine identity encoding. This is the
  /// 32-byte machine identity supplied to MigrationAttemptContext; it is not
  /// a host name, path or mutable runtime description.
  public var machineIdentity: [UInt8] {
    TPM2SHA256.hash(identityBytes())
  }
}

private func migrationAdmissionAppend(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
  }
}

private func migrationAdmissionWord(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

private func migrationAdmissionArchitectureCode(_ architecture: MachineCpuArchitecture) -> UInt8 {
  switch architecture {
  case .aarch64: return 1
  case .x64: return 2
  case .rv64: return 3
  }
}

private func migrationAdmissionArchitecture(_ code: UInt8) -> MachineCpuArchitecture? {
  switch code {
  case 1: return .aarch64
  case 2: return .x64
  case 3: return .rv64
  default: return nil
  }
}

private func migrationAdmissionSameArchitecture(
  _ left: MachineCpuArchitecture, _ right: MachineCpuArchitecture
) -> Bool {
  migrationAdmissionArchitectureCode(left) == migrationAdmissionArchitectureCode(right)
}

/// One source machine's admission offer. The offer's canonical encoding
/// embeds the immutable machine identity encoding once, adds only the epoch
/// and present-population evidence around it, and is bounded by the plan's
/// fixed configuration limit. It is carried by Tessera's authenticated host
/// control channel, not inside the migration data stream.
public struct MigrationMachineOffer: Equatable, Sendable {
  public let epoch: UInt64
  public let plan: MigrationMachinePlan

  public init?(epoch: UInt64, plan: MigrationMachinePlan) {
    guard epoch != 0, epoch != .max else { return nil }
    self.epoch = epoch
    self.plan = plan
  }

  public var machineIdentity: [UInt8] { plan.machineIdentity }

  public static let fixedHeaderBytes = 68

  /// Canonical revision-1 offer bytes:
  ///
  /// - bytes 0...3: magic `TVMH`
  /// - bytes 4...5: offer revision 1
  /// - bytes 6...7: reserved zero
  /// - bytes 8...15: little-endian migration epoch
  /// - bytes 16...17: little-endian present CPU count
  /// - bytes 18...19: reserved zero
  /// - bytes 20...67: the fixed part of the embedded `TVMI` identity
  /// - then exactly the identity's declared opaque configuration bytes.
  public func canonicalBytes() -> [UInt8] {
    var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x48]  // "TVMH"
    migrationAdmissionAppend(&bytes, 1, 2)
    migrationAdmissionAppend(&bytes, 0, 2)
    migrationAdmissionAppend(&bytes, epoch, 8)
    migrationAdmissionAppend(&bytes, UInt64(plan.presentCpus), 2)
    migrationAdmissionAppend(&bytes, 0, 2)
    bytes.append(contentsOf: plan.identityBytes())
    return bytes
  }

  /// Decode an offer occupying exactly the supplied byte array. Identity is
  /// always recomputed from the embedded immutable machine encoding; no
  /// digest field exists that a peer could transplant independently.
  public static func decodeExact(
    _ bytes: [UInt8]
  ) -> Result<MigrationMachineOffer, MigrationMachineAdmissionError> {
    guard bytes.count >= fixedHeaderBytes else { return .failure(.truncated) }
    guard bytes[0] == 0x54, bytes[1] == 0x56, bytes[2] == 0x4d, bytes[3] == 0x48
    else { return .failure(.malformed) }
    guard migrationAdmissionWord(bytes, 4, 2) == 1 else { return .failure(.unsupportedVersion) }
    guard migrationAdmissionWord(bytes, 6, 2) == 0,
      migrationAdmissionWord(bytes, 18, 2) == 0
    else { return .failure(.malformed) }
    let epoch = migrationAdmissionWord(bytes, 8, 8)
    let presentCpus = Int(migrationAdmissionWord(bytes, 16, 2))

    let identityAt = 20
    guard bytes[identityAt] == 0x54, bytes[identityAt + 1] == 0x56,
      bytes[identityAt + 2] == 0x4d, bytes[identityAt + 3] == 0x49
    else { return .failure(.malformed) }
    guard migrationAdmissionWord(bytes, identityAt + 4, 2) == 1
    else { return .failure(.unsupportedVersion) }
    let stateRevision = UInt16(migrationAdmissionWord(bytes, identityAt + 6, 2))
    guard stateRevision != 0,
      let architecture = migrationAdmissionArchitecture(bytes[identityAt + 8])
    else { return .failure(.malformed) }
    let pageShift = bytes[identityAt + 9]
    let memoryBytes = migrationAdmissionWord(bytes, identityAt + 10, 8)
    let sockets = Int(migrationAdmissionWord(bytes, identityAt + 18, 2))
    let cores = Int(migrationAdmissionWord(bytes, identityAt + 20, 2))
    let threads = Int(migrationAdmissionWord(bytes, identityAt + 22, 2))
    let featureMask = migrationAdmissionWord(bytes, identityAt + 24, 8)
    let devices = migrationAdmissionWord(bytes, identityAt + 32, 8)
    let configurationLength = migrationAdmissionWord(bytes, identityAt + 40, 4)
    guard configurationLength <= UInt64(MigrationMachinePlan.configurationByteLimit),
      migrationAdmissionWord(bytes, identityAt + 44, 4) == 0,
      configurationLength <= UInt64(Int.max)
    else { return .failure(.malformed) }
    let fixedLength = fixedHeaderBytes
    guard UInt64(bytes.count) >= UInt64(fixedLength) + configurationLength
    else { return .failure(.truncated) }
    guard UInt64(bytes.count) == UInt64(fixedLength) + configurationLength
    else { return .failure(.trailingBytes) }
    let configuration = Array(bytes[fixedLength..<bytes.count])
    guard
      let plan = MigrationMachinePlan(
        architecture: architecture,
        memoryBytes: memoryBytes,
        pageShift: pageShift,
        sockets: sockets,
        coresPerSocket: cores,
        threadsPerCore: threads,
        presentCpus: presentCpus,
        featureMask: featureMask,
        requiredDevices: devices,
        stateRevision: stateRevision,
        configuration: configuration),
      let offer = MigrationMachineOffer(epoch: epoch, plan: plan)
    else { return .failure(.malformed) }
    return .success(offer)
  }

  /// Construct the key-provisioning context for this admitted machine. Host
  /// identities and freshness remain the host control channel's evidence;
  /// this method supplies the exact machine digest so the two cannot be
  /// accidentally paired with a different offer.
  public func attemptContext(
    sourceHostIdentity: [UInt8], destinationHostIdentity: [UInt8], attemptNonce: [UInt8]
  ) -> MigrationAttemptContext? {
    MigrationAttemptContext(
      epoch: epoch,
      machineIdentity: machineIdentity,
      sourceHostIdentity: sourceHostIdentity,
      destinationHostIdentity: destinationHostIdentity,
      attemptNonce: attemptNonce)
  }

  public func makeSourceTransfer() -> MigrationSourceTransfer? {
    plan.makeSourceTransfer(epoch: epoch)
  }

  public func makeDestinationTransfer() -> MigrationDestinationTransfer? {
    plan.makeDestinationTransfer(epoch: epoch)
  }
}

/// The exact admission answer on the host control channel. Its digest is the
/// recomputed immutable machine identity, not a copy of attacker-controlled
/// offer bytes detached from validation.
public struct MigrationMachineAdmissionAnswer: Equatable, Sendable {
  public static let byteCount = 40

  public let machineIdentity: [UInt8]
  public let decision: MigrationMachineAdmissionDecision

  fileprivate init(uncheckedMachineIdentity: [UInt8], decision: MigrationMachineAdmissionDecision) {
    machineIdentity = uncheckedMachineIdentity
    self.decision = decision
  }

  public init?(machineIdentity: [UInt8], decision: MigrationMachineAdmissionDecision) {
    guard machineIdentity.count == 32 else { return nil }
    self.init(uncheckedMachineIdentity: machineIdentity, decision: decision)
  }

  /// Canonical revision-1 answer bytes: magic `TVMD`, revision one, the
  /// one-byte decision, one reserved zero byte and the 32-byte machine
  /// identity digest. There are no variable fields and no optional text.
  public func canonicalBytes() -> [UInt8] {
    var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x44]  // "TVMD"
    migrationAdmissionAppend(&bytes, 1, 2)
    bytes.append(decision.rawValue)
    bytes.append(0)
    bytes.append(contentsOf: machineIdentity)
    return bytes
  }

  public static func decodeExact(
    _ bytes: [UInt8]
  ) -> Result<MigrationMachineAdmissionAnswer, MigrationMachineAdmissionError> {
    guard bytes.count >= byteCount else { return .failure(.truncated) }
    guard bytes[0] == 0x54, bytes[1] == 0x56, bytes[2] == 0x4d, bytes[3] == 0x44
    else { return .failure(.malformed) }
    guard migrationAdmissionWord(bytes, 4, 2) == 1 else { return .failure(.unsupportedVersion) }
    guard bytes[7] == 0, let decision = MigrationMachineAdmissionDecision(rawValue: bytes[6])
    else { return .failure(.malformed) }
    guard bytes.count == byteCount else { return .failure(.trailingBytes) }
    guard let answer = MigrationMachineAdmissionAnswer(
      machineIdentity: Array(bytes[8..<byteCount]), decision: decision)
    else { return .failure(.malformed) }
    return .success(answer)
  }
}

/// Evaluate one decoded offer at a destination. The order is part of the
/// contract: state-revision compatibility first, then architecture, then the
/// exact guest feature mask, and only then the destination machine composer.
/// The composer is never asked to interpret a machine it could not execute.
public func evaluateMigrationMachineOffer(
  _ offer: MigrationMachineOffer,
  hostArchitecture: MachineCpuArchitecture,
  hostCommonFeatures: UInt64,
  machineComposerAdmits: (MigrationMachinePlan) -> Bool
) -> MigrationMachineAdmissionAnswer {
  let decision: MigrationMachineAdmissionDecision
  if offer.plan.stateRevision != MigrationMachinePlan.stateRevision {
    decision = .unsupportedStateRevision
  } else if !migrationAdmissionSameArchitecture(offer.plan.architecture, hostArchitecture) {
    decision = .incompatibleArchitecture
  } else if offer.plan.featureMask & hostCommonFeatures != offer.plan.featureMask {
    decision = .insufficientCpuFeatures
  } else if !machineComposerAdmits(offer.plan) {
    decision = .machineRefused
  } else {
    decision = .accepted
  }
  // SHA-256 output is always exactly 32 bytes, so construction inside the
  // admission boundary is total. The public initializer remains validating
  // for wire and foreign callers.
  return MigrationMachineAdmissionAnswer(
    uncheckedMachineIdentity: offer.machineIdentity, decision: decision)
}

/// Decode and evaluate an offer in one operation. Malformed input has no
/// answer bytes: admission failure on the authenticated host control channel
/// is a local protocol failure, not evidence that the destination refused a
/// well-formed machine.
public func answerMigrationMachineOfferBytes(
  _ bytes: [UInt8],
  hostArchitecture: MachineCpuArchitecture,
  hostCommonFeatures: UInt64,
  machineComposerAdmits: (MigrationMachinePlan) -> Bool
) -> Result<
  (offer: MigrationMachineOffer, answer: MigrationMachineAdmissionAnswer),
  MigrationMachineAdmissionError
> {
  switch MigrationMachineOffer.decodeExact(bytes) {
  case .failure(let error): return .failure(error)
  case .success(let offer):
    return .success(
      (
        offer,
        evaluateMigrationMachineOffer(
          offer,
          hostArchitecture: hostArchitecture,
          hostCommonFeatures: hostCommonFeatures,
          machineComposerAdmits: machineComposerAdmits)
      ))
  }
}

public enum MigrationMachineAdmissionOutcome: Equatable, Sendable {
  case admitted
  case refused(MigrationMachineAdmissionDecision)
}

/// The source side of one admission exchange. An offer may be decided once;
/// afterwards retransmission is the host channel's exactly-once delivery
/// problem, not permission to reinterpret another answer. This type does not
/// send bytes itself because host discovery and channel authentication remain
/// outside tvmm's data-plane migration implementation.
public struct MigrationSourceAdmission: Sendable {
  public let offer: MigrationMachineOffer
  public private(set) var outcome: MigrationMachineAdmissionOutcome?

  public init(offer: MigrationMachineOffer) {
    self.offer = offer
  }

  /// Accept the exact answer bytes for this outstanding offer. A rejection
  /// decision is a successful admission outcome, not malformed input; it
  /// means no migration data plane or key provisioning may be created for
  /// this destination attempt.
  public mutating func acceptAnswerBytes(
    _ bytes: [UInt8]
  ) -> Result<MigrationMachineAdmissionOutcome, MigrationMachineAdmissionError> {
    guard outcome == nil else { return .failure(.duplicateAnswer) }
    let answer: MigrationMachineAdmissionAnswer
    switch MigrationMachineAdmissionAnswer.decodeExact(bytes) {
    case .failure(let error): return .failure(error)
    case .success(let decoded): answer = decoded
    }
    guard answer.machineIdentity == offer.machineIdentity else { return .failure(.wrongMachine) }
    let result: MigrationMachineAdmissionOutcome = answer.decision == .accepted
      ? .admitted : .refused(answer.decision)
    outcome = result
    return .success(result)
  }
}
