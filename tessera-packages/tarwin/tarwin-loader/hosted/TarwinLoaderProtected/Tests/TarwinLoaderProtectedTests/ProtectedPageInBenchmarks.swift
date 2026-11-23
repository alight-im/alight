import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinLoaderProtected
import TarwinSecurity
import TarwinSecurityHosted
import XCTest

/// A page-in costs the verification of its page and one record read,
/// whatever the number of images the kernel holds (Tarwin.md section 25.3;
/// repository performance rule). Each figure is the best of several
/// repetitions, so another process's time slice does not fail the
/// comparison.
final class ProtectedPageInBenchmarks: XCTestCase {
  /// Nanoseconds for `operations` page-ins of one image beside `live` other
  /// loaded images.
  private func cost(live: Int, operations: Int, code: CodeImageFixture) throws -> UInt64 {
    let data = try protectedData(images: live + 1)
    var best = UInt64.max
    try data.machine.run(cpu: 0) {
      for n in 1...UInt64(live) {
        let other = try named(
          data.nameImage(
            source: .verifiedImage, identity: CodeSigningIdentity(n, 2, 3, 4),
            canonicalByteCount: 0x4000, train: 26))
        XCTAssertEqual(data.markExecutable(other), .written)
      }
      let image = try named(data.nameImage(code.segment, train: 26))
      XCTAssertEqual(data.markExecutable(image), .written)
      var frame = code.pristine
      frame.withUnsafeMutableBufferPointer { bytes in
        code.witnesses.withUnsafeBufferPointer { witnesses in
          for _ in 0..<3 {
            let start = DispatchTime.now().uptimeNanoseconds
            var prepared = 0
            for _ in 0..<operations {
              // A prepared frame is no longer the file's page: start from
              // the file's bytes each time, as a fault does.
              _ = bytes.update(fromContentsOf: code.pristine)
              if data.pageIn(
                code.segment, image: image, pageRVA: code.segment.rva, frame: bytes,
                witnesses: witnesses) == .prepared
              {
                prepared += 1
              }
            }
            best = min(best, DispatchTime.now().uptimeNanoseconds - start)
            XCTAssertEqual(prepared, operations)
          }
        }
      }
    }
    return best
  }

  func testPageInCostDoesNotGrowWithTheLoadedImages() throws {
    let code = try CodeImageFixture()
    let operations = 100
    _ = try cost(live: 16, operations: operations, code: code)
    let small = try cost(live: 16, operations: operations, code: code)
    let large = try cost(live: 20_000, operations: operations, code: code)
    print("page-in: \(operations) pages beside 16 images \(small) ns, beside 20000 images \(large) ns")
    XCTAssertLessThan(large, small * 8 + 1_000_000)
  }
}
