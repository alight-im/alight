import KCore

/// A required, fixed-overlay-namespace or installation-policy-selected member
/// of a boot set.
public enum BootSetMemberRole: Equatable, Sendable {
  case kernel
  case configuration
  case initProcess
  case deviceKitManager
  case libTessera
  case systemImageRoot
  case bootDriver(Int)
  case deviceTreeOverlay(Int)
}

/// Why boot-set inventory authentication stopped. The loader never falls
/// back to another member after one of these failures: fallback would turn a
/// damaged signed boot set into ambiguous boot authority.
public enum BootSetAuthenticationRefusal: Equatable, Sendable {
  case invalidDriverPolicy
  /// The authenticated configuration requests a debug-only command option
  /// without the authenticated debug-image flag. Masking such a bit would
  /// hide corruption of the signed security relation; the set is refused.
  case debugOnlyKernelOptionsOnNonDebugImage
  case archiveSignatureInvalid
  case invalidArchive
  case missing(BootSetMemberRole)
  case compressed(BootSetMemberRole)
  case malformed(BootSetMemberRole)
  case digestInvalid(BootSetMemberRole)
  /// More than the bounded boot inventory's sixteen deterministic overlay
  /// positions are present. Nothing in the archive is interpreted as overlay
  /// authority in this case.
  case tooManyDeviceTreeOverlays
  case scratchUnavailable
}

/// The boot-set members tarboot may use after authentication.
///
/// Member extents still refer to the pinned immutable archive. They are not
/// executable images or trusted file content by themselves; image format,
/// target, signature notes and loader records are checked by their consumers.
public struct BootSetInventory {
  public private(set) var kernel: BootMember
  public private(set) var configuration: BootMember
  public private(set) var initProcess: BootMember
  public private(set) var deviceKitManager: BootMember
  public private(set) var libTessera: BootMember
  public private(set) var systemImageRoot: BootMember
  public private(set) var systemImageRootHash: InlineArray<32, UInt8>
  public private(set) var driverCount: Int
  public private(set) var deviceTreeOverlayCount: Int
  private var drivers: InlineArray<16, BootMember>
  private var deviceTreeOverlays: InlineArray<16, BootMember>

  init(
    kernel: BootMember, configuration: BootMember, initProcess: BootMember,
    deviceKitManager: BootMember, libTessera: BootMember, systemImageRoot: BootMember,
    systemImageRootHash: InlineArray<32, UInt8>, drivers: InlineArray<16, BootMember>,
    driverCount: Int, deviceTreeOverlays: InlineArray<16, BootMember>,
    deviceTreeOverlayCount: Int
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
  }

  /// The installation-policy boot-device driver at load-order `index`.
  public func bootDriver(_ index: Int) -> BootMember? {
    guard index >= 0, index < driverCount else { return nil }
    return drivers[index]
  }

  /// The authenticated device-tree overlay at deterministic application-order
  /// `index` (the boot set's bytewise-sorted `dtoverlays/` order).
  public func deviceTreeOverlay(_ index: Int) -> BootMember? {
    guard index >= 0, index < deviceTreeOverlayCount else { return nil }
    return deviceTreeOverlays[index]
  }
}

/// A boot set whose complete inventory and release configuration have been
/// authenticated under one archive-signature verification.
public struct AuthenticatedBootSet {
  public var inventory: BootSetInventory
  public var configuration: BootConfiguration

  public init(inventory: BootSetInventory, configuration: BootConfiguration) {
    self.inventory = inventory
    self.configuration = configuration
  }
}

public enum BootSetAuthentication {
  case authenticated(AuthenticatedBootSet)
  case refused(BootSetAuthenticationRefusal)
}

private struct RawDriverName: ByteSource {
  let bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(bytes.count))
    return bytes[Int(offset)]
  }
}

private func rawPathEquals(_ raw: UnsafeRawBufferPointer, _ literal: StaticString) -> Bool {
  guard raw.count == literal.utf8CodeUnitCount else { return false }
  for i in 0..<raw.count where raw[i] != literal.utf8Start[i] { return false }
  return true
}

