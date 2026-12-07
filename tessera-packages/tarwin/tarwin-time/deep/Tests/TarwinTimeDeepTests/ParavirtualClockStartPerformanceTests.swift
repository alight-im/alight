import TarwinTime
import TarwinTimeDeep
import XCTest

final class ParavirtualClockStartPerformanceTests: XCTestCase {
  /// Clock-start composition is a fixed-size rendezvous: two consistent-copy
  /// scale reads around two counter samples, one wall-clock copy and exact
  /// synthetic-domain arithmetic. Drive it at machine scale so an
  /// allocation, retry scan or input-dependent loop is visible in CI's
  /// benchmark baseline.
  func testClockStartBenchmarkAtMachineScale() {
    let wall = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 4)
    let system = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 4)
    defer {
      wall.deallocate()
      system.deallocate()
    }
    wall.initializeMemory(as: UInt8.self, repeating: 0, count: 16)
    system.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    wall.storeBytes(of: UInt32(1), as: UInt32.self)
    wall.storeBytes(of: UInt32(20), toByteOffset: 4, as: UInt32.self)
    wall.storeBytes(of: UInt32(2), as: UInt32.self)
    system.storeBytes(of: UInt32(1), as: UInt32.self)
    system.storeBytes(of: UInt64(1_000), toByteOffset: 8, as: UInt64.self)
    system.storeBytes(of: UInt64(5_000), toByteOffset: 16, as: UInt64.self)
    system.storeBytes(of: UInt32(0xaaaa_aaab), toByteOffset: 24, as: UInt32.self)
    system.storeBytes(of: Int8(0), toByteOffset: 28, as: Int8.self)
    system.storeBytes(of: UInt8(1), toByteOffset: 29, as: UInt8.self)
    system.storeBytes(of: UInt32(2), as: UInt32.self)

    let hypervisor = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    guard let lane = unsafe X64ParavirtualClockLane(
      cpu: 0, cpuCount: 1, record: UnsafeRawPointer(system)),
      let wallBinding = unsafe X64ParavirtualWallClockBinding(record: UnsafeRawPointer(wall))
    else {
      XCTFail("valid records refused binding")
      return
    }

    var total = UInt64(0)
    var failures = 0
    measure {
      failures = 0
      for cpu in UInt64(0)..<65_536 {
        let result = deepParavirtualClockStart(
          lane: lane, wallClock: wallBinding, hypervisor: hypervisor,
          counter: { 1_000 + cpu }, barrier: {})
        switch result {
        case .success(let start):
          total &+= start.originCounter & 0xffff
        case .failure:
          failures += 1
        }
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertNotEqual(total, 0)
  }

  /// Joined secondary admission adds one direct-indexed epoch-table mutation
  /// to the fixed-size lane proof. Exercise every dense vCPU slot at machine
  /// scale; repeated benchmark iterations hit `alreadyAdmitted` only after
  /// performing the same lane proof, so allocation, scans or hidden retry
  /// behavior remain visible without resetting proof evidence inside the
  /// measured region.
  func testJoinedSecondaryAdmissionBenchmarkAtMachineScale() {
    let system = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 4)
    defer { system.deallocate() }
    system.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    system.storeBytes(of: UInt32(1), as: UInt32.self)
    system.storeBytes(of: UInt64(1_000), toByteOffset: 8, as: UInt64.self)
    system.storeBytes(of: UInt64(5_000), toByteOffset: 16, as: UInt64.self)
    system.storeBytes(of: UInt32(0xaaaa_aaab), toByteOffset: 24, as: UInt32.self)
    system.storeBytes(of: Int8(0), toByteOffset: 28, as: Int8.self)
    system.storeBytes(of: UInt8(1), toByteOffset: 29, as: UInt8.self)
    system.storeBytes(of: UInt32(2), as: UInt32.self)

    let hypervisor = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    var lanes: [X64ParavirtualClockLane] = []
    lanes.reserveCapacity(4_096)
    for cpu in UInt64(0)..<4_096 {
      guard let lane = unsafe X64ParavirtualClockLane(
        cpu: cpu, cpuCount: 4_096, record: UnsafeRawPointer(system))
      else {
        XCTFail("valid vCPU lane refused binding")
        return
      }
      lanes.append(lane)
    }

    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 4_096)
    slots.withUnsafeMutableBufferPointer { storage in
      guard let table = unsafe DeepMachineClockAdmission(
        storage: storage, frequency: 1_000_000_000, bootCPU: 0)
      else {
        XCTFail("valid machine table refused binding")
        return
      }
      var admitted = 0
      var total = UInt64(0)
      measure {
        admitted = 0
        for index in 0..<4_096 {
          let lane = lanes[index]
          let result = deepParavirtualAdmitSecondary(
            into: table, lane: lane, hypervisor: hypervisor,
            counter: { 1_000 + UInt64(index) }, barrier: {})
          if case .admitted(let snapshot) = result.outcome {
            admitted += 1
            total &+= snapshot.counter
          }
        }
      }
      XCTAssertEqual(admitted, 4_096)
      XCTAssertNotEqual(total, 0)
    }
  }
}
