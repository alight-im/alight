// Volume key derivation and use for Tarwin §25.7 and TRFS.md's trusted
// storage transform. A volume key object names a backend-held AES-256-XTS
// key pair; neither half ever exists in clear in kernel memory.

/// Trusted geometry and epoch of one encrypted volume instance. The partition
/// identifier is a nonzero 128-bit value assigned by trusted platform configuration,
/// stored as two little-endian 64-bit words in the canonical derivation
/// context. Geometry is validated once here rather than separately by every
/// mount and key user.
public struct FilesystemVolumeIdentity: Equatable, Sendable {
  public let partitionLow: UInt64
  public let partitionHigh: UInt64
  public let firstSector: UInt64
  public let sectorCount: UInt64
  public let keyEpoch: UInt64

  public init?(
    partitionLow: UInt64, partitionHigh: UInt64,
    firstSector: UInt64, sectorCount: UInt64, keyEpoch: UInt64
  ) {
    guard (partitionLow != 0 || partitionHigh != 0), sectorCount != 0,
      firstSector <= UInt64.max - sectorCount
  else { return nil }
    self.partitionLow = partitionLow
    self.partitionHigh = partitionHigh
    self.firstSector = firstSector
    self.sectorCount = sectorCount
    self.keyEpoch = keyEpoch
  }
}

private let filesystemKeyDomain: StaticString = "Tarwin TRFS XTS key v1"
private let filesystemKeyCipherAES256XTS: UInt32 = 1
private let filesystemKeySectorBytes: UInt32 = 4096

/// Exact size of the canonical volume-key derivation context.
public func filesystemVolumeKeyContextByteCount() -> Int {
  // Domain and NUL, 128-bit partition identity, three u64 geometry/epoch
  // fields, and u32 logical-sector size plus u32 cipher-suite identifier.
  filesystemKeyDomain.utf8CodeUnitCount + 1 + 16 + 24 + 8
}

private func writeVolumeU32(_ value: UInt32, into output: UnsafeMutableRawBufferPointer, at position: inout Int) {
  for byte in 0..<4 {
    output[position] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
    position += 1
  }
}

private func writeVolumeU64(_ value: UInt64, into output: UnsafeMutableRawBufferPointer, at position: inout Int) {
  for byte in 0..<8 {
    output[position] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
    position += 1
  }
}

/// Write the exact context a trusted key backend must use to derive the two
/// halves of one AES-256-XTS key pair. The encoding is fixed binary, not a
/// schema: changing any partition, geometry or epoch bit necessarily changes
/// the context. Returns the exact byte count or nil for short output.
public func writeFilesystemVolumeKeyContext(
  _ identity: FilesystemVolumeIdentity,
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  let needed = filesystemVolumeKeyContextByteCount()
  guard output.count >= needed else { return nil }
  var position = 0
  for index in 0..<filesystemKeyDomain.utf8CodeUnitCount {
    output[position] = filesystemKeyDomain.utf8Start[index]
    position += 1
  }
  output[position] = 0
  position += 1
  writeVolumeU64(identity.partitionLow, into: output, at: &position)
  writeVolumeU64(identity.partitionHigh, into: output, at: &position)
  writeVolumeU64(identity.firstSector, into: output, at: &position)
  writeVolumeU64(identity.sectorCount, into: output, at: &position)
  writeVolumeU64(identity.keyEpoch, into: output, at: &position)
  writeVolumeU32(filesystemKeySectorBytes, into: output, at: &position)
  writeVolumeU32(filesystemKeyCipherAES256XTS, into: output, at: &position)
  return position == needed ? position : nil
}

/// One kernel key object bound to the exact volume identity whose bits were
/// used in its derivation. The wrapper is the mount-time enforcement point:
/// handing the object to a different partition, geometry or key epoch would
/// silently decrypt with the wrong key, so only an exact identity can use it.
public struct FilesystemVolumeKey: ~Copyable {
  private var object: KernelKey
  public let identity: FilesystemVolumeIdentity

  init(object: consuming KernelKey, identity: FilesystemVolumeIdentity) {
    self.object = object
    self.identity = identity
  }

  /// The kernel object's identity. This is not the backend reference and
  /// carrying it to another object grants no operation authority.
  public var objectID: UInt64 { object.id }

