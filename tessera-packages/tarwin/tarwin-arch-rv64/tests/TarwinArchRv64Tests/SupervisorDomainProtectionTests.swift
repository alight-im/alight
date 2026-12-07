import TarwinArchRv64
import Testing

private func memoryProtectionCapabilities(
  physicalAddressBits: UInt8 = 56,
  supervisorDomainIDBits: UInt8 = 6,
  smmpt43: Bool = true,
  smmpt52: Bool = true,
  smmpt64: Bool = true,
  features: RvOptionalProcessorFeatures = .smmtt
) -> RvMemoryProtectionCapabilities? {
  RvMemoryProtectionCapabilities(
    commonFeatures: features,
    physicalAddressBits: physicalAddressBits,
    supervisorDomainIDBits: supervisorDomainIDBits,
    supportsSmmpt43: smmpt43,
    supportsSmmpt52: smmpt52,
    supportsSmmpt64: smmpt64)
}

private func withMemoryProtectionTable(
  mode: RvMemoryProtectionMode = .smmpt43,
  pages: Int = 32,
  physical: UInt64 = 0x1000_0000,
  _ body: (inout RvMemoryProtectionTable, UnsafeMutableRawBufferPointer) throws -> Void
) rethrows {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: pages * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var table = RvMemoryProtectionTable(backing: backing, physical: physical, mode: mode) else {
    Issue.record("memory protection table construction")
    return
  }
  try body(&table, backing)
}

private func backingWords(_ backing: UnsafeMutableRawBufferPointer) -> [UInt64] {
  Array(backing.bindMemory(to: UInt64.self))
}

@Test func memoryProtectionPermissionsFollowArchitecturalXWRParity() {
  var admitted = 0
  for raw in UInt8(0)..<8 {
    let permission = RvMemoryProtectionPermissions(rawValue: raw)
    if raw == 2 || raw == 6 {
      #expect(permission == nil)
    } else if let permission {
      admitted += 1
      #expect(permission.read == (raw & 1 != 0))
      #expect(permission.write == (raw & 2 != 0))
      #expect(permission.execute == (raw & 4 != 0))
      #expect(permission.allows(.read) == permission.read)
      #expect(permission.allows(.write) == permission.write)
      #expect(permission.allows(.execute) == permission.execute)
    }
  }
  #expect(admitted == 6)
  #expect(RvMemoryProtectionPermissions(read: false, write: true, execute: false) == nil)
  #expect(RvMemoryProtectionPermissions(read: false, write: false, execute: false) == .noAccess)
}

@Test func memoryProtectionRegisterRoundTripsAndRejectsMalformedEvidence() throws {
  let capabilities = try #require(memoryProtectionCapabilities())
  let root = UInt64(0x1234_8000)
  let register = try #require(RvMemoryProtectionRegister(
    mode: .smmpt52, supervisorDomainID: 0x35, physicalRoot: root,
    capabilities: capabilities))
  let decoded = try #require(RvMemoryProtectionRegister(
    word: register.word, capabilities: capabilities))
  #expect(decoded == register)
  #expect(decoded.mode == .smmpt52)
  #expect(decoded.supervisorDomainID == 0x35)
  #expect(decoded.physicalRoot == root)
  #expect(rvMemoryProtectionPublicationAccepted(
    intended: register, readback: register.word, capabilities: capabilities))
  #expect(!rvMemoryProtectionPublicationAccepted(
    intended: register, readback: register.word ^ (UInt64(1) << 52),
    capabilities: capabilities))

  #expect(RvMemoryProtectionRegister(
    word: register.word | (UInt64(1) << 44), capabilities: capabilities) == nil)
  #expect(RvMemoryProtectionRegister(
    word: register.word | (UInt64(1) << 59), capabilities: capabilities) == nil)
  #expect(RvMemoryProtectionRegister(
    mode: .bare, supervisorDomainID: 0, physicalRoot: root,
    capabilities: capabilities) == nil)
  #expect(RvMemoryProtectionRegister(
    mode: .smmpt43, supervisorDomainID: 0, physicalRoot: 0,
    capabilities: capabilities) != nil)
  #expect(RvMemoryProtectionRegister(
    mode: .smmpt64, supervisorDomainID: 0, physicalRoot: root + 4096,
    capabilities: capabilities) == nil)
  #expect(RvMemoryProtectionRegister(
    mode: .smmpt43, supervisorDomainID: 0, physicalRoot: root,
    capabilities: try #require(memoryProtectionCapabilities(smmpt43: false))) == nil)
  #expect(memoryProtectionCapabilities(features: []) == nil)
  #expect(memoryProtectionCapabilities(supervisorDomainIDBits: 7) == nil)
  #expect(memoryProtectionCapabilities(physicalAddressBits: 0) == nil)
  #expect(memoryProtectionCapabilities(physicalAddressBits: 24) != nil)
}

