import Foundation
import TarwinLoaderMemory
import TarwinMM
import XCTest

/// Loading an instance into a process and unloading it again costs the
/// image's own pages, whatever the number of processes that already hold
/// the instance (Tarwin.md sections 7.2 step 3 and 7.4; repository
/// performance rule). Each figure is the best of several repetitions, so
/// another process's time slice does not fail the comparison.
final class ImageInstanceLoadBenchmarks: XCTestCase {
  /// Nanoseconds for `operations` loads, code mappings and unloads in one
  /// process beside `live` processes that keep the instance.
  private func cost(live: Int, operations: Int) throws -> UInt64 {
    let world = try ImageLoadWorld(processes: live + 1, objectSlots: live + 6, frames: live + 24)
    let protected = try protectedData()
    let page = world.page
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      for n in 1...live {
        let base = (1 << 40) + UInt64(n) * 64 * page
        let space = try world.data.world.process(base: base, pages: 4)
        let instance = try loaded(world.load(world.target(space, base: base), in: protected))
        XCTAssertEqual(try world.populate(instance, in: protected), .mapped)
      }
      let base: UInt64 = 1 << 40
      let space = try world.data.world.process(base: base, pages: 4)
      let target = world.target(space, base: base)
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var done = 0
        for _ in 0..<operations {
          if case .loaded(let instance) = world.load(target, in: protected) {
            if try world.populate(instance, in: protected) == .mapped { done += 1 }
            _ = world.unload(instance, target, in: protected)
          }
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(done, operations)
      }
    }
    XCTAssertEqual(world.data.state.pointee.processes, live)
    XCTAssertEqual(world.data.world.log.reads, 1, "storage is read once for the instance")
    return best
  }

  func testLoadingAnInstanceCostDoesNotGrowWithTheProcessesHoldingIt() throws {
    let operations = 200
    _ = try cost(live: 8, operations: operations)
    let small = try cost(live: 8, operations: operations)
    let large = try cost(live: 2048, operations: operations)
    print(
      "image instance load+map+unload: \(small / UInt64(operations)) ns beside 8 processes, "
        + "\(large / UInt64(operations)) ns beside 2048")
    XCTAssertLessThan(large, small * 4, "the cost grew with the processes holding the instance")
  }
}
