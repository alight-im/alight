import TarwinArchRv64
import Testing

@Test func rvUserWordCopyValidatesSpansAndHasNoPartialReadResult() {
  let base: UInt64 = 1 << 32
  let range = base..<(base + 4096)
  var output = [UInt64](repeating: UInt64.max, count: 2)
  let copied = output.withUnsafeMutableBufferPointer { words in
    copyRvUserWords(from: base, range: range, into: words) { address, out in
      out.pointee = address + 5
      return true
    }
  }
  #expect(copied)
  #expect(output == [base + 5, base + 13])

  output = [UInt64](repeating: UInt64.max, count: 2)
  let failed = output.withUnsafeMutableBufferPointer { words in
    copyRvUserWords(from: base, range: range, into: words) { address, out in
      out.pointee = 0xabcd
      return address == base
    }
  }
  #expect(!failed)
  #expect(output == [0, 0])

  output.withUnsafeMutableBufferPointer { words in
    #expect(!copyRvUserWords(from: base + 1, range: range, into: words) { _, _ in true })
    #expect(!copyRvUserWords(from: base, range: 0..<4096, into: words) { _, _ in true })
    #expect(!copyRvUserWords(from: range.upperBound, range: range, into: words) { _, _ in true })
  }

  var exact = [UInt64](repeating: 0, count: 2)
  let exactBoundary = exact.withUnsafeMutableBufferPointer { words in
    copyRvUserWords(from: range.upperBound - 16, range: range, into: words) { _, _ in true }
  }
  #expect(exactBoundary)

  let highBase = (UInt64(1) << 56) - 4096
  let highRange = highBase..<(UInt64(1) << 56)
  var high = [UInt64](repeating: 0, count: 1)
  high.withUnsafeMutableBufferPointer { words in
    #expect(copyRvUserWords(from: highBase, range: highRange, sv57: true, into: words) { _, _ in true })
    #expect(!copyRvUserWords(from: highBase, range: highRange, sv57: false, into: words) { _, _ in true })
  }
}

@Test func zeroLengthRvUserWordCopiesPerformNoAccess() {
  var accesses = 0
  let emptyMutable = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
  let copied = copyRvUserWords(from: 0, range: 0..<0, into: emptyMutable) { _, _ in
    accesses += 1
    return false
  }
  let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
  let written = writeRvUserWords(to: UInt64.max, range: 0..<0, from: empty) { _, _ in
    accesses += 1
    return false
  }
  #expect(copied && written && accesses == 0)
}

@Test func rvUserWordWriteReportsFailureWithoutRewritingCompletedStores() {
  let base: UInt64 = 1 << 32
  let range = base..<(base + 4096)
  let input: [UInt64] = [0x3333, 0x4444]
  var stored: [UInt64] = []
  let failed = input.withUnsafeBufferPointer { words in
    writeRvUserWords(to: base, range: range, from: words) { address, value in
      guard value == 0x3333 else { return false }
      stored.append(value)
      return address == base
    }
  }
  #expect(!failed)
  #expect(stored == [0x3333])

  stored.removeAll()
  let copied = input.withUnsafeBufferPointer { words in
    writeRvUserWords(to: range.upperBound - 16, range: range, from: words) { _, value in
      stored.append(value)
      return true
    }
  }
  #expect(copied)
  #expect(stored == input)

  let rejected = input.withUnsafeBufferPointer { words in
    writeRvUserWords(to: base + 4, range: range, from: words) { _, _ in true }
  }
  #expect(!rejected)
}

@Test func rvUserByteSpanValidationIsExactAndZeroLengthPerformsNoAccess() {
  let range = UInt64(1 << 32)..<UInt64(1 << 40)
  #expect(rvUserByteSpanValid(address: 0, count: 0, in: range))
  #expect(rvUserByteSpanValid(address: range.lowerBound, count: 1, in: range))
  #expect(rvUserByteSpanValid(address: range.upperBound - 8, count: 8, in: range))
  #expect(!rvUserByteSpanValid(address: range.upperBound - 8, count: 9, in: range))
  #expect(!rvUserByteSpanValid(address: range.lowerBound - 1, count: 1, in: range))
  #expect(!rvUserByteSpanValid(address: range.upperBound, count: 1, in: range))
  #expect(!rvUserByteSpanValid(address: UInt64.max, count: 2, in: range))
  #expect(!rvUserByteSpanValid(address: range.lowerBound, count: 1, in: range.lowerBound..<range.lowerBound))
}

