import XCTest

@testable import TarwinNet

final class InitialSequenceTests: XCTestCase {
  func testStreamsExactKeyedTupleAndDrawsSecretOnce() {
    let draws: [UInt32] = [0x0123_4567, 0x89ab_cdef, 0x1357_9bdf, 0x2468_ace0]
    var next = 0
    let entropy: () -> (UInt32, UInt32?) = {
      defer { next += 1 }
      return (draws[next], nil)
    }
    var secret = InitialSequenceSecret()
    let path = TcpPath(
      local: NetAddress(v4: 0xc000_0202), remote: NetAddress(v4: 0xc000_0201),
      localPort: 49152, remotePort: 443, mtu: 1500)!
    let now: UInt64 = 12_345_678_901
    let got = computeInitialSequence(secret: &secret, for: path, at: now, entropy: entropy)
    XCTAssertEqual(next, 4)

    var key: [UInt8] = []
    var tuple: [UInt8] = []
    for draw in draws {
      key += [
        UInt8(truncatingIfNeeded: draw >> 24), UInt8(truncatingIfNeeded: draw >> 16),
        UInt8(truncatingIfNeeded: draw >> 8), UInt8(truncatingIfNeeded: draw),
      ]
    }
    tuple += path.local
    tuple += [UInt8(truncatingIfNeeded: path.localPort >> 8), UInt8(truncatingIfNeeded: path.localPort)]
    tuple += path.remote
    tuple += [UInt8(truncatingIfNeeded: path.remotePort >> 8), UInt8(truncatingIfNeeded: path.remotePort)]
    let digest = hmacSha256(key: key, message: tuple)
    let offset = UInt32(digest[0]) << 24 | UInt32(digest[1]) << 16
      | UInt32(digest[2]) << 8 | UInt32(digest[3])
    XCTAssertEqual(got, UInt32(truncatingIfNeeded: now / 4_000) &+ offset)

    _ = computeInitialSequence(secret: &secret, for: path, at: now + 4_000, entropy: entropy)
    XCTAssertEqual(next, 4, "the fixed inline secret is retained rather than drawn again")
  }
}
