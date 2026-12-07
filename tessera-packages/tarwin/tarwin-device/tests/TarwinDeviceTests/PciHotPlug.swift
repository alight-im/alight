import Foundation
import TarwinDevice
import XCTest

/// A port's hot-plug slot and the card in it, as the registers behave under
/// PCI Express r6 §6.7: events latch until written with one, a command
/// completes some time after the write, the link trains after power, and a
/// function is not to be asked anything for 100 ms after that.
private final class SlotMachine {
  var clock: UInt64 = 5_000_000_000
  var hasButton = true, hasPower = true, hasIndicators = true
  var hasMrl = false, hasInterlock = false
  var noCommandCompleted = false, linkReporting = true
  /// Power off, both indicators off.
  var control: UInt16 = 0x07c0
  var latched: UInt16 = 0
  var cardPresent = false
  var mrlOpen = false
  var interlockEngaged = false
  var portPresent = true
  var identity: UInt32 = 0x1042_1af4
  var trainingNanoseconds: UInt64 = 20_000_000
  var linkBroken = false
  var deafNanoseconds: UInt64 = 0
  /// Nil: the port never completes a command.
  var completionNanoseconds: UInt64? = 1_000_000
  /// Runs once, right after the next acknowledgement of latched events.
  var afterAcknowledge: (() -> Void)?

  private var commandAt: UInt64?
  private var poweredAt: UInt64?
  private var offAt: UInt64?
  private var linkWasActive = false
  private var linkUpAt: UInt64 = 0

  var writesWhileBusy = 0, touchedTooEarly = 0, repoweredTooSoon = 0, askedWithoutLink = 0
  var badInterlockWrites = 0, interlockToggles = 0
  var controlWrites = 0, services = 0, accesses = 0

  var powered: Bool { !hasPower || control & 0x400 == 0 }
  var powerIndicator: UInt16 { control >> 8 & 3 }
  var attentionIndicator: UInt16 { control >> 6 & 3 }
  private var linkActive: Bool {
    guard powered, cardPresent, !(hasMrl && mrlOpen), !linkBroken, let poweredAt else { return false }
    return clock >= poweredAt + trainingNanoseconds
  }
  /// Bring the latches up to the clock.
  func refresh() {
    if let commandAt, let completionNanoseconds, clock >= commandAt + completionNanoseconds {
      latched |= 0x10
      self.commandAt = nil
    }
    let active = linkActive
    if active != linkWasActive {
      linkWasActive = active
      if active { linkUpAt = poweredAt! + trainingNanoseconds }
      latched |= 0x100
    }
  }
  /// The next instant the registers change by themselves.
  var nextChange: UInt64? {
    var next: UInt64?
    if let commandAt, let completionNanoseconds { next = commandAt + completionNanoseconds }
    if powered, cardPresent, !linkBroken, let poweredAt, !linkWasActive {
      next = min(next ?? .max, poweredAt + trainingNanoseconds)
    }
    return next
  }
  var interrupt: Bool {
    refresh()
    guard control & 0x20 != 0 else { return false }
    var mask: UInt16 = 0
    if control & 0x01 != 0 { mask |= 0x01 }
    if control & 0x02 != 0 { mask |= 0x02 }
    if control & 0x04 != 0 { mask |= 0x04 }
    if control & 0x08 != 0 { mask |= 0x08 }
    if control & 0x10 != 0 { mask |= 0x10 }
    if control & 0x1000 != 0 { mask |= 0x100 }
    return latched & mask != 0
  }

  // The hand.
  func insert() {
    refresh()
    cardPresent = true
    if !hasPower { poweredAt = clock }
    latched |= 0x08
  }
  func pull() {
    refresh()
    cardPresent = false
    latched |= 0x08
    refresh()
  }
  func press() { latched |= 0x01 }
  func powerFault() { latched |= 0x02 }
  func openLatch() {
    refresh()
    guard !mrlOpen else { return }
    mrlOpen = true
    latched |= 0x04
    refresh()
  }
  func closeLatch() {
    refresh()
    guard mrlOpen else { return }
    mrlOpen = false
    latched |= 0x04
    refresh()
  }
  /// A card firmware brought up before the kernel started.
  func bootWithCard() {
    cardPresent = true
    control = 0x0000 | 0x0100 | 0x00c0
    poweredAt = 0
    linkWasActive = true
    linkUpAt = 0
  }

