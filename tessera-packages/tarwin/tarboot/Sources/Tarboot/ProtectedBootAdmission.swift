import KCore
import TarwinBoot

/// The result of selecting a protected boot path and admitting the boot set
/// read for that exact path.
public enum ProtectedBootSetAdmission {
  /// A normal A/B slot may proceed to measurement, placement and kernel entry.
  case normal(BootSlot, AuthenticatedBootSet)
  /// The recovery boot set may proceed. Recovery never opens a shell or menu.
  case recovery(AuthenticatedBootSet)
  /// The bytes read for the selected path are not an authentic complete boot set.
  case authenticationRefused(BootSetAuthenticationRefusal)
  /// The boot set's security version is below the monotonic floor (`TARWIN-B0002`).
  case rollback
  /// The authenticated configuration is signed for a different boot path.
  case slotMismatch
  /// No monotonic-floor evidence was available; zero is never assumed.
  case securityFloorUnavailable
  /// Protected-state persistence is uncertain or the selection cannot be used.
  case selectionUnavailable
}

/// Compose boot-set authentication, configuration admission and anti-rollback
/// for the object already selected through protected state.
///
/// Slot selection is necessarily a separate earlier step: it determines which
/// boot-set object tarboot reads, and its attempt decrement must already be
/// durable before those bytes can boot. Passing the resulting
/// `ProtectedBootSelection` here makes that ordering explicit. A composition
/// that instead selects inside admission cannot know which slot's object to
/// read without selecting twice—and an unconfirmed slot must never consume two
/// attempts for one boot. Authentication covers the complete immutable archive
/// before any member is interpreted. The resulting canonical configuration
/// must name the exact selected path and carry a security version equal to or
/// above the monotonic floor. A refusal consumes the attempt already recorded
/// for an unconfirmed slot; the next boot's ordinary selection is what falls
/// back or reaches recovery.
///
/// The closure contracts are those of `authenticateBootSet`: archive signature
/// verification is the platform key-chain boundary, member digests are exact
/// constant-time BLAKE3-256 comparisons, and flag/option policy comes from the
/// authenticated kernel image rather than from the archive bytes themselves.
@unsafe public func admitSelectedBootSet<Archive: ByteSource>(
  selection: ProtectedBootSelection,
  archive: Archive,
  securityFloor: UInt64?,
  driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
  scratch: UnsafeMutableRawBufferPointer,
  allowedKernelOptions: () -> UInt64,
  flagBit: (UnsafeRawBufferPointer) -> UInt8?,
  archiveSignature: (Archive) -> Bool,
  memberDigest: (Archive, UInt64, UInt64, UnsafeRawBufferPointer) -> Bool
) -> ProtectedBootSetAdmission {
  if case .persistenceUncertain = selection { return .selectionUnavailable }

  let authentication = authenticateBootSet(
    archive: archive,
    driverNames: driverNames,
    scratch: scratch,
    allowedKernelOptions: allowedKernelOptions,
    flagBit: flagBit,
    archiveSignature: archiveSignature,
    memberDigest: memberDigest)

  let bootSet: AuthenticatedBootSet
  switch authentication {
  case .authenticated(let authenticated):
    bootSet = authenticated
  case .refused(let refusal):
    return .authenticationRefused(refusal)
  }

  // Signature allowance is necessary but not sufficient: bits 2 and 3 are
  // valid only when the same signed configuration sets the debug-image flag.
  // Refuse that inconsistent authority here, before rollback admission,
  // measurement or image installation can give it any boot effect.
  guard validBootCommandOptionSecurityRelation(
    flags: bootSet.configuration.flags,
    kernelOptions: bootSet.configuration.kernelOptions)
  else { return .authenticationRefused(.debugOnlyKernelOptionsOnNonDebugImage) }

  switch admitBootConfiguration(
    bootSet.configuration, selection: selection, securityFloor: securityFloor)
  {
  case .normal(let slot):
    return .normal(slot, bootSet)
  case .recovery:
    return .recovery(bootSet)
  case .rollback:
    return .rollback
  case .slotMismatch:
    return .slotMismatch
  case .securityFloorUnavailable:
    return .securityFloorUnavailable
  case .selectionUnavailable:
    return .selectionUnavailable
  }
}