  /// Run one trusted backend operation only when the trusted mount identity
  /// is exactly the identity whose bits derived this key. The non-copyable
  /// object itself never leaves the wrapper; the backend receives only its
  /// opaque reference and the caller receives only the operation result.
  public func operate<Result>(
    forMount mountIdentity: FilesystemVolumeIdentity,
    _ operation: (UInt64) -> Result?
  ) -> Result? {
    guard mountIdentity == identity else { return nil }
    return object.operate(operation)
  }

  /// Retire the unique key object owned by this wrapper. As with `KernelKey`,
  /// false reports uncertain backend zeroization but never leaves the object
  /// usable.
  public mutating func retireKey(zeroizeReference: (UInt64) -> Bool) -> Bool {
    object.retire(zeroizeReference: zeroizeReference)
  }

  /// Encode one partition-relative sector index as the 128-bit little-endian
  /// XTS data-unit sequence number required by TRFS. The sector must belong
  /// to this volume; callers translate partition-relative addresses before
  /// asking for a tweak and never put an absolute device LBA here.
  public func tweak(
    partitionRelativeSector: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    filesystemXTSTweak(
      identity: identity, partitionRelativeSector: partitionRelativeSector,
      into: output)
  }
}

/// Encode the XTS tweak for a sector inside `identity`. The value is the
/// 128-bit little-endian integer of the partition-relative index: the low
/// 64 bits carry the index on current systems and the high 64 bits are zero.
public func filesystemXTSTweak(
  identity: FilesystemVolumeIdentity,
  partitionRelativeSector: UInt64,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard partitionRelativeSector < identity.sectorCount, output.count >= 16 else { return false }
  var position = 0
  writeVolumeU64(partitionRelativeSector, into: output, at: &position)
  writeVolumeU64(0, into: output, at: &position)
  return true
}

/// Derive and mint the nonexportable AES-256-XTS key pair for one volume and
/// epoch through the trusted kernel or secure-element backend.
///
/// `derive` is backend code, never user or driver code. It receives the
/// parent key object's opaque backend reference and a borrowed canonical
/// context, derives both independent AES-256 halves inside the kernel keyring
/// or secure element, and returns the nonzero opaque reference of that paired
/// key object. It must not return key bytes, retain the context pointer, or
/// publish a half-created object on failure. `objectID` is minted by the
/// kernel object system. Parent keys may be the hardware root, a boot-sealed
/// key after unsealing, or an unlocked per-user key; an existing filesystem
/// key is never a derivation parent. The context is erased before return.
public func deriveFilesystemVolumeKey(
  parent: borrowing KernelKey,
  identity: FilesystemVolumeIdentity,
  objectID: UInt64,
  contextStorage: UnsafeMutableRawBufferPointer,
  derive: (UInt64, UnsafeRawBufferPointer) -> UInt64?
) -> FilesystemVolumeKey? {
  guard objectID != 0, parent.kind != .filesystem,
    let contextCount = writeFilesystemVolumeKeyContext(identity, into: contextStorage)
  else { return nil }
  defer {
    for index in 0..<contextCount { contextStorage[index] = 0 }
  }
  let context = UnsafeRawBufferPointer(start: contextStorage.baseAddress, count: contextCount)
  guard let reference = parent.operate({ reference in derive(reference, context) }),
    reference != 0,
    let object = KernelKey(id: objectID, kind: .filesystem, reference: reference)
  else { return nil }
  return FilesystemVolumeKey(object: object, identity: identity)
}

/// Derive the volume key inside the kernel keyring: the software backend of
/// `deriveFilesystemVolumeKey` for a parent key the kernel holds itself. The
/// two AES-256 halves are derived from the parent and the canonical volume
/// context into a storage-pair key that only `KernelKeyring.withStoragePair`
/// lends, to the storage transform. `contextStorage` is caller scratch and is
/// refused before it is written or erased when it overlaps the keyring's
/// pinned backing.
public func deriveFilesystemVolumeKey(
  parent: borrowing KernelKey,
  identity: FilesystemVolumeIdentity,
  objectID: UInt64,
  contextStorage: UnsafeMutableRawBufferPointer,
  keyring: inout KernelKeyring
) -> FilesystemVolumeKey? {
  guard keyring.storageIsDisjoint(from: UnsafeRawBufferPointer(contextStorage))
  else { return nil }
  return deriveFilesystemVolumeKey(
    parent: parent, identity: identity, objectID: objectID, contextStorage: contextStorage
  ) { reference, context in
    keyring.derive(from: reference, context: context, as: .storagePair)
  }
}
