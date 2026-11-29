import KCore
import TarwinArchX64
import Testing

@Test func descriptorTests() {
  #expect(x64UserPage(0x3000, paBits: 48, write: true, execute: false) == 0x8000_0000_0000_3007)
  #expect(x64UserPage(0x3000, paBits: 48, write: false, execute: true) == 0x3005)
  #expect(x64UserPage(4095, paBits: 48, write: true, execute: false) == 0)
  #expect(x64UserPage(0, paBits: 48, write: true, execute: true) == 0)
  #expect(x64UserPage(UInt64(1) << 40, paBits: 40, write: false, execute: true) == 0)
  #expect(x64WalkIndex(0x1ff000, levelFromLeaf: 0, la57: false) == 511)
  #expect(x64WalkIndex(UInt64(1) << 48, levelFromLeaf: 4, la57: true) == 1)
}

@Test func cachePolicyPatAttributes() {
  let base = x64UserPage(0x2000, paBits: 52, write: true, execute: false)
  #expect(base == x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .writeBack))
  #expect(base & 0x98 == 0)
  let combining = x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .writeCombining)
  #expect(combining == base | 0x90)
  let uncached = x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .uncached)
  #expect(uncached == base | 0x18)
  let device = x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .device)
  #expect(device == uncached)
  #expect(x64UserPageCached(1, paBits: 52, write: true, execute: false, cachePolicy: .device) == 0)
  #expect(x64CachePat & 0xff == 0x06)
  #expect((x64CachePat >> 24) & 0xff == 0x00)
  #expect((x64CachePat >> 48) & 0xff == 0x01)
  #expect(x64UserLeafMatchesCachePolicy(base, cachePolicy: .writeBack))
  #expect(!x64UserLeafMatchesCachePolicy(base, cachePolicy: .uncached))
  #expect(x64UserLeafMatchesCachePolicy(combining, cachePolicy: .writeCombining))
  #expect(x64UserLeafMatchesCachePolicy(uncached, cachePolicy: .uncached))
  #expect(x64UserLeafMatchesCachePolicy(uncached, cachePolicy: .device))
  #expect(!x64UserLeafMatchesCachePolicy(combining, cachePolicy: .uncached))
  #expect(!x64UserLeafMatchesCachePolicy(0, cachePolicy: .writeBack))
}

@Test func invlpgInvpcidAndStaleLeafInvalidation() {
  let va: UInt64 = 0x0000_7f80_0000_0000
  #expect(x64InvlpgCanonical(va, la57: false) == va)
  #expect(x64InvlpgCanonical(va + 1, la57: false) == nil)
  #expect(x64InvlpgCanonical(0x0010_0000_0000_0000, la57: false) == nil)
  #expect(x64InvlpgCanonical(0xffff_8000_0000_0000, la57: false) == 0xffff_8000_0000_0000)
  let zero = x64InvpcidDescriptor(.individualAddress, pcid: 5, va: va, la57: false)
  #expect(zero?.0 == 5 && zero?.1 == va)
  #expect(x64InvpcidDescriptor(.individualAddress, pcid: 0x1000, va: va, la57: false) == nil)
  #expect(x64InvpcidDescriptor(.singleContext, pcid: 5, va: va, la57: false) == nil)
  let all = x64InvpcidDescriptor(.allExceptGlobal, pcid: 0, va: 0, la57: false)
  #expect(all?.0 == 0 && all?.1 == 0)
  let leaf = x64UserPageCached(0x2000, paBits: 52, write: true, execute: false, cachePolicy: .writeBack)
  #expect(x64StaleLeafInvalidation(leaf: leaf, va: va, la57: false, cachePolicy: .writeBack, publishedGeneration: 1, currentGeneration: 1) == nil)
  #expect(x64StaleLeafInvalidation(leaf: leaf, va: va, la57: false, cachePolicy: .writeBack, publishedGeneration: 1, currentGeneration: 2) == nil)
  #expect(x64StaleLeafInvalidation(leaf: leaf, va: va, la57: false, cachePolicy: .writeCombining, publishedGeneration: 1, currentGeneration: 2) == va)
}
