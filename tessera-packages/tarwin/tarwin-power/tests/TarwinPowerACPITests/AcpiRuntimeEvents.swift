import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func runtimeEventTable() -> [UInt8] {
  amlRootDefinitionBlock(
    wakeName("RTV", wakeInteger(0))
      + amlScope(
        ["_GPE"],
        body:
          amlMethod("_E2A", arguments: 0, body: amlStore(wakeInteger(42), to: "RTV"))
          + amlMethod("_L01", arguments: 0, body: amlStore(wakeInteger(1), to: "RTV")))
      + wakeDevice(
        "GPI0",
        wakeMethod("_EVT", argumentCount: 1, body: wakeStoreArgument(0, to: "RTV"))
          + amlMethod("_E24", arguments: 0, body: amlStore(wakeInteger(0x24), to: "RTV")))
      + wakeDevice(
        "GED0",
        wakeMethod("_EVT", argumentCount: 1, body: wakeStoreArgument(0, to: "RTV"))
          + amlMethod("_E2A", arguments: 0, body: amlStore(wakeInteger(0x2a), to: "RTV"))))
}

private func runtimeSlots(_ capacity: Int) -> UnsafeMutableBufferPointer<AcpiRuntimeEventSlot> {
  let slots = UnsafeMutableBufferPointer<AcpiRuntimeEventSlot>.allocate(capacity: capacity)
  for index in 0..<capacity { slots.initializeElement(at: index, to: AcpiRuntimeEventSlot()) }
  return slots
}

private func gpeLookup(_ row: AcpiGPEEventMethod) throws -> (
  rows: UnsafeMutableBufferPointer<AcpiGPEEventMethod>,
  order: UnsafeMutableBufferPointer<Int32>,
  lookup: AcpiGPEEventMethodLookup
) {
  let rows = UnsafeMutableBufferPointer<AcpiGPEEventMethod>.allocate(capacity: 1)
  rows.initializeElement(at: 0, to: row)
  let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1)
  let lookup = try AcpiGPEEventMethodLookup.make(
    rows: UnsafeBufferPointer(rows), count: 1, order: order).get()
  return (rows, order, lookup)
}

private func gpioLookup(_ row: AcpiGPIOEventPin) throws -> (
  rows: UnsafeMutableBufferPointer<AcpiGPIOEventPin>,
  order: UnsafeMutableBufferPointer<Int32>,
  lookup: AcpiGPIOEventPinLookup
) {
  let rows = UnsafeMutableBufferPointer<AcpiGPIOEventPin>.allocate(capacity: 1)
  rows.initializeElement(at: 0, to: row)
  let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1)
  let lookup = try AcpiGPIOEventPinLookup.make(
    rows: UnsafeBufferPointer(rows), count: 1, order: order).get()
  return (rows, order, lookup)
}

private func gpioDescriptorLookup(_ row: AcpiGPIOEventDescriptor) throws -> (
  rows: UnsafeMutableBufferPointer<AcpiGPIOEventDescriptor>,
  order: UnsafeMutableBufferPointer<Int32>,
  lookup: AcpiGPIOEventDescriptorLookup
) {
  let rows = UnsafeMutableBufferPointer<AcpiGPIOEventDescriptor>.allocate(capacity: 1)
  rows.initializeElement(at: 0, to: row)
  let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1)
  let lookup = try AcpiGPIOEventDescriptorLookup.make(
    rows: UnsafeBufferPointer(rows), count: 1, order: order).get()
  return (rows, order, lookup)
}

private func genericLookup(_ row: AcpiGenericEvent) throws -> (
  rows: UnsafeMutableBufferPointer<AcpiGenericEvent>,
  order: UnsafeMutableBufferPointer<Int32>,
  lookup: AcpiGenericEventInterruptLookup
) {
  let rows = UnsafeMutableBufferPointer<AcpiGenericEvent>.allocate(capacity: 1)
  rows.initializeElement(at: 0, to: row)
  let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1)
  let lookup = try AcpiGenericEventInterruptLookup.make(
    rows: UnsafeBufferPointer(rows), count: 1, order: order).get()
  return (rows, order, lookup)
}

