// The Standard Hot-Plug Controller register interface of the PCI Standard
// Hot-Plug Controller and Subsystem Specification r1.0 (Tarwin.md §19.1:
// the registry's changes are hot-plug, removal and surprise removal).
// Before PCI Express made slot control a capability of every root and
// downstream port, hot-plug hardware was one memory-mapped controller
// behind a PCI-to-PCI bridge, driving up to 31 conventional PCI or PCI-X
// slots of the bus segment below it. ACPI firmware still names such a
// controller the hot-plug owner of its subtree, so the machine inventory's
// ACPI half can meet one on real hardware; `PciHotPlugSlot` cannot speak to
// it, because none of its registers are PCI Express slot registers.
//
// The interface is evidence-exact rather than generous. Capability dwords
// are decoded once and fail closed; command encodings outside the
// specification are never emitted and are refused, not truncated; command
// completion is observed in the architected busy bit rather than assumed
// after a delay; a non-completing register transaction is a fault rather
// than a guessed all-ones answer. Nothing here allocates, sleeps or takes
// a lock: the caller serializes the controller's registers with the
// hotplug/configuration lock and drives `service` from the controller's
// interrupt and a timer, exactly as for `PciHotPlugSlot`.

/// Byte offsets of the SHPC working register set inside the controller's
/// memory-mapped aperture. The aperture is exactly `0x24 + 4 * slots`
/// bytes; a read or write outside it is a composition bug, not a register
/// access, so the controller never emits one.
public enum ShpcRegister {
  /// Slot Available I.
  public static var slotAvail1: UInt32 { 0x04 }
  /// Slot Available II (meaningful only to a programming interface 2
  /// controller; interface 1 reserves the dword).
  public static var slotAvail2: UInt32 { 0x08 }
  /// Slot Configuration: slot count, first device number, physical slot
  /// number base, numbering direction, MRL sensor and attention button.
  public static var slotConfig: UInt32 { 0x0c }
  /// Secondary Bus Configuration (word).
  public static var secondaryBusConfig: UInt32 { 0x10 }
  /// MSI Control (byte).
  public static var msiControl: UInt32 { 0x12 }
  /// Programming interface byte: 1 or 2.
  public static var programmingInterface: UInt32 { 0x13 }
  /// Command register (word): target slot in the high byte, code in the
  /// low byte.
  public static var command: UInt32 { 0x14 }
  /// Command status (word): busy in bit 0, error code in bits 3...1.
  public static var commandStatus: UInt32 { 0x16 }
  /// Interrupt locator: command completion in bit 0, one bit per slot.
  public static var interruptLocator: UInt32 { 0x18 }
  /// Controller SERR locator.
  public static var serrLocator: UInt32 { 0x1c }
  /// Controller SERR and interrupt enable, with the RW1C command
  /// completion and arbiter detection bits at 16 and 17.
  public static var serrInterruptEnable: UInt32 { 0x20 }
  /// The first logical slot register; slot `index` (zero-based) is at
  /// `firstSlot + 4 * index`.
  public static var firstSlot: UInt32 { 0x24 }

  /// Byte offset of logical slot `index`, or nil when the index is not
  /// inside the controller's slot count. Centralised so no caller can
  /// address a slot register the aperture does not have.
  public static func slot(_ index: Int, of slots: Int) -> UInt32? {
    guard index >= 0, index < slots else { return nil }
    return firstSlot &+ UInt32(index) &* 4
  }
}

/// What one read of the capability dwords proves about a controller.
/// Decode fails closed: a controller with no slots, a programming
/// interface other than 1 or 2, or a first device number of zero on a
/// nonzero segment is not an SHPC controller the composition may use,
/// because every later decision would be built on invented numbers.
public struct ShpcCapabilities: Equatable, Sendable {
  /// How many logical slot registers the aperture carries, 1...31.
  public let slots: Int
  /// The device number of the bus segment's first hot-plug slot.
  public let firstDeviceNumber: UInt8
  /// The chassis physical slot number of the first logical slot.
  public let physicalSlotBase: UInt16
  /// Whether physical slot numbers increase with the logical index (true)
  /// or decrease (false).
  public let numbersUp: Bool
  /// The slots have manually operated retention latch sensors.
  public let mrlSensor: Bool
  /// The slots have attention buttons.
  public let attentionButton: Bool
  /// The programming interface: 1 or 2. Interface 2 adds Slot Available
  /// II, the wider PCI-X capability field and the mode-B bus speed
  /// commands.
  public let programmingInterface: UInt8
  /// Raw Slot Available I dword: the speed/mode availability bitmask of
  /// the slots, kept exact for composition policy.
  public let slotAvail1: UInt32
  /// Raw Slot Available II dword, zero when the interface is 1.
  public let slotAvail2: UInt32

