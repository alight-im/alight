import Foundation
import KCore
import Tarboot
import TarwinBoot
import TarwinImage
import TarwinSecurity
import TarwinUpdate
import TarwinUpdateAuthority

/// One enrolled signing root exactly as an installation holds it.
public struct TrustedSigningRoot {
  public var der: [UInt8]
  public var signerClass: BootSignerClass

  public init(der: [UInt8], signerClass: BootSignerClass) {
    self.der = der
    self.signerClass = signerClass
  }
}

/// Installation policy release validation is performed under.
public struct TrainPublicationValidationOptions {
  public var trustedRoots: [TrustedSigningRoot]
  public var trust: InstallationTrust
  public var bootDrivers: [String]
  /// The canonical revocation member certificates are checked against. Nil
  /// uses an empty list of the publication's train and is suitable only for a
  /// train known to revoke nothing. An explicit member must embed that same
  /// train version; validation rejects cross-train revocation evidence before
  /// composing the authority.
  public var revocations: [UInt8]?
  /// Trusted certificate-validation instant, seconds since the Unix epoch.
  public var now: Int64
  /// The installation's anti-rollback floor. A packaging check normally uses
  /// zero because it validates one candidate train, not admission onto one device.
  public var securityFloor: UInt64

  public init(
    trustedRoots: [TrustedSigningRoot], trust: InstallationTrust = .certified,
    bootDrivers: [String], revocations: [UInt8]? = nil, now: Int64, securityFloor: UInt64 = 0
  ) {
    self.trustedRoots = trustedRoots
    self.trust = trust
    self.bootDrivers = bootDrivers
    self.revocations = revocations
    self.now = now
    self.securityFloor = securityFloor
  }
}

private struct ExactSigningRoots: EnrolledSigningRoots {
  var roots: [TrustedSigningRoot]

  func signerClass(ofRoot candidate: UnsafeRawBufferPointer) -> BootSignerClass? {
    for root in roots {
      guard root.der.count == candidate.count else { continue }
      let equal = root.der.withUnsafeBytes { bytes in
        bytes.elementsEqual(candidate)
      }
      if equal { return root.signerClass }
    }
    return nil
  }
}

private struct PlatformPackageAuthority: TrainPackageAuthority {
  var authority: PlatformTrainAuthority<ExactSigningRoots>

  func authenticateBootSet(
    archive: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> BootSetClaims? {
    authority.authenticateBootSet(BootSetObjects(archive: archive, signature: signature))
  }

  func manifestAuthentic(
    manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool {
    authority.manifestAuthentic(manifest, signature: signature)
  }

  func kernelImageSigned(
    kernel: UnsafeRawBufferPointer, archive: UnsafeRawBufferPointer,
    signature: UnsafeRawBufferPointer
  ) -> Bool {
    authority.kernelImageSigned(
      kernel: kernel, bootSet: BootSetObjects(archive: archive, signature: signature))
  }
}

func emptyRevocations(train: TarwinBoot.TarwinTrainVersion) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 20)
  bytes[0] = 0x54
  bytes[1] = 0x52
  bytes[2] = 0x56
  bytes[3] = 0x31
  bytes[4] = train.year
  bytes[5] = train.month
  bytes[6] = train.week
  return bytes
}

func preliminaryTrain(_ root: URL) -> TarwinBoot.TarwinTrainVersion? {
  let path = root.appendingPathComponent("TRAIN-A.MAN").path
  guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
    let size = attributes[.size] as? NSNumber, size.uint64Value == UInt64(trainManifestBytes),
    let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path))
  else { return nil }
  defer { try? handle.close() }
  guard let data = try? handle.read(upToCount: trainManifestBytes),
    data.count == trainManifestBytes
  else { return nil }
  return data.withUnsafeBytes { TrainManifest(decoding: $0)?.train }
}

func maximumSignatureBytes(_ root: URL) -> Int {
  var maximum = 0
  func include(_ url: URL) {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
      let size = attributes[.size] as? NSNumber, size.uint64Value <= UInt64(Int.max)
    else { return }
    maximum = max(maximum, Int(size.uint64Value))
  }
  func includeEdition(_ directory: URL) {
    for slot in ["A", "B"] { include(directory.appendingPathComponent("TRAIN-\(slot).SIG")) }
  }
  include(root.appendingPathComponent("BOOT-A.SIG"))
  include(root.appendingPathComponent("BOOT-B.SIG"))
  includeEdition(root)
  // Only the signatures validation itself interprets size the authority's
  // work memory. Unrelated *.SIG objects beside a publication are server
  // content, not evidence, and must not make validation allocate for them.
  if let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) {
    for name in names where name.hasPrefix("FROM-") {
      guard digestFromHex(String(name.dropFirst(5))) != nil else { continue }
      var directory = ObjCBool(false)
      let url = root.appendingPathComponent(name, isDirectory: true)
      if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory),
        directory.boolValue
      {
        includeEdition(url)
      }
    }
  }
  return maximum
}

