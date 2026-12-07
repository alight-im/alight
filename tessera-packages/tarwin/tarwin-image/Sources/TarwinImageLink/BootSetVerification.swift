import KCore
import Tarboot
import TarwinImage

// Verification of one complete TIRA boot-set artifact (Tarwin §6.3). The
// archive itself carries no detached platform signature, so this proof is
// intentionally narrower than tarboot's boot admission: it uses tarboot's
// complete inventory scan, exact member digests and canonical configuration
// parser, then verifies every native image member with the independent image
// proof of ImageVerification.swift. With independent trust-store input the
// same member extents also authenticate every non-kernel embedded proof through
// the loader's production boundary. Archive-signature enrollment and signer
// policy remain the release pipeline's separate decision, exactly as chain
// enrollment does for one image.

struct BootSetBytes: BulkByteSource {
  let bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(bytes.count))
    return bytes[Int(offset)]
  }

  func bytesAt(_ offset: UInt64, count: Int) -> [UInt8]? {
    guard offset <= UInt64(bytes.count), count >= 0, UInt64(count) <= UInt64(bytes.count) - offset
    else { return nil }
    return Array(bytes[Int(offset)..<(Int(offset) + count)])
  }
}

/// A value byte source retaining an archive array without copying its bytes.
/// The in-memory convenience forms and the streamed forms run exactly the
/// same generic proof over it.
struct BootSetArrayBytes: BulkByteSource {
  let bytes: [UInt8]

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(bytes.count))
    return bytes[Int(offset)]
  }

  func bytesAt(_ offset: UInt64, count: Int) -> [UInt8]? {
    guard offset <= UInt64(bytes.count), count >= 0, UInt64(count) <= UInt64(bytes.count) - offset
    else { return nil }
    return Array(bytes[Int(offset)..<(Int(offset) + count)])
  }
}

/// A hosted byte source that can copy a bounded extent in bulk.
///
/// `ByteSource` is intentionally byte-addressed so kernel consumers can pin
/// and inspect storage without allocation. Hosted artifact verification has
/// the opposite requirement when an already authenticated native-image member
/// must become the contiguous storage ELF inspection uses: one bulk transfer
/// avoids a host-call-per-byte pass over a large member while preserving the
/// same exact bytes and failure evidence.
public protocol BulkByteSource: ByteSource {
  /// Copy `count` bytes beginning at `offset`, or return nil when the extent
  /// is outside the source or cannot be read completely.
  func bytesAt(_ offset: UInt64, count: Int) -> [UInt8]?
}

/// Why a boot-set archive cannot be reported as verified.
public enum BootSetVerificationRejection: Error, Equatable, Sendable {
  /// tarboot's complete archive scan, fixed-member inventory, member digests
  /// or canonical configuration refused the archive. The associated refusal
  /// is the boot consumer's exact evidence.
  case inventory(BootSetAuthenticationRefusal)
  /// A member whose extent was just authenticated cannot be read into the
  /// contiguous byte storage native-image inspection requires. This is
  /// impossible for a well-formed call whose member fits host memory, but
  /// remains checked rather than assumed.
  case memberExtentUnreadable(String)
  /// A native image member does not verify as the role section 6.3 assigns
  /// to it.
  case image(member: String, rejection: ImageVerificationRejection)
  /// A non-kernel native image member's embedded proof does not authenticate
  /// against the independent enrollment evidence supplied for a signed boot set.
  case imageAuthentication(member: String, rejection: NativeImageSignatureVerificationRejection)
  /// Section 6.3 admits only unfinalized native code in a boot set. A member
  /// carrying note 6 is valid image-format evidence elsewhere, but not as a
  /// boot-set member.
  case finalizedNativeImage(String)
  /// A native member is well formed for its ELF architecture but not admitted
  /// to the independently supplied machine evidence. The nested value is the
  /// exact tarboot admission boundary that refused it.
  case machineAdmission(member: String, failure: BootSetMachineAdmissionFailure)
  /// The canonical configuration does not admit the independently supplied
  /// protected boot selection and anti-rollback floor. The associated value
  /// is tarboot's exact admission outcome and is always one of its refusal
  /// cases; successful `.normal` and `.recovery` outcomes do not throw.
  case bootConfigurationAdmission(BootConfigurationAdmission)
  /// The policy-named LibTessera member is valid system-framework image
  /// evidence but lacks the singular executable interval section 10.1
  /// requires every process to register for system calls.
  case invalidLibTesseraSystemCallInterval
}