  public init?(
    slotAvail1: UInt32, slotAvail2: UInt32, slotConfig: UInt32, programmingInterface: UInt8
  ) {
    let count = slotConfig & 0x1f
    guard count != 0, programmingInterface == 1 || programmingInterface == 2 else { return nil }
    self.slots = Int(count)
    self.firstDeviceNumber = UInt8((slotConfig >> 8) & 0x1f)
    self.physicalSlotBase = UInt16((slotConfig >> 16) & 0x7ff)
    self.numbersUp = slotConfig & (1 << 29) != 0
    self.mrlSensor = slotConfig & (1 << 30) != 0
    self.attentionButton = slotConfig & (1 << 31) != 0
    self.programmingInterface = programmingInterface
    self.slotAvail1 = slotAvail1
    self.slotAvail2 = programmingInterface == 2 ? slotAvail2 : 0
  }

  /// The physical slot number the chassis gives logical slot `index`,
  /// following the controller's numbering direction. The arithmetic is
  /// the specification's modulo-2048 wrapping exactly; nil when `index`
  /// is outside the controller.
  public func physicalSlot(_ index: Int) -> UInt16? {
    guard index >= 0, index < slots else { return nil }
    let step = UInt16(truncatingIfNeeded: index)
    return numbersUp
      ? (physicalSlotBase &+ step) & 0x7ff
      : (physicalSlotBase &- step) & 0x7ff
  }
}

/// Slot state control of a slot-operation command. The zero encoding
/// means no change and is representable only as the absence of the
/// option, never as a commanded state.
public enum ShpcSlotStateControl: UInt8, Equatable, Sendable {
  /// Power the slot without connecting it to the bus.
  case powerOnly = 1
  /// Power and connect the slot.
  case enable = 2
  /// Disconnect and unpower the slot.
  case disable = 3
}

/// Indicator control of a slot-operation command; the zero encoding is
/// no change and is likewise representable only as absence.
public enum ShpcIndicatorControl: UInt8, Equatable, Sendable {
  case on = 1
  case blink = 2
  case off = 3
}

/// A bus segment speed/mode selection. Each case names its exact command
/// encoding; mode-B encodings exist only for programming interface 2, and
/// emitting one towards an interface-1 controller is a defect the
/// controller refuses rather than a command the hardware must reject.
public enum ShpcBusSpeed: UInt8, Equatable, Sendable, CaseIterable {
  case pci33ModeA = 0x40
  case pci66ModeA = 0x41
  case pcix66ModeA = 0x42
  case pcix100ModeA = 0x43
  case pcix133ModeA = 0x44
  case pci33ModeB = 0x50
  case pci66ModeB = 0x51
  case pcix66ModeB = 0x52
  case pcix100ModeB = 0x53
  case pcix133ModeB = 0x54
  case pcix66Ecc = 0x55
  case pcix100Ecc = 0x56
  case pcix133Ecc = 0x57
  case pcix66at266 = 0x58
  case pcix100at266 = 0x59
  case pcix133at266 = 0x5a
  case pcix66at533 = 0x5b
  case pcix100at533 = 0x5c
  case pcix133at533 = 0x5d

  /// Whether the encoding exists at the given programming interface.
  /// Mode-A encodings (0x40...0x47) are valid on both interfaces; the
  /// mode-B space (0x50...0x5f) is reserved on interface 1.
  public func valid(programmingInterface: UInt8) -> Bool {
    if rawValue < 0x50 { return true }
    return programmingInterface == 2
  }
}

/// One command to the controller. Encoding is exact: every representable
/// command serializes to the architected byte, and decoding a byte
/// outside the specification — a reserved code, a no-change/no-change
/// slot operation, or anything in the vendor space — is nil rather than a
/// guess, because the hardware's answer to such bytes is undefined.
public enum ShpcCommand: Equatable, Sendable {
  /// A slot-specific operation: state, power indicator and attention
  /// indicator controls in one byte, at least one of them present.
  case slotOperation(
    state: ShpcSlotStateControl?, powerIndicator: ShpcIndicatorControl?,
    attentionIndicator: ShpcIndicatorControl?)
  /// Power every slot without connecting it (0x48).
  case powerOnlyAll
  /// Connect every slot (0x49).
  case enableAll
  /// Set the bus segment's speed and mode.
  case busSpeed(ShpcBusSpeed)

