import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A deterministic entropy source for measuring the bounded fill without
/// paying for the host entropy system call in every iteration.
private struct BenchmarkEntropyWords: HostedEntropyWords {
  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  mutating func draw() -> HostedEntropyWord {
    state = state &* 6364136223846793005 &+ 1442695040888963407
    return .word(state ^ (state >> 29))
  }
}

/// A clocked device with a deadline far in the future, used to measure
/// what merely having device deadlines costs a delivery point.
private final class BenchmarkClockedDevice: HostedClockedDeviceRegisters, @unchecked Sendable {
  var deadline: UInt64? = UInt64.max - 1
  var hostedClockDeadline: UInt64? { deadline }
  func advanceHostedClock(now: UInt64) { deadline = nil }
  func load(offset: UInt64, width: Int) -> UInt64 { 0 }
  func store(offset: UInt64, width: Int, value: UInt64) {}
}

/// Benchmarks: each operation is timed at a small and a large size. The
/// printed figures are the record; the assertion only catches an operation
/// whose cost has started to grow with the size it must not depend on.
final class HostedMachineBenchmarks: XCTestCase {
  private func nanosPerOperation(_ iterations: Int, _ body: () -> Void) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
      let start = hostMonotonicNanos()
      for _ in 0..<iterations { body() }
      best = min(best, Double(hostMonotonicNanos() - start) / Double(iterations))
    }
    return best
  }

  /// Sizes differ by well over an order of magnitude; an operation that
  /// scanned would be many times slower at the large one.
  private func assertFlat(_ name: String, small: Double, large: Double) {
    print("benchmark \(name): small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 2_000, "\(name) grows with size")
  }

  func testInterruptDeliveryDoesNotGrowWithLineCount() throws {
    func measure(lines: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: lines))
      let last = lines - 1
      machine.setInterruptHandler { interrupt in
        _ = machine.completeLine(last, sequence: interrupt.sequence)
      }
      machine.enableLine(last, target: 0)
      return machine.run(cpu: 0) {
        machine.restoreInterrupts(0)
        return nanosPerOperation(20_000) {
          machine.raiseLine(last)
          machine.pollInterrupts()
        }
      }!
    }
    assertFlat("raise+deliver+complete", small: try measure(lines: 8), large: try measure(lines: HostedMachine.maximumLineCount))
  }

  /// Section 8.3: a delivery on the CPU's exception stack, with the thread
  /// work a handler asked for, at one CPU and at many.
  func testExceptionStackDeliveryDoesNotGrowWithCPUCount() throws {
    try XCTSkipUnless(HostedMachine.exceptionStacksSupported)
    func measure(cpus: Int, stacks: Bool) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      if stacks { XCTAssertTrue(machine.installExceptionStacks()) }
      machine.setInterruptHandler { _ in machine.requestThreadWork() }
      machine.setThreadWorkHandler { _ in _ = machine.takeThreadWork() }
      let last = cpus - 1
      return machine.run(cpu: last) {
        machine.restoreInterrupts(0)
        return nanosPerOperation(20_000) {
          machine.sendReschedule(to: last)
          machine.pollInterrupts()
        }
      }!
    }
    let plain = try measure(cpus: 1, stacks: false)
    print("benchmark deliver on the interrupted stack: \(Int(plain)) ns/op")
    assertFlat(
      "deliver on the exception stack + thread work",
      small: try measure(cpus: 1, stacks: true),
      large: try measure(cpus: HostedMachine.maximumCPUCount, stacks: true))
  }

  func testIdlePollAndMaskDoNotGrowWithMachineSize() throws {
    func measure(cpus: Int, lines: Int) throws -> (Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: lines))
      return machine.run(cpu: cpus - 1) {
        machine.restoreInterrupts(0)
        let poll = nanosPerOperation(200_000) { machine.pollInterrupts() }
        let mask = nanosPerOperation(200_000) { machine.restoreInterrupts(machine.maskInterrupts()) }
        return (poll, mask)
      }!
    }
    let small = try measure(cpus: 1, lines: 0)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, lines: HostedMachine.maximumLineCount)
    assertFlat("poll with nothing pending", small: small.0, large: large.0)
    assertFlat("mask+restore", small: small.1, large: large.1)
  }

  /// Device deadlines share one machine heap: polling with none due must
  /// look at its head, never at every clocked device the machine has met.
  func testClockedDevicePollDoesNotGrowWithDeviceCount() throws {
    func measure(devices: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      for _ in 0..<devices {
        let device = BenchmarkClockedDevice()
        XCTAssertNotNil(machine.mapDeviceMemory(device, byteCount: 4096))
      }
      return machine.run(cpu: 0) {
        nanosPerOperation(200_000) { machine.pollInterrupts() }
      }!
    }
    assertFlat(
      "poll with clocked devices, none due",
      small: try measure(devices: 1), large: try measure(devices: HostedMachine.maximumDeviceMappings))
  }

  func testRescheduleDoesNotGrowWithCPUCount() throws {
    func measure(cpus: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      machine.setInterruptHandler { _ in }
      return machine.run(cpu: 0) {
        machine.restoreInterrupts(0)
        return nanosPerOperation(50_000) {
          machine.sendReschedule(to: 0)
          machine.pollInterrupts()
        }
      }!
    }
    assertFlat("reschedule to self", small: try measure(cpus: 1), large: try measure(cpus: HostedMachine.maximumCPUCount))
  }

  func testRemoteCallRoundTrip() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let done = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      while !done.isSet { machine.waitForInterrupt() }
    })
    let cost = machine.run(cpu: 0) {
      nanosPerOperation(5_000) { machine.remoteCall(on: [1], wait: true) { _ in } }
    }!
    print("benchmark remote call round trip: \(Int(cost)) ns/op")
    done.set()
    machine.sendReschedule(to: 1)
    thread.join()
  }

  func testParkingLotWakeDoesNotGrowWithWaitedWords() throws {
    // Many words with a waiter each; waking one word must not look at the rest.
    func measure(words: Int) -> Double {
      let backend = HostedSleepBackend()
      let storage = UnsafeMutablePointer<KernelAtomicUInt64>.allocate(capacity: words + 1)
      for index in 0...words { (storage + index).initialize(to: KernelAtomicUInt64(0)) }
      defer { storage.deallocate() }
      let threads = (0..<words).compactMap { index in
        let address = UInt(bitPattern: storage + index)
        return HostThreadHandle(stack: nil) { _ = backend.wait64(wordAddress: address, expected: 0) }
      }
      for index in 0..<words {
        while backend.lot.waiterCount(wordAddress: UInt(bitPattern: storage + index)) == 0 { usleep(50) }
      }
      let idle = UInt(bitPattern: storage + words)
      let cost = nanosPerOperation(100_000) { _ = backend.wake(wordAddress: idle, count: 1) }
      for index in 0..<words { _ = backend.wake(wordAddress: UInt(bitPattern: storage + index), count: 1) }
      threads.forEach { $0.join() }
      return cost
    }
    assertFlat("wake with other words waited on", small: measure(words: 2), large: measure(words: 200))
  }

  func testUncontendedMutexAndContextSwitch() throws {
    let box = MutexBox(HostedSleepBackend())
    let mutex = nanosPerOperation(200_000) {
      _ = box.mutex.lock()
      box.mutex.unlock()
    }
    print("benchmark uncontended KernelMutex lock+unlock: \(Int(mutex)) ns/op")

    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let stop = Flag()
    let home = Recorder<HostedMachineContext>()
    let cost: Double = machine.run(cpu: 0) {
      let boot = machine.currentContext!
      home.append(boot)
      let worker = HostedMachineContext(stack: HostedKernelStack()!) {
        while !stop.isSet { _ = machine.switchContext(to: home.values[0]) }
        return home.values[0]
      }!
      let cost = nanosPerOperation(2_000) { _ = machine.switchContext(to: worker) }
      stop.set()
      _ = machine.switchContext(to: worker)
      worker.join()
      return cost
    }!
    print("benchmark context switch round trip: \(Int(cost)) ns/op")
  }

  func testUserCopyDoesNotGrowWithMappedPages() throws {
    func measure(pages: Int) throws -> (Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      let space = HostedAddressSpace(machine: machine)
      let page = space.pageBytes
      let memory = UnsafeMutableRawPointer.allocate(byteCount: page, alignment: page)
      memory.initializeMemory(as: UInt8.self, repeating: 0, count: page)
      defer { memory.deallocate() }
      // Every user page aliases one host page: the table size is what varies.
      for index in 0..<pages {
        XCTAssertTrue(space.map(UInt(0x100000 + index * page), host: memory, pageCount: 1, access: [.read, .write]))
      }
      let copy = HostedUserCopy(machine: machine)
      return machine.run(cpu: 0) {
        machine.activate(space)
        var address = 0
        let cached = nanosPerOperation(200_000) { _ = copy.loadUserWord(from: 0x100000) }
        // Stride over more pages than the cache holds, so each load walks.
        let walking = nanosPerOperation(100_000) {
          address = (address + 257) % pages
          _ = copy.loadUserWord(from: UInt64(0x100000 + address * page))
        }
        return (cached, walking)
      }!
    }
    let small = try measure(pages: 1_024)
    let large = try measure(pages: 262_144)
    assertFlat("user word load, cached", small: small.0, large: large.0)
    assertFlat("user word load, table walk", small: small.1, large: large.1)
  }

  /// Section 10.3: a bulk copy is one pass over the pages it touches. Its
  /// cost per copy may not follow how much the space maps, and a page of
  /// it costs far less than the same page taken a word at a time.
  func testBulkUserCopyDoesNotGrowWithMappedPages() throws {
    func measure(pages: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      let space = HostedAddressSpace(machine: machine)
      let page = space.pageBytes
      let memory = UnsafeMutableRawPointer.allocate(byteCount: page, alignment: page)
      memory.initializeMemory(as: UInt8.self, repeating: 0, count: page)
      defer { memory.deallocate() }
      for index in 0..<pages {
        XCTAssertTrue(space.map(UInt(0x100000 + index * page), host: memory, pageCount: 1, access: [.read, .write]))
      }
      let copy = HostedUserCopy(machine: machine)
      var buffer = [UInt8](repeating: 0, count: page)
      return machine.run(cpu: 0) {
        machine.activate(space)
        var at = 0
        // Each copy starts mid-page on a page the cache has dropped.
        let load = nanosPerOperation(20_000) {
          at = (at + 257) % (pages - 1)
          let address = UInt64(0x100000 + at * page + 24)
          buffer.withUnsafeMutableBytes { _ = copy.loadUserBytes(from: address, into: $0) }
        }
        let store = nanosPerOperation(20_000) {
          at = (at + 257) % (pages - 1)
          let address = UInt64(0x100000 + at * page + 24)
          buffer.withUnsafeBytes { _ = copy.storeUserBytes($0, to: address) }
        }
        let words = nanosPerOperation(2_000) {
          at = (at + 257) % (pages - 1)
          let address = UInt64(0x100000 + at * page + 24)
          for offset in stride(from: 0, to: page, by: 8) {
            _ = copy.loadUserWord(from: address + UInt64(offset))
          }
        }
        return (load, store, words)
      }!
    }
    let small = try measure(pages: 1_024)
    let large = try measure(pages: 262_144)
    assertFlat("bulk user load, one page", small: small.0, large: large.0)
    assertFlat("bulk user store, one page", small: small.1, large: large.1)
    print("benchmark one page a word at a time: \(Int(large.2)) ns/op")
    XCTAssertLessThan(large.0, large.2, "a bulk load is slower than its words")
  }

  func testWakeSourceBookkeepingDoesNotGrowWithMachineSize() throws {
    func measure(cpus: Int, lines: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: lines))
      let last = lines - 1
      machine.setInterruptHandler { interrupt in
        if case .line(let line) = interrupt.source { _ = machine.completeLine(line, sequence: interrupt.sequence) }
      }
      machine.enableLine(last, target: cpus - 1)
      return machine.run(cpu: cpus - 1) {
        let mark = nanosPerOperation(100_000) {
          machine.setWakeCapable(last, false)
          machine.setWakeCapable(last, true)
        }
        let alarm = nanosPerOperation(100_000) {
          machine.armWakeAlarm(.max - 1, target: cpus - 1)
          machine.cancelWakeAlarm()
        }
        // One whole idle: a wake line fires, the idle ends, the line is
        // delivered and completed.
        let idle = nanosPerOperation(20_000) {
          machine.raiseLine(last)
          machine.waitForWake()
          machine.restoreInterrupts(0)
          _ = machine.maskInterrupts()
        }
        return (mark, alarm, idle)
      }!
    }
    let small = try measure(cpus: 1, lines: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, lines: HostedMachine.maximumLineCount)
    assertFlat("mark+unmark wake line", small: small.0, large: large.0)
    assertFlat("arm+cancel wake alarm", small: small.1, large: large.1)
    assertFlat("wake line ends idle", small: small.2, large: large.2)
  }

  /// Parking is one interrupt and one acknowledgement per running CPU: the
  /// cost of a park and resume cycle per parked CPU must not climb as more
  /// are parked, and CPUs that are not online must cost next to nothing.
  func testSuspendParkAndResumePerCPU() throws {
    func measure(cpus: Int, online: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let done = Flag()
      let threads = try (1...online).map { index in
        try XCTUnwrap(machine.start(cpu: index) {
          machine.restoreInterrupts(0)
          while !done.isSet { machine.waitForInterrupt() }
        })
      }
      let cost = machine.run(cpu: 0) {
        nanosPerOperation(200) {
          XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 10_000_000_000))
          XCTAssertTrue(machine.enterMemorySelfRefresh())
          XCTAssertTrue(machine.exitMemorySelfRefresh())
          XCTAssertTrue(machine.resumeSecondaryCPUs())
        }
      }!
      done.set()
      for index in 1...online { machine.sendReschedule(to: index) }
      threads.forEach { $0.join() }
      return cost / Double(online)
    }
    let one = try measure(cpus: 2, online: 1)
    let several = try measure(cpus: 8, online: 7)
    let sparse = try measure(cpus: HostedMachine.maximumCPUCount, online: 1)
    print("benchmark suspend park+resume per CPU: 1 CPU \(Int(one)) ns, 7 CPUs \(Int(several)) ns")
    print("benchmark suspend park+resume, 1 online of \(HostedMachine.maximumCPUCount): \(Int(sparse)) ns")
    XCTAssertLessThan(several, one * 8 + 50_000, "parking costs more per CPU as more are parked")
    XCTAssertLessThan(sparse, one * 8 + 50_000, "offline CPUs cost as much as running ones")
  }

  /// The jump into the next kernel (section 29.3 step 3) is inside the
  /// three-second budget of step 4. It looks at the CPUs that are online
  /// and at nothing else: not at the lines, the vectors or the reserved
  /// region, and a CPU that never came online costs one flag read.
  func testKernelEntryDoesNotGrowWithLinesReservedMemoryOrOfflineCPUs() throws {
    func measure(cpus: Int, lines: Int, reserved: Int) throws -> Double {
      var best = Double.infinity
      let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: reserved))
      for _ in 0..<40 {
        let machine = try XCTUnwrap(
          HostedMachine(cpuCount: cpus, lineCount: lines, resetDomain: domain))
        var watchdog = HostedWatchdog(machine: machine)
        machine.run(cpu: 0) {
          XCTAssertTrue(watchdog.start(timeoutNanoseconds: 60_000_000_000))
          XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 1_000_000_000))
          let start = hostMonotonicNanos()
          let refusal = machine.enterKernel(blockAddress: 0x1000, quiesceStarted: start)
          best = min(best, Double(hostMonotonicNanos() - start))
          XCTAssertNil(refusal)
        }
        XCTAssertNotNil(domain.takeKernelEntry())
      }
      return best
    }
    let small = try measure(cpus: 2, lines: 8, reserved: 0)
    let large = try measure(
      cpus: 2, lines: HostedMachine.maximumLineCount,
      reserved: HostedResetDomain.maximumReservedBytes)
    assertFlat("enter next kernel", small: small, large: large)
    // One flag read for each CPU that is not online, as parking them has.
    let sparse = try measure(cpus: HostedMachine.maximumCPUCount, lines: 8, reserved: 0)
    print("benchmark enter next kernel, 1 online of \(HostedMachine.maximumCPUCount): \(Int(sparse)) ns")
    XCTAssertLessThan(
      sparse, small * 8 + 1_000 * Double(HostedMachine.maximumCPUCount),
      "an offline CPU costs as much as a held one")
  }

  /// The section 25.8 entry mitigation is paid on every system call: its
  /// cost must not depend on how long the model's clearing sequence or
  /// history is, nor the barrier on the size of the machine.
  func testSpeculationMitigationsDoNotGrowWithHistoryOrMachineSize() throws {
    func measure(cpus: Int, depth: UInt16, clear: Bool) throws -> (Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      machine.installProcessorModel(
        HostedProcessorModel(
          identifier: 0, isolatesPrivilege: !clear, hasHistoryClear: clear, hasPredictionBarrier: true,
          historyDepth: depth))
      machine.setExceptionHandler { _, _, _ in }
      return machine.run(cpu: cpus - 1) {
        machine.admitSpeculation()
        var frame = HostedTrapFrame(origin: .user)
        let entry = nanosPerOperation(200_000) {
          machine.runUserBranches(target: 1)
          machine.takeException(&frame, cause: .systemCall)
        }
        var job: UInt64 = 1
        let barrier = nanosPerOperation(200_000) {
          machine.crossProcessBoundary(fromJob: job, toJob: job + 1)
          job += 1
        }
        return (entry, barrier)
      }!
    }
    let plain = try measure(cpus: 1, depth: 1, clear: false)
    let small = try measure(cpus: 1, depth: 1, clear: true)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, depth: .max, clear: true)
    print("benchmark user entry without clearing: \(Int(plain.0)) ns/op")
    assertFlat("user entry with history clear", small: small.0, large: large.0)
    assertFlat("process boundary barrier", small: small.1, large: large.1)
  }

  func testShadowCallAndReturnDoNotGrowWithDepth() throws {
    func kernel(depth: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      let stack = try XCTUnwrap(HostedShadowStack(bytes: (depth + 8) * 8))
      return machine.run(cpu: 0) {
        XCTAssertTrue(machine.selectShadowStack(stack))
        for index in 0..<depth { _ = machine.shadowCall(UInt64(index)) }
        return nanosPerOperation(200_000) {
          _ = machine.shadowCall(0x51)
          _ = machine.shadowReturn(to: 0x51)
        }
      }!
    }
    func user(pages: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      let bytes = pages * hostPageBytes()
      let memory = try XCTUnwrap(hostAllocatePages(bytes: bytes))
      defer { hostReleasePages(memory, bytes: bytes) }
      let space = HostedAddressSpace(machine: machine)
      let low = UInt(0x4000_0000)
      XCTAssertTrue(space.map(low, host: memory, pageCount: pages, access: [.read, .shadowStack]))
      return machine.run(cpu: 0) {
        machine.activate(space)
        var state = HostedUserShadowStack(pointer: UInt64(low) + UInt64(bytes))
        // All but a few entries of the mapping are in use while measuring.
        for index in 0..<(bytes / 8 - 4) { _ = machine.userShadowCall(&state, returnAddress: UInt64(index)) }
        return nanosPerOperation(200_000) {
          _ = machine.userShadowCall(&state, returnAddress: 0x51)
          _ = machine.userShadowReturn(&state, to: 0x51)
        }
      }!
    }
    assertFlat("kernel shadow call+return", small: try kernel(depth: 1), large: try kernel(depth: 100_000))
    assertFlat("user shadow call+return", small: try user(pages: 1), large: try user(pages: 256))
  }

  func testGatedAliasWriteDoesNotGrowWithProtectedMemoryOrMachineSize() throws {
    func measure(cpus: Int, pages: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let memory = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: pages))
      let offset = (pages - 1) * memory.pageBytes + 64
      return machine.run(cpu: cpus - 1) {
        machine.restoreInterrupts(0)
        var value: UInt64 = 0
        return nanosPerOperation(20_000) {
          let token = machine.maskInterrupts()
          _ = memory.openAlias(containing: offset)
          value &+= 1
          _ = memory.storeWord(value, at: offset)
          _ = memory.closeAlias()
          machine.restoreInterrupts(token)
        }
      }!
    }
    assertFlat(
      "mask+open alias+store+close+restore", small: try measure(cpus: 1, pages: 1),
      large: try measure(cpus: HostedMachine.maximumCPUCount, pages: 16_384))
  }

  func testDeviceMemoryAccessDoesNotGrowWithMappingsOrMachineSize() throws {
    final class Register: HostedDeviceRegisters, @unchecked Sendable {
      let value = KernelAtomicUInt64(0)
      func load(offset: UInt64, width: Int) -> UInt64 { value.loadAcquire() }
      func store(offset: UInt64, width: Int, value: UInt64) { self.value.storeRelease(value) }
    }
    func measure(cpus: Int, mappings: Int) throws -> (Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let device = Register()
      var last: HostedDeviceMapping?
      for _ in 0..<mappings { last = machine.mapDeviceMemory(device, byteCount: 4096) }
      let mapping = try XCTUnwrap(last)
      return machine.run(cpu: cpus - 1) {
        let access = nanosPerOperation(200_000) {
          _ = machine.mmioStore(7, to: mapping.base + 8, width: 4)
          _ = machine.mmioLoad(mapping.base + 8, width: 4)
        }
        let churn = nanosPerOperation(20_000) {
          if let extra = machine.mapDeviceMemory(device, byteCount: 4096) {
            _ = machine.unmapDeviceMemory(extra)
          }
        }
        return (access, churn)
      }!
    }
    let small = try measure(cpus: 1, mappings: 1)
    let large = try measure(
      cpus: HostedMachine.maximumCPUCount, mappings: HostedMachine.maximumDeviceMappings - 1)
    assertFlat("device store+load", small: small.0, large: large.0)
    assertFlat("device map+unmap", small: small.1, large: large.1)
  }

  func testUserDeviceAccessDoesNotGrowWithMappingsSpacesOrMachineSize() throws {
    final class Register: HostedDeviceRegisters, @unchecked Sendable {
      let value = KernelAtomicUInt64(0)
      func load(offset: UInt64, width: Int) -> UInt64 { value.loadAcquire() }
      func store(offset: UInt64, width: Int, value: UInt64) { self.value.storeRelease(value) }
    }
    func measure(cpus: Int, spaces: Int, mappings: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let device = Register()
      let page = UInt(hostPageBytes())
      let memory = GuestPages(1)
      // Every space maps `mappings` device ranges with memory between them.
      var made: [HostedAddressSpace] = []
      for _ in 0..<spaces {
        let space = HostedAddressSpace(machine: machine)
        for index in 0..<mappings {
          let at = UInt(index) * 4 * page
          XCTAssertTrue(
            space.mapDevice(
              at, registers: device, pageCount: 2, access: [.read, .write],
              attribute: index % 2 == 0 ? .device : .writeCombining))
          XCTAssertTrue(space.map(at + 2 * page, host: memory.page(0), pageCount: 1, access: .read))
        }
        made.append(space)
      }
      let space = try XCTUnwrap(made.last)
      let plain = UInt64(UInt(mappings - 2) * 4 * page)
      let combining = UInt64(UInt(mappings - 1) * 4 * page)
      let spare = UInt(mappings) * 4 * page
      return try XCTUnwrap(machine.run(cpu: cpus - 1) {
        machine.activate(space)
        let access = nanosPerOperation(200_000) {
          _ = machine.userDeviceStore(7, to: plain + 8, width: 4)
          _ = machine.userDeviceLoad(from: plain + 8, width: 4)
        }
        let combined = nanosPerOperation(200_000) {
          _ = machine.userDeviceStore(7, to: combining + 8, width: 4)
        }
        machine.mmioOrder()
        let churn = nanosPerOperation(20_000) {
          if space.mapDevice(spare, registers: device, pageCount: 1, access: .write) {
            _ = space.unmap(spare, pageCount: 1)
          }
        }
        return (access, combined, churn)
      })
    }
    let small = try measure(cpus: 1, spaces: 1, mappings: 2)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, spaces: 16, mappings: 4_096)
    assertFlat("user device store+load", small: small.0, large: large.0)
    assertFlat("user write-combined store", small: small.1, large: large.1)
    assertFlat("user device map+unmap", small: small.2, large: large.2)
  }

  func testAssignedDeviceDMADoesNotGrowWithGuestMemoryDevicesOrGuestMappings() throws {
    func measure(pages: Int, devices: Int, mappings: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
      let hardware = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
      let space = hardware.makeSpace()
      let unit = try XCTUnwrap(HostedIOMMU())
      let pageBytes = unit.pageBytes
      let page = UInt64(pageBytes)
      let ram: UInt64 = 0x100_0000
      // Guest tables for `mappings` consecutive pages, then one data page.
      let bits = 36
      let levels = try XCTUnwrap(unit.guestStageLevels(addressBits: bits))
      let perTable = pageBytes / 8
      let leaves = (mappings + perTable - 1) / perTable
      let tablePages = levels + leaves
      let memory = GuestPages(tablePages + 1)
      XCTAssertTrue(space.map(ram, host: memory.page(0), pageCount: tablePages + 1, access: [.read, .write]))
      // The rest of the machine's memory, every page onto the data page.
      for index in 0..<pages {
        XCTAssertTrue(
          space.map(
            ram + UInt64(tablePages + 1 + index) * page, host: memory.page(tablePages), pageCount: 1,
            access: [.read, .write]))
      }
      // Levels above the last: table `level` points at table `level + 1`,
      // and the last of them at each leaf table.
      func put(_ table: Int, _ index: Int, _ entry: UInt64) {
        memory.page(table).storeBytes(of: entry.littleEndian, toByteOffset: index * 8, as: UInt64.self)
      }
      for level in 0..<(levels - 2) {
        put(level, 0, HostedGuestDMAEntry.table(at: ram + UInt64(level + 1) * page))
      }
      for leaf in 0..<leaves {
        put(levels - 2, leaf, HostedGuestDMAEntry.table(at: ram + UInt64(levels - 1 + leaf) * page))
      }
      for mapping in 0..<mappings {
        put(
          levels - 1 + mapping / perTable, mapping % perTable,
          HostedGuestDMAEntry.page(at: ram + UInt64(tablePages) * page, access: [.deviceRead, .deviceWrite]))
      }
      for device in 0..<devices {
        XCTAssertTrue(unit.assign(device: UInt64(device) << 8, to: space))
        XCTAssertTrue(unit.bindGuestStage(device: UInt64(device) << 8, root: ram, addressBits: bits))
      }
      let device = UInt64(devices - 1) << 8
      let top = UInt64(mappings - 1) * page
      var word: UInt64 = 7
      let hit = nanosPerOperation(200_000) {
        _ = withUnsafeBytes(of: &word) { unit.deviceWrite(device: device, address: top, from: $0) }
      }
      XCTAssertEqual(memory.word(tablePages), 7)
      let walk = nanosPerOperation(100_000) {
        _ = unit.invalidateGuestStage(device: device, address: top, pageCount: 1)
        _ = withUnsafeBytes(of: &word) { unit.deviceWrite(device: device, address: top, from: $0) }
      }
      let stageTwo = nanosPerOperation(100_000) {
        _ = unit.invalidateStageTwo(space, guestAddress: ram + UInt64(tablePages) * page, pageCount: 1)
        _ = withUnsafeBytes(of: &word) { unit.deviceWrite(device: device, address: top, from: $0) }
      }
      return (hit, walk, stageTwo)
    }
    let small = try measure(pages: 1, devices: 1, mappings: 1)
    let large = try measure(pages: 200_000, devices: 2_048, mappings: 100_000)
    assertFlat("assigned DMA write, cached", small: small.0, large: large.0)
    assertFlat("assigned DMA write, both stages walked", small: small.1, large: large.1)
    assertFlat("assigned DMA stage-two invalidate+write", small: small.2, large: large.2)
  }

  func testDeviceDMADoesNotGrowWithMappingsDomainsOrDevices() throws {
    func measure(domains: Int, devices: Int, pages: Int) throws -> (Double, Double, Double) {
      let unit = try XCTUnwrap(HostedIOMMU(domainCapacity: domains))
      let pageBytes = unit.pageBytes
      let memory = UnsafeMutableRawPointer.allocate(byteCount: 2 * pageBytes, alignment: pageBytes)
      defer { memory.deallocate() }
      var all: [HostedDMADomain] = []
      for _ in 0..<domains { all.append(try XCTUnwrap(unit.createDomain())) }
      let domain = all[domains - 1]
      // One device per domain; the measured one is in the last.
      for device in 0..<devices {
        XCTAssertTrue(unit.attach(device: UInt64(device) << 8, to: all[device % domains]))
      }
      let device = UInt64(devices - 1) << 8
      // Every I/O page onto the same host page: the tables are what grows.
      for page in 0..<pages {
        XCTAssertTrue(
          unit.map(
            domain, address: UInt64(page * pageBytes), host: memory, pageCount: 1,
            access: [.deviceRead, .deviceWrite]))
      }
      let top = UInt64((pages - 1) * pageBytes)
      var word: UInt64 = 7
      // A hit in the cache, then a walk each time (the page before evicts).
      let hit = nanosPerOperation(200_000) {
        _ = withUnsafeBytes(of: &word) { unit.deviceWrite(device: device, address: top, from: $0) }
      }
      let walk = nanosPerOperation(100_000) {
        _ = unit.invalidate(domain, address: top, pageCount: 1)
        _ = withUnsafeBytes(of: &word) { unit.deviceWrite(device: device, address: top, from: $0) }
      }
      let extra = UInt64(pages * pageBytes)
      let churn = nanosPerOperation(50_000) {
        _ = unit.map(domain, address: extra, host: memory + pageBytes, pageCount: 1, access: .deviceWrite)
        _ = unit.unmap(domain, address: extra, pageCount: 1)
        _ = unit.invalidate(domain, address: extra, pageCount: 1)
      }
      return (hit, walk, churn)
    }
    let small = try measure(domains: 1, devices: 1, pages: 1)
    let large = try measure(domains: 4_096, devices: 4_096, pages: 200_000)
    assertFlat("DMA write, cached", small: small.0, large: large.0)
    assertFlat("DMA write, walked", small: small.1, large: large.1)
    assertFlat("DMA map+unmap+invalidate", small: small.2, large: large.2)
  }

  func testKernelTranslationDoesNotGrowWithTablesIdentifiersOrMachineSize() throws {
    func measure(cpus: Int, pages: Int, identifierBits: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let unit = try XCTUnwrap(
        HostedTranslationUnit(machine: machine, identifierBits: identifierBits, broadcast: false))
      let pageBytes = unit.pageBytes
      let memory = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
      defer { memory.deallocate() }
      let table = unit.makeTable()
      let other = unit.makeTable()
      let base: UInt64 = 0x1_0000_0000
      // Every user page onto the same host page: the tables are what grows.
      for page in 0..<pages {
        XCTAssertTrue(
          table.map(base + UInt64(page * pageBytes), host: memory, pageCount: 1, access: [.read, .write]))
      }
      XCTAssertTrue(other.map(base, host: memory, pageCount: 1, access: .read))
      let top = base + UInt64((pages - 1) * pageBytes)
      let identifier = UInt16(unit.identifierCount - 1)
      return machine.run(cpu: cpus - 1) {
        var word: UInt64 = 0
        XCTAssertTrue(unit.install(table, identifier: identifier))
        let hit = nanosPerOperation(200_000) {
          _ = withUnsafeMutableBytes(of: &word) { unit.copyIn(from: top, to: $0) }
        }
        let walk = nanosPerOperation(100_000) {
          _ = unit.invalidateLocal(identifier: identifier, address: top, pageCount: 1)
          _ = withUnsafeMutableBytes(of: &word) { unit.copyIn(from: top, to: $0) }
        }
        let switching = nanosPerOperation(100_000) {
          _ = unit.install(other, identifier: 0)
          _ = unit.install(table, identifier: identifier)
        }
        return (hit, walk, switching)
      }!
    }
    let small = try measure(cpus: 1, pages: 1, identifierBits: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, pages: 200_000, identifierBits: 16)
    assertFlat("user load, cached", small: small.0, large: large.0)
    assertFlat("user load, walked", small: small.1, large: large.1)
    assertFlat("address-space switch", small: small.2, large: large.2)
  }

  func testPageMarksDoNotGrowWithTablesOrMachineSize() throws {
    func measure(cpus: Int, pages: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, broadcast: false))
      let pageBytes = unit.pageBytes
      let memory = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
      defer { memory.deallocate() }
      let table = unit.makeTable()
      let base: UInt64 = 0x1_0000_0000
      // Every user page onto the same host page, all of them marked: the
      // tables and the marks in them are what grows.
      for page in 0..<pages {
        XCTAssertTrue(
          table.map(base + UInt64(page * pageBytes), host: memory, pageCount: 1, access: [.read, .write]))
      }
      XCTAssertTrue(table.setMarks([.accessed, .dirty], address: base, pageCount: pages))
      let top = base + UInt64((pages - 1) * pageBytes)
      return machine.run(cpu: cpus - 1) {
        var word: UInt64 = 0
        var bitmap: UInt64 = 0
        XCTAssertTrue(unit.install(table, identifier: 1))
        // A store that has to mark the page: clear, invalidate, store.
        let marking = nanosPerOperation(100_000) {
          _ = withUnsafeMutablePointer(to: &bitmap) {
            table.collectMarks(
              [.accessed, .dirty], address: top, pageCount: 1, clear: true,
              into: UnsafeMutableBufferPointer(start: $0, count: 1))
          }
          _ = unit.invalidateLocal(identifier: 1, address: top, pageCount: 1)
          _ = withUnsafeBytes(of: &word) { unit.copyOut($0, to: top) }
        }
        let reading = nanosPerOperation(200_000) { _ = table.marks(at: top) }
        // One page of a scan: sixty-four pages read and cleared, then
        // marked again by the kernel.
        let scanning = nanosPerOperation(20_000) {
          _ = withUnsafeMutablePointer(to: &bitmap) {
            table.collectMarks(
              .accessed, address: base, pageCount: min(pages, 64), clear: true,
              into: UnsafeMutableBufferPointer(start: $0, count: 1))
          }
          _ = table.setMarks(.accessed, address: base, pageCount: min(pages, 64))
        } / Double(min(pages, 64))
        return (marking, reading, scanning)
      }!
    }
    let small = try measure(cpus: 1, pages: 64)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, pages: 200_000)
    assertFlat("store that marks a page", small: small.0, large: large.0)
    assertFlat("read a page's marks", small: small.1, large: large.1)
    assertFlat("scan and clear marks, per page", small: small.2, large: large.2)
  }

  func testLargePagesDoNotGrowWithTablesOrMachineSize() throws {
    let order = 4
    func measure(cpus: Int, pages: Int, largePages: Int) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let unit = try XCTUnwrap(
        HostedTranslationUnit(machine: machine, broadcast: false, largePageOrders: [order, 8]))
      let pageBytes = unit.pageBytes
      let blockBytes = pageBytes << order
      let memory = UnsafeMutableRawPointer.allocate(byteCount: blockBytes, alignment: blockBytes)
      defer { memory.deallocate() }
      let table = unit.makeTable()
      // Single pages and large pages onto the same host block: the
      // tables are what grows.
      let pageBase: UInt64 = 0x1_0000_0000
      for page in 0..<pages {
        XCTAssertTrue(
          table.map(pageBase + UInt64(page * pageBytes), host: memory, pageCount: 1, access: .read))
      }
      let base: UInt64 = 0x10_0000_0000
      for block in 0..<largePages {
        XCTAssertTrue(
          table.mapLarge(
            base + UInt64(block * blockBytes), host: memory, order: order, access: [.read, .write]))
      }
      let top = base + UInt64((largePages - 1) * blockBytes)
      let free = base + UInt64(largePages * blockBytes)
      return machine.run(cpu: cpus - 1) {
        var word: UInt64 = 0
        XCTAssertTrue(unit.install(table, identifier: 1))
        let hit = nanosPerOperation(200_000) {
          _ = withUnsafeMutableBytes(of: &word) { unit.copyIn(from: top + 8, to: $0) }
        }
        let walk = nanosPerOperation(100_000) {
          _ = unit.invalidateLocal(identifier: 1, address: top, pageCount: 1)
          _ = withUnsafeMutableBytes(of: &word) { unit.copyIn(from: top + 8, to: $0) }
        }
        let mapping = nanosPerOperation(100_000) {
          _ = table.mapLarge(free, host: memory, order: order, access: .read)
          _ = table.unmapLarge(free, order: order)
        }
        // The cost of a split and a merge is the block's own page count.
        let splitting = nanosPerOperation(20_000) {
          _ = table.split(top, order: order)
          _ = table.merge(top, order: order)
        }
        return (hit, walk, mapping, splitting)
      }!
    }
    let small = try measure(cpus: 1, pages: 1, largePages: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, pages: 200_000, largePages: 20_000)
    assertFlat("large-page load, cached", small: small.0, large: large.0)
    assertFlat("large-page load, walked", small: small.1, large: large.1)
    assertFlat("large-page map+unmap", small: small.2, large: large.2)
    assertFlat("large-page split+merge", small: small.3, large: large.3)
  }

  func testCountedExecutionDoesNotGrowWithMachineSize() throws {
    func measure(cpus: Int) throws -> (Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      machine.setInterruptHandler { _ in while machine.takePerformanceOverflow() != nil {} }
      return machine.run(cpu: cpus - 1) {
        let work = HostedExecution(instructions: 100, cycles: 300, branches: 10)
        // All but one counter counting.
        for _ in 1..<HostedMachine.performanceCountersPerCPU {
          _ = machine.programPerformanceCounter(.instructions)
        }
        let counting = nanosPerOperation(200_000) { machine.execute(work, origin: .user) }
        // The last one sampling every execution: the profiling interrupt
        // is taken each time.
        let sampling = nanosPerOperation(100_000) {
          if let counter = machine.programPerformanceCounter(.cycles, overflowEvery: 300) {
            machine.execute(work, origin: .user)
            _ = machine.releasePerformanceCounter(counter)
          }
        }
        return (counting, sampling)
      }!
    }
    let small = try measure(cpus: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount)
    assertFlat("counted execution", small: small.0, large: large.0)
    assertFlat("program+sample+release", small: small.1, large: large.1)
  }

  /// A unit driven as registers: neither the machine's size nor how many
  /// records the profiling extension holds may show in an execution, a
  /// claim or a sample.
  func testCounterRegistersAndPreciseSamplesDoNotGrowWithMachineOrBufferSize() throws {
    func measure(cpus: Int, records: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let profiling = try XCTUnwrap(HostedProfilingDescription(source: 1, bufferRecords: records))
      let description = try XCTUnwrap(HostedPerformanceUnitDescription(
        counters: HostedPerformanceUnitDescription.standard.counters, profiling: profiling))
      XCTAssertTrue(machine.installPerformanceUnit(description, cpus: 0..<cpus))
      machine.setInterruptHandler { _ in
        var unit = HostedPerformanceUnit(machine: machine)
        var recorded = unit.sampled()
        while recorded != 0 {
          let slot = UInt8(recorded.trailingZeroBitCount)
          recorded &= recorded - 1
          while unit.takeSample(slot) != nil {}
        }
        _ = unit.overflowed()
      }
      return machine.run(cpu: cpus - 1) {
        var unit = HostedPerformanceUnit(machine: machine)
        let work = HostedExecution(instructions: 100, cycles: 300, branches: 10, pc: 0x1000)
        for _ in 2..<HostedMachine.performanceCountersPerCPU {
          if let slot = unit.claim(.cycles, user: true, kernel: true, busy: 0) {
            unit.start(slot, value: 0, interrupt: true)
          }
        }
        let counting = nanosPerOperation(200_000) { machine.execute(work, origin: .user) }
        let claiming = nanosPerOperation(100_000) {
          if let slot = unit.claim(.branches, user: true, kernel: true, busy: 0) {
            unit.start(slot, value: 0, interrupt: true)
            unit.stop(slot)
            unit.release(slot)
          }
        }
        // One sample an execution, taken in the profiling interrupt.
        var sampling = Double.infinity
        if let slot = unit.claim(.instructions, user: true, kernel: true, busy: 0),
          unit.detachSampling(slot, period: 100, remaining: 100)
        {
          unit.start(slot, value: 0, interrupt: true)
          sampling = nanosPerOperation(100_000) { machine.execute(work, origin: .user) }
          XCTAssertEqual(unit.droppedSampleCount, 0)
        }
        return (counting, claiming, sampling)
      }!
    }
    let small = try measure(cpus: 1, records: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, records: HostedMachine.maximumProfilingRecords)
    assertFlat("register-counted execution", small: small.0, large: large.0)
    assertFlat("claim+start+stop+release", small: small.1, large: large.1)
    assertFlat("execute+precise sample+take", small: small.2, large: large.2)
  }

  /// A firmware idle call finds the state its parameter names in the
  /// calling CPU's own table, and the tables' statement of a state's entry
  /// is read from that CPU: the size of the machine and the number of
  /// power states its firmware knows may not show in either.
  func testFirmwareIdleCallDoesNotGrowWithMachineSizeOrPowerStates() throws {
    func measure(cpus: Int, states count: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: 1))
      // Every CPU has its own states, so the firmware knows cpus * count.
      for cpu in 0..<cpus {
        var states = [HostedIdleState.architectural]
        for depth in 1..<count {
          states.append(try XCTUnwrap(HostedIdleState(
            entryLatency: 0, wakeLatency: UInt64(cpu) * 1_000,
            minResidency: UInt64(depth) * 1_000, localTimerStops: false, losesContext: false)))
        }
        XCTAssertTrue(machine.installIdleStates(states, cpus: cpu..<cpu + 1))
      }
      let last = cpus - 1
      let deepest = try XCTUnwrap(machine.idleEntry(cpu: last, index: count - 1))
      machine.enableLine(0, target: last)
      return machine.run(cpu: last) {
        let stated = nanosPerOperation(100_000) { _ = machine.idleEntry(cpu: last, index: count - 1) }
        let admitted = nanosPerOperation(100_000) { _ = machine.admitsIdleEntry(deepest) }
        // With a wake already pending the call is answered at once.
        machine.raiseLine(0)
        let call = nanosPerOperation(100_000) { _ = machine.enterIdle(by: deepest) }
        return (stated, admitted, call)
      }!
    }
    let small = try measure(cpus: 1, states: 2)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, states: HostedMachine.maximumIdleStateCount)
    assertFlat("idle entry as the tables state it", small: small.0, large: large.0)
    assertFlat("idle entry admitted", small: small.1, large: large.1)
    assertFlat("firmware idle call with a wake pending", small: small.2, large: large.2)
  }

  /// An idle entry reads its own CPU's table by index: neither the number
  /// of states nor the size of the machine may show in it.
  func testIdleStateEntryDoesNotGrowWithStatesOrMachineSize() throws {
    func measure(cpus: Int, states count: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: 1))
      var states = [HostedIdleState.architectural]
      for depth in 1..<count {
        states.append(try XCTUnwrap(HostedIdleState(
          entryLatency: 0, wakeLatency: 0, minResidency: UInt64(depth) * 1_000,
          localTimerStops: false, losesContext: depth == count - 1)))
      }
      XCTAssertTrue(machine.installIdleStates(states, cpus: 0..<cpus))
      let deepest = count - 1
      machine.enableLine(0, target: cpus - 1)
      return machine.run(cpu: cpus - 1) {
        // A whole stay in the deepest state, ended by the CPU's comparator.
        let span: UInt64 = 20_000
        let stay = nanosPerOperation(200) {
          machine.armDeadline(machine.counter() + span)
          _ = machine.enterIdleState(deepest)
          machine.disarmDeadline()
        } - Double(span)
        let read = nanosPerOperation(100_000) { _ = machine.idleResidency(cpu: cpus - 1, state: deepest) }
        // With a wake already pending the CPU never leaves the running state.
        machine.raiseLine(0)
        let pending = nanosPerOperation(100_000) { _ = machine.enterIdleState(deepest) }
        return (pending, max(stay, 0), read)
      }!
    }
    let small = try measure(cpus: 1, states: 2)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, states: HostedMachine.maximumIdleStateCount)
    assertFlat("idle entry with a wake pending", small: small.0, large: large.0)
    print("benchmark idle stay beyond its deadline: small \(Int(small.1)) ns/op, large \(Int(large.1)) ns/op")
    assertFlat("idle residency read", small: small.2, large: large.2)
  }

  /// A frequency request and the reads beside it touch one cluster and find
  /// the point by search: neither the number of clusters nor the size of
  /// the machine may show, and the number of points only as its logarithm.
  func testFrequencyRequestDoesNotGrowWithClustersOrMachineSize() throws {
    func measure(cpus: Int, points count: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let points = try (1...count).map {
        try XCTUnwrap(HostedOperatingPoint(hz: UInt64($0) * 1_000, capacity: UInt32($0), powerMicrowatts: 1))
      }
      // One cluster per CPU.
      XCTAssertTrue(machine.installClusters(
        (0..<cpus).map { HostedClusterDescription(cpus: $0..<($0 + 1), points: points) }))
      let cluster = cpus - 1
      var round: UInt64 = 0
      let request = nanosPerOperation(200_000) {
        round &+= 1
        _ = machine.requestFrequency(cluster: cluster, hz: (round % UInt64(count) + 1) * 1_000)
      }
      let read = nanosPerOperation(200_000) { _ = machine.frequency(ofCPU: cluster) }
      let residency = nanosPerOperation(200_000) {
        _ = machine.operatingPointResidency(cluster: cluster, point: count - 1)
      }
      return (request, read, residency)
    }
    let small = try measure(cpus: 1, points: 2)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, points: HostedMachine.maximumOperatingPointCount)
    assertFlat("frequency request", small: small.0, large: large.0)
    assertFlat("frequency read", small: small.1, large: large.1)
    assertFlat("operating-point residency read", small: small.2, large: large.2)
  }

  /// Sections 12.7 and 26.4. A write of a CPU's performance request finds
  /// the point by its control value and, where every CPU has a register,
  /// the highest request among the cluster's executing CPUs from stored
  /// counts: neither the CPUs of the cluster nor its points may show. A
  /// CPU that starts or stops executing moves its own vote.
  func testPerformanceRequestsDoNotGrowWithClusterSizeOrPoints() throws {
    func measure(
      cpus: Int, points count: Int, _ coordination: HostedPerformanceCoordination
    ) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let points = try (1...count).map {
        try XCTUnwrap(HostedOperatingPoint(hz: UInt64($0) * 1_000, capacity: UInt32($0), powerMicrowatts: 1))
      }
      XCTAssertTrue(machine.installClusters([HostedClusterDescription(cpus: 0..<cpus, points: points)]))
      XCTAssertTrue(machine.installPerformanceControls([
        HostedPerformanceControlDescription(
          cluster: 0, controls: (0..<count).map { UInt64(count - $0) * 3 }, coordination: coordination)
      ]))
      let cpu = cpus - 1
      let online = nanosPerOperation(50_000) { _ = machine.run(cpu: cpu) {} }
      var round: UInt64 = 0
      return try XCTUnwrap(machine.run(cpu: cpu) {
        let write = nanosPerOperation(200_000) {
          round &+= 1
          _ = machine.writePerformanceRequest((round % UInt64(count) + 1) * 3)
        }
        let read = nanosPerOperation(200_000) { _ = machine.readPerformanceRequest() }
        return (write, read, online)
      })
    }
    for coordination in [HostedPerformanceCoordination.anyCPU, .everyCPU] {
      let small = try measure(cpus: 1, points: 2, coordination)
      let large = try measure(
        cpus: HostedMachine.maximumCPUCount, points: HostedMachine.maximumOperatingPointCount, coordination)
      assertFlat("performance request write (\(coordination))", small: small.0, large: large.0)
      assertFlat("performance request read (\(coordination))", small: small.1, large: large.1)
      assertFlat("CPU comes online with firmware's request (\(coordination))", small: small.2, large: large.2)
    }
  }

  /// Sections 26.4 and 26.5. A sensor read works out its own zone from
  /// its own clusters, the meter is a stored sum, and a CPU that starts or
  /// stops drawing power touches its own cluster: neither the number of
  /// CPUs and clusters nor the other zones may show. A frequency change
  /// tells the zones that sense the cluster, measured here with as many
  /// as a machine can have.
  func testHeatAndEnergyDoNotGrowWithMachineSizeOrZones() throws {
    func measure(cpus: Int, zones: Int) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let points = try (1...2).map {
        try XCTUnwrap(HostedOperatingPoint(hz: UInt64($0) * 1_000, capacity: UInt32($0), powerMicrowatts: UInt32($0) * 1_000_000))
      }
      XCTAssertTrue(machine.installClusters(
        (0..<cpus).map { HostedClusterDescription(cpus: $0..<($0 + 1), points: points) }))
      let cluster = cpus - 1
      XCTAssertTrue(machine.installThermalZones((0..<zones).map { _ in
        HostedThermalZoneDescription(
          ambientMillidegrees: 30_000,
          sources: [HostedHeatSource(cluster: cluster, millidegreesPerWatt: 10_000)],
          timeConstant: 1_000_000, shutdownMillidegrees: 1_000_000)
      }))
      var round: UInt64 = 0
      let power = nanosPerOperation(50_000) { _ = machine.run(cpu: cluster) {} }
      return try XCTUnwrap(machine.run(cpu: cluster) {
        let sensor = nanosPerOperation(100_000) {
          _ = machine.temperature(zone: zones - 1)
        }
        let meter = nanosPerOperation(100_000) {
          _ = machine.clusterEnergyMicrojoules(cluster)
          _ = machine.clusterPower(cluster)
        }
        let request = nanosPerOperation(100_000) {
          round &+= 1
          _ = machine.requestFrequency(cluster: cluster, hz: (round % 2 + 1) * 1_000)
        }
        return (sensor, meter, request, power)
      })
    }
    let small = try measure(cpus: 1, zones: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, zones: HostedMachine.maximumThermalZoneCount)
    assertFlat("thermal sensor read", small: small.0, large: large.0)
    assertFlat("energy meter read", small: small.1, large: large.1)
    assertFlat("frequency change felt by every zone", small: small.2, large: large.2)
    assertFlat("CPU starts and stops drawing power", small: small.3, large: large.3)
  }

  /// Sections 13.11 and 14.3. A tag check reads the tags of the granules
  /// the access touches: neither how much memory is tagged, how many
  /// tagged regions the machine has, nor how many pages are mapped may show.
  func testTagChecksDoNotGrowWithTaggedMemory() throws {
    func measure(regions: Int, pages: Int) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      let others = try (1..<regions).map { _ in
        try XCTUnwrap(HostedTaggedMemory(machine: machine, pageCount: 1))
      }
      let memory = try XCTUnwrap(HostedTaggedMemory(machine: machine, pageCount: pages))
      let space = HostedAddressSpace(machine: machine)
      let user: UInt = 0x1_0000_0000
      XCTAssertTrue(space.map(user, host: memory.base, pageCount: pages, access: [.read, .write, .tagged]))
      defer { _ = space.unmap(user, pageCount: pages) }
      let offset = (pages - 1) * memory.pageBytes + 64
      XCTAssertTrue(memory.setTags(6, at: offset, byteCount: 64))
      let pointer = HostedMemoryTag.pointer(UInt64(user) + UInt64(offset), tag: 6)!
      let kernel = memory.pointer(at: offset)!
      let last = others.last ?? memory
      let far = last.pointer(at: 0)!
      var buffer = [UInt8](repeating: 0, count: 64)
      return machine.run(cpu: 0) {
        machine.activate(space)
        machine.setUserTagChecking(.synchronous)
        machine.setKernelTagChecking(true)
        let copy = HostedUserCopy(machine: machine)
        let word = nanosPerOperation(200_000) { _ = copy.loadUserWord(from: pointer) }
        let block = nanosPerOperation(100_000) {
          buffer.withUnsafeMutableBytes { _ = copy.copyIn(from: pointer, to: $0) }
        }
        let own = nanosPerOperation(200_000) { _ = machine.kernelAccess(kernel, byteCount: 64, .read) }
        // Alternating regions defeats the CPU's one-region cache: the
        // lookup is a search of the sorted regions.
        let search = nanosPerOperation(100_000) {
          _ = machine.kernelAccess(kernel, byteCount: 8, .read)
          _ = machine.kernelAccess(far, byteCount: 8, .read)
        }
        return (word, block, own, search)
      }!
    }
    let small = try measure(regions: 1, pages: 1)
    let large = try measure(regions: 2_048, pages: 4_096)
    assertFlat("tag-checked user word load", small: small.0, large: large.0)
    assertFlat("tag-checked 64-byte copy in", small: small.1, large: large.1)
    assertFlat("tag-checked kernel access", small: small.2, large: large.2)
    assertFlat("tag-checked kernel access, region search", small: small.3, large: large.3)
  }

  func testGuestExecutionDoesNotGrowWithGuestMemoryIdentifiersOrMachineSize() throws {
    func measure(cpus: Int, pages: Int, identifierBits: Int) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let unit = try XCTUnwrap(
        HostedVirtualizationUnit(machine: machine, identifierBits: identifierBits))
      let memory = GuestPages(2)
      let code: UInt64 = 0x10_0000
      // The data region reaches down from `data` by `pages` host pages, so
      // its base is sized by the machine's own page size: a fixed base
      // underflows where the granule is larger than 4 KiB.
      let data = (UInt64(pages) + 0x100) * UInt64(unit.pageBytes)
      let size = UInt64(HostedGuestInstruction.byteCount)
      HostedGuestInstruction.assemble(
        [
          .hypercall(0),
          .branch(to: code),
          // A loop of 1,000 stores and loads.
          .move(register: 1, value: 1_000),
          .store(register: 1, base: 0, offset: data, width: 8),
          .load(register: 2, base: 0, offset: data, width: 8),
          .add(register: 1, value: UInt64.max),
          .branchIfNotZero(register: 1, to: code + 3 * size),
          .hypercall(1),
          .branch(to: code + 2 * size),
        ], into: memory.page(0))
      let space = unit.makeSpace()
      XCTAssertTrue(space.map(code, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
      // The measured page is the last of many; all share one host page.
      for index in 0..<pages {
        let address = data - UInt64(pages - 1 - index) * UInt64(unit.pageBytes)
        XCTAssertTrue(space.map(address, host: memory.page(1), pageCount: 1, access: [.read, .write]))
      }
      let identifier = UInt16(unit.identifierCount - 1)
      let guest = HostedGuestCPU()
      var bitmap = [UInt64](repeating: 0, count: 1)
      return machine.run(cpu: cpus - 1) {
        guest.setProgramCounter(code)
        let roundTrip = nanosPerOperation(20_000) {
          _ = unit.enter(guest, space: space, identifier: identifier)
        }
        guest.setProgramCounter(code + 2 * size)
        let loop = nanosPerOperation(50) {
          _ = unit.enter(guest, space: space, identifier: identifier)
        } / 4_000
        let log = nanosPerOperation(5_000) {
          _ = unit.enter(guest, space: space, identifier: identifier, instructionBudget: 2)
          guest.setProgramCounter(code + 2 * size)
          _ = bitmap.withUnsafeMutableBufferPointer {
            space.collectDirty(data, pageCount: 1, clear: true, into: $0)
          }
          unit.invalidateLocal(identifier: identifier, address: data, pageCount: 1)
        }
        let translate = nanosPerOperation(200_000) {
          _ = space.translation(at: data, for: .read)
        }
        return (roundTrip, loop, log, translate)
      }!
    }
    let small = try measure(cpus: 1, pages: 1, identifierBits: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, pages: 200_000, identifierBits: 16)
    assertFlat("guest enter+hypercall exit", small: small.0, large: large.0)
    assertFlat("guest instruction", small: small.1, large: large.1)
    assertFlat("store+dirty collect+invalidate", small: small.2, large: large.2)
    assertFlat("uncached stage-two byte translation", small: small.3, large: large.3)
  }

  /// Section 23.4: a scaled guest-counter read and a scaling write, on one
  /// CPU and on the largest machine.
  func testGuestCounterScalingDoesNotGrowWithMachineSize() throws {
    func measure(cpus: Int) throws -> (Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, counter: .manual(start: 1 << 40)))
      let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
      let memory = GuestPages(1)
      let code: UInt64 = 0x10_0000
      HostedGuestInstruction.assemble(
        [.readCounter(register: 1), .branch(to: code)], into: memory.page(0))
      let space = unit.makeSpace()
      XCTAssertTrue(space.map(code, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
      let guest = HostedGuestCPU()
      return machine.run(cpu: cpus - 1) {
        guest.setProgramCounter(code)
        var checksum: UInt64 = 0
        let read = nanosPerOperation(100) {
          _ = unit.enter(guest, space: space, identifier: 1, instructionBudget: 200)
          checksum &+= guest.register(1) ?? 0
        } / 200
        XCTAssertNotEqual(checksum, 0)
        var multiplier = HostedVirtualizationUnit.guestCounterScaleOne
        let write = nanosPerOperation(20_000) {
          multiplier = multiplier == HostedVirtualizationUnit.guestCounterScaleOne
            ? 0x1_8000_0000 : HostedVirtualizationUnit.guestCounterScaleOne
          unit.setCounterScaling(guest, multiplier: multiplier)
        }
        return (read, write)
      }!
    }
    let small = try measure(cpus: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount)
    assertFlat("scaled guest-counter read", small: small.0, large: large.0)
    assertFlat("guest counter scaling write", small: small.1, large: large.1)
  }

  /// Section 23.3: a port-I/O exit round trip, on one CPU and on the
  /// largest machine.
  func testGuestPortIOExitDoesNotGrowWithMachineSize() throws {
    func measure(cpus: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, portIO: true))
      let memory = GuestPages(1)
      let code: UInt64 = 0x10_0000
      HostedGuestInstruction.assemble(
        [.writePort(port: 0x3F8, register: 1, width: 2), .branch(to: code)],
        into: memory.page(0))
      let space = unit.makeSpace()
      XCTAssertTrue(space.map(code, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
      let guest = HostedGuestCPU()
      return machine.run(cpu: cpus - 1) {
        guest.setProgramCounter(code)
        var exits = 0
        var operations = 0
        let roundTrip = nanosPerOperation(20_000) {
          operations += 1
          if let exit = unit.enter(guest, space: space, identifier: 1), case .portIO = exit {
            exits += 1
          }
          _ = guest.skipInstruction()
        }
        XCTAssertEqual(exits, operations)
        return roundTrip
      }!
    }
    assertFlat(
      "guest port-I/O exit round trip", small: try measure(cpus: 1),
      large: try measure(cpus: HostedMachine.maximumCPUCount))
  }

  /// Section 23.3: a latched exit request and the canceled entry it
  /// produces, on one CPU and on the largest machine.
  func testGuestExitRequestDoesNotGrowWithMachineSize() throws {
    func measure(cpus: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
      let space = unit.makeSpace()
      let guest = HostedGuestCPU()
      return machine.run(cpu: cpus - 1) {
        var canceled = 0
        var operations = 0
        let roundTrip = nanosPerOperation(50_000) {
          operations += 1
          guest.requestExit()
          if unit.enter(guest, space: space, identifier: 1) == .canceled { canceled += 1 }
        }
        XCTAssertEqual(canceled, operations)
        return roundTrip
      }!
    }
    assertFlat(
      "guest exit request+canceled entry", small: try measure(cpus: 1),
      large: try measure(cpus: HostedMachine.maximumCPUCount))
  }

  /// Section 23.6: a confidential guest's instructions, page repair and
  /// attestation, and a guest hypervisor's register accesses, at one
  /// private page on one CPU and at thousands on the largest machine.
  func testConfidentialAndNestedGuestsDoNotGrowWithPrivateMemoryOrMachineSize() throws {
    func measure(cpus: Int, pages: Int) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
      let page = UInt64(unit.pageBytes)
      let code: UInt64 = 0x10_0000
      let data: UInt64 = 0x4000_0000
      let size = UInt64(HostedGuestInstruction.byteCount)
      let image = GuestPages(1)
      HostedGuestInstruction.assemble(
        [
          // A loop of 1,000 stores and loads of private memory.
          .move(register: 1, value: 1_000),
          .store(register: 1, base: 0, offset: data, width: 8),
          .load(register: 2, base: 0, offset: data, width: 8),
          .add(register: 1, value: UInt64.max),
          .branchIfNotZero(register: 1, to: code + size),
          .hypercall(1),
          .branch(to: code),
          // Touches a page the guest does not have, again and again.
          .move(register: 3, value: data + page),
          .store(register: 1, base: 3, offset: 0, width: 8),
          .add(register: 3, value: page),
          .branch(to: code + 8 * size),
          // A report.
          .move(register: 4, value: data),
          .move(register: 5, value: data + 64),
          .attest(challenge: 4, report: 5),
          .hypercall(2),
          .branch(to: code + 11 * size),
        ], into: image.page(0))
      let guest = try XCTUnwrap(unit.makeConfidentialGuest())
      // The measured page is the last of many.
      let frames = GuestPages(pages + 1)
      XCTAssertTrue(guest.populate(code, frame: frames.page(0), from: image.page(0)))
      for index in 0..<pages {
        XCTAssertTrue(
          guest.populate(data - UInt64(pages - 1 - index) * page, frame: frames.page(1 + index)))
      }
      let loop = try XCTUnwrap(guest.makeCPU(entry: code))
      let faulting = try XCTUnwrap(guest.makeCPU(entry: code + 7 * size))
      let attesting = try XCTUnwrap(guest.makeCPU(entry: code + 11 * size))
      XCTAssertTrue(guest.activate())
      let shared = unit.makeSpace()
      // A guest hypervisor beside it, writing and reading its registers.
      let memory = GuestPages(2)
      let register = HostedGuestCPU.nestedRegisterBase + 9
      HostedGuestInstruction.assemble(
        [
          .move(register: 1, value: 1_000),
          .writeSystemRegister(id: register, register: 1),
          .readSystemRegister(id: register, register: 2),
          .add(register: 1, value: UInt64.max),
          .branchIfNotZero(register: 1, to: code + size),
          .enterGuest,
        ], into: memory.page(0))
      let space = unit.makeSpace()
      XCTAssertTrue(space.map(code, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
      XCTAssertTrue(space.map(data, host: memory.page(1), pageCount: 1, access: [.read, .write]))
      let hypervisor = HostedGuestCPU()
      XCTAssertTrue(unit.setNestedVirtualization(hypervisor, registerPage: data))
      let spare = GuestPages(1)
      var next = data + page
      return machine.run(cpu: cpus - 1) {
        let instruction = nanosPerOperation(50) {
          _ = unit.enter(loop, space: shared, identifier: 1)
        } / 4_000
        let repair = nanosPerOperation(5_000) {
          _ = unit.enter(faulting, space: shared, identifier: 1)
          _ = guest.populate(next, frame: spare.page(0))
          _ = unit.enter(faulting, space: shared, identifier: 1, instructionBudget: 2)
          _ = guest.reclaim(next)
          next += page
        }
        let report = nanosPerOperation(200) {
          _ = unit.enter(attesting, space: shared, identifier: 1)
        }
        let nested = nanosPerOperation(50) {
          hypervisor.setProgramCounter(code)
          _ = unit.enter(hypervisor, space: space, identifier: 2)
        } / 4_000
        return (instruction, repair, report, nested)
      }!
    }
    let small = try measure(cpus: 1, pages: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, pages: 8_192)
    assertFlat("confidential guest instruction", small: small.0, large: large.0)
    assertFlat("private fault+populate+reclaim", small: small.1, large: large.1)
    assertFlat("attestation report", small: small.2, large: large.2)
    assertFlat("nested register access", small: small.3, large: large.3)
  }

  func testDirectInjectionDoesNotGrowWithInterruptsVectorsOrMachineSize() throws {
    func measure(cpus: Int, interrupts: Int, vectors: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, messageVectorCount: vectors))
      let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
      let memory = GuestPages(1)
      let code: UInt64 = 0x10_0000
      let size = UInt64(HostedGuestInstruction.byteCount)
      // The guest waits; its handler acknowledges and ends one interrupt.
      HostedGuestInstruction.assemble(
        [
          .setInterruptVector(code + 4 * size),
          .unmaskInterrupts,
          .waitForInterrupt,
          .branch(to: code + 2 * size),
          .acknowledgeInterrupt(register: 2),
          .endInterrupt(register: 2),
          .returnFromInterrupt,
        ], into: memory.page(0))
      let space = unit.makeSpace()
      XCTAssertTrue(space.map(code, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
      let guest = HostedGuestCPU()
      let file = try XCTUnwrap(unit.makeInterruptFile(interruptCount: interrupts))
      XCTAssertTrue(guest.setInterruptFile(file))
      XCTAssertTrue(guest.setProgramCounter(code))
      let held = try XCTUnwrap(
        machine.allocateMessageVectors(slot: 5, count: vectors, target: cpus - 1))
      let vector = try XCTUnwrap(held.last)
      let last = UInt32(interrupts - 1)
      XCTAssertTrue(machine.routeMessageVector(slot: 5, vector, toGuest: file, interrupt: last))
      return machine.run(cpu: cpus - 1) {
        XCTAssertEqual(unit.enter(guest, space: space, identifier: 0), .waitForInterrupt)
        let post = nanosPerOperation(200_000) {
          file.post(last)
          file.withdraw(last)
        }
        let delivery = nanosPerOperation(50_000) {
          file.post(last)
          _ = unit.enter(guest, space: space, identifier: 0)
        }
        let device = nanosPerOperation(50_000) {
          machine.signalMessage(from: 5, vector: vector)
          _ = unit.enter(guest, space: space, identifier: 0)
        }
        XCTAssertEqual(file.pendingCount, 0)
        XCTAssertEqual(file.directDeliveryCount, 5 * 100_000)
        return (post, delivery, device)
      }!
    }
    let small = try measure(cpus: 1, interrupts: 1, vectors: 1)
    let large = try measure(
      cpus: HostedMachine.maximumCPUCount,
      interrupts: HostedGuestInterruptFile.maximumInterruptCount, vectors: 2_048)
    assertFlat("guest interrupt post+withdraw", small: small.0, large: large.0)
    assertFlat("post, guest entry, direct delivery, wait exit", small: small.1, large: large.1)
    assertFlat("device message to guest, delivery, wait exit", small: small.2, large: large.2)
  }

  func testSerialPortDoesNotGrowWithPortsLinesOrBytesAlreadySent() throws {
    func measure(cpus: Int, lines: Int, ports: Int, logBytes: Int) throws -> (
      Double, Double, Double
    ) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: lines))
      var bases: [UInt64] = []
      var made: [HostedSerialPort] = []
      for index in 0..<ports {
        let port = try XCTUnwrap(
          HostedSerialPort(
            machine: machine, line: lines - 1 - index % lines, transmitLogBytes: logBytes))
        let mapping = try XCTUnwrap(
          machine.mapDeviceMemory(port, byteCount: HostedSerialPort.registerBytes))
        bases.append(mapping.base)
        made.append(port)
      }
      let base = try XCTUnwrap(bases.last)
      let port = try XCTUnwrap(made.last)
      return try XCTUnwrap(machine.run(cpu: cpus - 1) {
        XCTAssertTrue(machine.mmioStore(0x07, to: base + 2, width: 1))
        // Fill the log, so every byte after displaces the oldest.
        for _ in 0..<logBytes { XCTAssertTrue(machine.mmioStore(0x55, to: base, width: 1)) }
        let transmit = nanosPerOperation(200_000) {
          if machine.mmioLoad(base + 5, width: 1)! & 0x20 != 0 {
            _ = machine.mmioStore(0x55, to: base, width: 1)
          }
        }
        let receive = nanosPerOperation(200_000) {
          port.receive([0x41])
          if machine.mmioLoad(base + 5, width: 1)! & 0x01 != 0 {
            _ = machine.mmioLoad(base, width: 1)
          }
        }
        // With the receive interrupt enabled each byte raises and lowers
        // the port's line.
        XCTAssertTrue(machine.mmioStore(0x01, to: base + 1, width: 1))
        let interrupting = nanosPerOperation(200_000) {
          port.receive([0x41])
          _ = machine.mmioLoad(base + 2, width: 1)
          _ = machine.mmioLoad(base, width: 1)
        }
        XCTAssertEqual(port.overrunCount, 0)
        XCTAssertEqual(port.droppedTransmitCount, 0)
        XCTAssertFalse(port.interruptAsserted)
        return (transmit, receive, interrupting)
      })
    }
    let small = try measure(cpus: 1, lines: 1, ports: 1, logBytes: 16)
    let large = try measure(
      cpus: HostedMachine.maximumCPUCount, lines: HostedMachine.maximumLineCount,
      ports: HostedMachine.maximumDeviceMappings, logBytes: 1 << 20)
    assertFlat("polled transmit of a byte", small: small.0, large: large.0)
    assertFlat("receive and polled read of a byte", small: small.1, large: large.1)
    assertFlat("receive and read with the interrupt enabled", small: small.2, large: large.2)
  }

  func testFramebufferDoesNotGrowWithTheDisplayMappingsOrCPUs() throws {
    func measure(cpus: Int, width: UInt32, height: UInt32, mappings: Int) throws -> (
      Double, Double, Double, Double
    ) {
      let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
      let mode = try XCTUnwrap(HostedFramebufferMode(width: width, height: height))
      let framebuffer = try XCTUnwrap(domain.installFramebuffer(mode: mode))
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, resetDomain: domain))
      var base: UInt64 = 0
      for _ in 0..<mappings { base = try XCTUnwrap(machine.mapFramebuffer()).base }
      let last = try XCTUnwrap(framebuffer.offset(x: width - 1, y: height - 1))
      return try XCTUnwrap(machine.run(cpu: cpus - 1) {
        var at: UInt64 = 0
        // Pixels across the whole aperture, so its size is what is measured.
        let step = last / 4 / 1_021 * 4 + 4
        let store = nanosPerOperation(200_000) {
          _ = machine.mmioStore(0x00FF_FFFF, to: base + at, width: 4)
          at = at + step > last ? 0 : at + step
        }
        machine.mmioOrder()
        let ordered = nanosPerOperation(100_000) {
          _ = machine.mmioStore(0x0000_FF00, to: base + at, width: 4)
          machine.mmioOrder()
          at = at + step > last ? 0 : at + step
        }
        let load = nanosPerOperation(200_000) {
          _ = machine.mmioLoad(base + at, width: 4)
          at = at + step > last ? 0 : at + step
        }
        let area = HostedDisplayArea(x: width - 8, y: height - 8, width: 8, height: 8)
        let view = nanosPerOperation(100_000) {
          _ = framebuffer.pixel(x: width - 1, y: height - 1)
          _ = framebuffer.countPixels(in: area, otherThan: .black)
        }
        return (store, ordered, load, view)
      })
    }
    let small = try measure(cpus: 1, width: 16, height: 16, mappings: 1)
    let large = try measure(
      cpus: HostedMachine.maximumCPUCount, width: 7_680, height: 4_320,
      mappings: HostedMachine.maximumDeviceMappings)
    assertFlat("write-combined store of a pixel", small: small.0, large: large.0)
    assertFlat("store of a pixel and the ordering barrier", small: small.1, large: large.1)
    assertFlat("load of a pixel", small: small.2, large: large.2)
    assertFlat("viewing a pixel and a glyph cell", small: small.3, large: large.3)
  }

  func testSharedAddressingDoesNotGrowWithBindingsDevicesOrMappings() throws {
    func measure(devices: Int, pasids: Int, pages: Int) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
      let translation = try XCTUnwrap(HostedTranslationUnit(machine: machine))
      let unit = try XCTUnwrap(HostedIOMMU(pageRequestCapacity: 1 << 16))
      let pageBytes = unit.pageBytes
      let memory = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
      defer { memory.deallocate() }
      let domain = try XCTUnwrap(unit.createDomain())
      for device in 0..<devices {
        XCTAssertTrue(unit.attach(device: UInt64(device), to: domain))
        XCTAssertTrue(unit.enableSharedAddressing(device: UInt64(device), outstandingPageRequests: 1))
      }
      let device = UInt64(devices - 1)
      // Every PASID of the measured device has its own tables; the
      // measured one maps every page onto one host page.
      let table = translation.makeTable()
      for pasid in 0..<pasids - 1 {
        XCTAssertTrue(unit.bind(device: device, pasid: UInt32(pasid), table: translation.makeTable()))
      }
      let pasid = UInt32(pasids - 1)
      XCTAssertTrue(unit.bind(device: device, pasid: pasid, table: table))
      for page in 0..<pages {
        XCTAssertTrue(
          table.map(UInt64(page * pageBytes), host: memory, pageCount: 1, access: [.read, .write]))
      }
      let top = UInt64((pages - 1) * pageBytes)
      var word: UInt64 = 7
      let hit = nanosPerOperation(200_000) {
        _ = withUnsafeBytes(of: &word) {
          unit.deviceWrite(device: device, pasid: pasid, address: top, from: $0)
        }
      }
      let walk = nanosPerOperation(100_000) {
        _ = unit.invalidateShared(device: device, pasid: pasid, address: top, pageCount: 1)
        _ = withUnsafeBytes(of: &word) {
          unit.deviceWrite(device: device, pasid: pasid, address: top, from: $0)
        }
      }
      // A page request made, taken, answered and received.
      let absent = UInt64(pages * pageBytes)
      let request = nanosPerOperation(50_000) {
        _ = withUnsafeBytes(of: &word) {
          unit.deviceWrite(device: device, pasid: pasid, address: absent, from: $0)
        }
        if let request = unit.takePageRequest() { _ = unit.respond(to: request, .invalid) }
        _ = unit.takePageResponse(device: device)
      }
      let spare = UInt32(pasids)
      let bind = nanosPerOperation(50_000) {
        _ = unit.bind(device: device, pasid: spare, table: table)
        _ = unit.unbind(device: device, pasid: spare)
      }
      XCTAssertEqual(unit.lostPageRequestCount, 0)
      return (hit, walk, request, bind)
    }
    let small = try measure(devices: 1, pasids: 1, pages: 1)
    let large = try measure(devices: 4_096, pasids: 50_000, pages: 200_000)
    assertFlat("shared write, cached", small: small.0, large: large.0)
    assertFlat("shared write, walked", small: small.1, large: large.1)
    assertFlat("page request+response", small: small.2, large: large.2)
    assertFlat("bind+unbind PASID", small: small.3, large: large.3)
  }

  func testPeerTransfersDoNotGrowWithSwitchesDevicesOrApertures() throws {
    func measure(switches: Int, apertures: Int) throws -> (Double, Double, Double, Double, Double) {
      let unit = try XCTUnwrap(HostedIOMMU())
      let pageBytes = unit.pageBytes
      let page = UInt64(pageBytes)
      let memory = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
      defer { memory.deallocate() }
      // Every switch has two devices; the measured pair is the last, and
      // its second device has every aperture, all over one host page.
      for index in 0..<switches {
        XCTAssertTrue(unit.connect(devices: [UInt64(2 * index), UInt64(2 * index + 1)], redirects: false))
      }
      let source = UInt64(2 * switches - 2)
      let target = source + 1
      var last: HostedAperture?
      for index in 0..<apertures {
        last = try XCTUnwrap(
          unit.addAperture(device: target, busAddress: UInt64(1024 + 2 * index) * page, host: memory, pageCount: 1))
      }
      let domain = try XCTUnwrap(unit.createDomain())
      XCTAssertTrue(unit.attach(device: source, to: domain))
      XCTAssertTrue(
        unit.mapAperture(domain, address: 0, aperture: try XCTUnwrap(last), pageCount: 1, access: .deviceWrite))
      var word: UInt64 = 7
      let top = UInt64(1024 + 2 * (apertures - 1)) * page
      let direct = nanosPerOperation(200_000) {
        _ = withUnsafeBytes(of: &word) { unit.deviceWrite(device: source, address: top, from: $0) }
      }
      // Through the unit: a bus address that is no aperture's is looked
      // for at the switch first.
      let mapped = nanosPerOperation(200_000) {
        _ = withUnsafeBytes(of: &word) { unit.deviceWrite(device: source, address: 0, from: $0) }
      }
      let spare = UInt64(1024 + 2 * apertures) * page
      let churn = nanosPerOperation(20_000) {
        if let aperture = unit.addAperture(device: target, busAddress: spare, host: memory, pageCount: 1) {
          _ = unit.removeAperture(aperture)
        }
      }
      // A device below no switch has as many apertures as it likes.
      let loose = UInt64(2 * switches)
      for index in 0..<apertures * 64 {
        XCTAssertNotNil(unit.addAperture(device: loose, busAddress: UInt64(index) * page, host: memory, pageCount: 1))
      }
      let looseChurn = nanosPerOperation(20_000) {
        if let aperture = unit.addAperture(device: loose, busAddress: 0, host: memory, pageCount: 1) {
          _ = unit.removeAperture(aperture)
        }
      }
      let fact = nanosPerOperation(100_000) { _ = unit.reachesDirectly(source, target) }
      XCTAssertNil(unit.takeFault())
      return (direct, mapped, churn, fact, looseChurn)
    }
    let small = try measure(switches: 1, apertures: 1)
    let large = try measure(switches: 4_096, apertures: HostedIOMMU.maximumSwitchApertures - 1)
    assertFlat("peer write across a switch", small: small.0, large: large.0)
    assertFlat("peer write through a domain", small: small.1, large: large.1)
    assertFlat("add+remove aperture", small: small.2, large: large.2)
    assertFlat("reachesDirectly", small: small.3, large: large.3)
    assertFlat("add+remove aperture, no switch", small: small.4, large: large.4)
  }

  func testCoreOccupancyAndGuestFlushesDoNotGrowWithMachineSize() throws {
    let model = HostedProcessorModel(
      identifier: 1, isolatesPrivilege: true, hasHistoryClear: false, hasPredictionBarrier: true,
      historyDepth: 32, isolatesGuests: false, buffersHoldStaleData: true, hasBufferClear: true,
      leaksAcrossThreads: true)
    func measure(cpus: Int) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      machine.installProcessorModel(model)
      XCTAssertTrue(machine.installCores(threadsPerCore: 2))
      let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
      let memory = GuestPages(1)
      HostedGuestInstruction.assemble([.hypercall(1)], into: memory.page(0))
      let space = unit.makeSpace()
      XCTAssertTrue(space.map(0x10_0000, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
      let guest = HostedGuestCPU()
      // The measured CPU is a thread of the last core, beside a sibling
      // that runs the same job.
      let ready = Flag()
      let done = Flag()
      let sibling = try XCTUnwrap(
        machine.start(cpu: cpus - 1) {
          machine.setCoreOccupant(job: 7)
          machine.leaveDataInBuffers(9)
          ready.set()
          while !done.isSet { usleep(50) }
        })
      let result = machine.run(cpu: cpus - 2) { () -> (Double, Double, Double, Double) in
        while !ready.isSet { usleep(50) }
        machine.admitSpeculation()
        let occupy = nanosPerOperation(200_000) {
          machine.setCoreOccupant(job: 7)
          machine.setCoreOccupant(job: nil)
        }
        machine.setCoreOccupant(job: 7)
        let sample = nanosPerOperation(200_000) { _ = machine.siblingDataSampled }
        let fact = nanosPerOperation(200_000) {
          _ = machine.core(ofCPU: cpus - 1)
          _ = machine.vulnerableToSiblingLeak(cpu: cpus - 1)
        }
        let enter = nanosPerOperation(100_000) {
          _ = guest.setProgramCounter(0x10_0000)
          _ = unit.enter(guest, space: space, identifier: 1)
        }
        XCTAssertGreaterThan(machine.guestExitFlushCount, 0)
        return (occupy, sample, fact, enter)
      }!
      done.set()
      sibling.join()
      XCTAssertEqual(machine.coreSharingViolationCount, 0)
      return result
    }
    let small = try measure(cpus: 2)
    let large = try measure(cpus: HostedMachine.maximumCPUCount)
    assertFlat("occupy+vacate core thread", small: small.0, large: large.0)
    assertFlat("sample sibling data", small: small.1, large: large.1)
    assertFlat("core and exposure of a CPU", small: small.2, large: large.2)
    assertFlat("guest enter+exit with flushes", small: small.3, large: large.3)
  }

  func testExecutionChecksDoNotGrowWithDeclaredCodeOrMappedPages() throws {
    func measure(regions: Int, pages: Int) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      let page = hostPageBytes()
      let memory = try XCTUnwrap(hostAllocatePages(bytes: page))
      defer { hostReleasePages(memory, bytes: page) }
      let space = HostedAddressSpace(machine: machine)
      let userBase: UInt = 0x4000_0000
      for index in 0..<pages {
        XCTAssertTrue(
          space.map(
            userBase + UInt(index * page), host: memory, pageCount: 1, access: [.read, .execute]))
      }
      let code = UnsafeMutableRawBufferPointer.allocate(byteCount: regions * 16, alignment: 16)
      defer { code.deallocate() }
      code.initializeMemory(as: UInt8.self, repeating: 0)
      for index in 0..<regions {
        HostedBranchTarget.write(to: code.baseAddress! + index * 16)
        let region = UnsafeRawBufferPointer(rebasing: code[index * 16..<index * 16 + 16])
        XCTAssertTrue(machine.declareKernelCode(region))
      }
      HostedBranchTarget.write(to: memory)
      let kernelTarget = UInt64(UInt(bitPattern: code.baseAddress!)) + UInt64((regions / 2) * 16)
      let userTarget = UInt64(userBase) + UInt64((pages - 1) * page)
      return machine.run(cpu: 0) {
        machine.activate(space)
        machine.setExecutionControls(.all)
        machine.setUserBranchTracking(true)
        var failures = 0
        let kernel = nanosPerOperation(100_000) {
          if machine.kernelIndirectBranch(to: kernelTarget) != nil { failures += 1 }
        }
        let user = nanosPerOperation(100_000) {
          if machine.userIndirectBranch(to: userTarget) != nil { failures += 1 }
        }
        let refused = nanosPerOperation(100_000) {
          if machine.kernelFetch(at: userTarget) == nil { failures += 1 }
        }
        let signing = nanosPerOperation(100_000) {
          let signed = machine.signPointer(kernelTarget & 0xffff_ffff_ffff, modifier: 9, key: .instructionA)!
          if case .failure = machine.authenticatePointer(signed, modifier: 9, key: .instructionA) {
            failures += 1
          }
        }
        XCTAssertEqual(failures, 0)
        return (kernel, user, refused, signing)
      }!
    }
    let small = try measure(regions: 1, pages: 1)
    let large = try measure(regions: 8192, pages: 8192)
    assertFlat("kernel indirect branch to a landing pad", small: small.0, large: large.0)
    assertFlat("user indirect branch to a landing pad", small: small.1, large: large.1)
    assertFlat("kernel fetch of user memory refused", small: small.2, large: large.2)
    assertFlat("sign+authenticate a pointer", small: small.3, large: large.3)
  }

  func testDebugChecksDoNotGrowWithMachineSizeOrOtherCPUsRegisters() throws {
    func measure(cpus: Int) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      var full = HostedDebugRegisters()
      for index in 0..<HostedMachine.breakpointRegisterCount {
        full.setBreakpoint(index, HostedBreakpoint(address: UInt64(index + 1) << 20, scope: .user))
      }
      for index in 0..<HostedMachine.watchpointRegisterCount {
        full.setWatchpoint(
          index,
          HostedWatchpoint(address: UInt64(index + 1) << 24, byteCount: 8, kind: .access, scope: .user))
      }
      // Every other CPU has all of its registers set.
      for cpu in 0..<cpus - 1 {
        machine.run(cpu: cpu) { _ = machine.installDebugRegisters(full) }
      }
      return machine.run(cpu: cpus - 1) {
        var stops = 0
        let idle = nanosPerOperation(200_000) {
          if machine.debugFetch(at: 0x4000, origin: .user) != nil { stops += 1 }
          if machine.debugAccess(at: 0x4000, byteCount: 8, write: true, origin: .user) != nil {
            stops += 1
          }
        }
        XCTAssertEqual(stops, 0)
        machine.installDebugRegisters(full)
        let fetch = nanosPerOperation(200_000) {
          if machine.debugFetch(at: 0x4000, origin: .user) != nil { stops += 1 }
        }
        let access = nanosPerOperation(200_000) {
          if machine.debugAccess(at: 0x4000, byteCount: 8, write: true, origin: .user) != nil {
            stops += 1
          }
        }
        XCTAssertEqual(stops, 0)
        let switching = nanosPerOperation(200_000) {
          let saved = machine.debugRegisters!
          machine.installDebugRegisters(saved)
        }
        return (idle, fetch, access, switching)
      }!
    }
    let small = try measure(cpus: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount)
    assertFlat("fetch+access with no debug registers set", small: small.0, large: large.0)
    assertFlat("fetch against every breakpoint", small: small.1, large: large.1)
    assertFlat("access against every watchpoint", small: small.2, large: large.2)
    assertFlat("save+load debug registers", small: small.3, large: large.3)
  }

  /// Section 5.1: reading a CPU's units, offering the common set and a use
  /// of an offered unit cost the same on a machine of any size.
  func testProcessorUnitsDoNotGrowWithCPUCount() throws {
    func measure(cpus: Int) throws -> (Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      let little = try XCTUnwrap(HostedProcessorUnits(units: [.sve], sveBits: 128))
      XCTAssertTrue(machine.installProcessorUnits(little, cpus: 0..<(cpus + 1) / 2))
      var scheduler = HostedSchedulerMachine(machine: machine)
      return machine.run(cpu: cpus - 1) {
        var common = HostedProcessorUnits.full
        let offer = nanosPerOperation(200_000) {
          common = common.common(with: machine.processorUnits ?? .none)
          machine.offerExtendedUnits(little)
        }
        scheduler.restore(thread: 1)
        let use = nanosPerOperation(200_000) { machine.useExtendedUnit(.sve) { $0[0] &+= 1 } }
        let bracket = nanosPerOperation(200_000) {
          machine.saveExtendedUnits(forThread: 1, mask: HostedExtendedUnit.sve.bit)
          machine.restoreExtendedUnits(forThread: 1, mask: HostedExtendedUnit.sve.bit)
        }
        scheduler.save(thread: 1)
        return (offer, use, bracket)
      }!
    }
    let small = try measure(cpus: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount)
    assertFlat("read units+offer", small: small.0, large: large.0)
    assertFlat("use of an offered unit", small: small.1, large: large.1)
    assertFlat("save+restore of a unit at the kernel bracket", small: small.2, large: large.2)
  }

  /// Section 17.1: a read of the second reference, of a CPU's counter and
  /// of the real-time clock cost the same on a machine of any size and
  /// after any number of earlier boots on its reset domain.
  func testTimeHardwareReadsDoNotGrowWithMachineSizeOrBoots() throws {
    func measure(cpus: Int, boots: Int) throws -> (Double, Double, Double) {
      let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
      for _ in 0..<boots {
        let earlier = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
        earlier.setRealTimeClock(seconds: 1)
        XCTAssertTrue(earlier.reset(.warm))
      }
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, resetDomain: domain))
      let timer = try XCTUnwrap(HostedReferenceTimer(frequency: 3_579_545, bits: 24))
      XCTAssertTrue(
        machine.installTimeHardware(
          HostedTimeHardware(reference: timer, counterSkew: Array(repeating: 0, count: cpus))))
      XCTAssertTrue(machine.setRealTimeClock(seconds: 1_800_000_000))
      return machine.run(cpu: cpus - 1) {
        var sum: UInt64 = 0
        let reference = nanosPerOperation(200_000) { sum &+= machine.readReferenceTimer() ?? 0 }
        let counter = nanosPerOperation(200_000) { sum &+= machine.readCounter() ?? 0 }
        let clock = nanosPerOperation(200_000) { sum &+= machine.readRealTimeClock() ?? 0 }
        XCTAssertNotEqual(sum, 0)
        return (reference, counter, clock)
      }!
    }
    let small = try measure(cpus: 1, boots: 0)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, boots: 2_000)
    assertFlat("read the second reference", small: small.0, large: large.0)
    assertFlat("read a CPU's counter", small: small.1, large: large.1)
    assertFlat("read the real-time clock", small: small.2, large: large.2)
  }

  /// Section 5.2: one attempt at the entropy instruction costs the same on
  /// a machine of any size, whether it stores a word or finds the
  /// conditioner dry.
  func testEntropyInstructionDoesNotGrowWithMachineSize() throws {
    func measure(cpus: Int) throws -> (Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: cpus > 1 ? 1_024 : 0))
      return machine.run(cpu: cpus - 1) {
        var word: UInt64 = 0
        var sum: UInt64 = 0
        let stored = nanosPerOperation(50_000) {
          if machine.hardwareRandomSeedWord(into: &word) { sum &+= word | 1 }
        }
        XCTAssertNotEqual(sum, 0)
        XCTAssertTrue(
          machine.installEntropySource(HostedEntropySource(capacityWords: 1, refillTicksPerWord: .max)))
        _ = machine.hardwareRandomSeedWord(into: &word)
        let dry = nanosPerOperation(200_000) { _ = machine.hardwareRandomSeedWord(into: &word) }
        XCTAssertGreaterThan(machine.entropyUnderflowCount, 0)
        return (stored, dry)
      }!
    }
    let small = try measure(cpus: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount)
    assertFlat("entropy word stored", small: small.0, large: large.0)
    assertFlat("entropy attempt, dry", small: small.1, large: large.1)
  }

  /// A fill's cost is its draws, not the source's history: after millions
  /// of words the same eight-word fill costs what it cost at the start.
  func testEntropyFillCostDoesNotGrowWithHistory() {
    var source = BenchmarkEntropyWords()
    var health = HostedEntropyHealth()
    var words = InlineArray<8, UInt64>(repeating: 0)
    var failures = 0
    func fill() {
      if hostedFillEntropyWords(&words, from: &source, health: &health, draws: 8) != .filled {
        failures += 1
      }
    }
    let early = nanosPerOperation(2_000) { fill() }
    _ = nanosPerOperation(100_000) { fill() }
    let late = nanosPerOperation(2_000) { fill() }
    XCTAssertEqual(failures, 0)
    print("benchmark entropy fill of 8 words: early \(Int(early)) ns/op, after history \(Int(late)) ns/op")
    XCTAssertLessThan(late, early * 8 + 2_000, "a fill's cost grows with the source's history")
  }

  /// Section 5.2: a register access of the root of trust through a device
  /// mapping, which a kernel's transport makes one byte of a command at a
  /// time, costs the same however many devices the machine has mapped.
  func testRootOfTrustWindowAccessDoesNotGrowWithDeviceMappings() throws {
    final class Idle: HostedDeviceRegisters {
      func load(offset: UInt64, width: Int) -> UInt64 { 0 }
      func store(offset: UInt64, width: Int, value: UInt64) {}
    }
    func measure(mappings: Int) throws -> (Double, Double) {
      let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
      let idle = Idle()
      for _ in 1..<mappings { XCTAssertNotNil(machine.mapDeviceMemory(idle, byteCount: 0x1000)) }
      let mapping = try XCTUnwrap(
        machine.mapDeviceMemory(domain.rootOfTrust, byteCount: HostedTPM.registerBytes))
      var window = try XCTUnwrap(HostedTPMWindow(machine: machine, mapping: mapping))
      return machine.run(cpu: 0) {
        window.setAccess(2)
        var sum: UInt32 = 0
        let status = nanosPerOperation(200_000) { sum &+= window.status() }
        // A whole exchange of bytes: ready, a header's worth sent, abandoned.
        let bytes = nanosPerOperation(20_000) {
          window.setStatus(0x40)
          for byte in 0..<10 as Range<UInt8> { window.send(byte) }
        }
        XCTAssertNotEqual(sum, 0)
        return (status, bytes)
      }!
    }
    let small = try measure(mappings: 1)
    let large = try measure(mappings: HostedMachine.maximumDeviceMappings)
    assertFlat("TPM status through a mapping", small: small.0, large: large.0)
    assertFlat("TPM ready+ten bytes through a mapping", small: small.1, large: large.1)
  }

  /// Section 5.2: a command to the root of trust (a counter advanced and
  /// read, a measurement extended) costs the same however many indexes its
  /// non-volatile memory holds and however many commands came before.
  func testRootOfTrustCommandsDoNotGrowWithDefinedIndexes() throws {
    func big(_ value: UInt64, _ width: Int) -> [UInt8] {
      (0..<width).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * (width - 1 - $0))) }
    }
    func command(_ code: UInt64, _ handles: [UInt64], _ parameters: [UInt8]) -> [UInt8] {
      let body = handles.flatMap { big($0, 4) } + big(9, 4) + big(0x4000_0009, 4) + [0, 0, 0, 0, 0]
        + parameters
      return big(0x8002, 2) + big(UInt64(10 + body.count), 4) + big(code, 4) + body
    }
    func measure(indexes: Int) throws -> (Double, Double, Double) {
      let tpm = try XCTUnwrap(HostedResetDomain(reservedBytes: 0)).rootOfTrust
      func submit(_ bytes: [UInt8]) -> UInt64 {
        tpm.store(offset: 0x18, width: 1, value: 0x40)
        for byte in bytes { tpm.store(offset: 0x24, width: 1, value: UInt64(byte)) }
        tpm.store(offset: 0x18, width: 1, value: 0x20)
        var reply: UInt64 = 0
        var at = 0
        while tpm.load(offset: 0x18, width: 1) & 0x10 != 0 {
          let byte = tpm.load(offset: 0x24, width: 1)
          if (6..<10).contains(at) { reply = reply << 8 | byte }
          at += 1
        }
        // The response code above the response's length.
        return reply << 16 | UInt64(at)
      }
      tpm.store(offset: 0, width: 1, value: 0x02)
      let first: UInt64 = 0x0150_0000
      for index in 0..<indexes {
        let area = big(first + UInt64(index), 4) + big(0x000b, 2) + big(0x4204_0011, 4) + big(0, 2)
          + big(8, 2)
        let defined = submit(
          command(0x12a, [0x4000_000c], big(0, 2) + big(UInt64(area.count), 2) + area))
        XCTAssertEqual(defined >> 16, 0)
      }
      let last = first + UInt64(indexes - 1)
      let advance = command(0x134, [0x4000_000c, last], [])
      let read = command(0x14e, [last, last], big(8, 2) + big(0, 2))
      let extend = command(0x182, [10], big(1, 4) + big(0x000b, 2) + [UInt8](repeating: 7, count: 32))
      var failures: UInt64 = 0
      let advanced = nanosPerOperation(20_000) { failures += submit(advance) >> 16 }
      var sum: UInt64 = 0
      let reads = nanosPerOperation(20_000) { sum &+= submit(read) & 0xffff }
      let extended = nanosPerOperation(20_000) { failures += submit(extend) >> 16 }
      XCTAssertEqual(failures, 0)
      XCTAssertNotEqual(sum, 0)
      return (advanced, reads, extended)
    }
    let small = try measure(indexes: 1)
    let large = try measure(indexes: 600)
    assertFlat("advance a TPM counter", small: small.0, large: large.0)
    assertFlat("read a TPM counter", small: small.1, large: large.1)
    assertFlat("extend a PCR", small: small.2, large: large.2)
  }

  /// Section 5.2: unsealing (a policy of PCR values asserted on a session,
  /// then the sealed index read under it) and starting and ending a
  /// session cost the same however many indexes the TPM holds.
  func testUnsealingAndSessionsDoNotGrowWithDefinedIndexes() throws {
    func big(_ value: UInt64, _ width: Int) -> [UInt8] {
      (0..<width).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * (width - 1 - $0))) }
    }
    func plain(_ code: UInt64, _ handles: [UInt64], _ parameters: [UInt8]) -> [UInt8] {
      let body = handles.flatMap { big($0, 4) } + parameters
      return big(0x8001, 2) + big(UInt64(10 + body.count), 4) + big(code, 4) + body
    }
    func authorized(_ code: UInt64, _ handles: [UInt64], by session: UInt64, _ parameters: [UInt8])
      -> [UInt8]
    {
      // No nonce and no code; the session goes on.
      let area = big(session, 4) + [0, 0, session == 0x4000_0009 ? 0 : 1, 0, 0]
      let body = handles.flatMap { big($0, 4) } + big(UInt64(area.count), 4) + area + parameters
      return big(0x8002, 2) + big(UInt64(10 + body.count), 4) + big(code, 4) + body
    }
    func measure(indexes: Int) throws -> (Double, Double) {
      let tpm = try XCTUnwrap(HostedResetDomain(reservedBytes: 0)).rootOfTrust
      func submit(_ bytes: [UInt8]) -> [UInt8] {
        tpm.store(offset: 0x18, width: 1, value: 0x40)
        for byte in bytes { tpm.store(offset: 0x24, width: 1, value: UInt64(byte)) }
        tpm.store(offset: 0x18, width: 1, value: 0x20)
        var reply: [UInt8] = []
        while tpm.load(offset: 0x18, width: 1) & 0x10 != 0 {
          reply.append(UInt8(truncatingIfNeeded: tpm.load(offset: 0x24, width: 1)))
        }
        return reply
      }
      func failed(_ reply: [UInt8]) -> UInt64 {
        reply.count >= 10 ? reply[6..<10].reduce(0) { $0 << 8 | UInt64($1) } : 1
      }
      tpm.store(offset: 0, width: 1, value: 0x02)
      let measurement = [UInt8](repeating: 7, count: 32)
      XCTAssertEqual(
        failed(submit(authorized(0x182, [10], by: 0x4000_0009, big(1, 4) + big(0x000b, 2) + measurement))),
        0)
      let selection = big(1, 4) + big(0x000b, 2) + [3, 0, 4, 0]
      let nonce = [UInt8](repeating: 5, count: 16)
      let start =
        plain(
          0x176, [0x4000_0007, 0x4000_0007],
          big(16, 2) + nonce + big(0, 2) + [1] + big(0x0010, 2) + big(0x000b, 2))
      let started = submit(start)
      XCTAssertEqual(failed(started), 0)
      let session = started[10..<14].reduce(0) { $0 << 8 | UInt64($1) }
      let assert = plain(0x17f, [session], big(0, 2) + selection)
      XCTAssertEqual(failed(submit(assert)), 0)
      let policy = Array(submit(plain(0x189, [session], []))[12...])
      XCTAssertEqual(failed(submit(plain(0x180, [session], []))), 0)
      let first: UInt64 = 0x0150_0000
      for index in 0..<indexes {
        // Written by password, read under the policy.
        let area = big(first + UInt64(index), 4) + big(0x000b, 2) + big(0x4208_0004, 4)
          + big(UInt64(policy.count), 2) + policy + big(8, 2)
        XCTAssertEqual(
          failed(
            submit(
              authorized(
                0x12a, [0x4000_000c], by: 0x4000_0009,
                big(0, 2) + big(UInt64(area.count), 2) + area))), 0)
      }
      let last = first + UInt64(indexes - 1)
      XCTAssertEqual(
        failed(
          submit(
            authorized(
              0x137, [last, last], by: 0x4000_0009,
              big(8, 2) + [UInt8](repeating: 9, count: 8) + big(0, 2)))), 0)
      let read = authorized(0x14e, [last, last], by: session, big(8, 2) + big(0, 2))
      var failures: UInt64 = 0
      let unsealed = nanosPerOperation(20_000) {
        failures += failed(submit(assert))
        failures += failed(submit(read))
      }
      let sessions = nanosPerOperation(20_000) {
        let reply = submit(start)
        failures += failed(reply)
        failures += failed(submit(plain(0x165, [], Array(reply[10..<14]))))
      }
      XCTAssertEqual(failures, 0)
      return (unsealed, sessions)
    }
    let small = try measure(indexes: 1)
    let large = try measure(indexes: 600)
    assertFlat("unseal an index", small: small.0, large: large.0)
    assertFlat("start and end a session", small: small.1, large: large.1)
  }

  /// Section 23.7: what a guest kernel reads on its hot paths (a lock's
  /// spin, the clock, the scheduler's accounting) and the delivery point
  /// itself, on bare metal and under a hypervisor, on the smallest and the
  /// largest machine.
  func testParavirtualReadsDoNotGrowWithMachineSize() throws {
    func measure(cpus: Int, guest: Bool) throws -> (Double, Double, Double, Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: guest ? HostedMachine.maximumLineCount : 0))
      if guest { XCTAssertTrue(machine.installHypervisor(HostedHypervisor(signature: "Tarwin"))) }
      return machine.run(cpu: cpus - 1) {
        machine.enableStealTime()
        machine.restoreInterrupts(0)
        var sum: UInt64 = 0
        let poll = nanosPerOperation(200_000) { machine.pollInterrupts() }
        let stolen = nanosPerOperation(200_000) { sum &+= machine.stolenTicks() ?? 0 }
        let preempted = nanosPerOperation(200_000) { sum &+= machine.isPreempted(cpu: 0) == true ? 1 : 0 }
        let clock = nanosPerOperation(200_000) {
          sum &+= machine.readParavirtualClock()?.nanoseconds(atCounter: machine.counter()) ?? 0
        }
        XCTAssertTrue(guest ? sum > 0 : sum == 0)
        return (poll, stolen, preempted, clock)
      }!
    }
    let bare = try measure(cpus: 1, guest: false)
    let small = try measure(cpus: 1, guest: true)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, guest: true)
    assertFlat("poll, bare metal against under a hypervisor", small: bare.0, large: large.0)
    assertFlat("read stolen time", small: small.1, large: large.1)
    assertFlat("read another CPU's preempted flag", small: small.2, large: large.2)
    assertFlat("read the paravirtual clock", small: small.3, large: large.3)
  }

  /// A preemption and its end cost the same on any machine.
  func testPreemptAndScheduleDoNotGrowWithCPUCount() throws {
    func measure(cpus: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      XCTAssertTrue(machine.installHypervisor(HostedHypervisor(signature: "Tarwin")))
      return machine.run(cpu: cpus - 1) {
        machine.restoreInterrupts(0)
        return nanosPerOperation(50_000) {
          machine.hypervisorPreempt(cpu: cpus - 1)
          machine.hypervisorSchedule(cpu: cpus - 1)
          machine.pollInterrupts()
        }
      }!
    }
    assertFlat("preempt+schedule+poll", small: try measure(cpus: 1), large: try measure(cpus: HostedMachine.maximumCPUCount))
  }

  /// A configuration access, a device register access and a message cost
  /// the same in a hierarchy of one card and in one of well over a
  /// thousand functions behind switches, and so does pulling a card out
  /// and putting one in.
  func testPCIExpressAccessesDoNotGrowWithTheHierarchy() throws {
    func measure(rootPorts: Int, switchPorts: Int, functions: Int) throws -> [Double] {
      let kernel = try PCIKernel(lastBus: 255)
      let machine = kernel.machine
      let bridge = kernel.bridge
      let perRoot = max(switchPorts, 1)
      var roots: [HostedPCIFunction] = []
      var slots: [HostedPCIFunction] = []
      var cards: [[HostedPCIFunction]] = []
      for root in 0..<rootPorts {
        let port = try XCTUnwrap(bridge.addRootPort(device: UInt8(root)))
        roots.append(port)
        let down =
          switchPorts == 0
          ? [port] : try XCTUnwrap(bridge.insertSwitch(below: port, downstreamPorts: switchPorts))
        for slot in down {
          slots.append(slot)
          cards.append(
            try (0..<functions).map {
              try XCTUnwrap(
                bridge.insert(pciCard(PCICard(), table: 8), below: slot, function: UInt8($0)))
            })
        }
      }
      kernel.settle()
      let endpoint = try XCTUnwrap(cards.last?.last)
      let vector = try XCTUnwrap(
        machine.allocateMessageVectors(slot: try XCTUnwrap(endpoint.messageSlot), count: 1, target: 0)
      )[0]
      machine.setInterruptHandler { interrupt in
        if case .line(let line) = interrupt.source {
          _ = machine.completeLine(line, sequence: interrupt.sequence)
        }
      }
      return try XCTUnwrap(
        machine.run(cpu: 0) { () -> [Double] in
          machine.restoreInterrupts(0)
          XCTAssertEqual(
            kernel.enumerate().count,
            rootPorts * (switchPorts == 0 ? 1 : 2 + switchPorts) + slots.count * functions)
          // A megabyte for each slot; every port passes what is below it.
          let megabyte: UInt64 = 1 << 20
          for (index, port) in roots.enumerated() {
            let base = 0x8000_0000 + UInt64(index * perRoot) * megabyte
            kernel.open(port.address!, base: base, megabytes: UInt64(perRoot))
            if switchPorts != 0 {
              let below = slots[index * perRoot].address!
              kernel.open(
                HostedPCIAddress(bus: below.bus - 1, device: 0, function: 0), base: base,
                megabytes: UInt64(perRoot))
            }
          }
          for (index, slot) in slots.enumerated() {
            let base = 0x8000_0000 + UInt64(index) * megabyte
            if switchPorts != 0 { kernel.open(slot.address!, base: base, megabytes: 1) }
            for (function, card) in cards[index].enumerated() {
              let registers = base + UInt64(function) * 0x4000
              kernel.write(card.address!, 0x10, UInt32(registers))
              kernel.write(card.address!, 0x14, UInt32(registers + 0x2000))
              kernel.write(card.address!, 0x04, 0x06, width: 2)
            }
          }
          let address = endpoint.address!
          let registers = UInt64(kernel.read(address, 0x10))
          kernel.store(registers + 0x2000, HostedPCIHostBridge.messageAddress, width: 8)
          kernel.store(registers + 0x2008, UInt64(vector))
          kernel.store(registers + 0x200C, 0)
          kernel.write(address, 0x72, 0x8000, width: 2)
          kernel.store(registers + 0x40, 41)
          XCTAssertEqual(kernel.load(registers + 0x40), 41)
          XCTAssertEqual(endpoint.signalMessage(0), .sent)

          var sum: UInt64 = 0
          let configuration = nanosPerOperation(50_000) {
            sum &+= UInt64(kernel.read(address, 0))
          }
          let memory = nanosPerOperation(50_000) { sum &+= kernel.load(registers + 0x40) }
          let message = nanosPerOperation(50_000) {
            endpoint.signalMessage(0)
            machine.pollInterrupts()
          }
          let unclaimed = nanosPerOperation(50_000) { sum &+= kernel.load(0xBFFF_0000) }
          // A card out of the first slot and a new one in: the slot is
          // the first so that everything after it stays where it is.
          let slot = slots[0]
          let description = pciCard(PCICard(), table: 8)
          let hotPlug = nanosPerOperation(2_000) {
            bridge.remove(below: slot)
            _ = bridge.insert(description, below: slot)
          }
          XCTAssertNotEqual(sum, 0)
          return [configuration, memory, message, unclaimed, hotPlug]
        })
    }
    let small = try measure(rootPorts: 1, switchPorts: 0, functions: 1)
    let large = try measure(rootPorts: 7, switchPorts: 32, functions: 8)
    assertFlat("PCI configuration read", small: small[0], large: large[0])
    assertFlat("PCI device register read", small: small[1], large: large[1])
    assertFlat("PCI message signalled and delivered", small: small[2], large: large[2])
    assertFlat("PCI read nothing claims", small: small[3], large: large[3])
    assertFlat("PCI card removed and inserted", small: small[4], large: large[4])
  }

  /// Section 28.4 rule 2: an operation on the firmware error store (a
  /// record replaced, read, named, cleared and written again) costs the
  /// same however many records the store holds.
  func testFirmwareErrorStoreOperationsDoNotGrowWithRecordsHeld() throws {
    func measure(records: Int) throws -> [Double] {
      let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
      let store = try XCTUnwrap(
        domain.installErrorStore(
          HostedErrorStoreConfiguration(capacityBytes: 64 << 20, operationMicroseconds: 0)))
      for identifier in 1...records { XCTAssertTrue(store.deposit(errorRecord(UInt64(identifier)))) }
      let machine = try XCTUnwrap(
        HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
      let kernel = try XCTUnwrap(
        ErrorStoreKernel(try XCTUnwrap(HostedErrorStoreAccess(machine: machine))))
      let last = UInt64(records)
      return machine.run(cpu: 0) {
        kernel.place(errorRecord(last, fill: 7))
        var failures = 0
        let replaced = nanosPerOperation(1_000) {
          if !kernel.start(0x0, offset: 0) || kernel.finish() != .done { failures += 1 }
        }
        let read = nanosPerOperation(1_000) { if kernel.read(last) != .done { failures += 1 } }
        let named = nanosPerOperation(4_000) { if kernel.nextIdentifier == nil { failures += 1 } }
        let cycled = nanosPerOperation(500) {
          if kernel.clear(last) != .done { failures += 1 }
          if !kernel.start(0x0, offset: 0) || kernel.finish() != .done { failures += 1 }
        }
        XCTAssertEqual(failures, 0)
        return [replaced, read, named, cycled]
      }!
    }
    let small = try measure(records: 4)
    let large = try measure(records: 20_000)
    assertFlat("error store record replaced", small: small[0], large: large[0])
    assertFlat("error store record read", small: small[1], large: large[1])
    assertFlat("error store record named", small: small[2], large: large[2])
    assertFlat("error store record cleared and written", small: small[3], large: large[3])
  }

  /// Section 5.2 (the secure element's monotonic counters and sealed
  /// storage): a counter raised, a slot unsealed, and a slot erased and
  /// sealed again cost the same however many counters and sealed slots
  /// the part holds.
  func testSecureElementCommandsDoNotGrowWithWhatThePartHolds() throws {
    func measure(held: Int) throws -> [Double] {
      let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
      XCTAssertNotNil(
        domain.installSecureElement(
          HostedSecureElementConfiguration(
            counterCount: held, slotCount: held, slotBytes: 64, operationMicroseconds: 0,
            writeMicroseconds: 0)))
      let machine = try XCTUnwrap(
        HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
      let kernel = SecureElementKernel(
        mailbox: try XCTUnwrap(HostedSecureElementMailbox(machine: machine)))
      let chain = try XCTUnwrap(kernel.chain)
      let bytes = [UInt8](repeating: 0x5A, count: 64)
      for slot in 0..<held {
        XCTAssertEqual(kernel.seal(UInt32(slot), to: [chain], bytes), .done)
        XCTAssertEqual(kernel.advance(UInt32(slot), to: UInt64(slot) + 1), .done)
      }
      let last = UInt32(held - 1)
      let index = SecureElementKernel.word(last)
      return machine.run(cpu: 0) {
        var failures = 0
        let counted = nanosPerOperation(2_000) {
          if kernel.status(.incrementCounter, index) != .done { failures += 1 }
        }
        let unsealed = nanosPerOperation(2_000) {
          if kernel.unseal(last)?.body.count != bytes.count { failures += 1 }
        }
        let cycled = nanosPerOperation(1_000) {
          if kernel.status(.erase, index) != .done { failures += 1 }
          if kernel.seal(last, to: [chain], bytes) != .done { failures += 1 }
        }
        XCTAssertEqual(failures, 0)
        return [counted, unsealed, cycled]
      }!
    }
    let small = try measure(held: 4)
    let large = try measure(held: HostedSecureElement.maximumSlots)
    assertFlat("secure element counter raised", small: small[0], large: large[0])
    assertFlat("secure element slot unsealed", small: small[1], large: large[1])
    assertFlat("secure element slot erased and sealed", small: small[2], large: large[2])
  }

  /// Section 4.2 (UEFI runtime services): reading, replacing, naming the
  /// next of, and creating and deleting a firmware variable cost the same
  /// however many variables the store holds, at run time with as many
  /// variables again that only the boot loader sees.
  func testFirmwareVariableServicesDoNotGrowWithVariablesHeld() throws {
    func measure(variables: Int) throws -> [Double] {
      let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
      let services = try XCTUnwrap(
        domain.installRuntimeServices(
          HostedRuntimeServicesConfiguration(
            nonVolatileBytes: 32 << 20, volatileBytes: 32 << 20, nonVolatileWriteMicroseconds: 0)))
      let machine = try XCTUnwrap(
        HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
      let firmware = try XCTUnwrap(HostedRuntimeServicesAccess(machine: machine))
      let durable: HostedVariableAttributes = [.nonVolatile, .bootServiceAccess, .runtimeAccess]
      let keys = (0..<variables).map { HostedVariableKey("Variable\($0)") }
      return machine.run(cpu: 0) {
        var failures = 0
        for (number, key) in keys.enumerated() {
          if firmware.set(key, durable, [UInt8](repeating: 1, count: 64)) != .success { failures += 1 }
          let hidden = HostedVariableKey("Loader\(number)")
          if firmware.set(hidden, [.nonVolatile, .bootServiceAccess], [2]) != .success { failures += 1 }
        }
        services.exitBootServices()
        let last = keys[variables - 1]
        let before = keys[variables - 2]
        let extra = HostedVariableKey("Extra")
        var buffer = [UInt8](repeating: 0, count: 64)
        let read = nanosPerOperation(4_000) {
          let result = buffer.withUnsafeMutableBytes { firmware.getVariable(last, into: $0) }
          if result.status != .success { failures += 1 }
        }
        let replaced = nanosPerOperation(4_000) {
          if firmware.set(last, durable, buffer) != .success { failures += 1 }
        }
        let named = nanosPerOperation(4_000) {
          if firmware.nextVariable(after: before).key != last { failures += 1 }
        }
        let cycled = nanosPerOperation(2_000) {
          if firmware.set(extra, durable, buffer) != .success { failures += 1 }
          if firmware.set(extra, durable, []) != .success { failures += 1 }
        }
        let asked = nanosPerOperation(4_000) {
          if firmware.queryVariableInfo(durable).status != .success { failures += 1 }
        }
        XCTAssertEqual(failures, 0)
        return [read, replaced, named, cycled, asked]
      }!
    }
    let small = try measure(variables: 8)
    let large = try measure(variables: 20_000)
    assertFlat("firmware variable read", small: small[0], large: large[0])
    assertFlat("firmware variable replaced", small: small[1], large: large[1])
    assertFlat("firmware variable named", small: small[2], large: large[2])
    assertFlat("firmware variable created and deleted", small: small[3], large: large[3])
    assertFlat("firmware variable store queried", small: small[4], large: large[4])
  }

  /// Sections 5.2 and 19.1: writing the firmware tree costs the same for
  /// each CPU, idle state, operating point and device it describes however
  /// many of them the machine has.
  func testFirmwareTreeCostPerItemDoesNotGrowWithTheMachine() throws {
    func measure(cpus: Int, devices: Int) throws -> (perCPU: Double, perDevice: Double) {
      let machine = try XCTUnwrap(
        HostedMachine(cpuCount: cpus, lineCount: 64, counter: .manual(start: 0)))
      let clusters = cpus / 4
      for cluster in 0..<clusters {
        var states = [HostedIdleState.architectural]
        for depth in 1...7 {
          let latency = UInt64(depth * 10_000 + cluster)
          states.append(
            try XCTUnwrap(
              HostedIdleState(
                entryLatency: latency, wakeLatency: latency * 2, minResidency: latency * 10,
                localTimerStops: depth > 3, losesContext: depth > 5)))
        }
        XCTAssertTrue(machine.installIdleStates(states, cpus: cluster * 4..<cluster * 4 + 4))
      }
      var descriptions: [HostedClusterDescription] = []
      descriptions.reserveCapacity(clusters)
      for cluster in 0..<clusters {
        var points: [HostedOperatingPoint] = []
        points.reserveCapacity(16)
        for step in 1...16 {
          points.append(
            try XCTUnwrap(
              HostedOperatingPoint(
                hz: UInt64(step) * 200_000_000, capacity: UInt32(step * 64),
                powerMicrowatts: UInt32(step * step * 10_000))))
        }
        descriptions.append(
          HostedClusterDescription(
            cpus: cluster * 4..<cluster * 4 + 4, points: points, transitionLatency: 50_000))
      }
      XCTAssertTrue(machine.installClusters(descriptions))
      let memory = try XCTUnwrap(HostedFirmwareRange(base: 0x1_0000_0000, byteCount: 1 << 32))
      func board(_ count: Int) throws -> HostedFirmwareDescription {
        HostedFirmwareDescription(
          memory: [memory],
          devices: try (0..<count).map { index in
            HostedFirmwareDevice(
              name: "device", compatible: ["tessera,hosted-device"],
              registers: try XCTUnwrap(
                HostedFirmwareRange(base: 0x1000_0000 + UInt64(index) << 12, byteCount: 0x1000)),
              line: index % 64)
          })
      }
      let bare = try board(0)
      let full = try board(devices)
      var failures = 0
      let withoutDevices = nanosPerOperation(3) { if machine.firmwareTree(bare) == nil { failures += 1 } }
      let withDevices = nanosPerOperation(3) { if machine.firmwareTree(full) == nil { failures += 1 } }
      XCTAssertEqual(failures, 0)
      return (withoutDevices / Double(cpus), max(0, withDevices - withoutDevices) / Double(devices))
    }
    let small = try measure(cpus: 8, devices: 64)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, devices: 8_192)
    assertFlat("firmware tree, per CPU", small: small.perCPU, large: large.perCPU)
    assertFlat("firmware tree, per device", small: small.perDevice, large: large.perDevice)
  }

  /// Section 5.2: writing the ACPI tables costs the same for each CPU and
  /// each device they describe however many of them the machine has.
  func testACPITableCostPerItemDoesNotGrowWithTheMachine() throws {
    func measure(cpus: Int, devices: Int) throws -> (perCPU: Double, perDevice: Double) {
      let machine = try XCTUnwrap(
        HostedMachine(cpuCount: cpus, lineCount: 64, counter: .manual(start: 0)))
      let clusters = cpus / 4
      for cluster in 0..<clusters {
        var states = [HostedIdleState.architectural]
        for depth in 1...7 {
          let latency = UInt64(depth * 10_000 + cluster)
          states.append(
            try XCTUnwrap(
              HostedIdleState(
                entryLatency: latency, wakeLatency: latency * 2, minResidency: latency * 10,
                localTimerStops: depth > 3, losesContext: depth > 5)))
        }
        XCTAssertTrue(machine.installIdleStates(states, cpus: cluster * 4..<cluster * 4 + 4))
      }
      XCTAssertTrue(machine.installCores(threadsPerCore: 2))
      XCTAssertTrue(
        machine.installClusters(
          try (0..<clusters).map { cluster in
            HostedClusterDescription(
              cpus: cluster * 4..<cluster * 4 + 4,
              points: [
                try XCTUnwrap(
                  HostedOperatingPoint(
                    hz: 1_000_000_000, capacity: UInt32(64 + cluster % 4), powerMicrowatts: 10_000))
              ], transitionLatency: 50_000)
          }))
      let memory = try XCTUnwrap(HostedFirmwareRange(base: 0x1_0000_0000, byteCount: 1 << 32))
      let reserved = try XCTUnwrap(HostedFirmwareRange(base: 0x1_0000_0000, byteCount: 256 << 20))
      func board(_ count: Int) throws -> HostedFirmwareDescription {
        HostedFirmwareDescription(
          memory: [memory], reserved: [reserved],
          devices: try (0..<count).map { index in
            HostedFirmwareDevice(
              name: "device", compatible: ["tessera,hosted-device"],
              registers: try XCTUnwrap(
                HostedFirmwareRange(base: 0x1000_0000 + UInt64(index) << 12, byteCount: 0x1000)),
              line: index % 64)
          })
      }
      let bare = try board(0)
      let full = try board(devices)
      var failures = 0
      let withoutDevices = nanosPerOperation(3) {
        if machine.acpiTables(bare, at: reserved.base) == nil { failures += 1 }
      }
      let withDevices = nanosPerOperation(3) {
        if machine.acpiTables(full, at: reserved.base) == nil { failures += 1 }
      }
      XCTAssertEqual(failures, 0)
      return (withoutDevices / Double(cpus), max(0, withDevices - withoutDevices) / Double(devices))
    }
    let small = try measure(cpus: 8, devices: 64)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, devices: 8_192)
    assertFlat("ACPI tables, per CPU", small: small.perCPU, large: large.perCPU)
    assertFlat("ACPI tables, per device", small: small.perDevice, large: large.perDevice)
  }

  /// Finding an address's node and charging an access to it are a search
  /// of the sorted ranges: they do not grow with the nodes or with how
  /// many pieces their memory is in.
  func testMemoryNodeLookupAndAccessDoNotGrowWithNodesOrRanges() throws {
    func measure(nodes: Int, rangesPerNode: Int) throws -> (lookup: Double, touch: Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: nodes, lineCount: 0))
      // Ranges of a megabyte, the nodes' interleaved, a megabyte apart.
      let total = nodes * rangesPerNode
      let topology = try XCTUnwrap(
        HostedMemoryNodeTopology(
          nodes: try (0..<nodes).map { node in
            HostedMemoryNode(
              cpus: [node],
              memory: try (0..<rangesPerNode).map { piece in
                try XCTUnwrap(
                  HostedFirmwareRange(
                    base: UInt64(piece * nodes + node) << 21 + 1 << 32, byteCount: 1 << 20))
              })
          }))
      XCTAssertTrue(machine.installMemoryNodes(topology))
      var misses = 0
      var next = 0
      let lookup = nanosPerOperation(200_000) {
        next = (next &+ 7919) % total
        if machine.memoryNode(ofAddress: UInt64(next) << 21 + 1 << 32) != next % nodes { misses += 1 }
      }
      let touch = machine.run(cpu: nodes - 1) {
        nanosPerOperation(200_000) {
          next = (next &+ 7919) % total
          if machine.touchMemory(at: UInt64(next) << 21 + 1 << 32) == nil { misses += 1 }
        }
      }!
      XCTAssertEqual(misses, 0)
      // Every access was charged, to one node or another.
      let counts = try XCTUnwrap(machine.memoryAccessCounts(cpu: nodes - 1))
      XCTAssertGreaterThan(counts.local, 0)
      XCTAssertGreaterThanOrEqual(counts.remote, counts.local)
      return (lookup, touch)
    }
    let small = try measure(nodes: 2, rangesPerNode: 1)
    let large = try measure(
      nodes: HostedMemoryNodeTopology.maximumNodeCount, rangesPerNode: 4_096)
    assertFlat("memory node of an address", small: small.lookup, large: large.lookup)
    assertFlat("memory access charged to its node", small: small.touch, large: large.touch)
  }

  /// Section 6.7 (bringing up CPUs): a start request seen through to the
  /// CPU's arrival and its going off again, and firmware's answer about a
  /// CPU's state, cost the same however many CPUs the machine has and
  /// however many entry points the kernel declared.
  func testCPUStartDoesNotGrowWithCPUsOrDeclaredEntries() throws {
    func measure(cpus: Int, entries: Int) throws -> [Double] {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      XCTAssertTrue(machine.installStartFirmware(HostedCPUStartFirmware()))
      for index in 0..<entries {
        XCTAssertTrue(machine.declareSecondaryEntry(at: UInt64(index) * 4) { _ in })
      }
      let last = cpus - 1
      let entry = UInt64(entries - 1) * 4
      let result: [Double] = machine.run(cpu: 0) {
        var failures = 0
        let started = nanosPerOperation(200) {
          if machine.startCPU(last, entry: entry, context: 0) != .success { failures += 1 }
          while machine.cpuPowerState(last) != .off { hostedSpinPause() }
        }
        let asked = nanosPerOperation(100_000) {
          if machine.cpuPowerState(last) != .off { failures += 1 }
        }
        XCTAssertEqual(failures, 0)
        return [started, asked]
      }!
      XCTAssertEqual(machine.cpuStartCount(cpu: last), 1_000)
      machine.joinStartedCPUs()
      return result
    }
    let small = try measure(cpus: 2, entries: 4)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, entries: 8_192)
    // A start is a host thread made and ended, which the host's load moves
    // by more than the sizes do.
    print("benchmark CPU started and off again: small \(Int(small[0])) ns/op, large \(Int(large[0])) ns/op")
    XCTAssertLessThan(large[0], small[0] * 8 + 200_000, "CPU start grows with size")
    assertFlat("CPU power state asked", small: small[1], large: large[1])
  }

  /// Section 17.1 (the second reference): a read of the event timer's main
  /// counter and of its capabilities cost the same however many comparators
  /// the block has and however long the counter has run.
  func testEventTimerReadsDoNotGrowWithComparatorsOrTheCount() throws {
    func measure(comparators: Int, start: UInt64) throws -> [Double] {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
      let hardware = try XCTUnwrap(
        HostedEventTimerHardware(comparators: comparators, runningAtBoot: true))
      let timer = HostedEventTimer(machine: machine, hardware: hardware)
      let base: UInt64 = 0xFED0_0000
      let placed = try XCTUnwrap(HostedACPIEventTimer(timer: timer, base: base))
      var bus = try XCTUnwrap(HostedPlatformTimerBus(machine: machine, eventTimer: placed))
      XCTAssertTrue(machine.advanceCounter(by: start))
      let result: [Double] = machine.run(cpu: 0) {
        var misses = 0
        var last: UInt32 = 0
        let counted = nanosPerOperation(200_000) {
          guard let low = bus.register32(base + 0xF0) else { return misses += 1 }
          last = low
        }
        let stated = nanosPerOperation(200_000) {
          if bus.register32(base + 4) != hardware.periodFemtoseconds { misses += 1 }
        }
        let written = nanosPerOperation(200_000) {
          if !bus.setRegister32(base + 0x108 + 0x20 * UInt64(comparators - 1), last) { misses += 1 }
        }
        XCTAssertEqual(misses, 0)
        return [counted, stated, written]
      }!
      XCTAssertEqual(timer.comparator(comparators - 1), timer.count & 0xFFFF_FFFF)
      return result
    }
    let small = try measure(comparators: 1, start: 1_000)
    let large = try measure(comparators: 24, start: 1 << 62)
    assertFlat("event timer main counter read", small: small[0], large: large[0])
    assertFlat("event timer capabilities read", small: small[1], large: large[1])
    assertFlat("event timer comparator written", small: small[2], large: large[2])
  }
}
