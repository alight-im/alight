// The hot-plug controller of one PCI Express slot (Tarwin.md §19.1: the
// registry's changes are hot-plug, removal and surprise removal). A root or
// downstream port with a hot-plug capable slot tells the kernel, through its
// Slot Status register and the port's interrupt, that a card arrived, that
// the user pressed the slot's attention button, that the card or its link
// went away, or that slot power faulted. This turns those into the three
// things the registry owner acts on: a card that is powered, linked and
// answering (`arrived`: enumerate below the port and stage the inventory),
// a removal the user asked for (`removalRequested`: stop the driver, then
// `release`), and a card that is gone (`removed`: stage the inventory
// without it, orderly or surprise).
//
// The sequences have mandatory waits (PCI Express r6 §6.7), so this is a
// state machine the caller runs from the port's interrupt and from a timer
// set to `wake`: `service` advances as far as the registers and the clock
// allow and never sleeps, allocates or takes a lock. The caller serializes
// the port's configuration space with the hotplug/configuration lock, as for
// the reset and MSI sequences, and uses the same mediated bus: `.bridge` is
// the port, `.function` is function 0 of the bus below it.

/// What enumeration read of a port's slot.
public struct PciHotPlugSlotFacts: Equatable, Sendable {
  /// Offset of the port's PCI Express capability.
  public let express: UInt8
  public let attentionButton: Bool
  public let powerController: Bool
  public let attentionIndicator: Bool
  public let powerIndicator: Bool
  /// The slot reports whether its manually operated retention latch is open.
  public let mrlSensor: Bool
  /// The slot has a software-controlled electromechanical interlock.
  public let electromechanicalInterlock: Bool
  /// The port raises no Command Completed for a Slot Control write.
  public let noCommandCompleted: Bool
  /// The port reports Data Link Layer Link Active and its changes.
  public let linkActiveReporting: Bool
  /// The chassis's number for the slot.
  public let physicalSlot: UInt16

  public init(
    express: UInt8, attentionButton: Bool, powerController: Bool, attentionIndicator: Bool,
    powerIndicator: Bool, mrlSensor: Bool = false, electromechanicalInterlock: Bool = false,
    noCommandCompleted: Bool, linkActiveReporting: Bool,
    physicalSlot: UInt16
  ) {
    self.express = express
    self.attentionButton = attentionButton
    self.powerController = powerController
    self.attentionIndicator = attentionIndicator
    self.powerIndicator = powerIndicator
    self.mrlSensor = mrlSensor
    self.electromechanicalInterlock = electromechanicalInterlock
    self.noCommandCompleted = noCommandCompleted
    self.linkActiveReporting = linkActiveReporting
    self.physicalSlot = physicalSlot
  }

  /// Decode the PCI Express, Link Capabilities and Slot Capabilities
  /// registers of one capability at `express`. Nil unless the function is a
  /// root or downstream port with an implemented hot-plug capable slot whose
  /// Slot Control register lies inside the function's configuration space.
  /// Enumeration uses this one decoder whether the capability was found by
  /// this type's own scan or by the wider function probe.
  public init?(
    express: UInt8, expressCapabilities: UInt32, linkCapabilities: UInt32,
    slotCapabilities: UInt32
  ) {
    let type = expressCapabilities >> 4 & 0xf
    guard type == 4 || type == 6, expressCapabilities & 0x100 != 0, express <= 0xe4,
      slotCapabilities & 0x40 != 0
    else { return nil }
    self.init(
      express: express, attentionButton: slotCapabilities & 0x01 != 0,
      powerController: slotCapabilities & 0x02 != 0,
      attentionIndicator: slotCapabilities & 0x08 != 0,
      powerIndicator: slotCapabilities & 0x10 != 0,
      mrlSensor: slotCapabilities & 0x04 != 0,
      electromechanicalInterlock: slotCapabilities & (1 << 17) != 0,
      noCommandCompleted: slotCapabilities & (1 << 18) != 0,
      linkActiveReporting: linkCapabilities & (1 << 20) != 0,
      physicalSlot: UInt16(truncatingIfNeeded: slotCapabilities >> 19))
  }

