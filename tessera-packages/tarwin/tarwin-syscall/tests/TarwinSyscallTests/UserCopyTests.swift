import TarwinABI
import TarwinSyscall
import XCTest

private struct MemoryPrimitive: UserCopyPrimitive {
  let memory: UnsafeRawBufferPointer
  let writable: UnsafeMutableRawBufferPointer?
  var failedLoads: Set<UInt64> = []
  var failedStores: Set<UInt64> = []

  func loadUserByte(from address: UInt64) -> UInt8? {
    guard !failedLoads.contains(address), let base = memory.baseAddress else { return nil }
    let lower = UInt64(UInt(bitPattern: base))
    guard address >= lower, address - lower < UInt64(memory.count) else { return nil }
    return memory[Int(address - lower)]
  }

  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    guard !failedStores.contains(address), let writable, let base = writable.baseAddress else {
      return false
    }
    let lower = UInt64(UInt(bitPattern: base))
    guard address >= lower, address - lower < UInt64(writable.count) else { return false }
    writable[Int(address - lower)] = value
    return true
  }
}

private final class PrimitiveCounts {
  var byteLoads = 0, byteStores = 0, wordLoads = 0, wordStores = 0
}

private struct CountingPrimitive: UserCopyPrimitive {
  let memory: UnsafeMutableRawBufferPointer
  let counts: PrimitiveCounts

  func loadUserByte(from address: UInt64) -> UInt8? {
    counts.byteLoads += 1
    guard let offset = offset(of: address) else { return nil }
    return memory[offset]
  }

  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    counts.byteStores += 1
    guard let offset = offset(of: address) else { return false }
    memory[offset] = value
    return true
  }

  func loadUserWord(from address: UInt64) -> UInt64? {
    counts.wordLoads += 1
    guard let start = offset(of: address), start + 8 <= memory.count else { return nil }
    var value: UInt64 = 0
    for i in 0..<8 { value |= UInt64(memory[start + i]) << UInt64(i * 8) }
    return value
  }

  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
    counts.wordStores += 1
    guard let start = offset(of: address), start + 8 <= memory.count else { return false }
    for i in 0..<8 { memory[start + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8)) }
    return true
  }

  private func offset(of address: UInt64) -> Int? {
    guard let base = memory.baseAddress else { return nil }
    let lower = UInt64(UInt(bitPattern: base))
    guard address >= lower, address - lower < UInt64(memory.count) else { return nil }
    return Int(address - lower)
  }
}

/// A primitive with a whole-copy routine of its own, as an architecture's
/// conformer has: it counts what reaches each kind of accessor and can refuse
/// a copy part of the way through, having already written what came before.
private struct BulkPrimitive: UserCopyPrimitive {
  let memory: UnsafeMutableRawBufferPointer
  let counts: PrimitiveCounts
  var bulk = BulkCounts()
  var faultAt: UInt64?

  final class BulkCounts { var loads = 0, stores = 0 }

  func loadUserByte(from address: UInt64) -> UInt8? {
    counts.byteLoads += 1
    return offset(of: address).map { memory[$0] }
  }

  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    counts.byteStores += 1
    guard let offset = offset(of: address) else { return false }
    memory[offset] = value
    return true
  }

  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    bulk.loads += 1
    for index in 0..<destination.count {
      let at = address + UInt64(index)
      guard at != faultAt, let offset = offset(of: at) else { return false }
      destination[index] = memory[offset]
    }
    return true
  }

  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    bulk.stores += 1
    for index in 0..<source.count {
      let at = address + UInt64(index)
      guard at != faultAt, let offset = offset(of: at) else { return false }
      memory[offset] = source[index]
    }
    return true
  }

  private func offset(of address: UInt64) -> Int? {
    guard let base = memory.baseAddress else { return nil }
    let lower = UInt64(UInt(bitPattern: base))
    guard address >= lower, address - lower < UInt64(memory.count) else { return nil }
    return Int(address - lower)
  }
}


private struct DomainRecorder: CallProvider {
  var invoked = 0
  func argumentCount(for number: UInt64) -> UInt32? { number == 77 ? 9 : nil }
  mutating func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invoked += 1
    return CallResult(status: 0, detail: number, first: words[8], second: UInt64(words.count))
  }
}