  func read(_ target: PciResetTarget, _ offset: UInt32) -> UInt32? {
    precondition(offset & 3 == 0 && offset < 256)
    accesses += 1
    refresh()
    if target == .function {
      guard offset == 0 else { return nil }
      guard linkActive else {
        askedWithoutLink += 1
        return nil
      }
      if clock < linkUpAt + 100_000_000 { touchedTooEarly += 1 }
      guard clock >= linkUpAt + deafNanoseconds else { return nil }
      return identity
    }
    guard portPresent else { return nil }
    switch offset {
    case 0x00: return 0x000c_1b36
    case 0x04: return 0x0010_0000
    case 0x34: return 0x40
    case 0x40: return 0x0142_0010  // root port, slot implemented
    case 0x4c: return linkReporting ? 1 << 20 : 0
    case 0x50: return linkActive ? 1 << 29 : 0
    case 0x54:
      var slot: UInt32 = 0x40 | 7 << 19
      if hasButton { slot |= 0x01 }
      if hasPower { slot |= 0x02 }
      if hasMrl { slot |= 0x04 }
      if hasIndicators { slot |= 0x18 }
      if hasInterlock { slot |= 1 << 17 }
      if noCommandCompleted { slot |= 1 << 18 }
      return slot
    case 0x58:
      var levels: UInt16 = cardPresent ? 0x40 : 0
      if hasMrl, mrlOpen { levels |= 0x20 }
      if hasInterlock, interlockEngaged { levels |= 0x80 }
      return UInt32(control) | UInt32(latched | levels) << 16
    default: return 0
    }
  }
  func write16(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt16) {
    precondition(target == .bridge)
    accesses += 1
    refresh()
    if offset == 0x5a {
      latched &= ~value
      if let hook = afterAcknowledge {
        afterAcknowledge = nil
        hook()
      }
      return
    }
    precondition(offset == 0x58)
    controlWrites += 1
    if commandAt != nil, !noCommandCompleted { writesWhileBusy += 1 }
    if value & 0x0800 != 0, !hasInterlock { badInterlockWrites += 1 }
    let wasPowered = powered
    control = value & ~0x0800
    if value & 0x0800 != 0, hasInterlock {
      interlockEngaged.toggle()
      interlockToggles += 1
    }
    if !noCommandCompleted { commandAt = clock }
    if hasPower, powered != wasPowered {
      if powered {
        if let offAt, clock < offAt + 1_000_000_000 { repoweredTooSoon += 1 }
        poweredAt = clock
      } else {
        poweredAt = nil
        offAt = clock
      }
    }
    refresh()
  }
}

private struct SlotBus: PciResetBus {
  let machine: SlotMachine
  func now() -> UInt64 { machine.clock }
  mutating func read32(_ target: PciResetTarget, _ offset: UInt32) -> UInt32? {
    machine.read(target, offset)
  }
  mutating func write32(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt32) {
    XCTFail("the controller writes words only")
  }
  mutating func write16(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt16) {
    machine.write16(target, offset, value)
  }
}

private func makeSlot(_ machine: SlotMachine) -> PciHotPlugSlot<SlotBus> {
  let facts = PciHotPlugSlotFacts.discover(read: { machine.read(.bridge, $0) })!
  var slot = PciHotPlugSlot(bus: SlotBus(machine: machine), facts: facts)
  XCTAssertTrue(slot.start())
  return slot
}

/// Run the slot for `nanoseconds` the way a kernel does: `service` on the
/// port's interrupt and at `wake`, nothing in between.
private func runSlot(
  _ slot: inout PciHotPlugSlot<SlotBus>, _ machine: SlotMachine, for nanoseconds: UInt64,
  onEvent: (PciHotPlugEvent, inout PciHotPlugSlot<SlotBus>) -> Void = { _, _ in }
) -> [PciHotPlugEvent] {
  var events: [PciHotPlugEvent] = []
  let end = machine.clock + nanoseconds
  while true {
    if machine.interrupt || (slot.wake ?? .max) <= machine.clock {
      machine.services += 1
      let event = slot.service()
      if event != .none {
        events.append(event)
        onEvent(event, &slot)
        if case .failed(.port) = event { return events }
      }
      if machine.services >= 100_000 {
        XCTFail("the slot spins in \(slot.phase), wake \(String(describing: slot.wake)) at \(machine.clock)")
        return events
      }
      // Time passes while the kernel works.
      machine.clock += 1_000
      continue
    }
    let next = min(slot.wake ?? .max, machine.nextChange ?? .max, end)
    guard machine.clock < end else { return events }
    machine.clock = max(next, machine.clock + 1)
  }
}

