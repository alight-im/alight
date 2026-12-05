import KCore
import Tarboot
import TarwinBoot
import TarwinSecurity
import TarwinUpdate

// The platform's train authority (§29.1 "verifies"): a train's manifest and
// boot set are admitted by the same verification `tarboot` performs at boot,
// against the same enrolled roots, so a boot set this authority accepts is one
// `tarboot` authenticates in the slot it names.

/// The installation's enrolled signing roots (§25.3, §25.5). `root` is the
/// exact DER of a chain's self-signed root; the answer is the class it was
/// enrolled as, or nil when the installation never enrolled it.
public protocol EnrolledSigningRoots {
  func signerClass(ofRoot root: UnsafeRawBufferPointer) -> BootSignerClass?
}

/// §25.5: what an installation boots.
public enum InstallationTrust: Equatable, Sendable {
  /// Only Tessera-signed trains.
  case certified
  /// Tessera-signed trains and trains signed with the platform key the user
  /// enrolled.
  case standard
}

/// Whether a train signed by `signer` may be installed on this installation.
/// Device and developer chains sign device records and applications, never a
/// train.
public func trainSignerAdmitted(_ signer: BootSignerClass, trust: InstallationTrust) -> Bool {
  switch signer {
  case .tesseraRelease: return true
  case .userPlatform: return trust == .standard
  case .device, .developer: return false
  }
}

/// Byte count of a train manifest's signing transcript: the domain string,
/// its NUL terminator and the manifest.
public let trainManifestSigningTranscriptBytes = 24 + 1 + trainManifestBytes