final class UserCopyTests: XCTestCase {
  private func withMemory<T>(_ body: (UnsafeMutableRawBufferPointer, Range<UInt64>) -> T) -> T {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
    defer { memory.deallocate() }
    for i in memory.indices { memory[i] = UInt8(i) }
    let base = UInt64(UInt(bitPattern: memory.baseAddress!))
    return body(memory, base..<(base + 256))
  }

  func testByteCopiesAreExactAndByteGranular() {
    withMemory { memory, range in
      let primitive = MemoryPrimitive(memory: UnsafeRawBufferPointer(memory), writable: memory)
      var output = [UInt8](repeating: 0xa5, count: 17)
      let copied = output.withUnsafeMutableBytes { destination in
        copyBytesFromUser(
          from: range.lowerBound + 13, into: destination, range: range, primitive: primitive)
      }
      XCTAssertTrue(copied)
      XCTAssertEqual(output, (13..<30).map { UInt8($0) })

      for i in memory.indices { memory[i] = 0 }
      let sourceBytes: [UInt8] = [9, 1, 7, 240]
      let written = sourceBytes.withUnsafeBytes { source in
        copyBytesToUser(to: range.lowerBound + 101, from: source, range: range, primitive: primitive)
      }
      XCTAssertTrue(written)
      XCTAssertEqual(Array(memory[101..<105]), sourceBytes)
    }
  }

  func testLoadFaultZerosEntireKernelDestination() {
    withMemory { memory, range in
      var primitive = MemoryPrimitive(memory: UnsafeRawBufferPointer(memory), writable: memory)
      primitive.failedLoads.insert(range.lowerBound + 7)
      var output = [UInt8](repeating: 0xa5, count: 16)
      let copied = output.withUnsafeMutableBytes { destination in
        copyBytesFromUser(from: range.lowerBound, into: destination, range: range, primitive: primitive)
      }
      XCTAssertFalse(copied)
      XCTAssertEqual(output, [UInt8](repeating: 0, count: 16))
    }
  }

  func testWordCopiesUseLittleEndianSlotsAndRequireAlignment() {
    withMemory { memory, range in
      let primitive = MemoryPrimitive(memory: UnsafeRawBufferPointer(memory), writable: memory)
      memory[8] = 0xef
      memory[15] = 0xbe
      var output = [UInt64](repeating: .max, count: 2)
      let copied = output.withUnsafeMutableBufferPointer { destination in
        copyWordsFromUser(from: range.lowerBound + 8, into: destination, range: range, primitive: primitive)
      }
      XCTAssertTrue(copied)
      XCTAssertEqual(output[0], 0xbe0e0d0c0b0a09ef)
      XCTAssertEqual(output[1], 0x1716151413121110)

      let rejected = output.withUnsafeMutableBufferPointer { destination in
        copyWordsFromUser(from: range.lowerBound + 9, into: destination, range: range, primitive: primitive)
      }
      XCTAssertFalse(rejected)

      for i in memory.indices { memory[i] = 0 }
      let source: [UInt64] = [0x0123_4567_89ab_cdef]
      let written = source.withUnsafeBufferPointer { words in
        copyWordsToUser(to: range.lowerBound + 64, from: words, range: range, primitive: primitive)
      }
      XCTAssertTrue(written)
      XCTAssertEqual(Array(memory[64..<72]), [0xef, 0xcd, 0xab, 0x89, 0x67, 0x45, 0x23, 0x01])
    }
  }

  func testWordLoadFaultZerosEveryOutputWordAndStoreStopsAtFault() {
    withMemory { memory, range in
      var primitive = MemoryPrimitive(memory: UnsafeRawBufferPointer(memory), writable: memory)
      primitive.failedLoads.insert(range.lowerBound + 9)
      var output = [UInt64](repeating: .max, count: 2)
      let copied = output.withUnsafeMutableBufferPointer { destination in
        copyWordsFromUser(from: range.lowerBound, into: destination, range: range, primitive: primitive)
      }
      XCTAssertFalse(copied)
      XCTAssertEqual(output, [0, 0])

      primitive.failedLoads.removeAll()
      primitive.failedStores.insert(range.lowerBound + 33)
      let source: [UInt64] = [0xffff_ffff_ffff_ffff, 0]
      let written = source.withUnsafeBufferPointer { words in
        copyWordsToUser(to: range.lowerBound + 32, from: words, range: range, primitive: primitive)
      }
      XCTAssertFalse(written)
      XCTAssertEqual(memory[32], 0xff)
      XCTAssertEqual(memory[33], 33)  // undisturbed original contents
    }
  }