@Test func memoryProtectionRegisterAndFenceValidateWidthsAndOperandZero() throws {
  let capabilities = try #require(memoryProtectionCapabilities(
    physicalAddressBits: 44, supervisorDomainIDBits: 3))
  #expect(RvMemoryProtectionRegister(
    mode: .smmpt43, supervisorDomainID: 7, physicalRoot: 0x1000_0000,
    capabilities: capabilities) != nil)
  #expect(RvMemoryProtectionRegister(
    mode: .smmpt43, supervisorDomainID: 8, physicalRoot: 0x1000_0000,
    capabilities: capabilities) == nil)
  #expect(RvMemoryProtectionRegister(
    mode: .smmpt43, supervisorDomainID: 1, physicalRoot: UInt64(1) << 44,
    capabilities: capabilities) == nil)

  #expect(RvMemoryProtectionFenceScope(
    physicalAddress: nil, supervisorDomainID: nil, capabilities: capabilities)?.global == true)
  #expect(RvMemoryProtectionFenceScope(
    physicalAddress: 0x2000, supervisorDomainID: 3, capabilities: capabilities) != nil)
  #expect(RvMemoryProtectionFenceScope(
    physicalAddress: 0, supervisorDomainID: 3, capabilities: capabilities) == nil)
  #expect(RvMemoryProtectionFenceScope(
    physicalAddress: 0x2000, supervisorDomainID: 0, capabilities: capabilities) == nil)
  #expect(RvMemoryProtectionFenceScope(
    physicalAddress: UInt64(1) << 44, supervisorDomainID: 3,
    capabilities: capabilities) == nil)
}

@Test func memoryProtectionEntryEncodingHasArchitecturalMalformedBoundaries() throws {
  let child = try #require(rvMemoryProtectionNonleafEntry(childPhysical: 0x2345_0000))
  guard case .nonleaf(let ppn) = rvMemoryProtectionEntryDecode(child) else {
    Issue.record("nonleaf MPTE decode")
    return
  }
  #expect(ppn == 0x23450)
  #expect(rvMemoryProtectionNonleafEntry(childPhysical: 0x1234) == nil)
  #expect(rvMemoryProtectionEntryDecode(child | 4) == .malformed)
  #expect(rvMemoryProtectionEntryDecode(child | (UInt64(1) << 54)) == .malformed)

  var permissions = RvMemoryProtectionLeafPermissions.denyAll
  permissions = try #require(permissions.replacing(0, with: .readWrite))
  permissions = try #require(permissions.replacing(15, with: .executeOnly))
  let leaf = rvMemoryProtectionLeafEntry(permissions)
  guard case .leaf(let decodedPermissions) = rvMemoryProtectionEntryDecode(leaf) else {
    Issue.record("leaf MPTE decode")
    return
  }
  #expect(decodedPermissions.permission(at: 0) == .readWrite)
  #expect(decodedPermissions.permission(at: 1) == .noAccess)
  #expect(decodedPermissions.permission(at: 15) == .executeOnly)
  #expect(rvMemoryProtectionEntryDecode(leaf | 0x8) == .malformed)
  #expect(rvMemoryProtectionEntryDecode(leaf | (UInt64(1) << 56)) == .malformed)

  let malformedTupleLeaf = UInt64(1) | 2 | (UInt64(1) << 8) | (UInt64(2) << 11)
  #expect(rvMemoryProtectionEntryDecode(malformedTupleLeaf) == .malformed)
  let napot = try #require(rvMemoryProtectionNapotLeafEntry(.readExecute))
  #expect(rvMemoryProtectionEntryDecode(napot) == .napotLeaf(.readExecute, group: 4))
  #expect(rvMemoryProtectionNapotLeafEntry(.readOnly, group: 3) == nil)
  #expect(rvMemoryProtectionEntryDecode((napot & ~(UInt64(0xf) << 12)) | (UInt64(3) << 12)) == .malformed)
  #expect(rvMemoryProtectionEntryDecode(napot | (UInt64(1) << 11)) == .malformed)
  #expect(rvMemoryProtectionEntryDecode(napot | (UInt64(1) << 16)) == .malformed)
}

