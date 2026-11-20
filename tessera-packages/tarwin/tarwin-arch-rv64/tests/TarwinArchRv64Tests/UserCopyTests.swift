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
