import KCore
import TarwinArchAarch64
import Testing

@Test func descriptorTests() {
  let rx = armUserPage(0x8000, write: false, execute: true, lpa2: false)
  #expect(rx == 0x0020_0000_0000_8fc3)
  #expect(armUserPage(0x8000, write: true, execute: true, lpa2: false) == 0)
  #expect(armUserPage(1, write: false, execute: false, lpa2: false) == 0)
  #expect(armUserPage(0, write: false, execute: false, lpa2: true) == 0)
  #expect(armWalkIndex(0x3ffc000, level: 3) == 2047)
  #expect(armWalkIndex(0x2000000, level: 2) == 1)
}

@Test func cachePolicyAttributes() {
  let base = armUserPage(0x8000, write: true, execute: false, lpa2: false)
  #expect(base == armUserPageCached(0x8000, write: true, execute: false, lpa2: false, cachePolicy: .writeBack))
  #expect(base & 0x1c == 0)
  let device = armUserPageCached(0x8000, write: true, execute: false, lpa2: false, cachePolicy: .device)
  #expect(device == base | (1 << 2))
  let combining = armUserPageCached(0x8000, write: true, execute: false, lpa2: false, cachePolicy: .writeCombining)
  #expect(combining == base | (2 << 2))
  let uncached = armUserPageCached(0x8000, write: true, execute: false, lpa2: false, cachePolicy: .uncached)
  #expect(uncached == base | (3 << 2))
  #expect(armUserPageCached(1, write: true, execute: false, lpa2: false, cachePolicy: .device) == 0)
  #expect(armUserPageCached(0x8000, write: true, execute: true, lpa2: false, cachePolicy: .device) == 0)
  #expect(armCacheMair & 0xff == 0xff)
  #expect((armCacheMair >> 8) & 0xff == 0x00)
  #expect((armCacheMair >> 16) & 0xff == 0x44)
  #expect((armCacheMair >> 24) & 0xff == 0x04)
  #expect(armUserLeafMatchesCachePolicy(base, cachePolicy: .writeBack))
  #expect(!armUserLeafMatchesCachePolicy(base, cachePolicy: .device))
  #expect(armUserLeafMatchesCachePolicy(device, cachePolicy: .device))
  #expect(armUserLeafMatchesCachePolicy(combining, cachePolicy: .writeCombining))
  #expect(armUserLeafMatchesCachePolicy(uncached, cachePolicy: .uncached))
  #expect(!armUserLeafMatchesCachePolicy(uncached, cachePolicy: .writeCombining))
  #expect(!armUserLeafMatchesCachePolicy(0, cachePolicy: .writeBack))
}
