import KCore
import TarwinBoot

/// A contiguous kernel reservation selected only after measured kernel
/// geometry is known.
///
/// `memory` must be the private writable bytes beginning at `physicalBase`.
/// Firmware compositions ordinarily identity-map that extent for pre-exit
/// staging; raw compositions already execute on physical memory. The buffer
/// must remain owned by tarboot until control transfers to the kernel. Its
/// count is exactly `MeasuredKernelGeometry.bytes`; excess bytes would make
/// the kernel handoff's extent ambiguous.
public struct KernelReservation {
  public let memory: UnsafeMutableRawBufferPointer
  public let virtualBase: UInt64
  public let physicalBase: UInt64

  @unsafe public init(
    memory: UnsafeMutableRawBufferPointer,
    virtualBase: UInt64,
    physicalBase: UInt64
  ) {
    self.memory = memory
    self.virtualBase = virtualBase
    self.physicalBase = physicalBase
  }
}

/// Result of the authenticated, measured, reservation-aware kernel-install
/// half of boot.
public enum KernelBootPreparation {
  /// The exact measured kernel image is staged and relocated in the private
  /// randomized reservation. The proof token inside this value is required
  /// by boot-info construction and architecture handoff.
  case prepared(InstalledMeasuredKernel)
  /// Protected-state persistence is uncertain or the selection cannot boot.
  case selectionUnavailable
  /// The selected object is not an authentic complete boot set.
  case authenticationRefused(BootSetAuthenticationRefusal)
  /// The authenticated security version is below the monotonic floor.
  case rollback
  /// The authenticated canonical configuration names another boot object.
  case slotMismatch
  /// No monotonic-floor evidence was available; zero is never assumed.
  case securityFloorUnavailable
  /// The post-confirmation monotonic-floor transition for an authenticated
  /// boot set failed or left persistence uncertain. Measurement, placement and
  /// kernel installation never started.
  case securityFloorAdvanceFailed
  /// An authenticated early image is not unfinalized native code for this
  /// CPU target, or does not carry its role's required profile, kind and
  /// entry-point shape. The evidence names the first failing inventory role
  /// and exact structural or policy boundary.
  case nativeImageRefused(BootSetNativeImageRefusal)
  /// PCR/DICE measurement failed after authentication. The platform may
  /// already have altered measurement state, so this boot cannot continue.
  case measurementFailed
  /// The measured kernel member is not a valid boot-profile kernel image or
  /// has no representable contiguous reservation geometry. The evidence names
  /// exact member, structural or arithmetic failure.
  case kernelGeometryRefused(MeasuredKernelGeometryRefusal)
  /// The platform could not reserve private memory and random placement for
  /// the exact measured geometry. Geometry-dependent allocation failure must
  /// never fall back to a reused or unmeasured address.
  case kernelReservationUnavailable
  /// The randomized reservation was available, but the platform could not
  /// publish the complete memory map and boot-information state that must
  /// exist before image bytes are installed. No kernel write was attempted.
  case handoffPreparationRefused
  /// Full image, signature, train, target-feature, loader-record or
  /// relocation validation failed before installation. The evidence preserves
  /// which exact admission boundary refused.
  case kernelInstallationRefused(MeasuredKernelInstallationRefusal)
}

private struct ContiguousBootArchive: BootBulkByteSource {
  let bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(bytes.count))
    return bytes.load(fromByteOffset: Int(offset), as: UInt8.self)
  }

  /// Copy exactly the requested contiguous archive extent. The immutable
  /// archive is already pinned memory, so a bounds-checked copy is the bulk
  /// transport proof; failure writes no digest input rather than padding a
  /// partial extent.
  func copyBytes(at offset: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard offset <= UInt64(bytes.count),
      UInt64(output.count) <= UInt64(bytes.count) - offset,
      output.count == 0 || output.baseAddress != nil,
      bytes.count == 0 || bytes.baseAddress != nil
    else { return false }
    if output.count != 0 {
      output.baseAddress?.copyMemory(
        from: bytes.baseAddress!.advanced(by: Int(offset)), byteCount: output.count)
    }
    return true
  }
}

