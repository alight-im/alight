import Foundation
import KCore
import Testing

private final class StopBoardBox: @unchecked Sendable {
  let board: KernelCPUStopBoard

  init(storage: UnsafeMutableRawBufferPointer, cpuCount: Int, payloadBytes: Int) {
    self.board = unsafe KernelCPUStopBoard(
      storage: storage, cpuCount: cpuCount, payloadBytes: payloadBytes)!
  }
}

private func allocateStopBoardStorage(
  cpuCount: Int, payloadBytes: Int
) -> (pointer: UnsafeMutableRawPointer, buffer: UnsafeMutableRawBufferPointer)? {
  guard let bytes = KernelCPUStopBoard.storageByteCount(
    cpuCount: cpuCount, payloadBytes: payloadBytes)
  else { return nil }
  let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 8)
  return (pointer, UnsafeMutableRawBufferPointer(start: pointer, count: bytes))
}

@Test func processorStopBoardGeometryAndFormationAreExact() {
  #expect(KernelCPUStopBoard.slotStride(payloadBytes: 0) == 8)
  #expect(KernelCPUStopBoard.slotStride(payloadBytes: 1) == 16)
  #expect(KernelCPUStopBoard.slotStride(payloadBytes: 13) == 24)
  #expect(KernelCPUStopBoard.storageByteCount(cpuCount: 3, payloadBytes: 13) == 72)
  #expect(KernelCPUStopBoard.storageByteCount(cpuCount: 0, payloadBytes: 1) == nil)
  #expect(KernelCPUStopBoard.storageByteCount(cpuCount: 4097, payloadBytes: 1) == nil)
  #expect(KernelCPUStopBoard.storageByteCount(cpuCount: 2, payloadBytes: Int.max) == nil)
  #expect(KernelCPUStopBoard.slotStride(payloadBytes: Int(UInt32.max) + 1) == nil)

  guard let allocation = allocateStopBoardStorage(cpuCount: 2, payloadBytes: 3) else {
    Issue.record("valid stop-board geometry refused")
    return
  }
  defer { allocation.pointer.deallocate() }
  guard let board = unsafe KernelCPUStopBoard(
    storage: allocation.buffer, cpuCount: 2, payloadBytes: 3)
  else {
    Issue.record("aligned storage refused")
    return
  }
  #expect(board.cpuCount == 2)
  #expect(board.payloadBytes == 3)
  let initiallyActive = board.stopActive()
  #expect(!initiallyActive)
  #expect(board.activeControl() == nil)
  #expect(board.parkedProcessors() == 0)
  #expect(board.stoppingProcessor() == nil)
  unsafe board.deinitializeSlots()

  let shortBytes = KernelCPUStopBoard.storageByteCount(cpuCount: 2, payloadBytes: 3)! - 1
  let short = UnsafeMutableRawPointer.allocate(byteCount: shortBytes, alignment: 8)
  defer { short.deallocate() }
  let shortBuffer = UnsafeMutableRawBufferPointer(start: short, count: shortBytes)
  #expect(unsafe KernelCPUStopBoard(storage: shortBuffer, cpuCount: 2, payloadBytes: 3) == nil)

  let misaligned = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 8)
  defer { misaligned.deallocate() }
  let misalignedBuffer = UnsafeMutableRawBufferPointer(start: misaligned + 1, count: 127)
  #expect(unsafe KernelCPUStopBoard(storage: misalignedBuffer, cpuCount: 2, payloadBytes: 3) == nil)
}