func validatedOptions(_ options: TrainPublicationValidationOptions) throws {
  guard !options.trustedRoots.isEmpty else {
    throw TrainPublicationValidationError.invalidOptions("at least one trusted root is required")
  }
  guard !options.bootDrivers.isEmpty, options.bootDrivers.count <= 16,
    options.bootDrivers.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 })
  else {
    throw TrainPublicationValidationError.invalidOptions(
      "one to sixteen nonempty boot-driver archive paths are required")
  }
}

func withPlatformAuthority<R>(
  options: TrainPublicationValidationOptions, train: TarwinBoot.TarwinTrainVersion, signatureBytes: Int,
  _ body: (TrainPackageAuthority) throws -> R
) throws -> R {
  var allocations: [UnsafeMutableRawBufferPointer] = []
  var driverPointers: [UnsafeRawBufferPointer] = []
  for driver in options.bootDrivers {
    let count = driver.utf8.count
    let copy = UnsafeMutableRawBufferPointer.allocate(byteCount: max(count, 1), alignment: 1)
    if count != 0 { copy.copyBytes(from: driver.utf8) }
    allocations.append(copy)
    driverPointers.append(UnsafeRawBufferPointer(rebasing: copy[0..<count]))
  }
  defer { for allocation in allocations { allocation.deallocate() } }

  let workBytes = platformTrainAuthorityWorkBytes(signatureBytes: signatureBytes)
  let work = UnsafeMutableRawBufferPointer.allocate(byteCount: workBytes, alignment: 8)
  defer { work.deallocate() }
  let revocations = options.revocations ?? emptyRevocations(train: train)
  return try revocations.withUnsafeBytes { revocationBytes in
    guard let revocationList = RevocationWireList(revocationBytes) else {
      throw TrainPublicationValidationError.invalidOptions("revocations are not a canonical revocation member")
    }
    // TRV1 is train-carried evidence: a member naming one train can never
    // authenticate or revoke signatures for another. Packaging otherwise
    // composes authorities for every train a mirror carries, so the train
    // boundary is enforced when the authority is formed rather than left as
    // an operator convention.
    guard revocationList.train == train else {
      throw TrainPublicationValidationError.invalidOptions("revocations are for a different train")
    }
    return try driverPointers.withUnsafeBufferPointer { drivers in
      guard let platform = PlatformTrainAuthority(
        roots: ExactSigningRoots(roots: options.trustedRoots), trust: options.trust,
        revocations: revocationList, now: options.now, securityFloor: options.securityFloor,
        bootDrivers: drivers, work: work)
      else {
        throw TrainPublicationValidationError.invalidOptions("authority work memory is invalid")
      }
      return try body(PlatformPackageAuthority(authority: platform))
    }
  }
}

/// Validate a published train directory under explicit installation trust.
/// The directory layout is defined by `tarwin-train-publish`; this function
/// independently checks every object a device can use from it. The returned
/// report also carries the canonical object-tree binding established during
/// that same validation pass, so train-publication evidence never reopens a
/// mutable publication object to reconstruct what was authenticated.
public func validateTrainPublication(
  directory path: String, options: TrainPublicationValidationOptions
) throws -> TrainPublicationReport {
  try validatedOptions(options)
  let root = URL(fileURLWithPath: path, isDirectory: true)
  guard let train = preliminaryTrain(root) else {
    throw TrainPublicationValidationError.malformedManifest("TRAIN-A.MAN")
  }
  return try withPlatformAuthority(
    options: options, train: train, signatureBytes: maximumSignatureBytes(root)
  ) { authority in
    try validateTrainPublication(
      directory: root, authority: authority, securityFloor: options.securityFloor,
      artifactDrivers: options.bootDrivers)
  }
}

