import TarwinSyscall
import Testing

@testable import TarwinTrace

private func rejectedPerformanceSession(
  _ call: UInt64, _ scope: CounterScope, _ target: UInt64, _ targetOwner: UInt64,
  _ caller: UInt64, _ debugResource: Bool
) -> Bool {
  switch createPerformanceSession(call, scope, target, targetOwner, caller, debugResource) {
  case .none: return true
  case .some: return false
  }
}

@Test func performanceSessionRetainsOwnerScopeAndRejectsTransferredUse() {
  guard
    var session = createPerformanceSession(
      TarwinCall.performanceSessionCreate, .process, 99, 7, 7, false)
  else {
    Issue.record("creation")
    return
  }
  #expect(session.target == 99 && session.scope == .process && session.owner == 7)

  var programmed = 0
  let wrongCallerStart = usePerformanceSession(
    TarwinCall.performanceSessionStart, &session, caller: 8,
    { target in
      programmed += 1
      return target + 1
    }, { _ in 0 }, { _ in 0 })
  #expect(wrongCallerStart == nil && programmed == 0 && session.hardware == 0)

  let started = usePerformanceSession(
    TarwinCall.performanceSessionStart, &session, caller: 7,
    { target in
      programmed += 1
      return target + 1
    }, { _ in 0 }, { _ in 0 })
  #expect(started == 0 && programmed == 1 && session.hardware == 100)
  #expect(session.read(caller: 8) { _ in 12 } == nil)
  #expect(session.read(caller: 7) { _ in 12 } == 12)
}

@Test func performanceSessionCreationAuthorityAndSystemDebugBoundary() {
  #expect(
    rejectedPerformanceSession(
      TarwinCall.performanceSessionCreate, .thread, 20, 7, 8, false))
  #expect(
    rejectedPerformanceSession(
      TarwinCall.performanceSessionCreate, .system, 0, 0, 7, false))
  #expect(
    rejectedPerformanceSession(
      TarwinCall.probeAttach, .process, 20, 7, 7, false))
  guard
    let system = createPerformanceSession(
      TarwinCall.performanceSessionCreate, .system, 0, 0, 7, true)
  else {
    Issue.record("system creation")
    return
  }
  #expect(system.scope == .system && system.owner == 7)
}

@Test func performanceSessionCloseReleasesHardwareOnceAndSealsEveryOperation() {
  guard
    var session = createPerformanceSession(
      TarwinCall.performanceSessionCreate, .thread, 40, 7, 7, false)
  else {
    Issue.record("creation")
    return
  }
  var releases: [UInt64] = []
  #expect(
    usePerformanceSession(
      TarwinCall.performanceSessionStart, &session, caller: 7,
      { $0 + 1 }, { _ in 0 },
      { token in
        releases.append(token)
        return 12
      }) == 0)
  // Destruction is not a second owner-checking counter operation: even when
  // the last reference disappears through a transferred handle, the kernel
  // must release the hardware exactly once.
  #expect(session.closeForObjectDestruction { token in
    releases.append(token)
    return 12
  })
  #expect(releases == [41] && session.total == 12 && session.hardware == 0 && session.closed)
  #expect(!session.closeForObjectDestruction { _ in 1 })
  #expect(session.read(caller: 7) { _ in 1 } == nil)
  #expect(!session.start(caller: 7) { _ in 99 })
  #expect(session.hardware == 0)
  #expect(
    usePerformanceSession(
      TarwinCall.performanceSessionStop, &session, caller: 7,
      { $0 }, { _ in 0 }, { _ in 0 }) == nil)
  #expect(releases == [41] && session.total == 12)
}

