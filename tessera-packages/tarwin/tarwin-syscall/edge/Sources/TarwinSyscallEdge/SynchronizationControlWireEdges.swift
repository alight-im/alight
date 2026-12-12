import TarwinSyscallExact

/// Independent mutable-evidence oracle for the wait-on-address control
/// surface after EX-284's fixed operand validation. The oracle separates user
/// word pinning, physical-key validation, bucket critical-section ordering,
/// exact FIFO selection and priority-inheritance owner sampling so a direct
/// trap issuer can distinguish those edges from scheduler or memory evidence.

public enum SyncControlPinEvidence: Equatable, Sendable {
  case readable
  case faulted
}

public enum SyncWaitWidthControl: Equatable, Sendable {
  case bits32
  case bits64
}

/// One queue entry in FIFO order. `matchesSource` is physical-key equality,
/// not equality of the user virtual address that named it. Object waits can
/// share scheduler storage and can numerically collide with a physical frame
/// key, but they are outside the Sync.wait key space in both wake and
/// requeue selection.
public struct SyncQueuedWaiterEvidence: Equatable, Sendable {
  public var width: SyncWaitWidthControl
  public var objectWait: Bool
  public var matchesSource: Bool

  public init(
    width: SyncWaitWidthControl,
    objectWait: Bool = false,
    matchesSource: Bool = true
  ) {
    self.width = width
    self.objectWait = objectWait
    self.matchesSource = matchesSource
  }
}

// MARK: - Sync.wake

public enum SyncWakeControlOutcome: Equatable, Sendable {
  case success(woken: UInt32)
  case refused(SyscallErrorCode)
}

public enum SyncWakeControlStep: Equatable, Sendable {
  case validateFixedOperands
  case pinWaitWord
  case enterBucketCriticalSection
  case selectExactFIFOWaiters
  case publishWakeup(Int)
  case leaveBucketCriticalSection
  case unpinWaitWord
}

public struct SyncWakeControlPlan: Equatable, Sendable {
  public var outcome: SyncWakeControlOutcome
  public var selected: [Bool]
  public var steps: [SyncWakeControlStep]

  public init(
    outcome: SyncWakeControlOutcome,
    selected: [Bool],
    steps: [SyncWakeControlStep]
  ) {
    self.outcome = outcome
    self.selected = selected
    self.steps = steps
  }
}

/// Evaluate `Sync.wake` over one FIFO bucket snapshot. Zero is a valid count:
/// the word is still pinned and its physical queue is still identified, but
/// no waiter is scanned as a selection candidate. Physical object waiters are
/// never consumed, even when object koid numerics collide with a frame key.
/// Every selected wake is removed and its scheduler publication made inside
/// the same bucket critical section; the result is exactly the number woken.
public func assessSyncWakeControlWire(
  count: UInt32,
  pin: SyncControlPinEvidence,
  waiters: [SyncQueuedWaiterEvidence]
) -> SyncWakeControlPlan {
  var steps: [SyncWakeControlStep] = [.validateFixedOperands, .pinWaitWord]
  guard pin == .readable else {
    return SyncWakeControlPlan(
      outcome: .refused(.invalidArgument), selected: Array(repeating: false, count: waiters.count),
      steps: steps)
  }

  steps.append(.enterBucketCriticalSection)
  steps.append(.selectExactFIFOWaiters)
  var selected = Array(repeating: false, count: waiters.count)
  var woken: UInt32 = 0
  if count != 0 {
    for index in waiters.indices {
      guard woken < count else { break }
      let waiter = waiters[index]
      guard waiter.matchesSource, !waiter.objectWait else { continue }
      selected[index] = true
      steps.append(.publishWakeup(index))
      woken += 1
    }
  }
  steps.append(.leaveBucketCriticalSection)
  steps.append(.unpinWaitWord)
  return SyncWakeControlPlan(
    outcome: .success(woken: woken), selected: selected, steps: steps)
}

// MARK: - Sync.requeue