  /// Read the port's capability list. `read` is a mediated read of an
  /// aligned dword of the port, nil when it did not answer. Nil unless the
  /// function is a root or downstream port whose slot is implemented and
  /// hot-plug capable; a malformed list (a loop, a pointer into the header)
  /// gives no slot rather than a guessed one.
  public static func discover(read: (UInt32) -> UInt32?) -> PciHotPlugSlotFacts? {
    guard let identity = read(0), identity & 0xffff != 0xffff, let status = read(4),
      status & 0x0010_0000 != 0, let first = read(0x34)
    else { return nil }
    var at = first & 0xfc
    var budget = 48
    while at != 0 {
      guard at >= 0x40, budget > 0, let head = read(at) else { return nil }
      budget -= 1
      if head & 0xff == 0x10 {
        guard at <= 0xe4, let link = read(at &+ 0x0c), let slot = read(at &+ 0x14)
        else { return nil }
        return PciHotPlugSlotFacts(
          express: UInt8(at), expressCapabilities: head >> 16,
          linkCapabilities: link, slotCapabilities: slot)
      }
      at = head >> 8 & 0xfc
    }
    return nil
  }
}

/// Why a slot's card is not served.
public enum PciHotPlugFault: UInt8, Equatable, Sendable {
  /// The port itself did not answer.
  case port
  /// The slot reported a power fault.
  case power
  /// The link did not come up after power was applied.
  case link
  /// The link came up and nothing answered at function 0.
  case card
}

/// What a slot asks of the registry owner.
public enum PciHotPlugEvent: Equatable {
  case none
  /// A card is powered, its link is up and function 0 answers.
  case arrived
  /// The attention button asked for the card's removal and nobody
  /// cancelled: stop the device's driver, then call `release`.
  case removalRequested
  /// The card no longer serves: after `release` (orderly), or because it or
  /// its link went away or slot power faulted (surprise).
  case removed(Unplug)
  /// A card is in the slot and could not be brought up, or the port is
  /// gone. The slot is left without power, its attention indicator on.
  case failed(PciHotPlugFault)
}

/// One slot's controller over a mediated bus.
///
/// Arrival: power and a blinking power indicator in one command, the link
/// active (or one second, on a port that cannot report it), 100 ms, then
/// function 0 answering with an identity; the indicator goes steady and the
/// card has arrived. Requested removal: the button blinks the indicator for
/// the abort interval, a second press cancels, and after it the owner is
/// asked to stop the driver; `release` then takes power and the indicator
/// away in one command. A card or link that goes away while the slot is on
/// is reported in the same `service` call that reads it, before any register
/// is written.
///
/// Slots with a manually operated retention latch follow the hardware power
/// rule rather than treating the latch as advisory input: while the latch is
/// open the card is logically absent, opening it under a running card is
/// surprise removal, and closing it over a seated card is insertion. A
/// software-controlled electromechanical interlock is engaged while the slot
/// serves a card and disengaged only when power is being released or the
/// slot is empty. Its control bit toggles the mechanism, so the controller
/// tracks the exact target state and never repeats a pulse merely because
/// another power or indicator field changes in the same Slot Control write.
public struct PciHotPlugSlot<Bus: PciResetBus & ~Copyable>: ~Copyable {
  /// PCI Express r6 §6.7.3.2: a command completes within one second.
  public static var commandNanoseconds: UInt64 { 1_000_000_000 }
  /// §6.7.1.5: the interval in which a second button press cancels.
  public static var attentionNanoseconds: UInt64 { 5_000_000_000 }
  /// §6.7.3.3: the link is given one second to become active.
  public static var linkNanoseconds: UInt64 { 1_000_000_000 }
  /// §6.6.1: no configuration request for 100 ms after the link is up.
  public static var settleNanoseconds: UInt64 { 100_000_000 }
  /// §6.6.1: a function may answer retry for one second after that.
  public static var readyNanoseconds: UInt64 { 1_000_000_000 }
  /// §6.7.1.8: power stays off for one second before it is applied again.
  public static var offNanoseconds: UInt64 { 1_000_000_000 }
  /// How often a function that does not answer yet is asked again.
  public static var retryNanoseconds: UInt64 { 10_000_000 }

