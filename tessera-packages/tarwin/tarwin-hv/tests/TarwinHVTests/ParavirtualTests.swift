import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func withRecord<R>(_ body: (UnsafeMutableRawPointer) throws -> R) rethrows -> R {
  let page = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
  defer { page.deallocate() }
  page.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  return try body(page)
}

@Test func paravirtualClockTracksTheGuestTscAtEveryFrequency() throws {
  for hz: UInt64 in [1_000_000, 24_000_000, 999_999_999, 1_000_000_000, 2_400_000_000,
    3_579_545_123, 5_000_000_000, 60_000_000_000]
  {
    let clock = try #require(
      ParavirtualClock(guestTscHz: hz, tscTimestamp: 1_000, systemTime: 77, stable: true))
    #expect(clock.nanoseconds(atGuestTsc: 1_000) == 77)
    // One hour of ticks reads as one hour of nanoseconds, within the 32-bit
    // multiplier's precision (well under a part per million).
    let hour = clock.nanoseconds(atGuestTsc: 1_000 + hz * 3_600) - 77
    let exact: UInt64 = 3_600_000_000_000
    #expect(hour <= exact && exact - hour < exact / 1_000_000)
    // Time never runs backwards as the counter advances.
    var last: UInt64 = 0
    for tick in stride(from: UInt64(1_000), to: 1_000 + hz, by: Int(hz / 97 + 1)) {
      let now = clock.nanoseconds(atGuestTsc: tick)
      #expect(now >= last)
      last = now
    }
  }
  #expect(ParavirtualClock(guestTscHz: 0, tscTimestamp: 0, systemTime: 0, stable: true) == nil)
}

@Test func guestReadsExactlyTheClockTheHostPublishedAndRetriesMidUpdate() throws {
  try withRecord { record in
    #expect(ParavirtualClock.read(record, barrier: {}) == nil)  // never published
    let first = try #require(
      ParavirtualClock(guestTscHz: 2_400_000_000, tscTimestamp: 5, systemTime: 9, stable: true))
    first.publish(to: record, barrier: {})
    #expect(ParavirtualClock.read(record, barrier: {}) == first)

    let second = try #require(
      ParavirtualClock(guestTscHz: 3_000_000_000, tscTimestamp: 50, systemTime: 90, stable: false))
    var sawStableMidUpdate = false
    second.publish(
      to: record,
      barrier: {
        // Another guest CPU reading during the update must not get a value.
        if ParavirtualClock.read(record, barrier: {}) != nil { sawStableMidUpdate = true }
      })
    #expect(!sawStableMidUpdate)
    #expect(ParavirtualClock.read(record, barrier: {}) == second)

    // A host update landing inside the guest's read is detected.
    var raced = false
    let torn = ParavirtualClock.read(
      record,
      barrier: {
        if !raced {
          raced = true
          first.publish(to: record, barrier: {})
        }
      })
    #expect(torn == nil)
  }
}

@Test func stealTimeCountsOnlyRunnableWaiting() {
  var account = StealTimeAccount()
  account.scheduled(at: 100)
  account.descheduled(at: 200, runnable: true)  // preempted
  #expect(account.preempted)
  account.scheduled(at: 260)
  #expect(account.stolen == 60 && !account.preempted)

  account.descheduled(at: 300, runnable: false)  // guest idle: not stolen
  #expect(!account.preempted)
  account.becameRunnable(at: 500)  // interrupt arrived, waits for a CPU
  account.becameRunnable(at: 520)  // a second wake does not restart the wait
  account.scheduled(at: 530)
  #expect(account.stolen == 90)

  account.descheduled(at: 600, runnable: false)
  account.scheduled(at: 900)  // woke and ran at once
  #expect(account.stolen == 90)
}

@Test func everyStealTimeFormatRoundTripsThroughTheGuestReader() {
  var account = StealTimeAccount()
  account.descheduled(at: 10, runnable: true)
  for format in [StealTimeFormat.x64, .arm, .sbi] {
    withRecord { record in
      #expect(account.publish(to: record, format: format, barrier: {}))
      let waiting = StealTimeAccount.read(record, format: format, barrier: {})
      #expect(waiting?.stolen == 0)
      // The Arm record has no preempted byte.
      #expect(waiting?.preempted == (format != .arm))

      var ran = account
      ran.scheduled(at: 1_234)
      var midUpdate = false
      #expect(
        ran.publish(
          to: record, format: format,
          barrier: {
            if StealTimeAccount.read(record, format: format, barrier: {}) != nil {
              midUpdate = true
            }
          }))
      #expect(!midUpdate)
      let after = StealTimeAccount.read(record, format: format, barrier: {})
      #expect(after?.stolen == 1_224 && after?.preempted == false)
    }
  }
}