private func sameRawPath(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Bool {
  guard a.count == b.count else { return false }
  for i in 0..<a.count where a[i] != b[i] { return false }
  return true
}

private func rawPathHasPrefix(_ raw: UnsafeRawBufferPointer, _ prefix: StaticString) -> Bool {
  guard raw.count > prefix.utf8CodeUnitCount else { return false }
  for i in 0..<prefix.utf8CodeUnitCount where raw[i] != prefix.utf8Start[i] { return false }
  return true
}

private func archivePathEquals<S: ByteSource>(
  _ archive: S, offset: UInt64, length: UInt64, literal: StaticString
) -> Bool {
  guard length == UInt64(literal.utf8CodeUnitCount) else { return false }
  for i in 0..<length where archive.byteAt(offset + i) != literal.utf8Start[Int(i)] { return false }
  return true
}

private func archivePathEqualsRaw<S: ByteSource>(
  _ archive: S, offset: UInt64, length: UInt64, raw: UnsafeRawBufferPointer
) -> Bool {
  guard length == UInt64(raw.count) else { return false }
  for i in 0..<raw.count where archive.byteAt(offset + UInt64(i)) != raw[i] { return false }
  return true
}

private func archivePathHasPrefix<S: ByteSource>(
  _ archive: S, offset: UInt64, length: UInt64, prefix: StaticString
) -> Bool {
  let count = UInt64(prefix.utf8CodeUnitCount)
  guard length > count else { return false }
  for i in 0..<count where archive.byteAt(offset + i) != prefix.utf8Start[Int(i)] { return false }
  return true
}

private func validDriverPolicy(_ driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>) -> Bool {
  guard !driverNames.isEmpty, driverNames.count <= 16 else { return false }
  for index in 0..<driverNames.count {
    let raw = driverNames[index]
    guard raw.count > 0, raw.count <= 256, raw.baseAddress != nil else { return false }
    let source = RawDriverName(bytes: raw)
    guard archivePath(source, start: 0, length: UInt64(raw.count)) else { return false }
    if rawPathEquals(raw, "kernel") || rawPathEquals(raw, "boot.json")
      || rawPathEquals(raw, "tessera.init") || rawPathEquals(raw, "devicekit.manager")
      || rawPathEquals(raw, "LibTessera") || rawPathEquals(raw, "system.trfs.root")
      || rawPathHasPrefix(raw, "dtoverlays/")
    {
      return false
    }
    for prior in 0..<index where sameRawPath(driverNames[prior], raw) { return false }
  }
  return true
}

private func inventoryFailure(
  _ member: BootMember, role: BootSetMemberRole, archiveSize: UInt64
) -> BootSetAuthenticationRefusal? {
  guard member.found else { return .missing(role) }
  guard member.compression == 0 else { return .compressed(role) }
  guard member.size > 0, member.stored == member.size,
    validExtent(member.offset, length: member.size),
    member.offset + member.size <= archiveSize,
    validExtent(member.digestAt, length: 32), member.digestAt + 32 <= archiveSize
  else { return .malformed(role) }
  return nil
}

private func memberDigestMatches<S: ByteSource>(
  _ archive: S, member: BootMember,
  memberDigest: (S, UInt64, UInt64, UnsafeRawBufferPointer) -> Bool
) -> Bool {
  var expected = InlineArray<32, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &expected) { bytes in
    for i in 0..<32 { bytes[i] = archive.byteAt(member.digestAt + UInt64(i)) }
  }
  return withUnsafeBytes(of: expected) { bytes in
    memberDigest(archive, member.offset, member.size, bytes)
  }
}

private func validMember(_ member: BootMember) -> BootMember {
  var result = member
  result.validArchive = true
  return result
}