  /// Where the slot stands, for the owner's status and for tests.
  public enum Phase: UInt8, Equatable, Sendable {
    case empty, unpowered, poweringOn, on, attention, releasing, poweringOff
  }

  private enum PowerStep: Equatable {
    case request
    case applied
    case link(until: UInt64)
    case settle(until: UInt64)
    case identity(giveUp: UInt64)
    case steady
  }
  private enum After: Equatable {
    case quiet
    case orderly
    case retrain
    case fault(PciHotPlugFault)
  }
  private enum State: Equatable {
    case empty
    case unpowered
    case powering(PowerStep)
    case on
    case attention(until: UInt64, towardOn: Bool)
    case releasing
    case poweringOff(After, issued: Bool)
  }

  // Slot Control.
  private static var enables: UInt16 { 0x0001 | 0x0002 | 0x0004 | 0x0008 | 0x0010 | 0x0020 | 0x1000 }
  private static var attentionField: UInt16 { 0x00c0 }
  private static var powerField: UInt16 { 0x0300 }
  private static var powerOff: UInt16 { 0x0400 }
  private static var interlockToggle: UInt16 { 0x0800 }
  // Slot Status.
  private static var button: UInt16 { 0x0001 }
  private static var powerFault: UInt16 { 0x0002 }
  private static var mrlChanged: UInt16 { 0x0004 }
  private static var presenceChanged: UInt16 { 0x0008 }
  private static var commandCompleted: UInt16 { 0x0010 }
  private static var mrlOpen: UInt16 { 0x0020 }
  private static var present: UInt16 { 0x0040 }
  private static var interlockEngagedStatus: UInt16 { 0x0080 }
  private static var linkChanged: UInt16 { 0x0100 }
  private static var latched: UInt16 { 0x011f }

  public var bus: Bus
  public let facts: PciHotPlugSlotFacts
  private var state = State.empty
  private var started = false
  /// Events read and acknowledged that no state has consumed yet.
  private var pending: UInt16 = 0
  private var commandBusy = false
  private var commandUntil: UInt64 = 0
  private var offSince: UInt64?
  /// Slot Control as last read. Its interlock bit is architectural zero;
  /// `interlockEngaged` is the state machine's last observed or commanded
  /// interlock state.
  private var control: UInt16 = 0
  private var interlockEngaged = false
  private var interlockKnown = false
  private var retryAt: UInt64 = 0

  public init(bus: consuming Bus, facts: PciHotPlugSlotFacts) {
    self.bus = bus
    self.facts = facts
  }

  public var phase: Phase {
    switch state {
    case .empty: .empty
    case .unpowered: .unpowered
    case .powering: .poweringOn
    case .on: .on
    case .attention: .attention
    case .releasing: .releasing
    case .poweringOff: .poweringOff
    }
  }

  /// When `service` has to run next if the port raises no interrupt before:
  /// nil while the slot waits for an event only.
  public var wake: UInt64? {
    var earliest: UInt64?
    func take(_ instant: UInt64) { earliest = min(earliest ?? instant, instant) }
    if commandBusy { take(commandUntil) }
    switch state {
    case .empty, .unpowered, .on, .releasing: break
    case .attention(let until, _): take(until)
    case .powering(let step):
      switch step {
      case .request: if !commandBusy { take(offSince.map { $0 &+ Self.offNanoseconds } ?? 0) }
      case .applied, .steady: if !commandBusy { take(0) }
      case .link(let until), .settle(let until): take(until)
      case .identity(let giveUp): take(min(retryAt, giveUp))
      }
    case .poweringOff: if !commandBusy { take(0) }
    }
    return earliest
  }