/// The bytes of one authenticated boot-set member inside the pinned immutable
/// archive. This is a bounds-checked view, not a copy and not executable or
/// image-format authority; consumers still perform their own image admission.
///
/// `validArchive` is set only after the complete archive scan and every member
/// digest succeeds. Checking the extent again here keeps a stale or foreign
/// member record from indexing outside the contiguous archive representation
/// used by the firmware and raw-payload compositions.
public func authenticatedBootMemberBytes(
  _ member: BootMember, in archive: UnsafeRawBufferPointer
) -> UnsafeRawBufferPointer? {
  guard member.validArchive, member.found, member.compression == 0,
    member.size > 0, member.size <= UInt64(Int.max),
    member.offset <= UInt64(archive.count),
    member.size <= UInt64(archive.count) - member.offset
  else { return nil }
  let lower = Int(member.offset)
  return UnsafeRawBufferPointer(rebasing: archive[lower..<(lower + Int(member.size))])
}

extension AuthenticatedBootSet {
  /// The canonical configuration bytes measured into PCR 9.
  public func configurationBytes(in archive: UnsafeRawBufferPointer) -> UnsafeRawBufferPointer? {
    authenticatedBootMemberBytes(inventory.configuration, in: archive)
  }

  /// The authenticated kernel-image bytes whose relative relocations tarboot
  /// applies at the randomized placement.
  public func kernelBytes(in archive: UnsafeRawBufferPointer) -> UnsafeRawBufferPointer? {
    authenticatedBootMemberBytes(inventory.kernel, in: archive)
  }
}

/// The boot path whose authenticated set completed measured boot.
public enum MeasuredBootPath: Equatable, Sendable {
  case normal(BootSlot)
  case recovery
}

/// Proof-carrying composition state after PCR 8/9 (or DICE) measurement.
/// Construction is internal: callers can obtain one only by admitting the
/// boot set and then successfully measuring the exact pinned bytes.
public struct MeasuredBootSet {
  public let path: MeasuredBootPath
  public let bootSet: AuthenticatedBootSet
  /// Exact byte count of the pinned archive measured into PCR 8 (or the DICE
  /// boot-set measurement). Handoff composition uses this value, never an
  /// independently supplied file size, for TBIB's boot-set size.
  public let archiveBytes: UInt64

  init(path: MeasuredBootPath, bootSet: AuthenticatedBootSet, archiveBytes: UInt64) {
    self.path = path
    self.bootSet = bootSet
    self.archiveBytes = archiveBytes
  }
}

/// Measure exactly the admitted archive and its authenticated canonical
/// configuration member, in that order, before kernel placement or exit.
///
/// The measurement closure is the platform cryptographic boundary: on a TPM
/// platform it hashes, logs and extends PCR 8 with the complete boot-set
/// archive and PCR 9 with the configuration bytes; on DICE it feeds the same
/// two measurements to the CDI derivation. It runs only after authentication
/// and configuration admission, never for a refusal. Returning false is
/// terminal for this boot because the platform may already have extended a
/// PCR. The returned value carries proof of ordering into the placement and
/// handoff composition.
@unsafe public func measureAdmittedBootSet(
  _ admission: ProtectedBootSetAdmission,
  archive: UnsafeRawBufferPointer,
  measure: (_ bootSet: UnsafeRawBufferPointer, _ configuration: UnsafeRawBufferPointer) -> Bool
) -> MeasuredBootSet? {
  let path: MeasuredBootPath
  let bootSet: AuthenticatedBootSet
  switch admission {
  case .normal(let slot, let authenticated):
    path = .normal(slot)
    bootSet = authenticated
  case .recovery(let authenticated):
    path = .recovery
    bootSet = authenticated
  case .authenticationRefused, .rollback, .slotMismatch, .securityFloorUnavailable,
    .selectionUnavailable:
    return nil
  }
  guard archive.count > 0, archive.baseAddress != nil,
    let configuration = bootSet.configurationBytes(in: archive),
    measure(archive, configuration)
  else { return nil }
  return MeasuredBootSet(path: path, bootSet: bootSet, archiveBytes: UInt64(archive.count))
}

/// A DICE measured-boot result: proof that the admitted bytes were measured
/// plus the next compound device identifier derived from those measurements.
@available(macOS 26, *)
public struct DiceBootMeasurement {
  public let measured: MeasuredBootSet
  public let nextCompoundID: InlineArray<32, UInt8>

  init(measured: MeasuredBootSet, nextCompoundID: InlineArray<32, UInt8>) {
    self.measured = measured
    self.nextCompoundID = nextCompoundID
  }
}

