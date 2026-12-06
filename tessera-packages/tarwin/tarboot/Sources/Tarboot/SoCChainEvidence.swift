import KCore
import TarwinBoot

/// The boot storage device as the SoC chain that read the boot sets from it
/// reports it. The raw payload has no storage driver of its own.
public struct SoCBootStorage: Equatable, Sendable {
  public let nvme: Bool
  public let major: UInt16
  public let minor: UInt16
  public let bytes: UInt64
}

/// What only the verified SoC boot chain can tell the raw payload (decision
/// BO-053). Everything the payload can observe itself (memory size, the
/// root of trust, the entropy source, every CPU) is observed, not declared.
public struct SoCChainEvidence: Equatable, Sendable {
  /// The chain verified this payload before running it (section 5.2).
  public let verifiedBoot: Bool
  /// Every DMA-capable device is behind an IOMMU the chain configured.
  public let iommuCoversAll: Bool
  /// Devicetree Specification release the tree conforms to.
  public let treeMajor: UInt16
  public let treeMinor: UInt16
  public let storage: SoCBootStorage
  /// Seconds since 1970-01-01T00:00:00Z from the chain's protected clock.
  public let trustedUTC: Int64
  /// DER of the enrolled Tessera release root, when the device has one.
  public let releaseRoot: SoCMemorySpan?
  /// DER of the root the device owner enrolled, when there is one.
  public let platformRoot: SoCMemorySpan?
  /// Canonical revocation list the chain loaded for this boot.
  public let revocations: SoCMemorySpan
  public let developerMode: Bool
  /// The chain found the device's recovery key combination held at power-on
  /// (section 6.2 rule 3, decision BO-078).
  public let recoveryKey: Bool
}

private func chainSpan<S: ByteSource>(_ tree: S, _ item: FdtItem) -> SoCMemorySpan? {
  guard item.valueLength == 16 else { return nil }
  let span = SoCMemorySpan(
    base: treeBig(tree, at: item.valueAt, bytes: 8),
    length: treeBig(tree, at: item.valueAt + 8, bytes: 8))
  guard span.length > 0, validExtent(span.base, length: span.length) else { return nil }
  return span
}

/// Read the chain's declarations from the `/chosen` node of a complete, valid
/// flattened device tree. Properties, all big-endian:
///
/// - `tarwin,verified-boot`, `tarwin,iommu-covers-all`,
///   `tarwin,developer-mode`, `tarwin,recovery-key`: present with an empty
///   value, or absent.
/// - `tarwin,devicetree-specification`: two 32-bit cells, major and minor.
/// - `tarwin,boot-storage`: 32-bit kind (1 NVMe, 2 UFS), 32-bit major, 32-bit
///   minor, 64-bit byte count.
/// - `tarwin,utc`: one 64-bit count of seconds.
/// - `tarwin,release-root`, `tarwin,platform-root`, `tarwin,revocations`: two
///   64-bit words, physical base and byte count.
///
/// The specification, storage, clock and revocation list are required, and
/// at least one root. A malformed tree, a second `/chosen`, a repeated
/// property, a value of another size or shape, or overlapping extents refuse
/// everything: nil is returned and the platform is not admitted.
public func socChainEvidence<S: ByteSource>(_ tree: S) -> SoCChainEvidence? {
  var cursor = openTree(tree)
  var inChosen = false, foundChosen = false
  var verified = false, iommu = false, developer = false, recoveryKey = false
  var specification: (UInt16, UInt16)?
  var storage: SoCBootStorage?
  var utc: Int64?
  var release: SoCMemorySpan?, platform: SoCMemorySpan?, revocations: SoCMemorySpan?
  func flag(_ item: FdtItem, _ seen: inout Bool) -> Bool {
    guard !seen, item.valueLength == 0 else { return false }
    seen = true
    return true
  }
  func span(_ item: FdtItem, _ slot: inout SoCMemorySpan?) -> Bool {
    guard slot == nil, let value = chainSpan(tree, item) else { return false }
    slot = value
    return true
  }
  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return nil }
    if item.token == 1, cursor.depth == 2 {
      inChosen = treeName(tree, at: item.nameAt, length: item.nameLength, "chosen")
      if inChosen {
        guard !foundChosen else { return nil }
        foundChosen = true
      }
    }
    if item.token == 2, cursor.depth == 1 { inChosen = false }
    guard inChosen, cursor.depth == 2, item.token == 3 else { continue }
    func named(_ key: StaticString) -> Bool {
      treeName(tree, at: item.nameAt, length: item.nameLength, key)
    }
    if named("tarwin,verified-boot") {
      guard flag(item, &verified) else { return nil }
    } else if named("tarwin,iommu-covers-all") {
      guard flag(item, &iommu) else { return nil }
    } else if named("tarwin,developer-mode") {
      guard flag(item, &developer) else { return nil }
    } else if named("tarwin,recovery-key") {
      guard flag(item, &recoveryKey) else { return nil }
    } else if named("tarwin,devicetree-specification") {
      guard specification == nil, item.valueLength == 8,
        let major = UInt16(exactly: treeBig(tree, at: item.valueAt, bytes: 4)),
        let minor = UInt16(exactly: treeBig(tree, at: item.valueAt + 4, bytes: 4))
      else { return nil }
      specification = (major, minor)
    } else if named("tarwin,boot-storage") {
      let kind = item.valueLength == 20 ? treeBig(tree, at: item.valueAt, bytes: 4) : 0
      guard storage == nil, kind == 1 || kind == 2,
        let major = UInt16(exactly: treeBig(tree, at: item.valueAt + 4, bytes: 4)),
        let minor = UInt16(exactly: treeBig(tree, at: item.valueAt + 8, bytes: 4))
      else { return nil }
      storage = SoCBootStorage(
        nvme: kind == 1, major: major, minor: minor,
        bytes: treeBig(tree, at: item.valueAt + 12, bytes: 8))
    } else if named("tarwin,utc") {
      guard utc == nil, item.valueLength == 8,
        let seconds = Int64(exactly: treeBig(tree, at: item.valueAt, bytes: 8))
      else { return nil }
      utc = seconds
    } else if named("tarwin,release-root") {
      guard span(item, &release) else { return nil }
    } else if named("tarwin,platform-root") {
      guard span(item, &platform) else { return nil }
    } else if named("tarwin,revocations") {
      guard span(item, &revocations) else { return nil }
    }
  }
  guard let specification, let storage, let utc, let revocations,
    release != nil || platform != nil
  else { return nil }
  func disjoint(_ x: SoCMemorySpan?, _ y: SoCMemorySpan?) -> Bool {
    guard let x, let y else { return true }
    return !spansOverlap(x, y)
  }
  guard disjoint(release, platform), disjoint(release, revocations),
    disjoint(platform, revocations)
  else { return nil }
  return SoCChainEvidence(
    verifiedBoot: verified, iommuCoversAll: iommu,
    treeMajor: specification.0, treeMinor: specification.1, storage: storage,
    trustedUTC: utc, releaseRoot: release, platformRoot: platform,
    revocations: revocations, developerMode: developer, recoveryKey: recoveryKey)
}

