import TarwinTime
import XCTest

final class ParavirtualCPUChargePerformanceTests: XCTestCase {
  private final class Memory: @unchecked Sendable {
    let storage = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)

    init() {
      storage.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
      storage.storeBytes(of: UInt64(0), toByteOffset: 0, as: UInt64.self)
      storage.storeBytes(of: UInt32(2), toByteOffset: 8, as: UInt32.self)
    }

    deinit { storage.deallocate() }
  }

  /// Scheduler accounting is a per-CPU constant-time fast path. Sweeping a
  /// 4,096-vCPU machine makes accidental allocation, scanning or quadratic
  /// ownership behavior visible while proving every admitted lane exposes a
  /// stable cursor sample.
  func testMachineChargeBoundaryBenchmarkAtPhysicalLimit() {
    let count = 4_096
    let memory = Memory()
    var slotValues = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: count)
    slotValues.withUnsafeMutableBufferPointer { storage in
      guard var machine = unsafe ParavirtualCPUChargeMachine(storage: storage) else {
        XCTFail("machine table must construct")
        return
      }
      for cpu in 0..<count {
        guard
          let lane = unsafe ParavirtualStealLane(
            cpu: UInt64(cpu), cpuCount: UInt64(count), format: .x64,
            record: UnsafeRawPointer(memory.storage))
        else {
          XCTFail("aligned lane must construct")
          return
        }
        XCTAssertEqual(machine.admit(cpu: cpu, lane: lane, at: 0, barrier: {}), .admitted)
      }

      var accounted = 0
      var chargeTotal: UInt64 = 0
      var step = UInt64(0)
      measure {
        accounted = 0
        chargeTotal = 0
        for _ in 0..<4 {
          step += 1
          for cpu in 0..<count {
            if case .outcome(.advanced(let sample)) = machine.account(
              cpu: cpu, occupancy: cpu % 2 == 0 ? .thread : .idle,
              at: step * 100, barrier: {})
            {
              accounted += 1
              chargeTotal &+= sample.chargeable
            }
          }
        }
      }
      XCTAssertEqual(accounted, count * 4)
      // Even lanes are chargeable threads and continue across measurement
      // iterations; odd lanes are idle and remain at zero. The monotonic
      // boundary itself keeps advancing, so no iteration corrupts the epoch.
      XCTAssertGreaterThan(chargeTotal, 0)
      XCTAssertGreaterThan(machine.sample(cpu: 0) ?? 0, 0)
      XCTAssertEqual(machine.sample(cpu: 1), 0)
    }
  }

  /// Read-only committed cursor samples back scheduler-boundary accounting.
  /// They must stay fixed-table lookups at large-machine scale, never a scan
  /// over lanes or an allocation in the sampler closure.
  func testChargeSampleBenchmarkAtMachineScale() {
    let count = 4_096
    let memory = Memory()
    var slotValues = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: count)
    slotValues.withUnsafeMutableBufferPointer { storage in
      guard var machine = unsafe ParavirtualCPUChargeMachine(storage: storage),
        let lane = unsafe ParavirtualStealLane(
          cpu: 0, cpuCount: UInt64(count), format: .x64,
          record: UnsafeRawPointer(memory.storage))
      else {
        XCTFail("machine composition must construct")
        return
      }
      XCTAssertEqual(machine.admit(cpu: 0, lane: lane, at: 0, barrier: {}), .admitted)
      var total: UInt64 = 0
      measure {
        total = 0
        for _ in 0..<100_000 {
          total &+= machine.sample(cpu: 0) ?? 1
        }
      }
      XCTAssertEqual(total, 0)
    }
  }

  /// Live active-thread samples are the hot read path for ThreadCpu and
  /// ProcessCpu clocks. They perform one consistent host-record read and
  /// bounded fixed-point-free arithmetic per sampled CPU; the number of lanes
  /// in the machine must not enter the cost.
  func testActiveThreadLiveSampleBenchmarkAtMachineScale() {
    let count = 4_096
    let memory = Memory()
    var slotValues = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: count)
    slotValues.withUnsafeMutableBufferPointer { storage in
      guard var machine = unsafe ParavirtualCPUChargeMachine(storage: storage),
        let lane = unsafe ParavirtualStealLane(
          cpu: 0, cpuCount: UInt64(count), format: .x64,
          record: UnsafeRawPointer(memory.storage))
      else {
        XCTFail("machine composition must construct")
        return
      }
      XCTAssertEqual(machine.admit(cpu: 0, lane: lane, at: 0, barrier: {}), .admitted)
      var total: UInt64 = 0
      var now = UInt64(0)
      measure {
        total = 0
        for _ in 0..<100_000 {
          now &+= 1
          total &+= machine.activeThreadSample(cpu: 0, at: now, barrier: {}) ?? 0
        }
      }
      XCTAssertGreaterThan(total, 0)
    }
  }

  /// XCTest's measurement closure is copyable, while the accounting machine
  /// and process/thread clocks deliberately are not. Owning them in a class
  /// keeps the measured operation exact without making the benchmark depend on
  /// noncopyable closure-capture verification.
  private final class CoherentThreadClockBenchmark {
    var machine: ParavirtualCPUChargeMachine
    var process: ProcessCPUTime
    var thread: ThreadCPUTime

    init(
      machine: consuming ParavirtualCPUChargeMachine,
      process: consuming ProcessCPUTime,
      thread: consuming ThreadCPUTime
    ) {
      self.machine = machine
      self.process = process
      self.thread = thread
    }

    func sample(at monotonic: UInt64) -> UInt64? {
      machine.sampleThreadCPUTime(
        process: process, thread: thread, at: monotonic, barrier: {})
    }
  }

  private func runCoherentThreadClockSampleBenchmark(
    chargeStorage: UnsafeMutableBufferPointer<ParavirtualCPUChargeSlot>,
    processStorage: UnsafeMutableBufferPointer<CPUTimeLane>,
    memory: Memory, count: Int
  ) {
    guard var machine = unsafe ParavirtualCPUChargeMachine(storage: chargeStorage) else {
      XCTFail("coherent accounting machine must construct")
      return
    }
    guard var process = ProcessCPUTime(
      id: 90, frequency: ParavirtualCPUChargeLane.frequency, lanes: processStorage)
    else {
      XCTFail("process clock must construct")
      return
    }
    guard var thread = ThreadCPUTime(id: 91, process: 90) else {
      XCTFail("thread clock must construct")
      return
    }
    guard let lane = unsafe ParavirtualStealLane(
      cpu: 0, cpuCount: UInt64(count), format: .x64,
      record: UnsafeRawPointer(memory.storage))
    else {
      XCTFail("aligned lane must construct")
      return
    }
    XCTAssertEqual(machine.admit(cpu: 0, lane: lane, at: 0, barrier: {}), .admitted)
    guard case .begun = machine.beginThreadAccounting(
      process: &process, thread: &thread, cpu: 0, at: 0, barrier: {})
    else {
      XCTFail("thread run must begin")
      return
    }
    let benchmark = CoherentThreadClockBenchmark(
      machine: machine, process: process, thread: thread)
    var total: UInt64 = 0
    var now = UInt64(0)
    measure {
      total = 0
      for _ in 0..<100_000 {
        now &+= 1
        total &+= benchmark.sample(at: now) ?? 0
      }
    }
    XCTAssertGreaterThan(total, 0)
  }

  /// The joined scheduler/process-clock sampler is also a hot path. At the
  /// architectural machine width it must remain one fixed-table lane lookup,
  /// one consistent host-record read and the process clock's active-lane
  /// arithmetic; it must not scan the machine table or allocate in the
  /// sampler closure.
  func testCoherentThreadClockSampleBenchmarkAtMachineScale() {
    let count = 4_096
    let memory = Memory()
    var slotValues = [ParavirtualCPUChargeSlot](repeating: ParavirtualCPUChargeSlot(), count: count)
    var processLaneValues = [CPUTimeLane](repeating: CPUTimeLane(), count: count)
    slotValues.withUnsafeMutableBufferPointer { chargeStorage in
      processLaneValues.withUnsafeMutableBufferPointer { processStorage in
        runCoherentThreadClockSampleBenchmark(
          chargeStorage: chargeStorage, processStorage: processStorage,
          memory: memory, count: count)
      }
    }
  }
}