final class PciHotPlugTests: XCTestCase {
  private func assertClean(_ machine: SlotMachine, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(machine.writesWhileBusy, 0, "a command was written over another", file: file, line: line)
    XCTAssertEqual(machine.touchedTooEarly, 0, "a function was asked too early", file: file, line: line)
    XCTAssertEqual(machine.repoweredTooSoon, 0, "power came back too soon", file: file, line: line)
    XCTAssertEqual(machine.askedWithoutLink, 0, "a function was asked without a link", file: file, line: line)
    XCTAssertEqual(machine.badInterlockWrites, 0, "the interlock pulse was written on a slot without one", file: file, line: line)
  }

  func testOnlyAHotPlugCapableSlotIsDiscovered() {
    let machine = SlotMachine()
    machine.hasMrl = true
    machine.hasInterlock = true
    let facts = PciHotPlugSlotFacts.discover(read: { machine.read(.bridge, $0) })
    XCTAssertEqual(facts?.physicalSlot, 7)
    XCTAssertEqual(facts?.attentionButton, true)
    XCTAssertEqual(facts?.mrlSensor, true)
    XCTAssertEqual(facts?.electromechanicalInterlock, true)
    // An endpoint, a port without a slot, a slot that is not hot-plug
    // capable, a looping list and an absent function have none.
    func changed(_ change: @escaping (UInt32, UInt32?) -> UInt32?) -> PciHotPlugSlotFacts? {
      PciHotPlugSlotFacts.discover(read: { change($0, machine.read(.bridge, $0)) })
    }
    XCTAssertNil(changed { $0 == 0x40 ? 0x0002_0010 : $1 })
    XCTAssertNil(changed { $0 == 0x40 ? 0x0042_0010 : $1 })
    XCTAssertNil(changed { $0 == 0x54 ? $1! & ~0x40 : $1 })
    XCTAssertNil(changed { $0 == 0x40 ? 0x0142_4005 : $1 })
    XCTAssertNil(changed { $0 == 0 ? nil : $1 })
    XCTAssertNil(changed { $0 == 0x34 ? 0x20 : $1 })
  }

  func testACardArrivesOncePoweredLinkedAndAnswering() {
    let machine = SlotMachine()
    machine.deafNanoseconds = 400_000_000
    var slot = makeSlot(machine)
    XCTAssertEqual(runSlot(&slot, machine, for: 50_000_000), [])
    XCTAssertFalse(machine.powered)
    machine.insert()
    machine.press()  // some ports press the button for the user
    let started = machine.clock
    var arrivedAt: UInt64 = 0
    let events = runSlot(&slot, machine, for: 3_000_000_000) { _, _ in arrivedAt = machine.clock }
    XCTAssertEqual(events, [.arrived])
    XCTAssertGreaterThanOrEqual(arrivedAt - started, 400_000_000)
    XCTAssertLessThan(arrivedAt - started, 600_000_000)
    XCTAssertTrue(machine.powered)
    XCTAssertEqual(machine.powerIndicator, 1)
    XCTAssertEqual(slot.phase, .on)
    XCTAssertNil(slot.wake)
    XCTAssertLessThan(machine.services, 200)
    assertClean(machine)
  }