/// The section 5.2 facts of a SoC platform: the chain's declarations joined
/// with what the payload observed. `memoryBytes` is the sum of the device
/// tree's memory banks; `rootOfTrust` is true only when the payload itself
/// exchanged commands with a TPM 2.0 or DICE secure element;
/// `monotonicCounter` and `sealedStorage` only when those exact root-of-trust
/// objects answered their evidence commands; `entropySource` only when the
/// payload drew bytes from a hardware source. A raw payload exists for phones
/// and tablets, so the platform is mobile.
public func socPlatformFacts(
  chain: SoCChainEvidence, memoryBytes: UInt64, rootOfTrust: Bool,
  monotonicCounter: Bool, sealedStorage: Bool, entropySource: Bool
) -> PlatformFacts {
  PlatformFacts(
    mobile: true, uefi: false, verified: chain.verifiedBoot,
    firmwareMajor: 0, firmwareMinor: 0,
    tableMajor: chain.treeMajor, tableMinor: chain.treeMinor,
    iommuCoversAll: chain.iommuCoversAll, protectedRoot: rootOfTrust,
    monotonicCounter: monotonicCounter, sealedStorage: sealedStorage,
    entropySource: entropySource, memoryBytes: memoryBytes,
    storageBytes: chain.storage.bytes, nvme: chain.storage.nvme,
    storageMajor: chain.storage.major, storageMinor: chain.storage.minor)
}

/// The trust-store decision for a SoC boot: the exact DER of a chain's root
/// names a signer class only when it is byte-for-byte one of the roots the
/// boot chain enrolled. `release` and `platform` are those roots' bytes.
public func socEnrolledSignerClass(
  root: UnsafeRawBufferPointer,
  release: UnsafeRawBufferPointer?, platform: UnsafeRawBufferPointer?
) -> BootSignerClass? {
  func same(_ enrolled: UnsafeRawBufferPointer?) -> Bool {
    guard let enrolled, !enrolled.isEmpty, enrolled.count == root.count else { return false }
    var different: UInt8 = 0
    for index in 0..<root.count { different |= enrolled[index] ^ root[index] }
    return different == 0
  }
  if same(release) { return .tesseraRelease }
  if same(platform) { return .userPlatform }
  return nil
}