/// The enrolled signer class established for a non-kernel native image. This
/// owned value mirrors the boot and loader trust-store class namespaces without
/// requiring either foreign enum to gain a retroactive concurrency conformance.
public enum BootSetNativeImageSignerClass: Equatable, Sendable {
  case tesseraRelease
  case device
  case developer
  case userPlatform
}

/// What boot-set verification established, all of it carried in or proven
/// over the archive's own bytes.
public struct BootSetVerification: Equatable, Sendable {
  public var archiveBytes: UInt64
  /// The BLAKE3-256 artifact identity of the complete archive: the same
  /// digest the detached TSG1 transcript authenticates.
  public var archiveBLAKE3Digest: [UInt8]
  /// The canonical release configuration: slot byte, signer-assigned flags,
  /// requested kernel options and anti-rollback version.
  public var slot: UInt8
  public var flags: UInt64
  public var kernelOptions: UInt64
  public var securityVersion: UInt64
  /// The nonzero 32-byte system-image root hash member.
  public var systemRootHash: [UInt8]
  public var driverCount: Int
  public var deviceTreeOverlayCount: Int
  /// Authenticated device-tree overlay payload extents in the deterministic
  /// application order section 6.3 gives the fixed `dtoverlays/` namespace
  /// (bytewise archive-path order). The extents name bytes of the archive just
  /// inventory- and digest-proved; they are not independent authority and are
  /// present so boot-chain staging can apply exactly the members this proof
  /// authenticated rather than scanning the archive a second time.
  public var deviceTreeOverlayExtents: [Range<UInt64>]
  /// Independent image proofs in the consumer's deterministic order.
  public var kernel: ImageVerification
  public var initProcess: ImageVerification
  public var deviceKitManager: ImageVerification
  public var libTessera: ImageVerification
  public var drivers: [ImageVerification]
  /// Enrolled signer classes established for non-kernel native-image members,
  /// keyed by their exact archive paths. Empty for internal artifact verification
  /// without independent trust-store input; the kernel is absent because BO-052's
  /// tarboot boundary authenticates it separately.
  public var authenticatedImageSigners: [String: BootSetNativeImageSignerClass]
  /// Whether section 6.3 machine admission also succeeded for every native
  /// member. This is true only when the caller supplied independent train,
  /// baseline, trusted CPU-feature and process scalable-vector evidence; it is
  /// never inferred from the archive or the host running the verifier.
  public var machineAdmitted: Bool
  /// The independent protected-selection and anti-rollback evidence the
  /// configuration was admitted under, when the caller asked that boot half
  /// of section 6.3/6.5 to be proven. Artifact bytes never supply it.
  public var bootAdmissionEvidence: BootSetBootAdmissionEvidence?
}

/// Independent trust evidence used when a signed boot-set proof authenticates
/// every non-kernel native image during the same inventory pass that verifies
/// the archive. The kernel remains separate because tarboot, not the loader,
/// is its production admission consumer.
public struct BootSetNonKernelImageAuthenticationInput: Equatable {
  public var revocations: [UInt8]
  public var at: Int64
  public var enrolledRoots: [BootSetEnrolledRoot]

  public init(revocations: [UInt8], at: Int64, enrolledRoots: [BootSetEnrolledRoot]) {
    self.revocations = revocations
    self.at = at
    self.enrolledRoots = enrolledRoots
  }
}

/// Independent protected boot evidence under which a boot-set configuration
/// is admitted.
///
/// Neither value is artifact data. `selection` is the outcome tarboot already
/// durably chose through protected slot state (including an explicitly
/// uncertain persistence state when a negative proof is being validated), and
/// `securityFloor` is the monotonic anti-rollback floor read from the TPM or
/// secure element, or nil when that protected read itself is unavailable.
/// Supplying the evidence makes verification compose tarboot's exact section
/// 6.3/6.5 configuration admission instead of merely reporting the slot and
/// version fields the archive carries. An unavailable floor is explicit
/// failure evidence, never the weaker absence of a question.
public struct BootSetBootAdmissionEvidence: Equatable, Sendable {
  public var selection: ProtectedBootSelection
  public var securityFloor: UInt64?

