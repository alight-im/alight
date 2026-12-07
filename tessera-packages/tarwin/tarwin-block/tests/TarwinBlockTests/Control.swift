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

  func testControlRecordBoundaryAdmitsOnlyTheOperationKind() {
    let shape = registration()
    let healthRecord = health(1).record()
    let registrationRecord = shape.record()
    let outcome = withControl { control in
      let wrongRegistration = control.register(device: 10, driver: 20, record: healthRecord)
      let registered = control.register(device: 10, driver: 20, record: registrationRecord)
      let wrongHealth = control.reportHealth(device: 10, driver: 20, record: registrationRecord)
      let reported = control.reportHealth(device: 10, driver: 20, record: healthRecord)
      return (wrongRegistration, registered, wrongHealth, reported, control.health(for: 10))
    }
    XCTAssertTrue(
      outcome.0 == .malformedRecord && outcome.1 == nil && outcome.2 == .malformedRecord
        && outcome.3 == nil && outcome.4 == health(1))
  }

  func testControlRegistrationConstructsSchedulerWithoutTranscribingShape() {
    let shape = registration(queues: 2, depth: 5)
    let outcome = withControl { control in
      _ = control.register(device: 10, driver: 20, registration: shape)
      let slab = BlockTestSlotSlab(count: 4)
      guard let queue = control.makeQueue(for: 10, pendingLimit: 4, slots: slab.slots)
      else { return (false, false, false) }
      return (queue.limits == shape.limits, queue.queueCount == 2, queue.depth == 5)
    }
    XCTAssertTrue(outcome.0 && outcome.1 && outcome.2)
  }

  func testEnumerationVisitsLiveRegistrationsInOrderWithCurrentEvidence() {
    let outcome = withControl { control in
      _ = control.register(device: 30, driver: 40, registration: registration(queues: 1))
      _ = control.register(device: 10, driver: 20, registration: registration(queues: 2))
      _ = control.register(device: 20, driver: 30, registration: registration(queues: 3))
      _ = control.reportHealth(device: 10, driver: 20, health: health(4))
      var devices: [UInt64] = []
      var queues: [UInt32] = []
      var healthGenerations: [UInt64?] = []
      let page = control.enumerateRegistered(budget: 3) { entry in
        devices.append(entry.device)
        queues.append(entry.registration.queueCount)
        healthGenerations.append(entry.health?.generation)
      }
      return (devices, queues, healthGenerations, page?.complete, page?.count)
    }
    XCTAssertTrue(
      outcome.0 == [30, 10, 20] && outcome.1 == [1, 2, 3]
        && outcome.2 == [nil, 4, nil] && outcome.3 == true && outcome.4 == 3)
  }

  func testBoundedEnumerationResumesExactlyAtTheNextRegistration() {
    let outcome = withControl { control in
      for device in [10, 11, 12, 13] as [UInt64] {
        _ = control.register(
          device: device, driver: device + 100, registration: registration())
      }
      var first: [UInt64] = []
      var second: [UInt64] = []
      guard let firstPage = control.enumerateRegistered(budget: 2, body: { first.append($0.device) })
      else { return (first, second, UInt32(0), false, UInt32(0), false) }
      guard
        let secondPage = control.enumerateRegistered(
          from: firstPage.cursor, budget: 4, body: { second.append($0.device) })
      else { return (first, second, firstPage.count, firstPage.complete, 0, false) }
      return (
        first, second, firstPage.count, firstPage.complete,
        secondPage.count, secondPage.complete)
    }
    XCTAssertTrue(
      outcome.0 == [10, 11] && outcome.1 == [12, 13] && outcome.2 == 2
        && outcome.3 == false && outcome.4 == 2 && outcome.5 == true)
  }

  func testEnumerationCursorSurvivesRemovalBehindIt() {
    let outcome = withControl { control in
      for device in [10, 11, 12] as [UInt64] {
        _ = control.register(
          device: device, driver: device + 100, registration: registration())
      }
      guard let firstPage = control.enumerateRegistered(budget: 1, body: { _ in }),
        !firstPage.complete, control.remove(device: 10)
      else { return false }
      var devices: [UInt64] = []
      guard
        let secondPage = control.enumerateRegistered(
          from: firstPage.cursor, budget: 3, body: { devices.append($0.device) })
      else { return false }
      return devices == [11, 12] && secondPage.complete
    }
    XCTAssertTrue(outcome)
  }

  func testEnumerationCursorFailsClosedWhenItsRegistrationIsReused() {
    let outcome = withControl { control in
      for device in [10, 11, 12] as [UInt64] {
        _ = control.register(
          device: device, driver: device + 100, registration: registration())
      }
      guard let firstPage = control.enumerateRegistered(budget: 1, body: { _ in }),
        control.remove(device: 11)
      else { return false }
      _ = control.register(device: 20, driver: 120, registration: registration())
      return control.enumerateRegistered(
        from: firstPage.cursor, budget: 2, body: { _ in }) == nil
    }
    XCTAssertTrue(outcome)
  }

  func testEnumerationMatchesARandomRegistrationLifecycleModel() {
    let outcome = withControl(capacity: 32) { control in
      var expected: [UInt64] = []
      var nextDevice: UInt64 = 100
      var random: UInt64 = 0x243f_6a88_85a3_08d3
      for step in 0..<400 {
        random = random &* 6364136223846793005 &+ 1442695040888963407
        if expected.isEmpty || (random >> 62) != 0 {
          let device = nextDevice
          nextDevice += 17
          if control.register(
            device: device, driver: device + 10_000, registration: registration()) == nil
          { expected.append(device) }
        } else {
          let position = Int((random >> 16) % UInt64(expected.count))
          let device = expected.remove(at: position)
          if !control.remove(device: device) { return ([UInt64](), [UInt64]()) }
        }
        if step % 37 == 0, control.count != expected.count { return ([UInt64](), [UInt64]()) }
      }

      var actual: [UInt64] = []
      var cursor = BlockDeviceControlCursor.start
      for _ in 0..<40 {
        guard
          let page = control.enumerateRegistered(
            from: cursor, budget: 3, body: { actual.append($0.device) })
        else { return ([UInt64](), [UInt64]()) }
        cursor = page.cursor
        if page.complete { break }
      }
      return (expected, actual)
    }
    XCTAssertEqual(outcome.1, outcome.0)
  }
}