/// Authenticate a complete boot-set inventory and its canonical release
/// configuration with one scan of the pinned immutable archive.
///
/// Tarwin boot sets are uncompressed: zstd is a delivery-container option,
/// but boot authentication must compare each BLAKE3 digest with the exact
/// bytes tarboot consumes. `driverNames` is trusted installation policy in
/// load order, not archive input. It names one to sixteen distinct valid
/// archive paths, each at most 256 bytes and disjoint from every required
/// role spelling. The policy memory only needs to remain stable for this
/// call.
///
/// `archiveSignature` must authorize the complete immutable archive under
/// the platform key chain before any archive content is interpreted.
/// Members below the fixed `dtoverlays/` namespace are the platform's
/// device-tree overlays in bytewise archive-path order; at most sixteen are
/// supported by this bounded no-allocation inventory. They share no path with
/// a policy-named boot driver. `memberDigest` must compare the BLAKE3-256 of
/// the exact uncompressed payload extent with all 32 directory bytes in
/// constant time. Digests are requested in deterministic role order: kernel,
/// configuration, init, DeviceKit manager, LibTessera, system root, drivers
/// in load order, then overlays in application order. `scratch` is private
/// exclusive loader storage of at least 4,096 bytes,
/// disjoint from the archive, used only to copy `boot.json` once before
/// parsing. After signature policy parsing, the configuration must also
/// satisfy this train's debug-only command-option security relation; a
/// non-debug image requesting those bits is exact authentication evidence,
/// never a configuration tarboot may mask or measure.
@unsafe public func authenticateBootSet<S: ByteSource>(
  archive: S,
  driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
  scratch: UnsafeMutableRawBufferPointer,
  allowedKernelOptions: () -> UInt64,
  flagBit: (UnsafeRawBufferPointer) -> UInt8?,
  archiveSignature: (S) -> Bool,
  memberDigest: (S, UInt64, UInt64, UnsafeRawBufferPointer) -> Bool
) -> BootSetAuthentication {
  guard validDriverPolicy(driverNames) else { return .refused(.invalidDriverPolicy) }
  guard archiveSignature(archive) else { return .refused(.archiveSignatureInvalid) }

  var kernel = emptyMember()
  var configurationMember = emptyMember()
  var initProcess = emptyMember()
  var deviceKitManager = emptyMember()
  var libTessera = emptyMember()
  var systemImageRoot = emptyMember()
  var drivers = InlineArray<16, BootMember>(repeating: emptyMember())
  var overlays = InlineArray<16, BootMember>(repeating: emptyMember())
  var overlayMatches = 0

  guard scanBootArchive(archive, visit: { entry in
    if archivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "kernel")
    {
      kernel = entry.member
    } else if archivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "boot.json")
    {
      configurationMember = entry.member
    } else if archivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "tessera.init")
    {
      initProcess = entry.member
    } else if archivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "devicekit.manager")
    {
      deviceKitManager = entry.member
    } else if archivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "LibTessera")
    {
      libTessera = entry.member
    } else if archivePathEquals(
      archive, offset: entry.pathOffset, length: entry.pathLength, literal: "system.trfs.root")
    {
      systemImageRoot = entry.member
    }
    if archivePathHasPrefix(
      archive, offset: entry.pathOffset, length: entry.pathLength, prefix: "dtoverlays/")
    {
      if overlayMatches < 16 { overlays[overlayMatches] = entry.member }
      overlayMatches += 1
    }
    for index in 0..<driverNames.count
    where archivePathEqualsRaw(
      archive, offset: entry.pathOffset, length: entry.pathLength, raw: driverNames[index])
    {
      drivers[index] = entry.member
    }
  }) else { return .refused(.invalidArchive) }
  guard overlayMatches <= 16 else { return .refused(.tooManyDeviceTreeOverlays) }

  let archiveSize = archive.byteCount()
  func failure(
    _ member: BootMember, _ role: BootSetMemberRole
  ) -> BootSetAuthenticationRefusal? {
    inventoryFailure(member, role: role, archiveSize: archiveSize)
  }

  if let error = failure(kernel, .kernel) { return .refused(error) }
  if let error = failure(configurationMember, .configuration) { return .refused(error) }
  if let error = failure(initProcess, .initProcess) { return .refused(error) }
  if let error = failure(deviceKitManager, .deviceKitManager) { return .refused(error) }
  if let error = failure(libTessera, .libTessera) { return .refused(error) }
  if let error = failure(systemImageRoot, .systemImageRoot) { return .refused(error) }
  guard systemImageRoot.size == 32 else { return .refused(.malformed(.systemImageRoot)) }
  for index in 0..<driverNames.count {
    if let error = failure(drivers[index], .bootDriver(index)) { return .refused(error) }
  }
  for index in 0..<overlayMatches {
    if let error = failure(overlays[index], .deviceTreeOverlay(index)) { return .refused(error) }
  }
  guard configurationMember.size <= 4096 else { return .refused(.malformed(.configuration)) }
  guard scratch.count >= 4096, scratch.baseAddress != nil else { return .refused(.scratchUnavailable) }

  func digestFailure(_ member: BootMember, _ role: BootSetMemberRole) -> BootSetAuthenticationRefusal? {
    memberDigestMatches(archive, member: member, memberDigest: memberDigest) ? nil : .digestInvalid(role)
  }
  if let error = digestFailure(kernel, .kernel) { return .refused(error) }
  if let error = digestFailure(configurationMember, .configuration) { return .refused(error) }
  if let error = digestFailure(initProcess, .initProcess) { return .refused(error) }
  if let error = digestFailure(deviceKitManager, .deviceKitManager) { return .refused(error) }
  if let error = digestFailure(libTessera, .libTessera) { return .refused(error) }
  if let error = digestFailure(systemImageRoot, .systemImageRoot) { return .refused(error) }
  for index in 0..<driverNames.count {
    if let error = digestFailure(drivers[index], .bootDriver(index)) { return .refused(error) }
  }
  for index in 0..<overlayMatches {
    if let error = digestFailure(overlays[index], .deviceTreeOverlay(index)) { return .refused(error) }
  }

  var rootHash = InlineArray<32, UInt8>(repeating: 0)
  var rootNonzero = false
  for i in 0..<32 {
    let byte = archive.byteAt(systemImageRoot.offset + UInt64(i))
    rootHash[i] = byte
    if byte != 0 { rootNonzero = true }
  }
  guard rootNonzero else { return .refused(.malformed(.systemImageRoot)) }

  let configurationLength = Int(configurationMember.size)
  for i in 0..<configurationLength {
    scratch[i] = archive.byteAt(configurationMember.offset + UInt64(i))
  }
  let configurationBytes = UnsafeRawBufferPointer(rebasing: scratch[..<configurationLength])
  guard let configuration = parseBootConfiguration(
    configurationBytes, allowedKernelOptions: allowedKernelOptions(), flagBit: flagBit)
  else { return .refused(.malformed(.configuration)) }
  guard validBootCommandOptionSecurityRelation(
    flags: configuration.flags, kernelOptions: configuration.kernelOptions)
  else { return .refused(.debugOnlyKernelOptionsOnNonDebugImage) }

  var validDrivers = InlineArray<16, BootMember>(repeating: emptyMember())
  for index in 0..<driverNames.count { validDrivers[index] = validMember(drivers[index]) }
  var validOverlays = InlineArray<16, BootMember>(repeating: emptyMember())
  for index in 0..<overlayMatches { validOverlays[index] = validMember(overlays[index]) }
  let inventory = BootSetInventory(
    kernel: validMember(kernel),
    configuration: validMember(configurationMember),
    initProcess: validMember(initProcess),
    deviceKitManager: validMember(deviceKitManager),
    libTessera: validMember(libTessera),
    systemImageRoot: validMember(systemImageRoot),
    systemImageRootHash: rootHash,
    drivers: validDrivers,
    driverCount: driverNames.count,
    deviceTreeOverlays: validOverlays,
    deviceTreeOverlayCount: overlayMatches)
  return .authenticated(AuthenticatedBootSet(inventory: inventory, configuration: configuration))
}