  private var controlOffset: UInt32 { UInt32(facts.express) &+ 0x18 }

  /// Read Slot Control and Slot Status, acknowledge what Status latched and
  /// answer the levels read after the acknowledgement, so that a change
  /// between the two reads is latched again. Nil when the port is gone.
  ///
  /// The returned presence is insertion from the driver's point of view: a
  /// manually operated retention latch that is open removes slot power, so a
  /// card physically behind it is not present as a device even if the pins
  /// still report it. The latch's change event remains the trigger that makes
  /// the same card appear when it closes.
  private mutating func sample() -> (present: Bool, linkActive: Bool)? {
    guard let first = bus.read32(.bridge, controlOffset) else { return nil }
    let events = UInt16(truncatingIfNeeded: first >> 16) & Self.latched
    if events != 0 {
      bus.write16(.bridge, controlOffset &+ 2, events)
      pending |= events
    }
    guard let second = bus.read32(.bridge, controlOffset),
      let link = bus.read32(.bridge, UInt32(facts.express) &+ 0x10)
    else { return nil }
    control = UInt16(truncatingIfNeeded: second) & ~Self.interlockToggle
    if pending & Self.commandCompleted != 0 {
      pending &= ~Self.commandCompleted
      commandBusy = false
    }
    if commandBusy, bus.now() >= commandUntil { commandBusy = false }
    let status = UInt16(truncatingIfNeeded: second >> 16)
    // There is no concurrent owner of the interlock. Start adopts the
    // sampled hardware state once; after this controller writes a toggle it
    // tracks the target itself because the mechanism may complete after the
    // configuration write. Treating the still-old status as a new truth in
    // that interval would make the next command toggle the interlock back.
    if !interlockKnown {
      interlockEngaged = status & Self.interlockEngagedStatus != 0
      interlockKnown = true
    }
    let latchOpen = facts.mrlSensor && status & Self.mrlOpen != 0
    // Link Status is the upper half of the dword; Data Link Layer Link
    // Active is its bit 13.
    return (status & Self.present != 0 && !latchOpen, link & (1 << 29) != 0)
  }

  /// Slot Control with the fields this slot has set to `power` (true: on),
  /// the power indicator to `indicator` and the attention indicator to
  /// `attention` (1 on, 2 blinking, 3 off). When the slot has an
  /// electromechanical interlock, `interlock` is its desired state: the bit
  /// is a toggle, so it is written only when the desired state differs from
  /// the last observed or commanded one.
  private func composed(
    power: Bool, indicator: UInt16, attention: UInt16, interlock: Bool
  ) -> UInt16 {
    var value = control & ~Self.interlockToggle
    if facts.powerController {
      value = power ? value & ~Self.powerOff : value | Self.powerOff
    }
    if facts.powerIndicator { value = value & ~Self.powerField | indicator << 8 }
    if facts.attentionIndicator { value = value & ~Self.attentionField | attention << 6 }
    if facts.electromechanicalInterlock, interlock != interlockEngaged {
      value |= Self.interlockToggle
    }
    return value
  }

  /// Write Slot Control. False while the previous command has not completed.
  private mutating func command(_ value: UInt16) -> Bool {
    guard !commandBusy else { return false }
    guard value != control else { return true }
    bus.write16(.bridge, controlOffset, value)
    if value & Self.interlockToggle != 0 { interlockEngaged.toggle() }
    // The interlock control bit is a write-one-to-toggle pulse and reads
    // back zero. Keep the cache in readback form so a later command does not
    // accidentally repeat the pulse by preserving it.
    control = value & ~Self.interlockToggle
    if !facts.noCommandCompleted {
      commandBusy = true
      commandUntil = bus.now() &+ Self.commandNanoseconds
    }
    return true
  }

