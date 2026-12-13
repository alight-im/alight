import Foundation
import TarwinGPUMemory
import TarwinMemoryKernel
import TarwinMM
import TarwinMMVirt
import XCTest

@testable import TarwinGPUMemoryKernel

/// Publication conversion runs on every PRI/ATS fault publication. It is a
/// field-for-field fixed-size conversion with no registry, scan or retained
/// publication state; this benchmark keeps that cost flat as batches grow.
private enum BenchmarkOperation: GpuSharedVirtualPublicationOperation {
  static func publish(
    _ publication: GpuSharedVirtualDevicePublication,
    publishSharedTable: () -> Bool
  ) -> GpuSharedVirtualDevicePublicationProof? {
    guard publishSharedTable() else { return nil }
    return GpuSharedVirtualDevicePublicationProof(
      consumer: publication.consumer, pageBase: publication.pageBase,
      permission: publication.permission)
  }
}

final class SharedVirtualMemoryKernelBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(batch: Int) -> Double {
    guard let object = MemoryObjectHandle(coordinationObject: 9, generation: 17)
    else {
      XCTFail("test object evidence must be representable")
      return .infinity
    }
    let rounds = 2000
    var best = UInt64.max
    var checksum: UInt64 = 0
    for _ in 0..<12 {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        for at in 0..<batch {
          let publication = DirectedDevicePublication(
            consumer: .devicePageRequest(
              device: UInt64(44 + (at & 3)), pasid: UInt32(1 + (at & 7)),
              addressSpace: UInt64(91 + round)),
            pageBase: UInt64(0x40_000 + at * 4096), object: object,
            objectPage: at & 15, permission: at & 1 == 0 ? .readOnly : .writable,
            cachePolicy: .writeBack, largePage: nil)
          if let proof = GpuSharedVirtualMemoryPublicationBridge<BenchmarkOperation>.publish(
            publication, publishSharedTable: { true })
          {
            checksum ^= UInt64(proof.consumer.device) ^ UInt64(proof.consumer.pasid)
              ^ proof.pageBase
          }
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    print("shared-virtual publication conversion checksum \(checksum)")
    return Double(best) / Double(rounds * batch)
  }

  func testPublicationConversionCostDoesNotGrowWithBatchSize() {
    let small = measure(batch: 16)
    let large = measure(batch: 1024)
    print("shared-virtual publication conversion: \(small) ns at batch 16, \(large) ns at batch 1024")
    XCTAssertLessThan(large, small * 3 + 20)
  }
}
