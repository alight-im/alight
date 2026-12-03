import TRFS
import TRFSKernel
import TarwinIoCompletion
import TarwinObject
import XCTest

/// Tarwin "Performance comes first": an object's creation and destruction, a
/// lock on one file and an event to one node cost the same however many
/// Node, File and Watch objects exist. Each case times the same operation
/// with few and with many live objects and compares the two.
final class FileSpaceBenchmarkTests: XCTestCase {
  private func seconds(_ body: () -> Void) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
      let start = ContinuousClock.now
      body()
      let took = ContinuousClock.now - start
      best = min(best, Double(took.components.seconds) + Double(took.components.attoseconds) * 1e-18)
    }
    return best
  }

  private func cost(live: Int) -> (cycle: Double, lock: Double, post: Double) {
    let rounds = 2000
    let host = Host(objects: live * 2 + 8, lockFiles: live + 8, waiters: 2, watches: live + 8, queueBytes: 64)
    var kept: [FileObjectView] = []
    var none: IoReservation? = nil
    for index in 0..<live {
      let file = host.file(UInt64(1000 + index))
      _ = host.files.pointee.lock(file, offset: 0, length: 1, mode: .shared, reservation: &none)
      kept.append(file)
      if index % 2 == 0 { _ = host.watch(UInt64(1000 + index), mask: TrfsWatchMask.created) }
    }
    let cycle = seconds {
      for _ in 0..<rounds {
        let file = host.file(7)
        host.close(file)
        _ = host.reclaimAll()
      }
    }
    let target = host.file(8)
    let lock = seconds {
      for _ in 0..<rounds {
        _ = host.files.pointee.lock(target, offset: 0, length: 16, mode: .exclusive, reservation: &none)
        _ = host.files.pointee.unlock(target, offset: 0, length: 16) { _, _ in }
      }
    }
    let watch = host.watch(9, mask: TrfsWatchMask.created)
    let post = seconds {
      for _ in 0..<rounds {
        UnsafeBufferPointer<UInt8>(start: nil, count: 0).withMemoryRebound(to: UInt8.self) { name in
          host.files.pointee.post(
            volume: 1, mount: 1, object: 9, event: TrfsWatchMask.created, node: 3, cookie: 0,
            name: name, recursiveOnly: false
          ) { _ in }
        }
        if case .bytes = host.files.pointee.drain(watch, limit: 64, notify: { _ in }) {
          host.files.pointee.finishDrain(watch, delivered: true) { _ in }
        }
      }
    }
    return (cycle, lock, post)
  }

  func testCostsDoNotGrowWithTheNumberOfLiveObjects() {
    let few = cost(live: 16)
    let many = cost(live: 16_384)
    print(
      "file space, 16 vs 16384 live objects (s per 2000): cycle \(few.cycle) \(many.cycle), "
        + "lock \(few.lock) \(many.lock), post+drain \(few.post) \(many.post)")
    // A scan of the live objects would be a thousand times slower.
    XCTAssertLessThan(many.cycle, few.cycle * 5 + 0.002)
    XCTAssertLessThan(many.lock, few.lock * 5 + 0.002)
    XCTAssertLessThan(many.post, few.post * 5 + 0.002)
  }
}