  func testAnOpenRetentionLatchIsAbsenceAndClosingItArrives() {
    let machine = SlotMachine()
    machine.hasMrl = true
    machine.mrlOpen = true
    var slot = makeSlot(machine)
    machine.insert()
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [])
    XCTAssertFalse(machine.powered)
    XCTAssertEqual(slot.phase, .empty)
    machine.closeLatch()
    XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [.arrived])
    XCTAssertTrue(machine.powered)
    machine.openLatch()
    let writes = machine.controlWrites
    XCTAssertEqual(slot.service(), .removed(.surprise))
    XCTAssertEqual(machine.controlWrites, writes, "removal is reported before slot state is written")
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [])
    XCTAssertFalse(machine.powered)
    XCTAssertEqual(slot.phase, .empty)
    machine.closeLatch()
    XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [.arrived])
    assertClean(machine)
  }

  func testTheInterlockFollowsServiceAuthorityExactlyOncePerTransition() {
    let machine = SlotMachine()
    machine.hasInterlock = true
    machine.noCommandCompleted = true
    machine.bootWithCard()
    var slot = makeSlot(machine)
    XCTAssertEqual(runSlot(&slot, machine, for: 10_000_000), [])
    XCTAssertTrue(machine.interlockEngaged)
    XCTAssertEqual(machine.interlockToggles, 1)
    machine.press()
    XCTAssertEqual(runSlot(&slot, machine, for: 6_000_000_000), [.removalRequested])
    XCTAssertTrue(machine.interlockEngaged, "the card stays locked while its driver is stopped")
    XCTAssertEqual(machine.interlockToggles, 1)
    XCTAssertTrue(slot.release())
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [.removed(.orderly)])
    XCTAssertFalse(machine.interlockEngaged)
    XCTAssertEqual(machine.interlockToggles, 2)
    machine.press()
    XCTAssertEqual(runSlot(&slot, machine, for: 8_000_000_000), [.arrived])
    XCTAssertTrue(machine.interlockEngaged)
    XCTAssertEqual(machine.interlockToggles, 3)
    machine.pull()
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [.removed(.surprise)])
    XCTAssertFalse(machine.interlockEngaged)
    XCTAssertEqual(machine.interlockToggles, 4)
    assertClean(machine)
  }

  func testStartAdoptsAnAlreadyEngagedInterlockWithoutTogglingItOpen() {
    let machine = SlotMachine()
    machine.hasInterlock = true
    machine.interlockEngaged = true
    machine.bootWithCard()
    var slot = makeSlot(machine)
    XCTAssertEqual(runSlot(&slot, machine, for: 10_000_000), [])
    XCTAssertTrue(machine.interlockEngaged)
    XCTAssertEqual(machine.interlockToggles, 0)
    assertClean(machine)
  }


  func testStartKeepsAnUnpoweredCardsEngagedInterlockClosed() {
    let machine = SlotMachine()
    machine.hasInterlock = true
    machine.interlockEngaged = true
    machine.cardPresent = true
    var slot = makeSlot(machine)
    XCTAssertEqual(machine.interlockToggles, 0, "takeover is not a removal and must not unlock the card")
    XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [.arrived])
    XCTAssertTrue(machine.interlockEngaged)
    XCTAssertEqual(machine.interlockToggles, 0)
    assertClean(machine)
  }

  func testTheButtonAsksForRemovalAfterTheAbortIntervalAndReleaseTakesPower() {
    let machine = SlotMachine()
    machine.bootWithCard()
    var slot = makeSlot(machine)
    XCTAssertEqual(runSlot(&slot, machine, for: 10_000_000), [])
    XCTAssertEqual(slot.phase, .on)
    // A second press inside the interval cancels.
    machine.press()
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [])
    XCTAssertEqual(machine.powerIndicator, 2)
    machine.press()
    XCTAssertEqual(runSlot(&slot, machine, for: 8_000_000_000), [])
    XCTAssertEqual(machine.powerIndicator, 1)
    XCTAssertEqual(slot.phase, .on)
    // One press, left alone.
    machine.press()
    let pressed = machine.clock
    var asked: UInt64 = 0
    XCTAssertEqual(
      runSlot(&slot, machine, for: 8_000_000_000) { _, _ in asked = machine.clock }, [.removalRequested])
    XCTAssertGreaterThanOrEqual(asked - pressed, 5_000_000_000)
    // Power stays until the driver is stopped, however long that takes.
    XCTAssertEqual(runSlot(&slot, machine, for: 30_000_000_000), [])
    XCTAssertTrue(machine.powered)
    XCTAssertFalse(slot.eject())
    XCTAssertTrue(slot.release())
    XCTAssertFalse(slot.release())
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [.removed(.orderly)])
    XCTAssertFalse(machine.powered)
    XCTAssertEqual(machine.powerIndicator, 3)
    XCTAssertEqual(slot.phase, .unpowered)
    // The card is still in the slot: the button brings it back, and taking
    // it out is no news.
    machine.press()
    XCTAssertEqual(runSlot(&slot, machine, for: 8_000_000_000), [.arrived])
    XCTAssertTrue(slot.eject())
    XCTAssertTrue(slot.release())
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [.removed(.orderly)])
    machine.pull()
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [])
    XCTAssertEqual(slot.phase, .empty)
    assertClean(machine)
  }

  func testACardThatGoesAwayIsReportedBeforeAnythingIsWritten() {
    // While on, while the button's interval runs, and while the owner
    // stops the driver.
    for stage in 0..<3 {
      let machine = SlotMachine()
      machine.bootWithCard()
      var slot = makeSlot(machine)
      _ = runSlot(&slot, machine, for: 10_000_000)
      if stage >= 1 {
        machine.press()
        let events = runSlot(&slot, machine, for: stage == 1 ? 1_000_000_000 : 6_000_000_000)
        XCTAssertEqual(events, stage == 1 ? [] : [.removalRequested])
      }
      machine.pull()
      let writes = machine.controlWrites
      XCTAssertEqual(slot.service(), .removed(.surprise))
      XCTAssertEqual(machine.controlWrites, writes)
      XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [])
      XCTAssertFalse(machine.powered)
      XCTAssertEqual(slot.phase, .empty)
      XCTAssertFalse(slot.release())
      // The next card is a new arrival.
      machine.insert()
      XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [.arrived])
      assertClean(machine)
    }
  }

  func testACardPulledBetweenTheAcknowledgementAndTheLevelsIsReportedOnce() {
    let machine = SlotMachine()
    machine.bootWithCard()
    var slot = makeSlot(machine)
    _ = runSlot(&slot, machine, for: 10_000_000)
    machine.press()
    machine.afterAcknowledge = { machine.pull() }
    XCTAssertEqual(runSlot(&slot, machine, for: 10_000_000_000), [.removed(.surprise)])
    XCTAssertEqual(slot.phase, .empty)
    assertClean(machine)
  }

  func testALostLinkIsARemovalAndTheCardIsBroughtUpAgain() {
    let machine = SlotMachine()
    machine.bootWithCard()
    var slot = makeSlot(machine)
    _ = runSlot(&slot, machine, for: 10_000_000)
    machine.linkBroken = true
    machine.refresh()
    XCTAssertEqual(runSlot(&slot, machine, for: 500_000_000), [.removed(.surprise)])
    machine.linkBroken = false
    XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [.arrived])
    // A link that stays down ends with the slot off and its fault shown.
    machine.linkBroken = true
    machine.refresh()
    XCTAssertEqual(runSlot(&slot, machine, for: 6_000_000_000), [.removed(.surprise), .failed(.link)])
    XCTAssertFalse(machine.powered)
    XCTAssertEqual(machine.attentionIndicator, 1)
    XCTAssertEqual(slot.phase, .unpowered)
    XCTAssertNil(slot.wake)
    // The user reseats the card.
    machine.linkBroken = false
    machine.pull()
    _ = runSlot(&slot, machine, for: 100_000_000)
    machine.insert()
    XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [.arrived])
    XCTAssertEqual(machine.attentionIndicator, 3)
    assertClean(machine)
  }

  func testACardThatNeverAnswersAndAPowerFaultLeaveTheSlotOff() {
    let machine = SlotMachine()
    var slot = makeSlot(machine)
    machine.deafNanoseconds = .max / 2
    machine.insert()
    XCTAssertEqual(runSlot(&slot, machine, for: 5_000_000_000), [.failed(.card)])
    XCTAssertFalse(machine.powered)
    machine.deafNanoseconds = 0
    machine.press()
    XCTAssertEqual(runSlot(&slot, machine, for: 8_000_000_000), [.arrived])
    machine.powerFault()
    XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [.removed(.surprise), .failed(.power)])
    XCTAssertFalse(machine.powered)
    XCTAssertEqual(slot.phase, .unpowered)
    assertClean(machine)
  }

  func testACardPulledWhileItComesUpWasNeverThere() {
    let machine = SlotMachine()
    machine.trainingNanoseconds = 300_000_000
    var slot = makeSlot(machine)
    machine.insert()
    XCTAssertEqual(runSlot(&slot, machine, for: 100_000_000), [])
    XCTAssertTrue(machine.powered)
    machine.pull()
    XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [])
    XCTAssertFalse(machine.powered)
    XCTAssertEqual(slot.phase, .empty)
    machine.insert()
    XCTAssertEqual(runSlot(&slot, machine, for: 3_000_000_000), [.arrived])
    assertClean(machine)
  }

  func testCommandsWaitForEachOtherOnEveryKindOfPort() {
    // A slow port, a port that never completes, and one that says it
    // completes nothing.
    for kind in 0..<3 {
      let machine = SlotMachine()
      switch kind {
      case 0: machine.completionNanoseconds = 700_000_000
      case 1: machine.completionNanoseconds = nil
      default: machine.noCommandCompleted = true
      }
      var slot = makeSlot(machine)
      machine.insert()
      XCTAssertEqual(runSlot(&slot, machine, for: 10_000_000_000), [.arrived], "\(kind)")
      machine.press()
      let events = runSlot(&slot, machine, for: 12_000_000_000) { event, slot in
        if event == .removalRequested { XCTAssertTrue(slot.release()) }
      }
      XCTAssertEqual(events, [.removalRequested, .removed(.orderly)], "\(kind)")
      XCTAssertFalse(machine.powered)
      if kind != 1 { assertClean(machine) }
      XCTAssertEqual(machine.touchedTooEarly, 0)
    }
  }

  func testAPortWithoutButtonControllerIndicatorsOrLinkReporting() {
    let machine = SlotMachine()
    machine.hasButton = false
    machine.hasPower = false
    machine.hasIndicators = false
    machine.linkReporting = false
    var slot = makeSlot(machine)
    machine.insert()
    let inserted = machine.clock
    var arrived: UInt64 = 0
    XCTAssertEqual(runSlot(&slot, machine, for: 5_000_000_000) { _, _ in arrived = machine.clock }, [.arrived])
    // With no link report the card is given the whole second.
    XCTAssertGreaterThanOrEqual(arrived - inserted, 1_000_000_000)
    machine.press()
    XCTAssertEqual(runSlot(&slot, machine, for: 8_000_000_000), [])
    XCTAssertTrue(slot.eject())
    XCTAssertTrue(slot.release())
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [.removed(.orderly)])
    machine.pull()
    XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [])
    XCTAssertEqual(slot.phase, .empty)
    XCTAssertEqual(machine.touchedTooEarly, 0)
  }

  func testAReplacementOrFlapBetweenLooksIsStillTheOldCardsRemoval() {
    let machine = SlotMachine()
    machine.hasMrl = true
    machine.bootWithCard()
    var slot = makeSlot(machine)
    XCTAssertEqual(runSlot(&slot, machine, for: 10_000_000), [])
    machine.pull()
    machine.insert()
    XCTAssertEqual(slot.service(), .removed(.surprise))
    XCTAssertEqual(runSlot(&slot, machine, for: 5_000_000_000), [.arrived])
    XCTAssertEqual(slot.phase, .on)

    machine.openLatch()
    machine.closeLatch()
    machine.clock += machine.trainingNanoseconds
    XCTAssertEqual(slot.service(), .removed(.surprise))
    XCTAssertEqual(runSlot(&slot, machine, for: 5_000_000_000), [.arrived])

    machine.linkBroken = true
    machine.refresh()
    machine.linkBroken = false
    machine.refresh()
    XCTAssertEqual(slot.service(), .removed(.surprise))
    XCTAssertEqual(runSlot(&slot, machine, for: 5_000_000_000), [.arrived])
    assertClean(machine)
  }

  func testAPortThatIsGoneIsReportedAndNothingIsWritten() {
    let machine = SlotMachine()
    machine.bootWithCard()
    var slot = makeSlot(machine)
    _ = runSlot(&slot, machine, for: 10_000_000)
    machine.portPresent = false
    let writes = machine.controlWrites
    XCTAssertEqual(slot.service(), .failed(.port))
    XCTAssertEqual(machine.controlWrites, writes)
  }

  func testQuiesceSilencesTheSlot() {
    let machine = SlotMachine()
    machine.bootWithCard()
    var slot = makeSlot(machine)
    _ = runSlot(&slot, machine, for: 10_000_000)
    slot.quiesce()
    machine.clock += 10_000_000
    machine.pull()
    XCTAssertFalse(machine.interrupt)
    XCTAssertEqual(slot.service(), .none)
  }

  /// A hand that inserts, pulls and presses at random: every arrival is
  /// followed by exactly one removal before the next, a removal is only
  /// orderly after a request, and the port's rules hold throughout.
  func testRandomHandsKeepArrivalsAndRemovalsPaired() {
    var seed: UInt64 = 0x243f_6a88_85a3_08d3
    func random() -> UInt64 {
      seed ^= seed << 13
      seed ^= seed >> 7
      seed ^= seed << 17
      return seed
    }
    for _ in 0..<40 {
      let machine = SlotMachine()
      machine.hasMrl = random() & 1 == 0
      machine.hasInterlock = random() & 1 == 0
      machine.trainingNanoseconds = random() % 200_000_000
      machine.deafNanoseconds = random() % 300_000_000
      machine.completionNanoseconds = 1 + random() % 50_000_000
      var slot = makeSlot(machine)
      func logicallyPresent() -> Bool {
        machine.cardPresent && !(machine.hasMrl && machine.mrlOpen)
      }
      var serving = false, requested = false
      var arrivals = 0
      for _ in 0..<60 {
        switch random() % 7 {
        case 0, 1: if !machine.cardPresent { machine.insert() }
        case 2: if machine.cardPresent { machine.pull() }
        case 3:
          if machine.hasMrl {
            if machine.mrlOpen { machine.closeLatch() } else { machine.openLatch() }
          } else {
            machine.press()
          }
        default: machine.press()
        }
        let events = runSlot(&slot, machine, for: random() % 7_000_000_000) { event, slot in
          if event == .removalRequested, random() & 1 == 0 { _ = slot.release() }
        }
        for event in events {
          switch event {
          case .arrived:
            XCTAssertFalse(serving)
            XCTAssertTrue(logicallyPresent() && machine.powered)
            serving = true
            requested = false
            arrivals += 1
          case .removalRequested:
            XCTAssertTrue(serving && !requested)
            requested = true
          case .removed(let how):
            XCTAssertTrue(serving)
            if how == .orderly { XCTAssertTrue(requested) }
            serving = false
          case .failed, .none:
            XCTFail("\(event)")
          }
        }
        if serving, !requested { XCTAssertTrue(logicallyPresent() && machine.powered) }
        if !machine.cardPresent, slot.wake == nil { XCTAssertFalse(serving) }
      }
      XCTAssertGreaterThan(arrivals, 0)
      assertClean(machine)
    }
  }

  /// One `service` costs the same register accesses and the same time after
  /// a hundred thousand insertions and removals as after ten.
  func testServiceBenchmarkIsFlatInTheSlotsHistory() {
    func measure(cycles: Int) -> (nanoseconds: UInt64, worst: Int) {
      let machine = SlotMachine()
      machine.trainingNanoseconds = 1_000
      var slot = makeSlot(machine)
      for _ in 0..<cycles {
        machine.insert()
        XCTAssertEqual(runSlot(&slot, machine, for: 200_000_000), [.arrived])
        machine.pull()
        XCTAssertEqual(runSlot(&slot, machine, for: 1_100_000_000), [.removed(.surprise)])
        machine.services = 0
      }
      machine.insert()
      XCTAssertEqual(runSlot(&slot, machine, for: 2_000_000_000), [.arrived])
      var worst = 0
      let began = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<200_000 {
        let before = machine.accesses
        machine.press()
        _ = slot.service()
        machine.clock += 1_000_000
        worst = max(worst, machine.accesses - before)
      }
      return (DispatchTime.now().uptimeNanoseconds - began, worst)
    }
    let young = measure(cycles: 10)
    let old = measure(cycles: 100_000)
    print(
      "pci hot-plug benchmark: 200k services \(young.nanoseconds) ns after 10 cycles,"
        + " \(old.nanoseconds) ns after 100000; worst \(old.worst) register accesses")
    XCTAssertEqual(young.worst, old.worst)
    XCTAssertLessThan(old.nanoseconds, young.nanoseconds * 4 + 50_000_000)
  }
}
