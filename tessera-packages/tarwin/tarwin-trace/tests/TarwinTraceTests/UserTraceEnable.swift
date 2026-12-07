import Synchronization
import Testing

@testable import TarwinTrace

private func publishedWord(_ memory: UnsafeMutableRawBufferPointer) -> UInt64 {
  memory.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.load(ordering: .acquiring)
}

private func bitmapFixture(
  _ body: (inout UserTraceEnableBitmap, UnsafeMutableRawBufferPointer) -> Void
) {
  let bitmap = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
  let references = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 64)
  defer {
    bitmap.deallocate()
    references.deallocate()
  }
  guard UserTraceEnableMemory(region: bitmap, bitmapBytes: 8) != nil,
    var enables = UserTraceEnableBitmap(bitmap: bitmap, references: references)
  else {
    Issue.record("valid bitmap storage refused")
    return
  }
  body(&enables, bitmap)
}

@Test
func userTraceEnableBitmapPublishesAndWithdrawsCategoryBits() {
  bitmapFixture { enables, memory in
    let category = Array("cpu".utf8)
    guard let hash = UserTraceEnableLayout.categoryHash(
      bytes: UInt64(category.count), byte: { category[Int($0)] })
    else {
      Issue.record("valid category refused")
      return
    }
    #expect(!enables.enabled(hash: hash))
    let enabled = enables.enable(hash: hash)
    #expect(enabled)
    #expect(enables.enabled(hash: hash))
    let word = publishedWord(memory)
    #expect(word != 0 && word & (word - 1) == 0)
    let disabled = enables.disable(hash: hash)
    #expect(disabled)
    #expect(!enables.enabled(hash: hash))
    #expect(publishedWord(memory) == 0)
    let repeatedDisable = enables.disable(hash: hash)
    #expect(!repeatedDisable)
  }
}

@Test
func userTraceEnableReferencesSurviveCollidingCategories() {
  bitmapFixture { enables, memory in
    // These hashes differ in a low bit and the corresponding high bit, so the
    // canonical folded bit is the same in this 64-bit bitmap.
    let first: UInt64 = 0
    let second: UInt64 = 1 | (1 << 32)
    #expect(UserTraceEnableLayout.bit(hash: first, bitCount: 64)
      == UserTraceEnableLayout.bit(hash: second, bitCount: 64))
    let firstEnabled = enables.enable(hash: first)
    let secondEnabled = enables.enable(hash: second)
    #expect(firstEnabled && secondEnabled)
    let firstDisabled = enables.disable(hash: first)
    #expect(firstDisabled)
    #expect(enables.enabled(hash: second))
    #expect(publishedWord(memory) != 0)
    let secondDisabled = enables.disable(hash: second)
    #expect(secondDisabled)
    #expect(!enables.enabled(hash: first))
    #expect(publishedWord(memory) == 0)
  }
}

@Test
func userTraceEnableRejectsBadGeometryAndCategories() {
  let bitmap = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
  let shortReferences = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 63)
  let references = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 64)
  defer {
    bitmap.deallocate()
    shortReferences.deallocate()
    references.deallocate()
  }
  #expect(UserTraceEnableBitmap(bitmap: bitmap, references: shortReferences) == nil)
  #expect(UserTraceEnableLayout.categoryHash(bytes: 0, byte: { _ in 97 }) == nil)
  #expect(UserTraceEnableLayout.categoryHash(bytes: 65, byte: { _ in 97 }) == nil)
  #expect(UserTraceEnableLayout.categoryHash(bytes: 1, byte: { _ in 97 }) != nil)
  #expect(!UserTraceEnableLayout.validBitmapBytes(0))
  #expect(!UserTraceEnableLayout.validBitmapBytes(12))
  #expect(UserTraceEnableLayout.validBitmapBytes(8))
}

@Test
func userTraceEnableReaderObservesServiceBitsWithoutMutatingTheSharedBitmap() {
  bitmapFixture { enables, memory in
    let readerStorage = UnsafeRawBufferPointer(memory)
    guard let reader = UserTraceEnableReader(bitmap: readerStorage) else {
      Issue.record("initialized bitmap did not bind its reader")
      return
    }
    let category = Array("network".utf8)
    #expect(!reader.categoryEnabled(
      bytes: UInt64(category.count), byte: { category[Int($0)] }))
    guard let hash = UserTraceEnableLayout.categoryHash(
      bytes: UInt64(category.count), byte: { category[Int($0)] })
    else {
      Issue.record("valid category refused")
      return
    }
    let enabled = enables.enable(hash: hash)
    #expect(enabled)
    #expect(reader.enabled(hash: hash))
    #expect(reader.categoryEnabled(
      bytes: UInt64(category.count), byte: { category[Int($0)] }))
    #expect(!reader.categoryEnabled(bytes: 0, byte: { _ in 0 }))
    let disabled = enables.disable(hash: hash)
    #expect(disabled)
    #expect(!reader.enabled(hash: hash))

    let short = UnsafeRawBufferPointer(start: memory.baseAddress, count: 7)
    #expect(UserTraceEnableReader(bitmap: short) == nil)
  }
}