  /// The architected command byte, or nil when the slot operation changes
  /// nothing — a command the controller must never be sent because it
  /// would occupy the serial command interface to no effect.
  public func encode() -> UInt8? {
    switch self {
    case let .slotOperation(state, power, attention):
      var byte: UInt8 = 0
      if let state { byte |= state.rawValue }
      if let power { byte |= power.rawValue << 2 }
      if let attention { byte |= attention.rawValue << 4 }
      return byte == 0 ? nil : byte
    case .powerOnlyAll: return 0x48
    case .enableAll: return 0x49
    case let .busSpeed(speed): return speed.rawValue
    }
  }

  /// Decode a command byte. Reserved (0x00, 0x45...0x47, 0x5e...0xbf)
  /// and vendor-specific (0xc0...0xff) bytes are nil: neither has defined
  /// behaviour the controller could rely on.
  public init?(code: UInt8) {
    switch code {
    case 0x01...0x3f:
      let state = ShpcSlotStateControl(rawValue: code & 0x3)
      let power = ShpcIndicatorControl(rawValue: code >> 2 & 0x3)
      let attention = ShpcIndicatorControl(rawValue: code >> 4 & 0x3)
      guard state != nil || power != nil || attention != nil else { return nil }
      self = .slotOperation(state: state, powerIndicator: power, attentionIndicator: attention)
    case 0x48: self = .powerOnlyAll
    case 0x49: self = .enableAll
    case 0x40...0x44, 0x50...0x5d:
      guard let speed = ShpcBusSpeed(rawValue: code) else { return nil }
      self = .busSpeed(speed)
    default: return nil
    }
  }

  /// Whether the command is slot-specific. Only those carry a nonzero
  /// target slot number; a controller-wide command's slot field is
  /// written exactly as the specification's implementations write it.
  public var isSlotOperation: Bool {
    if case .slotOperation = self { return true }
    return false
  }
}

/// The controller's answer to a finished command, decoded from Command
/// Status bits 3...1. The architected values are exact; anything else is
/// undefined behaviour evidence, kept distinct rather than folded into a
/// named error, because the specification assigns it no meaning.
public enum ShpcCommandError: Equatable, Sendable {
  /// The slot's manual retention latch is open: the operation was refused
  /// because the card is not retained.
  case latchOpen
  /// The controller does not implement the command.
  case invalidCommand
  /// The bus segment cannot run at the commanded speed/mode.
  case invalidSpeedMode
  /// A nonzero encoding the specification does not define.
  case undefined(UInt8)

  /// Decode bits 3...1 of a finished command's status. Nil when there is
  /// no error.
  public init?(statusField: UInt8) {
    switch statusField {
    case 0: return nil
    case 1: self = .latchOpen
    case 2: self = .invalidCommand
    case 4: self = .invalidSpeedMode
    default: self = .undefined(statusField)
    }
  }
}

/// An indicator state as read from a logical slot register. `reserved`
/// is exact evidence rather than an impossible value: hardware that
/// answers it does not conform, and policy must see that rather than a
/// invented level.
public enum ShpcIndicatorLevel: Equatable, Sendable {
  case on, blink, off, reserved
}

/// The decoded content of one logical slot register dword. Status fields
/// are read-only hardware truth; the latch bits (16...20) are RW1C event
/// evidence; the mask bits (24...30) are the only software-writable
/// control the register carries, because slot state and indicators are
/// commanded through the serial command interface, never written here.
public struct ShpcSlotStatus: Equatable, Sendable {
  /// Slot state field bits 1...0: 1 power-only, 2 enabled, 3 disabled.
  /// Zero is reserved hardware evidence, exposed as nil rather than a
  /// guessed state.
  public var slotState: ShpcSlotStateControl? { ShpcSlotStateControl(rawValue: UInt8(raw & 0x3)) }
  /// Raw state field, for exact evidence when it is zero.
  public let raw: UInt32

  public init(raw: UInt32) {
    self.raw = raw
  }