/// Perform the raw-payload/DICE half of measured boot for an admitted set.
///
/// The archive is hashed before the configuration, the same measurement order
/// as PCR 8 then PCR 9, and both exact digests feed `deriveDiceCompoundID`.
/// No fallback or partial measurement is exposed: if either pinned input is
/// not hashable there is no next CDI and no boot. The current CDI remains the
/// caller's secret; erase both the input and the returned next identity when
/// the platform DICE chain no longer needs them.
@available(macOS 26, *)
@unsafe public func measureAdmittedBootSetForDice(
  _ admission: ProtectedBootSetAdmission,
  archive: UnsafeRawBufferPointer,
  currentCompoundID: borrowing InlineArray<32, UInt8>
) -> DiceBootMeasurement? {
  var currentCopy = copy currentCompoundID
  defer {
    for index in 0..<32 { currentCopy[index] = 0 }
  }
  var next: InlineArray<32, UInt8>?
  guard
    let measured = measureAdmittedBootSet(
      admission, archive: archive,
      measure: { bootSet, configuration in
        guard let bootSetDigest = bootMeasurementSHA256(bootSet),
          let configurationDigest = bootMeasurementSHA256(configuration)
        else { return false }
        next = deriveDiceCompoundID(
          current: currentCopy,
          bootSetDigest: bootSetDigest,
          bootConfigurationDigest: configurationDigest)
        return true
      }),
    let next
  else { return nil }
  return DiceBootMeasurement(measured: measured, nextCompoundID: next)
}

/// Result of discharging tarboot's post-confirmation anti-rollback duty for
/// the authenticated slot booted on this power-on.
public enum ConfirmedBootFloorAdvance: Equatable, Sendable {
  /// The pinned monotonic counter is now at least this boot set's version.
  case floorAtConfirmedVersion
  /// The active slot has not yet been confirmed by a successful boot.
  case notConfirmed
  /// There is no authenticated normal-slot boot to which confirmation can apply.
  case inadmissible
  /// Persistent slot state no longer matches the admitted boot path.
  case slotStateUnavailable
  /// The counter transport, authorization, budget or readback failed. False
  /// can mean an increment committed; reread before any retry.
  case advanceFailed
}

/// Whether the anti-rollback floor state permits the current boot to proceed.
///
/// `floorAtConfirmedVersion` discharges the duty for a previously confirmed
/// slot. `notConfirmed` means that duty has not arisen yet. `inadmissible` is
/// acceptable only at the post-admission composition point, where it denotes
/// recovery rather than a normal authenticated slot; admission refusals never
/// reach that point. Persistence uncertainty and transport failure refuse the
/// boot before measurement rather than leaving rollback protection unclear.
public func confirmedBootFloorAdvancePermitsBoot(
  _ advance: ConfirmedBootFloorAdvance
) -> Bool {
  switch advance {
  case .floorAtConfirmedVersion, .notConfirmed, .inadmissible:
    return true
  case .slotStateUnavailable, .advanceFailed:
    return false
  }
}

/// Raise the monotonic security floor for an authenticated boot set only
/// after protected state proves that same active slot reached confirmation.
///
/// This is the next-boot half of section 6.5: init sets the success flag after
/// system services start; on a later boot tarboot selects and authenticates
/// the same slot's exact boot set, then advances the TPM counter before
/// kernel entry. The fresh protected-state read must still name the admitted
/// slot and be confirmed. Recovery and every refusal are inadmissible. The
/// TPM operation itself rereads the pinned counter, so an already advanced
/// floor needs no increment and still reports `floorAtConfirmedVersion`.
@unsafe public func advanceConfirmedBootFloor<Store: ProtectedSlotStore, Port: TpmPort>(
  for admission: ProtectedBootSetAdmission,
  store: inout Store,
  port: inout Port,
  index: UInt32,
  name: UnsafeRawBufferPointer,
  platformAuthorization: UnsafeRawBufferPointer,
  incrementBudget: UInt64
) -> ConfirmedBootFloorAdvance {
  guard case .normal(let slot, let bootSet) = admission else { return .inadmissible }
  guard let current = store.read(), current.active == slot.rawValue,
    current.a.tries <= 3, current.b.tries <= 3
  else { return .slotStateUnavailable }
  let state = slot == .a ? current.a : current.b
  guard state.confirmed else { return .notConfirmed }
  return advanceConfirmedSlotSecurityFloor(
    &port, slot: state, authenticated: true,
    version: bootSet.configuration.securityVersion,
    index: index, name: name,
    platformAuthorization: platformAuthorization,
    incrementBudget: incrementBudget)
    ? .floorAtConfirmedVersion : .advanceFailed
}
