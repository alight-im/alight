import TarwinObserve
import TarwinProbe
import TarwinTrace
import Testing

@Test func anUnobservedKernelReportsEveryEventWithoutClockMeterOrProbe() throws {
  let kernel = try #require(TestKernel())
  let extra = try #require(kernel.register(.tracepoint))
  let packet = try #require(kernel.register(.packet))
  let endpoint = try #require(kernel.register(.endpoint))
  let o = kernel
  o.observer.contextSwitch(cpu: 1, previous: 4, next: 5, at: 10)
  o.observer.wakeUp(cpu: 1, thread: 5, waker: 4, at: 11)
  o.observer.migration(thread: 5, from: 1, to: 2)
  o.observer.interrupt(cpu: 0, number: 33, phase: .entry)
  o.observer.pageFault(cpu: 0, thread: 5, address: 0x1234, access: .read, user: true)
  o.observer.fenceSignal(cpu: 0, fence: 9, status: 0)
  o.observer.powerState(cpu: 0, domain: 0, previous: 0, next: 1)
  o.observer.systemCallEntry(cpu: 0, thread: 5, number: 3) { $0 }
  o.observer.systemCallExit(
    cpu: 0, thread: 5, number: 3, argument: { $0 }, status: 0, detail: 0, first: 0, second: 0)
  o.observer.blockRequest(
    cpu: 0, device: 1, request: 2, operation: .read, firstBlock: 0, blockCount: 8, quality: 1)
  o.observer.blockCompletion(
    cpu: 0, device: 1, request: 2, operation: .read, firstBlock: 0, blockCount: 8, quality: 1,
    status: 0)
  o.observer.fileRequest(cpu: 0, volume: 1, node: 2, request: 3, operation: 4)
  o.observer.fileCompletion(cpu: 0, volume: 1, node: 2, request: 3, operation: 4, status: 0)
  o.observer.network(cpu: 0, interface: 1, direction: .ingress, transportProtocol: 6, byteCount: 60)
  o.observer.audit(cpu: 0, .handleCreation, process: 1, object: 2, right: 3, result: 0)
  let point = try #require(kernel.point(extra))
  o.observer.tracepoint(point, cpu: 0, wordCount: 1) { _ in 7 }
  // With no filter attached a packet passes and an endpoint receives it.
  let packetPoint = try #require(kernel.point(packet))
  let endpointPoint = try #require(kernel.point(endpoint))
  let decision = o.observer.filterPacket(
    packetPoint, cpu: 0, interface: 1, direction: .ingress, byteCount: 60, transportProtocol: 6,
    flow: 1, packet: .none, redirectEndpointLive: { _ in true })
  let delivered = o.observer.filterEndpoint(
    endpointPoint, cpu: 0, endpoint: 4, byteCount: 60, transportProtocol: 6, flow: 1,
    packet: .none)
  #expect(decision == .pass && delivered)
  #expect(
    kernel.platform.clockReadings == 0 && kernel.platform.meterReadings == 0
      && kernel.platform.entered.isEmpty)
  for cpu in 0..<4 as Range<UInt64> { #expect(kernel.events(cpu: cpu).isEmpty) }
}

