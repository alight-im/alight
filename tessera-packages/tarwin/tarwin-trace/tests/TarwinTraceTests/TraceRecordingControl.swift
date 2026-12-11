import Synchronization
import Testing

@testable import TarwinTrace

private func controlFixture(
  slots slotCount: Int = 8,
  _ body: (inout TraceRecordingControl, borrowing KernelTraceGate) -> Void
) {
  let shared = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
  let references = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 64)
  var slotStorage = [TraceRecordingControlSlot](repeating: TraceRecordingControlSlot(), count: slotCount)
  var freeStorage = [UInt16](repeating: 0, count: slotCount)
  defer {
    shared.deallocate()
    references.deallocate()
  }
  guard UserTraceEnableMemory(region: shared, bitmapBytes: 8) != nil,
    let bitmap = UserTraceEnableBitmap(bitmap: shared, references: references)
  else {
    Issue.record("valid bitmap storage refused")
    return
  }
  slotStorage.withUnsafeMutableBufferPointer { slots in
    freeStorage.withUnsafeMutableBufferPointer { free in
      guard var control = TraceRecordingControl(bitmap: bitmap, slots: slots, freeSlots: free) else {
        Issue.record("valid recording storage refused")
        return
      }
      let gate = KernelTraceGate()
      body(&control, gate)
    }
  }
}

@Test
func traceRecordingOverlappingStopsWithdrawOnlyLastReferences() {
  controlFixture { control, gate in
    let first = control.start(
      kernelCount: 1, kernelKind: { _ in .contextSwitch },
      userCount: 1, userHash: { _ in 17 }, gate: gate)
    let second = control.start(
      kernelCount: 1, kernelKind: { _ in .contextSwitch },
      userCount: 1, userHash: { _ in 17 }, gate: gate)
    guard case .success(let firstToken) = first, case .success(let secondToken) = second else {
      Issue.record("valid overlapping recordings refused")
      return
    }
    let beforeFirstStop = gate.enabled(.contextSwitch) && control.userCategoryEnabled(hash: 17)
    let firstStopped = control.stop(firstToken, gate: gate)
    let afterFirstStop = gate.enabled(.contextSwitch) && control.userCategoryEnabled(hash: 17)
    let secondStopped = control.stop(secondToken, gate: gate)
    let kernelStillEnabled = gate.enabled(.contextSwitch)
    let userStillEnabled = control.userCategoryEnabled(hash: 17)
    let stopsExact = beforeFirstStop && firstStopped && afterFirstStop && secondStopped
      && !kernelStillEnabled && !userStillEnabled
    #expect(stopsExact)
  }
}

@Test
func traceRecordingStaleTokenCannotStopReplacement() {
  controlFixture { control, gate in
    guard case .success(let first) = control.start(
      kernelCount: 1, kernelKind: { _ in .wake },
      userCount: 0, userHash: { _ in 0 }, gate: gate)
    else {
      Issue.record("first recording refused")
      return
    }
    let stoppedOnce = control.stop(first, gate: gate)
    #expect(stoppedOnce)
    guard case .success(let replacement) = control.start(
      kernelCount: 1, kernelKind: { _ in .wake },
      userCount: 0, userHash: { _ in 0 }, gate: gate)
    else {
      Issue.record("replacement recording refused")
      return
    }
    let staleRefused = !control.stop(first, gate: gate)
    let replacementActive = control.active(replacement)
    let wakeEnabled = gate.enabled(.wake)
    #expect(staleRefused && replacementActive && wakeEnabled)
  }
}

@Test
func traceRecordingRejectsMalformedSelectionsWithoutPublication() {
  controlFixture { control, gate in
    let duplicateUser = control.start(
      kernelCount: 0, kernelKind: { _ in nil },
      userCount: 2, userHash: { _ in 33 }, gate: gate)
    let duplicateKernel = control.start(
      kernelCount: 2, kernelKind: { _ in .syscall },
      userCount: 0, userHash: { _ in 0 }, gate: gate)
    let userKind = control.start(
      kernelCount: 1, kernelKind: { _ in .userBegin },
      userCount: 0, userHash: { _ in 0 }, gate: gate)
    let activeAfterFailures = control.activeCount
    let syscallEnabled = gate.enabled(.syscall)
    let duplicateUserPublished = control.userCategoryEnabled(hash: 33)
    #expect(duplicateUser == .failure(.invalidSelection)
      && duplicateKernel == .failure(.invalidSelection)
      && userKind == .failure(.invalidSelection)
      && activeAfterFailures == 0 && !syscallEnabled
      && !duplicateUserPublished)
  }
}