public enum SyncRequeueValidationAction: Equatable, Sendable {
  case outsideSelection
  case wake
  case move
  case invalidWideMove
}

public enum SyncRequeueMutationAction: Equatable, Sendable {
  case leftQueued
  case woken
  case moved(newOwner: UInt64)
}

public enum SyncRequeueControlOutcome: Equatable, Sendable {
  case success(woken: UInt32, moved: UInt32)
  case refused(SyscallErrorCode)
}

public enum SyncRequeueControlStep: Equatable, Sendable {
  case validateFixedOperands
  case pinSourceWord
  case pinTargetWord
  case enterOrderedBucketCriticalSection
  case validateDistinctPhysicalKeys
  case validateExactMoveSelection
  case wakeSelectedFIFO
  case sampleTargetOwnerOnce
  case moveSelectedFIFO
  case leaveOrderedBucketCriticalSection
  case unpinTargetWord
  case unpinSourceWord
}

public struct SyncRequeueControlPlan: Equatable, Sendable {
  public var outcome: SyncRequeueControlOutcome
  public var validation: [SyncRequeueValidationAction]
  public var mutations: [SyncRequeueMutationAction]
  public var targetOwnerSampled: Bool
  public var steps: [SyncRequeueControlStep]

  public init(
    outcome: SyncRequeueControlOutcome,
    validation: [SyncRequeueValidationAction],
    mutations: [SyncRequeueMutationAction],
    targetOwnerSampled: Bool,
    steps: [SyncRequeueControlStep]
  ) {
    self.outcome = outcome
    self.validation = validation
    self.mutations = mutations
    self.targetOwnerSampled = targetOwnerSampled
    self.steps = steps
  }
}

/// Evidence for one requeue under both ordered bucket locks. The target's
/// physical alignment can be stricter than its wire-visible 32-bit register
/// alignment: a merely four-byte-aligned target cannot receive a selected
/// 64-bit waiter. `targetOwner` is the live-owner result of the single target
/// word sample made only when the execution first moves a 32-bit waiter.
public struct SyncRequeueControlEvidence: Equatable, Sendable {
  public var sourcePin: SyncControlPinEvidence
  public var targetPin: SyncControlPinEvidence
  public var physicalKeysDistinct: Bool
  public var targetNaturallyAligned64: Bool
  public var targetOwner: UInt64
  public var waiters: [SyncQueuedWaiterEvidence]

  public init(
    sourcePin: SyncControlPinEvidence,
    targetPin: SyncControlPinEvidence,
    physicalKeysDistinct: Bool,
    targetNaturallyAligned64: Bool,
    targetOwner: UInt64,
    waiters: [SyncQueuedWaiterEvidence]
  ) {
    self.sourcePin = sourcePin
    self.targetPin = targetPin
    self.physicalKeysDistinct = physicalKeysDistinct
    self.targetNaturallyAligned64 = targetNaturallyAligned64
    self.targetOwner = targetOwner
    self.waiters = waiters
  }
}

private func requeueValidation(
  waiters: [SyncQueuedWaiterEvidence], wakeLimit: UInt32, moveLimit: UInt32,
  targetNaturallyAligned64: Bool
) -> (actions: [SyncRequeueValidationAction], invalid: Bool) {
  var actions = Array(repeating: SyncRequeueValidationAction.outsideSelection, count: waiters.count)
  var wakeCount: UInt32 = 0
  var moveCount: UInt32 = 0
  var invalid = false
  for index in waiters.indices {
    let waiter = waiters[index]
    guard waiter.matchesSource, !waiter.objectWait else { continue }
    if wakeCount < wakeLimit {
      wakeCount += 1
      actions[index] = .wake
      continue
    }
    guard moveCount < moveLimit else { continue }
    if waiter.width == .bits64, !targetNaturallyAligned64 {
      actions[index] = .invalidWideMove
      invalid = true
    } else {
      actions[index] = .move
    }
    moveCount += 1
  }
  return (actions, invalid)
}