@Test func everyTracedEventClassReachesTheReportingCPUsRingWithItsPayload() throws {
  let kernel = try #require(TestKernel())
  kernel.trace(
    .contextSwitch, .wake, .interrupt, .syscall, .fault, .block, .network, .fence, .power)
  let o = kernel
  o.observer.contextSwitch(cpu: 1, previous: 4, next: 5, at: 2_000)
  o.observer.wakeUp(cpu: 1, thread: 6, waker: 5, at: 2_010)
  o.observer.interrupt(cpu: 2, number: 33, phase: .entry)
  o.observer.interrupt(cpu: 2, number: 33, phase: .exit)
  o.observer.pageFault(cpu: 2, thread: 5, address: 0x7000_1234, access: .write, user: true)
  o.observer.systemCallEntry(cpu: 3, thread: 5, number: 17) { $0 }
  o.observer.systemCallExit(
    cpu: 3, thread: 5, number: 17, argument: { $0 }, status: 4, detail: 0, first: 0, second: 0)
  o.observer.blockRequest(
    cpu: 0, device: 3, request: 44, operation: .forcedWrite, firstBlock: 100, blockCount: 8,
    quality: 2)
  o.observer.blockCompletion(
    cpu: 0, device: 3, request: 44, operation: .forcedWrite, firstBlock: 100, blockCount: 8,
    quality: 2, status: 0)
  o.observer.network(cpu: 0, interface: 2, direction: .egress, transportProtocol: 17, byteCount: 1_400)
  o.observer.fenceSignal(cpu: 0, fence: 77, status: 5)
  o.observer.powerState(cpu: 0, domain: 12, previous: 1, next: 2)

  #expect(
    kernel.events(cpu: 1).map(\.event) == [
      .contextSwitch(previousThread: 4, nextThread: 5), .wakeUp(thread: 6, wakerThread: 5),
    ])
  // A scheduler event carries the scheduler's own instant, not a new reading.
  #expect(kernel.events(cpu: 1).map(\.time) == [2_000, 2_010])
  #expect(
    kernel.events(cpu: 2).map(\.event) == [
      .interrupt(number: 33, phase: .entry), .interrupt(number: 33, phase: .exit),
      .pageFault(thread: 5, page: 0x7000_1000, access: .write, user: true),
    ])
  #expect(
    kernel.events(cpu: 3).map(\.event) == [
      .systemCall(thread: 5, number: 17, phase: .entry, status: 0),
      .systemCall(thread: 5, number: 17, phase: .exit, status: 4),
    ])
  #expect(
    kernel.events(cpu: 0).map(\.event) == [
      .block(device: 3, request: 44, operation: .forcedWrite, phase: .request),
      .block(device: 3, request: 44, operation: .forcedWrite, phase: .completion),
      .network(interface: 2, direction: .egress, transportProtocol: 17, byteCount: 1_400),
      .fenceSignal(fence: 77, status: 5), .powerState(domain: 12, previous: 1, next: 2),
    ])
  // Every other event read the Monotonic clock once, and each ring is in
  // time order.
  #expect(kernel.platform.clockReadings == 10)
  for cpu in 0..<4 as Range<UInt64> {
    let times = kernel.events(cpu: cpu).map(\.time)
    #expect(times == times.sorted())
  }
  // No probe is attached: tracing alone never enters one.
  #expect(kernel.platform.entered.isEmpty && kernel.platform.meterReadings == 0)
}

@Test func onlyTheClassesTheServiceTurnedOnAreRecorded() throws {
  let kernel = try #require(TestKernel())
  kernel.trace(.interrupt)
  kernel.observer.contextSwitch(cpu: 0, previous: 1, next: 2, at: 50)
  kernel.observer.interrupt(cpu: 0, number: 40, phase: .entry)
  kernel.observer.fenceSignal(cpu: 0, fence: 3, status: 0)
  #expect(kernel.events(cpu: 0).map(\.event) == [.interrupt(number: 40, phase: .entry)])
  #expect(kernel.platform.clockReadings == 1)
}

@Test func schedulerProbesSeeSwitchesWakeUpsAndMigrationsWithTheirLanes() throws {
  let kernel = try #require(TestKernel())
  #expect(kernel.arm(kernel.hooks.scheduler, image: 0x51))
  kernel.observer.contextSwitch(cpu: 2, previous: 4, next: 5, at: 10)
  kernel.observer.wakeUp(cpu: 3, thread: 6, waker: 5, at: 11)
  kernel.observer.migration(thread: 6, from: 3, to: 1)
  let entered = kernel.platform.entered
  #expect(entered.map(\.image) == [0x51, 0x51, 0x51])
  #expect(entered.allSatisfy { $0.hook == .scheduler })
  #expect(
    entered.map(\.lanes) == [
      [ProbeSchedulerEvent.contextSwitch.rawValue, 5, 2, 2, 2],
      [ProbeSchedulerEvent.wakeUp.rawValue, 6, 3, 3, 3],
      [ProbeSchedulerEvent.migration.rawValue, 6, 1, 3, 1],
    ])
  #expect(kernel.failures(kernel.hooks.scheduler) == 0)
  // Probes without tracing write no trace record.
  for cpu in 0..<4 as Range<UInt64> { #expect(kernel.events(cpu: cpu).isEmpty) }
}