  private var powered: Bool { !facts.powerController || control & Self.powerOff == 0 }

  /// Take the slot over: acknowledge what it latched before, enable its
  /// events and its interrupt, and adopt the card firmware left running. A
  /// card that is present and not running is brought up; `service` reports
  /// its arrival. False when the port did not answer.
  public mutating func start() -> Bool {
    pending = 0
    commandBusy = false
    interlockKnown = false
    guard let levels = sample() else { return false }
    pending = 0
    started = true
    var enables = Self.enables
    if !facts.attentionButton { enables &= ~Self.button }
    if !facts.mrlSensor { enables &= ~Self.mrlChanged }
    if !facts.linkActiveReporting { enables &= ~0x1000 }
    if levels.present, powered, levels.linkActive || !facts.linkActiveReporting {
      state = .on
    } else if levels.present {
      state = powered ? .poweringOff(.retrain, issued: false) : .powering(.request)
    } else {
      state = powered && facts.powerController ? .poweringOff(.quiet, issued: false) : .empty
    }
    var value = control & ~(Self.enables | Self.interlockToggle) | enables
    // Taking over is not a removal: keep the mechanism as firmware left it
    // unless the card is already being served or there is no card to hold.
    var desiredInterlock = interlockEngaged
    if case .on = state { desiredInterlock = true }
    if case .empty = state { desiredInterlock = false }
    if facts.electromechanicalInterlock, desiredInterlock != interlockEngaged {
      value |= Self.interlockToggle
    }
    _ = command(value)
    return true
  }

  /// Stop listening to the slot: its events and interrupt are disabled and
  /// its power and indicators are left as they are.
  public mutating func quiesce() {
    guard started, let word = bus.read32(.bridge, controlOffset) else { return }
    started = false
    bus.write16(.bridge, controlOffset, UInt16(truncatingIfNeeded: word) & ~Self.enables)
  }

  /// The driver of the card is stopped: take the slot's power away. True
  /// when a requested removal was waiting for this.
  public mutating func release() -> Bool {
    guard state == .releasing else { return false }
    state = .poweringOff(.orderly, issued: false)
    return true
  }

  /// Software asks for the card's removal, as the button does without the
  /// abort interval. True when the slot was on: stop the driver, then call
  /// `release`.
  public mutating func eject() -> Bool {
    switch state {
    case .on, .attention(_, towardOn: false):
      state = .releasing
      return true
    default:
      return false
    }
  }

  private mutating func takeEvent(_ bit: UInt16) -> Bool {
    guard pending & bit != 0 else { return false }
    pending &= ~bit
    return true
  }

