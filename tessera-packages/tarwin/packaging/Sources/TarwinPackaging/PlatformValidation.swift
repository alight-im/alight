import Foundation
import Tarboot
import TarwinBoot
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
  /// train known to revoke nothing.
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

private func emptyRevocations(train: TarwinBoot.TarwinTrainVersion) -> [UInt8] {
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

private func preliminaryTrain(_ root: URL) -> TarwinBoot.TarwinTrainVersion? {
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

private func maximumSignatureBytes(_ root: URL) -> Int {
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

private func validatedOptions(_ options: TrainPublicationValidationOptions) throws {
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

private func withPlatformAuthority<R>(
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
/// independently checks every object a device can use from it.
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
      directory: root, authority: authority, securityFloor: options.securityFloor)
  }
}
