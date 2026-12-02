import XCTest

@testable import TvGpuGuest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class TvGpuOutputTests: XCTestCase {
  private func withPool<Result>(
    _ count: Int, _ body: (UnsafeMutableBufferPointer<TvGpuOutputBackbuffer>) -> Result
  ) -> Result {
    let pointer = UnsafeMutablePointer<TvGpuOutputBackbuffer>.allocate(capacity: count)
    pointer.initialize(repeating: TvGpuOutputBackbuffer(), count: count)
    defer {
      pointer.deinitialize(count: count)
      pointer.deallocate()
    }
    return body(UnsafeMutableBufferPointer(start: pointer, count: count))
  }

  private func mode(_ identity: UInt64, width: UInt32 = 16, height: UInt32 = 16)
    -> TvGpuOutputMode
  {
    guard let mode = TvGpuOutputMode(identity: identity, width: width, height: height)
    else {
      XCTFail("invalid test mode")
      return TvGpuOutputMode(identity: 1, width: 1, height: 1)!
    }
    return mode
  }

  func testScanoutReplacementIsAtomicAndScannedBackingCannotBeAcquired() {
    withPool(2) { slots in
      guard var output = TvGpuOutput(compositor: 9, mode: mode(1), generation: 1, storage: slots)
      else {
        XCTFail("valid output rejected")
        return
      }
      XCTAssertTrue(output.register(slot: 0, backing: 101))
      XCTAssertTrue(output.register(slot: 1, backing: 102))
      XCTAssertFalse(output.register(slot: 0, backing: 103))
      XCTAssertFalse(output.register(slot: 1, backing: 101))

      guard let first = output.acquire(slot: 0, backing: 101) else {
        XCTFail("first backbuffer not acquired")
        return
      }
      XCTAssertTrue(output.completeCopy(first))
      XCTAssertTrue(output.latch(first))
      XCTAssertTrue(output.inputMapLive)
      XCTAssertEqual(output.scanningBacking, 101)
      XCTAssertNil(output.acquire(slot: 0, backing: 101))

      guard let second = output.acquire(slot: 1, backing: 102) else {
        XCTFail("second backbuffer not acquired")
        return
      }
      XCTAssertTrue(output.completeCopy(second))
      XCTAssertTrue(output.latch(second))
      XCTAssertEqual(output.scanningBacking, 102)
      XCTAssertNotNil(output.acquire(slot: 0, backing: 101))
    }
  }

  func testGenerationRetirementInvalidatesInputMapAndOldCompletionCannotLatch() {
    withPool(2) { slots in
      guard var output = TvGpuOutput(compositor: 9, mode: mode(1), generation: 1, storage: slots)
      else {
        XCTFail("valid output rejected")
        return
      }
      XCTAssertTrue(output.register(slot: 0, backing: 201))
      guard let first = output.acquire(slot: 0, backing: 201),
        let replacementMode = TvGpuOutputMode(identity: 2, width: 16, height: 16)
      else {
        XCTFail("first generation setup rejected")
        return
      }
      XCTAssertTrue(output.completeCopy(first))
      XCTAssertEqual(output.retireGeneration(for: replacementMode), 2)
      XCTAssertFalse(output.inputMapLive)
      XCTAssertFalse(output.latch(first))
      XCTAssertTrue(output.releaseUnlatched(first, referencesDrained: true))
      XCTAssertTrue(output.unregister(slot: 0, backing: 201, referencesDrained: true))
      XCTAssertTrue(output.register(slot: 0, backing: 202))
      guard let second = output.acquire(slot: 0, backing: 202) else {
        XCTFail("replacement generation backing not acquired")
        return
      }
      XCTAssertEqual(second.outputGeneration, 2)
      XCTAssertTrue(output.completeCopy(second))
      XCTAssertTrue(output.latch(second))
      XCTAssertTrue(output.inputMapLive)
    }
  }

  func testOldScanoutRemainsBusyAcrossModeChangeUntilAtomicReplacement() {
    withPool(2) { slots in
      guard var output = TvGpuOutput(compositor: 9, mode: mode(1), generation: 1, storage: slots),
        let newMode = TvGpuOutputMode(identity: 2, width: 8, height: 8)
      else {
        XCTFail("valid output rejected")
        return
      }
      XCTAssertTrue(output.register(slot: 0, backing: 301))
      guard let old = output.acquire(slot: 0, backing: 301) else {
        XCTFail("old backing not acquired")
        return
      }
      XCTAssertTrue(output.completeCopy(old))
      XCTAssertTrue(output.latch(old))
      XCTAssertEqual(output.retireGeneration(for: newMode), 2)
      XCTAssertFalse(output.inputMapLive)
      XCTAssertEqual(output.scanningBacking, 301)
      XCTAssertNil(output.acquire(slot: 0, backing: 301))

      XCTAssertTrue(output.register(slot: 1, backing: 302))
      guard let replacement = output.acquire(slot: 1, backing: 302) else {
        XCTFail("replacement backing not acquired")
        return
      }
      XCTAssertTrue(output.completeCopy(replacement))
      XCTAssertTrue(output.latch(replacement))
      XCTAssertEqual(output.scanningBacking, 302)
      XCTAssertTrue(output.inputMapLive)
    }
  }

  func testUnlatchedReleaseRequiresPositiveDrainAndReuseInvalidatesCopiedProof() {
    withPool(1) { slots in
      guard var output = TvGpuOutput(compositor: 9, mode: mode(1), generation: 1, storage: slots)
      else {
        XCTFail("valid output rejected")
        return
      }
      XCTAssertTrue(output.register(slot: 0, backing: 401))
      guard let first = output.acquire(slot: 0, backing: 401) else {
        XCTFail("backing not acquired")
        return
      }
      XCTAssertFalse(output.releaseUnlatched(first, referencesDrained: false))
      XCTAssertTrue(output.completeCopy(first))
      XCTAssertTrue(output.releaseUnlatched(first, referencesDrained: true))
      guard let second = output.acquire(slot: 0, backing: 401) else {
        XCTFail("drained backing not reacquired")
        return
      }
      XCTAssertNotEqual(first.acquisition, second.acquisition)
      XCTAssertFalse(output.completeCopy(first))
      XCTAssertTrue(output.completeCopy(second))
    }
  }

  func testRemovalKeepsScanoutDrainExplicitButBlocksEveryNewUse() {
    withPool(1) { slots in
      guard var output = TvGpuOutput(compositor: 9, mode: mode(1), generation: 1, storage: slots)
      else {
        XCTFail("valid output rejected")
        return
      }
      XCTAssertTrue(output.register(slot: 0, backing: 501))
      guard let proof = output.acquire(slot: 0, backing: 501) else {
        XCTFail("backing not acquired")
        return
      }
      XCTAssertTrue(output.completeCopy(proof))
      XCTAssertTrue(output.latch(proof))
      output.remove()
      XCTAssertFalse(output.inputMapLive)
      XCTAssertEqual(output.scanningBacking, 501)
      XCTAssertNil(output.acquire(slot: 0, backing: 501))
      XCTAssertFalse(output.register(slot: 0, backing: 502))
      XCTAssertTrue(output.releaseScanout())
      XCTAssertNil(output.scanningBacking)
      XCTAssertNil(output.acquire(slot: 0, backing: 501))
    }
  }

  func testManagedSoftwareCompositionRequiresExactOwnerAndModeBeforeTouchingOutput() {
    withPool(1) { slots in
      let byteCount = 4 * 4 * 4
      let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
      memory.initializeMemory(as: UInt8.self, repeating: 0x5a, count: byteCount)
      defer { memory.deallocate() }
      guard var output = TvGpuOutput(
        compositor: 9, mode: mode(1, width: 4, height: 4), generation: 1, storage: slots),
        let image = TvGpuSoftwareImage(
          bytes: UnsafeMutableRawBufferPointer(start: memory, count: byteCount),
          width: 4, height: 4)
      else {
        XCTFail("valid managed output rejected")
        return
      }
      XCTAssertTrue(output.register(slot: 0, backing: 601))
      guard let proof = output.acquire(slot: 0, backing: 601) else {
        XCTFail("managed backing not acquired")
        return
      }
      let noLayers = UnsafeBufferPointer<TvGpuSoftwareLayer>(start: nil, count: 0)
      let wrongOwner = TvGpuSoftwareComposition.beginManaged(
        by: 8, output: image, acquisition: proof, layers: noLayers)
      XCTAssertEqual(wrongOwner.0, .invalidOutput)
      XCTAssertEqual(memory.load(as: UInt8.self), 0x5a)
      let smallMemory = UnsafeMutableRawPointer.allocate(byteCount: 2 * 2 * 4, alignment: 64)
      smallMemory.initializeMemory(as: UInt8.self, repeating: 0x5a, count: 2 * 2 * 4)
      defer { smallMemory.deallocate() }
      if let small = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: smallMemory, count: 2 * 2 * 4),
        width: 2, height: 2)
      {
        let wrongMode = TvGpuSoftwareComposition.beginManaged(
          by: 9, output: small, acquisition: proof, layers: noLayers)
        XCTAssertEqual(wrongMode.0, .invalidOutput)
        XCTAssertEqual(smallMemory.load(as: UInt8.self), 0x5a)
      } else {
        XCTFail("valid small output image rejected")
      }
      let admitted = TvGpuSoftwareComposition.beginManaged(
        by: 9, output: image, acquisition: proof, layers: noLayers)
      XCTAssertEqual(admitted.0, .admitted)
      XCTAssertEqual(memory.load(as: UInt8.self), 0)
      XCTAssertEqual(memory.advanced(by: 3).load(as: UInt8.self), 255)
    }
  }

  func testDirtyStorageAndUnregisterWithoutDrainAreRejected() {
    withPool(1) { slots in
      slots[0].backing = 77
      if case .some = TvGpuOutput(compositor: 9, mode: mode(1), generation: 1, storage: slots) {
        XCTFail("dirty backbuffer storage published an output")
      }
    }
    withPool(1) { slots in
      if case .some = TvGpuOutput(compositor: 9, mode: mode(1), generation: 0, storage: slots) {
        XCTFail("zero output generation published an output")
      }
      guard var output = TvGpuOutput(compositor: 9, mode: mode(1), generation: 1, storage: slots)
      else {
        XCTFail("valid output rejected")
        return
      }
      XCTAssertTrue(output.register(slot: 0, backing: 601))
      XCTAssertFalse(output.unregister(slot: 0, backing: 601, referencesDrained: false))
      XCTAssertTrue(output.unregister(slot: 0, backing: 601, referencesDrained: true))
    }
  }
}

