import TarwinPower
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The workspace performance rule applies to power management too: object
/// operations may not scan accumulated history. These benchmarks compare the
/// quietest early and late fixed-size batches. Taking the quietest batch on
/// both sides avoids depending on the shared test machine's scheduling noise;
/// an implementation whose cost grows with completed operations still diverges.
final class PowerScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private static func checkScale(
    _ batches: [UInt64], batch: Int, iterations: Int, _ name: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(batches.count, iterations / batch, file: file, line: line)
    XCTAssertGreaterThanOrEqual(batches.count, 4, file: file, line: line)
    let half = batches.count / 2
    guard let first = batches[..<half].min(), let last = batches[half...].min() else { return }
    let perOperation = Double(last) / Double(batch)
    print("\(name): \(perOperation) ns per operation")
    print("\(name) batch times (ns per \(batch)): \(batches)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(name) cost grew from \(first) to \(last) ns per batch over \(iterations) operations",
      file: file, line: line)
    XCTAssertLessThan(
      perOperation, 500_000,
      "\(name) cost \(perOperation) ns exceeds the constant-time bound",
      file: file, line: line)
  }

  private static func batches(
    iterations: Int, batch: Int, operation: (Int) -> Void
  ) -> [UInt64] {
    var result: [UInt64] = []
    var start = nanoseconds()
    for iteration in 0..<iterations {
      operation(iteration)
      if (iteration + 1) % batch == 0 {
        let end = nanoseconds()
        result.append(end - start)
        start = end
      }
    }
    return result
  }

  /// Acquire, validation and release are direct fixed-slot free-list operations.
  /// A scan of prior generations or processes would grow over these iterations.
  func testWakeLockOperationCostDoesNotGrowAtScale() {
    withWakeLocks(64) { locks in
      var failures = 0
      let measured = Self.batches(iterations: 8_000, batch: 1_000) { _ in
        let id = locks.acquire(42, .system, true, kind: .cpu, deadline: .max)
        if id == 0 || !locks.release(id) { failures &+= 1 }
      }
      XCTAssertEqual(failures, 0)
      Self.checkScale(measured, batch: 1_000, iterations: 8_000, "wake-lock acquire+release")
    }
  }

  /// Expiry is timer/admission-path work. The deadline heap and the counted
  /// system-scope bit must keep acquire+expire+admission cost nearly unchanged
  /// when the fixed table capacity grows; a scan of empty slots would diverge.
  func testWakeLockExpiryCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withWakeLocks(capacity) { locks in
        var failures = 0
        let measured = Self.batches(iterations: 8_000, batch: 1_000) { _ in
          let id = locks.acquire(42, .system, true, kind: .cpu, deadline: 1)
          if id == 0 {
            failures &+= 1
            return
          }
          var expired = 0
          var holder: WakeHolder?
          locks.expire(now: 1) { expired &+= 1; holder = $0 }
          // Expiry ends the power assertion but not object lifetime. Close the
          // terminal object here so this benchmark measures the steady-state
          // expire+close path rather than intentional retained-handle growth.
          if let holder, !locks.release(holder.id) { failures &+= 1 }
          if expired != 1 || locks.preventsSystemSleep() { failures &+= 1 }
        }
        XCTAssertEqual(failures, 0)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("wake-lock expiry quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "wake-lock expiry cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// DeviceKit's slot-power query uses the fixed scope hash index. With the
  /// same load factor at small and large capacities, unrelated locks in other
  /// buckets and all empty slots must stay out of the query path.
  func testWakeLockDeviceQueryCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withWakeLocks(capacity) { locks in
        let occupants = capacity * 3 / 4
        var failures = 0
        for device in 0..<occupants {
          if locks.acquire(
            UInt64(device + 1), .device(UInt64(device)), true, kind: .network, deadline: nil) == 0
          { failures &+= 1 }
        }
        let target = UInt64(occupants / 2)
        let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
          if !locks.preventsSleep(.device(target)) { failures &+= 1 }
        }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(locks.count, occupants)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("wake-lock device-query quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "wake-lock device-query cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// The power service's who-holds-what view and final object destruction
  /// must follow live assertions only. A scan of empty fixed capacity would
  /// diverge here.
  func testWakeLockSnapshotAndFinalCloseCostDoNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withWakeLocks(capacity) { locks in
        var seen = 0
        let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
          let id = locks.acquire(42, .device(7), true, kind: .network, deadline: nil)
          if id == 0 {
            XCTFail()
            return
          }
          locks.forEachHolder { _ in seen &+= 1 }
          if !locks.release(id) { XCTFail() }
        }
        XCTAssertEqual(seen, 4_000)
        XCTAssertEqual(locks.count, 0)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("wake-lock snapshot+final-close quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "wake-lock snapshot+final-close cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// CPU interval settlement and an ordered driver-counter report are the two
  /// steady-state accounting operations. Both mutate fixed slots only.
  func testEnergyAccountingOperationCostDoesNotGrowAtScale() throws {
    var accounts = [EnergyAccountSlot](repeating: .init(), count: 1)
    var cpus = [EnergyCPUSlot](repeating: .init(), count: 1)
    var counters = [EnergyCounterSlot](repeating: .init(), count: 1)
    try accounts.withUnsafeMutableBufferPointer { accountStorage in
      try cpus.withUnsafeMutableBufferPointer { cpuStorage in
        try counters.withUnsafeMutableBufferPointer { counterStorage in
          var ledger = EnergyLedger(
            id: 91, accounts: accountStorage, cpus: cpuStorage, counters: counterStorage)!
          let process = try XCTUnwrap(ledger.openProcess(at: 0))
          let counter = try XCTUnwrap(
            ledger.bindCounter(at: 0, for: process, source: .gpu, baseline: 0))
          var failures = 0
          var total: UInt64 = 0
          let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
            let now = UInt64(iteration + 1)
            total &+= 1
            let switched = ledger.switchCPU(
              0, at: now, to: process, frequencyHz: iteration & 1 == 0 ? 100 : 200
            ) { _, hz in hz == 100 ? 4 : 8 }
            if !switched || !ledger.report(
              counter, sequence: UInt64(iteration + 1), cumulative: total)
            { failures &+= 1 }
          }
          XCTAssertEqual(failures, 0)
          Self.checkScale(measured, batch: 1_000, iterations: 8_000, "energy switch+report")
        }
      }
    }
  }

  /// Per-process sampling follows only the CPUs attributed to that process,
  /// and close proves quiescence through inverse counts. Neither operation may
  /// scan every CPU or driver counter present in a large machine.
  func testEnergyQueryAndCloseCostDoNotGrowWithMachineCapacity() {
    func measureSample(_ capacity: Int) -> UInt64 {
      var accounts = [EnergyAccountSlot](repeating: .init(), count: 1)
      var cpus = [EnergyCPUSlot](repeating: .init(), count: capacity)
      var counters = [EnergyCounterSlot](repeating: .init(), count: capacity)
      return accounts.withUnsafeMutableBufferPointer { accountStorage in
        cpus.withUnsafeMutableBufferPointer { cpuStorage in
          counters.withUnsafeMutableBufferPointer { counterStorage in
            var ledger = EnergyLedger(
              id: 92, accounts: accountStorage, cpus: cpuStorage, counters: counterStorage)!
            let process = ledger.openProcess(at: 0)!
            XCTAssertTrue(
              ledger.switchCPU(0, at: 0, to: process, frequencyHz: 100) { _, _ in 4 })
            let measured = Self.batches(iterations: 4_000, batch: 1_000) { iteration in
              if ledger.sample(process, at: UInt64(iteration + 1)) == nil { XCTFail() }
            }
            return measured.min()!
          }
        }
      }
    }
    func measureClose(_ capacity: Int) -> UInt64 {
      var accounts = [EnergyAccountSlot](repeating: .init(), count: 1)
      var cpus = [EnergyCPUSlot](repeating: .init(), count: capacity)
      var counters = [EnergyCounterSlot](repeating: .init(), count: capacity)
      return accounts.withUnsafeMutableBufferPointer { accountStorage in
        cpus.withUnsafeMutableBufferPointer { cpuStorage in
          counters.withUnsafeMutableBufferPointer { counterStorage in
            var ledger = EnergyLedger(
              id: 93, accounts: accountStorage, cpus: cpuStorage, counters: counterStorage)!
            var failures = 0
            let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
              guard let process = ledger.openProcess(at: 0),
                let counter = ledger.bindCounter(at: 0, for: process, source: .gpu, baseline: 0),
                ledger.finish(counter, sequence: 1, cumulative: 1),
                ledger.close(process) != nil
              else {
                failures &+= 1
                return
              }
            }
            XCTAssertEqual(failures, 0)
            return measured.min()!
          }
        }
      }
    }
    let sampleSmall = measureSample(64)
    let sampleLarge = measureSample(1_024)
    let closeSmall = measureClose(64)
    let closeLarge = measureClose(1_024)
    print("energy sample quiet batches (ns per 1000): capacity64=\(sampleSmall), capacity1024=\(sampleLarge)")
    print("energy close quiet batches (ns per 1000): capacity64=\(closeSmall), capacity1024=\(closeLarge)")
    XCTAssertLessThanOrEqual(
      sampleLarge, sampleSmall * 3,
      "energy sample cost grew from \(sampleSmall) to \(sampleLarge) ns per batch when machine capacity grew")
    XCTAssertLessThanOrEqual(
      closeLarge, closeSmall * 3,
      "energy close cost grew from \(closeSmall) to \(closeLarge) ns per batch when machine capacity grew")
  }

  /// Thermal dispatch admission is one fixed-window reservation. It must not
  /// scan prior slices even after many window rollovers and band transitions.
  func testThermalReservationCostDoesNotGrowAtScale() throws {
    let limits = try XCTUnwrap(
      ClusterThermalLimits(
        nominalHz: 3_000, fairHz: 2_500, seriousHz: 1_800, criticalHz: 1_000,
        windowNs: 1_000, utilityBackgroundNs: 200, userInitiatedNs: 450))
    var governor = ClusterGovernor(limits: limits, now: 0)
    XCTAssertTrue(
      governor.refresh(
        zones: [ThermalZone(millidegrees: 70, fair: 50, serious: 65, critical: 80)],
        skin: nil, handheld: false, fresh: true
      ) { $0 == 1_800 })
    var granted: UInt64 = 0
    let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
      let work: ThermalWork = iteration & 1 == 0 ? .background : .initiated
      granted &+= governor.reserve(work, now: UInt64(iteration), wanted: 3)
    }
    XCTAssertGreaterThan(granted, 0)
    Self.checkScale(measured, batch: 1_000, iterations: 8_000, "thermal reserve")
  }

  /// Firmware thermal polling is timer-path work. Registration, one due
  /// sample and removal use the due heap and exact hash chains; unrelated
  /// future entries and empty fixed capacity must stay out of the pass.
  func testThermalPollCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withThermalZones(1) { zones in
        withThermalPoll(capacity) { poll in
          let zone = zones.register(
            owner: 1, origin: .firmwareTable, role: .platform,
            fair: 50_000, serious: 65_000, critical: 80_000, staleAfter: 10_000)
          XCTAssertNotEqual(zone, 0)
          let occupants = capacity * 3 / 4
          for index in 0..<occupants {
            XCTAssertTrue(
              poll.register(
                zone: UInt64(index + 1) << 32, owner: 2, period: UInt64.max,
                firstDue: UInt64.max))
          }
          var failures = 0
          let measured = Self.batches(iterations: 4_000, batch: 1_000) { iteration in
            let now = UInt64(iteration + 1)
            guard poll.register(zone: zone, owner: 1, period: 1_000, firstDue: now) else {
              failures &+= 1
              return
            }
            let batch = poll.sampleDue(zones: &zones, now: now, limit: 1) { _, _ in 42_000 }
            if batch.expirations != 1 || batch.recorded != 1 || !poll.remove(zone: zone) {
              failures &+= 1
            }
          }
          XCTAssertEqual(failures, 0)
          XCTAssertEqual(poll.count, occupants)
          return measured.min()!
        }
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("thermal-poll quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "thermal-poll cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// Boot's atomic firmware-zone registration converts trips, milliseconds
  /// and freshness once, then installs both fixed entries. Unrelated zones
  /// and poll entries at the same load factor must stay out of the operation.
  func testFirmwarePollRegistrationCostDoesNotGrowWithTableCapacity() {
    let trips = [
      ThermalTrip(kind: .passive, millidegrees: 70_000)!,
      ThermalTrip(kind: .hot, millidegrees: 90_000)!,
      ThermalTrip(kind: .critical, millidegrees: 105_000)!,
    ]
    let margins = ThermalTripMargins(seriousBelowCritical: 10_000, fairBelowSerious: 15_000)!
    func measure(_ capacity: Int) -> UInt64 {
      withThermalZones(capacity) { zones in
        withThermalPoll(capacity) { poll in
          let occupants = capacity * 3 / 4
          for _ in 0..<occupants {
            let standing = zones.register(
              owner: 2, origin: .firmwareTable, role: .platform,
              fair: 50_000, serious: 65_000, critical: 80_000, staleAfter: .max)
            XCTAssertNotEqual(standing, 0)
            XCTAssertTrue(
              poll.register(
                zone: standing, owner: 2, period: UInt64.max, firstDue: UInt64.max))
          }
          var failures = 0
          let measured = Self.batches(iterations: 4_000, batch: 1_000) { iteration in
            let now = UInt64(iteration + 1) * 1_000_000
            let zone = trips.withUnsafeBufferPointer { table in
              poll.registerFirmwareZone(
                zones: &zones, owner: 1, role: .platform, trips: table, margins: margins,
                pollingMilliseconds: 1, missedPolls: 2, firstDue: now)
            }
            guard zone != 0 else {
              failures &+= 1
              return
            }
            let batch = poll.sampleDue(zones: &zones, now: now, limit: 1) { _, _ in 42_000 }
            if batch.expirations != 1 || batch.recorded != 1 || !poll.remove(zone: zone)
              || !zones.remove(owner: 1, id: zone)
            {
              failures &+= 1
            }
          }
          XCTAssertEqual(failures, 0)
          XCTAssertEqual(zones.count, occupants)
          XCTAssertEqual(poll.count, occupants)
          return measured.min()!
        }
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print(
      "firmware-poll registration quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "firmware-poll registration cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// PowerInfo publication and the trapless client readback are fixed 72-byte
  /// records; neither may inspect prior refreshes.
  func testPowerPagePublicationCostDoesNotGrowAtScale() throws {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    guard var writer = PowerPageWriter(initializing: page) else {
      XCTFail()
      return
    }
    var failures = 0
    let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
      let time = UInt64(iteration + 1)
      guard let sample = PowerSample(
        percent: 72, state: 2, external: 1, thermal: .fair, lowPower: false,
        timeToEmpty: 0, timeToFull: 0, drawMilliwatts: 100, cpuThrottle: 0,
        gpuThrottle: 0, updated: time)
      else {
        failures &+= 1
        return
      }
      if !writer.publish(sample, notify: {})
        || readPowerPage(UnsafeRawBufferPointer(page)) != sample
      { failures &+= 1 }
    }
    XCTAssertEqual(failures, 0)
    Self.checkScale(measured, batch: 1_000, iterations: 8_000, "power-page publish+read")
  }

  /// Connected-standby admission (including its direct maintenance-wake
  /// proof), fixed dependency-order transitions and gate retirement are
  /// bounded by the device count, not by the number of completed cycles.
  func testSuspendCycleCostDoesNotGrowAtScale() {
    let gateStorage = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
    gateStorage.initialize(to: WakeGate())
    defer {
      gateStorage.deinitialize(count: 1)
      gateStorage.deallocate()
    }
    let dependencies = [PowerEdge(dependent: 0, provider: 1)]
    var scratch = [Int](repeating: 0, count: suspendScratchCount(nodes: 2, edges: 1)!)
    var order = [Int](repeating: 0, count: 2)
    dependencies.withUnsafeBufferPointer { dependencyBuffer in
      scratch.withUnsafeMutableBufferPointer { scratchBuffer in
        order.withUnsafeMutableBufferPointer { orderBuffer in
          withWakeLocks(0) { locks in
            withWakeAlarms(1) { alarms in
              let maintenance = alarms.schedulePeriodic(
                process: 1, port: 2, key: 3, deadline: 1, tolerance: 0, period: 1)
              XCTAssertNotEqual(maintenance, 0)
              guard var sleep = SystemSleep(
                nodes: 2, dependencies: dependencyBuffer, scratch: scratchBuffer,
                order: orderBuffer, gate: UnsafePointer(gateStorage),
                connectedStandbySupported: true)
              else {
                XCTFail()
                return
              }
              var failures = 0
              let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
                guard
                  case .admitted(let token) = sleep.admit(
                    .connectedStandby, locks: &locks, alarms: alarms,
                    timerWake: .atBoot(.max), timerSleepAdmission: .admissible, maintenanceWake: maintenance, now: 0,
                    expired: { _ in XCTFail() })
                else {
                  failures &+= 1
                  return
                }
                if sleep.suspendWithPlatform(
                  token,
                  arm: { _, _ in true }, sleep: { _ in true },
                  resume: { _ in true }, disarmAndDrain: { _ in true },
                  parkSecondaryCPUs: { _, _ in true },
                  prepareMemorySelfRefresh: { true },
                  parkBootCPU: { _, _, _ in },
                  finishMemorySelfRefresh: {},
                  resumeSecondaryCPUs: {})
                  != .finished(.platformReturned)
                { failures &+= 1 }
              }
              XCTAssertEqual(failures, 0)
              Self.checkScale(
                measured, batch: 1_000, iterations: 4_000, "connected-standby transaction")
            }
          }
        }
      }
    }
  }

  /// Suspend arming and audit enumerate live wake sources. They must not scan
  /// the much larger fixed registration capacity for a single active source.
  /// The measured operation programs and then disarms that source through the
  /// registry's explicit sleep-armed state, using scratch pinned outside the
  /// measurement just as the kernel does.
  func testWakeSourceSleepProgramCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withWakeSources(capacity) { registry in
        let id = registry.register(owner: 1, device: 2, kind: .interrupt, pattern: nil)
        XCTAssertNotEqual(id, 0)
        var seen = 0
        registry.forEachSource { _ in seen &+= 1 }
        XCTAssertEqual(seen, 1)
        var scratchStorage = [UInt64](repeating: 0, count: registry.count)
        return scratchStorage.withUnsafeMutableBufferPointer { scratch in
          var failures = 0
          let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
            if !registry.armForSleep(
              token: 1, scratch: scratch, arm: { _, _ in true }, disarm: { _, _ in })
              || !registry.disarmForSleep(token: 1, disarm: { _, _ in true })
            { failures &+= 1 }
          }
          XCTAssertEqual(failures, 0)
          return measured.min()!
        }
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("wake-source sleep-program quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "wake-source sleep-program cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// Resume owes platform disarm only for sources that armed. Disabled or
  /// deselected registrations may remain live in the table in any number;
  /// their presence must not make every resume or serialized recovery retry
  /// scan them. The measured operation is a refusing disarm, which leaves the
  /// one armed source linked for the next recovery pass exactly as the kernel
  /// recovery path does.
  func testWakeSourceResumeDisarmCostDoesNotGrowWithUnarmedRegistrations() {
    func measure(_ unarmed: Int) -> UInt64 {
      withWakeSources(unarmed + 1) { registry in
        let armed = registry.register(owner: 1, device: 2, kind: .interrupt, pattern: nil)
        XCTAssertNotEqual(armed, 0)
        for index in 0..<unarmed {
          let owner = UInt64(index + 2)
          let id = registry.register(
            owner: owner, device: UInt64(index + 3), kind: .interrupt, pattern: nil)
          XCTAssertNotEqual(id, 0)
          XCTAssertTrue(registry.setEnabled(owner: owner, id: id, enabled: false))
        }
        var scratchStorage = [UInt64](repeating: 0, count: registry.count)
        return scratchStorage.withUnsafeMutableBufferPointer { scratch in
          XCTAssertTrue(
            registry.armForSleep(
              token: 1, scratch: scratch, arm: { _, _ in true }, disarm: { _, _ in }))
          var failures = 0
          let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
            if registry.disarmForSleep(token: 1, disarm: { _, _ in false }) {
              failures &+= 1
            }
          }
          XCTAssertEqual(failures, 0)
          var disarmed = 0
          XCTAssertTrue(
            registry.disarmForSleep(token: 1) { _, _ in
              disarmed &+= 1
              return true
            })
          XCTAssertEqual(disarmed, 1)
          return measured.min()!
        }
      }
    }
    let small = measure(16)
    let large = measure(4_096)
    print(
      "wake-source resume-disarm quiet batches (ns per 1000): 16 unarmed=\(small), 4096 unarmed=\(large)"
    )
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "wake-source resume-disarm cost grew from \(small) to \(large) ns per batch as unarmed registrations grew")
  }

  /// A refusal by the first platform arm rolls back only the armed prefix. It
  /// must stop immediately rather than walking unrelated later registrations:
  /// failure cost is proportional to work already performed, not table occupancy.
  func testWakeSourceEarlyArmingFailureCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withWakeSources(capacity) { registry in
        let occupants = capacity * 3 / 4
        for index in 0..<occupants {
          XCTAssertNotEqual(
            registry.register(
              owner: UInt64(index + 1), device: UInt64(index + 2), kind: .interrupt,
              pattern: nil),
            0)
        }
        var scratchStorage = [UInt64](repeating: 0, count: registry.count)
        return scratchStorage.withUnsafeMutableBufferPointer { scratch in
          var failures = 0
          let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
            var arms = 0
            var rollbackDisarms = 0
            if registry.armForSleep(
              token: 1, scratch: scratch,
              arm: { _, _ in
                arms &+= 1
                return false
              },
              disarm: { _, _ in rollbackDisarms &+= 1 })
              || arms != 1 || rollbackDisarms != 0
            { failures &+= 1 }
          }
          XCTAssertEqual(failures, 0)
          return measured.min()!
        }
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("wake-source early-arm-failure quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "wake-source early-arming-failure cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// Process teardown follows the victim owner's hash chain rather than all
  /// live wake registrations. Re-registering the victim inside the measured
  /// operation keeps the test in steady state; unrelated occupants at the same
  /// load factor prove empty capacity and unrelated owners do not dominate it.
  func testWakeSourceOwnerTeardownCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withWakeSources(capacity) { registry in
        let occupants = capacity * 3 / 4
        for index in 0..<occupants {
          XCTAssertNotEqual(
            registry.register(
              owner: UInt64(index + 2), device: 2, kind: .interrupt, pattern: nil),
            0)
        }
        var failures = 0
        let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
          let victim = registry.register(owner: 1, device: 2, kind: .interrupt, pattern: nil)
          if victim == 0 {
            failures &+= 1
            return
          }
          registry.dropProcess(1)
          if registry.source(id: victim) != nil { failures &+= 1 }
        }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(registry.count, occupants)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("wake-source owner-teardown quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "wake-source owner teardown cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// Wake-source registration, direct activation and owner release are
  /// generationed fixed-slot operations. A scan of live or historical sources
  /// would diverge over these iterations.
  func testWakeSourceOperationCostDoesNotGrowAtScale() throws {
    try withWakeSources(64) { registry in
      let pattern = try XCTUnwrap(WakePattern(offset: 0, data: [0xa5], mask: [0xff]))
      var failures = 0
      let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
        let id = registry.register(
          owner: 1, device: 2, kind: iteration & 1 == 0 ? .interrupt : .networkPattern,
          pattern: iteration & 1 == 0 ? nil : pattern)
        if id == 0 {
          failures &+= 1
          return
        }
        let event = iteration & 1 == 0
          ? registry.activate(id: id)
          : registry.activate(id: id, packet: [0xa5])
        if event == nil || !registry.unregister(owner: 1, id: id) { failures &+= 1 }
      }
      XCTAssertEqual(failures, 0)
      Self.checkScale(measured, batch: 1_000, iterations: 8_000, "wake-source register+activate+release")
    }
  }

  /// Auditing active alarms walks heap occupants rather than every fixed slot.
  func testWakeAlarmAuditCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withWakeAlarms(capacity) { alarms in
        let id = alarms.schedule(process: 1, port: 2, key: 3, deadline: .max, tolerance: 0)
        XCTAssertNotEqual(id, 0)
        var seen = 0
        let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
          alarms.forEachActive { _ in seen &+= 1 }
        }
        XCTAssertEqual(seen, 4_000)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("wake-alarm audit quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "wake-alarm audit cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// Power.scheduleWake insertion and cancellation are bounded heap
  /// operations over fixed slots, independent of the number of alarms that
  /// already fired. The alternating deadlines exercise both heap directions.
  func testWakeAlarmOperationCostDoesNotGrowAtScale() {
    withWakeAlarms(64) { alarms in
      var failures = 0
      let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
        let id = alarms.schedule(
          process: 1, port: 2, key: UInt64(iteration),
          deadline: 1_000_000 + UInt64((iteration * 37) % 61),
          tolerance: UInt64(iteration % 17))
        if id == 0 || !alarms.cancel(id) { failures &+= 1 }
      }
      XCTAssertEqual(failures, 0)
      Self.checkScale(measured, batch: 1_000, iterations: 8_000, "wake-alarm schedule+cancel")
    }
  }

  /// Periodic connected-standby rearming unlinks and reinserts one live slot
  /// in both heaps. It must stay bounded by the fixed live-heap height at both
  /// small and large capacity and must never scan the periods that elapsed.
  func testWakeAlarmPeriodicRearmCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withWakeAlarms(capacity) { alarms in
        let occupants = capacity * 3 / 4
        for index in 0..<occupants {
          XCTAssertNotEqual(
            alarms.schedule(
              process: UInt64(index + 2), port: 2, key: UInt64(index), deadline: .max, tolerance: 0),
            0)
        }
        let id = alarms.schedulePeriodic(
          process: 1, port: 2, key: 3, deadline: 1, tolerance: 3, period: 17)
        XCTAssertNotEqual(id, 0)
        var now: UInt64 = 1
        var failures = 0
        let measured = Self.batches(iterations: 8_000, batch: 1_000) { _ in
          guard let due = alarms.takeDue(now: now), due.id == id,
            let next = alarms.nextDeadline
          else {
            failures &+= 1
            return
          }
          now = next
        }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(alarms.count, occupants + 1)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("wake-alarm periodic-rearm quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "wake-alarm periodic rearm cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// Sensor-owner teardown follows the victim owner's hash chain rather than
  /// all live zones. The victim is re-registered inside the measured loop so
  /// teardown cost is steady-state, while unrelated occupants preserve bucket
  /// collisions at the same load factor.
  func testThermalZoneOwnerTeardownCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withThermalZones(capacity) { zones in
        let occupants = capacity * 3 / 4
        for index in 0..<occupants {
          XCTAssertNotEqual(
            zones.register(
              owner: UInt64(index + 2), origin: .sensorDriver, role: .platform,
              fair: 50, serious: 65, critical: 80, staleAfter: .max),
            0)
        }
        var failures = 0
        let measured = Self.batches(iterations: 4_000, batch: 1_000) { _ in
          let victim = zones.register(
            owner: 1, origin: .sensorDriver, role: .platform,
            fair: 50, serious: 65, critical: 80, staleAfter: .max)
          if victim == 0 {
            failures &+= 1
            return
          }
          zones.dropOwner(1)
          if zones.zone(id: victim) != nil { failures &+= 1 }
        }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(zones.count, occupants)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("thermal-zone owner-teardown quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "thermal-zone owner teardown cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// Thermal-zone registration, sensor sample update and removal are direct
  /// fixed-slot operations. Recycling many generations must not scan zone
  /// history or empty capacity.
  func testThermalZoneOperationCostDoesNotGrowAtScale() {
    withThermalZones(64) { zones in
      var failures = 0
      let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
        let id = zones.register(
          owner: 1, origin: iteration & 1 == 0 ? .firmwareTable : .sensorDriver,
          role: .platform, fair: 50, serious: 65, critical: 80, staleAfter: 100)
        if id == 0 || !zones.record(owner: 1, id: id, millidegrees: 60, now: UInt64(iteration + 1))
          || !zones.remove(owner: 1, id: id)
        { failures &+= 1 }
      }
      XCTAssertEqual(failures, 0)
      Self.checkScale(measured, batch: 1_000, iterations: 8_000, "thermal-zone register+record+remove")
    }
  }

  /// Evaluating one live zone follows the active-zone list. Empty fixed
  /// capacity for absent sensors must stay out of the thermal policy path.
  func testThermalZoneEvaluationCostDoesNotGrowWithTableCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      withThermalZones(capacity) { zones in
        let id = zones.register(
          owner: 1, origin: .sensorDriver, role: .platform,
          fair: 50, serious: 65, critical: 80, staleAfter: .max)
        XCTAssertNotEqual(id, 0)
        XCTAssertTrue(zones.record(owner: 1, id: id, millidegrees: 60, now: 0))
        var failures = 0
        let measured = Self.batches(iterations: 4_000, batch: 1_000) { iteration in
          let evaluation = zones.evaluate(now: UInt64(iteration + 1), handheld: false)
          if !evaluation.complete || evaluation.band != .fair { failures &+= 1 }
        }
        XCTAssertEqual(failures, 0)
        return measured.min()!
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("thermal-zone evaluation quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "thermal-zone evaluation cost grew from \(small) to \(large) ns per batch when capacity grew")
  }

  /// Battery usage reporting enumerates the same small set of open process
  /// accounts through the intrusive account list. Empty account slots and the
  /// machine's CPU/counter capacities must stay out of that reporting path.
  func testEnergyBatteryScanCostDoesNotGrowWithMachineCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      var accounts = [EnergyAccountSlot](repeating: .init(), count: capacity)
      var cpus = [EnergyCPUSlot](repeating: .init(), count: capacity)
      var counters = [EnergyCounterSlot](repeating: .init(), count: capacity)
      return accounts.withUnsafeMutableBufferPointer { accountStorage in
        cpus.withUnsafeMutableBufferPointer { cpuStorage in
          counters.withUnsafeMutableBufferPointer { counterStorage in
            var ledger = EnergyLedger(
              id: 94, accounts: accountStorage, cpus: cpuStorage, counters: counterStorage)!
            var processes: [EnergyAccount] = []
            for slot in 0..<8 {
              guard let process = ledger.openProcess(at: slot) else {
                XCTFail()
                return 0
              }
              processes.append(process)
            }
            XCTAssertTrue(
              ledger.switchCPU(0, at: 0, to: processes[0], frequencyHz: 100) { _, _ in 4 })
            var failures = 0
            var rows = 0
            let measured = Self.batches(iterations: 4_000, batch: 1_000) { iteration in
              rows = 0
              let scan = ledger.sampleActiveAccounts(at: UInt64(iteration + 1)) { _ in
                rows &+= 1
              }
              if scan.activeAccounts != 8 || scan.sampledAccounts != 8
                || scan.unavailableAccounts != 0 || rows != 8
              { failures &+= 1 }
            }
            XCTAssertEqual(failures, 0)
            return measured.min()!
          }
        }
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("energy battery-scan quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "energy battery-scan cost grew from \(small) to \(large) ns per batch when machine capacity grew")
  }

  /// Boot-time table normalization is an in-place heap sort: its per-point
  /// cost may grow only logarithmically with the number of points being
  /// normalized, never quadratically like insertion or selection sorting.
  func testCPUEnergyModelBootSortCostDoesNotBecomeQuadratic() {
    func measure(_ count: Int) -> UInt64 {
      var template: [CPUEnergyPoint] = []
      template.reserveCapacity(count)
      for index in 0..<count {
        guard let point = CPUEnergyPoint(
          frequencyHz: UInt64(count - index) * 100,
          powerMicrowatts: UInt32((index & 63) + 2))
        else {
          XCTFail()
          return 0
        }
        template.append(point)
      }
      var points = template
      var checksum: UInt64 = 0
      let measured = Self.batches(iterations: 200, batch: 50) { _ in
        for index in 0..<count { points[index] = template[index] }
        points.withUnsafeMutableBufferPointer { sortCPUEnergyPoints($0) }
        checksum &+= UInt64(points[0].powerMicrowatts)
      }
      XCTAssertGreaterThan(checksum, 0)
      return measured.min()! / 50 / UInt64(count)
    }
    let small = measure(256)
    let large = measure(4_096)
    print("cpu-energy boot sort quiet batches (ns per point): points256=\(small), points4096=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 8,
      "cpu-energy boot-sort per-point cost grew from \(small) to \(large) ns, beyond a linearithmic bound")
  }

  /// Certified energy-model lookup is direct to the CPU's range and binary
  /// search only inside that CPU's static operating-point table. Adding more
  /// CPUs sharing the same table must not slow the dispatch-frequency path.
  func testCPUEnergyModelLookupCostDoesNotGrowWithCPUCapacity() {
    func measure(_ capacity: Int) -> UInt64 {
      var points: [CPUEnergyPoint] = []
      for index in 0..<16 {
        guard let point = CPUEnergyPoint(
          frequencyHz: UInt64(index + 1) * 100, powerMicrowatts: UInt32(index + 2))
        else {
          XCTFail()
          return 0
        }
        points.append(point)
      }
      let ranges = [CPUEnergyRange](repeating: CPUEnergyRange(start: 0, count: 16)!, count: capacity)
      return points.withUnsafeBufferPointer { pointBuffer in
        ranges.withUnsafeBufferPointer { rangeBuffer in
          guard let models = CPUEnergyModelSet(points: pointBuffer, ranges: rangeBuffer)
          else {
            XCTFail()
            return 0
          }
          var failures = 0
          var total: UInt64 = 0
          let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
            let cpu = (iteration * 31) % capacity
            let frequency = UInt64((iteration & 15) + 1) * 100
            guard let power = models.powerMicrowatts(cpu: cpu, frequencyHz: frequency)
            else {
              failures &+= 1
              return
            }
            total &+= UInt64(power)
          }
          XCTAssertEqual(failures, 0)
          XCTAssertGreaterThan(total, 0)
          return measured.min()!
        }
      }
    }
    let small = measure(64)
    let large = measure(1_024)
    print("cpu-energy lookup quiet batches (ns per 1000): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "cpu-energy lookup cost grew from \(small) to \(large) ns per batch when CPU capacity grew")
  }

  /// A power state change settles one residency counter and writes one event;
  /// it must not depend on how many cycles the machine has already made.
  func testPowerStateChangeCostDoesNotGrowWithCompletedCycles() {
    var machine = SystemPowerStateMachine(
      bootNow: 0, standby: StandbyPolicy(maintenanceBudget: 10, spuriousLimit: 4))
    var now: UInt64 = 0
    var sink: UInt64 = 0
    let iterations = 400_000
    let batch = 50_000
    let times = Self.batches(iterations: iterations, batch: batch) { iteration in
      now += 3
      let mode: SleepMode = iteration % 2 == 0 ? .suspendToIdle : .connectedStandby
      guard let entered = machine.beginSleep(mode, at: now) else { return XCTFail("entry") }
      sink &+= entered.traceValue
      now += 5
      guard let finished = machine.finishSleep(.wake(.interrupt), at: now) else {
        return XCTFail("finish")
      }
      sink &+= finished.event.traceValue
    }
    XCTAssertNotEqual(sink, 0)
    XCTAssertEqual(machine.residency(at: now)?.sleepEntries, UInt64(iterations))
    Self.checkScale(times, batch: batch, iterations: iterations, "power state change")
  }

  /// Deriving thresholds is two passes over one zone's trip table; the cost
  /// per registration must not depend on how many zones were derived before.
  func testFirmwareTripThresholdCostDoesNotGrowWithZonesDerived() {
    let margins = ThermalTripMargins(seriousBelowCritical: 10_000, fairBelowSerious: 10_000)!
    let kinds: [ThermalTripKind] = [.active, .passive, .hot, .critical]
    let table = (0..<16).map {
      ThermalTrip(kind: kinds[$0 % 4], millidegrees: 40_000 + $0 * 4_000)!
    }
    var sink = 0
    let iterations = 400_000
    let batch = 50_000
    let times = table.withUnsafeBufferPointer { trips in
      Self.batches(iterations: iterations, batch: batch) { _ in
        guard let result = thermalThresholds(fromFirmwareTrips: trips, margins: margins) else {
          return XCTFail("thresholds")
        }
        sink &+= result.fair
      }
    }
    XCTAssertNotEqual(sink, 0)
    Self.checkScale(times, batch: batch, iterations: iterations, "firmware trip thresholds")
  }

  /// One `WakeLock.acquire` call is authority, a port lookup, a reason copy
  /// and fixed-slot work plus the deadline heap; closing it is one release.
  /// The measured lock is the earliest deadline, the heap's worst case, so
  /// 1,024 times more held locks may cost the ten extra heap levels and no
  /// more; nothing depends on how many locks were ever acquired.
  func testWakeLockCallCostDoesNotGrowWithHeldLocksOrHistory() {
    func measure(_ held: Int) -> UInt64 {
      withWakeLocks(held + 1) { locks in
        var host = FakePowerHost()
        host.wakeLockEntitled = [7]
        host.ports[7] = [5: .port(500)]
        host.capacity = [500: 1]
        host.memory[0x4000] = Array("benchmark".utf8)
        let policy = WakeLockPolicy(
          cpu: WakeLockKindPolicy(scope: .system, defaultTimeout: 1 << 40, maximumTimeout: 0)!,
          display: WakeLockKindPolicy(scope: .device(1), defaultTimeout: 0, maximumTimeout: 0)!,
          audio: WakeLockKindPolicy(scope: .device(2), defaultTimeout: 0, maximumTimeout: 0)!,
          network: WakeLockKindPolicy(scope: .device(3), defaultTimeout: 0, maximumTimeout: 0)!)!
        let calls = PowerCallBackend(policy: policy)
        for other in 0..<held {
          XCTAssertNotEqual(
            locks.acquire(UInt64(other + 100), .system, true, kind: .cpu, deadline: .max), 0)
        }
        var failures = 0
        let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
          host.now = UInt64(iteration)
          let outcome = calls.acquireWakeLock(
            process: 7, kind: 0, reasonAddress: 0x4000, reasonLength: 9, timeout: 0, port: 5,
            key: 1, locks: &locks, host: &host)
          guard outcome == .ok, let handle = host.completions.last?.result,
            let lock = host.handles.removeValue(forKey: handle), locks.release(lock)
          else {
            failures &+= 1
            return
          }
          host.completions.removeAll(keepingCapacity: true)
          host.audited.removeAll(keepingCapacity: true)
        }
        XCTAssertEqual(failures, 0)
        Self.checkScale(
          measured, batch: 1_000, iterations: 8_000, "WakeLock.acquire call, \(held) held")
        return measured.min()!
      }
    }
    let few = measure(16)
    let many = measure(16_384)
    print("WakeLock.acquire call quiet batches (ns per 1000): held16=\(few), held16384=\(many)")
    XCTAssertLessThanOrEqual(
      many, few * 8, "WakeLock.acquire cost grew from \(few) to \(many) ns with held locks")
  }

  /// `Power.scheduleWake` and delivery are heap operations on the registry:
  /// logarithmic in live alarms (the measured alarm is the earliest, the
  /// heaps' worst case), independent of delivered history.
  func testScheduleWakeCallAndDeliveryCostDoesNotGrowAtScale() {
    func measure(_ live: Int) -> UInt64 {
      withWakeAlarms(live + 1) { alarms in
        var host = FakePowerHost()
        host.wakeEntitled = [7]
        host.ports[7] = [5: .port(500)]
        host.capacity = [500: live + 1]
        let policy = WakeLockPolicy(
          cpu: WakeLockKindPolicy(scope: .system, defaultTimeout: 1, maximumTimeout: 0)!,
          display: WakeLockKindPolicy(scope: .device(1), defaultTimeout: 0, maximumTimeout: 0)!,
          audio: WakeLockKindPolicy(scope: .device(2), defaultTimeout: 0, maximumTimeout: 0)!,
          network: WakeLockKindPolicy(scope: .device(3), defaultTimeout: 0, maximumTimeout: 0)!)!
        let calls = PowerCallBackend(policy: policy)
        var failures = 0
        for index in 0..<live {
          if calls.scheduleWake(
            process: 7, deadline: (1 << 50) + UInt64(index), tolerance: 0, port: 5, key: 0,
            alarms: &alarms, host: &host) != .ok
          {
            failures &+= 1
          }
        }
        let measured = Self.batches(iterations: 8_000, batch: 1_000) { iteration in
          host.now = UInt64(iteration) + 1
          if calls.scheduleWake(
            process: 7, deadline: host.now, tolerance: 0, port: 5, key: 1, alarms: &alarms,
            host: &host) != .ok
            || calls.deliverWakes(limit: 4, alarms: &alarms, host: &host) != 1
          {
            failures &+= 1
          }
          host.woken.removeAll(keepingCapacity: true)
        }
        XCTAssertEqual(failures, 0)
        Self.checkScale(
          measured, batch: 1_000, iterations: 8_000, "Power.scheduleWake call, \(live) live")
        return measured.min()!
      }
    }
    let few = measure(16)
    let many = measure(16_384)
    print("Power.scheduleWake quiet batches (ns per 1000): live16=\(few), live16384=\(many)")
    XCTAssertLessThanOrEqual(
      many, few * 8, "Power.scheduleWake cost grew from \(few) to \(many) ns with live alarms")
  }

  /// A share is a bounded number of word operations whether or not the
  /// product needs the wide path: operand size must not change its order.
  func testScaledShareCostDoesNotGrowWithOperandSize() {
    func measure(_ whole: UInt64) -> UInt64 {
      var sink: UInt64 = 0
      let measured = Self.batches(iterations: 80_000, batch: 10_000) { iteration in
        sink &+= scaledShare(whole - UInt64(iteration), of: whole, scale: 1_000_000_000)
      }
      XCTAssertNotEqual(sink, 0)
      return measured.min()!
    }
    let narrow = measure(1 << 30)
    let wide = measure(.max)
    print("scaledShare batches (ns per 10000): narrow=\(narrow), wide=\(wide)")
    XCTAssertLessThan(Double(wide) / 10_000, 5_000, "a wide share exceeds the constant-time bound")
  }
}