  func testRangeValidationCoversExactlyTheAccessedBytes() {
    withMemory { memory, range in
      let primitive = MemoryPrimitive(memory: UnsafeRawBufferPointer(memory), writable: memory)
      var output = [UInt8](repeating: 0, count: 2)
      let atEnd = output.withUnsafeMutableBytes { destination in
        copyBytesFromUser(
          from: range.upperBound - 2, into: destination, range: range, primitive: primitive)
      }
      XCTAssertTrue(atEnd)
      let overEnd = output.withUnsafeMutableBytes { destination in
        copyBytesFromUser(
          from: range.upperBound - 1, into: destination, range: range, primitive: primitive)
      }
      XCTAssertFalse(overEnd)
      let zeroAtEnd = [UInt8]().withUnsafeBytes { source in
        copyBytesToUser(to: range.upperBound, from: source, range: range, primitive: primitive)
      }
      XCTAssertTrue(zeroAtEnd)
    }
  }

  func testBulkByteCopiesUseWordPrimitiveForAlignedInterior() {
    withMemory { memory, range in
      let counts = PrimitiveCounts()
      let primitive = CountingPrimitive(memory: memory, counts: counts)
      var output = [UInt8](repeating: 0, count: 66)
      let copied = output.withUnsafeMutableBytes { destination in
        copyBytesFromUser(from: range.lowerBound + 1, into: destination, range: range, primitive: primitive)
      }
      XCTAssertTrue(copied)
      XCTAssertEqual(output, (1..<67).map { UInt8($0) })
      XCTAssertEqual(counts.byteLoads, 10)  // seven leading bytes plus three trailing bytes
      XCTAssertEqual(counts.wordLoads, 7)
      XCTAssertEqual(counts.byteStores, 0)

      let written = output.withUnsafeBytes { source in
        copyBytesToUser(to: range.lowerBound + 1, from: source, range: range, primitive: primitive)
      }
      XCTAssertTrue(written)
      XCTAssertEqual(counts.byteStores, 10)
      XCTAssertEqual(counts.wordStores, 7)
    }
  }
  /// Section 10.3: a primitive with a copy routine of its own carries a byte
  /// copy in one call, and the outcome is the one the single accessors give.
  func testByteCopiesGoThroughThePrimitivesOwnCopyRoutine() {
    withMemory { memory, range in
      let counts = PrimitiveCounts()
      let primitive = BulkPrimitive(memory: memory, counts: counts)
      let reference = MemoryPrimitive(memory: UnsafeRawBufferPointer(memory), writable: memory)
      for (start, length) in [(0, 1), (1, 66), (5, 8), (8, 64), (3, 253), (255, 1)] {
        var output = [UInt8](repeating: 0xa5, count: length)
        var expected = output
        let before = primitive.bulk.loads
        XCTAssertTrue(
          output.withUnsafeMutableBytes {
            copyBytesFromUser(
              from: range.lowerBound + UInt64(start), into: $0, range: range, primitive: primitive)
          })
        XCTAssertTrue(
          expected.withUnsafeMutableBytes {
            copyBytesFromUser(
              from: range.lowerBound + UInt64(start), into: $0, range: range, primitive: reference)
          })
        XCTAssertEqual(output, expected)
        XCTAssertEqual(primitive.bulk.loads, before + 1)
      }
      XCTAssertEqual(counts.byteLoads, 0)

      let source = (0..<77).map { UInt8(200 - $0) }
      XCTAssertTrue(
        source.withUnsafeBytes {
          copyBytesToUser(to: range.lowerBound + 9, from: $0, range: range, primitive: primitive)
        })
      XCTAssertEqual(Array(memory[9..<86]), source)
      XCTAssertEqual(memory[8], 8)
      XCTAssertEqual(memory[86], 86)
      XCTAssertEqual(primitive.bulk.stores, 1)
      XCTAssertEqual(counts.byteStores, 0)
    }
  }