  public var powerIndicator: ShpcIndicatorLevel {
    switch raw >> 2 & 0x3 {
    case 1: .on
    case 2: .blink
    case 3: .off
    default: .reserved
    }
  }

  public var attentionIndicator: ShpcIndicatorLevel {
    switch raw >> 4 & 0x3 {
    case 1: .on
    case 2: .blink
    case 3: .off
    default: .reserved
    }
  }

  /// Bit 6 is inverted evidence: hardware holds it set while slot power
  /// is healthy and clears it when a fault removes power. Exposed as the
  /// fault, never as the raw level, so no caller re-derives the inversion
  /// wrongly.
  public var powerFaulted: Bool { raw & (1 << 6) == 0 }
  /// The attention button is currently pressed.
  public var attentionPressed: Bool { raw & (1 << 7) != 0 }
  /// The manual retention latch is open.
  public var mrlOpen: Bool { raw & (1 << 8) != 0 }
  /// The slot can run a 66 MHz conventional PCI card.
  public var capable66MHz: Bool { raw & (1 << 9) != 0 }
  /// Presence encoding bits 11...10. The architected empty answer is 3;
  /// every other value is a present card whose power budget the encoding
  /// numbers, kept raw for composition policy.
  public var presenceCode: UInt8 { UInt8(raw >> 10 & 0x3) }
  /// A card is in the slot.
  public var present: Bool { presenceCode != 3 }
  /// The card's PCI-X capability field, three bits wide on programming
  /// interface 2 and two bits on interface 1. Bits the interface does not
  /// define read as zero rather than leaking the reserved neighbour.
  public func pcixCapability(programmingInterface: UInt8) -> UInt8 {
    programmingInterface == 2
      ? UInt8(raw >> 12 & 0x7)
      : UInt8(raw >> 12 & 0x3)
  }

  // Event latches, RW1C.
  public var presenceChanged: Bool { raw & (1 << 16) != 0 }
  public var isolatedPowerFaulted: Bool { raw & (1 << 17) != 0 }
  public var attentionButtonPressed: Bool { raw & (1 << 18) != 0 }
  public var mrlChanged: Bool { raw & (1 << 19) != 0 }
  public var connectedPowerFaulted: Bool { raw & (1 << 20) != 0 }
  /// Any latched event.
  public var latchedEvents: UInt32 { raw & 0x1f_0000 }

  // Interrupt/SERR masks, the register's only writable control.
  public var presenceChangeMasked: Bool { raw & (1 << 24) != 0 }
  public var isolatedPowerFaultMasked: Bool { raw & (1 << 25) != 0 }
  public var buttonPressMasked: Bool { raw & (1 << 26) != 0 }
  public var mrlChangeMasked: Bool { raw & (1 << 27) != 0 }
  public var connectedPowerFaultMasked: Bool { raw & (1 << 28) != 0 }
  public var mrlChangeSerrMasked: Bool { raw & (1 << 29) != 0 }
  public var connectedPowerFaultSerrMasked: Bool { raw & (1 << 30) != 0 }

  /// Bits the specification reserves: 15 and 21...23. Writes must drive
  /// them to zero; a read that finds them set is exposed, not hidden.
  public static var reservedMask: UInt32 { (1 << 15) | (0x7 << 21) }
  /// Every latch and mask bit: the only bits a dword write may carry.
  public static var writableMask: UInt32 { 0x7f1f_0000 }

  /// The exact dword that acknowledges every set latch of the register as
  /// read, preserving the mask bits and driving reserved bits to zero.
  /// RW1C acknowledgement writes one to precisely the latched bits: bits
  /// not latched are written zero so a race cannot clear an event that
  /// arrived after the read, because zero never clears.
  public var acknowledgeWrite: UInt32 {
    raw & Self.writableMask & ~Self.reservedMask
  }

  /// The dword that writes new mask bits while preserving the read
  /// state of everything else. Latch bits are written zero — never
  /// clearing events as a side effect of a mask change — and reserved
  /// bits are driven to zero.
  public func maskWrite(masks: UInt32) -> UInt32 {
    masks & 0x7f00_0000
  }
}