  /// Advance the slot. Call on the port's interrupt and at `wake`, and
  /// again while the answer is not `none`: one event is reported per call.
  public mutating func service() -> PciHotPlugEvent {
    guard started else { return .none }
    guard let levels = sample() else { return .failed(.port) }
    let now = bus.now()
    // A bounded walk: each turn either changes state or stops.
    var turns = 0
    while turns < 12 {
      turns += 1
      switch state {
      case .empty:
        pending &= ~(Self.button | Self.powerFault | Self.mrlChanged | Self.linkChanged)
        guard levels.present else {
          pending &= ~Self.presenceChanged
          return .none
        }
        pending &= ~Self.presenceChanged
        state = .powering(.request)

      case .unpowered:
        pending &= ~(Self.powerFault | Self.linkChanged)
        if !levels.present {
          pending = 0
          guard command(composed(power: false, indicator: 3, attention: 3, interlock: false))
          else { return .none }
          state = .empty
          return .none
        }
        let presenceEdge = takeEvent(Self.presenceChanged)
        let latchEdge = takeEvent(Self.mrlChanged)
        if presenceEdge || latchEdge {
          // Taken out and put back between two looks, or its retention
          // latch closed and made the already seated card a device.
          pending &= ~Self.button
          state = .powering(.request)
        } else if pending & Self.button != 0, facts.attentionButton {
          guard command(composed(power: false, indicator: 2, attention: 3, interlock: false))
          else { return .none }
          pending &= ~Self.button
          state = .attention(until: now &+ Self.attentionNanoseconds, towardOn: true)
        } else {
          pending &= ~Self.button
          return .none
        }

      case .powering(let step):
        // A press while the card comes up asks for nothing, and the link is
        // read as a level.
        pending &= ~(Self.button | Self.linkChanged)
        if !levels.present {
          pending &= ~(Self.presenceChanged | Self.mrlChanged | Self.linkChanged | Self.powerFault)
          state = step == .request ? .empty : .poweringOff(.quiet, issued: false)
          continue
        }
        pending &= ~(Self.presenceChanged | Self.mrlChanged)
        if step != .request, takeEvent(Self.powerFault) {
          state = .poweringOff(.fault(.power), issued: false)
          continue
        }
        switch step {
        case .request:
          pending &= ~(Self.powerFault | Self.linkChanged)
          if let offSince, now &- offSince < Self.offNanoseconds { return .none }
          guard command(composed(power: true, indicator: 2, attention: 3, interlock: true))
          else { return .none }
          state = .powering(.applied)
        case .applied:
          guard !commandBusy else { return .none }
          state = .powering(.link(until: bus.now() &+ Self.linkNanoseconds))
        case .link(let until):
          if facts.linkActiveReporting {
            if levels.linkActive {
              pending &= ~Self.linkChanged
              state = .powering(.settle(until: now &+ Self.settleNanoseconds))
            } else if now >= until {
              state = .poweringOff(.fault(.link), issued: false)
            } else {
              return .none
            }
          } else {
            guard now >= until else { return .none }
            state = .powering(.settle(until: now &+ Self.settleNanoseconds))
          }
        case .settle(let until):
          if facts.linkActiveReporting, !levels.linkActive {
            state = .poweringOff(.fault(.link), issued: false)
            continue
          }
          guard now >= until else { return .none }
          retryAt = now
          state = .powering(.identity(giveUp: now &+ Self.readyNanoseconds))
        case .identity(let giveUp):
          if facts.linkActiveReporting, !levels.linkActive {
            state = .poweringOff(.fault(.link), issued: false)
            continue
          }
          guard now >= retryAt else { return .none }
          if let identity = bus.read32(.function, 0), identity & 0xffff != 0xffff,
            identity & 0xffff != 0
          {
            state = .powering(.steady)
          } else if now >= giveUp {
            state = .poweringOff(.fault(.card), issued: false)
          } else {
            retryAt = now &+ Self.retryNanoseconds
            return .none
          }
        case .steady:
          guard command(composed(power: true, indicator: 1, attention: 3, interlock: true))
          else { return .none }
          pending &= ~Self.linkChanged
          state = .on
          return .arrived
        }

      case .on, .releasing, .attention(_, towardOn: false):
        // Gone, before anything else is looked at or written.
        let linkLost = facts.linkActiveReporting && !levels.linkActive
        // A latched edge while the slot was on means the original card or
        // link went away even when a level reads present or active again:
        // the card may have been pulled and another seated between two
        // looks, and an open-then-closed latch power-cycled it. That is
        // still the loss of the device the driver was using.
        let edgeLoss =
          pending & (Self.presenceChanged | Self.mrlChanged) != 0
          || (facts.linkActiveReporting && pending & Self.linkChanged != 0)
        let faulted = takeEvent(Self.powerFault)
        if !levels.present || linkLost || edgeLoss || faulted {
          pending &= ~(Self.presenceChanged | Self.mrlChanged | Self.linkChanged | Self.button)
          let after: After = faulted ? .fault(.power) : levels.present ? .retrain : .quiet
          state = .poweringOff(after, issued: false)
          return .removed(.surprise)
        }
        pending &= ~(Self.presenceChanged | Self.mrlChanged | Self.linkChanged)
        switch state {
        case .on:
          guard pending & Self.button != 0, facts.attentionButton else {
            pending &= ~Self.button
            return .none
          }
          guard command(composed(power: true, indicator: 2, attention: 3, interlock: true))
          else { return .none }
          pending &= ~Self.button
          state = .attention(until: now &+ Self.attentionNanoseconds, towardOn: false)
        case .attention(let until, _):
          if pending & Self.button != 0 {
            guard command(composed(power: true, indicator: 1, attention: 3, interlock: true))
            else { return .none }
            pending &= ~Self.button
            state = .on
          } else if now >= until {
            state = .releasing
            return .removalRequested
          } else {
            return .none
          }
        default:
          pending &= ~Self.button
          return .none
        }

      case .attention(let until, towardOn: true):
        pending &= ~(Self.powerFault | Self.linkChanged)
        if !levels.present || pending & (Self.presenceChanged | Self.mrlChanged) != 0 {
          state = .unpowered
          continue
        }
        pending &= ~Self.mrlChanged
        if pending & Self.button != 0 {
          guard command(composed(power: false, indicator: 3, attention: 3, interlock: false))
          else { return .none }
          pending &= ~Self.button
          state = .unpowered
        } else if now >= until {
          state = .powering(.request)
        } else {
          return .none
        }

      case .poweringOff(let after, let issued):
        if !issued {
          let attention: UInt16 = if case .fault = after { 1 } else { 3 }
          guard command(composed(power: false, indicator: 3, attention: attention, interlock: false))
          else {
            return .none
          }
          state = .poweringOff(after, issued: true)
          continue
        }
        guard !commandBusy else { return .none }
        offSince = bus.now()
        // What happened to the card while its power went is not news.
        pending &= ~(Self.linkChanged | Self.powerFault | Self.button)
        switch after {
        case .quiet:
          state = levels.present ? .unpowered : .empty
        case .retrain:
          state = levels.present ? .powering(.request) : .empty
        case .orderly:
          state = levels.present ? .unpowered : .empty
          pending &= ~Self.presenceChanged
          return .removed(.orderly)
        case .fault(let fault):
          state = levels.present ? .unpowered : .empty
          pending &= ~Self.presenceChanged
          return .failed(fault)
        }
      }
    }
    return .none
  }
}

