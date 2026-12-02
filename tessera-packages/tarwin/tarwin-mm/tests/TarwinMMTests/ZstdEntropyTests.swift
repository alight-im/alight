import TarwinMM
import Testing

#if canImport(Glibc)
import Glibc
#endif

// The background compactor's frames are checked three ways: they round-trip
// through the kernel decoder, the reference zstd library decodes them to the
// same bytes (the format is the standard one, not a private dialect), and a
// damaged frame is refused or decoded within bounds, never trusted blindly.

private struct Generator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
  mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}

private enum Shape: CaseIterable {
  case prose, random, records, skewed, twoSymbols, deepTree, mixed, sparse
}

private func fixture(_ shape: Shape, size: Int, seed: UInt64) -> [UInt8] {
  var g = Generator(state: seed | 1)
  var bytes = [UInt8](repeating: 0, count: size)
  switch shape {
  case .prose:
    let words = [
      "memory", "object", "page", "fault", "the", "of", "and", "compressed", "kernel",
      "mapping", "is", "a", "to", "in", "thread", "resident", "swap", "pressure", "with",
    ].map { Array($0.utf8) }
    var at = 0
    while at < size {
      for byte in words[g.below(words.count)] where at < size {
        bytes[at] = byte
        at += 1
      }
      if at < size {
        bytes[at] = g.below(9) == 0 ? 10 : 32
        at += 1
      }
    }
  case .random:
    for i in 0..<size { bytes[i] = UInt8(truncatingIfNeeded: g.next() >> 24) }
  case .records:
    // Pointer-like little-endian words with shared high bytes.
    var value: UInt64 = 0xffff_8000_1234_0000
    for i in 0..<size {
      if i % 8 == 0 { value &+= UInt64(g.below(4096)) * 16 }
      bytes[i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * (i % 8)))
    }
  case .skewed:
    for i in 0..<size {
      let roll = g.below(100)
      bytes[i] = roll < 60 ? 0 : (roll < 85 ? UInt8(g.below(4)) : UInt8(g.below(256)))
    }
  case .twoSymbols:
    for i in 0..<size { bytes[i] = g.below(5) == 0 ? 200 : 7 }
  case .deepTree:
    // Geometric symbol frequencies force the code-length limit.
    for i in 0..<size {
      var symbol = 0
      while symbol < 40 && g.below(2) == 0 { symbol += 1 }
      bytes[i] = UInt8(symbol * 5)
    }
  case .mixed:
    var at = 0
    while at < size {
      let run = Swift.min(size - at, 1 + g.below(700))
      let kind = g.below(3)
      for i in 0..<run {
        switch kind {
        case 0: bytes[at + i] = UInt8(truncatingIfNeeded: g.next() >> 13)
        case 1: bytes[at + i] = at >= run ? bytes[at + i - run] : UInt8(i & 31)
        default: bytes[at + i] = UInt8(97 + g.below(6))
        }
      }
      at += run
    }
  case .sparse:
    for _ in 0..<(size / 97) { bytes[g.below(size)] = UInt8(1 + g.below(3)) }
  }
  return bytes
}

private func pack(_ plain: [UInt8]) -> [UInt8]? {
  var workspace = ZstdWorkspace()
  let input = TestBytes(data: plain, size: UInt64(plain.count))
  var packed = buffer(UInt64(plain.count + plain.count / 64 + 64))
  var table = TestTable()
  let result = zstdLevel1Compress(input, output: &packed, table: &table, workspace: &workspace)
  guard result.ok else { return nil }
  return Array(packed.data.prefix(Int(result.count)))
}

private func unpack(_ frame: [UInt8], logical: Int) -> [UInt8]? {
  let input = TestBytes(data: frame, size: UInt64(frame.count))
  var restored = buffer(UInt64(logical))
  guard zstdDecompress(input, stored: UInt64(frame.count), output: &restored, logical: UInt64(logical))
  else { return nil }
  return restored.data
}

private let frameSizes = [1, 7, 8, 9, 63, 300, 1_023, 1_024, 4_096, 4_224, 16_384, 16_896, 40_000, 65_535]

@Test func zstdFramesRoundTripEveryShapeAndSize() {
  for shape in Shape.allCases {
    for (index, size) in frameSizes.enumerated() {
      let plain = fixture(shape, size: size, seed: UInt64(index + 1) &* 0x9e37_79b9)
      guard let frame = pack(plain) else {
        Issue.record("no frame for \(shape) \(size)")
        continue
      }
      #expect(unpack(frame, logical: size) == plain, "\(shape) \(size)")
    }
  }
}

@Test func zstdFramesNeverExpandBeyondRawBlocks() {
  // Incompressible input falls back to raw blocks: frame header plus one
  // block header per 128 KiB block.
  let plain = fixture(.random, size: 16_384, seed: 99)
  let frame = pack(plain)
  #expect(frame != nil && frame!.count <= plain.count + 16)
}

@Test func zstdBackgroundCodecBeatsReclaimCodecOnCompressiblePages() {
  // The reason the compactor exists (§13.6): on pages with skewed bytes and
  // short repeats the entropy-coded frame is smaller than the LZ4 block.
  for shape in [Shape.prose, .records, .skewed, .deepTree] {
    for size in [4_096, 16_384] {
      let plain = fixture(shape, size: size, seed: 4242)
      let input = TestBytes(data: plain, size: UInt64(size))
      var lz4 = buffer(UInt64(size + 256))
      var table = TestTable()
      let reclaim = compressPage(input, output: &lz4, table: &table)
      guard let frame = pack(plain) else {
        Issue.record("no frame")
        continue
      }
      #expect(!reclaim.ok || UInt64(frame.count) < reclaim.count, "\(shape) \(size)")
    }
  }
}