/// Evaluate `Sync.requeue` after its fixed nonzero, aligned and width-exact
/// register operands have been accepted. Source pinning is nested before
/// target pinning, and both user-frame pins survive the complete ordered
/// bucket critical section. Physical aliasing is queue evidence: distinct
/// virtual addresses that resolve to the same physical key cannot be source
/// and target of one move.
///
/// The width preflight is exact FIFO selection evidence. Waiters consumed by
/// the leading wake count, object waiters and waiters beyond both counts do
/// not constrain target width; the first incompatible 64-bit waiter inside
/// the exact move selection fails the whole call before anyone is woken or
/// moved. A valid execution then performs every selected wake before the
/// first move. The first moved 32-bit waiter samples the target word's owner
/// once with both locks held and every moved 32-bit waiter uses that same
/// owner; 64-bit waiters carry no priority-inheritance owner. Moved waiters
/// remain asleep in target FIFO order, while the syscall result reports only
/// the number woken.
public func assessSyncRequeueControlWire(
  wakeCount: UInt32,
  moveCount: UInt32,
  evidence: SyncRequeueControlEvidence
) -> SyncRequeueControlPlan {
  let waiterCount = evidence.waiters.count
  var steps: [SyncRequeueControlStep] = [.validateFixedOperands, .pinSourceWord]
  let emptyValidation = Array(
    repeating: SyncRequeueValidationAction.outsideSelection, count: waiterCount)
  let emptyMutations = Array(
    repeating: SyncRequeueMutationAction.leftQueued, count: waiterCount)

  func refusal(_ error: SyscallErrorCode) -> SyncRequeueControlPlan {
    SyncRequeueControlPlan(
      outcome: .refused(error), validation: emptyValidation, mutations: emptyMutations,
      targetOwnerSampled: false, steps: steps)
  }

  guard evidence.sourcePin == .readable else { return refusal(.invalidArgument) }
  steps.append(.pinTargetWord)
  guard evidence.targetPin == .readable else {
    steps.append(.unpinSourceWord)
    return refusal(.invalidArgument)
  }

  steps.append(.enterOrderedBucketCriticalSection)
  steps.append(.validateDistinctPhysicalKeys)
  guard evidence.physicalKeysDistinct else {
    steps.append(.leaveOrderedBucketCriticalSection)
    steps.append(.unpinTargetWord)
    steps.append(.unpinSourceWord)
    return refusal(.invalidArgument)
  }

  steps.append(.validateExactMoveSelection)
  let preview = requeueValidation(
    waiters: evidence.waiters, wakeLimit: wakeCount, moveLimit: moveCount,
    targetNaturallyAligned64: evidence.targetNaturallyAligned64)
  guard !preview.invalid else {
    steps.append(.leaveOrderedBucketCriticalSection)
    steps.append(.unpinTargetWord)
    steps.append(.unpinSourceWord)
    return SyncRequeueControlPlan(
      outcome: .refused(.invalidArgument), validation: preview.actions,
      mutations: emptyMutations, targetOwnerSampled: false, steps: steps)
  }

  var mutations = emptyMutations
  var woken: UInt32 = 0
  var moved: UInt32 = 0
  var targetOwnerSampled = false
  var anyWake = false
  var anyMove = false
  for index in evidence.waiters.indices {
    switch preview.actions[index] {
    case .wake:
      anyWake = true
      mutations[index] = .woken
      woken += 1
    case .move:
      anyMove = true
      let owner: UInt64
      if evidence.waiters[index].width == .bits32 {
        targetOwnerSampled = true
        owner = evidence.targetOwner
      } else {
        owner = 0
      }
      mutations[index] = .moved(newOwner: owner)
      moved += 1
    case .outsideSelection, .invalidWideMove:
      break
    }
  }

  if anyWake { steps.append(.wakeSelectedFIFO) }
  if targetOwnerSampled { steps.append(.sampleTargetOwnerOnce) }
  if anyMove { steps.append(.moveSelectedFIFO) }
  steps.append(.leaveOrderedBucketCriticalSection)
  steps.append(.unpinTargetWord)
  steps.append(.unpinSourceWord)
  return SyncRequeueControlPlan(
    outcome: .success(woken: woken, moved: moved), validation: preview.actions,
    mutations: mutations, targetOwnerSampled: targetOwnerSampled, steps: steps)
}