final class AcpiRuntimeEventTests: XCTestCase {
  func testFixedGPEIntakeQueuesAndDrainsTheExactMethod() throws {
    var acpi = loaded(runtimeEventTable())
    let methodNode = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_E2A"]))
    let row = AcpiGPEEventMethod(
      method: methodNode, space: .fixed, event: 0x2a, trigger: .edge)
    let backing = try gpeLookup(row)
    defer {
      backing.rows.deallocate()
      backing.order.deallocate()
    }

    let slots = runtimeSlots(2)
    defer { slots.deallocate() }
    var queue = AcpiRuntimeEventQueue(slots: slots)!
    XCTAssertEqual(
      queue.enqueueFixedGPE(0x2a, methods: backing.lookup), .queued(.fixedGPE(row)))
    XCTAssertEqual(queue.count, 1)
    XCTAssertEqual(queue.overflowCount, 0)

    let drain = try XCTUnwrap(acpiDrainRuntimeEvent(&acpi, queue: &queue))
    XCTAssertEqual(drain.consumption, .fixedGPE(row))
    XCTAssertNil(drain.failure)
    XCTAssertEqual(acpiInteger(&acpi, path: ["RTV"]), 42)
    XCTAssertEqual(queue.count, 0)
    XCTAssertNil(acpiDrainRuntimeEvent(&acpi, queue: &queue))
  }

  func testGPEIntakeKeepsFixedAndBlockSpacesDistinct() throws {
    var acpi = loaded(runtimeEventTable())
    let fixedNode = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_L01"]))
    let blockNode = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_E2A"]))
    let blockDevice = AcpiNodeID(index: 37, generation: 4)
    let fixed = AcpiGPEEventMethod(method: fixedNode, space: .fixed, event: 1, trigger: .level)
    let block = AcpiGPEEventMethod(
      method: blockNode, space: .blockDevice(blockDevice), event: 1, trigger: .edge)
    let rows = UnsafeMutableBufferPointer<AcpiGPEEventMethod>.allocate(capacity: 2)
    defer { rows.deallocate() }
    rows.initializeElement(at: 0, to: fixed)
    rows.initializeElement(at: 1, to: block)
    let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
    defer { order.deallocate() }
    let lookup = try AcpiGPEEventMethodLookup.make(
      rows: UnsafeBufferPointer(rows), count: 2, order: order).get()

    let slots = runtimeSlots(2)
    defer { slots.deallocate() }
    var queue = AcpiRuntimeEventQueue(slots: slots)!
    XCTAssertEqual(
      queue.enqueueGPE(1, space: .fixed, methods: lookup), .queued(.fixedGPE(fixed)))
    XCTAssertEqual(
      queue.enqueueGPE(1, space: .blockDevice(blockDevice), methods: lookup),
      .queued(.fixedGPE(block)))
    XCTAssertEqual(queue.count, 2)
    XCTAssertEqual(queue.dequeue(), .fixedGPE(fixed))
    XCTAssertEqual(queue.dequeue(), .fixedGPE(block))
  }

  func testFixedGPEIntakeSeparatesAbsenceOverflowAndMethodVocabulary() throws {
    var acpi = loaded(runtimeEventTable())
    let methodNode = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_E2A"]))
    let row = AcpiGPEEventMethod(
      method: methodNode, space: .fixed, event: 0x2a, trigger: .edge)
    let backing = try gpeLookup(row)
    defer {
      backing.rows.deallocate()
      backing.order.deallocate()
    }

    let slots = runtimeSlots(1)
    defer { slots.deallocate() }
    var queue = AcpiRuntimeEventQueue(slots: slots)!
    XCTAssertEqual(queue.enqueueFixedGPE(0x100, methods: backing.lookup), .outsideMethodVocabulary)
    XCTAssertEqual(queue.enqueueFixedGPE(1, methods: backing.lookup), .noMethod)
    XCTAssertEqual(queue.enqueueFixedGPE(0x2a, methods: backing.lookup), .queued(.fixedGPE(row)))
    XCTAssertEqual(queue.enqueueFixedGPE(0x2a, methods: backing.lookup), .full(.fixedGPE(row)))
    XCTAssertEqual(queue.count, 1)
    XCTAssertEqual(queue.overflowCount, 1)

    let drain = try XCTUnwrap(acpiDrainRuntimeEvent(&acpi, queue: &queue))
    XCTAssertNil(drain.failure)
    XCTAssertEqual(queue.count, 0)
    XCTAssertEqual(queue.enqueueFixedGPE(0x2a, methods: backing.lookup), .queued(.fixedGPE(row)))
  }

