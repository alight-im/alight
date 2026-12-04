import GuestSuite
import TarwinBoot

// On-target case of the §34.1 Boot and update suite: A/B fallback (§6.5
// rules 1 and 2). The slot selection tarboot runs before every boot, the
// confirmation init gives once the services are up, the update service's
// arming of the inactive slot and the charge for a refused boot set are
// TarwinBoot's own, run on the machine over the 16-byte protected variable
// in its on-media encoding.
//
// The variable is the case's: memory that is replaced whole or not at all,
// which can lose power at any write, with or without that write reaching it.
// No firmware variable, TPM index or secure element holds it, and no boot
// set is loaded or entered: a "boot" is one selection and, for a slot that
// comes up, one confirmation. The case states no number of tries; it reads
// what arming stored and counts the boots the selection then allowed.

/// The protected variable and its power.
private struct Variable {
  var bytes = InlineArray<16, UInt8>(repeating: 0)
  var present = false
  /// Writes that completed since power was last restored.
  var writes = 0
  /// The ordinal of the write at which power is lost, or -1.
  var cutAt = -1
  /// Whether the write that loses power reaches the variable.
  var cutCommits = false
  var powerLost = false
}

private struct VariableStore: ProtectedSlotByteStore {
  let cell: UnsafeMutablePointer<Variable>

  mutating func read(into bytes: inout InlineArray<16, UInt8>) -> Bool {
    guard cell.pointee.present, !cell.pointee.powerLost else { return false }
    bytes = cell.pointee.bytes
    return true
  }

  mutating func write(_ bytes: InlineArray<16, UInt8>) -> Bool {
    guard !cell.pointee.powerLost else { return false }
    if cell.pointee.writes == cell.pointee.cutAt {
      cell.pointee.powerLost = true
      if cell.pointee.cutCommits {
        cell.pointee.bytes = bytes
        cell.pointee.present = true
      }
      return false
    }
    cell.pointee.bytes = bytes
    cell.pointee.present = true
    cell.pointee.writes &+= 1
    return true
  }
}

/// One machine: its protected variable and what its boots did.
private struct Machine {
  let cell: UnsafeMutablePointer<Variable>
  var bootsOfA = 0
  var bootsOfB = 0
  var recoveries = 0
  var uncertain = 0

  init() {
    cell = UnsafeMutablePointer<Variable>.allocate(capacity: 1)
    cell.initialize(to: Variable())
  }

  func release() {
    cell.deinitialize(count: 1)
    cell.deallocate()
  }

  var store: EncodedProtectedSlotStore<VariableStore> {
    EncodedProtectedSlotStore(backend: VariableStore(cell: cell))
  }

  /// What the variable holds, read as a debugger would, power or not.
  var stored: ProtectedSlotConfiguration? {
    guard cell.pointee.present else { return nil }
    return withUnsafeBytes(of: cell.pointee.bytes) { decodeProtectedSlotConfiguration($0) }
  }

  func provision(_ configuration: ProtectedSlotConfiguration) -> Bool {
    var store = self.store
    return store.write(configuration)
  }

  func restorePower() {
    cell.pointee.powerLost = false
    cell.pointee.cutAt = -1
    cell.pointee.writes = 0
  }

  func cutPower(atWrite ordinal: Int, commits: Bool) {
    cell.pointee.writes = 0
    cell.pointee.cutAt = ordinal
    cell.pointee.cutCommits = commits
  }

  /// One power-on: tarboot selects; a selected slot that comes up is
  /// confirmed by init. The selection is returned with what the variable
  /// held at the moment the slot would have been entered.
  mutating func boot(aComesUp: Bool, bComesUp: Bool) -> (
    selection: ProtectedBootSelection, atEntry: ProtectedSlotConfiguration?
  ) {
    var store = self.store
    let selection = selectProtectedBootSlot(&store, recoveryRequested: false)
    let atEntry = stored
    switch selection {
    case .slot(.a):
      bootsOfA &+= 1
      if aComesUp { _ = confirmProtectedBootSuccess(&store, slot: .a) }
    case .slot(.b):
      bootsOfB &+= 1
      if bComesUp { _ = confirmProtectedBootSuccess(&store, slot: .b) }
    case .recovery:
      recoveries &+= 1
    case .persistenceUncertain:
      uncertain &+= 1
    }
    return (selection, atEntry)
  }