@Test func terminalStopIsBestEffortPublishesPayloadsAndNeverResumes() {
  guard let allocation = allocateStopBoardStorage(cpuCount: 3, payloadBytes: 4) else {
    Issue.record("stop-board allocation failed")
    return
  }
  let box = StopBoardBox(storage: allocation.buffer, cpuCount: 3, payloadBytes: 4)
  defer {
    unsafe box.board.deinitializeSlots()
    allocation.pointer.deallocate()
  }

  var forced: [UInt32] = []
  var waitCalls = 0
  let outcome = box.board.stopAll(
    from: 0,
    terminal: true,
    capture: { offset in UInt8(0x10 + Int(offset)) },
    signal: { target in
      // CPU 1 answers its ordinary stop. CPU 2 is left unanswered until
      // after the panic-style bounded decision, proving late terminal entry.
      guard target == 1 else { return }
      let entered = box.board.enterTerminal(cpu: target) { offset in
        UInt8(0x20 + Int(target) * 4 + Int(offset))
      }
      #expect(entered)
    },
    force: { target in forced.append(target) },
    wait: {
      waitCalls += 1
      return waitCalls < 20
    },
    forceWait: { false })

  guard let outcome else {
    Issue.record("terminal stop did not start")
    return
  }
  #expect(outcome.terminal)
  #expect(!outcome.complete)
  #expect(outcome.heldRemoteProcessors == 1)
  #expect(outcome.missingRemoteProcessors == 1)
  #expect(KernelCPUStopBoard.controlIsTerminal(outcome.control))
  #expect(forced == [2])
  let terminalActive = box.board.stopActive()
  #expect(terminalActive)
  #expect(box.board.parkedProcessors() == 1)

  #expect(box.board.loadPayloadByte(cpu: 0, offset: 0) == 0x10)
  #expect(box.board.loadPayloadByte(cpu: 1, offset: 3) == 0x27)
  #expect(box.board.loadPayloadByte(cpu: 2, offset: 0) == nil)
  #expect(box.board.loadPayloadByte(cpu: 1, offset: 4) == nil)
  let storedOnUnheldCPU = box.board.storePayloadByte(cpu: 2, offset: 0, value: 1)
  let storedOnHeldCPU = box.board.storePayloadByte(cpu: 1, offset: 0, value: 0xaa)
  #expect(!storedOnUnheldCPU)
  #expect(storedOnHeldCPU)
  #expect(box.board.loadPayloadByte(cpu: 1, offset: 0) == 0xaa)

  // A terminal stop is deliberately not withdrawn: a CPU that answers after
  // the requester's bounded wait still enters exactly once and publishes.
  #expect(box.board.enterTerminal(cpu: 2) { offset in UInt8(0x40 + Int(offset)) })
  #expect(!box.board.enterTerminal(cpu: 2) { _ in 0 })
  #expect(box.board.parkedProcessors() == 2)
  #expect(box.board.loadPayloadByte(cpu: 2, offset: 2) == 0x42)
  #expect(box.board.stoppingProcessor() == 0)
  let terminalRelease = box.board.releaseAll(from: 0, pause: {})
  let terminalStillActive = box.board.stopActive()
  #expect(!terminalRelease)
  #expect(terminalStillActive)
}

