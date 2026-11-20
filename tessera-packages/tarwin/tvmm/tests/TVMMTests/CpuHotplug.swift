import Testing

@testable import TVMM

@Test func cpuHotplugPublishesOnlyCreatedBackingAndQuarantinesUncertainCleanup() {
  var h = CpuHotplugController(limit: 8, hostCount: 8, bootCpus: 2, epoch: 7)!
  var created = 0
  var published = 0
  var destroyed = 0
  #expect(h.onlineCount == 2 && h.phase(0) == .online && h.phase(2) == .absent)
  let cleanupSucceeded = h.add(
    2, generation: 7,
    create: {
      created += 1
      return true
    },
    publish: {
      published += 1
      return false
    },
    destroy: {
      destroyed += 1
      return true
    })
  #expect(!cleanupSucceeded)
  #expect(created == 1 && published == 1 && destroyed == 1 && h.phase(2) == .absent)
  let cleanupFailed = h.add(
    2, generation: 7,
    create: { true },
    publish: { false },
    destroy: { false })
  #expect(!cleanupFailed)
  #expect(h.phase(2) == .quarantined)
  let reusedQuarantine = h.add(
    2, generation: 7, create: { true }, publish: { true }, destroy: { true })
  let wrongEpoch = h.add(
    3, generation: 8, create: { true }, publish: { true }, destroy: { true })
  #expect(!reusedQuarantine && !wrongEpoch)
  #expect(h.phase(3) == .absent)
}

@Test func cpuHotplugRemovalIsOrderedAndEveryFailureIsRetryable() {
  var h = CpuHotplugController(limit: 4, hostCount: 8, bootCpus: 2, epoch: 1)!
  let added = h.add(2, generation: 1, create: { true }, publish: { true }, destroy: { false })
  let started = h.online(2, generation: 1, start: { true })
  #expect(added && started)
  #expect(h.onlineCount == 3)

  var quiesced = false
  var withdrawn = false
  var destroyed = false
  let removeAnchor = h.beginRemoval(0, generation: 1, quiesce: { true })
  let refusedQuiesce = h.beginRemoval(2, generation: 1, quiesce: { false })
  #expect(!removeAnchor && !refusedQuiesce)
  #expect(h.phase(2) == .online && h.onlineCount == 3)
  let removalBegan = h.beginRemoval(
    2, generation: 1,
    quiesce: {
      quiesced = true
      return true
    })
  #expect(removalBegan)
  #expect(quiesced && h.phase(2) == .removing && h.onlineCount == 2)
  let withdrawFailed = h.completeRemoval(
    2, generation: 1, withdraw: { false }, destroy: { true })
  #expect(!withdrawFailed)
  #expect(h.phase(2) == .removing && !destroyed)
  let destroyFailed = h.completeRemoval(
    2, generation: 1,
    withdraw: {
      withdrawn = true
      return true
    },
    destroy: { false })
  #expect(!destroyFailed)
  #expect(withdrawn && h.phase(2) == .withdrawn)
  let cancelAfterWithdraw = h.cancelRemoval(2, generation: 1, resume: { true })
  #expect(!cancelAfterWithdraw)
  let removalCompleted = h.completeRemoval(
    2, generation: 1,
    withdraw: {
      Issue.record("withdraw must not run twice")
      return false
    },
    destroy: {
      destroyed = true
      return true
    })
  #expect(removalCompleted)
  #expect(destroyed && h.phase(2) == .absent)
  let reused = h.add(2, generation: 1, create: { true }, publish: { true }, destroy: { true })
  #expect(reused)
}

@Test func cpuHotplugCancellationResumesOnlyAStillVisibleCpu() {
  var h = CpuHotplugController(limit: 4, hostCount: 4, bootCpus: 1, epoch: 9)!
  let added = h.add(1, generation: 9, create: { true }, publish: { true }, destroy: { true })
  let started = h.online(1, generation: 9, start: { true })
  let removalBegan = h.beginRemoval(1, generation: 9, quiesce: { true })
  #expect(added && started && removalBegan)
  let resumeFailed = h.cancelRemoval(1, generation: 9, resume: { false })
  #expect(!resumeFailed)
  #expect(h.phase(1) == .removing && h.onlineCount == 1)
  var resumed = false
  let cancellation = h.cancelRemoval(
    1, generation: 9,
    resume: {
      resumed = true
      return true
    })
  #expect(cancellation)
  #expect(resumed && h.phase(1) == .online && h.onlineCount == 2)
}

@Test func cpuHotplugBoundsTopologyAndOperationsAreConstantWork() {
  #expect(CpuHotplugController(limit: 0, hostCount: 8, bootCpus: 0, epoch: 0) == nil)
  #expect(CpuHotplugController(limit: 513, hostCount: 1024, bootCpus: 1, epoch: 0) == nil)
  #expect(CpuHotplugController(limit: 9, hostCount: 8, bootCpus: 1, epoch: 0) == nil)
  #expect(CpuHotplugController(limit: 8, hostCount: 8, bootCpus: 9, epoch: 0) == nil)
  var h = CpuHotplugController(limit: 512, hostCount: 512, bootCpus: 1, epoch: 3)!
  let outOfRange = h.add(
    512, generation: 3, create: { true }, publish: { true }, destroy: { true })
  #expect(!outOfRange)
  var created = 0
  var allAdded = true
  for index in 1..<512 {
    allAdded =
      h.add(
        index, generation: 3,
        create: {
          created += 1
          return true
        }, publish: { true }, destroy: { true }) && allAdded
  }
  #expect(allAdded)
  #expect(created == 511)
}
