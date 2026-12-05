import XCTest

@testable import VirtioGuest

/// A register-level model of a modern virtio PCI common configuration: the
/// selectors, per-queue size ceiling, enable and MSI-X vector state, notify
/// offsets and the device-status gate a real device has. `dropVectorWrites`
/// makes the model a device that silently drops the vector write of one
/// queue, which the specification permits of nothing but a broken device.
private final class CommonConfig {
  var status: UInt32 = 11
  let numQueues: UInt32
  var select: UInt32 = 0
  var sizes: [UInt32]
  var enabled: [UInt32]
  var vectors: [UInt32]
  let notifyOffsets: [UInt32]
  var dropVectorWrites: Set<Int> = []
  /// Every write as (register, width, value), for ordering evidence.
  var log: [(UInt32, UInt32, UInt32)] = []

  init(numQueues: Int, queueSize: UInt32 = 8, notifyStride: UInt32 = 4) {
    self.numQueues = UInt32(numQueues)
    sizes = [UInt32](repeating: queueSize, count: numQueues)
    enabled = [UInt32](repeating: 0, count: numQueues)
    vectors = [UInt32](repeating: 0xffff, count: numQueues)
    notifyOffsets = (0..<numQueues).map { UInt32($0) * notifyStride }
  }

  func read(_ reg: UInt32, _ width: UInt32) -> UInt32 {
    let queue = Int(select)
    switch reg {
    case 18: return numQueues
    case 20: return status
    case 24: return queue < sizes.count ? sizes[queue] : 0
    case 26: return queue < vectors.count ? vectors[queue] : 0
    case 28: return queue < enabled.count ? enabled[queue] : 0
    case 30: return queue < notifyOffsets.count ? notifyOffsets[queue] : 0
    default: return 0
    }
  }

  func write(_ reg: UInt32, _ width: UInt32, _ value: UInt32) {
    log.append((reg, width, value))
    let queue = Int(select)
    switch reg {
    case 20: status = value
    case 22: select = value
    case 24: if queue < sizes.count { sizes[queue] = min(sizes[queue], value) }
    case 26:
      if queue < vectors.count, !dropVectorWrites.contains(queue) {
        vectors[queue] = value
      }
    case 28: if queue < enabled.count { enabled[queue] = value }
    default: break
    }
  }

  /// Whether the MSI-X vector write of queue `queue` preceded its enable
  /// write in everything the device observed.
  func vectorBoundBeforeEnable(queue: UInt32) -> Bool {
    var bound = false
    var selected: UInt32 = 0
    for (reg, _, value) in log {
      if reg == 22 { selected = value }
      if reg == 26, selected == queue { bound = true }
      if reg == 28, selected == queue { return bound }
    }
    return false
  }
}

/// A register-level model of a modern virtio MMIO transport's queue
/// registers: selector, per-queue size ceiling, ready state and the device
/// status gate. MMIO has no per-queue vector binding or doorbell window;
/// notification is a later write of the queue number to the shared
/// queue-notify register, outside establishment.
private final class MmioQueueModel {
  var status: UInt32 = 11
  var select: UInt32 = 0
  var sizes: [UInt32]
  var enabled: [UInt32]
  /// Every write as (register, value), for ordering evidence.
  var log: [(UInt32, UInt32)] = []

  init(numQueues: Int, queueSize: UInt32 = 8) {
    sizes = [UInt32](repeating: queueSize, count: numQueues)
    enabled = [UInt32](repeating: 0, count: numQueues)
  }

  func read(_ reg: UInt32) -> UInt32 {
    let queue = Int(select)
    switch reg {
    case 0x34: return queue < sizes.count ? sizes[queue] : 0
    case 0x38: return queue < sizes.count ? sizes[queue] : 0
    case 0x44: return queue < enabled.count ? enabled[queue] : 0
    case 0x70: return status
    default: return 0
    }
  }

  func write(_ reg: UInt32, _ value: UInt32) {
    log.append((reg, value))
    let queue = Int(select)
    switch reg {
    case 0x30: select = value
    case 0x38: if queue < sizes.count { sizes[queue] = min(sizes[queue], value) }
    case 0x44: if queue < enabled.count { enabled[queue] = value }
    case 0x70: status = value
    default: break
    }
  }

