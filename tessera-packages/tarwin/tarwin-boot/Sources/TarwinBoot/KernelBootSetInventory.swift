import KCore

/// Byte-source view of pinned contiguous boot-set bytes. The witness performs
/// no allocation, indirection validation or ownership transfer; it only adapts
/// memory whose immutable pinning the caller has already established.
struct PinnedBootSetBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer

  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { UInt64(bytes.count) }

  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// A required, fixed-namespace or installation-policy-selected member of a
/// kernel boot set.
public enum KernelBootSetMemberRole: Equatable, Sendable {
  case kernel
  case configuration
  case initProcess
  case deviceKitManager
  case libTessera
  case systemImageRoot
  case bootDriver(Int)
  case deviceTreeOverlay(Int)
}

/// Why one immutable boot-set archive cannot become kernel inventory
/// evidence. These cases are archive-shape and member-authenticity evidence;
/// the platform signature and measured-boot chain are separate admissions and
/// are never collapsed into them.
public enum KernelBootSetInventoryFailure: Error, Equatable, Sendable {
  /// Installation policy named no driver, too many drivers, a malformed or
  /// duplicated path, or a path belonging to a fixed or overlay role.
  case invalidDriverPolicy
  /// The complete TIRA container is malformed. A malformed later member
  /// invalidates every earlier match because members are evidence only of
  /// the one complete scan.
  case invalidArchive
  case missing(KernelBootSetMemberRole)
  /// Boot members must be stored uncompressed: the kernel consumes exactly
  /// the authenticated bytes rather than a decompression output produced in
  /// the early-boot machine.
  case compressed(KernelBootSetMemberRole)
  case malformed(KernelBootSetMemberRole)
  /// The member payload's BLAKE3-256 does not equal the digest carried in
  /// the complete archive directory.
  case digestInvalid(KernelBootSetMemberRole)
  /// The fixed boot inventory has sixteen deterministic overlay positions.
  case tooManyDeviceTreeOverlays
}

/// One boot-set member that is itself an early process image. The kernel
/// image and libraries are not separate process measurements: the kernel is
/// already executing, while `LibTessera` is linked into the processes that
/// use it. Boot drivers retain their installation-policy load order.
public enum KernelBootSetProcessMember: Equatable, Sendable {
  case initProcess
  case deviceKitManager
  case bootDriver(Int)
}

/// Measurement-continuity evidence of one early-process member of a valid
/// kernel boot-set inventory.
///
/// Both digests are SHA-256 over exactly the member payload and exactly its
/// canonical archive-path bytes as those bytes existed when the complete
/// digest-validated inventory was admitted. The payload SHA-256 is observed
/// in the same ordered read pass that proves the member's BLAKE3 directory
/// digest, so it cannot describe bytes substituted between validation passes.
/// They are not replacements for the
/// archive directory's BLAKE3 member authentication: they let the later
/// runtime-measurement transition prove that the bytes it is about to measure
/// and the identity bytes it is about to publish are still the bytes that
/// admission validated, without rescanning unrelated archive members.
public struct KernelBootSetProcessMeasurementBinding: Equatable, Sendable {
  /// SHA-256 of the process image payload at inventory admission.
  public let payloadSHA256: InlineArray<32, UInt8>
  /// SHA-256 of the member's canonical archive-path bytes at inventory
  /// admission. The path itself remains in the measured archive pinning.
  public let pathSHA256: InlineArray<32, UInt8>

  init(payloadSHA256: InlineArray<32, UInt8>, pathSHA256: InlineArray<32, UInt8>) {
    self.payloadSHA256 = payloadSHA256
    self.pathSHA256 = pathSHA256
  }

  public static func == (
    left: borrowing KernelBootSetProcessMeasurementBinding,
    right: borrowing KernelBootSetProcessMeasurementBinding
  ) -> Bool {
    let leftCopy = copy left
    let rightCopy = copy right
    var same = true
    for index in 0..<32 {
      same = same && leftCopy.payloadSHA256[index] == rightCopy.payloadSHA256[index]
      same = same && leftCopy.pathSHA256[index] == rightCopy.pathSHA256[index]
    }
    return same
  }
}

private func emptyKernelBootSetProcessMeasurementBinding()
  -> KernelBootSetProcessMeasurementBinding
{
  KernelBootSetProcessMeasurementBinding(
    payloadSHA256: InlineArray<32, UInt8>(repeating: 0),
    pathSHA256: InlineArray<32, UInt8>(repeating: 0))
}

