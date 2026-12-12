import TarwinFirmware
import TarwinPowerACPI
import XCTest

final class AcpiEventLookupTests: XCTestCase {
  private func node(_ index: Int32, _ generation: UInt32 = 1) -> AcpiNodeID {
    AcpiNodeID(index: index, generation: generation)
  }

  private func interrupt(_ number: UInt32) -> AcpiInterruptResource {
    AcpiInterruptResource(
      number: number, levelTriggered: true, activeLow: false, shared: false, wakeCapable: false)
  }

  private func gpioPin(
    controller: AcpiNodeID, pin: UInt16, descriptor: UInt32 = 0
  ) -> AcpiGPIOEventPin {
    AcpiGPIOEventPin(
      controller: controller, descriptorIndex: descriptor, pin: pin,
      handler: .event(controller))
  }

  private func gpioDescriptor(
    controller: AcpiNodeID, index: UInt32, trigger: AcpiGPEEventTrigger = .level
  ) -> AcpiGPIOEventDescriptor {
    AcpiGPIOEventDescriptor(
      controller: controller, index: index, pinStart: 0, pinCount: 1,
      trigger: trigger, polarity: .activeHigh, shared: false, wakeCapable: false,
      pinConfiguration: 0, debounceTimeout: 0)
  }

  private func genericEvent(
    device: AcpiNodeID, number: UInt32, index: UInt32 = 0
  ) -> AcpiGenericEvent {
    AcpiGenericEvent(
      device: device, index: index, interrupt: interrupt(number), handler: .event(device))
  }

