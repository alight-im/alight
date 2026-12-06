import TarwinArchRv64
import Testing

private func translationCapabilities(sv57: Bool = false, pbmt: Bool = true) -> RvIOMMUCapabilities? {
  var raw = UInt64(0x10)
    | UInt64(1) << 9 | UInt64(1) << 10
    | UInt64(1) << 22
    | UInt64(56) << 32
  if sv57 { raw |= UInt64(1) << 11 }
  if pbmt { raw |= UInt64(1) << 15 }
  return RvIOMMUCapabilities(rawValue: raw)
}

private func withDomain(
  pages: Int = 8,
  physical: UInt64 = 0x8800_0000,
  sv57: Bool = false,
  _ body: (inout RvIOMMUTranslation, UnsafeMutableRawBufferPointer) throws -> Void
) rethrows {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: pages * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var domain = RvIOMMUTranslation(backing: backing, physical: physical, sv57: sv57) else {
    Issue.record("IOMMU translation domain")
    return
  }
  try body(&domain, backing)
}

@Test func iommuTranslationInstallsReadsAndRemovesIsolatedHostMappings() throws {
  let capabilities = try #require(translationCapabilities())
  let permissions = try #require(RvIOMMUPermissions(read: true, write: true))
  try withDomain { domain, _ in
    let inserted = domain.insert(
      iova: 0x4000_0000, physical: 0x9000_0000,
      permissions: permissions, capabilities: capabilities)
    #expect(inserted)
    let leafValue = domain.translation(at: 0x4000_0000)
    let leaf = try #require(leafValue)
    #expect(leaf & 1 != 0)
    #expect(leaf & 2 != 0)
    #expect(leaf & 4 != 0)
    #expect(leaf & 16 != 0)
    #expect(leaf & 64 != 0)
    #expect(leaf & 128 != 0)
    #expect(leaf & 32 == 0)
    #expect((leaf >> 10) << 12 == 0x9000_0000)
    let neighbor = domain.translation(at: 0x4000_1000)
    #expect(neighbor == nil)
    let removed = domain.remove(iova: 0x4000_0000)
    #expect(removed == leaf)
    let afterRemove = domain.translation(at: 0x4000_0000)
    #expect(afterRemove == nil)
    let removedAgain = domain.remove(iova: 0x4000_0000)
    #expect(removedAgain == nil)
  }
}

@Test func iommuTranslationRefusesOverlapSelfReachabilityAndReservedPermissionsWithoutMutation() throws {
  let capabilities = try #require(translationCapabilities())
  let permissions = try #require(RvIOMMUPermissions(read: true, write: false))
  try withDomain { domain, backing in
    let inserted = domain.insert(
      iova: 0x5000_0000, physical: 0x9100_0000,
      permissions: permissions, capabilities: capabilities)
    #expect(inserted)
    let before = Array(backing.bindMemory(to: UInt64.self))
    let overlapping = domain.insert(
      iova: 0x5000_0000, physical: 0x9200_0000,
      permissions: permissions, capabilities: capabilities)
    let selfReachable = domain.insert(
      iova: 0x5000_1000, physical: 0x8800_0000,
      permissions: permissions, capabilities: capabilities)
    let misaligned = domain.insert(
      iova: 1, physical: 0x9300_0000,
      permissions: permissions, capabilities: capabilities)
    #expect(!overlapping)
    #expect(!selfReachable)
    #expect(!misaligned)
    let after = Array(backing.bindMemory(to: UInt64.self))
    #expect(after == before)
    #expect(RvIOMMUPermissions(read: false, write: true) == nil)
    #expect(RvIOMMUPermissions(read: false, write: false) == nil)
  }
}

@Test func iommuTranslationScalesAcrossRadixBranchesAndTracksTableConsumption() throws {
  let capabilities = try #require(translationCapabilities())
  let permissions = try #require(RvIOMMUPermissions(read: true, write: true))
  try withDomain(pages: 20) { domain, _ in
    var insertedCount = 0
    for index in 0..<UInt64(96) {
      let iova = (index % 8) << 30 | index << 12
      if domain.insert(
        iova: iova, physical: 0x9400_0000 + index * 4096,
        permissions: permissions, capabilities: capabilities)
      { insertedCount += 1 }
    }
    #expect(insertedCount == 96)
    let usedPages = domain.usedPages
    #expect(usedPages > 2)
    var matching = 0
    for index in 0..<UInt64(96) {
      let iova = (index % 8) << 30 | index << 12
      if let leaf = domain.translation(at: iova),
        (leaf >> 10) << 12 == 0x9400_0000 + index * 4096
      { matching += 1 }
    }
    #expect(matching == 96)
    var removed = 0
    for index in stride(from: UInt64(0), to: 96, by: 2) {
      let iova = (index % 8) << 30 | index << 12
      if domain.remove(iova: iova) != nil { removed += 1 }
    }
    #expect(removed == 48)
    var remaining = 0
    for index in stride(from: UInt64(1), to: 96, by: 2) {
      let iova = (index % 8) << 30 | index << 12
      if domain.translation(at: iova) != nil { remaining += 1 }
    }
    #expect(remaining == 48)
  }
}

@Test func iommuTranslationSupportsAlignedLargeLeavesAndSv57HighAperture() throws {
  let capabilities48 = try #require(translationCapabilities())
  let capabilities57 = try #require(translationCapabilities(sv57: true))
  let permissions = try #require(RvIOMMUPermissions(read: true, write: true))
  try withDomain { domain, _ in
    let inserted = domain.insert(
      iova: 0x6000_0000, physical: 0x9800_0000,
      permissions: permissions, largePageLevel: .page2MiB,
      capabilities: capabilities48)
    #expect(inserted)
    let leafValue = domain.translation(at: 0x6000_0000)
    let leaf = try #require(leafValue)
    #expect(leaf & 0xe != 0)
    let misaligned = domain.insert(
      iova: 0x6020_0000, physical: 0x9800_1000,
      permissions: permissions, largePageLevel: .page2MiB,
      capabilities: capabilities48)
    #expect(!misaligned)
  }
  try withDomain(sv57: true) { domain, _ in
    let high = UInt64(1) << 50
    let inserted = domain.insert(
      iova: high, physical: 0x9a00_0000,
      permissions: permissions, capabilities: capabilities57)
    #expect(inserted)
    let translated = domain.translation(at: high)
    #expect(translated != nil)
  }
}

@Test func iommuPBMTRefusesAttributesTheUnitDoesNotImplement() throws {
  let capabilities = try #require(translationCapabilities(pbmt: false))
  let permissions = try #require(RvIOMMUPermissions(read: true, write: true))
  try withDomain { domain, _ in
    let device = domain.insert(
      iova: 0x7000_0000, physical: 0x9c00_0000,
      permissions: permissions, cachePolicy: .device,
      capabilities: capabilities)
    let ordinary = domain.insert(
      iova: 0x7000_0000, physical: 0x9c00_0000,
      permissions: permissions, cachePolicy: .writeBack,
      capabilities: capabilities)
    #expect(!device)
    #expect(ordinary)
  }
}