  func testGPIOIntakeCopiesDescriptorTriggerAndDrainsEventArgument() throws {
    var acpi = loaded(runtimeEventTable())
    let controller = try XCTUnwrap(acpiNode(acpi, path: ["GPI0"]))
    let evt = try XCTUnwrap(acpiNode(acpi, path: ["GPI0", "_EVT"]))
    let pin = AcpiGPIOEventPin(
      controller: controller, descriptorIndex: 0, pin: 300, handler: .event(evt))
    let backing = try gpioLookup(pin)
    defer {
      backing.rows.deallocate()
      backing.order.deallocate()
    }
    let descriptorBacking = try gpioDescriptorLookup(
      AcpiGPIOEventDescriptor(
        controller: controller, index: 0, pinStart: 0, pinCount: 1,
        trigger: .level, polarity: .activeLow, shared: true, wakeCapable: true,
        pinConfiguration: 0, debounceTimeout: 20))
    defer {
      descriptorBacking.rows.deallocate()
      descriptorBacking.order.deallocate()
    }

    let slots = runtimeSlots(1)
    defer { slots.deallocate() }
    var queue = AcpiRuntimeEventQueue(slots: slots)!
    XCTAssertEqual(
      queue.enqueueGPIOEvent(
        controller: controller, pin: 300, pins: backing.lookup,
        descriptors: descriptorBacking.lookup),
      .queued(.gpio(pin, trigger: .level)))

    let drain = try XCTUnwrap(acpiDrainRuntimeEvent(&acpi, queue: &queue))
    XCTAssertEqual(drain.consumption.trigger, .level)
    XCTAssertNil(drain.failure)
    XCTAssertEqual(acpiInteger(&acpi, path: ["RTV"]), 300)
  }

  func testGPIOIntakeRejectsMismatchedDescriptorEvidence() throws {
    var acpi = loaded(runtimeEventTable())
    let controller = try XCTUnwrap(acpiNode(acpi, path: ["GPI0"]))
    let evt = try XCTUnwrap(acpiNode(acpi, path: ["GPI0", "_EVT"]))
    let pin = AcpiGPIOEventPin(
      controller: controller, descriptorIndex: 1, pin: 14, handler: .event(evt))
    let backing = try gpioLookup(pin)
    defer {
      backing.rows.deallocate()
      backing.order.deallocate()
    }
    let descriptorBacking = try gpioDescriptorLookup(
      AcpiGPIOEventDescriptor(
        controller: controller, index: 0, pinStart: 0, pinCount: 1,
        trigger: .edge, polarity: .activeHigh, shared: false, wakeCapable: false,
        pinConfiguration: 0, debounceTimeout: 0))
    defer {
      descriptorBacking.rows.deallocate()
      descriptorBacking.order.deallocate()
    }
    let slots = runtimeSlots(1)
    defer { slots.deallocate() }
    var queue = AcpiRuntimeEventQueue(slots: slots)!
    XCTAssertEqual(
      queue.enqueueGPIOEvent(
        controller: controller, pin: 14, pins: backing.lookup,
        descriptors: descriptorBacking.lookup),
      .inconsistentEvidence)
    XCTAssertEqual(queue.count, 0)
  }

