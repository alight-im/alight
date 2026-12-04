import KCore
import TarwinMemoryKernel
import XCTest

@testable import TarwinTaskLifecycle

private struct LifecycleTestLock: KernelSleepLockBackend {
  func currentOwnerToken() -> UInt32? { 1 }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool { true }
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool { true }
  func wake(wordAddress: UInt, count: UInt32) -> UInt32 { 0 }
}

/// Index behavior underneath lifecycle admission. Memory and pressure are
/// never dereferenced here: the measured operation is the population-scaling
/// koid index itself, not unrelated memory-manager work.
final class LifecycleIndexTests: XCTestCase {
  private func withRegistry<Result>(
    capacity: Int, _ body: (inout TaskLifecycleRegistry<LifecycleTestLock>) throws -> Result
  ) rethrows -> Result {
    let memory = UnsafeMutablePointer<KernelMemorySpace<LifecycleTestLock>>.allocate(capacity: 1)
    let pressure = UnsafeMutablePointer<KernelMemoryPressure<LifecycleTestLock>>.allocate(capacity: 1)
    let records = UnsafeMutableBufferPointer<LifecycleProcessRecord>.allocate(capacity: capacity)
    records.initialize(repeating: LifecycleProcessRecord())
    defer {
      records.deallocate()
      pressure.deallocate()
      memory.deallocate()
    }
    var registry = TaskLifecycleRegistry(
      memory: memory, pressure: pressure, records: records, backend: LifecycleTestLock())!
    return try body(&registry)
  }

  func testIndexReturnsEveryInsertedKoidAndNoStranger() {
    withRegistry(capacity: 512) { registry in
      for slot in 0..<512 {
        let koid = UInt64(0x1_0000 + slot * 137)
        registry.records[slot].koid = koid
        XCTAssertTrue(registry.index.insert(slot))
      }
      for slot in 0..<512 {
        XCTAssertEqual(registry.index.find(UInt64(0x1_0000 + slot * 137)), slot)
      }
      XCTAssertNil(registry.index.find(7))
    }
  }

  func testRemovalDoesNotDisturbUnrelatedKoids() {
    withRegistry(capacity: 256) { registry in
      for slot in 0..<256 {
        let koid = UInt64(0x20_0000 + slot * 91)
        registry.records[slot].koid = koid
        XCTAssertTrue(registry.index.insert(slot))
      }
      for slot in stride(from: 0, to: 256, by: 2) { XCTAssertTrue(registry.index.remove(slot)) }
      for slot in 0..<256 {
        let koid = UInt64(0x20_0000 + slot * 91)
        XCTAssertEqual(registry.index.find(koid), slot % 2 == 0 ? nil : slot)
      }
    }
  }

  func testKoidLookupBenchmarkWithLargeUnrelatedPopulation() {
    withRegistry(capacity: 16_384) { registry in
      for slot in 0..<16_384 {
        let koid = UInt64(0x40_0000 + slot * 167)
        registry.records[slot].koid = koid
        XCTAssertTrue(registry.index.insert(slot))
      }
      var keys: [UInt64] = []
      for i in 0..<1_024 {
        let slot = (i * 16 + 3) % 16_384
        keys.append(UInt64(0x40_0000 + slot * 167))
      }
      measure {
        var sum = 0
        for key in keys { sum &+= registry.index.find(key) ?? -1 }
        XCTAssertNotEqual(sum, Int.min)
      }
    }
  }
}
