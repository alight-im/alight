#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import TarwinNetFS
import XCTest

#if canImport(Darwin) || canImport(Glibc)
final class NinePStreamTransportTests: XCTestCase {
  #if canImport(Darwin)
  private let streamSocket = SOCK_STREAM
  #else
  private let streamSocket = Int32(SOCK_STREAM.rawValue)
  #endif

  private func socketPair() throws -> (NinePFileDescriptorTransport, Int32) {
    var ends: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, streamSocket, 0, &ends) == 0 else { throw FsTestFailure() }
    let transport = try XCTUnwrap(NinePFileDescriptorTransport(fileDescriptor: ends[0]))
    return (transport, ends[1])
  }

  private func readExact(_ descriptor: Int32, _ count: Int) throws -> [UInt8] {
    var result = [UInt8](repeating: 0, count: count)
    var done = 0
    while done < count {
      let amount = result.withUnsafeMutableBytes { buffer in
        read(descriptor, buffer.baseAddress!.advanced(by: done), count - done)
      }
      XCTAssertGreaterThan(amount, 0)
      guard amount > 0 else { throw FsTestFailure() }
      done += amount
    }
    return result
  }

  private struct FsTestFailure: Error {}

  /// A hosted byte-stream transport implements the 9P exact-byte contract
  /// over a real POSIX stream: no partial write is success, no partial read
  /// is surfaced, and frame bytes pass unchanged in both directions.
  func testExactBytesCrossARealSocketStream() throws {
    let (transport, peer) = try socketPair()
    defer { close(peer) }

    let outbound = Array("size[4] type[1] tag[2] payload".utf8) + [0, 1, 2, 3]
    XCTAssertTrue(transport.writeAll(outbound))
    XCTAssertEqual(try readExact(peer, outbound.count), outbound)

    let inbound = [UInt8](0..<37)
    // Put the whole inbound message in the stream. Whether POSIX returns it
    // as one or several reads is deliberately left to the kernel; the public
    // answer must be exact either way.
    let writtenInbound = inbound.withUnsafeBytes { write(peer, $0.baseAddress!, inbound.count) }
    XCTAssertEqual(writtenInbound, inbound.count)
    XCTAssertEqual(transport.readAll(inbound.count), inbound)
    XCTAssertEqual(transport.readAll(0), [])
  }

  /// A subprocess-style composition can use independent read and write
  /// descriptors without weakening the exact-byte contract. The transport
  /// owns and closes only those two descriptors; the peer ends remain the
  /// test's responsibility.
  func testIndependentReadAndWriteDescriptors() throws {
    var inbound: [Int32] = [0, 0]
    var outbound: [Int32] = [0, 0]
    XCTAssertEqual(pipe(&inbound), 0)
    XCTAssertEqual(pipe(&outbound), 0)
    let transport = try XCTUnwrap(
      NinePFileDescriptorTransport(readDescriptor: inbound[0], writeDescriptor: outbound[1]))
    defer {
      close(inbound[1])
      close(outbound[0])
      transport.invalidate()
    }

    let request: [UInt8] = [7, 0, 0, 0, 100, 1, 0]
    XCTAssertTrue(transport.writeAll(request))
    XCTAssertEqual(try readExact(outbound[0], request.count), request)
    let reply: [UInt8] = [9, 8, 7, 6, 5]
    XCTAssertEqual(reply.withUnsafeBytes { write(inbound[1], $0.baseAddress!, reply.count) }, reply.count)
    XCTAssertEqual(transport.readAll(reply.count), reply)
  }

  /// End of stream is transport loss, never a shorter successful frame.
  func testEndOfStreamFailsExactRead() throws {
    let (transport, peer) = try socketPair()
    let prefix: [UInt8] = [1, 2, 3]
    XCTAssertEqual(prefix.withUnsafeBytes { write(peer, $0.baseAddress!, prefix.count) }, prefix.count)
    XCTAssertEqual(close(peer), 0)
    XCTAssertNil(transport.readAll(8))
    transport.invalidate()
    XCTAssertFalse(transport.writeAll([1]))
  }
}
#endif
