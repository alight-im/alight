import TarwinGPU
import TarwinMM
import TarwinObject
import TarwinObserve
import TarwinObserveSites
import TarwinProbe
import TarwinSecurity
import TarwinTrace
import Testing

private final class Platform: KernelObserverPlatform, @unchecked Sendable {
  var clock: UInt64 = 0
  var entered: [[UInt64]] = []
  func monotonicNanos() -> UInt64 {
    clock += 1
    return clock
  }
  func retiredInstructions() -> UInt64 { 0 }
  func enterProbe(image: UInt64, context: borrowing ProbeContext, packet: ProbePacket) -> UInt64 {
    entered.append(context.withLanes { Array($0) })
    return 0
  }
}

private final class Kernel {
  let platform = Platform()
  let traceStorage: UnsafeMutableRawBufferPointer
  let hookStorage: UnsafeMutableRawBufferPointer
  var observer: KernelObserver<Platform>

  init?(tracing kinds: [TraceKind]) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: 2, capacity: 64),
      let hookBytes = KernelObserver<Platform>.hookStorageBytes(additionalPoints: 0)
    else { return nil }
    traceStorage = .allocate(byteCount: Int(traceBytes), alignment: 4096)
    hookStorage = .allocate(
      byteCount: Int(hookBytes), alignment: MemoryLayout<ProbeHookPoint>.alignment)
    guard
      let observer = KernelObserver(
        platform: platform, cpus: 2, ringCapacity: 64, traceStorage: traceStorage,
        hookStorage: hookStorage)
    else {
      traceStorage.deallocate()
      hookStorage.deallocate()
      return nil
    }
    self.observer = observer
    for kind in kinds { _ = self.observer.trace.gate.set(kind, enabled: true) }
  }

  deinit {
    traceStorage.deallocate()
    hookStorage.deallocate()
  }

  func armAudit() -> Bool {
    guard let point = observer.point(observer.hooks.audit) else { return false }
    return point.pointee.claim(image: 5) && point.pointee.arm(image: 5, worstCaseCost: 100)
  }

  func events(cpu: UInt64) -> [KernelEvent] {
    guard let region = observer.trace.ringRegion(cpu: cpu),
      let view = KernelTraceRingView(mapping: region)
    else { return [] }
    var found: [KernelEvent] = []
    var tail: UInt64 = 0
    while tail < view.head() {
      let slot = tail & (view.capacity - 1)
      guard let record = parseKernelTraceRecord({ view.copyByte(slot, $0) ?? 0xFF }),
        let event = KernelEvent(record)
      else { break }
      found.append(event)
      tail += 1
    }
    return found
  }
}

@Test func everyDecodedPageFaultIsOneRecordOnTheFaultingCPU() throws {
  let kernel = try #require(Kernel(tracing: [.fault]))
  let page = KernelEvent.pageMask + 1
  kernel.observer.pageFault(
    PageFault(address: 7 * page + 9, access: .write, origin: .user, cause: .translation),
    cpu: 1, thread: 40)
  kernel.observer.pageFault(
    PageFault(address: 3 * page, access: .read, origin: .kernelUserCopy, cause: .permission),
    cpu: 1, thread: 40)
  kernel.observer.pageFault(
    PageFault(address: 5 * page + 1, access: .execute, origin: .kernel, cause: .translation),
    cpu: 0, thread: 41)
  #expect(
    kernel.events(cpu: 1) == [
      .pageFault(thread: 40, page: 7 * page, access: .write, user: true),
      .pageFault(thread: 40, page: 3 * page, access: .read, user: false),
    ])
  #expect(
    kernel.events(cpu: 0) == [
      .pageFault(thread: 41, page: 5 * page, access: .execute, user: false)
    ])
}

@Test func anInterruptIsBracketedByItsEntryAndExitAndAnswersItsHandler() throws {
  let kernel = try #require(Kernel(tracing: [.interrupt]))
  var handled = 0
  let answer = kernel.observer.interrupt(cpu: 1, number: 33) { () -> Int in
    handled += 1
    // The handler runs between the two records.
    #expect(kernel.events(cpu: 1) == [.interrupt(number: 33, phase: .entry)])
    return 12
  }
  #expect(answer == 12 && handled == 1)
  #expect(
    kernel.events(cpu: 1) == [
      .interrupt(number: 33, phase: .entry), .interrupt(number: 33, phase: .exit),
    ])
  #expect(kernel.events(cpu: 0).isEmpty)
}