/// Write `"Tarwin train manifest v1" || NUL || manifest` to the start of
/// `output` and return its length, or nil when the manifest is not exactly
/// one record or `output` is too small. This is the message both signatures
/// of a manifest's detached TSG1 envelope cover.
public func writeTrainManifestSigningTranscript(
  manifest: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Int? {
  let domain: StaticString = "Tarwin train manifest v1"
  guard manifest.count == trainManifestBytes,
    output.count >= trainManifestSigningTranscriptBytes
  else { return nil }
  var position = 0
  while position < domain.utf8CodeUnitCount {
    output[position] = domain.utf8Start[position]
    position += 1
  }
  output[position] = 0
  position += 1
  for index in 0..<manifest.count { output[position + index] = manifest[index] }
  return position + manifest.count
}

private let mldsaWorkBytes = 2048 * MemoryLayout<Int32>.stride
private let configurationScratchBytes = 4096
private let transcriptOffset = mldsaWorkBytes + configurationScratchBytes
private let certificatesOffset = (transcriptOffset + trainManifestSigningTranscriptBytes + 7) & ~7

/// Work memory that suffices for any detached signature of at most
/// `signatureBytes` bytes.
public func platformTrainAuthorityWorkBytes(signatureBytes: Int) -> Int {
  // Seven buffers, none larger than the envelope's decoded chain (three
  // quarters of its text).
  certificatesOffset + 6 * max(signatureBytes, 0)
}

private struct ArchiveBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// `TrainAuthority` over the platform key chain.
///
/// `work` is exclusive memory, aligned for `Int32`, disjoint from every
/// manifest, archive and signature passed in; `platformTrainAuthorityWorkBytes`
/// sizes it. `bootDrivers` is the installation's boot-storage driver policy,
/// the archive paths `tarboot` requires of a boot set on this device, in load
/// order. `now` is the trusted instant certificates are checked at,
/// `revocations` the running train's revocation list and `floor` the
/// anti-rollback counter (§6.5), all read by the caller when an update begins.
public struct PlatformTrainAuthority<Roots: EnrolledSigningRoots>: TrainAuthority {
  let roots: Roots
  let trust: InstallationTrust
  let revocations: RevocationWireList
  let now: Int64
  let floor: UInt64
  let bootDrivers: UnsafeBufferPointer<UnsafeRawBufferPointer>
  let work: UnsafeMutableRawBufferPointer

  public init?(
    roots: Roots, trust: InstallationTrust, revocations: RevocationWireList, now: Int64,
    securityFloor: UInt64, bootDrivers: UnsafeBufferPointer<UnsafeRawBufferPointer>,
    work: UnsafeMutableRawBufferPointer
  ) {
    guard let base = work.baseAddress, work.count >= certificatesOffset,
      UInt(bitPattern: base) & UInt(MemoryLayout<Int32>.alignment - 1) == 0
    else { return nil }
    self.roots = roots
    self.trust = trust
    self.revocations = revocations
    self.now = now
    self.floor = securityFloor
    self.bootDrivers = bootDrivers
    self.work = work
  }

  /// The same authority with the anti-rollback floor read from the TPM's
  /// pinned counter, as `tarboot` reads it. Nil when the counter cannot be
  /// read: an update is not verified against a guessed floor.
  public init?<P: TpmPort>(
    roots: Roots, trust: InstallationTrust, revocations: RevocationWireList, now: Int64,
    tpm: inout P, counterIndex: UInt32, counterName: UnsafeRawBufferPointer,
    bootDrivers: UnsafeBufferPointer<UnsafeRawBufferPointer>,
    work: UnsafeMutableRawBufferPointer
  ) {
    guard let floor = readTPMSecurityFloor(&tpm, index: counterIndex, name: counterName)
    else { return nil }
    self.init(
      roots: roots, trust: trust, revocations: revocations, now: now, securityFloor: floor,
      bootDrivers: bootDrivers, work: work)
  }

  private func slice(_ offset: Int, _ count: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(rebasing: work[offset..<offset + count])
  }

  private var transcript: UnsafeMutableRawBufferPointer {
    slice(transcriptOffset, trainManifestSigningTranscriptBytes)
  }

  /// Carve the verification buffers one envelope needs out of `work`.
  private func workspace(
    for envelope: UnsafeRawBufferPointer
  ) -> BootSignatureAuthenticationWorkspace? {
    guard let sizes = bootSignatureAuthenticationBufferSizes(envelope: envelope) else {
      return nil
    }
    var offset = certificatesOffset
    func take(_ count: Int) -> UnsafeMutableRawBufferPointer? {
      guard count >= 0, count <= work.count - offset else { return nil }
      let buffer = slice(offset, count)
      offset += count
      return buffer
    }
    guard let edCertificate = take(sizes.ed25519LeafCertificateBytes),
      let mlCertificate = take(sizes.mldsa65LeafCertificateBytes),
      let root = take(sizes.rootCertificateBytes),
      let edSubject = take(sizes.ed25519LeafSubjectBytes),
      let mlSubject = take(sizes.mldsa65LeafSubjectBytes),
      let workA = take(sizes.chainWorkBytes),
      let workB = take(sizes.chainWorkBytes)
    else { return nil }
    return BootSignatureAuthenticationWorkspace(
      ed25519LeafCertificate: edCertificate, mldsa65LeafCertificate: mlCertificate,
      rootCertificate: root, ed25519LeafSubject: edSubject, mldsa65LeafSubject: mlSubject,
      chainWorkA: workA, chainWorkB: workB,
      mldsaWork: UnsafeMutableBufferPointer(
        start: work.baseAddress?.assumingMemoryBound(to: Int32.self), count: 2048))
  }

  public func manifestAuthentic(
    _ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool {
    let message = transcript
    guard let workspace = workspace(for: signature),
      let count = writeTrainManifestSigningTranscript(manifest: manifest, into: message),
      let signer = authenticateBootDetachedSignature(
        message: UnsafeRawBufferPointer(rebasing: message[..<count]), envelope: signature,
        revocations: revocations, at: now, workspace: workspace,
        trustStore: { roots.signerClass(ofRoot: $0) })
    else { return false }
    return trainSignerAdmitted(signer, trust: trust)
  }

  public func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? {
    guard let workspace = workspace(for: bootSet.signature) else { return nil }
    let message = transcript
    var memberScratch = BootBlake3Scratch()
    // What `tarboot` passes: the archive signature is verified before any
    // archive content is interpreted, and the signer it verified is the one
    // whose class then decides which configuration flags the signature
    // allows (§6.3). The kernel-option mask is the same for every class in
    // this train, so it needs no verified signer.
    var bootSigner: BootSignerClass? = nil
    let result = unsafe authenticateBootSetWithBlake3(  // Invariant: the archive, driver-name list, signature and disjoint aligned work memory all stay valid for the call, exactly as this type's initializer contract requires.
      archive: ArchiveBytes(bytes: bootSet.archive), driverNames: bootDrivers,
      scratch: slice(mldsaWorkBytes, configurationScratchBytes), digestScratch: &memberScratch,
      allowedKernelOptions: { allowedBootKernelOptions(signer: nil) },
      flagBit: { bootFlagBit($0, signer: bootSigner) },
      archiveSignature: { archive in
        var scratch = BootBlake3Scratch()
        let authenticatedSigner = verifyBootSetArchiveSignature(
          archive: archive, envelope: bootSet.signature, revocations: revocations, at: now,
          transcriptScratch: message, digestScratch: &scratch, workspace: workspace,
          trustStore: { roots.signerClass(ofRoot: $0) })
        bootSigner = authenticatedSigner
        guard let authenticatedSigner else { return false }
        return trainSignerAdmitted(authenticatedSigner, trust: trust)
      })
    guard case .authenticated(let set) = result,
      let slot = BootSlot(rawValue: set.configuration.slot),
      // Authenticated above: the recorded digest is the kernel member's.
      let kernel = kernelImageDigest(ofBootSet: bootSet.archive)
    else { return nil }
    var root = set.inventory.systemImageRootHash
    return BootSetClaims(
      securityVersion: set.configuration.securityVersion,
      systemRoot: withUnsafeBytes(of: &root) { Digest256($0, at: 0) }, slot: slot,
      kernel: kernel, kernelOptions: set.configuration.kernelOptions,
      debugImage: set.configuration.flags & debugImageBootFlag != 0)
  }

  /// Decision BO-052, for a soft reboot (§29.3 step 2): whether `kernel`, the
  /// kernel member of `bootSet` with the notes its inspection found, carries
  /// its own valid signature by a signer of the class that signed the boot
  /// set. `tarboot` makes this check before it installs a kernel image; a
  /// soft reboot has the running kernel make it. It is the `signature`
  /// argument of `admitSoftRebootKernel`.
  public func kernelImageAdmitted(
    kernel: UnsafeRawBufferPointer, notes: ImageNotes, bootSet: BootSetObjects
  ) -> Bool {
    guard let setWorkspace = workspace(for: bootSet.signature) else { return false }
    var scratch = BootBlake3Scratch()
    guard
      let setSigner = verifyBootSetArchiveSignature(
        archive: ArchiveBytes(bytes: bootSet.archive), envelope: bootSet.signature,
        revocations: revocations, at: now, transcriptScratch: transcript,
        digestScratch: &scratch, workspace: setWorkspace,
        trustStore: { roots.signerClass(ofRoot: $0) }),
      trainSignerAdmitted(setSigner, trust: trust),
      let note = notes.signature, note.lowerBound >= 0, note.upperBound <= kernel.count,
      let kernelWorkspace = workspace(for: UnsafeRawBufferPointer(rebasing: kernel[note])),
      let count = bootKernelSigningTranscriptBytes(kernel: kernel, notes: notes),
      count <= configurationScratchBytes
    else { return false }
    var kernelScratch = BootBlake3Scratch()
    guard
      let kernelSigner = authenticateBootKernelImage(
        kernel: kernel, notes: notes, revocations: revocations, at: now,
        transcriptScratch: slice(mldsaWorkBytes, configurationScratchBytes),
        digestScratch: &kernelScratch, workspace: kernelWorkspace,
        trustStore: { roots.signerClass(ofRoot: $0) })
    else { return false }
    switch (setSigner, kernelSigner) {
    case (.tesseraRelease, .tesseraRelease), (.userPlatform, .userPlatform): return true
    default: return false
    }
  }

  public func securityFloor() -> UInt64 { floor }
}

extension PlatformTrainAuthority: SoftRebootAuthority {
  /// `kernelImageAdmitted` for an image whose notes the caller does not
  /// hold: they are read from the image as its own header describes it.
  /// Whether the image is one for this machine is the admission's question
  /// (`admitSoftRebootKernel`), asked before this one.
  public func kernelImageSigned(kernel: UnsafeRawBufferPointer, bootSet: BootSetObjects) -> Bool {
    guard kernel.count >= 64 else { return false }
    let machine = UInt16(kernel[18]) | UInt16(kernel[19]) << 8
    guard
      let image = inspectELF(
        kernel, target: machine, addressLimit: UInt64.max, finalized: false,
        requiresEntry: true, requiresLoaderRecords: true)
    else { return false }
    return kernelImageAdmitted(kernel: kernel, notes: image.notes, bootSet: bootSet)
  }
}