/// One event one slot raised, extracted from the interrupt locator and
/// the slot register latches in one serialized pass.
public enum ShpcSlotEvent: Equatable, Sendable {
  /// The card left or arrived.
  case presenceChange
  /// The attention button was pressed: the user's removal request.
  case attentionButton
  /// The retention latch changed state.
  case mrlChange
  /// Power faulted while the slot was isolated (power-only or disabled):
  /// the card itself drew it down.
  case isolatedPowerFault
  /// Power faulted while the slot was connected: a surprise loss for the
  /// driver.
  case connectedPowerFault
}

/// What the serial command interface reports about one issued command.
public enum ShpcCommandOutcome: Equatable, Sendable {
  /// No command is in flight.
  case idle
  /// The command is still executing.
  case pending
  /// The command completed without error.
  case completed
  /// The command completed with the architected error.
  case failed(ShpcCommandError)
  /// One second passed with the busy bit still set. The specification
  /// bounds no command time, but a controller that cannot finish is
  /// hardware evidence rather than a reason to wait forever; the command
  /// is dropped and a later stray completion is ignored, never credited
  /// to a newer command.
  case uncertain
}

/// The mediated register access of one SHPC aperture. Every access is a
/// single transaction of the architected width at an aperture-relative
/// byte offset; a non-completing transaction answers nil/false rather
/// than all ones, because SHPC hardware predates the PCIe all-ones
/// convention and an invented answer would corrupt the exact latch
/// arithmetic. Implementations are the kernel's device-MMIO mapping or a
/// test's register machine; the controller never slices dwords into
/// sub-width accesses itself, since byte and word registers are
/// architected at their own widths.
public protocol ShpcRegisterAccess: ~Copyable {
  mutating func shpcReadDword(_ offset: UInt32) -> UInt32?
  mutating func shpcWriteDword(_ offset: UInt32, _ value: UInt32) -> Bool
  mutating func shpcReadWord(_ offset: UInt32) -> UInt16?
  mutating func shpcWriteWord(_ offset: UInt32, _ value: UInt16) -> Bool
  mutating func shpcReadByte(_ offset: UInt32) -> UInt8?
}

/// The serialized register-level core of one SHPC controller.
///
/// Commands are issued through `issue` and completed by `service`, which
/// the caller drives from the controller interrupt and a timer set to
/// `wake`. At most one command is in flight — the interface itself is
/// serial — and a second issue while one runs is refused `busy` rather
/// than queued, because hot-plug composition must observe every command's
/// own completion in order. Slot events are extracted and acknowledged in
/// one pass by `pollEvents`: the locator bit selects the slot, the latch
/// bits are the events, acknowledgement is the exact RW1C write of
/// `ShpcSlotStatus.acknowledgeWrite`, and a slot whose register cannot be
/// read is fault evidence rather than a skipped slot.
public struct ShpcController<Access: ShpcRegisterAccess & ~Copyable>: ~Copyable {
  /// The bounded wait for command completion. The specification assigns
  /// no architected limit; one second is the parity value every
  /// implementation uses, after which the controller is exact `uncertain`
  /// evidence rather than a machine that waits forever.
  public static var commandNanoseconds: UInt64 { 1_000_000_000 }

  public var access: Access
  public let capabilities: ShpcCapabilities
  /// Monotonic nanosecond clock source, composition-supplied so the
  /// controller stays portable.
  private let clock: () -> UInt64

  /// The command in flight and when it was written.
  private var pending: (command: ShpcCommand, slot: UInt8, since: UInt64)?
  /// A command whose completion timed out: the interface may still be
  /// busy, and a completion observed now is stray rather than evidence
  /// for anything.
  private var expired = false
  /// Scratch outcome of the last finished command, consumed by `outcome`.
  private var last: ShpcCommandOutcome = .idle

  public init(access: consuming Access, capabilities: ShpcCapabilities, clock: @escaping () -> UInt64) {
    self.access = access
    self.capabilities = capabilities
    self.clock = clock
  }

  /// The next instant `service` must run if no interrupt arrives first:
  /// the command expiry deadline while a command is in flight, nil
  /// otherwise.
  public var wake: UInt64? {
    guard let pending else { return nil }
    return pending.since &+ Self.commandNanoseconds
  }

  /// The outcome of the most recent command transition, consumed by
  /// reading: idle means nothing has finished since the last read.
  public var outcome: ShpcCommandOutcome {
    mutating get {
      defer { last = .idle }
      return last
    }
  }

  /// Whether the serial interface is believed busy: a command is in
  /// flight or one timed out without the busy bit ever clearing.
  public var occupied: Bool { pending != nil || expired }