@Test func onlyASignalThatAdvancedTheTimelineIsAFenceSignal() throws {
  let kernel = try #require(Kernel(tracing: [.fence]))
  kernel.observer.fenceSignal(.ready, fence: 77, value: 4, cpu: 0)
  for refused in [FenceReply.invalidValue, .deviceRemoved, .denied, .invalidHandle, .wrongType] {
    kernel.observer.fenceSignal(refused, fence: 77, value: 9, cpu: 0)
  }
  kernel.observer.fenceSignal(.ready, fence: 78, value: 10, cpu: 1)
  #expect(kernel.events(cpu: 0) == [.fenceSignal(fence: 77, status: 4)])
  #expect(kernel.events(cpu: 1) == [.fenceSignal(fence: 78, status: 10)])
}

@Test func auditProbesSeeHandleCreationsEntitlementChecksAndProcessCreations() throws {
  let kernel = try #require(Kernel(tracing: []))
  // Nothing attached: checks still answer, nothing runs.
  let held = KernelEntitlements(mask: 1 << KernelEntitlement.networkClient.rawValue)
  let unobserved = kernel.observer.auditEntitlementCheck(
    .networkClient, in: held, cpu: 0, process: 9)
  #expect(unobserved)
  #expect(kernel.platform.entered.isEmpty)

  #expect(kernel.armAudit())
  kernel.observer.auditHandleCreation(
    .installed(0x44), cpu: 0, process: 9, object: 100, rights: 0b101)
  kernel.observer.auditHandleCreation(.accessDenied, cpu: 0, process: 9, object: 101, rights: 1)
  kernel.observer.auditHandleCreation(.limit, cpu: 0, process: 9, object: 102, rights: 1)
  kernel.observer.auditHandleCreation(.invalidHandle, cpu: 0, process: 9, object: 0, rights: 1)
  kernel.observer.auditHandleCreation(
    moved: .installed(0x48), cpu: 1, process: 9, object: 103, rights: 2)
  let client = kernel.observer.auditEntitlementCheck(
    .networkClient, in: held, cpu: 0, process: 9)
  let server = kernel.observer.auditEntitlementCheck(
    .networkServer, in: held, cpu: 0, process: 9, object: 55)
  #expect(client && !server)
  kernel.observer.auditProcessCreation(cpu: 1, creator: 9, job: 3, created: 200)
  kernel.observer.auditProcessCreation(cpu: 1, creator: 9, job: 3, created: nil)

  let handle = ProbeAuditEvent.handleCreation.rawValue
  let entitlement = ProbeAuditEvent.entitlementCheck.rawValue
  let creation = ProbeAuditEvent.processCreation.rawValue
  let allowed = KernelAuditResult.allowed.rawValue
  let denied = KernelAuditResult.denied.rawValue
  let seen = kernel.platform.entered.map { Array($0.prefix(5)) }
  #expect(
    seen == [
      [handle, 9, 100, 0b101, allowed],
      [handle, 9, 101, 1, denied],
      [handle, 9, 102, 1, KernelAuditResult.limit.rawValue],
      [handle, 9, 0, 1, KernelAuditResult.invalid.rawValue],
      [handle, 9, 103, 2, allowed],
      [entitlement, 9, 0, KernelEntitlement.networkClient.rawValue, allowed],
      [entitlement, 9, 55, KernelEntitlement.networkServer.rawValue, denied],
      [creation, 9, 200, 3, allowed],
      [creation, 9, 0, 3, denied],
    ])
}

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

// A reported fault, interrupt, fence signal and audit event must cost the
// same after a million earlier ones: the rings wrap and nothing is kept
// per event.
@Test func kernelPathReportsCostTheSameAfterAMillionEvents() throws {
  let kernel = try #require(Kernel(tracing: [.fault, .interrupt, .fence]))
  #expect(kernel.armAudit())
  let held = KernelEntitlements(mask: 1 << KernelEntitlement.networkClient.rawValue)
  func round(_ count: UInt64) -> UInt64 {
    kernel.platform.entered.removeAll(keepingCapacity: true)
    let start = cpuNanoseconds()
    for index in 0..<count {
      kernel.observer.pageFault(
        PageFault(address: index << 12, access: .write, origin: .user, cause: .translation),
        cpu: index & 1, thread: index)
      kernel.observer.interrupt(cpu: index & 1, number: index & 0xFF) {}
      kernel.observer.fenceSignal(.ready, fence: index, value: index, cpu: index & 1)
      _ = kernel.observer.auditEntitlementCheck(
        .networkClient, in: held, cpu: index & 1, process: index)
    }
    return cpuNanoseconds() - start
  }
  var early = UInt64.max
  for _ in 0..<5 { early = min(early, round(2_000)) }
  for _ in 0..<100 { _ = round(2_000) }
  var late = UInt64.max
  for _ in 0..<5 { late = min(late, round(2_000)) }
  #expect(kernel.platform.entered.count == 2_000)
  #expect(late <= early * 4 + 2_000_000, "2,000 rounds: \(early) ns early, \(late) ns late")
}