  func armB() -> ProtectedSlotUpdateArming {
    guard let update = VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true)
    else { return .rejected }
    var store = self.store
    return armProtectedSlotUpdate(&store, update: update)
  }
}

// More boots than any slot is given tries; a run still selecting the failing
// slot after this many has no fallback.
private let patience = 64

private func confirmedA() -> ProtectedSlotConfiguration {
  // A came up and was confirmed; B has never been installed.
  ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 0, confirmed: true), b: SlotState(tries: 0, confirmed: false))
}

private func fallback(_ checks: inout Observations) {
  // An update is installed in B and armed; B never comes up.
  var machine = Machine()
  defer { machine.release() }
  checks.expect(machine.provision(confirmedA()), "the protected variable is provisioned")
  let before = machine.stored
  checks.expect(machine.armB() == .armed, "the update service arms the inactive slot")
  let armed = machine.stored
  let granted = Int(armed?.b.tries ?? 0)
  checks.expect(
    armed?.active == 1 && armed?.b.confirmed == false && granted > 0,
    "the armed slot is active, unconfirmed and has tries")
  checks.expect(
    armed?.a == before?.a, "arming leaves the other slot as it was, to fall back to")
  checks.expect(
    VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: false) == nil,
    "an update that was not verified cannot be armed")

  var countedDownBeforeEntry = true
  var boots = 0
  var fellBack = false
  while boots < patience {
    let expected = machine.stored
    let boot = machine.boot(aComesUp: true, bComesUp: false)
    boots &+= 1
    if boot.selection == .slot(.a) {
      fellBack = true
      break
    }
    guard boot.selection == .slot(.b), let expected, let atEntry = boot.atEntry,
      expected.b.tries > 0, atEntry.b.tries == expected.b.tries &- 1
    else {
      countedDownBeforeEntry = false
      break
    }
  }
  checks.expect(
    countedDownBeforeEntry,
    "each boot of the unconfirmed slot found its counter already one lower in the variable")
  checks.expect(fellBack, "the slot that never came up is abandoned for the other slot")
  checks.expect(
    machine.bootsOfB == granted, "the abandoned slot was booted exactly as often as it had tries")
  checks.expect(
    machine.stored?.active == 0 && machine.stored?.a == before?.a,
    "the fallback is recorded and the slot fallen back to is still confirmed")
  let settled = machine.stored
  var stayed = true
  var index = 0
  while index < patience {
    if machine.boot(aComesUp: true, bComesUp: false).selection != .slot(.a)
      || machine.stored != settled
    {
      stayed = false
    }
    index &+= 1
  }
  checks.expect(
    stayed && machine.bootsOfB == granted,
    "every later boot selects the fallback slot and writes nothing")

  // The same update on a system whose B comes up.
  var healthy = Machine()
  defer { healthy.release() }
  checks.expect(
    healthy.provision(confirmedA()) && healthy.armB() == .armed, "a second machine is armed")
  let first = healthy.boot(aComesUp: true, bComesUp: true)
  checks.expect(
    first.selection == .slot(.b) && healthy.stored?.b.confirmed == true,
    "a slot that comes up is confirmed")
  let confirmed = healthy.stored
  stayed = true
  index = 0
  while index < patience {
    if healthy.boot(aComesUp: false, bComesUp: false).selection != .slot(.b)
      || healthy.stored != confirmed
    {
      stayed = false
    }
    index &+= 1
  }
  checks.expect(
    stayed && healthy.bootsOfA == 0,
    "a confirmed slot is booted again and again without spending a try")
  var store = healthy.store
  checks.expect(
    confirmProtectedBootSuccess(&store, slot: .a) == .rejected && healthy.stored == confirmed,
    "confirmation of a slot that was not the one booted is refused and writes nothing")
  checks.expect(
    healthy.armB() == .rejected && healthy.stored == confirmed,
    "arming the active slot is refused and writes nothing")
}

