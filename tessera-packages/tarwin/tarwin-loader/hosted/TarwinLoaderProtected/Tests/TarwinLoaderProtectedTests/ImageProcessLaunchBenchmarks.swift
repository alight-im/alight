import Foundation
import TarwinLoaderMemory
import TarwinMM
import XCTest

/// Launching an executable (plan, load, binding, entitlement record) and
/// ending it again costs the image's own pages and records, whatever the
/// number of processes that already hold the instance (Tarwin.md sections
/// 7.2 and 25.4; repository performance rule). Each figure is the best of
/// several repetitions, so another process's time slice does not fail the
/// comparison.
final class ImageProcessLaunchBenchmarks: XCTestCase {
  /// Nanoseconds for `operations` launches, code mappings and ends of one
  /// process beside `live` processes the image is bound into.
  private func cost(live: Int, operations: Int) throws -> UInt64 {
    let world = try ImageLaunchWorld(
      processes: live + 1, objectSlots: live + 6, frames: live + 24)
    let protected = try protectedData()
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      for n in 1...live {
        let placement = try world.placement(UInt64(n) * 64)
        let base = placement.range.lowerBound
        let space = try world.load.data.world.process(base: base, pages: 4)
        guard
          case .loaded(let bound) = try world.bind(
            world.load.target(space, base: base), in: protected, placement: placement)
        else { return XCTFail("not bound") }
        XCTAssertEqual(try world.load.populate(bound.instance, in: protected), .mapped)
      }
      let placement = try world.placement(0)
      let base = placement.range.lowerBound
      let space = try world.load.data.world.process(base: base, pages: 4)
      let target = world.load.target(space, base: base)
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var done = 0
        for _ in 0..<operations {
          if case .launched(let made) = try world.launch(
            owner: 7, target, in: protected, placement: placement)
          {
            if try world.load.populate(made.process.instance, in: protected) == .mapped {
              done += 1
            }
            _ = world.end(made, target, in: protected)
          }
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(done, operations)
      }
    }
    XCTAssertEqual(world.load.data.state.pointee.processes, live)
    XCTAssertEqual(protected.liveProcessCount, 0)
    return best
  }

  func testLaunchingAnExecutableCostDoesNotGrowWithTheProcessesHoldingItsImage() throws {
    let operations = 200
    _ = try cost(live: 8, operations: operations)
    let small = try cost(live: 8, operations: operations)
    let large = try cost(live: 2048, operations: operations)
    print(
      "executable launch+map+end: \(small / UInt64(operations)) ns beside 8 processes, "
        + "\(large / UInt64(operations)) ns beside 2048")
    XCTAssertLessThan(large, small * 4, "the cost grew with the processes holding the image")
  }
}