@Test func memoryProtectionTablePublishesExactIndependentPagePermissions() throws {
  withMemoryProtectionTable { table, _ in
    let base = UInt64(0x2000_0000)
    #expect(table.lookup(physical: base, access: .read) == .fault(.invalidEntry))
    let publishedReadWrite = table.publish(physical: base, level: 0, permissions: .readWrite)
    #expect(publishedReadWrite)
    #expect(table.lookup(physical: base, access: .read) == .allowed(.readWrite))
    #expect(table.lookup(physical: base, access: .write) == .allowed(.readWrite))
    #expect(table.lookup(physical: base, access: .execute) == .permissionDenied(.readWrite))
    #expect(table.lookup(physical: base + 0x1000, access: .read) == .permissionDenied(.noAccess))

    let publishedExecuteOnly = table.publish(physical: base + 0x1000, level: 0, permissions: .executeOnly)
    #expect(publishedExecuteOnly)
    #expect(table.lookup(physical: base + 0x1000, access: .execute) == .allowed(.executeOnly))
    #expect(table.lookup(physical: base + 0x1000, access: .read) == .permissionDenied(.executeOnly))
    #expect(table.lookup(physical: base, access: .write) == .allowed(.readWrite))

    let publishedReadExecute = table.publish(physical: base, level: 0, permissions: .readExecute)
    #expect(publishedReadExecute)
    #expect(table.lookup(physical: base, access: .execute) == .allowed(.readExecute))
    #expect(table.lookup(physical: base, access: .write) == .permissionDenied(.readExecute))
    #expect(table.lookup(physical: base + 0x1000, access: .execute) == .allowed(.executeOnly))

    let publishedNoAccess = table.publish(physical: base, level: 0, permissions: .noAccess)
    #expect(publishedNoAccess)
    #expect(table.lookup(physical: base, access: .read) == .permissionDenied(.noAccess))
  }
}

@Test func memoryProtectionTableHonorsLargeGranulesAndNonMutatingRefusals() throws {
  withMemoryProtectionTable { table, backing in
    let twoMiB = UInt64(2) << 20
    let oneGiB = UInt64(1) << 30
    let publishedLargeLeaf = table.publish(physical: 0x4000_0000, level: 1, permissions: .readOnly)
    #expect(publishedLargeLeaf)
    #expect(table.lookup(physical: 0x4000_0000, access: .read) == .allowed(.readOnly))
    #expect(table.lookup(physical: 0x4000_0000 + twoMiB - 1, access: .read) == .allowed(.readOnly))
    #expect(table.lookup(physical: 0x4000_0000 + twoMiB, access: .read) == .permissionDenied(.noAccess))
    let misalignedLargeLeaf = table.publish(physical: 0x4000_1000, level: 1, permissions: .readWrite)
    #expect(!misalignedLargeLeaf)

    let rootLeafBase = oneGiB * 18
    let publishedRootLeaf = table.publish(physical: rootLeafBase, level: 2, permissions: .executeOnly)
    #expect(publishedRootLeaf)
    #expect(table.lookup(physical: rootLeafBase, access: .execute) == .allowed(.executeOnly))
    #expect(table.lookup(physical: rootLeafBase + oneGiB - 1, access: .execute) == .allowed(.executeOnly))
    #expect(table.lookup(physical: rootLeafBase, access: .write) == .permissionDenied(.executeOnly))

    let before = backingWords(backing)
    let crossedLargeLeaf = table.publish(physical: 0x4000_0000, level: 0, permissions: .readWrite)
    let misalignedPage = table.publish(physical: 1, level: 0, permissions: .readWrite)
    let invalidLevel = table.publish(physical: 0x5000_0000, level: 9, permissions: .readWrite)
    #expect(!crossedLargeLeaf)
    #expect(!misalignedPage)
    #expect(!invalidLevel)
    #expect(backingWords(backing) == before)
  }
}

