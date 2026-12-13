import Foundation
import TarwinGPUMemory
import TarwinMM
import XCTest

private let benchmarkInvalidate: GpuSharedVirtualInvalidate = { raw, _, _, _, _ in
  raw.assumingMemoryBound(to: UInt64.self).pointee &+= 1
  return true
}

private let benchmarkPublish: GpuSharedVirtualPublish = { raw, publication, publishShared in
  guard publishShared() else { return nil }
  raw.assumingMemoryBound(to: UInt64.self).pointee &+= 1
  return GpuSharedVirtualDevicePublicationProof(
    consumer: publication.consumer, pageBase: publication.pageBase,
    permission: publication.permission)
}

/// The trusted process-namespace table and the two fixed IOMMU dispatch
/// tables sit on memory revocation and device-fault paths. Lookup and exact
/// withdrawal/registration must stay indexed operations beside thousands of
/// live entries, never scans of processes, devices or PASIDs.
final class SharedVirtualDispatchBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func processSpaces(population: Int) -> GpuSharedVirtualProcessSpaces? {
    let entries = UnsafeMutableBufferPointer<GpuSharedVirtualProcessSpaceEntry>.allocate(
      capacity: population)
    var indexCount = 1
    while indexCount < population * 2 { indexCount <<= 1 }
    let index = UnsafeMutableBufferPointer<Int32>.allocate(capacity: indexCount)
    let memoryIndex = UnsafeMutableBufferPointer<Int32>.allocate(capacity: indexCount)
    let state = UnsafeMutablePointer<GpuSharedVirtualProcessSpaceState>.allocate(capacity: 1)
    return GpuSharedVirtualProcessSpaces(
      entries: entries, index: index, memoryIndex: memoryIndex, state: state)
  }

  private func measureProcessLookup(population: Int) -> Double {
    guard let spaces = processSpaces(population: population) else {
      XCTFail("process table")
      return .infinity
    }
    for at in 0..<population {
      XCTAssertTrue(
        spaces.register(
          process: UInt64(10_000 + at), memorySpace: UInt64(1 << 32) + UInt64(at * 4096)))
    }
    let fanout = min(population, 256)
    let rounds = 2000
    var best = UInt64.max
    var checksum: UInt64 = 0
    for _ in 0..<12 {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        for at in 0..<fanout {
          checksum ^= spaces.memorySpace(ofObjectProcess: UInt64(10_000 + at)) ?? 0
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    print("shared-virtual process lookup checksum \(checksum)")
    return Double(best) / Double(rounds * fanout)
  }

  private func measureProcessWithdrawRegister(population: Int) -> Double {
    guard let spaces = processSpaces(population: population) else {
      XCTFail("process table")
      return .infinity
    }
    for at in 0..<population {
      XCTAssertTrue(
        spaces.register(
          process: UInt64(20_000 + at), memorySpace: UInt64(1 << 33) + UInt64(at * 4096)))
    }
    let process = UInt64(20_000 + population - 1)
    let memorySpace = UInt64(1 << 33) + UInt64((population - 1) * 4096)
    let rounds = 2000
    var best = UInt64.max
    for _ in 0..<12 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard spaces.withdraw(process: process, memorySpace: memorySpace),
          spaces.register(process: process, memorySpace: memorySpace)
        else {
          XCTFail("exact process withdrawal/registration")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(spaces.liveCount, population)
    return Double(best) / Double(rounds)
  }

  private func measureInvalidation(population: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<GpuSharedVirtualInvalidationEntry>.allocate(
      capacity: population + 1)
    let table = GpuSharedVirtualInvalidation(entries: storage)
    let counters = UnsafeMutablePointer<UInt64>.allocate(capacity: population)
    for at in 0..<population {
      counters.advanced(by: at).initialize(to: 0)
      XCTAssertTrue(
        table.register(
          group: UInt64(30_000 + at), context: UnsafeMutableRawPointer(counters + at),
          invalidate: benchmarkInvalidate))
    }
    let fanout = min(population, 256)
    let rounds = 1000
    var best = UInt64.max
    for _ in 0..<12 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        for at in 0..<fanout {
          guard
            table.invalidate(
              device: UInt64(30_000 + at), pasid: UInt32(at + 1),
              base: sharedBase, size: 4096)
          else {
            XCTFail("registered invalidation")
            return .infinity
          }
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds * fanout)
  }

  private func publication(device: UInt64, pasid: UInt32) -> GpuSharedVirtualDevicePublication {
    GpuSharedVirtualDevicePublication(
      consumer: .devicePageRequest(device: device, pasid: pasid, addressSpace: 44),
      pageBase: 0x5000, object: MemoryObjectHandle(coordinationObject: 1, generation: 2)!,
      objectPage: 0, permission: .writable, cachePolicy: .writeBack, largePage: nil)
  }

  private func measurePublication(population: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<GpuSharedVirtualPublicationEntry>.allocate(
      capacity: population + 1)
    let table = GpuSharedVirtualPublication(entries: storage)
    let counters = UnsafeMutablePointer<UInt64>.allocate(capacity: population)
    for at in 0..<population {
      counters.advanced(by: at).initialize(to: 0)
      XCTAssertTrue(
        table.register(
          group: UInt64(40_000 + at), context: UnsafeMutableRawPointer(counters + at),
          publish: benchmarkPublish))
    }
    let fanout = min(population, 256)
    let rounds = 1000
    var best = UInt64.max
    var edits: UInt64 = 0
    for _ in 0..<12 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        for at in 0..<fanout {
          guard
            table.publish(
              publication(device: UInt64(40_000 + at), pasid: UInt32(at + 1)),
              publishSharedTable: {
                edits &+= 1
                return true
              }) != nil
          else {
            XCTFail("registered publication")
            return .infinity
          }
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    print("shared-virtual publication benchmark edits \(edits)")
    return Double(best) / Double(rounds * fanout)
  }

  func testProcessNamespaceOperationsStayFlatBesideThousandsOfRegistrations() {
    let lookupFew = measureProcessLookup(population: 16)
    let lookupMany = measureProcessLookup(population: 8192)
    let mutationFew = measureProcessWithdrawRegister(population: 16)
    let mutationMany = measureProcessWithdrawRegister(population: 8192)
    print(
      "shared-virtual process lookup: \(lookupFew) ns beside 16, \(lookupMany) ns beside 8192; "
        + "withdraw+register: \(mutationFew) ns beside 16, \(mutationMany) ns beside 8192")
    XCTAssertLessThan(lookupMany, lookupFew * 3 + 100)
    XCTAssertLessThan(mutationMany, mutationFew * 3 + 200)
  }

  func testIommuDispatchStaysFlatBesideHundredsOfAdapters() {
    let invalidationFew = measureInvalidation(population: 8)
    let invalidationMany = measureInvalidation(population: 512)
    let publicationFew = measurePublication(population: 8)
    let publicationMany = measurePublication(population: 512)
    print(
      "shared-virtual invalidation dispatch: \(invalidationFew) ns beside 8, "
        + "\(invalidationMany) ns beside 512; publication dispatch: \(publicationFew) ns beside 8, "
        + "\(publicationMany) ns beside 512")
    XCTAssertLessThan(invalidationMany, invalidationFew * 3 + 100)
    XCTAssertLessThan(publicationMany, publicationFew * 3 + 150)
  }
}
