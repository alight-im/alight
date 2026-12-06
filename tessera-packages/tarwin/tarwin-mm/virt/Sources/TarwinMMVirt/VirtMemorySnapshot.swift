import TarwinMM

/// Logical-object identity as coordination record evidence. Equality of a
/// backing identity is deliberately the backing key alone; this value only
/// names the object entry the memory owner used to reach the storage, so the
/// slot with one added is exact enough and never zero.
func virtObjectEvidence(_ object: MemoryObjectHandle) -> UInt64 {
  UInt64(object.slot) &+ 1
}

/// Backing-coordination key of one exact memory-owner backing identity.
/// Resident frames, compressed blocks, swap generations and pager leases key
/// into their own typed namespaces. Hole backing has no storage at all: it
/// can never be the target of a storage handoff, so its key needs only to be
/// valid and distinct per logical page. It is placed in the legacy namespace
/// exactly because that namespace never collides with typed storage, mixed
/// from the object slot and page so two holes of one object never share a
/// key and reuse of the object slot for another object is still correct:
/// the holes of a dead object die with its mappings.
public func virtBackingKey(of identity: MemoryBackingIdentity, object: MemoryObjectHandle, page: Int)
  -> VirtBackingKey
{
  switch identity.storage {
  case .residentFrame:
    return .residentFrame(UInt64(identity.frame))
  case .compressedBlock:
    guard let compressed = identity.compressed else { return .inactive }
    return .compressedBlock(
      segment: compressed.segmentIdentity, serial: compressed.mutationSerial,
      slot: compressed.slotIndex)
  case .swapSlot:
    return .swapSlot(identity.swapSlot, nonce: identity.swapNonce)
  case .fileLease:
    return .pagerLease(token: identity.leaseToken, physical: identity.leasePhysical)
  case .demandZero, .fileHole:
    var mixed = UInt64(object.slot &+ 1) &* 0x9e37_79b9_7f4a_7c15
    mixed ^= virtAvalanche(UInt64(page) &+ 0x2545_f491_4f6c_dd1d)
    if mixed == 0 { mixed = 1 }
    return VirtBackingKey(kind: .legacy, primary: mixed)
  }
}

/// Complete coordination identity of one memory-owner backing identity. The
/// backing key is what equality and reverse-index ownership use; the object
/// evidence and logical page document the entry through which the serialized
/// memory owner reached that storage. Compositions that already hold a
/// memory-owner backing snapshot use this single bridge rather than
/// reimplementing object evidence or typed storage keying.
public func virtBackingIdentity(
  of identity: MemoryBackingIdentity, object: MemoryObjectHandle, page: Int
) -> VirtBackingIdentity {
  VirtBackingIdentity(
    object: virtObjectEvidence(object), page: page,
    backing: virtBackingKey(of: identity, object: object, page: page),
    objectGeneration: object.coordinationGeneration)
}

/// Transparent large-page evidence of the memory owner, proved through the
/// address space's own promotion scan rather than a second population walk:
/// a proof already establishes the aligned extent inside one uniform mapping,
/// every base page resident and the frames physically contiguous. The largest
/// proven span of the architecture is the evidence; smaller spans remain the
/// translation owner's own fallback decision. Nil when no architecture kind
/// promotes, which is exact evidence that the span is not fully populated or
/// not contiguous rather than a scan this bridge skipped.
public func virtLargePageEvidence(
  at address: UInt64, in addressSpace: borrowing UserAddressSpace,
  objects: borrowing MemoryObjectSpace
) -> VirtLargePageEvidence? {
  // Two candidates per architecture in descending span order, in fixed
  // inline storage: coordination code never allocates.
  var candidates = InlineArray<2, LargePageKind>(repeating: .none)
  switch addressSpace.architecture {
  case .aarch64:
    candidates[0] = .aarch64Block32MiB
    candidates[1] = .aarch64Contiguous2MiB
  case .x64:
    candidates[0] = .x64Page1GiB
    candidates[1] = .x64Page2MiB
  case .rv64:
    candidates[0] = .rv64Page2MiB
    candidates[1] = .rv64Napot64KiB
  }
  for index in candidates.indices {
    let kind = candidates[index]
    guard kind != .none else { continue }
    if let proof = addressSpace.largePagePromotionProof(space: objects, address: address, kind: kind),
      proof.size != 0
    {
      return VirtLargePageEvidence(size: proof.size, aligned: true, fullyPopulated: true)
    }
  }
  return nil
}