  private func orderBuffer(
    _ capacity: Int, body: (UnsafeMutableBufferPointer<Int32>) throws -> Void
  ) rethrows {
    let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: capacity)
    defer { order.deallocate() }
    try body(order)
  }

  func testGPIOPinLookupResolvesExactControllerGenerationAndPin() throws {
    let first = node(3, 9)
    let second = node(4, 2)
    let high = node(Int32.max, 0xffff_0000)
    let rows = [
      gpioPin(controller: first, pin: 0x8042, descriptor: 3),
      gpioPin(controller: first, pin: 7, descriptor: 1),
      gpioPin(controller: second, pin: 7, descriptor: 2),
      gpioPin(controller: first, pin: 0x42, descriptor: 4),
      gpioPin(controller: high, pin: 1, descriptor: 5),
    ]
    rows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(rows.count) { order in
        do {
          let lookup = try AcpiGPIOEventPinLookup.make(
            rows: rowBuffer, count: rows.count, order: order).get()
          XCTAssertEqual(lookup.count, rows.count)
          XCTAssertEqual(lookup.pin(controller: first, pin: 7)?.descriptorIndex, 1)
          XCTAssertEqual(lookup.pin(controller: second, pin: 7)?.descriptorIndex, 2)
          XCTAssertEqual(lookup.pin(controller: first, pin: 0x8042)?.descriptorIndex, 3)
          XCTAssertEqual(lookup.pin(controller: high, pin: 1)?.descriptorIndex, 5)
          XCTAssertNil(lookup.pin(controller: node(Int32.max, 0xfffe_ffff), pin: 1))
          XCTAssertNil(lookup.pin(controller: node(3, 8), pin: 7))
          XCTAssertNil(lookup.pin(controller: first, pin: 8))
          XCTAssertNil(lookup.pin(controller: first, pin: UInt16.max))
          XCTAssertNil(lookup.pin(controller: node(-1), pin: 7))
        } catch {
          XCTFail("GPIO lookup construction failed: \(error)")
        }
      }
    }
  }

  func testGenericInterruptLookupResolvesExactDeviceGenerationAndNumber() throws {
    let first = node(8, 3)
    let second = node(9, 1)
    let rows = [
      genericEvent(device: first, number: 0x8000_0042, index: 4),
      genericEvent(device: first, number: 42, index: 1),
      genericEvent(device: second, number: 42, index: 2),
      genericEvent(device: first, number: 0xffff_fffe, index: 3),
    ]
    rows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(rows.count) { order in
        do {
          let lookup = try AcpiGenericEventInterruptLookup.make(
            rows: rowBuffer, count: rows.count, order: order).get()
          XCTAssertEqual(lookup.interrupt(device: first, number: 42)?.index, 1)
          XCTAssertEqual(lookup.interrupt(device: second, number: 42)?.index, 2)
          XCTAssertEqual(lookup.interrupt(device: first, number: 0x8000_0042)?.index, 4)
          XCTAssertEqual(lookup.interrupt(device: first, number: 0xffff_fffe)?.index, 3)
          XCTAssertNil(lookup.interrupt(device: node(8, 2), number: 42))
          XCTAssertNil(lookup.interrupt(device: first, number: 43))
          XCTAssertNil(lookup.interrupt(device: node(-1), number: 42))
        } catch {
          XCTFail("Generic-event lookup construction failed: \(error)")
        }
      }
    }
  }

  func testGPEMethodLookupKeepsFixedAndBlockNumberSpacesSeparate() throws {
    let fixedMethod = node(20, 1)
    let block = node(21, 7)
    let blockMethod = node(22, 1)
    let otherBlock = node(23, 7)
    let rows = [
      AcpiGPEEventMethod(method: blockMethod, space: .blockDevice(block), event: 0x2a, trigger: .edge),
      AcpiGPEEventMethod(method: fixedMethod, space: .fixed, event: 0x2a, trigger: .level),
      AcpiGPEEventMethod(method: node(24), space: .fixed, event: 0x00, trigger: .edge),
      AcpiGPEEventMethod(method: node(25), space: .blockDevice(block), event: 0xff, trigger: .level),
    ]
    rows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(rows.count) { order in
        do {
          let lookup = try AcpiGPEEventMethodLookup.make(
            rows: rowBuffer, count: rows.count, order: order).get()
          XCTAssertEqual(lookup.method(event: 0x2a, space: .fixed)?.method, fixedMethod)
          XCTAssertEqual(lookup.method(event: 0x2a, space: .blockDevice(block))?.method, blockMethod)
          XCTAssertNil(lookup.method(event: 0x2a, space: .blockDevice(otherBlock)))
          XCTAssertNil(lookup.method(event: 0x2a, space: .blockDevice(node(21, 6))))
          XCTAssertNil(lookup.method(event: 0x2b, space: .fixed))
          XCTAssertNil(lookup.method(event: 0x2a, space: .blockDevice(node(-1))))
        } catch {
          XCTFail("GPE lookup construction failed: \(error)")
        }
      }
    }
  }

  func testGPEWakeLookupKeepsFixedAndBlockNumberSpacesSeparate() throws {
    let fixedMethod = node(30, 1)
    let block = node(31, 4)
    let blockMethod = node(32, 1)
    let rows = [
      AcpiGPEWakeMethod(method: blockMethod, space: .blockDevice(block), event: 0x2a),
      AcpiGPEWakeMethod(method: fixedMethod, space: .fixed, event: 0x2a),
      AcpiGPEWakeMethod(method: node(33), space: .fixed, event: 0xff),
    ]
    rows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(rows.count) { order in
        do {
          let lookup = try AcpiGPEWakeMethodLookup.make(
            rows: rowBuffer, count: rows.count, order: order).get()
          XCTAssertEqual(lookup.method(event: 0x2a, space: .fixed)?.method, fixedMethod)
          XCTAssertEqual(lookup.method(event: 0x2a, space: .blockDevice(block))?.method, blockMethod)
          XCTAssertNil(lookup.method(event: 0x2a, space: .blockDevice(node(31, 3))))
          XCTAssertNil(lookup.method(event: 0x2b, space: .fixed))
          XCTAssertEqual(
            lookup.methodForSystemWakeSource(
              AcpiSystemWakeSource(domain: .gpe, index: 0x2a))?.method,
            fixedMethod)
          XCTAssertEqual(
            lookup.methodForSystemWakeSource(
              AcpiSystemWakeSource(domain: .gpeBlockDevice, index: 0x2a), blockDevice: block)?.method,
            blockMethod)
          XCTAssertNil(
            lookup.methodForSystemWakeSource(AcpiSystemWakeSource(domain: .gpeBlockDevice, index: 0x2a)))
          XCTAssertNil(
            lookup.methodForSystemWakeSource(AcpiSystemWakeSource(domain: .pm1Status, index: 0x2a)))
          XCTAssertNil(
            lookup.methodForSystemWakeSource(AcpiSystemWakeSource(domain: .gpe, index: 0x100)))
          XCTAssertNil(
            lookup.methodForSystemWakeSource(AcpiSystemWakeSource(domain: .gpe, index: nil)))
        } catch {
          XCTFail("GPE wake lookup construction failed: \(error)")
        }
      }
    }
  }

  func testGPIODescriptorLookupResolvesExactControllerGenerationAndIndex() throws {
    let first = node(5, 8)
    let second = node(6, 1)
    let rows = [
      gpioDescriptor(controller: first, index: 3, trigger: .edge),
      gpioDescriptor(controller: first, index: 0),
      gpioDescriptor(controller: second, index: 0, trigger: .edge),
      gpioDescriptor(controller: first, index: 0xffff_fffe),
    ]
    rows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(rows.count) { order in
        do {
          let lookup = try AcpiGPIOEventDescriptorLookup.make(
            rows: rowBuffer, count: rows.count, order: order).get()
          XCTAssertEqual(lookup.count, rows.count)
          XCTAssertEqual(lookup.descriptor(controller: first, index: 0)?.trigger, .level)
          XCTAssertEqual(lookup.descriptor(controller: first, index: 3)?.trigger, .edge)
          XCTAssertEqual(lookup.descriptor(controller: second, index: 0)?.trigger, .edge)
          XCTAssertNotNil(lookup.descriptor(controller: first, index: 0xffff_fffe))
          XCTAssertNil(lookup.descriptor(controller: first, index: 1))
          XCTAssertNil(lookup.descriptor(controller: node(5, 7), index: 0))
          XCTAssertNil(lookup.descriptor(controller: node(-1), index: 0))
        } catch {
          XCTFail("GPIO descriptor lookup construction failed: \(error)")
        }
      }
    }
  }

  func testLookupConstructionRejectsDuplicatesMalformedInputAndShortStorage() throws {
    let controller = node(3)
    let gpioRows = [
      gpioPin(controller: controller, pin: 42, descriptor: 0),
      gpioPin(controller: controller, pin: 7, descriptor: 2),
      gpioPin(controller: controller, pin: 42, descriptor: 1),
    ]
    gpioRows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(gpioRows.count) { order in
        XCTAssertEqual(
          AcpiGPIOEventPinLookup.make(rows: rowBuffer, count: gpioRows.count, order: order).failure,
          .duplicateKey)
      }
      orderBuffer(gpioRows.count - 1) { order in
        XCTAssertEqual(
          AcpiGPIOEventPinLookup.make(rows: rowBuffer, count: gpioRows.count, order: order).failure,
          .capacity)
      }
      orderBuffer(gpioRows.count) { order in
        XCTAssertEqual(
          AcpiGPIOEventPinLookup.make(rows: rowBuffer, count: gpioRows.count + 1, order: order).failure,
          .malformedInput)
      }
    }

    let descriptorRows = [
      gpioDescriptor(controller: controller, index: 2),
      gpioDescriptor(controller: controller, index: 0),
      gpioDescriptor(controller: controller, index: 2),
    ]
    descriptorRows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(descriptorRows.count) { order in
        XCTAssertEqual(
          AcpiGPIOEventDescriptorLookup.make(
            rows: rowBuffer, count: descriptorRows.count, order: order).failure,
          .duplicateKey)
      }
    }

    let malformedDescriptorRows = [gpioDescriptor(controller: node(-1), index: 0)]
    malformedDescriptorRows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(1) { order in
        XCTAssertEqual(
          AcpiGPIOEventDescriptorLookup.make(rows: rowBuffer, count: 1, order: order).failure,
          .malformedInput)
      }
      orderBuffer(0) { order in
        XCTAssertEqual(
          AcpiGPIOEventDescriptorLookup.make(rows: rowBuffer, count: 1, order: order).failure,
          .capacity)
      }
    }

    let noPinRows = [gpioPin(controller: controller, pin: UInt16.max)]
    noPinRows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(1) { order in
        XCTAssertEqual(
          AcpiGPIOEventPinLookup.make(rows: rowBuffer, count: 1, order: order).failure,
          .malformedInput)
      }
    }

    let device = node(8)
    let genericRows = [
      genericEvent(device: device, number: 42, index: 0),
      genericEvent(device: device, number: 0x8000_0000, index: 2),
      genericEvent(device: device, number: 42, index: 1),
    ]
    genericRows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(genericRows.count) { order in
        XCTAssertEqual(
          AcpiGenericEventInterruptLookup.make(rows: rowBuffer, count: genericRows.count, order: order).failure,
          .duplicateKey)
      }
    }

    let gpeRows = [
      AcpiGPEEventMethod(method: node(20), space: .fixed, event: 4, trigger: .edge),
      AcpiGPEEventMethod(method: node(22), space: .fixed, event: 5, trigger: .edge),
      AcpiGPEEventMethod(method: node(21), space: .fixed, event: 4, trigger: .level),
    ]
    gpeRows.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(gpeRows.count) { order in
        XCTAssertEqual(
          AcpiGPEEventMethodLookup.make(rows: rowBuffer, count: gpeRows.count, order: order).failure,
          .duplicateKey)
      }
    }

    let emptyGPIO: [AcpiGPIOEventPin] = []
    emptyGPIO.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(1) { order in
        XCTAssertNoThrow(
          try AcpiGPIOEventPinLookup.make(rows: rowBuffer, count: 0, order: order).get())
      }
    }

    // Equal numbers in different device/controller/space keys are not duplicates.
    let distinctGPIO = [
      gpioPin(controller: node(3), pin: 42),
      gpioPin(controller: node(4), pin: 42),
    ]
    distinctGPIO.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(distinctGPIO.count) { order in
        XCTAssertNoThrow(
          try AcpiGPIOEventPinLookup.make(rows: rowBuffer, count: distinctGPIO.count, order: order).get())
      }
    }
    let distinctGPE = [
      AcpiGPEEventMethod(method: node(20), space: .fixed, event: 4, trigger: .edge),
      AcpiGPEEventMethod(method: node(21), space: .blockDevice(node(0, 0)), event: 4, trigger: .edge),
    ]
    distinctGPE.withUnsafeBufferPointer { rowBuffer in
      orderBuffer(distinctGPE.count) { order in
        XCTAssertNoThrow(
          try AcpiGPEEventMethodLookup.make(rows: rowBuffer, count: distinctGPE.count, order: order).get())
      }
    }
  }

  /// Package and runtime descriptor lookup must not scan unrelated `_AEI`
  /// rows. It uses the same immutable order as pin dispatch, so the large
  /// controller case remains close to logarithmic rather than linear.
  func testGPIODescriptorLookupCostDoesNotScanRows() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> (build: Double, lookup: Double) {
      let controller = node(3)
      let rows = (0..<count).map { index in
        gpioDescriptor(controller: controller, index: UInt32(index))
      }
      return try rows.withUnsafeBufferPointer { rowBuffer in
        let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count)
        defer { order.deallocate() }
        let buildStart = nanoseconds()
        let lookup = try AcpiGPIOEventDescriptorLookup.make(
          rows: rowBuffer, count: count, order: order).get()
        let build = Double(nanoseconds() - buildStart) / Double(count)
        for row in rows {
          XCTAssertNotNil(lookup.descriptor(controller: controller, index: row.index))
        }
        let target = rows[count - 1].index
        var best = Double.infinity
        var sum: UInt64 = 0
        for _ in 0..<7 {
          let start = nanoseconds()
          for _ in 0..<5_000 {
            if let row = lookup.descriptor(controller: controller, index: target) {
              sum += UInt64(row.index)
            }
          }
          best = min(best, Double(nanoseconds() - start) / 5_000)
        }
        XCTAssertGreaterThan(sum, 0)
        return (build: build, lookup: best)
      }
    }
    let small = try measure(256)
    let large = try measure(4_096)
    print(
      "ACPI GPIO descriptor index: build \(small.build) ns/row at 256, \(large.build) at 4,096;",
      "lookup \(small.lookup) ns at 256 rows, \(large.lookup) at 4,096")
    XCTAssertLessThan(large.build, max(small.build, 50) * 4)
    XCTAssertLessThan(large.lookup, max(small.lookup, 20) * 2)
  }

  /// Dispatch lookup must not scan the published rows. The sorted index's
  /// worst case grows only logarithmically, so 4,096 rows cost close to 256
  /// rows rather than sixteen times as much per lookup.
  func testGPIOPinLookupCostDoesNotScanRows() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> (build: Double, lookup: Double) {
      let controller = node(3)
      // 32,769 is odd and therefore a permutation of the UInt16 pin space.
      // The wide pins exercise both key bytes while staying unique here.
      let rows = (0..<count).map { index in
        gpioPin(
          controller: controller,
          pin: UInt16(truncatingIfNeeded: index &* 32_769),
          descriptor: UInt32(index))
      }
      return try rows.withUnsafeBufferPointer { rowBuffer in
        let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count)
        defer { order.deallocate() }
        let buildStart = nanoseconds()
        let lookup = try AcpiGPIOEventPinLookup.make(
          rows: rowBuffer, count: count, order: order).get()
        let build = Double(nanoseconds() - buildStart) / Double(count)
        for row in rows {
          XCTAssertEqual(
            lookup.pin(controller: controller, pin: row.pin)?.descriptorIndex,
            row.descriptorIndex)
        }
        let target = rows[count - 1].pin
        var best = Double.infinity
        var sum: UInt64 = 0
        for _ in 0..<7 {
          let start = nanoseconds()
          for _ in 0..<5_000 {
            if let row = lookup.pin(controller: controller, pin: target) {
              sum += UInt64(row.descriptorIndex)
            }
          }
          best = min(best, Double(nanoseconds() - start) / 5_000)
        }
        XCTAssertGreaterThan(sum, 0)
        return (build: build, lookup: best)
      }
    }
    let small = try measure(256)
    let large = try measure(4_096)
    print(
      "ACPI GPIO pin index: build \(small.build) ns/row at 256, \(large.build) at 4,096;",
      "lookup \(small.lookup) ns at 256 rows, \(large.lookup) at 4,096")
    XCTAssertLessThan(large.build, max(small.build, 50) * 4)
    XCTAssertLessThan(large.lookup, max(small.lookup, 20) * 2)
  }
}
