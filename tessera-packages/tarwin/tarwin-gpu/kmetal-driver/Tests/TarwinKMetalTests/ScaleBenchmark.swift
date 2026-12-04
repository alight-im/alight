import TarwinKMetal
import TarwinKMetalTvGpu
import TvGpuGuest
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

func flat(_ label: String, iterations: Int, batch: Int, _ step: (Int) -> Bool) {
  var times: [UInt64] = []
  var failures = 0
  var start = nanoseconds()
  for iteration in 0..<iterations {
    if !step(iteration) { failures &+= 1 }
    if (iteration + 1) % batch == 0 {
      let end = nanoseconds()
      times.append(end - start)
      start = end
    }
  }
  XCTAssertEqual(failures, 0, label)
  let half = times.count / 2
  guard let first = times[1..<half].min(), let second = times[half...].min() else {
    return XCTFail(label)
  }
  print("\(label): \(Double(second) / Double(batch)) ns per operation; batches \(times)")
  XCTAssertLessThanOrEqual(second, first * 3, "\(label) grew from \(first) to \(second) ns")
}

/// Presenting a frame and using a texture sit on every frame of every
/// client. Neither may cost more with frame history or with the number of
/// other textures.
final class KMetalScaleBenchmarkTests: XCTestCase {
  func testFrameCostDoesNotGrowWithHistoryOrTextures() {
    withParavirtualGpu(textureCapacity: 65_536) { queue, lane, context, textures, memory, grant in
      var others: [KMetalTexture] = []
      for index in 0..<65_534 {
        guard
          let texture = textures.create(
            context: context, binding: UInt64(1000 + index), width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
            sampleCount: 1, format: 1, layout: 1, compression: 0,
            usage: KMetalTextureUsage.renderTarget)
        else { return XCTFail() }
        others.append(texture)
      }
      guard
        let source = textures.create(
          context: context, binding: sourceBinding, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource)
      else { return XCTFail() }
      let read = sourceGrant(memory, grant)
      var now: UInt64 = 1
      flat("kmetal driver present+execute+complete+release", iterations: 40_000, batch: 4000) { iteration in
        now += 4
        guard
          case .submitted(let frame) = queue.present(
            iteration & 1 == 0 ? .texture(source) : .clear(UInt32(truncatingIfNeeded: iteration)),
            deadline: now + 3, now: now, context: context, textures: &textures),
          lane.pollCommand(now: now + 1, resolveRead: read) == .accepted,
          lane.pollRendered() == .published,
          queue.poll(now: now + 2, textures: &textures) == .gpuCompleted(frame, late: false),
          lane.publishRelease(by: testCompositor, epoch: grant.epoch, serial: frame.serial)
            == .published,
          queue.poll(now: now + 2, textures: &textures) == .released(frame)
        else { return false }
        return true
      }
      flat("kmetal driver texture create+resolve+destroy", iterations: 40_000, batch: 4000) { iteration in
        let victim = iteration % others.count
        guard textures.destroy(others[victim], drained: { true }),
          let texture = textures.create(
            context: context, binding: 7, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
            sampleCount: 1, format: 1, layout: 1, compression: 0,
            usage: KMetalTextureUsage.renderTarget),
          textures.resolve(texture, context: context) != nil
        else { return false }
        others[victim] = texture
        return true
      }
    }
  }
}