/// Authenticate a boot set using tarboot's own streaming BLAKE3-256 member
/// digest implementation.
///
/// This is the production no-allocation composition of `authenticateBootSet`:
/// it never imports or links the hosted kernel loader merely to hash boot-set
/// members. `digestScratch` is caller-owned private storage reused across the
/// deterministic member sequence and is reset before each member. All other
/// closure contracts are unchanged: the archive signature is still the
/// platform key-chain boundary and flag/option policy still comes from the
/// authenticated kernel image.
@unsafe public func authenticateBootSetWithBlake3<S: ByteSource>(
  archive: S,
  driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
  scratch: UnsafeMutableRawBufferPointer,
  digestScratch: inout BootBlake3Scratch,
  allowedKernelOptions: () -> UInt64,
  flagBit: (UnsafeRawBufferPointer) -> UInt8?,
  archiveSignature: (S) -> Bool
) -> BootSetAuthentication {
  authenticateBootSet(
    archive: archive,
    driverNames: driverNames,
    scratch: scratch,
    allowedKernelOptions: allowedKernelOptions,
    flagBit: flagBit,
    archiveSignature: archiveSignature,
    memberDigest: { source, offset, size, expected in
      bootMemberDigestMatches(
        source, offset: offset, length: size, expected: expected,
        scratch: &digestScratch)
    })
}

/// Authenticate a boot set whose archive source proves exact bounded bulk
/// copies, using tarboot's streaming BLAKE3-256 member digest implementation.
///
/// This is the same authentication state machine and digest semantics as the
/// unconstrained `authenticateBootSetWithBlake3`. The specialization only
/// changes transport cost: each member is read in bounded chunks rather than
/// through one source call per byte, and a failed bulk copy is digest failure
/// evidence. Archive-structure parsing still uses the byte-source interface
/// because TIRA directory fields are small scalar and path records.
@unsafe public func authenticateBootSetWithBlake3<S: BootBulkByteSource>(
  archive: S,
  driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
  scratch: UnsafeMutableRawBufferPointer,
  digestScratch: inout BootBlake3Scratch,
  allowedKernelOptions: () -> UInt64,
  flagBit: (UnsafeRawBufferPointer) -> UInt8?,
  archiveSignature: (S) -> Bool
) -> BootSetAuthentication {
  authenticateBootSet(
    archive: archive,
    driverNames: driverNames,
    scratch: scratch,
    allowedKernelOptions: allowedKernelOptions,
    flagBit: flagBit,
    archiveSignature: archiveSignature,
    memberDigest: { source, offset, size, expected in
      bootMemberDigestMatchesBulk(
        source, offset: offset, length: size, expected: expected,
        scratch: &digestScratch)
    })
}