  public init(selection: ProtectedBootSelection, securityFloor: UInt64?) {
    self.selection = selection
    self.securityFloor = securityFloor
  }
}

/// Copy one already inventory-bounded byte-source extent into the contiguous
/// storage native-image inspection requires. Only authenticated member extents
/// use this helper; the archive as a whole is never copied.
func bootSetSourceBytes<S: ByteSource>(
  _ source: S, offset: UInt64, size: UInt64
) -> [UInt8]? {
  guard offset <= source.byteCount(), size <= source.byteCount() - offset,
    size <= UInt64(Int.max)
  else { return nil }
  let count = Int(size)
  if let bulk = source as? any BulkByteSource {
    return bulk.bytesAt(offset, count: count)
  }
  return [UInt8](unsafeUninitializedCapacity: count) { buffer, initializedCount in
    for index in 0..<count {
      buffer[index] = source.byteAt(offset + UInt64(index))
    }
    initializedCount = count
  }
}

private func bootSetAuthentication<S: ByteSource>(
  archive: S, driverNames: [String],
  authenticatedSigner: BootSignerClass?
) -> BootSetAuthentication {
  let nameBytes = driverNames.map { Array($0.utf8) }

  func withNames(
    _ index: Int, _ buffers: inout [UnsafeRawBufferPointer],
    _ body: (UnsafeBufferPointer<UnsafeRawBufferPointer>) -> BootSetAuthentication
  ) -> BootSetAuthentication {
    if index == nameBytes.count {
      return buffers.withUnsafeBufferPointer(body)
    }
    return nameBytes[index].withUnsafeBytes { raw in
      buffers.append(UnsafeRawBufferPointer(raw))
      defer { buffers.removeLast() }
      return withNames(index + 1, &buffers, body)
    }
  }

  var buffers: [UnsafeRawBufferPointer] = []
  return withNames(0, &buffers) { drivers in
    var configurationScratch = [UInt8](repeating: 0, count: 4096)
    var digestScratch = BootBlake3Scratch()
    return configurationScratch.withUnsafeMutableBytes { scratch in
      authenticateBootSet(
        archive: archive,
        driverNames: drivers,
        scratch: scratch,
        // The archive's detached signature is outside the TIRA bytes. An
        // internal proof uses the release-signer allowance, which is the
        // train's maximum; once the detached signature has authenticated,
        // the exact enrolled signer class bounds flags and options here just
        // as it does in tarboot.
        allowedKernelOptions: {
          allowedBootKernelOptions(signer: authenticatedSigner ?? .tesseraRelease)
        },
        flagBit: { bootFlagBit($0, signer: authenticatedSigner ?? .tesseraRelease) },
        archiveSignature: { _ in true },
        memberDigest: { source, offset, size, expected in
          bootSetMemberDigestMatches(
            source, offset: offset, length: size, expected: expected,
            scratch: &digestScratch)
        })
    }
  }
}