@Test func rvUserCopyChunkShapeRequiresCompatibleRelativeAlignment() {
  #expect(rvUserCopyMayUseDoublewords(kernelAddress: 0x1000, userAddress: 0x2000))
  #expect(rvUserCopyMayUseDoublewords(kernelAddress: 0x1003, userAddress: 0x2003))
  #expect(!rvUserCopyMayUseDoublewords(kernelAddress: 0x1000, userAddress: 0x2001))
  #expect(rvUserCopyHeadByteCount(userAddress: 0x2000) == 0)
  #expect(rvUserCopyHeadByteCount(userAddress: 0x2001) == 7)
  #expect(rvUserCopyHeadByteCount(userAddress: 0x2007) == 1)
}

private func completeRvCopyFaults() -> RvExpectedUserCopyFaults {
  RvExpectedUserCopyFaults(
    load8Access: 0x100, load8Fixup: 0x108,
    store8Access: 0x110, store8Fixup: 0x118,
    copyinHeadAccess: 0x200, copyinChunkAccess: 0x208,
    copyinTailAccess: 0x210, copyinByteAccess: 0x218,
    copyinFixup: 0x220,
    copyoutHeadAccess: 0x300, copyoutChunkAccess: 0x308,
    copyoutTailAccess: 0x310, copyoutByteAccess: 0x318,
    copyoutFixup: 0x320)
}

@Test func rvExpectedUserCopyFaultsMatchOnlyExactAccessSymbols() {
  let faults = completeRvCopyFaults()
  #expect(faults.isComplete)
  #expect(faults.fixup(for: 0x100) == 0x108)
  #expect(faults.fixup(for: 0x110) == 0x118)
  #expect(faults.fixup(for: 0x200) == 0x220)
  #expect(faults.fixup(for: 0x208) == 0x220)
  #expect(faults.fixup(for: 0x210) == 0x220)
  #expect(faults.fixup(for: 0x218) == 0x220)
  #expect(faults.fixup(for: 0x300) == 0x320)
  #expect(faults.fixup(for: 0x308) == 0x320)
  #expect(faults.fixup(for: 0x310) == 0x320)
  #expect(faults.fixup(for: 0x318) == 0x320)
  #expect(faults.fixup(for: 0x201) == nil)
  #expect(faults.fixup(for: 0) == nil)
  #expect(RvExpectedUserCopyFaults.empty.isComplete == false)
  #expect(RvExpectedUserCopyFaults.empty.fixup(for: 0x200) == nil)
}

@Test func rvPopulatedUserCopyFaultWordsUseExactLinkOrderAndFailClosed() {
  let words: [UInt64] = [
    0x100, 0x108, 0x110, 0x118,
    0x200, 0x208, 0x210, 0x218, 0x220,
    0x300, 0x308, 0x310, 0x318, 0x320,
    0xdead,
  ]
  let decoded = words.withUnsafeBufferPointer { RvExpectedUserCopyFaults(populatedWords: $0) }
  #expect(decoded == completeRvCopyFaults())
  #expect(decoded?.fixup(for: 0x218) == 0x220)
  #expect(decoded?.fixup(for: 0x318) == 0x320)

  let short = Array(words.prefix(RvExpectedUserCopyFaults.populatedWordCount - 1))
  #expect(short.withUnsafeBufferPointer { RvExpectedUserCopyFaults(populatedWords: $0) } == nil)
  var zeroed = words
  zeroed[8] = 0
  #expect(zeroed.withUnsafeBufferPointer { RvExpectedUserCopyFaults(populatedWords: $0) } == nil)
}