@Test func resumableStopHoldsEditsReleasesAndRestoresEveryProcessor() {
  let cpuCount = 3
  let payloadBytes = 4
  guard let allocation = allocateStopBoardStorage(
    cpuCount: cpuCount, payloadBytes: payloadBytes)
  else {
    Issue.record("stop-board allocation failed")
    return
  }
  let box = StopBoardBox(
    storage: allocation.buffer, cpuCount: cpuCount, payloadBytes: payloadBytes)

  let restored = UnsafeMutablePointer<UInt8>.allocate(capacity: cpuCount * payloadBytes)
  let results = UnsafeMutablePointer<UInt8>.allocate(capacity: cpuCount)
  restored.initialize(repeating: 0, count: cpuCount * payloadBytes)
  results.initialize(repeating: 0, count: cpuCount)
  nonisolated(unsafe) let restoredBytes = restored
  nonisolated(unsafe) let holdResults = results
  let group = DispatchGroup()
  var threadsStarted = false

  defer {
    if threadsStarted {
      if box.board.stopActive() {
        _ = box.board.releaseAll(from: 0, pause: {})
      }
      group.wait()
    }
    unsafe box.board.deinitializeSlots()
    allocation.pointer.deallocate()
    restored.deallocate()
    results.deallocate()
  }

  let startHold: (UInt32) -> Void = { target in
    group.enter()
    Thread.detachNewThread {
      let result = box.board.hold(
        cpu: target,
        capture: { offset in UInt8(0x30 + Int(target) * 4 + Int(offset)) },
        restore: { offset, value in
          restoredBytes[Int(target) * payloadBytes + Int(offset)] = value
        },
        relax: { Thread.sleep(forTimeInterval: 0.0001) })
      holdResults[Int(target)] = result == .resumed ? 1 : 2
      group.leave()
    }
  }

  var firstBudget = 20_000
  var forcedBudget = 20_000
  let outcome = box.board.stopAll(
    from: 0,
    terminal: false,
    capture: { offset in UInt8(0x20 + Int(offset)) },
    signal: { target in
      threadsStarted = true
      startHold(target)
    },
    force: { _ in
      // The ordinary host-thread signal is expected to be enough. Escalation
      // remains a no-op here so duplicate entry threads cannot race their
      // result bytes with the single successful publication.
    },
    wait: {
      Thread.sleep(forTimeInterval: 0.0001)
      firstBudget -= 1
      return firstBudget != 0
    },
    forceWait: {
      Thread.sleep(forTimeInterval: 0.0001)
      forcedBudget -= 1
      return forcedBudget != 0
    })

  guard let outcome else {
    Issue.record("resumable stop did not start")
    return
  }
  #expect(!outcome.terminal)
  #expect(outcome.complete)
  #expect(outcome.heldRemoteProcessors == 2)
  #expect(outcome.missingRemoteProcessors == 0)
  #expect(!KernelCPUStopBoard.controlIsTerminal(outcome.control))
  #expect(box.board.stoppingProcessor() == 0)
  #expect(box.board.parkedProcessors() == 2)
  let firstRemoteHeld = box.board.holds(1)
  let secondRemoteHeld = box.board.holds(2)
  #expect(firstRemoteHeld)
  #expect(secondRemoteHeld)

  #expect(box.board.loadPayloadByte(cpu: 0, offset: 0) == 0x20)
  #expect(box.board.loadPayloadByte(cpu: 1, offset: 0) == 0x34)
  #expect(box.board.loadPayloadByte(cpu: 2, offset: 3) == 0x3b)
  #expect(box.board.stopAll(
    from: 0, terminal: false, capture: { _ in 0 }, signal: { _ in },
    force: { _ in }, wait: { false }, forceWait: { false }) == nil)

  let editedFirstRemote = box.board.storePayloadByte(cpu: 1, offset: 0, value: 0xee)
  let editedSecondRemote = box.board.storePayloadByte(cpu: 2, offset: 1, value: 0xdd)
  let editedOutsideBoard = box.board.storePayloadByte(cpu: 3, offset: 0, value: 1)
  let releasedResumable = box.board.releaseAll(from: 0, pause: {})
  let resumableActiveAfterRelease = box.board.stopActive()
  #expect(editedFirstRemote)
  #expect(editedSecondRemote)
  #expect(!editedOutsideBoard)
  #expect(releasedResumable)
  #expect(!resumableActiveAfterRelease)
  #expect(box.board.parkedProcessors() == 0)

  group.wait()
  #expect(holdResults[1] == 1)
  #expect(holdResults[2] == 1)
  #expect(restoredBytes[1 * payloadBytes] == 0xee)
  #expect(restoredBytes[1 * payloadBytes + 1] == 0x35)
  #expect(restoredBytes[2 * payloadBytes] == 0x38)
  #expect(restoredBytes[2 * payloadBytes + 1] == 0xdd)
}