  /// Whether all six queue-memory address writes of queue `queue` preceded
  /// its ready write in everything the device observed.
  func memoryPublishedBeforeEnable(queue: UInt32) -> Bool {
    var selected: UInt32 = 0
    var published: Set<UInt32> = []
    for (reg, value) in log {
      if reg == 0x30 {
        selected = value
        published = []
      }
      if selected == queue, [0x80, 0x84, 0x90, 0x94, 0xa0, 0xa4].contains(reg) {
        published.insert(reg)
      }
      if reg == 0x44, selected == queue { return published.count == 6 }
    }
    return false
  }

  var selectors: [UInt32] { log.filter { $0.0 == 0x30 }.map { $0.1 } }
}

final class MultiQueueTransportTests: XCTestCase {
  private func memory(_ index: Int, count: UInt32 = 8) -> QueueMemory {
    let base = UInt64(0x1_0000 + index * 0x4000)
    return QueueMemory(count: count, descriptors: base, available: base + 2048, used: base + 3072)
  }

  private let window = PciWindow(bar: 0, offset: 0, length: 4096)
  private var transport: TransportWindows {
    TransportWindows(
      common: window, notify: PciWindow(bar: 0, offset: 4096, length: 4096),
      isr: window, config: window, multiplier: 2)
  }

  func testBlockEstablishmentBindsVectorsBeforeEnablingEachQueue() {
    var plan = BlockMultiQueue(exposed: 4, chosen: 3)!
    let device = CommonConfig(numQueues: 4)
    var consulted: [UInt32] = []
    let doorbells = establishPciBlockQueues(
      plan: &plan, memories: [memory(0), memory(1), memory(2)], transport: transport,
      read: device.read, write: device.write,
      vector: { queue in consulted.append(queue); return UInt16(truncatingIfNeeded: queue + 1) })
    XCTAssertEqual(doorbells, [4096, 4104, 4112])
    XCTAssertTrue(plan.readyToEnable)
    XCTAssertEqual(consulted, [0, 1, 2])
    XCTAssertEqual(device.vectors[0], 1)
    XCTAssertEqual(device.vectors[1], 2)
    XCTAssertEqual(device.vectors[2], 3)
    for queue: UInt32 in 0...2 {
      XCTAssertTrue(device.vectorBoundBeforeEnable(queue: queue))
    }
    XCTAssertEqual(device.enabled[3], 0)
  }

  func testBlockEstablishmentRefusesTheUnassignedVectorSentinel() {
    var plan = BlockMultiQueue(exposed: 4, chosen: 3)!
    let device = CommonConfig(numQueues: 4)
    let doorbells = establishPciBlockQueues(
      plan: &plan, memories: [memory(0), memory(1), memory(2)], transport: transport,
      read: device.read, write: device.write,
      vector: { queue in queue == 1 ? 0xffff : UInt16(truncatingIfNeeded: queue) })
    XCTAssertNil(doorbells)
    XCTAssertFalse(plan.readyToEnable)
    XCTAssertFalse(plan.queueOpen(0))
    XCTAssertEqual(device.enabled[0], 1)
    XCTAssertEqual(device.enabled[1], 0)
    // The pass ended at queue 1: queue 2's selector was never written.
    XCTAssertFalse(device.log.contains { $0.0 == 22 && $0.2 == 2 })
  }

  func testBlockEstablishmentRefusesADeviceDroppingTheVectorWrite() {
    var plan = BlockMultiQueue(exposed: 4, chosen: 2)!
    let device = CommonConfig(numQueues: 4)
    device.dropVectorWrites = [0]
    let doorbells = establishPciBlockQueues(
      plan: &plan, memories: [memory(0), memory(1)], transport: transport,
      read: device.read, write: device.write,
      vector: { _ in 5 })
    XCTAssertNil(doorbells)
    XCTAssertEqual(device.enabled[0], 0)
    XCTAssertFalse(plan.readyToEnable)
  }

  func testBlockEstablishmentRefusesMalformedCompositionsUntouched() {
    var plan = BlockMultiQueue(exposed: 4, chosen: 2)!
    let device = CommonConfig(numQueues: 4)
    XCTAssertNil(
      establishPciBlockQueues(
        plan: &plan, memories: [memory(0)], transport: transport,
        read: device.read, write: device.write, vector: { _ in nil }))
    XCTAssertTrue(device.log.isEmpty)
    var enabledPlan = BlockMultiQueue(exposed: 4, chosen: 2)!
    _ = enabledPlan.established(queue: 0)
    _ = enabledPlan.established(queue: 1)
    _ = enabledPlan.enable()
    XCTAssertNil(
      establishPciBlockQueues(
        plan: &enabledPlan, memories: [memory(0), memory(1)], transport: transport,
        read: device.read, write: device.write, vector: { _ in nil }))
    XCTAssertTrue(device.log.isEmpty)
  }