@Test
func traceRecordingCapacityIsFixedAndRecoveredByStop() {
  controlFixture(slots: 2) { control, gate in
    var tokens: [TraceRecordingToken] = []
    var index = 0
    while index < 2 {
      guard case .success(let token) = control.start(
        kernelCount: 1, kernelKind: { _ in .power },
        userCount: 0, userHash: { _ in 0 }, gate: gate)
      else {
        Issue.record("fixed slot unexpectedly unavailable")
        return
      }
      tokens.append(token)
      index += 1
    }
    let full = control.start(
      kernelCount: 1, kernelKind: { _ in .power },
      userCount: 0, userHash: { _ in 0 }, gate: gate)
    let stopped = control.stop(tokens[0], gate: gate)
    let restarted = control.start(
      kernelCount: 1, kernelKind: { _ in .power },
      userCount: 0, userHash: { _ in 0 }, gate: gate)
    if case .success = restarted {} else {
      Issue.record("stopped slot was not reusable")
      return
    }
    let activeAfterRestart = control.activeCount
    #expect(full == .failure(.capacity) && stopped && activeAfterRestart == 2)
  }
}

@Test
func traceRecordingScaleHistoryDoesNotAffectReplacementCost() {
  controlFixture(slots: 256) { control, gate in
    var tokens: [TraceRecordingToken] = []
    var round = 0
    let startTime = ContinuousClock.now
    while round < 4096 {
      if round % 2 == 0 {
        guard case .success(let token) = control.start(
          kernelCount: 1, kernelKind: { _ in .fault },
          userCount: 2, userHash: { UInt64(round + Int($0) + 1) }, gate: gate)
        else {
          Issue.record("scale start refused")
          return
        }
        tokens.append(token)
      } else if let token = tokens.popLast() {
        if !control.stop(token, gate: gate) {
          Issue.record("scale stop refused")
          return
        }
      }
      round += 1
    }
    let elapsed = ContinuousClock.now - startTime
    print("trace recording 4096 fixed-slot operations: \(elapsed)")
    let activeAfterHistory = control.activeCount
    #expect(activeAfterHistory <= 256)
  }
}

@Test
func traceRecordingBitmapFailureRollsBackEarlierUserPublication() {
  let shared = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
  let references = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 64)
  var slotStorage = [TraceRecordingControlSlot](repeating: TraceRecordingControlSlot(), count: 2)
  var freeStorage = [UInt16](repeating: 0, count: 2)
  defer {
    shared.deallocate()
    references.deallocate()
  }
  guard UserTraceEnableMemory(region: shared, bitmapBytes: 8) != nil,
    let bitmap = UserTraceEnableBitmap(bitmap: shared, references: references)
  else {
    Issue.record("valid bitmap storage refused")
    return
  }
  references[Int(UserTraceEnableLayout.bit(hash: 2, bitCount: 64))] = UInt16.max
  slotStorage.withUnsafeMutableBufferPointer { slots in
    freeStorage.withUnsafeMutableBufferPointer { free in
      guard var control = TraceRecordingControl(bitmap: bitmap, slots: slots, freeSlots: free) else {
        Issue.record("valid recording storage refused")
        return
      }
      let gate = KernelTraceGate()
      let result = control.start(
        kernelCount: 1, kernelKind: { _ in .network },
        userCount: 2, userHash: { UInt64($0 + 1) }, gate: gate)
      let activeAfterRollback = control.activeCount
      let firstUserPublished = control.userCategoryEnabled(hash: 1)
      let networkEnabled = gate.enabled(.network)
      #expect(result == .failure(.referenceCapacity) && activeAfterRollback == 0
        && !firstUserPublished && !networkEnabled)
    }
  }
}