/// The inventory of one immutable, digest-validated kernel boot set.
///
/// Member offsets refer to the archive bytes admitted with the handoff. They
/// are not independent executable or file authority: image format, target,
/// signatures, entitlements and loader records remain the consumers' own
/// proofs. The inventory fixes their identities and extents so those
/// consumers never scan mutable archive bytes or invent driver ordering.
public struct KernelBootSetInventory: Sendable {
  public private(set) var kernel: KernelBootSetMember
  public private(set) var configuration: KernelBootSetMember
  public private(set) var initProcess: KernelBootSetMember
  public private(set) var deviceKitManager: KernelBootSetMember
  public private(set) var libTessera: KernelBootSetMember
  public private(set) var systemImageRoot: KernelBootSetMember
  public private(set) var systemImageRootHash: InlineArray<32, UInt8>
  public private(set) var driverCount: Int
  public private(set) var deviceTreeOverlayCount: Int
  private var drivers: InlineArray<16, KernelBootSetMember>
  private var deviceTreeOverlays: InlineArray<16, KernelBootSetMember>
  private var initProcessMeasurement: KernelBootSetProcessMeasurementBinding
  private var deviceKitManagerMeasurement: KernelBootSetProcessMeasurementBinding
  private var driverMeasurements: InlineArray<16, KernelBootSetProcessMeasurementBinding>

  init(
    kernel: KernelBootSetMember, configuration: KernelBootSetMember,
    initProcess: KernelBootSetMember, deviceKitManager: KernelBootSetMember,
    libTessera: KernelBootSetMember, systemImageRoot: KernelBootSetMember,
    systemImageRootHash: InlineArray<32, UInt8>,
    drivers: InlineArray<16, KernelBootSetMember>, driverCount: Int,
    deviceTreeOverlays: InlineArray<16, KernelBootSetMember>,
    deviceTreeOverlayCount: Int,
    initProcessMeasurement: KernelBootSetProcessMeasurementBinding,
    deviceKitManagerMeasurement: KernelBootSetProcessMeasurementBinding,
    driverMeasurements: InlineArray<16, KernelBootSetProcessMeasurementBinding>
  ) {
    self.kernel = kernel
    self.configuration = configuration
    self.initProcess = initProcess
    self.deviceKitManager = deviceKitManager
    self.libTessera = libTessera
    self.systemImageRoot = systemImageRoot
    self.systemImageRootHash = systemImageRootHash
    self.drivers = drivers
    self.driverCount = driverCount
    self.deviceTreeOverlays = deviceTreeOverlays
    self.deviceTreeOverlayCount = deviceTreeOverlayCount
    self.initProcessMeasurement = initProcessMeasurement
    self.deviceKitManagerMeasurement = deviceKitManagerMeasurement
    self.driverMeasurements = driverMeasurements
  }

  /// The measurement-continuity evidence of one early-process member.
  ///
  /// Boot composition compares these fixed admission digests with the exact
  /// payload and canonical-path bytes it later measures and publishes. Nil
  /// means the driver index is outside the inventory's installation-policy
  /// population; fixed early-process roles always have a binding in a valid
  /// inventory.
  public func measurementBinding(
    for process: KernelBootSetProcessMember
  ) -> KernelBootSetProcessMeasurementBinding? {
    switch process {
    case .initProcess:
      return initProcessMeasurement
    case .deviceKitManager:
      return deviceKitManagerMeasurement
    case .bootDriver(let index):
      guard index >= 0, index < driverCount else { return nil }
      return driverMeasurements[index]
    }
  }

  /// The installation-policy boot-device driver at load-order `index`.
  public func bootDriver(_ index: Int) -> KernelBootSetMember? {
    guard index >= 0, index < driverCount else { return nil }
    return drivers[index]
  }

  /// The device-tree overlay at deterministic bytewise-path order `index`.
  public func deviceTreeOverlay(_ index: Int) -> KernelBootSetMember? {
    guard index >= 0, index < deviceTreeOverlayCount else { return nil }
    return deviceTreeOverlays[index]
  }
}

