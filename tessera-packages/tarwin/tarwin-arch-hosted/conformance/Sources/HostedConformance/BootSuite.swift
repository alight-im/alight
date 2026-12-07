import TarwinArchHostedBoot
import TarwinArchHostedMachine
import TarwinBoot

// `boot.ab-fallback`: the protected A/B slot rules of TarwinBoot section 6.5
// executed on a hosted virtual CPU. The variable under test is deliberately
// hostile storage: it is replaced whole or not at all and can lose power at
// any write, with that write either committed or lost. No boot set is loaded
// or entered here; a boot is the production selection followed by the
// production confirmation when the selected slot comes up. Hosted evidence
// remains development evidence under HS-017.

/// The protected variable and its power.
private struct HostedBootVariable {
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

private struct HostedBootVariableStore: ProtectedSlotByteStore {
  let cell: UnsafeMutablePointer<HostedBootVariable>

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
private struct HostedBootMachine {
  let cell: UnsafeMutablePointer<HostedBootVariable>
  var bootsOfA = 0
  var bootsOfB = 0
  var recoveries = 0
  var uncertain = 0

  init() {
    cell = UnsafeMutablePointer<HostedBootVariable>.allocate(capacity: 1)
    cell.initialize(to: HostedBootVariable())
  }

  func release() {
    cell.deinitialize(count: 1)
    cell.deallocate()
  }