  func testGenericEventIntakeAndDrainUseTheExactInterruptEvidence() throws {
    var acpi = loaded(runtimeEventTable())
    let device = try XCTUnwrap(acpiNode(acpi, path: ["GED0"]))
    let evt = try XCTUnwrap(acpiNode(acpi, path: ["GED0", "_EVT"]))
    let row = AcpiGenericEvent(
      device: device, index: 0,
      interrupt: AcpiInterruptResource(
        number: 300, levelTriggered: true, activeLow: false, shared: false,
        wakeCapable: true),
      handler: .event(evt))
    let backing = try genericLookup(row)
    defer {
      backing.rows.deallocate()
      backing.order.deallocate()
    }

    let slots = runtimeSlots(1)
    defer { slots.deallocate() }
    var queue = AcpiRuntimeEventQueue(slots: slots)!
    XCTAssertEqual(
      queue.enqueueGenericEvent(device: device, interrupt: 300, events: backing.lookup),
      .queued(.generic(row)))
    XCTAssertEqual(
      queue.enqueueGenericEvent(device: device, interrupt: 301, events: backing.lookup),
      .noMethod)
    XCTAssertEqual(
      queue.enqueueGenericEvent(device: device, interrupt: 300, events: backing.lookup),
      .full(.generic(row)))

    let drain = try XCTUnwrap(acpiDrainRuntimeEvent(&acpi, queue: &queue))
    XCTAssertEqual(drain.consumption.trigger, .level)
    XCTAssertNil(drain.failure)
    XCTAssertEqual(acpiInteger(&acpi, path: ["RTV"]), 300)
  }

  func testZeroCapacityQueueRefusesWithoutRepresentingAnEvent() throws {
    var acpi = loaded(runtimeEventTable())
    let methodNode = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_E2A"]))
    let row = AcpiGPEEventMethod(method: methodNode, space: .fixed, event: 0x2a, trigger: .edge)
    let backing = try gpeLookup(row)
    defer {
      backing.rows.deallocate()
      backing.order.deallocate()
    }
    let slots = runtimeSlots(0)
    defer { slots.deallocate() }
    var queue = AcpiRuntimeEventQueue(slots: slots)!
    XCTAssertEqual(queue.capacity, 0)
    XCTAssertEqual(queue.enqueueFixedGPE(0x2a, methods: backing.lookup), .full(.fixedGPE(row)))
    XCTAssertEqual(queue.count, 0)
    XCTAssertEqual(queue.overflowCount, 1)
    XCTAssertNil(acpiDrainRuntimeEvent(&acpi, queue: &queue))
  }

  func testQueueKeepsFIFOOrderAcrossRingWrap() throws {
    var acpi = loaded(runtimeEventTable())
    let edgeNode = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_E2A"]))
    let levelNode = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_L01"]))
    let edge = AcpiGPEEventMethod(method: edgeNode, space: .fixed, event: 0x2a, trigger: .edge)
    let level = AcpiGPEEventMethod(method: levelNode, space: .fixed, event: 1, trigger: .level)

    let slots = runtimeSlots(2)
    defer { slots.deallocate() }
    var queue = AcpiRuntimeEventQueue(slots: slots)!
    XCTAssertTrue(queue.enqueue(.fixedGPE(edge)))
    XCTAssertTrue(queue.enqueue(.fixedGPE(level)))
    XCTAssertNotNil(queue.dequeue())
    XCTAssertTrue(queue.enqueue(.fixedGPE(edge)))

    XCTAssertEqual(queue.dequeue(), .fixedGPE(level))
    XCTAssertEqual(queue.dequeue(), .fixedGPE(edge))
    XCTAssertNil(queue.dequeue())
    XCTAssertEqual(queue.count, 0)
  }

  func testInvocationFailureIsExactCompletionEvidence() throws {
    var acpi = loaded(
      amlRootDefinitionBlock(
        amlScope(
          ["_GPE"],
          body: amlReturningMethod("_E01", arguments: 0, returning: wakeInteger(0)))))
    let method = try XCTUnwrap(acpiNode(acpi, path: ["_GPE", "_E01"]))
    let row = AcpiGPEEventMethod(method: method, space: .fixed, event: 1, trigger: .edge)
    XCTAssertEqual(
      acpiInvokeRuntimeEvent(&acpi, consumption: .fixedGPE(row)),
      .fixedGPE(.malformedEventMethod))
  }
}