  public enum IssueRefusal: Equatable, Sendable, Error {
    /// A command is in flight or one expired unfinished.
    case busy
    /// The command byte is not representable (a no-change operation).
    case empty
    /// The target slot is outside the controller's slot count.
    case noSuchSlot
    /// A mode-B bus speed command towards an interface-1 controller.
    case unsupportedSpeedMode
    /// A register transaction of the issue sequence did not complete.
    /// Nothing was written or the write's completion is unknown, so the
    /// command is uncertainty evidence rather than refused or issued.
    case registerFault
  }

  /// Issue a command. Slot operations target a zero-based slot index of
  /// this controller, encoded as the architected one-based number;
  /// controller-wide commands carry the slot field zero. The write is a
  /// single word transaction, issued only after the architected busy bit
  /// reads clear — the specification forbids a write while busy, so the
  /// bit is observed rather than assumed from the machine's own state.
  public mutating func issue(
    _ command: ShpcCommand, slot: Int = 0
  ) -> Result<Void, IssueRefusal> {
    guard pending == nil, !expired else { return .failure(.busy) }
    guard let byte = command.encode() else { return .failure(.empty) }
    if case let .busSpeed(speed) = command,
      !speed.valid(programmingInterface: capabilities.programmingInterface)
    {
      return .failure(.unsupportedSpeedMode)
    }
    var target: UInt8 = 0
    if command.isSlotOperation {
      guard slot >= 0, slot < capabilities.slots else { return .failure(.noSuchSlot) }
      target = UInt8(slot &+ 1)
    }
    // The busy bit must read clear even when the machine believes the
    // interface idle: an expired command or foreign firmware may have
    // left the controller mid-operation.
    guard let status = access.shpcReadWord(ShpcRegister.commandStatus) else {
      return .failure(.registerFault)
    }
    guard status & 1 == 0 else { return .failure(.busy) }
    let word = UInt16(target) << 8 | UInt16(byte)
    guard access.shpcWriteWord(ShpcRegister.command, word) else {
      return .failure(.registerFault)
    }
    pending = (command, target, clock())
    last = .pending
    return .success(())
  }

  /// Advance command completion. Reads Command Status once; a clear busy
  /// bit finishes the pending command with its error field decoded
  /// exactly, and a transaction that does not complete leaves the machine
  /// unchanged — the fault is the caller's register evidence, never a
  /// guessed completion.
  public mutating func service() {
    guard let pending else { return }
    guard let status = access.shpcReadWord(ShpcRegister.commandStatus) else { return }
    if status & 1 == 0 {
      self.pending = nil
      let field = UInt8(status >> 1 & 0x7)
      last = ShpcCommandError(statusField: field).map { .failed($0) } ?? .completed
      return
    }
    if clock() &- pending.since >= Self.commandNanoseconds {
      self.pending = nil
      expired = true
      last = .uncertain
    }
  }

  /// Recover the serial interface after `uncertain`. Exact evidence
  /// only: the busy bit is read, and the machine rejoins the controller
  /// when it has cleared. True when the interface is usable again. A
  /// machine that never expired is trivially usable.
  public mutating func recoverExpired() -> Bool {
    guard expired else { return true }
    guard let status = access.shpcReadWord(ShpcRegister.commandStatus) else { return false }
    guard status & 1 == 0 else { return false }
    expired = false
    return true
  }

  /// One slot's extracted events plus the decoded status they were read
  /// with.
  public struct SlotEvents: Equatable, Sendable {
    public let slot: Int
    public let events: [ShpcSlotEvent]
    public let status: ShpcSlotStatus
  }

  public enum PollFailure: Equatable, Sendable, Error {
    /// The interrupt locator read did not complete.
    case locatorFault
    /// Slot `index` had its locator bit set but its register read did not
    /// complete; its events are latched and will reappear, and the bit is
    /// evidence of a hardware or composition fault rather than silence.
    case slotFault(Int)
    /// A slot register write acknowledging events did not complete. The
    /// events were already delivered exactly once; the uncleared latches
    /// will raise the interrupt again, so the composition must treat the
    /// repeated delivery as acknowledgement fallout, not new events.
    case acknowledgeFault(Int)
  }