/// Prepare the measured kernel image of the boot-set object selected through
/// protected state.
///
/// This composition fixes the security ordering of Tarwin §6.2 and §7.5-7.6:
///
/// 1. require proof that the section 5 platform and complete CPU inventory
///    were admitted;
/// 2. authenticate the complete TIRA boot set and every fixed member with
///    tarboot's streaming BLAKE3-256 implementation;
/// 3. admit the canonical configuration against the exact selected path and
///    monotonic security floor;
/// 4. require every early process, library and boot-device driver to be an
///    unfinalized native image for the admitted CPU target in its role's
///    profile and kind, admit its train before CPU evidence, authenticate its
///    embedded proof through `nativeImageAdmission` and apply the early-boot
///    signer matrix;
/// 5. discharge the previous confirmed boot's anti-rollback advancement,
///    when the authenticated path has one;
/// 6. measure the pinned archive then the canonical configuration;
/// 7. re-inspect only the measured kernel member to derive reservation
///    geometry;
/// 8. let the platform reserve exactly that private extent and its random
///    virtual/physical bases;
/// 9. let handoff composition publish the memory map and boot-information
///    state for that exact reservation; and
/// 10. run complete kernel-image validation, signature admission and relative
///    relocation before any byte is staged.
///
/// `platform` must represent the same machine whose firmware supplied the
/// boot-set bytes, entropy and memory reservation. `afterAdmission` runs only
/// after whole-archive authentication, slot/rollback admission and native-image
/// admission, and before measurement. It is the composition point for the
/// previous confirmed boot's monotonic-floor advancement: use
/// `advanceConfirmedBootFloor` there and permit only outcomes that prove the
/// duty is discharged or not yet due. A false result is terminal before any
/// measurement side effect. The archive must be pinned
/// immutable memory for the whole call and remain unchanged until installation
/// completes. `archiveSignature` is the platform key-chain boundary and
/// receives exactly those pinned bytes, not a copied archive; it returns the
/// archive's enrolled signer class or nil. That class decides whether this is
/// a standard installation before early-image signer policy is applied.
/// `nativeImageAdmission` receives the deterministic member role, exact
/// immutable member bytes and inspected notes of each early image; it must
/// validate the embedded section 7.1 proof, certificate chain and revocation
/// for those bytes and return their enrolled signer class. The composition
/// itself then applies the section 25.3 early-boot signer matrix from the
/// authenticated profile, installation kind and `developerMode`. `measure` is
/// the PCR/DICE boundary and is called at most once.
/// `reserveKernel` receives only proof-carrying measured geometry; it must
/// not allocate a candidate before measurement or substitute geometry. Its
/// returned memory count must equal `geometry.bytes` exactly. Returning nil
/// after a partial allocation is safe only if the memory is not reused for
/// another boot attempt. `beforeKernelInstallation` runs once the exact
/// reservation exists and before any image byte or relocation is written. It
/// receives the measurement proof, geometry and reservation together so a
/// raw boot chain can publish the kernel extent in the Appendix A.1 memory
/// map before installation, as raw-payload placement requires. A false
/// result is terminal for this boot attempt.
///
/// This function deliberately stops before firmware exit, memory-map
/// finalization, TBIB construction, stopping secondary CPUs and transferring
/// control. Those steps require architecture- and platform-specific proofs
/// and are separate composition stages.
@unsafe public func prepareMeasuredKernelBoot(
  platform: PlatformAdmission,
  selection: ProtectedBootSelection,
  archive: UnsafeRawBufferPointer,
  securityFloor: UInt64?,
  driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
  scratch: UnsafeMutableRawBufferPointer,
  digestScratch: inout BootBlake3Scratch,
  allowedKernelOptions: () -> UInt64,
  flagBit: (UnsafeRawBufferPointer) -> UInt8?,
  archiveSignature: (UnsafeRawBufferPointer) -> BootSignerClass?,
  measure: (_ bootSet: UnsafeRawBufferPointer, _ configuration: UnsafeRawBufferPointer) -> Bool,
  machine: UInt16,
  currentTrain: LoaderTrainVersion,
  architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?,
  developerMode: Bool,
  nativeImageAdmission: (BootSetMemberRole, UnsafeRawBufferPointer, ImageNotes) -> BootSignerClass?,
  kernelAdmission: (UnsafeRawBufferPointer, ImageNotes) -> Bool,
  afterAdmission: (ProtectedBootSetAdmission) -> Bool,
  beforeKernelInstallation: (
    MeasuredBootSet, MeasuredKernelGeometry, KernelReservation
  ) -> Bool = { _, _, _ in true },
  reserveKernel: (MeasuredKernelGeometry) -> KernelReservation?
) -> KernelBootPreparation {
  guard archive.count > 0, archive.baseAddress != nil else {
    return .authenticationRefused(.invalidArchive)
  }
  let source = ContiguousBootArchive(bytes: archive)
  var archiveSigner: BootSignerClass?
  let admission = admitSelectedBootSet(
    selection: selection,
    archive: source,
    securityFloor: securityFloor,
    driverNames: driverNames,
    scratch: scratch,
    allowedKernelOptions: allowedKernelOptions,
    flagBit: flagBit,
    archiveSignature: { _ in
      archiveSigner = archiveSignature(archive)
      return archiveSigner != nil
    },
    memberDigest: { source, offset, size, expected in
      bootMemberDigestMatchesBulk(
        source, offset: offset, length: size, expected: expected,
        scratch: &digestScratch)
    })

  switch admission {
  case .normal, .recovery:
    break
  case .authenticationRefused(let refusal):
    return .authenticationRefused(refusal)
  case .rollback:
    return .rollback
  case .slotMismatch:
    return .slotMismatch
  case .securityFloorUnavailable:
    return .securityFloorUnavailable
  case .selectionUnavailable:
    return .selectionUnavailable
  }

  let admittedSet: AuthenticatedBootSet
  switch admission {
  case .normal(_, let bootSet), .recovery(let bootSet):
    admittedSet = bootSet
  default:
    return .selectionUnavailable
  }
  switch admitBootSetNativeImages(
    admittedSet, in: archive, machine: machine, currentTrain: currentTrain,
    trustedFeatures: trustedFeatures, processVScale: processVScale,
    standardInstallation: bootIsStandardInstallation(signer: archiveSigner),
    developerMode: developerMode,
    nativeImageAdmission: nativeImageAdmission)
  {
  case .admitted:
    break
  case .refused(let refusal):
    return .nativeImageRefused(refusal)
  }
  guard afterAdmission(admission) else { return .securityFloorAdvanceFailed }

  guard let measured = measureAdmittedBootSet(admission, archive: archive, measure: measure)
  else { return .measurementFailed }
  var geometryRefusal: MeasuredKernelGeometryRefusal?
  guard let geometry = measuredKernelGeometryAdmission(
    measured: measured, archive: archive, machine: machine, refusal: &geometryRefusal)
  else { return .kernelGeometryRefused(geometryRefusal ?? .inconsistentLoadImage) }
  guard geometry.bytes <= UInt64(Int.max),
    let reservation = reserveKernel(geometry),
    reservation.memory.count == Int(geometry.bytes),
    reservation.memory.baseAddress != nil
  else { return .kernelReservationUnavailable }
  guard beforeKernelInstallation(measured, geometry, reservation)
  else { return .handoffPreparationRefused }
  var installationRefusal: MeasuredKernelInstallationRefusal?
  guard let installed = installMeasuredKernelAdmission(
    measured: measured,
    archive: archive,
    memory: reservation.memory,
    machine: machine,
    virtualBase: reservation.virtualBase,
    physicalBase: reservation.physicalBase,
    currentTrain: currentTrain,
    architectureBaselineSupported: architectureBaselineSupported,
    trustedFeatures: trustedFeatures,
    processVScale: processVScale,
    kernelAdmission: kernelAdmission,
    refusal: &installationRefusal)
  else { return .kernelInstallationRefused(installationRefusal ?? .staging(.stagingValidationRefused)) }
  return .prepared(installed)
}
