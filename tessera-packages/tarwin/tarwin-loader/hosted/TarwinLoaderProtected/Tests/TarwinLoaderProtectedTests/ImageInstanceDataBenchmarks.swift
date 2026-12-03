import Foundation
import TarwinLoader
import TarwinLoaderMemory
import TarwinMM
import XCTest

/// Giving a process an instance's data, making the loader's writes and
/// taking it away again costs the image's own pages, whatever the number of
/// processes that already hold the instance (Tarwin.md section 7.2 step 3;
/// repository performance rule). Each figure is the best of several
/// repetitions, so another process's time slice does not fail the
/// comparison.
final class ImageInstanceDataBenchmarks: XCTestCase {
  /// Nanoseconds for `operations` loads and unloads of the instance's data
  /// in one process beside `live` processes that keep theirs.
  private func cost(live: Int, operations: Int) throws -> UInt64 {
    let page = UInt64(ImageMemoryWorld.page)
    let data = try ImageDataWorld(objectSlots: live + 4, frames: live + 16)
    XCTAssertTrue(data.makeTemplate())
    let at = CodeImageFixture.writableDataRVA
    let relocate: (UnsafeMutableRawBufferPointer, UInt64) -> Bool = { memory, base in
      let value = memory.loadUnaligned(fromByteOffset: at, as: UInt64.self)
      memory.storeBytes(of: value &+ base, toByteOffset: at, as: UInt64.self)
      return true
    }
    for n in 1...live {
      let base = (1 << 40) + UInt64(n) * 64 * page
      let space = try data.world.process(base: base, pages: 4)
      let record = data.record()
      XCTAssertEqual(data.attach(space, base: base, record), .attached)
      XCTAssertEqual(data.write(record, relocate), .written)
    }
    let base: UInt64 = 1 << 40
    let space = try data.world.process(base: base, pages: 4)
    let record = data.record()
    var best = UInt64.max
    for _ in 0..<5 {
      let start = DispatchTime.now().uptimeNanoseconds
      var done = 0
      for _ in 0..<operations {
        if data.attach(space, base: base, record) == .attached,
          data.write(record, relocate) == .written
        {
          done += 1
        }
        _ = data.detach(space, record)
      }
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      XCTAssertEqual(done, operations)
    }
    XCTAssertEqual(data.state.pointee.processes, live)
    return best
  }

  func testLoadingDataCostDoesNotGrowWithTheProcessesHoldingTheInstance() throws {
    let operations = 200
    _ = try cost(live: 8, operations: operations)
    let small = try cost(live: 8, operations: operations)
    let large = try cost(live: 2048, operations: operations)
    print(
      "image data load+unload: \(small / UInt64(operations)) ns beside 8 processes, "
        + "\(large / UInt64(operations)) ns beside 2048")
    XCTAssertLessThan(large, small * 4, "the cost grew with the processes holding the instance")
  }
}
