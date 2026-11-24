import Foundation
import TarwinABI
import TarwinProbe
import TarwinSyscall
import XCTest

/// `Probe.attach` resolves its handles, finds the hook point by its
/// identifier, takes one pool slot and reads the one image; closing the
/// probe finds its object by address. A hit reads the point's own words.
/// None of it may cost more when thousands of other probes are attached.
final class ProbeSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one probe's attach + close + detach + reclaim and for
  /// one hit of an attached probe, while `population` other probes are
  /// attached at points of their own: the fastest of equal batches, so a
  /// preemption on the shared host does not count.
  private func measure(population: Int) -> (life: Double, hit: Double) {
    let failed = (Double.infinity, Double.infinity)
    let host = Host(probes: population + 4, points: population + 4)
    var client = Client(host, handles: population + 64)
    let resource = client.probeResource()
    let shape = ProbeMapShape(kind: .arrayMap, capacity: 16, elementSize: 8)
    for index in 0..<population {
      let point = host.hooks.pointee.register(.tracepoint)!
      let made = client.attach(
        resource: resource, hook: .tracepoint, point: point,
        image: signedImage(host, hook: .tracepoint, point: point))
      guard made.status == 0 else {
        XCTFail("the standing population could not be built: \(index)")
        return failed
      }
    }
    let standing = host.hooks.pointee.register(.tracepoint)!
    guard
      client.attach(
        resource: resource, hook: .tracepoint, point: standing,
        image: signedImage(host, hook: .tracepoint, point: standing)
      ).status == 0
    else {
      XCTFail("the standing probe could not be attached")
      return failed
    }
    let point = host.hooks.pointee.register(.tracepoint)!
    let image = signedImage(host, hook: .tracepoint, point: point, maps: [shape])
    let map = client.memory(bytes: 4096).name
    let batches = 12
    let rounds = 200
    var life = UInt64.max
    var hit = UInt64.max
    var entered = 0
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = client.attach(
          resource: resource, hook: .tracepoint, point: point, image: image, maps: [map])
        guard made.status == 0,
          client.handles.call(TarwinCall.handleClose, [made.first]).status == 0
        else {
          XCTFail("the probe's life failed")
          return failed
        }
        host.tick()
        host.tick()
      }
      life = min(life, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        host.hooks.pointee.point(standing)!.pointee.observe(
          cpu: 0, context: { ProbeContext.tracepoint(wordCount: 1, word: { _ in 7 }) },
          meter: { 0 },
          enter: { _, _ in
            entered += 1
            return 0
          })
      }
      hit = min(hit, Self.nanoseconds() - start)
    }
    XCTAssertEqual(entered, batches * rounds)
    print(
      "probes \(population): life \(Double(life) / Double(rounds)) ns, "
        + "hit \(Double(hit) / Double(rounds)) ns")
    return (Double(life) / Double(rounds), Double(hit) / Double(rounds))
  }

  func testAnAttachAndAHitCostTheSameAmongThousandsOfProbes() {
    let few = measure(population: 16)
    let many = measure(population: 4_096)
    // Constant work: hundreds of times the probes may cost cache misses,
    // never a multiple of the work.
    XCTAssertLessThan(many.life, few.life * 4 + 500)
    XCTAssertLessThan(many.hit, few.hit * 4 + 500)
  }
}