// MARK: - Sync.wait admission

public enum SyncWaitControlOutcome: Equatable, Sendable {
  case blocked(ticketSerial: UInt64)
  case refused(SyscallErrorCode)
}

public enum SyncWaitControlStep: Equatable, Sendable {
  case validateFixedOperands
  case pinWaitWord
  case enterBucketCriticalSection
  case atomicLoadExpectedWord
  case sampleDeadlineInQueue
  case claimSleeperSlotAndSerial
  case appendWaiterFIFO
  case publishSchedulerBlock
  case leaveBucketCriticalSection
  case unpinWaitWord
}

public struct SyncWaitControlPlan: Equatable, Sendable {
  public var outcome: SyncWaitControlOutcome
  public var steps: [SyncWaitControlStep]

  public init(outcome: SyncWaitControlOutcome, steps: [SyncWaitControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

public struct SyncWaitControlEvidence: Equatable, Sendable {
  public var pin: SyncControlPinEvidence
  public var loadedValue: UInt64?
  public var expected: UInt64
  public var deadlineOpen: Bool
  public var sleeperAndSerialAvailable: Bool
  public var ticketSerial: UInt64

  public init(
    pin: SyncControlPinEvidence,
    loadedValue: UInt64?,
    expected: UInt64,
    deadlineOpen: Bool,
    sleeperAndSerialAvailable: Bool,
    ticketSerial: UInt64
  ) {
    self.pin = pin
    self.loadedValue = loadedValue
    self.expected = expected
    self.deadlineOpen = deadlineOpen
    self.sleeperAndSerialAvailable = sleeperAndSerialAvailable
    self.ticketSerial = ticketSerial
  }
}

/// Evaluate the queue half of `Sync.wait32`/`wait64`. The user word remains
/// pinned across the queue critical section, but its atomic equality load is
/// performed only inside that section. A mismatch is BadState before deadline
/// evidence. A matching open wait then claims the private sleeper slot and
/// serial, appends in FIFO order and publishes the scheduler block as one
/// atomic admission. Every nonblocked path leaves without a waiter; the
/// parked/split completion path owns terminal consumption exactly as in the
/// generic blocking oracle.
public func assessSyncWaitControlWire(
  evidence: SyncWaitControlEvidence
) -> SyncWaitControlPlan {
  var steps: [SyncWaitControlStep] = [.validateFixedOperands, .pinWaitWord]
  func finish(_ outcome: SyncWaitControlOutcome) -> SyncWaitControlPlan {
    SyncWaitControlPlan(outcome: outcome, steps: steps)
  }
  func leaveAndRefuse(_ error: SyscallErrorCode) -> SyncWaitControlPlan {
    steps.append(.leaveBucketCriticalSection)
    steps.append(.unpinWaitWord)
    return finish(.refused(error))
  }

  guard evidence.pin == .readable else {
    return finish(.refused(.invalidArgument))
  }
  steps.append(.enterBucketCriticalSection)
  steps.append(.atomicLoadExpectedWord)
  guard let loaded = evidence.loadedValue else {
    return leaveAndRefuse(.invalidArgument)
  }
  guard loaded == evidence.expected else {
    return leaveAndRefuse(.badState)
  }
  steps.append(.sampleDeadlineInQueue)
  guard evidence.deadlineOpen else {
    return leaveAndRefuse(.timeout)
  }
  steps.append(.claimSleeperSlotAndSerial)
  guard evidence.sleeperAndSerialAvailable else {
    return leaveAndRefuse(.badState)
  }
  steps.append(.appendWaiterFIFO)
  steps.append(.publishSchedulerBlock)
  steps.append(.leaveBucketCriticalSection)
  steps.append(.unpinWaitWord)
  return finish(.blocked(ticketSerial: evidence.ticketSerial))
}