final class TvGpuOutputScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testBackbufferLifecycleCostDoesNotGrowWithHistory() {
    let pointer = UnsafeMutablePointer<TvGpuOutputBackbuffer>.allocate(capacity: 2)
    pointer.initialize(repeating: TvGpuOutputBackbuffer(), count: 2)
    defer {
      pointer.deinitialize(count: 2)
      pointer.deallocate()
    }
    let slots = UnsafeMutableBufferPointer(start: pointer, count: 2)
    guard let mode = TvGpuOutputMode(identity: 1, width: 16, height: 16),
      var output = TvGpuOutput(compositor: 9, mode: mode, generation: 1, storage: slots)
    else {
      XCTFail("valid benchmark output rejected")
      return
    }
    XCTAssertTrue(output.register(slot: 0, backing: 701))
    XCTAssertTrue(output.register(slot: 1, backing: 702))

    let iterations = 4000
    let batch = 500
    var times: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let slot = iteration & 1
      let backing: UInt64 = slot == 0 ? 701 : 702
      if let proof = output.acquire(slot: slot, backing: backing) {
        if !output.completeCopy(proof) || !output.latch(proof) { failures &+= 1 }
      } else {
        failures &+= 1
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertTrue(output.inputMapLive)
    let half = times.count / 2
    guard let first = times[1..<half].min(), let second = times[half...].min() else {
      XCTFail("not enough output benchmark batches")
      return
    }
    print("tvgpu output acquire+copy+latch: \(Double(second) / Double(batch)) ns per operation")
    print("tvgpu output batch times (ns per \(batch)): \(times)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "output lifecycle minimum batch cost grew from \(first) to \(second) ns "
        + "over \(iterations) iterations")
  }
}