@Test func stealTimeRecordWithGuestSetReservedFieldsIsNotWritten() {
  let account = StealTimeAccount()
  withRecord { record in
    record.storeBytes(of: 1, toByteOffset: 4, as: UInt32.self)
    #expect(!account.publish(to: record, format: .sbi, barrier: {}))
    #expect(!account.publish(to: record, format: .arm, barrier: {}))
    #expect(record.load(fromByteOffset: 8, as: UInt64.self) == 0)
  }
}

@Test func guestChargesThreadsOnlyForTimeTheyRan() {
  var clock = StealTimeClock()
  let a = clock.ran(elapsed: 1_000, stolen: 300)
  let b = clock.ran(elapsed: 1_000, stolen: 300)
  // More was stolen than the tick covers: the excess is charged to the next.
  let c = clock.ran(elapsed: 100, stolen: 550)
  let d = clock.ran(elapsed: 400, stolen: 550)
  #expect(a == 700 && b == 1_000 && c == 0 && d == 250)
}

@Test func kickBeforeHaltIsNotLost() {
  var kick = ParavirtualKick()
  let idle = kick.shouldHalt()
  let firstKick = kick.kick()
  let secondKick = kick.kick()  // already pending: no second wake needed
  let afterKick = kick.shouldHalt()  // consumed instead of sleeping
  let again = kick.shouldHalt()
  #expect(idle && firstKick && !secondKick && !afterKick && again)
}

@Test func x64ParavirtualCallsAreKernelHandledAndOthersReachTheVMM() {
  #expect(x64ParavirtualCall(rax: 5, rbx: 0, rcx: 3, cpuCount: 4) == .kick(cpu: 3))
  #expect(x64ParavirtualCall(rax: 11, rbx: 2, rcx: 0, cpuCount: 4) == .yield(cpu: 2))
  #expect(
    x64ParavirtualCall(rax: 5, rbx: 0, rcx: 4, cpuCount: 4)
      == .complete(ParavirtualABI.x64NoSys, 0))
  #expect(x64ParavirtualCall(rax: 0x1234, rbx: 0, rcx: 0, cpuCount: 4) == .forward)

  #expect(
    x64ParavirtualWrite(msr: 0x4b56_4d03, value: 0x1_0040 | 1, physicalBits: 40)
      == .stealTime(address: 0x1_0040))
  #expect(
    x64ParavirtualWrite(msr: 0x4b56_4d03, value: 0x1_0040, physicalBits: 40)
      == .stealTime(address: nil))
  #expect(x64ParavirtualWrite(msr: 0x4b56_4d03, value: 0x1_0021, physicalBits: 40) == nil)
  #expect(
    x64ParavirtualWrite(msr: 0x4b56_4d01, value: 0x2000 | 1, physicalBits: 40)
      == .clock(address: 0x2000))
  // A record crossing its page, or above the guest's address width.
  #expect(x64ParavirtualWrite(msr: 0x4b56_4d01, value: 0x2ff0 | 1, physicalBits: 40) == nil)
  #expect(x64ParavirtualWrite(msr: 0x4b56_4d01, value: 1 << 41 | 1, physicalBits: 40) == nil)
  #expect(x64ParavirtualWrite(msr: 0x10, value: 1, physicalBits: 40) == nil)
}