/// The serialized memory owner's fault-mapping lookup for one user address
/// (section 13.5, MM-245): the exact snapshot a `VirtFaultDirector` fault
/// transaction is planned from. Every piece comes from the owner's own
/// state in the one serialized instant — mapping extent and protection from
/// the address space, backing identity from the object space with shared
/// aliases already resolved, the guard decision from the address space's
/// interval evidence rather than a second scan, and the mapping generation
/// that publication must still match after backing I/O re-enters.
///
/// Cache policy is the object's live policy. Memory-tag state is reported
/// only where backing storage carries it (compressed and swap storage);
/// for resident memory the tag state is heap policy evidence the integrator
/// joins separately, as `MemoryBackingIdentity` documents.
public func virtMemoryFaultLookup(
  at address: UInt64, in addressSpace: borrowing UserAddressSpace,
  objects: borrowing MemoryObjectSpace
) -> VirtMappingLookup {
  let epoch = addressSpace.mappingEpoch
  guard let info = addressSpace.queryMapping(address) else {
    if let guardHit = addressSpace.guardRegion(containing: address) {
      return guardHit.below
        ? .guardBelow(mappingBase: guardHit.mappingBase)
        : .guardAbove(mappingBase: guardHit.mappingBase)
    }
    return .unmapped
  }
  let pageSize = addressSpace.pageSize
  let pageBase = address - address % pageSize
  let page = Int((info.objectOffset + (pageBase - info.base)) / pageSize)
  guard let backing = objects.backingIdentity(of: info.object, page: page),
    let objectInfo = objects.info(info.object)
  else {
    // A live mapping of a destroyed or out-of-range object entry is owner
    // corruption, not a hole: surface it as backing that resolves nowhere,
    // which the fault planner refuses as a backing failure rather than
    // publishing zero-filled memory.
    return .mapping(
      VirtMappingSnapshot(
        base: info.base, size: info.size,
        readable: false, writable: false, executable: false,
        backing: VirtBackingSnapshot(identity: .inactive, kind: .hole, exclusive: false),
        mappingEpoch: epoch))
  }
  let privateMapping = info.options & UInt32(MemoryCallConstants.mapPrivate) != 0
  let kind: VirtBackingKind
  switch backing.storage {
  case .demandZero:
    kind = .demandZero
  case .fileHole:
    kind = privateMapping ? .filePrivate : .fileShared
  case .residentFrame:
    switch objectInfo.kind {
    case .anonymous, .clone, .shared:
      kind = backing.exclusive ? .resident : .copyOnWrite
    case .file:
      // A file object's resident anonymous frame is privately owned memory:
      // shared-file bytes live in the pager's cache frames, so an anonymous
      // frame here is a copy that replacement has already made private.
      // Copy-on-write ownership still decides exclusivity exactly.
      kind = backing.exclusive ? .resident : .copyOnWrite
    case .physical:
      kind = .physical
    case .contiguous:
      kind = .contiguous
    case .code:
      kind = .code
    case .empty:
      kind = .hole
    }
  case .compressedBlock:
    kind = .compressed
  case .swapSlot:
    kind = .swapped
  case .fileLease:
    kind = privateMapping ? .filePrivate : .fileShared
  }
  var lease: VirtPagerLease? = nil
  if backing.storage == .fileLease {
    lease = VirtPagerLease(
      token: backing.leaseToken, physical: backing.leasePhysical,
      write: backing.leaseWritable, dirty: backing.leaseDirty)
  }
  let identity = virtBackingIdentity(of: backing, object: info.object, page: page)
  let largePage = virtLargePageEvidence(at: address, in: addressSpace, objects: objects)
  return .mapping(
    VirtMappingSnapshot(
      base: info.base, size: info.size,
      readable: info.protection == .read || info.protection == .readWrite
        || info.protection == .readExecute,
      writable: info.protection == .readWrite,
      executable: info.protection == .readExecute,
      backing: VirtBackingSnapshot(
        identity: identity, kind: kind, exclusive: backing.exclusive,
        lease: lease, cachePolicy: objectInfo.cachePolicy, tagged: backing.tagged),
      largePage: largePage,
      mappingEpoch: epoch))
}