@Test func systemCallBlockFileAndAuditProbesReceiveTheSitesValues() throws {
  let kernel = try #require(TestKernel())
  let hooks = kernel.hooks
  for (index, hook) in [
    hooks.systemCallEntry, hooks.systemCallExit, hooks.block, hooks.file, hooks.audit,
  ].enumerated() {
    #expect(kernel.arm(hook, image: UInt64(0x60 + index)))
  }
  let o = kernel
  o.observer.systemCallEntry(cpu: 0, thread: 5, number: 17) { 100 + $0 }
  o.observer.systemCallExit(
    cpu: 0, thread: 5, number: 17, argument: { 100 + $0 }, status: 4, detail: 9, first: 21,
    second: 22)
  o.observer.blockRequest(
    cpu: 1, device: 3, request: 44, operation: .write, firstBlock: 100, blockCount: 8,
    quality: 2)
  o.observer.blockCompletion(
    cpu: 1, device: 3, request: 44, operation: .write, firstBlock: 100, blockCount: 8,
    quality: 2, status: 1)
  o.observer.fileRequest(cpu: 2, volume: 7, node: 8, request: 9, operation: 10)
  o.observer.fileCompletion(cpu: 2, volume: 7, node: 8, request: 9, operation: 10, status: 11)
  o.observer.audit(cpu: 3, .entitlementCheck, process: 30, object: 31, right: 32, result: 33)
  let entered = kernel.platform.entered
  #expect(
    entered.map(\.hook) == [.sysEnter, .sysExit, .block, .block, .fileEvent, .fileEvent, .audit])
  #expect(entered.map(\.image) == [0x60, 0x61, 0x62, 0x62, 0x63, 0x63, 0x64])
  #expect(entered[0].lanes == [17, 100, 101, 102, 103, 104, 105])
  #expect(entered[1].lanes == [17, 100, 101, 102, 103, 104, 105, 4, 9, 21, 22])
  #expect(entered[2].lanes == [ProbeIOEvent.request.rawValue, 3, 44, 100, 8, 2, 0])
  #expect(entered[3].lanes == [ProbeIOEvent.completion.rawValue, 3, 44, 100, 8, 2, 1])
  #expect(entered[4].lanes == [ProbeIOEvent.request.rawValue, 7, 8, 9, 10, 0])
  #expect(entered[5].lanes == [ProbeIOEvent.completion.rawValue, 7, 8, 9, 10, 11])
  #expect(entered[6].lanes == [ProbeAuditEvent.entitlementCheck.rawValue, 30, 31, 32, 33])
  // Each hit read the meter before and after its probe.
  #expect(kernel.platform.meterReadings == 14)
}

@Test func oneReportReachesBothTheTraceRingAndTheAttachedProbe() throws {
  let kernel = try #require(TestKernel())
  kernel.trace(.contextSwitch, .block)
  #expect(kernel.arm(kernel.hooks.scheduler, image: 0x71))
  #expect(kernel.arm(kernel.hooks.block, image: 0x72))
  kernel.observer.contextSwitch(cpu: 1, previous: 4, next: 5, at: 90)
  kernel.observer.blockRequest(
    cpu: 1, device: 3, request: 44, operation: .discard, firstBlock: 0, blockCount: 1, quality: 6)
  #expect(
    kernel.events(cpu: 1).map(\.event) == [
      .contextSwitch(previousThread: 4, nextThread: 5),
      .block(device: 3, request: 44, operation: .discard, phase: .request),
    ])
  #expect(kernel.platform.entered.map(\.image) == [0x71, 0x72])
}

@Test func aProbeOverItsVerifiedBoundIsCountedAsFailingAndTheKernelPathContinues() throws {
  let kernel = try #require(TestKernel())
  kernel.trace(.contextSwitch)
  #expect(kernel.arm(kernel.hooks.scheduler, image: 0x81, bound: 10))
  kernel.platform.instructionsPerProbe = 10
  kernel.observer.contextSwitch(cpu: 0, previous: 1, next: 2, at: 5)
  #expect(kernel.failures(kernel.hooks.scheduler) == 0)
  kernel.platform.instructionsPerProbe = 11
  kernel.observer.contextSwitch(cpu: 0, previous: 2, next: 3, at: 6)
  #expect(kernel.failures(kernel.hooks.scheduler) == 1)
  // The switch itself was still traced: a failing probe changes nothing else.
  #expect(kernel.events(cpu: 0).count == 2)
}

