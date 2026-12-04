import XCTest
@testable import TvGpuGuest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// MMIO decode, negotiation, registration and teardown are fixed-cost
/// operations: the register file is direct-indexed storage and image lookup
/// is bounded by the per-lane slot count. Their cost must not grow with the
/// number of retired lanes, registrations or accesses behind them.
final class TvGpuDeviceInterfaceScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testAccessAndLifecycleCostDoesNotGrowAtScale() {
    let laneCount = 4
    let imagesPerLane = 8
    let lanes = UnsafeMutablePointer<TvGpuInterfaceLaneSlot>.allocate(capacity: laneCount)
    let images = UnsafeMutablePointer<TvGpuInterfaceImageSlot>.allocate(
      capacity: laneCount * imagesPerLane)
    defer {
      lanes.deallocate()
      images.deallocate()
    }
    for index in 0..<laneCount { lanes[index] = TvGpuInterfaceLaneSlot() }
    for index in 0..<(laneCount * imagesPerLane) { images[index] = TvGpuInterfaceImageSlot() }
    guard var interface = TvGpuDeviceInterface(
      device: 9, deviceEpoch: 3,
      features: TvGpuParavirtualFeature.validMask,
      maximumCommandCapacity: 256, maximumReceiptCapacity: 256,
      lanes: UnsafeMutableBufferPointer(start: lanes, count: laneCount),
      images: UnsafeMutableBufferPointer(start: images, count: laneCount * imagesPerLane),
      imagesPerLane: imagesPerLane)
    else {
      XCTFail("interface construction failed")
      return
    }
    var machine = BenchmarkMachine()

    let iterations = 4000
    let batch = 500
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let lane = iteration % laneCount
      // Select the lane, write a complete request and negotiate it.
      if interface.access(
        .store, offset: TvGpuDeviceInterface.laneSelectOffset, bytes: 4,
        value: UInt64(lane), machine: &machine, imageInUse: { _, _ in false })
        != .stored { failures &+= 1 }
      writeBenchRequest(&interface, &machine, lane: lane)
      if interface.access(
        .store, offset: TvGpuDeviceInterface.negotiateOffset, bytes: 4,
        value: 1, machine: &machine, imageInUse: { _, _ in false })
        != .stored { failures &+= 1 }
      if interface.laneStatus(lane) != .live { failures &+= 1 }
      // Control loads, a doorbell routing and one registration lifecycle.
      if case .load = interface.access(
        .load, offset: TvGpuDeviceInterface.laneEpochOffset, bytes: 8,
        value: 0, machine: &machine, imageInUse: { _, _ in false })
      {} else { failures &+= 1 }
      let slot = TvGpuDeviceInterface.doorbellSlotBase(lane: lane)
      if case .doorbell = interface.access(
        .store, offset: slot, bytes: 4, value: 0,
        machine: &machine, imageInUse: { _, _ in false })
      {} else { failures &+= 1 }
      writeBenchImage(&interface, &machine, id: 40, lane: lane)
      if interface.access(
        .store, offset: TvGpuDeviceInterface.regSubmitOffset, bytes: 4,
        value: 1, machine: &machine, imageInUse: { _, _ in false })
        != .stored { failures &+= 1 }
      if interface.resolveImage(lane: lane, id: 40) == nil { failures &+= 1 }
      // Reset, drain and confirm idle before the next cycle on this lane.
      if interface.access(
        .store, offset: TvGpuDeviceInterface.laneResetOffset, bytes: 4,
        value: 1, machine: &machine, imageInUse: { _, _ in false })
        != .stored { failures &+= 1 }
      interface.completeTeardown(lane)
      if interface.laneStatus(lane) != .idle { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = Self.nanoseconds()
      }
    }
    XCTAssertEqual(failures, 0, "fixed-cost operations failed at scale")
    XCTAssertGreaterThan(batchTimes.count, 1)
    // No batch may cost meaningfully more than the first: history, retired
    // epochs and registration churn must not reintroduce a scan.
    if let first = batchTimes.first {
      for (index, time) in batchTimes.enumerated() where index > 0 {
        XCTAssertLessThanOrEqual(
          time, first * 2 + 50_000,
          "batch \(index) cost \(time) grew past first batch \(first)")
      }
    }
  }

  private func writeBenchRequest(
    _ interface: inout TvGpuDeviceInterface,
    _ machine: inout BenchmarkMachine, lane: Int
  ) {
    let commandRing = machine.ramBase + 0x1000
    let receiptRing = machine.ramBase + 0x8000
    interface.access(
      .store, offset: TvGpuDeviceInterface.reqFeaturesOffset, bytes: 8,
      value: 0, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.reqCommandCapacityOffset, bytes: 4,
      value: 64, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.reqReceiptCapacityOffset, bytes: 4,
      value: 64, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.reqClientOffset, bytes: 8,
      value: 7, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.reqContextOffset, bytes: 8,
      value: 11, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.commandRingBaseOffset, bytes: 8,
      value: commandRing, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.receiptRingBaseOffset, bytes: 8,
      value: receiptRing, machine: &machine, imageInUse: { _, _ in false })
  }

  private func writeBenchImage(
    _ interface: inout TvGpuDeviceInterface,
    _ machine: inout BenchmarkMachine, id: UInt64, lane: Int
  ) {
    interface.access(
      .store, offset: TvGpuDeviceInterface.regIdOffset, bytes: 8,
      value: id, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.regBaseOffset, bytes: 8,
      value: machine.ramBase + 0x20_0000, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.regBytesOffset, bytes: 8,
      value: 64 * 64 * 4, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.regWidthOffset, bytes: 4,
      value: 64, machine: &machine, imageInUse: { _, _ in false })
    interface.access(
      .store, offset: TvGpuDeviceInterface.regHeightOffset, bytes: 4,
      value: 64, machine: &machine, imageInUse: { _, _ in false })
  }
}

private struct BenchmarkMachine: TvGpuInterfaceMachine {
  let ramBase: UInt64 = 0x1_0000_0000
  let ramBytes: UInt64 = 0x1000_0000

  mutating func validateInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool {
    bytes > 0 && base >= ramBase && base - ramBase <= ramBytes
      && bytes <= ramBytes - (base - ramBase)
  }

  mutating func zeroInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool {
    validateInterfaceGuestMemory(base: base, bytes: bytes)
  }
}