@Test func zstdOutputCapacityIsRespected() {
  var workspace = ZstdWorkspace()
  let plain = fixture(.prose, size: 4_096, seed: 5)
  guard let frame = pack(plain) else {
    Issue.record("no frame")
    return
  }
  let input = TestBytes(data: plain, size: 4_096)
  for capacity in [0, 8, 9, 40, frame.count - 1, frame.count] {
    var small = buffer(UInt64(capacity))
    var table = TestTable()
    let result = zstdLevel1Compress(input, output: &small, table: &table, workspace: &workspace)
    #expect(result.ok == (capacity == frame.count))
    if result.ok { #expect(Array(small.data) == frame) }
  }
}

@Test func zstdDamagedFramesAreRefusedOrDecodedInBounds() {
  // TestBytes traps on any out-of-range access, so finishing this loop proves
  // the decoder stays inside both buffers whatever the frame says.
  var g = Generator(state: 0xdead_beef)
  for shape in [Shape.prose, .mixed, .deepTree, .skewed] {
    let plain = fixture(shape, size: 4_096, seed: 31)
    guard let frame = pack(plain) else {
      Issue.record("no frame")
      continue
    }
    for _ in 0..<400 {
      var damaged = frame
      for _ in 0...g.below(3) {
        damaged[g.below(damaged.count)] ^= UInt8(1 << g.below(8))
      }
      _ = unpack(damaged, logical: 4_096)
    }
    for cut in stride(from: 0, to: frame.count, by: 7) {
      #expect(unpack(Array(frame.prefix(cut)), logical: 4_096) == nil)
    }
  }
}

#if canImport(Glibc)
private typealias ReferenceDecompress = @convention(c) (
  UnsafeMutableRawPointer?, Int, UnsafeRawPointer?, Int
) -> Int
private typealias ReferenceIsError = @convention(c) (Int) -> UInt32

@Test func zstdFramesDecodeWithTheReferenceLibrary() {
  var handle: UnsafeMutableRawPointer?
  for name in ["libzstd.so.1", "libzstd.so"] where handle == nil { handle = dlopen(name, RTLD_LAZY) }
  guard let handle, let decompressSymbol = dlsym(handle, "ZSTD_decompress"),
    let isErrorSymbol = dlsym(handle, "ZSTD_isError")
  else {
    Issue.record("reference zstd library unavailable")
    return
  }
  defer { dlclose(handle) }
  // The symbols are the C functions of these exact signatures in libzstd.
  let decompress = unsafeBitCast(decompressSymbol, to: ReferenceDecompress.self)
  let isError = unsafeBitCast(isErrorSymbol, to: ReferenceIsError.self)
  for shape in Shape.allCases {
    for (index, size) in frameSizes.enumerated() {
      for round in 0..<3 {
        let plain = fixture(shape, size: size, seed: UInt64(index * 7 + round + 1) &* 0x2545_f491)
        guard let frame = pack(plain) else {
          Issue.record("no frame for \(shape) \(size)")
          continue
        }
        var decoded = [UInt8](repeating: 0xa5, count: size)
        let produced = frame.withUnsafeBytes { source in
          decoded.withUnsafeMutableBytes { destination in
            decompress(destination.baseAddress, size, source.baseAddress, frame.count)
          }
        }
        #expect(isError(produced) == 0 && produced == size, "\(shape) \(size)")
        #expect(decoded == plain, "\(shape) \(size)")
      }
    }
  }
}
#endif

#if canImport(Glibc)
private func monotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Least-interrupted time of `rounds` runs, so a machine-sharing spike does
/// not decide the result.
private func bestTime(rounds: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<rounds {
    let start = monotonicNanoseconds()
    body()
    best = Swift.min(best, monotonicNanoseconds() &- start)
  }
  return best
}

@Test func zstdCostPerByteDoesNotGrowWithFrameSize() {
  var workspace = ZstdWorkspace()
  // The compactor's work per page must be linear in the page: one hash probe
  // per position, a fixed-size sequence store, and tables whose size the
  // format fixes. Per-byte cost at the largest frame is compared with the
  // base-page frame for both directions.
  for shape in [Shape.prose, .records, .mixed] {
    var compressPerByte: [Double] = []
    var restorePerByte: [Double] = []
    for size in [4_096, 16_896, 65_535] {
      let plain = fixture(shape, size: size, seed: 77)
      let input = TestBytes(data: plain, size: UInt64(size))
      var packed = buffer(UInt64(size + 2_048))
      var table = TestTable()
      var stored: UInt64 = 0
      let packTime = bestTime(rounds: 5) {
        stored = zstdLevel1Compress(input, output: &packed, table: &table, workspace: &workspace).count
      }
      var restored = buffer(UInt64(size))
      var good = false
      let unpackTime = bestTime(rounds: 5) {
        good = zstdDecompress(packed, stored: stored, output: &restored, logical: UInt64(size))
      }
      #expect(good && restored.data == plain)
      compressPerByte.append(Double(packTime) / Double(size))
      restorePerByte.append(Double(unpackTime) / Double(size))
      print(
        "zstd \(shape) \(size) bytes -> \(stored): compress \(packTime) ns, restore \(unpackTime) ns")
    }
    #expect(compressPerByte[2] <= compressPerByte[0] * 3, "\(shape) compress \(compressPerByte)")
    #expect(restorePerByte[2] <= restorePerByte[0] * 3, "\(shape) restore \(restorePerByte)")
  }
}
#endif