private struct ContiguousByteSource: ByteSource {
  var bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// Authenticate a recovery boot-set pair exactly as tarboot authenticates
/// the object protected state selects, then admit it only when its signed
/// configuration names the recovery path and satisfies the installation's
/// floor. `PlatformTrainAuthority` deliberately answers train boot-set claims
/// through `BootSlot`, whose type has no recovery case; recovery therefore
/// composes the same public tarboot verification primitives here rather than
/// weakening that train-only interface.
func authenticateRecoveryBootSet(
  archive archiveBytes: [UInt8], signature signatureBytes: [UInt8],
  options: TrainPublicationValidationOptions, train: TarwinBoot.TarwinTrainVersion
) throws -> RecoveryBootSetReport {
  try validatedOptions(options)
  guard let sizes = signatureBytes.withUnsafeBytes({
    bootSignatureAuthenticationBufferSizes(envelope: $0)
  }) else { throw TrainRecoveryMediaError.invalidRecoveryBootSet("signature envelope") }

  var allocations: [UnsafeMutableRawBufferPointer] = []
  func take(_ count: Int, alignment: Int = 1) -> UnsafeMutableRawBufferPointer? {
    guard count > 0 else { return nil }
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: alignment)
    allocations.append(buffer)
    return buffer
  }
  defer { for allocation in allocations { allocation.deallocate() } }
  guard let edCertificate = take(sizes.ed25519LeafCertificateBytes),
    let mlCertificate = take(sizes.mldsa65LeafCertificateBytes),
    let rootCertificate = take(sizes.rootCertificateBytes),
    let edSubject = take(sizes.ed25519LeafSubjectBytes),
    let mlSubject = take(sizes.mldsa65LeafSubjectBytes),
    let chainWorkA = take(sizes.chainWorkBytes),
    let chainWorkB = take(sizes.chainWorkBytes),
    let mldsaStorage = take(
      2048 * MemoryLayout<Int32>.stride, alignment: MemoryLayout<Int32>.alignment),
    let configurationScratch = take(4096, alignment: 8),
    let transcriptScratch = take(bootSetSigningTranscriptBytes, alignment: 8),
    let mldsaBase = mldsaStorage.baseAddress
  else { throw TrainRecoveryMediaError.invalidRecoveryBootSet("verification memory") }
  let workspace = BootSignatureAuthenticationWorkspace(
    ed25519LeafCertificate: edCertificate, mldsa65LeafCertificate: mlCertificate,
    rootCertificate: rootCertificate, ed25519LeafSubject: edSubject,
    mldsa65LeafSubject: mlSubject, chainWorkA: chainWorkA, chainWorkB: chainWorkB,
    mldsaWork: UnsafeMutableBufferPointer(
      start: mldsaBase.assumingMemoryBound(to: Int32.self), count: 2048))

  var driverAllocations: [UnsafeMutableRawBufferPointer] = []
  var driverPointers: [UnsafeRawBufferPointer] = []
  for driver in options.bootDrivers {
    let count = driver.utf8.count
    let copy = UnsafeMutableRawBufferPointer.allocate(byteCount: max(count, 1), alignment: 1)
    if count != 0 { copy.copyBytes(from: driver.utf8) }
    driverAllocations.append(copy)
    driverPointers.append(UnsafeRawBufferPointer(rebasing: copy[0..<count]))
  }
  defer { for allocation in driverAllocations { allocation.deallocate() } }