  /// Extract and acknowledge every pending slot event in one pass.
  ///
  /// The locator is authoritative for which slots are read: a slot whose
  /// bit is clear is not touched, because a read of every slot on every
  /// interrupt would cost the machine a register transaction per slot per
  /// event. For each located slot the register is read once, the latch
  /// bits become the delivered events in architected bit order, and the
  /// acknowledgement is the exact RW1C write of the value read — masks
  /// preserved, reserved bits driven to zero, unlatched bits written zero
  /// so an event arriving after the read survives. Command-completion
  /// notification (locator bit 0) is `service`'s evidence and is not a
  /// slot event; the command in flight is advanced first so its finished
  /// state is visible to the same pass's caller.
  ///
  /// Returns nil when nothing was pending: no register write is emitted
  /// in that case, because writing acknowledgements for events that do
  /// not exist can only erase a race against new hardware evidence.
  public mutating func pollEvents() -> Result<[SlotEvents]?, PollFailure> {
    service()
    guard let locator = access.shpcReadDword(ShpcRegister.interruptLocator) else {
      return .failure(.locatorFault)
    }
    let slotBits = locator >> 1
    guard slotBits != 0 else { return .success(nil) }
    var all: [SlotEvents] = []
    var index = 0
    var bits = slotBits
    while bits != 0, index < capabilities.slots {
      defer { index += 1 }
      guard bits & 1 != 0 else {
        bits >>= 1
        continue
      }
      bits >>= 1
      guard let offset = ShpcRegister.slot(index, of: capabilities.slots) else { continue }
      guard let raw = access.shpcReadDword(offset) else {
        return .failure(.slotFault(index))
      }
      let status = ShpcSlotStatus(raw: raw)
      var events: [ShpcSlotEvent] = []
      if status.presenceChanged { events.append(.presenceChange) }
      if status.isolatedPowerFaulted { events.append(.isolatedPowerFault) }
      if status.attentionButtonPressed { events.append(.attentionButton) }
      if status.mrlChanged { events.append(.mrlChange) }
      if status.connectedPowerFaulted { events.append(.connectedPowerFault) }
      guard access.shpcWriteDword(offset, status.acknowledgeWrite) else {
        return .failure(.acknowledgeFault(index))
      }
      all.append(SlotEvents(slot: index, events: events, status: status))
    }
    return .success(all)
  }

  /// Whether the controller's interrupt output can be asserted: the
  /// global interrupt mask bit of the controller SERR/INT register clear,
  /// with reserved bits driven to zero on write. Read-modify-write is
  /// exact here because the register is the architected owner of the
  /// mask; the RW1C detection bits at 16...17 are never set by the write,
  /// so clearing interrupt state is impossible as a side effect.
  public mutating func setInterruptsEnabled(_ enabled: Bool) -> Bool {
    guard var value = access.shpcReadDword(ShpcRegister.serrInterruptEnable) else { return false }
    value &= ~(UInt32(0xffff) << 16)
    if enabled {
      value &= ~UInt32(1)
    } else {
      value |= 1
    }
    value &= ~UInt32(0xfffc_0000)
    return access.shpcWriteDword(ShpcRegister.serrInterruptEnable, value)
  }

  /// Acknowledge the command-completion interrupt: the architected
  /// clear is writing one to the command-completion detection bit of the
  /// controller SERR/INT register. Issued after `service` consumed the
  /// completion so no completion is ever acknowledged before its evidence
  /// was read.
  public mutating func acknowledgeCommandCompletion() -> Bool {
    guard var value = access.shpcReadDword(ShpcRegister.serrInterruptEnable) else { return false }
    value &= ~UInt32(0xfffc_0000)
    value |= 1 << 16
    return access.shpcWriteDword(ShpcRegister.serrInterruptEnable, value)
  }

  /// Whether the controller's interrupt line is asserted given the raw
  /// interrupt locator and the current masks: exact combinational
  /// evidence for level-triggered composition, which must know whether
  /// clearing the events it saw is sufficient or another unhandled source
  /// keeps the line up.
  public static func interruptAsserted(
    locator: UInt32, masks: [Bool], commandCompletionMasked: Bool, globalMasked: Bool
  ) -> Bool {
    guard !globalMasked else { return false }
    if locator & 1 != 0, !commandCompletionMasked { return true }
    var bits = locator >> 1
    var index = 0
    while bits != 0 {
      if bits & 1 != 0, index < masks.count, !masks[index] { return true }
      bits >>= 1
      index += 1
    }
    return false
  }
}