@Test func memoryProtectionTableEnforcesModeAddressBoundaries() throws {
  withMemoryProtectionTable(mode: .smmpt43) { table, _ in
    let boundary = UInt64(1) << 43
    let outside43 = table.publish(physical: boundary, level: 0, permissions: .readOnly)
    #expect(!outside43)
    #expect(table.lookup(physical: boundary, access: .read) == .fault(.addressOutsidePhysicalSpace))
  }

  withMemoryProtectionTable(mode: .smmpt52, pages: 48) { table, _ in
    let above43 = UInt64(1) << 43
    let boundary52 = UInt64(1) << 52
    let publishedAbove43 = table.publish(physical: above43, level: 0, permissions: .readOnly)
    #expect(publishedAbove43)
    #expect(table.lookup(physical: above43, access: .read) == .allowed(.readOnly))
    let outside52 = table.publish(physical: boundary52, level: 0, permissions: .readOnly)
    #expect(!outside52)
    #expect(table.lookup(physical: boundary52, access: .read) == .fault(.addressOutsidePhysicalSpace))
  }

  withMemoryProtectionTable(mode: .smmpt64, pages: 48) { table, _ in
    let high = UInt64(0xffff_ffff_ffff_f000)
    let publishedHigh = table.publish(physical: high, level: 0, permissions: .readExecute)
    #expect(publishedHigh)
    #expect(table.lookup(physical: high, access: .execute) == .allowed(.readExecute))
    #expect(table.lookup(physical: high, access: .write) == .permissionDenied(.readExecute))
  }

  let rootOnly4KAligned = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { rootOnly4KAligned.deallocate() }
  let rejectedMisalignedRoot = RvMemoryProtectionTable(
    backing: rootOnly4KAligned, physical: 0x1000_1000, mode: .smmpt64) == nil
  #expect(rejectedMisalignedRoot)
  let zeroRootAccepted = RvMemoryProtectionTable(
    backing: rootOnly4KAligned, physical: 0, mode: .smmpt43) != nil
  #expect(zeroRootAccepted)
}

@Test func memoryProtectionTableFixedBackingRefusalIsNonMutating() {
  withMemoryProtectionTable(pages: 2) { table, backing in
    let before = backingWords(backing)
    let initialFrames = table.usedFrames
    let published = table.publish(
      physical: 0x2000_0000, level: 0, permissions: .readWrite)
    #expect(!published)
    #expect(table.usedFrames == initialFrames)
    #expect(backingWords(backing) == before)
  }
}

@Test func memoryProtectionTableWalksHandcraftedNAPOTAndRejectsMalformedTables() throws {
  try withMemoryProtectionTable { table, backing in
    let words = backing.bindMemory(to: UInt64.self)
    let napot = try #require(rvMemoryProtectionNapotLeafEntry(.readWriteExecute))
    for index in 0..<32 { words[index] = napot }
    #expect(table.lookup(physical: 0x1234, access: .write) == .allowed(.readWriteExecute))
    #expect(table.lookup(physical: UInt64(1) << 32, access: .execute) == .allowed(.readWriteExecute))
    #expect(table.lookup(physical: (UInt64(1) << 39) - 1, access: .execute) == .allowed(.readWriteExecute))

    words[0] = UInt64(1) | 2 | (UInt64(1) << 8) | (UInt64(2) << 11)
    #expect(table.lookup(physical: 0x1234, access: .read) == .fault(.malformedEntry))

    words[0] = 1 | 2 | 8
    #expect(table.lookup(physical: 0x1234, access: .read) == .fault(.malformedEntry))

    words[0] = 0
    #expect(table.lookup(physical: 0x1234, access: .read) == .fault(.invalidEntry))
  }
}

@Test func memoryProtectionTableMaintainsSparsePermissionsAtScale() throws {
  withMemoryProtectionTable(mode: .smmpt52, pages: 160) { table, _ in
    let choices: [RvMemoryProtectionPermissions] = [
      .readOnly, .readWrite, .executeOnly, .readExecute,
    ]
    var published: [(physical: UInt64, permission: RvMemoryProtectionPermissions)] = []
    var success = 0
    for index in 0..<160 {
      let branch = UInt64(index / 16)
      let slot = UInt64(index % 16)
      let physical = (branch << 25) | (slot << 16) | (slot << 12)
      let permission = choices[index % choices.count]
      if table.publish(physical: physical, level: 0, permissions: permission) {
        success += 1
        published.append((physical, permission))
      }
    }
    #expect(success == published.count)
    #expect(published.count == 160)

    var matching = 0
    for item in published {
      let access: RvMemoryProtectionAccess = item.permission.write ? .write
        : item.permission.execute ? .execute : .read
      if table.lookup(physical: item.physical, access: access) == .allowed(item.permission) {
        matching += 1
      }
    }
    #expect(matching == published.count)

    var withdrawn = 0
    for index in stride(from: 0, to: published.count, by: 3) {
      let item = published[index]
      if table.publish(physical: item.physical, level: 0, permissions: .noAccess),
        table.lookup(physical: item.physical, access: .read) == .permissionDenied(.noAccess)
      { withdrawn += 1 }
    }
    #expect(withdrawn == (published.count + 2) / 3)

    var surviving = 0
    for index in 0..<published.count where index % 3 != 0 {
      let item = published[index]
      let access: RvMemoryProtectionAccess = item.permission.write ? .write
        : item.permission.execute ? .execute : .read
      if table.lookup(physical: item.physical, access: access) == .allowed(item.permission) {
        surviving += 1
      }
    }
    #expect(surviving == published.count - withdrawn)
  }
}