private func exhaustion(_ checks: inout Observations) -> Bool {
  // Neither slot was ever confirmed: A is armed afresh, B after it, and
  // nothing comes up.
  var machine = Machine()
  defer { machine.release() }
  checks.expect(machine.provision(confirmedA()) && machine.armB() == .armed, "B is armed")
  guard var start = machine.stored else {
    checks.fail("the armed variable is readable")
    return false
  }
  // A new installation's other slot: the tries an armed slot gets, unconfirmed.
  start.a = start.b
  checks.expect(machine.provision(start), "both slots are unconfirmed with tries")
  let total = Int(start.a.tries) &+ Int(start.b.tries)
  var boots = 0
  var reachedRecovery = false
  while boots < patience {
    let selection = machine.boot(aComesUp: false, bComesUp: false).selection
    boots &+= 1
    if selection == .recovery {
      reachedRecovery = true
      break
    }
    if selection == .persistenceUncertain { break }
  }
  checks.expect(reachedRecovery, "with both slots out of tries the machine boots recovery")
  checks.expect(
    machine.bootsOfA &+ machine.bootsOfB == total && machine.bootsOfA == Int(start.a.tries),
    "each slot was booted exactly as often as it had tries before recovery")
  let spent = machine.stored
  var stayed = true
  var index = 0
  while index < patience {
    if machine.boot(aComesUp: true, bComesUp: true).selection != .recovery
      || machine.stored != spent
    {
      stayed = false
    }
    index &+= 1
  }
  checks.expect(stayed, "abandoned slots are not booted again, whatever they would now do")

  // A confirmed slot whose boot set is refused after selection.
  var refused = Machine()
  defer { refused.release() }
  checks.expect(
    refused.provision(confirmedA()) && refused.armB() == .armed, "a third machine is armed")
  _ = refused.boot(aComesUp: true, bComesUp: true)
  let good = refused.stored
  checks.expect(good?.active == 1 && good?.b.confirmed == true, "its B is confirmed")
  var restarts = 0
  var left = false
  var stopped = false
  while restarts < patience {
    var store = refused.store
    let selection = selectProtectedBootSlot(&store, recoveryRequested: false)
    if selection != .slot(.b) {
      left = selection == .slot(.a)
      break
    }
    if chargeRefusedBootSet(&store, selection: selection) != .restart {
      stopped = true
      break
    }
    restarts &+= 1
  }
  checks.expect(
    left && !stopped && restarts > 0,
    "a confirmed slot whose boot set keeps being refused is left for the other slot")
  checks.expect(
    refused.stored?.a == good?.a, "the slot fallen back to kept its confirmation meanwhile")
  return true
}

private func powerLoss(_ checks: inout Observations) {
  // The fallback run, with power lost at each write in turn: once with the
  // write lost and once with it in the variable but unacknowledged.
  var reference = Machine()
  checks.expect(
    reference.provision(confirmedA()) && reference.armB() == .armed, "a reference run is armed")
  let granted = Int(reference.stored?.b.tries ?? 0)
  var writes = 0
  var boots = 0
  while boots < patience {
    reference.cell.pointee.writes = 0
    let selection = reference.boot(aComesUp: true, bComesUp: false).selection
    writes &+= reference.cell.pointee.writes
    boots &+= 1
    if selection == .slot(.a) { break }
  }
  let end = reference.stored
  reference.release()
  checks.expect(writes > 0 && granted > 0, "the reference run wrote the variable")

  var runs = 0
  var enteredOnUncertainWrite = 0
  var overBooted = 0
  var wrongEnd = 0
  var cutsTaken = 0
  var commits = false
  var mode = 0
  while mode < 2 {
    var cut = 0
    while cut < writes {
      var machine = Machine()
      if machine.provision(confirmedA()), machine.armB() == .armed {
        runs &+= 1
        var seen = 0
        var boots = 0
        var done = false
        while boots < patience, !done {
          // Power is lost at the `cut`-th write of the whole run.
          machine.cutPower(atWrite: cut &- seen, commits: commits)
          let selection = machine.boot(aComesUp: true, bComesUp: false).selection
          boots &+= 1
          if machine.cell.pointee.powerLost {
            cutsTaken &+= 1
            // The boot that lost power must not have entered a slot.
            if selection != .persistenceUncertain { enteredOnUncertainWrite &+= 1 }
            if selection == .slot(.b) { machine.bootsOfB &-= 1 }
            machine.restorePower()
            seen = Int.max / 2
          } else {
            if seen < Int.max / 2 { seen &+= machine.cell.pointee.writes }
            if selection == .slot(.a) { done = true }
          }
        }
        if machine.bootsOfB > granted { overBooted &+= 1 }
        if !done || machine.stored != end { wrongEnd &+= 1 }
      }
      machine.release()
      cut &+= 1
    }
    commits = true
    mode &+= 1
  }
  checks.expect(
    runs == writes &* 2 && cutsTaken == runs, "power was lost at every write, both ways")
  checks.expect(
    enteredOnUncertainWrite == 0, "no slot is entered on a write that was not read back")
  checks.expect(
    overBooted == 0, "losing power never gives the failing slot more boots than it had tries")
  checks.expect(
    wrongEnd == 0, "every run ends on the fallback slot with the variable of the uncut run")
}