@Test func armParavirtualCallsFollowSMCCC() {
  #expect(armParavirtualCall(x0: 0x8000_0000, x1: 0, cpuCount: 2) == .complete(0x1_0001, 0))
  #expect(armParavirtualCall(x0: 0x8000_0001, x1: 0xc500_0020, cpuCount: 2) == .complete(0, 0))
  #expect(
    armParavirtualCall(x0: 0x8000_0001, x1: 0xc500_0099, cpuCount: 2)
      == .complete(ParavirtualABI.smcccNotSupported, 0))
  #expect(armParavirtualCall(x0: 0xc500_0020, x1: 0xc500_0021, cpuCount: 2) == .complete(0, 0))
  #expect(armParavirtualCall(x0: 0xc500_0021, x1: 0, cpuCount: 2) == .stealTimeAddress)
  #expect(armParavirtualCall(x0: 0xc600_0010, x1: 1, cpuCount: 2) == .kick(cpu: 1))
  #expect(armParavirtualCall(x0: 0xc600_0011, x1: 0, cpuCount: 2) == .yield(cpu: 0))
  #expect(
    armParavirtualCall(x0: 0xc600_0011, x1: 2, cpuCount: 2)
      == .complete(ParavirtualABI.smcccNotSupported, 0))
  // PSCI and everything else belongs to the VMM.
  #expect(armParavirtualCall(x0: 0x8400_0003, x1: 0, cpuCount: 2) == .forward)
  #expect(armVendorIdentity(x0: 0x8600_ff01) != nil)
  #expect(armVendorIdentity(x0: 0x8400_0000) == nil)
}

@Test func sbiStealTimeRegistrationValidatesItsSharedMemory() {
  func call(_ a0: UInt64, _ a1: UInt64 = 0, flags: UInt64 = 0, fid: UInt64 = 0)
    -> ParavirtualAction
  {
    rvParavirtualCall(
      a7: 0x53_5441, a6: fid, a0: a0, a1: a1, a2: flags, cpuCount: 2, physicalBits: 41)
  }
  #expect(call(0x8000_1000) == .stealTime(address: 0x8000_1000, result: 0))
  #expect(call(.max, .max) == .stealTime(address: nil, result: 0))
  #expect(call(0x8000_1008) == .complete(ParavirtualABI.sbiInvalidParameter, 0))
  #expect(call(0x8000_1000, flags: 1) == .complete(ParavirtualABI.sbiInvalidParameter, 0))
  #expect(call(1 << 50) == .complete(ParavirtualABI.sbiInvalidParameter, 0))
  #expect(call(0x8000_1000, fid: 1) == .complete(ParavirtualABI.sbiNotSupported, 0))
  #expect(
    rvParavirtualCall(
      a7: ParavirtualABI.sbiTarwin, a6: 1, a0: 1, a1: 0, a2: 0, cpuCount: 2, physicalBits: 41)
      == .yield(cpu: 1))
  // The base, timer and every other extension are the VMM's.
  #expect(
    rvParavirtualCall(a7: 0x10, a6: 0, a0: 0, a1: 0, a2: 0, cpuCount: 2, physicalBits: 41)
      == .forward)
}

@Test func tarwinGuestDetectsTarwinHostThroughTheLeavesTheHostServes() throws {
  // Guest detection run against the host's own CPUID answers.
  let presence = try #require(
    HypervisorPresence.x64 { leaf in
      if leaf == 1 { return (0, 0, 1 << 31, 0) }
      return X64HypervisorLeaves.cpuid(leaf: leaf) ?? (0, 0, 0, 0)
    })
  #expect(presence.tarwin && presence.clock && presence.stealTime && presence.kick)
  #expect(presence.yield && presence.featureBase == X64HypervisorLeaves.compatibleBase)

  // Bare metal: the hypervisor bit is clear, whatever the leaves hold.
  #expect(HypervisorPresence.x64 { _ in (0x4000_0001, 1, 2, 3) } == nil)

  // A foreign hypervisor exposing the same paravirtual interface at the base.
  let foreign = try #require(
    HypervisorPresence.x64 { leaf in
      switch leaf {
      case 1: return (0, 0, 1 << 31, 0)
      case 0x4000_0000: return (0x4000_0001, 0x4b4d_564b, 0x564b_4d56, 0x4d)
      case 0x4000_0001: return (1 << 5, 0, 0, 0)
      default: return (0, 0, 0, 0)
      }
    })
  #expect(!foreign.tarwin && foreign.stealTime && !foreign.kick && !foreign.clock)

  // An unknown hypervisor with no paravirtual interface.
  let unknown = try #require(
    HypervisorPresence.x64 { leaf in
      leaf == 1 ? (0, 0, 1 << 31, 0) : leaf == 0x4000_0000 ? (0x4000_0000, 9, 9, 9) : (0, 0, 0, 0)
    })
  #expect(!unknown.tarwin && !unknown.stealTime && !unknown.kick)
}