private struct RawKernelBootDriverName: ByteSource {
  let bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private func rawKernelBootPathEquals(_ raw: UnsafeRawBufferPointer, _ literal: StaticString) -> Bool {
  guard raw.count == literal.utf8CodeUnitCount else { return false }
  for index in 0..<raw.count where raw[index] != literal.utf8Start[index] { return false }
  return true
}

private func sameRawKernelBootPath(_ left: UnsafeRawBufferPointer, _ right: UnsafeRawBufferPointer) -> Bool {
  guard left.count == right.count else { return false }
  for index in 0..<left.count where left[index] != right[index] { return false }
  return true
}

private func rawKernelBootPathHasPrefix(_ raw: UnsafeRawBufferPointer, _ prefix: StaticString) -> Bool {
  guard raw.count > prefix.utf8CodeUnitCount else { return false }
  for index in 0..<prefix.utf8CodeUnitCount where raw[index] != prefix.utf8Start[index] { return false }
  return true
}

private func kernelBootArchivePathEquals<S: ByteSource>(
  _ archive: S, offset: UInt64, length: UInt64, literal: StaticString
) -> Bool {
  guard length == UInt64(literal.utf8CodeUnitCount) else { return false }
  for index in 0..<length where archive.byteAt(offset + index) != literal.utf8Start[Int(index)] {
    return false
  }
  return true
}

private func kernelBootArchivePathEqualsRaw<S: ByteSource>(
  _ archive: S, offset: UInt64, length: UInt64, raw: UnsafeRawBufferPointer
) -> Bool {
  guard length == UInt64(raw.count) else { return false }
  for index in 0..<raw.count where archive.byteAt(offset + UInt64(index)) != raw[index] {
    return false
  }
  return true
}

private func kernelBootArchivePathHasPrefix<S: ByteSource>(
  _ archive: S, offset: UInt64, length: UInt64, prefix: StaticString
) -> Bool {
  let count = UInt64(prefix.utf8CodeUnitCount)
  guard length > count else { return false }
  for index in 0..<count where archive.byteAt(offset + index) != prefix.utf8Start[Int(index)] {
    return false
  }
  return true
}

private func validKernelBootDriverPolicy(
  _ driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>
) -> Bool {
  guard !driverNames.isEmpty, driverNames.count <= 16 else { return false }
  for index in 0..<driverNames.count {
    let raw = driverNames[index]
    guard raw.count > 0, raw.count <= 256, raw.baseAddress != nil else { return false }
    let source = RawKernelBootDriverName(bytes: raw)
    guard archivePath(source, start: 0, length: UInt64(raw.count)) else { return false }
    if rawKernelBootPathEquals(raw, "kernel") || rawKernelBootPathEquals(raw, "boot.json")
      || rawKernelBootPathEquals(raw, "tessera.init")
      || rawKernelBootPathEquals(raw, "devicekit.manager")
      || rawKernelBootPathEquals(raw, "LibTessera")
      || rawKernelBootPathEquals(raw, "system.trfs.root")
      || rawKernelBootPathHasPrefix(raw, "dtoverlays/")
    {
      return false
    }
    for prior in 0..<index where sameRawKernelBootPath(driverNames[prior], raw) { return false }
  }
  return true
}

private func kernelBootInventoryFailure(
  _ member: KernelBootSetMember, role: KernelBootSetMemberRole, archiveSize: UInt64
) -> KernelBootSetInventoryFailure? {
  guard member.found else { return .missing(role) }
  guard member.compression == 0 else { return .compressed(role) }
  guard member.size > 0, member.stored == member.size,
    member.offset <= archiveSize, member.size <= archiveSize - member.offset,
    member.digestAt <= archiveSize, 32 <= archiveSize - member.digestAt
  else { return .malformed(role) }
  return nil
}

private func kernelBootMemberDigestMatches<S: ByteSource>(
  archive: S, member: KernelBootSetMember, scratch: inout BootSetBlake3Scratch
) -> Bool {
  var expectedStorage = InlineArray<32, UInt8>(repeating: 0)
  for index in 0..<32 { expectedStorage[index] = archive.byteAt(member.digestAt + UInt64(index)) }
  return withUnsafeBytes(of: &expectedStorage) { expected in
    bootSetMemberDigestMatches(
      archive, offset: member.offset, length: member.size,
      expected: expected, scratch: &scratch)
  }
}

private func validKernelBootMember(_ member: KernelBootSetMember) -> KernelBootSetMember {
  var result = member
  result.validArchive = true
  return result
}

private func kernelBootProcessDigestAndMeasurement<S: ByteSource>(
  archive: S, member: KernelBootSetMember, scratch: inout BootSetBlake3Scratch
) -> (matches: Bool, binding: KernelBootSetProcessMeasurementBinding?)? {
  var expectedStorage = InlineArray<32, UInt8>(repeating: 0)
  for index in 0..<32 { expectedStorage[index] = archive.byteAt(member.digestAt + UInt64(index)) }
  guard let digests = bootSetBlake3AndMeasurementSHA256(
    archive, offset: member.offset, length: member.size, scratch: &scratch),
    let path = bootSetByteSourceSHA256(
      archive, offset: member.pathOffset, length: member.pathLength)
  else { return nil }
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= digests.blake3[index] ^ expectedStorage[index] }
  return (
    difference == 0,
    KernelBootSetProcessMeasurementBinding(payloadSHA256: digests.sha256, pathSHA256: path)
  )
}