/// Verify one TIRA boot-set archive's internal artifact consistency and the
/// native images it carries for `architecture`. Every native image must be
/// unfinalized: note 6 is valid device-finalization evidence elsewhere but is
/// outside the section 6.3 boot-set contract.
///
/// `driverNames` is the installation policy in load order, as tarboot's
/// inventory admission requires. When the archive's detached signature has
/// already authenticated, `authenticatedSigner` is the enrolled signer class
/// that proof returned and the configuration is admitted under exactly that
/// class's flag and option allowance. Leave it nil only for an internal
/// artifact proof: the archive-signature hook is structural then because
/// TIRA carries no signature bytes, so the result is artifact evidence
/// rather than boot authority. When independent trust evidence is supplied in
/// `nonKernelImageAuthentication`, the same inventory-bounded member copies also
/// run the loader's production embedded-proof authentication for init, DeviceKit,
/// LibTessera and drivers; no member is looked up a second time and the kernel
/// remains for `verifyBootKernelImageSignature` because tarboot is its consumer.
/// Supplying `machineEvidence` additionally proves the section 6.3 machine
/// admission half in tarboot's deterministic order: init, DeviceKit manager,
/// LibTessera and drivers first, then the kernel's measured-installation train,
/// baseline, CPU-feature and scalable-vector evidence. No target fact is taken
/// from the host or inferred from artifact bytes. Supplying
/// `bootAdmissionEvidence` composes tarboot's exact protected-selection,
/// slot-match and anti-rollback admission over the already authenticated
/// canonical configuration; without it verification reports those fields as
/// artifact facts without claiming the boot context admitted them.
public func verifyBootSetArtifact<S: ByteSource>(
  _ archive: S, architecture: KernelImageArchitecture, driverNames: [String],
  authenticatedSigner: BootSignerClass? = nil,
  nonKernelImageAuthentication: BootSetNonKernelImageAuthenticationInput? = nil,
  machineEvidence: BootSetMachineEvidence? = nil,
  bootAdmissionEvidence: BootSetBootAdmissionEvidence? = nil
) throws(BootSetVerificationRejection) -> BootSetVerification {
  let authentication = bootSetAuthentication(
    archive: archive, driverNames: driverNames, authenticatedSigner: authenticatedSigner)
  let bootSet: AuthenticatedBootSet
  switch authentication {
  case .authenticated(let authenticated): bootSet = authenticated
  case .refused(let refusal): throw .inventory(refusal)
  }

  if let bootAdmissionEvidence {
    let admission = admitBootConfiguration(
      bootSet.configuration,
      selection: bootAdmissionEvidence.selection,
      securityFloor: bootAdmissionEvidence.securityFloor)
    switch admission {
    case .normal(_), .recovery:
      break
    case .rollback, .slotMismatch, .securityFloorUnavailable, .selectionUnavailable:
      throw .bootConfigurationAdmission(admission)
    }
  }

  var authenticatedImageSigners: [String: BootSetNativeImageSignerClass] = [:]
  let nonKernelLoaderRoots = nonKernelImageAuthentication?.enrolledRoots.map {
    NativeImageEnrolledRoot(
      certificate: $0.certificate, signerClass: loaderSignerClass(forBoot: $0.signerClass))
  }

  func memberBytes(_ member: BootMember, _ name: String) throws(BootSetVerificationRejection)
    -> [UInt8]
  {
    guard let bytes = bootSetSourceBytes(archive, offset: member.offset, size: member.size)
    else { throw .memberExtentUnreadable(name) }
    return bytes
  }

  func unfinalized(_ verification: ImageVerification, _ name: String)
    throws(BootSetVerificationRejection) -> ImageVerification
  {
    guard !verification.finalized else { throw .finalizedNativeImage(name) }
    return verification
  }

  func image(
    _ member: BootMember, _ name: String, role: ImageRole,
    machineRole: BootSetMemberRole
  ) throws(BootSetVerificationRejection) -> ImageVerification {
    let bytes = try memberBytes(member, name)
    let verification: ImageVerification
    if role != .kernel,
      let authenticationInput = nonKernelImageAuthentication,
      let loaderRoots = nonKernelLoaderRoots
    {
      do {
        let imageAuthentication = try verifyNativeImageSignature(
          image: bytes, architecture: architecture, role: role,
          revocations: authenticationInput.revocations, at: authenticationInput.at,
          enrolledRoots: loaderRoots)
        authenticatedImageSigners[name] = bootSetNativeImageSignerClass(
          forLoader: imageAuthentication.signerClass)
        verification = imageAuthentication.artifact
      } catch let rejection {
        throw .imageAuthentication(member: name, rejection: rejection)
      }
    } else {
      do {
        verification = try verifyImageArtifact(bytes, architecture: architecture, role: role)
      } catch let rejection {
        throw .image(member: name, rejection: rejection)
      }
    }
    let verified = try unfinalized(verification, name)
    if let machineEvidence {
      if role == .kernel {
        if let failure = bootSetKernelMachineFailure(
          bytes, machine: architecture.machine, evidence: machineEvidence)
        {
          throw .machineAdmission(member: name, failure: .kernel(failure))
        }
      } else if let failure = bootSetNativeImageMachineFailure(
        bytes, memberRole: machineRole, imageRole: role,
        machine: architecture.machine, evidence: machineEvidence)
      {
        throw .machineAdmission(member: name, failure: .nativeImage(failure))
      }
    }
    return verified
  }

  let inventory = bootSet.inventory

  // BO-034's deterministic native-image admission order is init, the
  // DeviceKit manager, LibTessera and then boot-device drivers in boot order.
  // Verification preserves that order exactly so the first refusal is the
  // same evidence tarboot would produce; the kernel follows because it is
  // excluded there only to receive the stricter measured-kernel rules.
  let initVerification = try image(
    inventory.initProcess, "tessera.init", role: .systemExecutable,
    machineRole: .initProcess)
  let deviceKitVerification = try image(
    inventory.deviceKitManager, "devicekit.manager", role: .systemExecutable,
    machineRole: .deviceKitManager)
  let libTesseraVerification = try image(
    inventory.libTessera, "LibTessera", role: .systemFramework,
    machineRole: .libTessera)
  // Section 10.1 is part of this member's boot-set contract even though ELF
  // bytes never self-identify as LibTessera: once the fixed archive path has
  // established that identity, the image must carry exactly the singular
  // executable interval the process loader can register. Discovering the
  // opposite at process creation would make a verified boot set unbootable.
  guard libTesseraVerification.singularExecutableInterval != nil else {
    throw .invalidLibTesseraSystemCallInterval
  }

  var drivers: [ImageVerification] = []
  drivers.reserveCapacity(inventory.driverCount)
  for index in 0..<inventory.driverCount {
    guard let driver = inventory.bootDriver(index) else {
      throw .inventory(.missing(.bootDriver(index)))
    }
    drivers.append(
      try image(
        driver, driverNames[index], role: .driver, machineRole: .bootDriver(index)))
  }
  let kernelVerification = try image(
    inventory.kernel, "kernel", role: .kernel, machineRole: .kernel)

  var rootHash: [UInt8] = []
  rootHash.reserveCapacity(32)
  for index in 0..<32 { rootHash.append(inventory.systemImageRootHash[index]) }

  var overlayExtents: [Range<UInt64>] = []
  overlayExtents.reserveCapacity(inventory.deviceTreeOverlayCount)
  for index in 0..<inventory.deviceTreeOverlayCount {
    guard let overlay = inventory.deviceTreeOverlay(index) else {
      throw .inventory(.missing(.deviceTreeOverlay(index)))
    }
    overlayExtents.append(overlay.offset..<(overlay.offset + overlay.size))
  }

  return BootSetVerification(
    archiveBytes: archive.byteCount(),
    archiveBLAKE3Digest: bootSetArchiveBLAKE3Digest(archive),
    slot: bootSet.configuration.slot,
    flags: bootSet.configuration.flags,
    kernelOptions: bootSet.configuration.kernelOptions,
    securityVersion: bootSet.configuration.securityVersion,
    systemRootHash: rootHash,
    driverCount: inventory.driverCount,
    deviceTreeOverlayCount: inventory.deviceTreeOverlayCount,
    deviceTreeOverlayExtents: overlayExtents,
    kernel: kernelVerification,
    initProcess: initVerification,
    deviceKitManager: deviceKitVerification,
    libTessera: libTesseraVerification,
    drivers: drivers,
    authenticatedImageSigners: authenticatedImageSigners,
    machineAdmitted: machineEvidence != nil,
    bootAdmissionEvidence: bootAdmissionEvidence)
}

/// The in-memory convenience form of boot-set artifact verification. The
/// byte-source form is the same proof without requiring one archive-sized
/// resident copy at the hosted command boundary.
public func verifyBootSetArtifact(
  _ archive: [UInt8], architecture: KernelImageArchitecture, driverNames: [String],
  authenticatedSigner: BootSignerClass? = nil,
  nonKernelImageAuthentication: BootSetNonKernelImageAuthenticationInput? = nil,
  machineEvidence: BootSetMachineEvidence? = nil,
  bootAdmissionEvidence: BootSetBootAdmissionEvidence? = nil
) throws(BootSetVerificationRejection) -> BootSetVerification {
  try verifyBootSetArtifact(
    BootSetArrayBytes(bytes: archive), architecture: architecture, driverNames: driverNames,
    authenticatedSigner: authenticatedSigner,
    nonKernelImageAuthentication: nonKernelImageAuthentication,
    machineEvidence: machineEvidence, bootAdmissionEvidence: bootAdmissionEvidence)
}