@Test func aDetachedProbeIsNoLongerEnteredAndThePointTakesTheNextImage() throws {
  let kernel = try #require(TestKernel())
  let hook = kernel.hooks.audit
  #expect(kernel.arm(hook, image: 0x91))
  #expect(!kernel.arm(hook, image: 0x92))
  kernel.observer.audit(cpu: 0, .processCreation, process: 1, object: 2, right: 0, result: 0)
  let point = try #require(kernel.point(hook))
  let drained = point.pointee.unpublishAndDrain(image: 0x91)
  #expect(drained)
  kernel.observer.audit(cpu: 0, .processCreation, process: 1, object: 3, right: 0, result: 0)
  #expect(kernel.arm(hook, image: 0x92))
  kernel.observer.audit(cpu: 0, .processCreation, process: 1, object: 4, right: 0, result: 0)
  #expect(kernel.platform.entered.map(\.image) == [0x91, 0x92])
  #expect(kernel.platform.entered.map { $0.lanes[2] } == [2, 4])
}

@Test func packetFilterVerdictsDecideThePacketAndAFailingFilterDropsIt() throws {
  let kernel = try #require(TestKernel())
  let identifier = try #require(kernel.register(.packet))
  let point = try #require(kernel.point(identifier))
  #expect(kernel.arm(identifier, image: 0xA1, bound: 100))
  let bytes: [UInt8] = [0x45, 0x10, 0x00, 0x54]
  func decide(_ verdict: ProbeVerdict) -> ProbePacketDecision {
    kernel.platform.verdict = ProbeNativeVerdict.encode(verdict) ?? .max
    return bytes.withUnsafeBytes { packet in
      kernel.observer.filterPacket(
        point, cpu: 2, interface: 4, direction: .egress, byteCount: 1_500, transportProtocol: 6,
        flow: 0xF10, packet: ProbePacket(bytes: packet), redirectEndpointLive: { $0 == 55 })
    }
  }
  #expect(decide(.pass) == .pass)
  #expect(decide(.drop) == .drop)
  #expect(decide(.mark(12)) == .mark(12))
  #expect(decide(.redirect(55)) == .redirect(55))
  #expect(kernel.failures(identifier) == 0)
  // A redirect to no live endpoint, no packet verdict, and a probe over its
  // bound each drop the packet and count a failure.
  #expect(decide(.redirect(56)) == .drop)
  #expect(decide(.none) == .drop)
  kernel.platform.instructionsPerProbe = 101
  #expect(decide(.pass) == .drop)
  #expect(kernel.failures(identifier) == 3)
  #expect(
    kernel.platform.entered.allSatisfy {
      $0.hook == .packet
        && $0.lanes == [4, ProbePacketDirection.egress.rawValue, 1_500, 6, 0xF10]
    })
  // Every hit's probe could read the packet the site handed over.
  #expect(kernel.platform.packetHeads.allSatisfy { $0 == 0x4510 })
}

@Test func endpointFilterDeliversOnlyOnPass() throws {
  let kernel = try #require(TestKernel())
  let identifier = try #require(kernel.register(.endpoint))
  let point = try #require(kernel.point(identifier))
  #expect(kernel.arm(identifier, image: 0xB1))
  let bytes: [UInt8] = [0x60, 0x00]
  func deliver(_ verdict: ProbeVerdict) -> Bool {
    kernel.platform.verdict = ProbeNativeVerdict.encode(verdict) ?? .max
    return bytes.withUnsafeBytes { packet in
      kernel.observer.filterEndpoint(
        point, cpu: 0, endpoint: 9, byteCount: 64, transportProtocol: 17, flow: 3,
        packet: ProbePacket(bytes: packet))
    }
  }
  #expect(deliver(.pass))
  #expect(!deliver(.drop))
  #expect(!deliver(.none))
  #expect(kernel.platform.entered.allSatisfy { $0.hook == .endpoint && $0.lanes == [9, 64, 17, 3] })
  #expect(kernel.platform.packetHeads.allSatisfy { $0 == 0x6000 })
}

