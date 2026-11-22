import XCTest

@testable import TRFS
import TRFSCpuAes

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

#if arch(x86_64) || arch(arm64) || arch(riscv64)
  private func hex(_ s: String) -> [UInt8] {
    var out = [UInt8](), i = s.startIndex
    while i < s.endIndex {
      let j = s.index(i, offsetBy: 2)
      out.append(UInt8(s[i..<j], radix: 16)!)
      i = j
    }
    return out
  }

  private struct Random {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      var x = state
      x ^= x >> 33
      x = x &* 0xff51_afd7_ed55_8ccd
      return x ^ (x >> 29)
    }
    mutating func bytes(_ count: Int) -> [UInt8] {
      (0..<count).map { _ in UInt8(truncatingIfNeeded: next() >> 24) }
    }
  }

  /// Counts entries and exits, and can refuse.
  private final class Counts {
    var entered = 0, left = 0, refuse = false
  }
  private struct CountingBracket: TrfsVectorBracket {
    let counts: Counts
    mutating func enter() -> Bool {
      guard !counts.refuse else { return false }
      counts.entered += 1
      return true
    }
    mutating func leave() { counts.left += 1 }
  }

  /// The instruction cipher against the portable cipher and published
  /// vectors. On a processor without the instructions the cases are skipped.
  final class CpuAesTests: XCTestCase {
    private typealias Cipher = TrfsCpuAesXtsCipher<TrfsOwnedVectorState>

    private func ciphers(_ tweakKey: [UInt8], _ dataKey: [UInt8]) throws -> (
      Cipher, TrfsAes256XtsCipher
    ) {
      try XCTSkipUnless(TrfsCpuAes.present(), "this processor has no AES instructions")
      return try tweakKey.withUnsafeBytes { tweak in
        try dataKey.withUnsafeBytes { data in
          (
            try XCTUnwrap(
              Cipher(keyObject: 5, tweakKey: tweak, dataKey: data, bracket: .init())),
            try XCTUnwrap(TrfsAes256XtsCipher(keyObject: 5, tweakKey: tweak, dataKey: data))
          )
        }
      }
    }

    private func run<C: XtsCipher>(
      _ cipher: inout C, _ input: [UInt8], tweak: UInt64, decrypt: Bool
    ) -> [UInt8]? {
      let source = UnsafeMutableRawBufferPointer.allocate(byteCount: input.count, alignment: 16)
      let destination = UnsafeMutableRawBufferPointer.allocate(
        byteCount: input.count, alignment: 16)
      defer {
        source.deallocate()
        destination.deallocate()
      }
      source.copyBytes(from: input)
      guard cipher.unit(from: .init(source), to: destination, tweak: tweak, decrypt: decrypt)
      else { return nil }
      return Array(destination)
    }

    func testFips197KnownAnswer() throws {
      let key = hex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
      var other = key
      other[0] ^= 1
      var (cipher, _) = try ciphers(other, key)
      let plain = hex("00112233445566778899aabbccddeeff")
      let block = plain.withUnsafeBytes {
        CipherBlock(
          low: UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)),
          high: UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)))
      }
      let out = try XCTUnwrap(cipher.data(block, decrypt: false))
      var pair = (out.low.littleEndian, out.high.littleEndian)
      XCTAssertEqual(
        withUnsafeBytes(of: &pair) { Array($0) }, hex("8ea2b7ca516745bfeafc49904b496089"))
      XCTAssertEqual(cipher.data(out, decrypt: true), block)
    }

    func testNistXtsVector() throws {
      let key = hex(
        "ef010ca1a3663e32534349bc0bae62232a1573348568fb9ef41768a7674f507a727f98755397d0e0aa32f830338cc7a926c773f09e57b357cd156afbca46e1a0"
      )
      let plain = hex("ed98e01770a853b49db9e6aaf88f0a41b9b56e91a5a2b11d40529254f5523e75")
      let expected = hex("ca20c55e8dc149687d2541de39c3df6300bb5a163c10ced3666b1357db8bd39d")
      var (cipher, _) = try ciphers(Array(key[32...]), Array(key[..<32]))
      XCTAssertEqual(run(&cipher, plain, tweak: 187, decrypt: false), expected)
      XCTAssertEqual(run(&cipher, expected, tweak: 187, decrypt: true), plain)
    }

    /// Every block count around the interleaving width, random keys, data
    /// and unit numbers, both directions, block by block and whole unit.
    func testAgreesWithThePortableCipher() throws {
      var random = Random(state: 0x7a11)
      for round in 0..<40 {
        var (cpu, portable) = try ciphers(random.bytes(32), random.bytes(32))
        for blocks in [1, 2, 3, 4, 5, 7, 8, 9, 31, 256] {
          let input = random.bytes(blocks * 16)
          let number = round % 2 == 0 ? random.next() : UInt64(blocks)
          for decrypt in [false, true] {
            let want = try XCTUnwrap(run(&portable, input, tweak: number, decrypt: decrypt))
            XCTAssertEqual(run(&cpu, input, tweak: number, decrypt: decrypt), want)
          }
        }
        let block = CipherBlock(low: random.next(), high: random.next())
        XCTAssertEqual(cpu.encryptTweak(block), portable.encryptTweak(block))
        XCTAssertEqual(cpu.data(block, decrypt: false), portable.data(block, decrypt: false))
        XCTAssertEqual(cpu.data(block, decrypt: true), portable.data(block, decrypt: true))
      }
    }

    func testTransformsInPlace() throws {
      var random = Random(state: 9)
      var (cpu, portable) = try ciphers(random.bytes(32), random.bytes(32))
      let input = random.bytes(4096)
      let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
      defer { buffer.deallocate() }
      buffer.copyBytes(from: input)
      XCTAssertTrue(cpu.unit(from: .init(buffer), to: buffer, tweak: 77, decrypt: false))
      XCTAssertEqual(Array(buffer), run(&portable, input, tweak: 77, decrypt: false))
      XCTAssertTrue(cpu.unit(from: .init(buffer), to: buffer, tweak: 77, decrypt: true))
      XCTAssertEqual(Array(buffer), input)
    }

    func testRefusesBadKeysAndRanges() throws {
      try XCTSkipUnless(TrfsCpuAes.present(), "this processor has no AES instructions")
      let key = [UInt8](repeating: 7, count: 32)
      var other = key
      other[31] = 8
      key.withUnsafeBytes { k in
        other.withUnsafeBytes { o in
          XCTAssertNil(Cipher(keyObject: 0, tweakKey: k, dataKey: o, bracket: .init()))
          XCTAssertNil(Cipher(keyObject: 1, tweakKey: k, dataKey: k, bracket: .init()))
          XCTAssertNil(
            Cipher(keyObject: 1, tweakKey: .init(rebasing: k[..<31]), dataKey: o, bracket: .init()))
        }
      }
      var (cipher, _) = try ciphers(key, other)
      let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 96, alignment: 16)
      defer { buffer.deallocate() }
      buffer.initializeMemory(as: UInt8.self, repeating: 3)
      let before = Array(buffer)
      let head = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<32])
      // A partial overlap, a length that is not whole blocks, unequal lengths
      // and a misaligned range change nothing.
      for (from, to) in [
        (0..<32, 16..<48), (0..<24, 48..<72), (0..<32, 48..<96), (1..<33, 48..<80),
      ] {
        XCTAssertFalse(
          cipher.unit(
            from: .init(rebasing: buffer[from]), to: .init(rebasing: buffer[to]), tweak: 1,
            decrypt: false))
      }
      XCTAssertEqual(Array(buffer), before)
      XCTAssertTrue(cipher.unit(from: .init(head), to: head, tweak: 1, decrypt: false))
    }

    /// Every use of the instructions sits inside the bracket, and a refused
    /// bracket fails the transform without output.
    func testBracketsEveryUse() throws {
      try XCTSkipUnless(TrfsCpuAes.present(), "this processor has no AES instructions")
      let counts = Counts()
      let key = [UInt8](repeating: 1, count: 32), other = [UInt8](repeating: 2, count: 32)
      var cipher = try key.withUnsafeBytes { k in
        try other.withUnsafeBytes { o in
          try XCTUnwrap(
            TrfsCpuAesXtsCipher(
              keyObject: 3, tweakKey: k, dataKey: o, bracket: CountingBracket(counts: counts)))
        }
      }
      XCTAssertEqual(counts.entered, 1)
      let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 16)
      let out = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 16)
      defer {
        buffer.deallocate()
        out.deallocate()
      }
      buffer.initializeMemory(as: UInt8.self, repeating: 0x5a)
      out.initializeMemory(as: UInt8.self, repeating: 0)
      XCTAssertTrue(cipher.unit(from: .init(buffer), to: out, tweak: 4, decrypt: false))
      XCTAssertNotNil(cipher.encryptTweak(.init(low: 1, high: 2)))
      XCTAssertNotNil(cipher.data(.init(low: 1, high: 2), decrypt: true))
      XCTAssertEqual(counts.entered, 4)
      XCTAssertEqual(counts.left, 4)
      counts.refuse = true
      out.initializeMemory(as: UInt8.self, repeating: 0)
      XCTAssertFalse(cipher.unit(from: .init(buffer), to: out, tweak: 4, decrypt: false))
      XCTAssertNil(cipher.encryptTweak(.init(low: 1, high: 2)))
      XCTAssertNil(cipher.data(.init(low: 1, high: 2), decrypt: false))
      XCTAssertTrue(out.allSatisfy { $0 == 0 })
      XCTAssertEqual(counts.left, 4)
      key.withUnsafeBytes { k in
        other.withUnsafeBytes { o in
          XCTAssertNil(
            TrfsCpuAesXtsCipher(
              keyObject: 3, tweakKey: k, dataKey: o, bracket: CountingBracket(counts: counts)))
        }
      }
    }

    /// The sector path a volume uses, with the instruction cipher: what the
    /// device is handed is the vector's ciphertext, and a read recovers the
    /// plaintext.
    func testSectorPathWritesAndReadsTheVector() throws {
      let key = hex(
        "ef010ca1a3663e32534349bc0bae62232a1573348568fb9ef41768a7674f507a727f98755397d0e0aa32f830338cc7a926c773f09e57b357cd156afbca46e1a0"
      )
      let plain = hex("ed98e01770a853b49db9e6aaf88f0a41b9b56e91a5a2b11d40529254f5523e75")
      let expected = hex("ca20c55e8dc149687d2541de39c3df6300bb5a163c10ced3666b1357db8bd39d")
      var (cipher, _) = try ciphers(Array(key[32...]), Array(key[..<32]))
      let cacheBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 16)
      let stageBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 16)
      defer {
        cacheBytes.deallocate()
        stageBytes.deallocate()
      }
      cacheBytes.copyBytes(from: plain)
      let cache = try XCTUnwrap(SectorPin(physical: 0x100000, bytes: cacheBytes))
      let stage = try XCTUnwrap(SectorPin(physical: 0x200000, bytes: stageBytes))
      let erase: (UnsafeMutableRawBufferPointer) -> Void = {
        $0.initializeMemory(as: UInt8.self, repeating: 0)
      }
      var write = XtsSector(
        unit: .init(block: 4, tweak: 187, keyObject: 5), cache: cache, staging: stage)!
      var written = [UInt8]()
      XCTAssertTrue(
        write.begin(read: false, cipher: &cipher, erase: erase) { _, _, _, _ in
          written = Array(stage.bytes)
          return true
        })
      XCTAssertEqual(
        write.finish(transferred: 32, cipher: &cipher, drain: { true }, erase: erase), .completed)
      XCTAssertEqual(written, expected)
      erase(cacheBytes)
      var read = XtsSector(
        unit: .init(block: 4, tweak: 187, keyObject: 5), cache: cache, staging: stage)!
      XCTAssertTrue(
        read.begin(read: true, cipher: &cipher, erase: erase) { _, _, _, _ in
          stage.bytes.copyBytes(from: expected)
          return true
        })
      XCTAssertEqual(
        read.finish(transferred: 32, cipher: &cipher, drain: { true }, erase: erase), .completed)
      XCTAssertEqual(Array(cacheBytes), plain)
    }
  }

  /// A sector through the instruction cipher costs the same after any number
  /// of sectors, and no more than through the portable cipher.
  final class CpuAesScaleBenchmarkTests: XCTestCase {
    private static func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
    }

    private func batches<C: XtsCipher>(_ cipher: inout C, sectors: Int, batch: Int) -> [UInt64] {
      let source = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
      let destination = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
      defer {
        source.deallocate()
        destination.deallocate()
      }
      source.initializeMemory(as: UInt8.self, repeating: 0x3c)
      var times = [UInt64](), start = Self.nanoseconds()
      for sector in 0..<sectors {
        XCTAssertTrue(
          cipher.unit(
            from: .init(source), to: destination, tweak: UInt64(sector), decrypt: sector % 2 == 1))
        if (sector + 1) % batch == 0 {
          let end = Self.nanoseconds()
          times.append(end - start)
          start = end
        }
      }
      return times
    }

    func testSectorCostIsFlatAndNotAbovePortable() throws {
      try XCTSkipUnless(TrfsCpuAes.present(), "this processor has no AES instructions")
      let key = [UInt8](repeating: 0x11, count: 32), other = [UInt8](repeating: 0x22, count: 32)
      var (cpu, portable) = try key.withUnsafeBytes { k in
        try other.withUnsafeBytes { o in
          (
            try XCTUnwrap(
              TrfsCpuAesXtsCipher(
                keyObject: 1, tweakKey: k, dataKey: o, bracket: TrfsOwnedVectorState())),
            try XCTUnwrap(TrfsAes256XtsCipher(keyObject: 1, tweakKey: k, dataKey: o))
          )
        }
      }
      let fast = batches(&cpu, sectors: 40_000, batch: 4_000)
      let slow = batches(&portable, sectors: 2_000, batch: 200)
      let window = fast.count / 4
      let first = try XCTUnwrap(fast.prefix(window).min())
      let last = try XCTUnwrap(fast.suffix(window).min())
      let perSector = Double(try XCTUnwrap(fast.min())) / 4_000
      let portablePerSector = Double(try XCTUnwrap(slow.min())) / 200
      print("TRFS AES-256-XTS sector, CPU instructions: \(perSector) ns (\(4096e3 / perSector) MB/s)")
      print("TRFS AES-256-XTS sector, portable: \(portablePerSector) ns")
      XCTAssertLessThanOrEqual(last, first * 3, "sector cost grew from \(first) to \(last) ns")
      XCTAssertLessThanOrEqual(perSector, portablePerSector)
    }
  }
#endif
