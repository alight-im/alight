import KCore
import TarwinArchRv64
import Testing

@Test func descriptorTests() {
  #expect(rvUserPage(0x3000, write: true, execute: false) == 0xc17)
  #expect(rvUserPage(0x3000, write: false, execute: true) == 0xc1b)
  #expect(rvUserPage(1, write: true, execute: false) == 0)
  #expect(rvUserPage(0, write: true, execute: true) == 0)
  #expect(rvUserPage(UInt64(1) << 56, write: false, execute: false) == 0)
  #expect(rvWalkIndex(0x3fe0_0000, levelFromLeaf: 1, sv57: false) == 511)
  #expect(rvWalkIndex(0, levelFromLeaf: 4, sv57: false) == 512)
}

@Test func cachePolicyPbmtAttributes() {
  let base = rvUserPage(0x2000, write: true, execute: false)
  #expect(base == rvUserPageCached(0x2000, write: true, execute: false, cachePolicy: .writeBack))
  #expect(base & (UInt64(3) << 61) == 0)
  let combining = rvUserPageCached(0x2000, write: true, execute: false, cachePolicy: .writeCombining)
  #expect(combining == base | (UInt64(1) << 61))
  let uncached = rvUserPageCached(0x2000, write: true, execute: false, cachePolicy: .uncached)
  #expect(uncached == combining)
  let device = rvUserPageCached(0x2000, write: true, execute: false, cachePolicy: .device)
  #expect(device == base | (UInt64(2) << 61))
  #expect(rvUserPageCached(1, write: true, execute: false, cachePolicy: .device) == 0)
  #expect(rvUserLeafMatchesCachePolicy(base, cachePolicy: .writeBack))
  #expect(!rvUserLeafMatchesCachePolicy(base, cachePolicy: .device))
  #expect(rvUserLeafMatchesCachePolicy(combining, cachePolicy: .writeCombining))
  #expect(rvUserLeafMatchesCachePolicy(combining, cachePolicy: .uncached))
  #expect(rvUserLeafMatchesCachePolicy(device, cachePolicy: .device))
  #expect(!rvUserLeafMatchesCachePolicy(device, cachePolicy: .uncached))
  #expect(!rvUserLeafMatchesCachePolicy(0, cachePolicy: .writeBack))
}
