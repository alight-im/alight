#if os(Linux)
  import Foundation
  import XCTest

  @_silgen_name("SHA256")
  private func opensslSHA256(
    _ bytes: UnsafeRawPointer?, _ count: Int, _ digest: UnsafeMutablePointer<UInt8>
  ) -> UnsafeMutablePointer<UInt8>?

  // Host-test oracle only; input and output buffers remain alive for the C call.
  enum SHA256 {
    static func hash<D: DataProtocol>(data: D) -> Data {
      let input = Data(data)
      var digest = [UInt8](repeating: 0, count: 32)
      let succeeded = input.withUnsafeBytes { bytes in
        digest.withUnsafeMutableBufferPointer {
          guard let output = $0.baseAddress else { return false }
          return opensslSHA256(bytes.baseAddress, bytes.count, output) != nil
        }
      }
      XCTAssertTrue(succeeded, "OpenSSL SHA256 failed")
      return Data(digest)
    }
  }
#endif
