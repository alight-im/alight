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

@Test func tlbiOperandsAndStaleLeafInvalidation() {
  let va: UInt64 = 1 << 32
  #expect(armTlbiOperand(.vale1is, va: va, asid: 7) == (UInt64(7) << 48) | (va >> 12))
  #expect(armTlbiOperand(.vae1is, va: va + 1, asid: 7) == nil)
  #expect(armTlbiOperand(.aside1is, va: 0, asid: 7) == UInt64(7) << 48)
  #expect(armTlbiOperand(.aside1is, va: va, asid: 7) == nil)
  #expect(armTlbiOperand(.vmalle1is, va: 0, asid: 0) == 0)
  #expect(armTlbiOperand(.vmalle1is, va: va, asid: 0) == nil)
  let leaf = armUserPageCached(0x40000, write: true, execute: false, lpa2: false, cachePolicy: .writeBack)
  #expect(armStaleLeafInvalidation(leaf: leaf, va: va, asid: 7, cachePolicy: .writeBack, publishedGeneration: 3, currentGeneration: 3) == nil)
  #expect(armStaleLeafInvalidation(leaf: leaf, va: va, asid: 7, cachePolicy: .writeBack, publishedGeneration: 3, currentGeneration: 4) == nil)
  let stale = armStaleLeafInvalidation(leaf: leaf, va: va, asid: 7, cachePolicy: .device, publishedGeneration: 3, currentGeneration: 4)
  #expect(stale?.0 == .vale1is && stale?.1 == (UInt64(7) << 48) | (va >> 12))
}

@Test func stage2TlbiOperands() {
  let ipa: UInt64 = 1 << 20
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: ipa) == ipa >> 12)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: ipa + 1) == nil)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: 0) == nil)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: UInt64(1) << 36) == nil)
  #expect(armStage2TlbiOperand(.vmalls12e1is, ipa: 0) == 0)
  #expect(armStage2TlbiOperand(.vmalls12e1is, ipa: ipa) == nil)
}
