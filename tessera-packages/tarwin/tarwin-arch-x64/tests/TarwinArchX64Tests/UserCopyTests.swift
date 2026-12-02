import TarwinArchX64
import Testing

@Test func x64UserWordCopyValidatesSpansAndHasNoPartialReadResult() {
  let base: UInt64 = 1 << 32
  let range = base..<(base + 4096)
  var output = [UInt64](repeating: UInt64.max, count: 2)
  let copied = output.withUnsafeMutableBufferPointer { words in
    copyX64UserWords(from: base, range: range, into: words) { address, out in
      out.pointee = address + 7
      return true
    }
  }
  #expect(copied)
  #expect(output == [base + 7, base + 15])

  output = [UInt64](repeating: UInt64.max, count: 2)
  let failed = output.withUnsafeMutableBufferPointer { words in
    copyX64UserWords(from: base, range: range, into: words) { address, out in
      out.pointee = 0x1234
      return address == base
    }
  }
  #expect(!failed)
  #expect(output == [0, 0])

  output = [UInt64](repeating: UInt64.max, count: 2)
  let rejected = output.withUnsafeMutableBufferPointer { words in
    copyX64UserWords(from: range.upperBound - 8, range: range, into: words) { _, _ in true }
  }
  #expect(!rejected)
  #expect(output == [UInt64.max, UInt64.max])
  output.withUnsafeMutableBufferPointer { words in
    #expect(!copyX64UserWords(from: base + 1, range: range, into: words) { _, _ in true })
    #expect(!copyX64UserWords(from: base, range: 0..<4096, into: words) { _, _ in true })
    let empty = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
    #expect(!copyX64UserWords(from: base, range: range, into: empty) { _, _ in true })
  }

  var exact = [UInt64](repeating: 0, count: 2)
  let exactBoundary = exact.withUnsafeMutableBufferPointer { words in
    copyX64UserWords(from: range.upperBound - 16, range: range, into: words) { _, _ in true }
  }
  #expect(exactBoundary)

  let highBase = (UInt64(1) << 56) - 4096
  let highRange = highBase..<(UInt64(1) << 56)
  var high = [UInt64](repeating: 0, count: 1)
  high.withUnsafeMutableBufferPointer { words in
    #expect(copyX64UserWords(from: highBase, range: highRange, la57: true, into: words) { _, _ in true })
    #expect(!copyX64UserWords(from: highBase, range: highRange, la57: false, into: words) { _, _ in true })
  }
}

@Test func x64UserWordWriteReportsFailureWithoutRewritingCompletedStores() {
  let base: UInt64 = 1 << 32
  let range = base..<(base + 4096)
  let input: [UInt64] = [0x1111, 0x2222]
  var stored: [UInt64] = []
  let failed = input.withUnsafeBufferPointer { words in
    writeX64UserWords(to: base, range: range, from: words) { address, value in
      guard value == 0x1111 else { return false }
      stored.append(value)
      return address == base
    }
  }
  #expect(!failed)
  #expect(stored == [0x1111])

  stored.removeAll()
  let copied = input.withUnsafeBufferPointer { words in
    writeX64UserWords(to: range.upperBound - 16, range: range, from: words) { _, value in
      stored.append(value)
      return true
    }
  }
  #expect(copied)
  #expect(stored == input)

  let rejected = input.withUnsafeBufferPointer { words in
    writeX64UserWords(to: base + 4, range: range, from: words) { _, _ in true }
  }
  #expect(!rejected)
}

@Test func x64UserByteSpanValidationIsExactAndZeroLengthPerformsNoAccess() {
  let range = UInt64(1 << 32)..<UInt64(1 << 40)
  #expect(x64UserByteSpanValid(address: 0, count: 0, in: range))
  #expect(x64UserByteSpanValid(address: range.lowerBound, count: 1, in: range))
  #expect(x64UserByteSpanValid(address: range.upperBound - 8, count: 8, in: range))
  #expect(!x64UserByteSpanValid(address: range.upperBound - 8, count: 9, in: range))
  #expect(!x64UserByteSpanValid(address: range.lowerBound - 1, count: 1, in: range))
  #expect(!x64UserByteSpanValid(address: range.upperBound, count: 1, in: range))
  #expect(!x64UserByteSpanValid(address: UInt64.max, count: 2, in: range))
  #expect(!x64UserByteSpanValid(address: range.lowerBound, count: 1, in: range.lowerBound..<range.lowerBound))
}

private func completeX64CopyFaults() -> X64ExpectedUserCopyFaults {
  X64ExpectedUserCopyFaults(
    load8Access: 0x100, load8Fixup: 0x108,
    store8Access: 0x110, store8Fixup: 0x118,
    copyinHeadAccess: 0x200, copyinChunkAccess: 0x208,
    copyinTailAccess: 0x210, copyinFixup: 0x218,
    copyoutHeadAccess: 0x300, copyoutChunkAccess: 0x308,
    copyoutTailAccess: 0x310, copyoutFixup: 0x318)
}

@Test func x64ExpectedUserCopyFaultsMatchOnlyExactAccessSymbols() {
  let faults = completeX64CopyFaults()
  #expect(faults.isComplete)
  #expect(faults.fixup(for: 0x100) == 0x108)
  #expect(faults.fixup(for: 0x110) == 0x118)
  #expect(faults.fixup(for: 0x200) == 0x218)
  #expect(faults.fixup(for: 0x208) == 0x218)
  #expect(faults.fixup(for: 0x210) == 0x218)
  #expect(faults.fixup(for: 0x300) == 0x318)
  #expect(faults.fixup(for: 0x308) == 0x318)
  #expect(faults.fixup(for: 0x310) == 0x318)
  #expect(faults.fixup(for: 0x201) == nil)
  #expect(faults.fixup(for: 0) == nil)
  #expect(X64ExpectedUserCopyFaults.empty.isComplete == false)
  #expect(X64ExpectedUserCopyFaults.empty.fixup(for: 0x200) == nil)
}

@Test func x64PopulatedUserCopyFaultWordsUseExactLinkOrderAndFailClosed() {
  let words: [UInt64] = [
    0x100, 0x108, 0x110, 0x118,
    0x200, 0x208, 0x210, 0x218,
    0x300, 0x308, 0x310, 0x318,
    0xdead,
  ]
  let decoded = words.withUnsafeBufferPointer { X64ExpectedUserCopyFaults(populatedWords: $0) }
  #expect(decoded == completeX64CopyFaults())
  #expect(decoded?.fixup(for: 0x210) == 0x218)
  #expect(decoded?.fixup(for: 0x310) == 0x318)

  let short = Array(words.prefix(X64ExpectedUserCopyFaults.populatedWordCount - 1))
  #expect(short.withUnsafeBufferPointer { X64ExpectedUserCopyFaults(populatedWords: $0) } == nil)
  var zeroed = words
  zeroed[7] = 0
  #expect(zeroed.withUnsafeBufferPointer { X64ExpectedUserCopyFaults(populatedWords: $0) } == nil)
}
