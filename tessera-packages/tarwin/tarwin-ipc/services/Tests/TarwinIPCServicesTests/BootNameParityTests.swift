import TarwinIPCServices
import XCTest

/// Parity of the service-name validator against a trivial reference: every
/// byte sequence of the test's alphabet must be accepted or refused exactly
/// as the simple rules say — lowercase letters, digits, dots and hyphens,
/// one to sixty-four bytes, no leading or trailing dot, no two dots in a
/// row. The kernel validator is the one registration and discovery trust;
/// a shape it misjudges is a name two services can collide on.
final class BootNameParityTests: XCTestCase {

  /// The reference, written as close to the words of the rule as possible
  /// and never shared with the implementation.
  private func referenceValid(_ bytes: [UInt8]) -> Bool {
    if bytes.isEmpty || bytes.count > 64 { return false }
    func alphabet(_ byte: UInt8) -> Bool {
      (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x2E || byte == 0x2D
    }
    for byte in bytes where !alphabet(byte) { return false }
    if bytes.first == 0x2E || bytes.last == 0x2E { return false }
    for index in 1..<bytes.count where bytes[index] == 0x2E && bytes[index - 1] == 0x2E {
      return false
    }
    return true
  }

  private func withBytes<T>(_ bytes: [UInt8], _ body: (UnsafeRawBufferPointer) -> T) -> T {
    if bytes.isEmpty {
      return body(UnsafeRawBufferPointer(start: nil, count: 0))
    }
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count, alignment: 1)
    defer { buffer.deallocate() }
    for index in bytes.indices { buffer[index] = bytes[index] }
    return body(UnsafeRawBufferPointer(buffer))
  }

  func testValidatorAgreesWithTheReferenceOnExhaustiveSmallShapes() {
    // Every sequence up to length 4 over a compressed alphabet covering
    // each class: a letter, a digit, a dot, a hyphen, an uppercase letter,
    // a control byte and a non-ASCII byte.
    let alphabet: [UInt8] = [0x61, 0x30, 0x2E, 0x2D, 0x41, 0x00, 0xC3]
    var checked = 0
    for length in 0...5 {
      var indices = [Int](repeating: 0, count: length)
      while true {
        let bytes = indices.map { alphabet[$0] }
        withBytes(bytes) { pointer in
          XCTAssertEqual(
            BootServiceName.valid(pointer), referenceValid(bytes),
            "disagreement on \(bytes)")
        }
        checked += 1
        if length == 0 { break }
        var position = length - 1
        while true {
          indices[position] += 1
          if indices[position] < alphabet.count { break }
          indices[position] = 0
          position -= 1
          if position < 0 { break }
        }
        if position < 0 { break }
      }
    }
    // 1 + 7 + 49 + 343 + 2,401 + 16,807 sequences: every shape of the
    // compressed alphabet up to length five.
    XCTAssertEqual(checked, 19_608)
  }

  func testValidatorAgreesAtTheLengthBoundaries() {
    // Random longer names, biased valid, at the 64-byte ceiling and beyond.
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
    let good: [UInt8] = Array("abcdefghijklmnopqrstuvwxyz0123456789.-".utf8)
    let bad: [UInt8] = [0x41, 0x5F, 0x20, 0x80, 0xFF]
    for _ in 0..<2_000 {
      let length = Int(next() % 70)
      var bytes: [UInt8] = []
      for _ in 0..<length {
        // Mostly good bytes, sometimes bad ones.
        if next() % 8 == 0 {
          bytes.append(bad[Int(next() % UInt64(bad.count))])
        } else {
          bytes.append(good[Int(next() % UInt64(good.count))])
        }
      }
      withBytes(bytes) { pointer in
        XCTAssertEqual(
          BootServiceName.valid(pointer), referenceValid(bytes),
          "disagreement on a \(length)-byte name")
      }
    }
  }

  func testHashConsidersEveryByte() {
    // Two names differing in exactly one byte position must not collide in
    // every position — a hash blind to a position would chain-collide the
    // table's exactness away for those names. FNV-1a is not collision-free;
    // the test fixes diffusion, not uniqueness: flip each position of one
    // name and count distinct hashes.
    let base = Array("devicekit.manager".utf8)
    var hashes: Set<UInt64> = []
    withBytes(base) { pointer in
      hashes.insert(BootServiceName.hash(pointer))
    }
    for position in base.indices {
      var mutated = base
      mutated[position] = base[position] == 0x61 ? 0x62 : 0x61
      withBytes(mutated) { pointer in
        hashes.insert(BootServiceName.hash(pointer))
      }
    }
    XCTAssertEqual(hashes.count, base.count + 1, "the hash is blind to a position")
  }
}
