import Foundation
import TarwinArchHostedMachine
import TarwinMMHosted
import TarwinSecurityHosted
import XCTest

@testable import TarwinLoaderHosted

/// A protected load reads the instance it asks for: neither sharing a
/// loaded image nor paging in a new one may cost more as the images other
/// tasks hold grow in number.
final class ProtectedLoadBenchmarks: XCTestCase {
  private struct Cost {
    var shared: UInt64
    var first: UInt64
  }

  private func cost(live: Int, operations: Int) throws -> Cost {
    let records = try protectedRecords(images: live + 2)
    let cache = HostedImageCache()
    let probe = try admitted(try SignedImageFixture(variant: UInt16(live)).file)
    let fresh = try admitted(try SignedImageFixture(variant: UInt16(live + 1)).file)
    var others: [HostedVerifiedImage] = []
    for variant in 0..<live {
      others.append(try admitted(try SignedImageFixture(variant: UInt16(variant)).file))
    }
    let measured: Cost? = try records.machine.run(cpu: 0) {
      records.machine.restoreInterrupts(0)
      let holder = try protectedLoader(MappedTask(), cache, records)
      for image in others { _ = try holder.loadPlain(image) }
      _ = try holder.loadPlain(probe)
      XCTAssertEqual(records.liveImageCount, live + 1)

      var result = Cost(shared: 0, first: 0)
      var start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<operations {
        let loader = try protectedLoader(MappedTask(), cache, records)
        _ = try loader.loadPlain(probe)
        loader.close()
      }
      result.shared = DispatchTime.now().uptimeNanoseconds - start
      start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<operations {
        let loader = try protectedLoader(MappedTask(), cache, records)
        _ = try loader.loadPlain(fresh)
        loader.close()
      }
      result.first = DispatchTime.now().uptimeNanoseconds - start
      XCTAssertEqual(records.liveImageCount, live + 1)
      holder.close()
      XCTAssertEqual(records.liveImageCount, 0)
      return result
    }
    return try XCTUnwrap(measured)
  }

  func testLoadCostDoesNotGrowWithTheImagesOtherTasksHold() throws {
    let operations = 40
    _ = try cost(live: 8, operations: operations)
    let small = try cost(live: 8, operations: operations)
    let large = try cost(live: 500, operations: operations)
    print(
      "protected load: \(operations) shared loads beside 8 images \(small.shared) ns, beside 500 "
        + "\(large.shared) ns; first loads \(small.first) ns, \(large.first) ns")
    XCTAssertLessThan(large.shared, small.shared * 8 + 1_000_000)
    XCTAssertLessThan(large.first, small.first * 8 + 1_000_000)
  }
}