  var store: EncodedProtectedSlotStore<HostedBootVariableStore> {
    EncodedProtectedSlotStore(backend: HostedBootVariableStore(cell: cell))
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

private struct HostedBootObservations {
  private(set) var failures: [String] = []

  var failureCount: Int { failures.count }

  mutating func expect(_ condition: Bool, _ failure: String) {
    if !condition { failures.append(failure) }
  }

  mutating func fail(_ failure: String) {
    failures.append(failure)
  }
}

// More boots than any slot is given tries; a run still selecting the failing
// slot after this many has no fallback.
private let hostedBootPatience = 64

private func hostedConfirmedA() -> ProtectedSlotConfiguration {
  // A came up and was confirmed; B has never been installed.
  ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 0, confirmed: true), b: SlotState(tries: 0, confirmed: false))
}

private func hostedBootFallback(_ checks: inout HostedBootObservations) {
  // An update is installed in B and armed; B never comes up.
  var machine = HostedBootMachine()
  defer { machine.release() }
  checks.expect(machine.provision(hostedConfirmedA()), "the protected variable is provisioned")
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
  while boots < hostedBootPatience {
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
  while index < hostedBootPatience {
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
  var healthy = HostedBootMachine()
  defer { healthy.release() }
  checks.expect(
    healthy.provision(hostedConfirmedA()) && healthy.armB() == .armed, "a second machine is armed")
  let first = healthy.boot(aComesUp: true, bComesUp: true)
  checks.expect(
    first.selection == .slot(.b) && healthy.stored?.b.confirmed == true,
    "a slot that comes up is confirmed")
  let confirmed = healthy.stored
  stayed = true
  index = 0
  while index < hostedBootPatience {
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

private func hostedBootExhaustion(_ checks: inout HostedBootObservations) -> Bool {
  // Neither slot was ever confirmed: A is armed afresh, B after it, and
  // nothing comes up.
  var machine = HostedBootMachine()
  defer { machine.release() }
  checks.expect(machine.provision(hostedConfirmedA()) && machine.armB() == .armed, "B is armed")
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
  while boots < hostedBootPatience {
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
  while index < hostedBootPatience {
    if machine.boot(aComesUp: true, bComesUp: true).selection != .recovery
      || machine.stored != spent
    {
      stayed = false
    }
    index &+= 1
  }
  checks.expect(stayed, "abandoned slots are not booted again, whatever they would now do")

  // A confirmed slot whose boot set is refused after selection.
  var refused = HostedBootMachine()
  defer { refused.release() }
  checks.expect(
    refused.provision(hostedConfirmedA()) && refused.armB() == .armed, "a third machine is armed")
  _ = refused.boot(aComesUp: true, bComesUp: true)
  let good = refused.stored
  checks.expect(good?.active == 1 && good?.b.confirmed == true, "its B is confirmed")
  var restarts = 0
  var left = false
  var stopped = false
  while restarts < hostedBootPatience {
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

private func hostedBootPowerLoss(_ checks: inout HostedBootObservations) {
  // The fallback run, with power lost at each write in turn: once with the
  // write lost and once with it in the variable but unacknowledged.
  var reference = HostedBootMachine()
  checks.expect(
    reference.provision(hostedConfirmedA()) && reference.armB() == .armed,
    "a reference run is armed")
  let granted = Int(reference.stored?.b.tries ?? 0)
  var writes = 0
  var boots = 0
  while boots < hostedBootPatience {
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
      var machine = HostedBootMachine()
      if machine.provision(hostedConfirmedA()), machine.armB() == .armed {
        runs &+= 1
        var seen = 0
        var boots = 0
        var done = false
        while boots < hostedBootPatience, !done {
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

private func hostedBootDamage(_ checks: inout HostedBootObservations) {
  var machine = HostedBootMachine()
  defer { machine.release() }
  var absent = machine.boot(aComesUp: true, bComesUp: true)
  checks.expect(
    absent.selection == .recovery && machine.stored == nil,
    "a machine with no protected variable boots recovery and writes none")
  checks.expect(
    machine.provision(hostedConfirmedA()) && machine.armB() == .armed, "the variable is armed")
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

private enum HostedBootBehavior: String {
  case fallback = "fallback-countdown-and-confirmation"
  case exhaustion = "exhaustion-recovery-and-refusal-charge"
  case powerLoss = "power-loss-write-atomicity"
  case damage = "damage-rejection"
}

private func hostedBootEvidence(
  _ behavior: HostedBootBehavior, completed: Bool, failuresBefore: Int,
  checks: HostedBootObservations, rows: inout [String], failures: inout [String]
) {
  let outcome: String
  if !completed {
    outcome = checks.failureCount == failuresBefore ? "incomplete" : "failed-incomplete"
  } else {
    outcome = checks.failureCount == failuresBefore ? "completed-passed" : "completed-failed"
  }
  rows.append("boot-ab-fallback\t\(behavior.rawValue)\t\(outcome)")
  if outcome != "completed-passed" { failures.append(behavior.rawValue) }
}

private func runHostedBootABFallback() -> (outcome: HostedCaseOutcome?, failure: String?) {
  var checks = HostedBootObservations()
  var rows: [String] = []
  var failedBehaviors: [String] = []

  var before = checks.failureCount
  hostedBootFallback(&checks)
  hostedBootEvidence(
    .fallback, completed: true, failuresBefore: before, checks: checks,
    rows: &rows, failures: &failedBehaviors)

  before = checks.failureCount
  let exhaustionCompleted = hostedBootExhaustion(&checks)
  hostedBootEvidence(
    .exhaustion, completed: exhaustionCompleted, failuresBefore: before, checks: checks,
    rows: &rows, failures: &failedBehaviors)

  before = checks.failureCount
  hostedBootPowerLoss(&checks)
  hostedBootEvidence(
    .powerLoss, completed: true, failuresBefore: before, checks: checks,
    rows: &rows, failures: &failedBehaviors)

  before = checks.failureCount
  hostedBootDamage(&checks)
  hostedBootEvidence(
    .damage, completed: true, failuresBefore: before, checks: checks,
    rows: &rows, failures: &failedBehaviors)

  return (HostedCaseOutcome(
    status: failedBehaviors.isEmpty ? .pass : .fail,
    summary: failedBehaviors.isEmpty
      ? "protected fallback, exhaustion, power-cut and damage behavior held"
      : failedBehaviors.joined(separator: ","),
    rows: rows), nil)
}

/// The acceptance-keyed hosted A/B fallback case. It drives TarwinBoot's own
/// selection, confirmation, arming and refusal-charge functions over the
/// protected variable encoding; only the power-failing variable itself is
/// composition storage.
func makeBootABFallbackCase() -> HostedCase {
  HostedCase(
    key: "boot.ab-fallback", suite: HostedSuiteName.bootUpdate,
    title: "protected A/B fallback, confirmation, power-cut atomicity and damage rejection",
    cpuCount: 1
  ) { context in
    guard let result = context.onCPU(0, { runHostedBootABFallback() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    if let failure = result.failure {
      return .notVerified(failure)
    }
    guard var outcome = result.outcome else {
      return .notVerified("the boot fallback case produced no outcome")
    }
    if context.machine.frameFaultCount != 0 {
      outcome = HostedCaseOutcome(
        status: .fail,
        summary: "machine-frame-faults:\(context.machine.frameFaultCount)",
        rows: outcome.rows)
    }
    return outcome
  }
}


// `boot.rollback`: anti-rollback admission and floor advancement over the
// hosted secure element. The authentication bit is the verdict the boot-set
// verifier supplies; everything that decides what may raise the floor, how
// far it may move, what an older boot set is refused as, and whether the
// floor survives firmware reset is tarwin-boot's production code driving the
// secure element through its real mailbox registers.

private struct HostedRollbackFirstBoot {
  var transport = false
  var floorStartedAtZero = false
  var authenticationRefusals = false
  var onlyConfirmedAuthenticAdvance = false
  var floorAdvancedExactly = false
  var rollbackAdmission = false
  var confirmationFloorRule = false
  var rolledBackUpdateFallback = false
  var reset = false
}

private struct HostedRollbackSecondBoot {
  var transport = false
  var floorPersisted = false
  var rollbackStillRefused = false
  var floorNeverDecreases = false
  var laterConfirmedAdvance = false
}

/// A rolled-back update is never entered: selection spends each of its
/// tries, tarboot's refusal charge restarts, and the confirmed fallback slot
/// is selected exactly when the rolled-back slot is exhausted.
private func hostedRolledBackUpdateFallback(_ checks: inout HostedBootObservations) -> Bool {
  let machine = HostedBootMachine()
  defer { machine.release() }
  guard machine.provision(hostedConfirmedA()), machine.armB() == .armed,
    let armed = machine.stored
  else {
    checks.expect(false, "the rollback fallback machine arms its inactive slot")
    return false
  }
  let granted = Int(armed.b.tries)
  var selectedRolledBack = 0
  var refusedRolledBack = 0
  var restarts = 0
  var wrongAdmission = 0
  var fellBack = false

  restartLoop: while restarts < hostedBootPatience {
    var store = machine.store
    let selection = selectProtectedBootSlot(&store, recoveryRequested: false)
    switch selection {
    case .slot(.b):
      selectedRolledBack &+= 1
      // The boot-set verifier authenticated the image but reports security
      // version 4 to a machine whose monotonic floor is already 5.
      if bootSetError(true, version: 4, floor: 5) == 2,
        chargeRefusedBootSet(&store, selection: selection) == .restart
      {
        refusedRolledBack &+= 1
      } else {
        wrongAdmission &+= 1
      }
      restarts &+= 1
    case .slot(.a):
      fellBack = true
      break restartLoop
    case .recovery, .persistenceUncertain:
      wrongAdmission &+= 1
      restarts &+= 1
    }
  }

  let holds = granted > 0 && selectedRolledBack == granted
    && refusedRolledBack == granted && wrongAdmission == 0 && fellBack
    && machine.stored?.active == 0 && machine.stored?.b.tries == 0
    && machine.stored?.b.confirmed == false && machine.stored?.a.confirmed == true
  checks.expect(
    holds,
    "a rolled-back update spends exactly its tries, is never entered and falls back")
  return holds
}

/// The first boot: refuse floor movement for anything but the same
/// authenticated confirmed slot, advance to its security version through the
/// monotonic counter, then reset through firmware.
private func hostedRollbackFirstBoot(
  _ context: HostedCaseContext, _ checks: inout HostedBootObservations
) -> HostedRollbackFirstBoot? {
  let machine = context.machine
  let configuration = HostedSecureElementConfiguration(
    firmwareMeasurement: [UInt8](repeating: 0x42, count: 32),
    counterCount: 2, slotCount: 2,
    operationMicroseconds: 1, writeMicroseconds: 1)
  guard machine.resetDomain.installSecureElement(configuration) != nil else {
    return nil
  }
  return context.onCPU(0, {
    var result = HostedRollbackFirstBoot()
    var scratch = [UInt8](repeating: 0, count: 1024)
    scratch.withUnsafeMutableBytes { scratchBytes in
      guard let window = HostedSecureElementMailbox(machine: machine),
        var element = SecureElementMailbox(registers: window, scratch: scratchBytes, pollLimit: 32)
      else {
        checks.expect(false, "tarwin-boot's secure-element driver binds the hosted mailbox")
        return
      }
      result.transport = true
      result.floorStartedAtZero = element.counter(0) == 0
      checks.expect(
        result.floorStartedAtZero, "a new installation's anti-rollback counter starts at zero")

      // Authentication failure is TARWIN-B0001 whatever the floor; an
      // authenticated boot set below the floor is TARWIN-B0002.
      result.authenticationRefusals = bootSetError(false, version: 9, floor: 0) == 1
        && bootSetError(true, version: 0, floor: 1) == 2
        && bootSetError(true, version: 1, floor: 1) == 0
        && bootSetError(true, version: 2, floor: 1) == 0
      checks.expect(
        result.authenticationRefusals,
        "production admission distinguishes authentication failure, rollback and admission")

      // Neither confirmation without authentication, authentication without
      // confirmation, nor malformed slot state may touch the counter.
      let unconfirmed = advanceConfirmedSlotSecurityFloor(
        secureElement: &element, counter: 0,
        slot: SlotState(tries: 3, confirmed: false), authenticated: true, version: 5)
      let unauthenticated = advanceConfirmedSlotSecurityFloor(
        secureElement: &element, counter: 0,
        slot: SlotState(tries: 0, confirmed: true), authenticated: false, version: 5)
      let malformed = advanceConfirmedSlotSecurityFloor(
        secureElement: &element, counter: 0,
        slot: SlotState(tries: 4, confirmed: true), authenticated: true, version: 5)
      result.onlyConfirmedAuthenticAdvance = !unconfirmed && !unauthenticated && !malformed
        && element.counter(0) == 0
      checks.expect(
        result.onlyConfirmedAuthenticAdvance,
        "only the same authenticated confirmed boot can advance the floor")

      result.floorAdvancedExactly = advanceConfirmedSlotSecurityFloor(
        secureElement: &element, counter: 0,
        slot: SlotState(tries: 0, confirmed: true), authenticated: true, version: 5)
        && element.counter(0) == 5
      checks.expect(
        result.floorAdvancedExactly,
        "a confirmed authentic version-5 boot raises the secure-element floor exactly to five")

      result.rollbackAdmission = bootSetError(true, version: 4, floor: 5) == 2
        && bootSetError(true, version: 5, floor: 5) == 0
        && bootSetError(true, version: 6, floor: 5) == 0
        && bootSetError(false, version: 6, floor: 5) == 1
      checks.expect(
        result.rollbackAdmission,
        "after the advance, an older boot set is rollback while equal and newer are admitted")

      // The pure admission-state rule agrees with the device transition:
      // confirmation and authentication together can only raise or keep the
      // floor, never lower it; either one missing leaves it unchanged.
      result.confirmationFloorRule = confirmedFloor(
        5, version: 4, authenticated: true, confirmed: true) == 5
        && confirmedFloor(5, version: 6, authenticated: false, confirmed: true) == 5
        && confirmedFloor(5, version: 6, authenticated: true, confirmed: false) == 5
        && confirmedFloor(5, version: 6, authenticated: true, confirmed: true) == 6
      checks.expect(
        result.confirmationFloorRule,
        "the floor admission rule is monotonic and bound to confirmed authentication")

      result.rolledBackUpdateFallback = hostedRolledBackUpdateFallback(&checks)

      result.reset = machine.reset(.warm)
      checks.expect(result.reset, "the first boot resets through firmware")
    }
    return result
  })
}

/// The next boot on the same platform: non-volatile rollback state survived
/// the warm reset, still refuses the old train, cannot be driven backwards,
/// and advances again only for a later confirmed authentic boot.
private func hostedRollbackSecondBoot(
  _ domain: HostedResetDomain, _ checks: inout HostedBootObservations
) -> HostedRollbackSecondBoot? {
  guard let machine = HostedMachine(
    cpuCount: 1, counter: .manual(start: 2_000), resetDomain: domain)
  else { return nil }
  return machine.run(cpu: 0, {
    var result = HostedRollbackSecondBoot()
    var scratch = [UInt8](repeating: 0, count: 1024)
    scratch.withUnsafeMutableBytes { scratchBytes in
      guard let window = HostedSecureElementMailbox(machine: machine),
        var element = SecureElementMailbox(registers: window, scratch: scratchBytes, pollLimit: 32)
      else {
        checks.expect(false, "the second boot's secure-element driver binds the hosted mailbox")
        return
      }
      result.transport = true
      result.floorPersisted = element.counter(0) == 5
      checks.expect(
        result.floorPersisted, "the anti-rollback counter survives the warm reset")
      result.rollbackStillRefused = bootSetError(true, version: 4, floor: 5) == 2
        && bootSetError(true, version: 5, floor: 5) == 0
      checks.expect(
        result.rollbackStillRefused,
        "the older train remains rollback and the confirmed train remains admitted after reset")

      let decrease = advanceConfirmedSlotSecurityFloor(
        secureElement: &element, counter: 0,
        slot: SlotState(tries: 0, confirmed: true), authenticated: true, version: 4)
      result.floorNeverDecreases = !decrease && element.counter(0) == 5
      checks.expect(
        result.floorNeverDecreases,
        "even confirmed authentication of an older version cannot move the counter backwards")

      result.laterConfirmedAdvance = advanceConfirmedSlotSecurityFloor(
        secureElement: &element, counter: 0,
        slot: SlotState(tries: 0, confirmed: true), authenticated: true, version: 7)
        && element.counter(0) == 7
        && bootSetError(true, version: 5, floor: 7) == 2
        && bootSetError(true, version: 7, floor: 7) == 0
      checks.expect(
        result.laterConfirmedAdvance,
        "a later confirmed authentic train advances the persisted floor and supersedes the old one")
    }
    return result
  })
}

private func hostedRollbackEvidence(
  _ behavior: String, completed: Bool, failuresBefore: Int,
  checks: HostedBootObservations, rows: inout [String], failures: inout [String]
) {
  let outcome: String
  if !completed {
    outcome = checks.failureCount == failuresBefore ? "incomplete" : "failed-incomplete"
  } else {
    outcome = checks.failureCount == failuresBefore ? "completed-passed" : "completed-failed"
  }
  rows.append("boot-rollback\t\(behavior)\t\(outcome)")
  if outcome != "completed-passed" { failures.append(behavior) }
}

private func runHostedBootRollback(context: HostedCaseContext) -> (
  outcome: HostedCaseOutcome?, failure: String?
) {
  var checks = HostedBootObservations()
  var rows: [String] = []
  var failedBehaviors: [String] = []

  var before = checks.failureCount
  guard let first = hostedRollbackFirstBoot(context, &checks) else {
    return (nil, "the platform refused its secure element or first cpu entry")
  }
  let firstCompleted = first.transport && first.floorStartedAtZero
    && first.authenticationRefusals && first.onlyConfirmedAuthenticAdvance
    && first.floorAdvancedExactly && first.rollbackAdmission
    && first.confirmationFloorRule && first.rolledBackUpdateFallback && first.reset
  hostedRollbackEvidence(
    "confirmed-authenticated-advance", completed: firstCompleted, failuresBefore: before,
    checks: checks, rows: &rows, failures: &failedBehaviors)

  before = checks.failureCount
  guard context.machine.isReset else {
    hostedRollbackEvidence(
      "monotonic-floor-across-reset", completed: false, failuresBefore: before,
      checks: checks, rows: &rows, failures: &failedBehaviors)
    rows.append("boot-update-behavior\trollback-protection\tcompleted-failed")
    return (HostedCaseOutcome(
      status: .fail,
      summary: "the first boot did not reset, so no second boot was observed",
      rows: rows), nil)
  }
  guard context.machine.powerOff() else {
    return (nil, "the reset machine refused host teardown")
  }
  guard let second = hostedRollbackSecondBoot(context.machine.resetDomain, &checks) else {
    return (nil, "the second boot refused its machine or cpu entry")
  }
  let secondCompleted = second.transport && second.floorPersisted
    && second.rollbackStillRefused && second.floorNeverDecreases
    && second.laterConfirmedAdvance
  hostedRollbackEvidence(
    "monotonic-floor-across-reset", completed: secondCompleted, failuresBefore: before,
    checks: checks, rows: &rows, failures: &failedBehaviors)

  let rollbackHolds = failedBehaviors.isEmpty
  rows.append(
    "boot-update-behavior\trollback-protection\t"
      + (rollbackHolds ? "completed-passed" : "completed-failed"))
  return (HostedCaseOutcome(
    status: rollbackHolds ? .pass : .fail,
    summary: rollbackHolds
      ? "rollback admission and the monotonic floor held across a warm reset"
      : failedBehaviors.joined(separator: ","),
    rows: rows), nil)
}

/// The acceptance-keyed hosted rollback case. It uses the production secure
/// element mailbox driver and tarwin-boot's confirmed-slot floor operation;
/// the hosted part supplies the monotonic non-volatile counter.
func makeBootRollbackCase() -> HostedCase {
  HostedCase(
    key: "boot.rollback", suite: HostedSuiteName.bootUpdate,
    title: "anti-rollback admission, floor advancement and persistence across reset",
    cpuCount: 1
  ) { context in
    let result = runHostedBootRollback(context: context)
    if let failure = result.failure {
      return .notVerified(failure)
    }
    guard var outcome = result.outcome else {
      return .notVerified("the rollback case produced no outcome")
    }
    if context.machine.frameFaultCount != 0 {
      outcome = HostedCaseOutcome(
        status: .fail,
        summary: "machine-frame-faults:\(context.machine.frameFaultCount)",
        rows: outcome.rows)
    }
    return outcome
  }
}

func bootUpdateCases() -> [HostedCase] {
  [
    makeBootABFallbackCase(), makeBootRollbackCase(),
    makeHostedProcessorStartupCase(), makeHostedFramebufferConsoleCase(),
    makeHostedRuntimeServicesCase(), makeHostedSerialConsoleCase(),
  ]
}