@Test func failedResumableStopWithdrawsWholeAndReleasesEnteredCPUs() {
  let cpuCount = 3
  let payloadBytes = 2
  guard let allocation = allocateStopBoardStorage(
    cpuCount: cpuCount, payloadBytes: payloadBytes)
  else {
    Issue.record("stop-board allocation failed")
    return
  }
  let box = StopBoardBox(
    storage: allocation.buffer, cpuCount: cpuCount, payloadBytes: payloadBytes)
  let group = DispatchGroup()
  nonisolated(unsafe) let holdResult = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
  holdResult.initialize(to: 0)
  var threadStarted = false
  defer {
    if threadStarted {
      if box.board.stopActive() {
        _ = box.board.releaseAll(from: 0, pause: {})
      }
      group.wait()
    }
    unsafe box.board.deinitializeSlots()
    allocation.pointer.deallocate()
    holdResult.deallocate()
  }

  var waitBudget = 20_000
  let outcome = box.board.stopAll(
    from: 0,
    terminal: false,
    capture: { offset in UInt8(0x50 + Int(offset)) },
    signal: { target in
      guard target == 1 else { return }
      threadStarted = true
      group.enter()
      Thread.detachNewThread {
        let result = box.board.hold(
          cpu: 1,
          capture: { offset in UInt8(0x60 + Int(offset)) },
          restore: { _, _ in },
          relax: { Thread.sleep(forTimeInterval: 0.0001) })
        holdResult.pointee = result == .resumed ? 1 : 2
        group.leave()
      }
    },
    force: { _ in },
    wait: {
      if box.board.parkedProcessors() == 1 { return false }
      Thread.sleep(forTimeInterval: 0.0001)
      waitBudget -= 1
      return waitBudget != 0
    },
    forceWait: { false })

  guard let outcome else {
    Issue.record("withdrawn stop did not start")
    return
  }
  #expect(!outcome.complete)
  #expect(outcome.heldRemoteProcessors == 1)
  #expect(outcome.missingRemoteProcessors == 1)
  let withdrawalActive = box.board.stopActive()
  #expect(!withdrawalActive)
  #expect(box.board.activeControl() == nil)
  #expect(box.board.parkedProcessors() == 0)
  #expect(box.board.loadPayloadByte(cpu: 1, offset: 0) == nil)

  group.wait()
  #expect(holdResult.pointee == 1)
  let after = box.board.hold(
    cpu: 1,
    capture: { _ in 0 },
    restore: { _, _ in },
    relax: {})
  #expect(after == .notStopped)
}

@Test func successiveResumableStopsUseFreshControlsOnOneCPU() {
  guard let allocation = allocateStopBoardStorage(cpuCount: 1, payloadBytes: 1) else {
    Issue.record("stop-board allocation failed")
    return
  }
  let box = StopBoardBox(storage: allocation.buffer, cpuCount: 1, payloadBytes: 1)
  defer {
    unsafe box.board.deinitializeSlots()
    allocation.pointer.deallocate()
  }

  guard let first = box.board.stopAll(
    from: 0,
    terminal: false,
    capture: { _ in 0x11 },
    signal: { _ in Issue.record("one-CPU stop signalled a remote CPU") },
    force: { _ in Issue.record("complete one-CPU stop escalated") },
    wait: { false },
    forceWait: { false })
  else {
    Issue.record("first one-CPU stop refused")
    return
  }
  #expect(first.complete)
  #expect(first.heldRemoteProcessors == 0)
  #expect(first.missingRemoteProcessors == 0)
  #expect(box.board.stoppingProcessor() == 0)
  #expect(box.board.loadPayloadByte(cpu: 0, offset: 0) == 0x11)
  let firstReleased = box.board.releaseAll(from: 0, pause: {})
  #expect(firstReleased)

  guard let second = box.board.stopAll(
    from: 0,
    terminal: false,
    capture: { _ in 0x22 },
    signal: { _ in Issue.record("one-CPU stop signalled a remote CPU") },
    force: { _ in Issue.record("complete one-CPU stop escalated") },
    wait: { false },
    forceWait: { false })
  else {
    Issue.record("second one-CPU stop refused")
    return
  }
  #expect(second.complete)
  #expect(second.control != first.control)
  #expect(box.board.loadPayloadByte(cpu: 0, offset: 0) == 0x22)
  let secondReleased = box.board.releaseAll(from: 0, pause: {})
  let finalActive = box.board.stopActive()
  #expect(secondReleased)
  #expect(!finalActive)
}