@Test func performanceSessionGatesSamplingBeforeIteratorsOrTargetWidening() {
  guard
    var session = createPerformanceSession(
      TarwinCall.performanceSessionCreate, .thread, 40, 7, 7, false)
  else {
    Issue.record("creation")
    return
  }
  var frameCalls = 0
  var shadowCalls = 0
  var writes = 0
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  let inactive = writePerformanceSessionSample(
    session, caller: 7, monotonicNanos: 1, target: 40,
    targetInScope: { scope, sessionTarget, sampleTarget in
      scope == .thread && sessionTarget == sampleTarget
    }, backend: .framePointer,
    capabilities: PerformanceSamplingCapabilities(framePointer: true), firstFrame: 8,
    frameStep: { _ in
      frameCalls += 1
      return (0, 0xaa)
    }, shadowPC: { _ in
      shadowCalls += 1
      return nil
    }, capacity: UInt64(bytes.count), write: { at, byte in
      writes += 1
      bytes[Int(at)] = byte
      return true
    })
  #expect(inactive == nil && frameCalls == 0 && shadowCalls == 0 && writes == 0)

  #expect(session.start(caller: 7) { $0 + 1 })
  let wrongTarget = writePerformanceSessionSample(
    session, caller: 7, monotonicNanos: 1, target: 41,
    targetInScope: { scope, sessionTarget, sampleTarget in
      scope == .thread && sessionTarget == sampleTarget
    }, backend: .framePointer,
    capabilities: PerformanceSamplingCapabilities(framePointer: true), firstFrame: 8,
    frameStep: { _ in
      frameCalls += 1
      return (0, 0xaa)
    }, shadowPC: { _ in nil }, capacity: UInt64(bytes.count), write: { _, _ in
      writes += 1
      return true
    })
  #expect(wrongTarget == nil && frameCalls == 0 && writes == 0)

  let sampled = writePerformanceSessionSample(
    session, caller: 7, monotonicNanos: 99, target: 40,
    targetInScope: { scope, sessionTarget, sampleTarget in
      scope == .thread && sessionTarget == sampleTarget
    }, backend: .framePointer,
    capabilities: PerformanceSamplingCapabilities(framePointer: true), firstFrame: 8,
    frameStep: { _ in
      frameCalls += 1
      return (0, 0xaa)
    }, shadowPC: { _ in nil }, capacity: UInt64(bytes.count), write: { at, byte in
      writes += 1
      bytes[Int(at)] = byte
      return true
    })
  #expect(sampled == PerformanceSampleLayout.headerBytes + 8)
  #expect(frameCalls == 1 && bytes[16] == 40 && bytes[24] == 0xaa)

  frameCalls = 0
  writes = 0
  let fallback = writePerformanceSessionSample(
    session, caller: 7, monotonicNanos: 100, target: 40,
    targetInScope: { scope, sessionTarget, sampleTarget in
      scope == .thread && sessionTarget == sampleTarget
    }, backend: .framePointer,
    capabilities: PerformanceSamplingCapabilities(framePointer: true, armSPE: true),
    firstFrame: 8,
    frameStep: { _ in
      frameCalls += 1
      return (0, 0xaa)
    }, shadowPC: { _ in nil }, capacity: UInt64(bytes.count), write: { _, _ in
      writes += 1
      return true
    })
  #expect(fallback == nil && frameCalls == 0 && writes == 0)

  bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  let statistical = writePerformanceSessionSample(
    session, caller: 7, monotonicNanos: 101, target: 40,
    targetInScope: { scope, sessionTarget, sampleTarget in
      scope == .thread && sessionTarget == sampleTarget
    }, backend: .armSPE,
    capabilities: PerformanceSamplingCapabilities(framePointer: true, armSPE: true),
    firstFrame: 8,
    frameStep: { _ in
      frameCalls += 1
      return (0, 0xaa)
    }, shadowPC: { _ in nil }, capacity: UInt64(bytes.count), write: { at, byte in
      writes += 1
      bytes[Int(at)] = byte
      return true
    })
  #expect(statistical == PerformanceSampleLayout.headerBytes + 8)
  #expect(frameCalls == 1 && bytes[1] == PerformanceSampleBackend.armSPE.rawValue)
}

@Test func performanceCounterScopeMembershipUsesExactInterruptedThreadAndProcess() {
  #expect(
    [
      performanceCounterTargetInScope(.thread, 11, interruptedThread: 11, interruptedProcess: 21),
      performanceCounterTargetInScope(.thread, 11, interruptedThread: 12, interruptedProcess: 21),
      performanceCounterTargetInScope(.process, 21, interruptedThread: 12, interruptedProcess: 21),
      performanceCounterTargetInScope(.process, 21, interruptedThread: 11, interruptedProcess: 22),
      performanceCounterTargetInScope(.system, 0, interruptedThread: 0, interruptedProcess: 0),
    ] == [true, false, true, false, true])
}