@Test func tracepointAndFunctionPointsRegisteredAtStartupCarryTheirWords() throws {
  let kernel = try #require(TestKernel(additionalPoints: 3))
  let hooks = kernel.hooks
  let tracepoint = try #require(kernel.register(.tracepoint))
  let entry = try #require(kernel.register(.entry))
  let exit = try #require(kernel.register(.exit))
  // The hook storage holds what was asked for and no more.
  #expect(kernel.register(.tracepoint) == nil)
  // The six kernel-wide points keep their identities and families.
  #expect(
    Set([
      hooks.scheduler, hooks.systemCallEntry, hooks.systemCallExit, hooks.block, hooks.file,
      hooks.audit, tracepoint, entry, exit,
    ]).count == 9)
  for (index, identifier) in [tracepoint, entry, exit].enumerated() {
    #expect(kernel.arm(identifier, image: UInt64(0xC1 + index)))
  }
  let tracepointPoint = try #require(kernel.point(tracepoint))
  let entryPoint = try #require(kernel.point(entry))
  let exitPoint = try #require(kernel.point(exit))
  kernel.observer.tracepoint(tracepointPoint, cpu: 0, wordCount: 3) { 40 + $0 }
  kernel.observer.functionEntry(entryPoint, cpu: 0, argumentCount: 2) { 50 + $0 }
  kernel.observer.functionExit(exitPoint, cpu: 0, argumentCount: 2, argument: { 50 + $0 }, result: 99)
  // A record longer than a tracepoint context holds is not handed to the
  // probe truncated: the hit fails instead.
  kernel.observer.tracepoint(tracepointPoint, cpu: 0, wordCount: 5) { $0 }
  let entered = kernel.platform.entered
  #expect(entered.map(\.hook) == [.tracepoint, .entry, .exit])
  #expect(entered[0].lanes.prefix(4) == [3, 40, 41, 42])
  #expect(entered[1].lanes.prefix(3) == [2, 50, 51])
  #expect(entered[2].lanes.prefix(3) == [2, 50, 51] && entered[2].lanes.contains(99))
  #expect(kernel.failures(tracepoint) == 1)
  // A scheduler probe cannot be armed through a point of another family by
  // identifier confusion: each identifier names one point.
  let schedulerPoint = try #require(kernel.point(hooks.scheduler))
  let families = [schedulerPoint.pointee.hook, tracepointPoint.pointee.hook]
  #expect(families == [.scheduler, .tracepoint])
  #expect(kernel.point(0) == nil && kernel.point(exit + 1) == nil)
}

@Test func bootFailsWithoutEnoughStorageRatherThanObservingPartially() throws {
  #expect(TestKernel(cpus: 0) == nil)
  #expect(TestKernel(capacity: 48) == nil)
  let traceBytes = try #require(KernelTraceRings.storageBytes(cpus: 2, capacity: 64))
  let hookBytes = try #require(KernelObserver<TestPlatform>.hookStorageBytes(additionalPoints: 0))
  let trace = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(traceBytes), alignment: 4096)
  let hooks = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(hookBytes), alignment: MemoryLayout<ProbeHookPoint>.alignment)
  defer {
    trace.deallocate()
    hooks.deallocate()
  }
  func boots(_ trace: UnsafeMutableRawBufferPointer, _ hooks: UnsafeMutableRawBufferPointer) -> Bool {
    if let observer = KernelObserver(
      platform: TestPlatform(), cpus: 2, ringCapacity: 64, traceStorage: trace,
      hookStorage: hooks)
    {
      return observer.trace.cpuCount == 2
    }
    return false
  }
  #expect(boots(trace, hooks))
  #expect(!boots(UnsafeMutableRawBufferPointer(rebasing: trace[0..<trace.count - 4096]), hooks))
  #expect(!boots(trace, UnsafeMutableRawBufferPointer(rebasing: hooks[0..<hooks.count / 2])))
}