/// Whether one PCI location lies in the hierarchy below a hot-plug port, as
/// the port's Secondary and Subordinate Bus Number registers bounded it when
/// the event being published left the machine (Tarwin §19.1).
///
/// The window is register evidence, not topology guessing: composition
/// reads both numbers under the same serialized configuration access the
/// slot controller used, after arrival assignment or as the removal event
/// left them. `secondary == subordinate` is the ordinary one-bus card; an
/// empty window (secondary above subordinate, or either zero when the port
/// never enumerated a card) is unrepresentable and the type is not
/// constructed, so a composition cannot accidentally treat the whole bus
/// number space as downstream.
public struct PciHotPlugDownstreamWindow: Equatable, Sendable {
  public let segment: UInt16
  public let secondary: UInt8
  public let subordinate: UInt8

  public init?(segment: UInt16, secondary: UInt8, subordinate: UInt8) {
    guard secondary != 0, secondary <= subordinate else { return nil }
    self.segment = segment
    self.secondary = secondary
    self.subordinate = subordinate
  }

  /// True when `location` is a PCI function of this segment whose bus is
  /// inside the window. Firmware locations are never downstream of a PCI
  /// port. The comparison is exact bus-number evidence: requester routing
  /// cannot make a function outside the window answer as inside it.
  public func contains(_ location: DeviceLocation) -> Bool {
    guard case .pci(let segment, let requester) = location, segment == self.segment
    else { return false }
    let bus = UInt8(truncatingIfNeeded: requester >> 8)
    return bus >= secondary && bus <= subordinate
  }
}
