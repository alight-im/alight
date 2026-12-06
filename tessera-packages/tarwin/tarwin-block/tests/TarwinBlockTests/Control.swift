import TarwinBlockWire
import XCTest

@testable import TarwinBlock

final class BlockDeviceControlTests: XCTestCase {
  private func registration(queues: UInt32 = 2, depth: UInt32 = 8) -> BlockDeviceRegistration {
    let limits = BlockLimits(
      capacity: 4096, blockBytes: 4096, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false,
      physicalBlockBytes: 4096, optimalTransferBlocks: 16, writeCache: .writeBack)!
    return BlockDeviceRegistration(limits: limits, queueCount: queues, queueDepth: depth)!
  }

  private func withControl<R>(
    capacity: Int = 8, _ body: (inout BlockDeviceControl) -> R
  ) -> R {
    var slotStorage = (0..<capacity).map { _ in BlockDeviceControlSlot() }
    var bucketStorage = [Int32](repeating: -1, count: capacity)
    return slotStorage.withUnsafeMutableBufferPointer { slots in
      bucketStorage.withUnsafeMutableBufferPointer { buckets in
        var control = BlockDeviceControl(slots: slots, buckets: buckets)!
        return body(&control)
      }
    }
  }

  private func health(_ generation: UInt64) -> BlockDeviceHealth {
    BlockDeviceHealth(
      generation: generation, wearMilliPercent: generation == 1 ? 100 : 200,
      temperatureMilliKelvin: 300_000, mediaErrors: generation - 1, selfTest: .passed)!
  }

  func testRegistrationPublishesExactDeviceShape() {
    let shape = registration()
    let answer = withControl { control in
      control.register(device: 10, driver: 20, registration: shape)
      return control.registration(for: 10)
    }
    XCTAssertEqual(answer, shape)
  }

  func testDuplicateDeviceRegistrationIsRefused() {
    let rejection = withControl { control in
      _ = control.register(device: 10, driver: 20, registration: registration())
      return control.register(device: 10, driver: 21, registration: registration())
    }
    XCTAssertEqual(rejection, .duplicateDevice)
  }

  func testReplacementAdoptsNewDriverOnlyForIdenticalShape() {
    let outcome = withControl { control in
      _ = control.register(device: 10, driver: 20, registration: registration())
      let changed = control.replace(device: 10, driver: 21, registration: registration(queues: 1))
      let exact = control.replace(device: 10, driver: 22, registration: registration())
      return (changed, exact, control.driver(for: 10))
    }
    XCTAssertTrue(outcome.0 == .registrationChanged && outcome.1 == nil && outcome.2 == 22)
  }

  func testHealthRequiresCurrentDriverAndAdvancingGeneration() {
    let outcome = withControl { control in
      _ = control.register(device: 10, driver: 20, registration: registration())
      let wrong = control.reportHealth(device: 10, driver: 21, health: health(1))
      _ = control.reportHealth(device: 10, driver: 20, health: health(2))
      let stale = control.reportHealth(device: 10, driver: 20, health: health(1))
      return (wrong, stale, control.health(for: 10)?.generation)
    }
    XCTAssertTrue(outcome.0 == .wrongDriver && outcome.1 == .staleHealth && outcome.2 == 2)
  }

  func testReplacementDriverBoundaryAdmitsItsFirstHealthGeneration() {
    let generation = withControl { control in
      _ = control.register(device: 10, driver: 20, registration: registration())
      _ = control.reportHealth(device: 10, driver: 20, health: health(9))
      _ = control.replace(device: 10, driver: 21, registration: registration())
      _ = control.reportHealth(device: 10, driver: 21, health: health(1))
      return control.health(for: 10)?.generation
    }
    XCTAssertEqual(generation, 1)
  }

  func testRemovalErasesExactlyTheDeviceRegistration() {
    let outcome = withControl { control in
      _ = control.register(device: 10, driver: 20, registration: registration())
      _ = control.register(device: 11, driver: 21, registration: registration())
      let removed = control.remove(device: 10)
      return (removed, control.registration(for: 10) != nil, control.registration(for: 11) != nil)
    }
    XCTAssertTrue(outcome.0 && !outcome.1 && outcome.2)
  }

  func testCapacityRefusalIsPermanentEvidence() {
    let outcome = withControl(capacity: 1) { control in
      _ = control.register(device: 10, driver: 20, registration: registration())
      let rejection = control.register(device: 11, driver: 21, registration: registration())
      _ = control.remove(device: 10)
      _ = control.register(device: 12, driver: 22, registration: registration())
      return (rejection, control.didOverflow)
    }
    XCTAssertTrue(outcome.0 == .capacity && outcome.1)
  }
}
