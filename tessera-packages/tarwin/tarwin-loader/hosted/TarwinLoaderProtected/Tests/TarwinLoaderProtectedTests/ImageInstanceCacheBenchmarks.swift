import Foundation
import TarwinLoader
import TarwinLoaderMemory
import TarwinMM
import XCTest

/// Finding an image's instance, loading it into a process, unloading it and
/// giving the hold back costs the image's own pages and a walk of the cache's
/// index, whatever the number of instances cached (Tarwin.md section 7.2;
/// repository performance rule). Each figure is the best of several
/// repetitions, so another process's time slice does not fail the comparison.
final class ImageInstanceCacheBenchmarks: XCTestCase {
  /// Nanoseconds for `operations` cached loads beside `cached` instances
  /// other loads hold.
  private func cost(cached: Int, operations: Int) throws -> UInt64 {
    let world = try ImageCacheWorld(instances: cached + 1, loads: cached + 1)
    let protected = try protectedData()
    // The same image under other trains: other instances of the cache.
    var made = 0
    fill: for year in UInt8(1)...99 {
      for month in UInt8(1)...12 {
        for week in UInt8(1)...4 where !(year == 26 && month == 11) {
          guard made < cached else { break fill }
          _ = try world.hold(world.image, ImageCacheWorld.train(year, month, week))
          made += 1
        }
      }
    }
    XCTAssertEqual(world.cache.count, cached)
    let train = try ImageCacheWorld.train()
    let base: UInt64 = 1 << 40
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      let space = try world.data.world.process(base: base, pages: 4)
      let target = world.target(space, base: base)
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var done = 0
        for _ in 0..<operations {
          let hold = try world.hold(world.image, train)
          if case .loaded(let instance) = world.load(world.image, hold, target, in: protected) {
            _ = world.unload(world.image, instance, hold, target, in: protected)
            if world.cache.release(hold) == .evicted { done += 1 }
          }
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(done, operations)
      }
    }
    XCTAssertEqual(world.cache.count, cached)
    return best
  }

  func testACachedLoadCostDoesNotGrowWithTheInstancesCached() throws {
    let operations = 200
    _ = try cost(cached: 8, operations: operations)
    let small = try cost(cached: 8, operations: operations)
    let large = try cost(cached: 4096, operations: operations)
    print(
      "cached acquire+load+unload+release: \(small / UInt64(operations)) ns beside 8 instances, "
        + "\(large / UInt64(operations)) ns beside 4096")
    XCTAssertLessThan(large, small * 4, "the cost grew with the instances cached")
  }
}