  /// A copy routine that faults part of the way leaves nothing of the user's
  /// bytes in the kernel buffer, and a store reports the fault.
  func testFaultInsideThePrimitivesCopyRoutineZerosTheKernelBuffer() {
    withMemory { memory, range in
      var primitive = BulkPrimitive(memory: memory, counts: PrimitiveCounts())
      primitive.faultAt = range.lowerBound + 40
      var output = [UInt8](repeating: 0xa5, count: 48)
      XCTAssertFalse(
        output.withUnsafeMutableBytes {
          copyBytesFromUser(from: range.lowerBound + 4, into: $0, range: range, primitive: primitive)
        })
      XCTAssertEqual(output, [UInt8](repeating: 0, count: 48))
      XCTAssertFalse(
        output.withUnsafeBytes {
          copyBytesToUser(to: range.lowerBound + 4, from: $0, range: range, primitive: primitive)
        })
    }
  }

  /// The range is decided before the primitive is asked: a copy that leaves
  /// the user range, or wraps the address space, reaches no accessor at all.
  func testOutOfRangeCopiesNeverReachThePrimitive() {
    withMemory { memory, range in
      let counts = PrimitiveCounts()
      let primitive = BulkPrimitive(memory: memory, counts: counts)
      var output = [UInt8](repeating: 0xa5, count: 16)
      for address in [range.upperBound - 15, range.lowerBound - 1, UInt64.max - 7] {
        XCTAssertFalse(
          output.withUnsafeMutableBytes {
            copyBytesFromUser(from: address, into: $0, range: range, primitive: primitive)
          })
        XCTAssertFalse(
          output.withUnsafeBytes {
            copyBytesToUser(to: address, from: $0, range: range, primitive: primitive)
          })
      }
      XCTAssertEqual(primitive.bulk.loads + primitive.bulk.stores, 0)
      XCTAssertEqual(counts.byteLoads + counts.byteStores, 0)
      XCTAssertEqual(Array(memory), (0..<256).map { UInt8($0) })
    }
  }

  func testProviderAdapterCopiesTailIntoPrivateStorageAndForwardsInvocation() {
    withMemory { memory, range in
      let counts = PrimitiveCounts()
      let primitive = CountingPrimitive(memory: memory, counts: counts)
      var provider = UserCopyProvider(
        domain: DomainRecorder(), primitive: primitive, userRange: range)
      var registers = CallRegisters(1, 2, 3, 4, 5, 6)
      var scratch = [UInt64](repeating: .max, count: 12)
      // Put tail slots seven through nine at the aligned block address. x64
      // has six argument registers, so slots 6...8 occupy three user words.
      let block = range.lowerBound + 64
      for i in 0..<4 {
        let value = UInt64(70 + i)
        for byte in 0..<8 { memory[64 + i * 8 + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8)) }
      }
      registers = CallRegisters(1, 2, 3, 4, 5, block)
      let outcome = scratch.withUnsafeMutableBufferPointer { storage in
        dispatchCall(
          isa: .x64, savedPC: range.lowerBound + 2, libraryCode: range, userRange: range,
          number: 77, registers: registers, scratch: storage, provider: &provider)
      }
      guard case .returned(let result) = outcome else { return XCTFail("call did not return") }
      XCTAssertEqual(result.detail, 77)
      XCTAssertEqual(result.first, 73)
      XCTAssertEqual(result.second, 9)
      XCTAssertEqual(provider.domain.invoked, 1)
      XCTAssertEqual(provider.primitive.counts.wordLoads, 4)
      XCTAssertEqual(provider.primitive.counts.byteLoads, 0)
    }
  }

  func testProviderAdapterCopyFailureZerosScratchAndDoesNotInvokeDomain() {
    withMemory { memory, range in
      var primitive = MemoryPrimitive(memory: UnsafeRawBufferPointer(memory), writable: memory)
      primitive.failedLoads.insert(range.lowerBound + 72)
      var provider = UserCopyProvider(
        domain: DomainRecorder(), primitive: primitive, userRange: range)
      let registers = CallRegisters(1, 2, 3, 4, 5, range.lowerBound + 64)
      var scratch = [UInt64](repeating: .max, count: 12)
      let outcome = scratch.withUnsafeMutableBufferPointer { storage in
        dispatchCall(
          isa: .x64, savedPC: range.lowerBound + 2, libraryCode: range, userRange: range,
          number: 77, registers: registers, scratch: storage, provider: &provider)
      }
      guard case .returned(let result) = outcome else { return XCTFail("copy fault was not a status") }
      XCTAssertEqual(result.status, syscallStatus(1, 1))
      XCTAssertEqual(provider.domain.invoked, 0)
      XCTAssertEqual(Array(scratch[5..<9]), [0, 0, 0, 0])
    }
  }

}