@Test func armAndRiscvGuestsDetectThroughTheSameCallsTheHostAnswers() throws {
  let arm = try #require(
    HypervisorPresence.arm { x0, x1 in
      if let id = armVendorIdentity(x0: x0) {
        return [UInt64(id[0]), UInt64(id[1]), UInt64(id[2]), UInt64(id[3])]
      }
      if case .complete(let r0, let r1) = armParavirtualCall(x0: x0, x1: x1, cpuCount: 1) {
        return [r0, r1, 0, 0]
      }
      return [ParavirtualABI.smcccNotSupported, 0, 0, 0]
    })
  #expect(arm.tarwin && arm.stealTime && arm.kick && arm.yield)
  #expect(HypervisorPresence.arm { _, _ in nil } == nil)
  // Another SMCCC 1.1 hypervisor without PV time.
  let other = try #require(
    HypervisorPresence.arm { x0, _ in
      x0 == 0x8000_0000 ? [0x1_0002, 0, 0, 0] : [ParavirtualABI.smcccNotSupported, 0, 0, 0]
    })
  #expect(!other.tarwin && !other.stealTime && !other.kick)

  let rv = HypervisorPresence.rv { $0 == ParavirtualABI.sbiStealTime }
  #expect(!rv.tarwin && rv.stealTime && !rv.kick)
}

@Test func contendedLockSpinsThenYieldsOrHaltsOnlyUnderAHypervisor() {
  let host = HypervisorPresence(
    tarwin: true, clock: true, stealTime: true, kick: true, yield: true, featureBase: 0)
  #expect(
    paravirtualSpinStep(spins: 1_000_000, budget: 10, holder: 1, holderPreempted: true, presence: nil)
      == .spin)
  #expect(
    paravirtualSpinStep(spins: 0, budget: 10, holder: 1, holderPreempted: false, presence: host)
      == .spin)
  #expect(
    paravirtualSpinStep(spins: 0, budget: 10, holder: 1, holderPreempted: true, presence: host)
      == .yield(cpu: 1))
  #expect(
    paravirtualSpinStep(spins: 10, budget: 10, holder: nil, holderPreempted: false, presence: host)
      == .halt)
}

/// §23.8 "Hypercall handled in the kernel": the decode-and-account part of a
/// kernel-handled paravirtual call is constant in the number of calls, vCPUs
/// and published updates before it.
@Test func paravirtualCallAndPublishCostDoesNotGrowAtScale() throws {
  func now() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
  let clock = try #require(
    ParavirtualClock(guestTscHz: 2_400_000_000, tscTimestamp: 0, systemTime: 0, stable: true))
  var times: [UInt64] = []
  var handled = 0
  var account = StealTimeAccount()
  var kick = ParavirtualKick()
  var sum: UInt64 = 0
  let batch = 20_000
  withRecord { record in
    for round in 0..<10 {
      let start = now()
      for i in 0..<batch {
        let t = UInt64(round * batch + i) * 10
        if x64ParavirtualCall(rax: i & 1 == 0 ? 5 : 11, rbx: 1, rcx: 1, cpuCount: 1 << 20)
          != .forward
        { handled += 1 }
        if case .stealTime = rvParavirtualCall(
          a7: 0x53_5441, a6: 0, a0: 0x8000_0000, a1: 0, a2: 0, cpuCount: 1 << 20,
          physicalBits: 48)
        { handled += 1 }
        account.descheduled(at: t, runnable: true)
        account.scheduled(at: t + 3)
        _ = account.publish(to: record, format: .x64, barrier: {})
        _ = kick.kick()
        _ = kick.shouldHalt()
        sum &+= clock.nanoseconds(atGuestTsc: t)
      }
      times.append(now() - start)
    }
  }
  print("paravirtual call batch times (ns per \(batch)): \(times)")
  #expect(handled == 2 * 10 * batch && account.stolen == UInt64(3 * 10 * batch) && sum != 0)
  let early = times[..<5].sorted()[2]
  let late = times[5...].sorted()[2]
  #expect(late <= max(early * 2, 2_000_000))
}