  func testNetworkEstablishmentFollowsTheExactVirtqueueInterleaving() {
    var plan = NetMultiQueue(maximum: 4, chosen: 2, controlQueue: true)!
    let device = CommonConfig(numQueues: 9)
    var consulted: [UInt32] = []
    let doorbells = establishPciNetQueues(
      plan: &plan,
      receive: [memory(0), memory(2)], transmit: [memory(1), memory(3)],
      control: memory(4), transport: transport,
      read: device.read, write: device.write,
      vector: { queue in consulted.append(queue); return UInt16(truncatingIfNeeded: queue + 1) })
    XCTAssertEqual(consulted, [0, 1, 2, 3, 8])
    guard let doorbells else {
      XCTFail("establishment refused")
      return
    }
    XCTAssertEqual(doorbells.count, 9)
    XCTAssertEqual(doorbells[0], 4096)
    XCTAssertEqual(doorbells[1], 4104)
    XCTAssertEqual(doorbells[2], 4112)
    XCTAssertEqual(doorbells[3], 4120)
    XCTAssertNil(doorbells[4])
    XCTAssertNil(doorbells[7])
    XCTAssertEqual(doorbells[8], 4160)
    XCTAssertTrue(plan.readyToActivate)
    XCTAssertEqual(plan.activation(), 2)
  }

  func testNetworkEstablishmentRefusesAControlMemoryTheNegotiationLacks() {
    var plan = NetMultiQueue(maximum: 1, chosen: 1, controlQueue: false)!
    let device = CommonConfig(numQueues: 2)
    XCTAssertNil(
      establishPciNetQueues(
        plan: &plan, receive: [memory(0)], transmit: [memory(1)],
        control: memory(2), transport: transport,
        read: device.read, write: device.write, vector: { _ in nil }))
    XCTAssertTrue(device.log.isEmpty)
  }

  func testNetworkEstablishmentFailureStopsBeforeLaterPairs() {
    var plan = NetMultiQueue(maximum: 4, chosen: 2, controlQueue: true)!
    let device = CommonConfig(numQueues: 9)
    device.dropVectorWrites = [2]
    let doorbells = establishPciNetQueues(
      plan: &plan,
      receive: [memory(0), memory(2)], transmit: [memory(1), memory(3)],
      control: memory(4), transport: transport,
      read: device.read, write: device.write, vector: { _ in 1 })
    XCTAssertNil(doorbells)
    XCTAssertEqual(device.enabled[0], 1)
    XCTAssertEqual(device.enabled[1], 1)
    XCTAssertEqual(device.enabled[2], 0)
    XCTAssertFalse(plan.readyToActivate)
    XCTAssertNil(plan.activation())
    // The control queue's selector was never written.
    XCTAssertFalse(device.log.contains { $0.0 == 22 && $0.2 == 8 })
  }

  func testSharedInterruptFallbackNeedsNoVector() {
    var plan = BlockMultiQueue(exposed: 2, chosen: 2)!
    let device = CommonConfig(numQueues: 2)
    let doorbells = establishPciBlockQueues(
      plan: &plan, memories: [memory(0), memory(1)], transport: transport,
      read: device.read, write: device.write, vector: { _ in nil })
    XCTAssertNotNil(doorbells)
    XCTAssertTrue(plan.readyToEnable)
    XCTAssertEqual(device.vectors[0], 0xffff)
    XCTAssertFalse(device.log.contains { $0.0 == 26 })
  }

  func testMmioBlockEstablishmentPublishesMemoryBeforeReadyInQueueOrder() {
    var plan = BlockMultiQueue(exposed: 4, chosen: 3)!
    let device = MmioQueueModel(numQueues: 4)
    XCTAssertTrue(
      establishMmioBlockQueues(
        plan: &plan, memories: [memory(0), memory(1), memory(2)],
        read: device.read, write: device.write))
    XCTAssertEqual(device.selectors, [0, 1, 2])
    XCTAssertTrue(plan.readyToEnable)
    for queue: UInt32 in 0...2 {
      XCTAssertTrue(device.memoryPublishedBeforeEnable(queue: queue))
      XCTAssertEqual(device.enabled[Int(queue)], 1)
    }
    XCTAssertEqual(device.enabled[3], 0)
  }

