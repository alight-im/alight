import Foundation
import TarwinSecurity
import XCTest

@testable import TarwinSecurityKernel

/// A store through a hardware port costs one alias (or one opening of the
/// key) whatever the size of the protected run and the number of CPUs
/// (Tarwin.md section 25.2.1; repository performance rule). Each figure is
/// the best of several repetitions.
final class HardwarePortBenchmarks: XCTestCase {
  private func cost<Port: ProtectedMemoryPort>(
    images: Int, cpus: Int, operations: Int, freeKey: Bool = false,
    port: (HostTranslation, Int, inout [UnsafeMutableRawPointer]) -> Port?
  ) throws -> UInt64 {
    let fixture = try HardwareFixture(cpus: cpus, images: images, processes: 4, port: port)
    let data = fixture.data
    if freeKey { fixture.hardware.keyIsFree() }
    var best = UInt64.max
    fixture.hardware.run(cpu: cpus - 1) {
      // The measured records are the last of the run.
      var held: [CodeSigningReference] = []
      for n in 1..<images {
        guard
          case .named(let image) = data.nameImage(
            source: .verifiedImage, identity: identity(UInt64(n)), canonicalByteCount: 0x4000,
            train: 26)
        else { return XCTFail("fill stopped at \(n)") }
        held.append(image)
      }
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<operations {
          guard
            case .named(let image) = data.nameImage(
              source: .verifiedImage, identity: identity(0), canonicalByteCount: 0x4000, train: 26)
          else { return XCTFail("table full") }
          _ = data.markExecutable(image)
          _ = data.unload(image)
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
    }
    return best
  }

  func testStoreCostDoesNotGrowWithTheRunOrTheMachine() throws {
    let operations = 500
    _ = try cost(images: 8, cpus: 1, operations: operations, port: aliasPort)
    let small = try cost(images: 8, cpus: 1, operations: operations, port: aliasPort)
    let large = try cost(images: 100_000, cpus: 512, operations: operations, port: aliasPort)
    let smallKey = try cost(images: 8, cpus: 1, operations: operations, freeKey: true, port: keyedPort)
    let largeKey = try cost(images: 100_000, cpus: 512, operations: operations, freeKey: true, port: keyedPort)
    print(
      "hardware ports, \(operations) image lifetimes:",
      "alias \(small) ns in a run of 8 records on 1 CPU, \(large) ns in 100000 on 512;",
      "key \(smallKey) ns and \(largeKey) ns")
    // A run 12,500 times larger. The alias figures include this host's
    // cost of mapping one page; the key figures are the port alone.
    XCTAssertLessThan(large, small * 8 + 2_000_000)
    XCTAssertLessThan(largeKey, smallKey * 8 + 2_000_000)
  }
}