/// Validate the complete kernel boot-set inventory in one scan of immutable
/// archive memory and re-verify every required member digest.
///
/// `driverNames` is trusted installation policy in load order, not archive
/// input: one to sixteen distinct valid archive paths, each at most 256
/// bytes and disjoint from fixed roles and the overlay namespace. Archive
/// members below `dtoverlays/` are exposed in their bytewise sorted order.
/// The scan validates the complete TIRA container before any match is used,
/// requires every selected member to be present and uncompressed, hashes each
/// payload exactly once in deterministic role order and requires the system
/// root member to be one nonzero 32-byte hash.
///
/// This admission deliberately does not re-verify the archive's platform
/// signature or parse `boot.json`. Those are different evidence layers: the
/// measured boot-set bytes are the immutable authority here, while signature
/// policy and per-train command-option interpretation belong to the loader
/// and boot-options compositions.
public func admitKernelBootSetInventory<S: ByteSource>(
  archive: S,
  driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
  digestScratch: inout BootSetBlake3Scratch
) -> Result<KernelBootSetInventory, KernelBootSetInventoryFailure> {
  guard validKernelBootDriverPolicy(driverNames) else { return .failure(.invalidDriverPolicy) }

  var kernel = emptyKernelBootSetMember()
  var configuration = emptyKernelBootSetMember()
  var initProcess = emptyKernelBootSetMember()
  var deviceKitManager = emptyKernelBootSetMember()
  var libTessera = emptyKernelBootSetMember()
  var systemImageRoot = emptyKernelBootSetMember()
  var drivers = InlineArray<16, KernelBootSetMember>(repeating: emptyKernelBootSetMember())
  var overlays = InlineArray<16, KernelBootSetMember>(repeating: emptyKernelBootSetMember())
  var overlayMatches = 0

  guard scanKernelBootSetArchive(archive, visit: { entry in
    if kernelBootArchivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "kernel")
    {
      kernel = entry.member
    } else if kernelBootArchivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "boot.json")
    {
      configuration = entry.member
    } else if kernelBootArchivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "tessera.init")
    {
      initProcess = entry.member
    } else if kernelBootArchivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "devicekit.manager")
    {
      deviceKitManager = entry.member
    } else if kernelBootArchivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "LibTessera")
    {
      libTessera = entry.member
    } else if kernelBootArchivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "system.trfs.root")
    {
      systemImageRoot = entry.member
    }
    if kernelBootArchivePathHasPrefix(
      archive, offset: entry.pathOffset, length: entry.pathLength, prefix: "dtoverlays/")
    {
      if overlayMatches < 16 { overlays[overlayMatches] = entry.member }
      overlayMatches += 1
    }
    for index in 0..<driverNames.count
    where kernelBootArchivePathEqualsRaw(
      archive, offset: entry.pathOffset, length: entry.pathLength, raw: driverNames[index])
    {
      drivers[index] = entry.member
    }
  }) else { return .failure(.invalidArchive) }
  guard overlayMatches <= 16 else { return .failure(.tooManyDeviceTreeOverlays) }

  let archiveSize = archive.byteCount()
  func failure(
    _ member: KernelBootSetMember, _ role: KernelBootSetMemberRole
  ) -> KernelBootSetInventoryFailure? {
    kernelBootInventoryFailure(member, role: role, archiveSize: archiveSize)
  }

  if let error = failure(kernel, .kernel) { return .failure(error) }
  if let error = failure(configuration, .configuration) { return .failure(error) }
  if let error = failure(initProcess, .initProcess) { return .failure(error) }
  if let error = failure(deviceKitManager, .deviceKitManager) { return .failure(error) }
  if let error = failure(libTessera, .libTessera) { return .failure(error) }
  if let error = failure(systemImageRoot, .systemImageRoot) { return .failure(error) }
  guard systemImageRoot.size == 32 else { return .failure(.malformed(.systemImageRoot)) }
  for index in 0..<driverNames.count {
    if let error = failure(drivers[index], .bootDriver(index)) { return .failure(error) }
  }
  for index in 0..<overlayMatches {
    if let error = failure(overlays[index], .deviceTreeOverlay(index)) { return .failure(error) }
  }

  var initMeasurement = emptyKernelBootSetProcessMeasurementBinding()
  var deviceKitManagerMeasurement = emptyKernelBootSetProcessMeasurementBinding()
  var driverMeasurements = InlineArray<16, KernelBootSetProcessMeasurementBinding>(
    repeating: emptyKernelBootSetProcessMeasurementBinding())

  func digestFailure(
    _ member: KernelBootSetMember, _ role: KernelBootSetMemberRole
  ) -> KernelBootSetInventoryFailure? {
    kernelBootMemberDigestMatches(archive: archive, member: member, scratch: &digestScratch)
      ? nil : .digestInvalid(role)
  }
  if let error = digestFailure(kernel, .kernel) { return .failure(error) }
  if let error = digestFailure(configuration, .configuration) { return .failure(error) }
  guard let initEvidence = kernelBootProcessDigestAndMeasurement(
    archive: archive, member: initProcess, scratch: &digestScratch),
    initEvidence.matches, let initBinding = initEvidence.binding
  else { return .failure(.digestInvalid(.initProcess)) }
  initMeasurement = initBinding
  guard let managerEvidence = kernelBootProcessDigestAndMeasurement(
    archive: archive, member: deviceKitManager, scratch: &digestScratch),
    managerEvidence.matches, let managerBinding = managerEvidence.binding
  else { return .failure(.digestInvalid(.deviceKitManager)) }
  deviceKitManagerMeasurement = managerBinding
  if let error = digestFailure(libTessera, .libTessera) { return .failure(error) }
  if let error = digestFailure(systemImageRoot, .systemImageRoot) { return .failure(error) }
  for index in 0..<driverNames.count {
    guard let driverEvidence = kernelBootProcessDigestAndMeasurement(
      archive: archive, member: drivers[index], scratch: &digestScratch),
      driverEvidence.matches, let driverBinding = driverEvidence.binding
    else { return .failure(.digestInvalid(.bootDriver(index))) }
    driverMeasurements[index] = driverBinding
  }
  for index in 0..<overlayMatches {
    if let error = digestFailure(overlays[index], .deviceTreeOverlay(index)) { return .failure(error) }
  }

  var rootHash = InlineArray<32, UInt8>(repeating: 0)
  var rootNonzero = false
  for index in 0..<32 {
    let byte = archive.byteAt(systemImageRoot.offset + UInt64(index))
    rootHash[index] = byte
    if byte != 0 { rootNonzero = true }
  }
  guard rootNonzero else { return .failure(.malformed(.systemImageRoot)) }

  var validDrivers = InlineArray<16, KernelBootSetMember>(repeating: emptyKernelBootSetMember())
  for index in 0..<driverNames.count { validDrivers[index] = validKernelBootMember(drivers[index]) }
  var validOverlays = InlineArray<16, KernelBootSetMember>(repeating: emptyKernelBootSetMember())
  for index in 0..<overlayMatches { validOverlays[index] = validKernelBootMember(overlays[index]) }
  return .success(
    KernelBootSetInventory(
      kernel: validKernelBootMember(kernel),
      configuration: validKernelBootMember(configuration),
      initProcess: validKernelBootMember(initProcess),
      deviceKitManager: validKernelBootMember(deviceKitManager),
      libTessera: validKernelBootMember(libTessera),
      systemImageRoot: validKernelBootMember(systemImageRoot),
      systemImageRootHash: rootHash,
      drivers: validDrivers, driverCount: driverNames.count,
      deviceTreeOverlays: validOverlays, deviceTreeOverlayCount: overlayMatches,
      initProcessMeasurement: initMeasurement,
      deviceKitManagerMeasurement: deviceKitManagerMeasurement,
      driverMeasurements: driverMeasurements))
}