  func testMmioBlockEstablishmentFailureStopsBeforeLaterQueues() {
    var plan = BlockMultiQueue(exposed: 4, chosen: 3)!
    let device = MmioQueueModel(numQueues: 4)
    device.sizes[1] = 4
    XCTAssertFalse(
      establishMmioBlockQueues(
        plan: &plan, memories: [memory(0), memory(1), memory(2)],
        read: device.read, write: device.write))
    XCTAssertFalse(plan.readyToEnable)
    XCTAssertFalse(plan.queueOpen(0))
    XCTAssertEqual(device.enabled[0], 1)
    XCTAssertEqual(device.enabled[1], 0)
    XCTAssertFalse(device.log.contains { $0.0 == 0x30 && $0.1 == 2 })
  }

  func testMmioBlockEstablishmentRefusesMalformedCompositionsUntouched() {
    var plan = BlockMultiQueue(exposed: 4, chosen: 2)!
    let device = MmioQueueModel(numQueues: 4)
    XCTAssertFalse(
      establishMmioBlockQueues(
        plan: &plan, memories: [memory(0)], read: device.read, write: device.write))
    XCTAssertTrue(device.log.isEmpty)
    var enabledPlan = BlockMultiQueue(exposed: 4, chosen: 2)!
    _ = enabledPlan.established(queue: 0)
    _ = enabledPlan.established(queue: 1)
    _ = enabledPlan.enable()
    XCTAssertFalse(
      establishMmioBlockQueues(
        plan: &enabledPlan, memories: [memory(0), memory(1)],
        read: device.read, write: device.write))
    XCTAssertTrue(device.log.isEmpty)
  }

  func testMmioNetworkEstablishmentFollowsTheExactVirtqueueInterleaving() {
    var plan = NetMultiQueue(maximum: 4, chosen: 2, controlQueue: true)!
    let device = MmioQueueModel(numQueues: 9)
    XCTAssertTrue(
      establishMmioNetQueues(
        plan: &plan,
        receive: [memory(0), memory(2)], transmit: [memory(1), memory(3)],
        control: memory(4), read: device.read, write: device.write))
    XCTAssertEqual(device.selectors, [0, 1, 2, 3, 8])
    for queue: UInt32 in [0, 1, 2, 3, 8] {
      XCTAssertTrue(device.memoryPublishedBeforeEnable(queue: queue))
      XCTAssertEqual(device.enabled[Int(queue)], 1)
    }
    XCTAssertEqual(device.enabled[4], 0)
    XCTAssertTrue(plan.readyToActivate)
    XCTAssertEqual(plan.activation(), 2)
  }

  func testMmioNetworkEstablishmentFailureStopsBeforeLaterPairs() {
    var plan = NetMultiQueue(maximum: 4, chosen: 2, controlQueue: true)!
    let device = MmioQueueModel(numQueues: 9)
    device.sizes[2] = 4
    XCTAssertFalse(
      establishMmioNetQueues(
        plan: &plan,
        receive: [memory(0), memory(2)], transmit: [memory(1), memory(3)],
        control: memory(4), read: device.read, write: device.write))
    XCTAssertEqual(device.enabled[0], 1)
    XCTAssertEqual(device.enabled[1], 1)
    XCTAssertEqual(device.enabled[2], 0)
    XCTAssertFalse(plan.readyToActivate)
    XCTAssertNil(plan.activation())
    XCTAssertFalse(device.log.contains { $0.0 == 0x30 && $0.1 == 8 })
  }

  func testMmioNetworkEstablishmentRefusesAControlMemoryTheNegotiationLacks() {
    var plan = NetMultiQueue(maximum: 1, chosen: 1, controlQueue: false)!
    let device = MmioQueueModel(numQueues: 2)
    XCTAssertFalse(
      establishMmioNetQueues(
        plan: &plan, receive: [memory(0)], transmit: [memory(1)],
        control: memory(2), read: device.read, write: device.write))
    XCTAssertTrue(device.log.isEmpty)
  }
}