private func damage(_ checks: inout Observations) {
  var machine = Machine()
  defer { machine.release() }
  var absent = machine.boot(aComesUp: true, bComesUp: true)
  checks.expect(
    absent.selection == .recovery && machine.stored == nil,
    "a machine with no protected variable boots recovery and writes none")
  checks.expect(machine.provision(confirmedA()) && machine.armB() == .armed, "the variable is armed")
  let good = machine.cell.pointee.bytes
  // Every single-bit change of the variable.
  var selectedASlot = 0
  var rewritten = 0
  var bit = 0
  while bit < 16 &* 8 {
    var damaged = good
    damaged[bit / 8] ^= UInt8(1) << UInt8(bit % 8)
    machine.cell.pointee.bytes = damaged
    absent = machine.boot(aComesUp: true, bComesUp: true)
    if absent.selection != .recovery { selectedASlot &+= 1 }
    var same = true
    var index = 0
    while index < 16 {
      if machine.cell.pointee.bytes[index] != damaged[index] { same = false }
      index &+= 1
    }
    if !same { rewritten &+= 1 }
    bit &+= 1
  }
  checks.expect(
    selectedASlot == 0, "a variable damaged in any one bit selects recovery, never a slot")
  checks.expect(rewritten == 0, "a damaged variable is left as found")
  machine.cell.pointee.bytes = good
  checks.expect(
    machine.boot(aComesUp: true, bComesUp: true).selection == .slot(.b),
    "the undamaged variable selects its armed slot again")
}

/// The four independently defined behaviour groups of `boot.ab-fallback`.
/// Each value is the exact outcome vocabulary the controller seals.
private struct BootABFallbackHealth {
  var fallback: StaticString = "incomplete"
  var exhaustion: StaticString = "incomplete"
  var powerLoss: StaticString = "incomplete"
  var damage: StaticString = "incomplete"
}

private func abFallback(_ checks: inout Observations, health: inout BootABFallbackHealth) {
  var failures = checks.failureCount
  fallback(&checks)
  health.fallback = checks.failureCount == failures ? "completed-passed" : "completed-failed"

  failures = checks.failureCount
  let exhaustionCompleted = exhaustion(&checks)
  if !exhaustionCompleted {
    health.exhaustion = checks.failureCount == failures ? "incomplete" : "failed-incomplete"
  } else {
    health.exhaustion = checks.failureCount == failures ? "completed-passed" : "completed-failed"
  }

  failures = checks.failureCount
  powerLoss(&checks)
  health.powerLoss = checks.failureCount == failures ? "completed-passed" : "completed-failed"

  failures = checks.failureCount
  damage(&checks)
  health.damage = checks.failureCount == failures ? "completed-passed" : "completed-failed"
}

private func bootHealthRow(
  _ capture: inout Capture, _ behaviour: StaticString, _ outcome: StaticString
) {
  capture.text("boot-ab-fallback")
  capture.byte(9)
  capture.text(behaviour)
  capture.byte(9)
  capture.text(outcome)
  capture.byte(10)
}

private func measuredABFallback(_ context: inout CaseContext) {
  let heap = HeapMark()
  var checks = Observations()
  var health = BootABFallbackHealth()
  abFallback(&checks, health: &health)
  let restored = heap.restored
  context.capture.text("tarwin-boot-ab-fallback-health\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  bootHealthRow(&context.capture, "fallback-countdown-and-confirmation", health.fallback)
  bootHealthRow(&context.capture, "exhaustion-recovery-and-refusal-charge", health.exhaustion)
  bootHealthRow(&context.capture, "power-loss-write-atomicity", health.powerLoss)
  bootHealthRow(&context.capture, "damage-rejection", health.damage)
  context.capture.text("end\ttarwin-boot-ab-fallback-health\n")
  checks.report(&context)
  context.expect(restored, "the heap returned to its starting state")
}

func bootAndUpdateCases() -> [GuestCase] {
  [
    GuestCase("boot.ab-fallback") { context in measuredABFallback(&context) }
  ]
}