  let revocations = options.revocations ?? emptyRevocations(train: train)
  return try revocations.withUnsafeBytes { revocationBytes in
    guard let revocationList = RevocationWireList(revocationBytes) else {
      throw TrainPublicationValidationError.invalidOptions("revocations are not a canonical revocation member")
    }
    // TRV1 is train-carried evidence: a member naming one train can never
    // authenticate or revoke signatures for another. Packaging otherwise
    // composes authorities for every train a mirror carries, so the train
    // boundary is enforced when the authority is formed rather than left as
    // an operator convention.
    guard revocationList.train == train else {
      throw TrainPublicationValidationError.invalidOptions("revocations are for a different train")
    }
    return try archiveBytes.withUnsafeBytes { archive in
      try signatureBytes.withUnsafeBytes { signature in
        try driverPointers.withUnsafeBufferPointer { drivers in
          var signer: BootSignerClass?
          var memberScratch = BootBlake3Scratch()
          let roots = ExactSigningRoots(roots: options.trustedRoots)
          let authentication = authenticateBootSetWithBlake3(
            archive: ContiguousByteSource(bytes: archive), driverNames: drivers,
            scratch: configurationScratch, digestScratch: &memberScratch,
            allowedKernelOptions: { allowedBootKernelOptions(signer: nil) },
            flagBit: { bootFlagBit($0, signer: signer) },
            archiveSignature: { source in
              var verificationScratch = BootBlake3Scratch()
              let authenticatedSigner = verifyBootSetArchiveSignature(
                archive: source, envelope: signature, revocations: revocationList,
                at: options.now, transcriptScratch: transcriptScratch,
                digestScratch: &verificationScratch, workspace: workspace,
                trustStore: { roots.signerClass(ofRoot: $0) })
              signer = authenticatedSigner
              guard let authenticatedSigner else { return false }
              return trainSignerAdmitted(authenticatedSigner, trust: options.trust)
            })
          guard case .authenticated(let bootSet) = authentication,
            bootSet.configuration.slot == 2,
            bootSet.configuration.securityVersion >= options.securityFloor,
            let bootSetSigner = signer,
            let kernelBytes = bootSet.kernelBytes(in: archive),
            let kernel = kernelImageDigest(ofBootSet: archive)
          else { throw TrainRecoveryMediaError.invalidRecoveryBootSet("authentication") }

          // Archive authentication proves the kernel member's bytes, but it
          // does not prove the kernel image's own note-2 signature. tarboot
          // makes that second check before installing the image; packaging
          // must make the same check or it would stage media tarboot refuses.
          guard kernelBytes.count >= 64 else {
            throw TrainRecoveryMediaError.invalidRecoveryBootSet("kernel image")
          }
          let machine = UInt16(kernelBytes[18]) | UInt16(kernelBytes[19]) << 8
          guard
            let image = inspectELF(
              kernelBytes, target: machine, addressLimit: UInt64.max, finalized: false,
              requiresEntry: true, requiresLoaderRecords: true),
            let kernelSizes = bootKernelAuthenticationBufferSizes(
              kernel: kernelBytes, notes: image.notes),
            let kernelTranscriptBytes = bootKernelSigningTranscriptBytes(
              kernel: kernelBytes, notes: image.notes),
            kernelTranscriptBytes <= configurationScratch.count,
            let kernelEdCertificate = take(kernelSizes.ed25519LeafCertificateBytes),
            let kernelMlCertificate = take(kernelSizes.mldsa65LeafCertificateBytes),
            let kernelRootCertificate = take(kernelSizes.rootCertificateBytes),
            let kernelEdSubject = take(kernelSizes.ed25519LeafSubjectBytes),
            let kernelMlSubject = take(kernelSizes.mldsa65LeafSubjectBytes),
            let kernelChainWorkA = take(kernelSizes.chainWorkBytes),
            let kernelChainWorkB = take(kernelSizes.chainWorkBytes)
          else { throw TrainRecoveryMediaError.invalidRecoveryBootSet("kernel image") }
          let kernelWorkspace = BootSignatureAuthenticationWorkspace(
            ed25519LeafCertificate: kernelEdCertificate,
            mldsa65LeafCertificate: kernelMlCertificate,
            rootCertificate: kernelRootCertificate,
            ed25519LeafSubject: kernelEdSubject,
            mldsa65LeafSubject: kernelMlSubject,
            chainWorkA: kernelChainWorkA, chainWorkB: kernelChainWorkB,
            mldsaWork: UnsafeMutableBufferPointer(
              start: mldsaBase.assumingMemoryBound(to: Int32.self), count: 2048))
          var kernelScratch = BootBlake3Scratch()
          guard
            let kernelSigner = authenticateBootKernelImage(
              kernel: kernelBytes, notes: image.notes, revocations: revocationList,
              at: options.now, transcriptScratch: configurationScratch,
              digestScratch: &kernelScratch, workspace: kernelWorkspace,
              trustStore: { roots.signerClass(ofRoot: $0) })
          else { throw TrainRecoveryMediaError.invalidRecoveryBootSet("kernel image") }
          let signerMatches: Bool
          switch (bootSetSigner, kernelSigner) {
          case (.tesseraRelease, .tesseraRelease), (.userPlatform, .userPlatform):
            signerMatches = true
          default:
            signerMatches = false
          }
          guard signerMatches else {
            throw TrainRecoveryMediaError.invalidRecoveryBootSet("kernel signer")
          }

          // The kernel is already held to its own signature above. The
          // complete artifact proof also covers the early executables,
          // LibTessera and every policy-selected driver, so media cannot
          // stage a boot set whose other native images tarboot cannot use.
          let recoveryArchitecture: KernelImageArchitecture
          switch checkBootSetArtifact(
            archiveBytes, driverNames: options.bootDrivers, label: "recovery")
          {
          case .success(let architecture): recoveryArchitecture = architecture
          case .failure(let failure):
            throw TrainRecoveryMediaError.invalidRecoveryBootSet(failure.detail)
          }

          var root = bootSet.inventory.systemImageRootHash
          let systemRoot = withUnsafeBytes(of: &root) { Digest256($0, at: 0) }
          return RecoveryBootSetReport(
            securityVersion: bootSet.configuration.securityVersion, systemRoot: systemRoot,
            kernelDigest: kernel, kernelOptions: bootSet.configuration.kernelOptions,
            debugImage: bootSet.configuration.flags & debugImageBootFlag != 0,
            kernelArchitecture: recoveryArchitecture,
            object: makeRecoveryBootSetObjectEvidence(
              archive: archiveBytes, signature: signatureBytes))
        }
      }
    }
  }
}
