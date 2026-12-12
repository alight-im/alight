/// Canonical local-APIC transfer state of one stopped x64 vCPU.
///
/// The state is architectural interrupt-controller state, not hypervisor
/// policy: xAPIC/x2APIC mode, priority and destination state, error status,
/// the interrupt command register, the local-vector entries, the timer, one
/// pending NMI and the requested/in-service/trigger bitmaps. Routing,
/// interrupt-source ownership, deadline scaling and the act of injecting a
/// deliverable interrupt remain the virtualization composition's serialized
/// vCPU lane. This unit owns the fixed machine-independent byte shape and
/// the all-or-nothing admission proof for that shape.
///
/// A valid image is one the in-kernel APIC model could have produced for the
/// same vCPU identity. Reserved register storage bits, interrupt vectors
/// below the architectural external-interrupt floor, timer states no write
/// sequence can leave, malformed mode encodings and nonzero trailing format
/// words are refused before migration input reaches a live object. Register
/// payload bits that architecture stores but that do not name a deliverable
/// interrupt, including an unmasked low LVT vector or an unsendable command
/// payload, remain exact state rather than being normalized away.

/// Mode encoded by IA32_APIC_BASE in the transfer image.
public enum X64GuestAPICMode: UInt64, Equatable, Sendable {
  case disabled = 0
  case xapic = 1
  case x2apic = 2
}

/// Machine facts needed to decide whether a serialized local-APIC state is
/// one this vCPU could contain.
///
/// The APIC base and mode are architectural state, but the identifier is
/// machine composition state and is not duplicated in the transfer format.
/// It still participates in admission because x2APIC mode derives the logical
/// destination register from it. The boot-processor bit is part of the exact
/// base register and therefore also fixed machine evidence: silently moving a
/// snapshot between the bootstrap and an application processor would change
/// the processor-visible base value.
public struct X64GuestAPICCapabilities: Equatable, Sendable {
  /// The machine-assigned local x2APIC identifier of this vCPU.
  public let identifier: UInt32
  /// Whether this vCPU is the machine's boot processor.
  public let bootProcessor: Bool

  @_semantics("tarwin.context.any")
  public init?(identifier: UInt32, bootProcessor: Bool) {
    // The all-ones identifier is the architectural broadcast/absent value,
    // never the identity of a processor that can hold interrupt state.
    guard identifier != 0xffff_ffff else { return nil }
    self.identifier = identifier
    self.bootProcessor = bootProcessor
  }

  /// Logical-destination value x2APIC mode derives after the mode switch.
  @_semantics("tarwin.context.any")
  public var x2LogicalDestination: UInt32 {
    (identifier >> 4) << 16 | UInt32(1) << (identifier & 15)
  }

  /// IA32_APIC_BASE with this boot-processor position and both enable bits
  /// clear. The page itself never moves in Tarwin's guest contract.
  @_semantics("tarwin.context.any")
  public var disabledBase: UInt64 {
    X64GuestAPICStateLayout.defaultBase
      | (bootProcessor ? X64GuestAPICStateLayout.bootProcessorBit : 0)
  }
}

/// Word layout of the fixed x64 guest local-APIC transfer format.
///
/// The words are exactly the section 23.3 interrupt-controller register-set
/// slots: base, control and error state, interrupt command, the seven local
/// vector entries, timer state, one pending-NMI bit, and the three 256-bit
/// architectural vector bitmaps. Four trailing words are zero so growth is
/// distinguishable from a writer that accidentally leaves bytes behind.
public enum X64GuestAPICStateLayout {
  public static let base = 0
  public static let taskPriority = 1
  public static let logicalDestination = 2
  public static let destinationFormat = 3
  public static let spurious = 4
  public static let errorVisible = 5
  public static let errorPending = 6
  public static let interruptCommand = 7
  public static let lvtTimer = 8
  public static let lvtMachineCheck = 9
  public static let lvtThermal = 10
  public static let lvtPerformance = 11
  public static let lvtLint0 = 12
  public static let lvtLint1 = 13
  public static let lvtError = 14
  public static let timerDivide = 15
  public static let timerInitialCount = 16
  public static let timerCurrentCount = 17
  public static let tscDeadline = 18
  public static let nmiPending = 19
  public static let requestedBase = 20
  public static let inServiceBase = 24
  public static let triggerModeBase = 28
  public static let reservedBase = 32
  public static let wordCount = 36

  /// Tarwin's fixed guest local-APIC page address and IA32_APIC_BASE bits.
  public static let defaultBase: UInt64 = 0xfee0_0000
  public static let bootProcessorBit: UInt64 = 1 << 8
  public static let x2APICEnableBit: UInt64 = 1 << 10
  public static let globalEnableBit: UInt64 = 1 << 11

  /// Writable interrupt-command bits in the low half. Bit twelve is the
  /// read-only delivery-status bit and is therefore deliberately absent.
  public static let interruptCommandWritableLow: UInt64 = 0x000c_cfff
}

/// Decode IA32_APIC_BASE under the fixed-page guest contract. Nil is a base
/// with a moved page, a wrong boot-processor bit, reserved bits, or the
/// impossible x2APIC-without-global-enable encoding.
@_semantics("tarwin.context.any")
public func x64GuestAPICMode(
  base: UInt64, capabilities: X64GuestAPICCapabilities
) -> X64GuestAPICMode? {
  typealias L = X64GuestAPICStateLayout
  let movingBits = L.bootProcessorBit | L.x2APICEnableBit | L.globalEnableBit
  guard base & ~movingBits == L.defaultBase,
    (base & L.bootProcessorBit != 0) == capabilities.bootProcessor
  else { return nil }
  let enabled = base & L.globalEnableBit != 0
  let extended = base & L.x2APICEnableBit != 0
  if !enabled { return extended ? nil : .disabled }
  return extended ? .x2apic : .xapic
}

/// Whether one 32-bit field reached the transfer image without invented
/// upper bits.
@_semantics("tarwin.context.any")
private func x64GuestAPIC32(_ value: UInt64) -> Bool {
  value >> 32 == 0
}

/// Validate visible and pending error-status images. The defined architectural
/// bits are zero through three and five through seven; bit four is outside the
/// error model and bit positions eight and above cannot be produced.
@_semantics("tarwin.context.any")
public func x64GuestAPICErrorStateValid(visible: UInt64, pending: UInt64) -> Bool {
  x64GuestAPIC32(visible) && x64GuestAPIC32(pending) && (visible | pending) & ~0xef == 0
}

/// Validate one interrupt-command image in the mode that stores it. The low
/// half carries only the architecture's writable command bits; bit twelve is
/// never transfer state because delivery status is read-only and always idle
/// in a stopped image. xAPIC has only the eight destination bits at the top of
/// the architectural quadword, while x2APIC uses the whole upper half.
@_semantics("tarwin.context.any")
public func x64GuestAPICInterruptCommandValid(
  _ command: UInt64, mode: X64GuestAPICMode
) -> Bool {
  typealias L = X64GuestAPICStateLayout
  switch mode {
  case .disabled:
    return command == 0
  case .xapic:
    return command & ~(0xff00_0000_0000_0000 | L.interruptCommandWritableLow) == 0
  case .x2apic:
    return command & ~(0xffff_ffff_0000_0000 | L.interruptCommandWritableLow) == 0
  }
}

/// Validate one non-timer local-vector entry image. The architecture keeps
/// the vector and mask in every entry, delivery mode only in entries that
/// have one, and polarity/trigger only in wired pin entries. When software
/// enable is clear the APIC forces every mask bit set, so an unmasked entry
/// is not a state the same machine could capture.
@_semantics("tarwin.context.any")
public func x64GuestAPICLocalVectorValid(
  _ value: UInt64,
  deliveryMode: Bool,
  pin: Bool,
  softwareEnabled: Bool
) -> Bool {
  guard x64GuestAPIC32(value) else { return false }
  var admitted: UInt64 = 0xff | 1 << 16
  if deliveryMode { admitted |= 7 << 8 }
  if pin { admitted |= 1 << 13 | 1 << 15 }
  guard value & ~admitted == 0 else { return false }
  return softwareEnabled || value & (1 << 16) != 0
}

/// Validate the architectural timer transfer fields together. The LVT mode
/// encoding three does not exist, the divide register keeps only bits zero,
/// one and three, and the observable current count can never be above the
/// reload value. The deadline word is arbitrary architectural counter state;
/// zero means disarmed and a nonzero value may survive a later mode change,
/// so it is not conditioned on the LVT mode here.
@_semantics("tarwin.context.any")
public func x64GuestAPICTimerStateValid(
  lvt: UInt64,
  divide: UInt64,
  initialCount: UInt64,
  currentCount: UInt64,
  deadline: UInt64,
  softwareEnabled: Bool
) -> Bool {
  guard x64GuestAPIC32(lvt), x64GuestAPIC32(divide),
    x64GuestAPIC32(initialCount), x64GuestAPIC32(currentCount)
  else { return false }
  guard lvt & ~0x0007_00ff == 0, (lvt >> 17) & 3 != 3,
    divide & ~0xb == 0, currentCount <= initialCount
  else { return false }
  return softwareEnabled || lvt & (1 << 16) != 0
}

/// Validate the first word of one 256-bit interrupt bitmap group. Vectors
/// zero through fifteen are exception space rather than external-interrupt
/// state and can never be requested, in service, or carry trigger evidence in
/// this guest contract. Every bit of the remaining three words is a defined
/// external-vector slot, so they need no further structural proof.
@_semantics("tarwin.context.any")
public func x64GuestAPICVectorBitmapLowWordValid(_ first: UInt64) -> Bool {
  first & 0xffff == 0
}

/// Validate the architectural control and vector-entry fields common to both
/// enabled modes. This helper deliberately does not validate mode-specific
/// logical-destination or command state; the complete image validator does
/// that after decoding the base.
@_semantics("tarwin.context.any")
private func x64GuestAPICCommonStateValid(
  taskPriority: UInt64,
  spurious: UInt64,
  errorVisible: UInt64,
  errorPending: UInt64,
  timerLvt: UInt64,
  machineCheck: UInt64,
  thermal: UInt64,
  performance: UInt64,
  lint0: UInt64,
  lint1: UInt64,
  error: UInt64,
  divide: UInt64,
  initialCount: UInt64,
  currentCount: UInt64,
  deadline: UInt64,
  nmiPending: UInt64
) -> Bool {
  guard x64GuestAPIC32(taskPriority), taskPriority <= 0xff,
    x64GuestAPIC32(spurious), spurious & ~0x3ff == 0,
    x64GuestAPICErrorStateValid(visible: errorVisible, pending: errorPending),
    nmiPending <= 1
  else { return false }
  let softwareEnabled = spurious & (1 << 8) != 0
  guard x64GuestAPICTimerStateValid(
    lvt: timerLvt,
    divide: divide,
    initialCount: initialCount,
    currentCount: currentCount,
    deadline: deadline,
    softwareEnabled: softwareEnabled),
    x64GuestAPICLocalVectorValid(
      machineCheck, deliveryMode: true, pin: false, softwareEnabled: softwareEnabled),
    x64GuestAPICLocalVectorValid(
      thermal, deliveryMode: true, pin: false, softwareEnabled: softwareEnabled),
    x64GuestAPICLocalVectorValid(
      performance, deliveryMode: true, pin: false, softwareEnabled: softwareEnabled),
    x64GuestAPICLocalVectorValid(
      lint0, deliveryMode: true, pin: true, softwareEnabled: softwareEnabled),
    x64GuestAPICLocalVectorValid(
      lint1, deliveryMode: true, pin: true, softwareEnabled: softwareEnabled),
    x64GuestAPICLocalVectorValid(
      error, deliveryMode: false, pin: false, softwareEnabled: softwareEnabled)
  else { return false }
  return true
}

/// Validate the exact reset image of a disabled APIC. Entering the disabled
/// mode resets the register file, and the page/MSRs do not accept further
/// state while it remains disabled, so anything else is invented migration
/// state rather than an image the model could produce.
@_semantics("tarwin.context.any")
private func x64GuestAPICDisabledStateValid(
  _ words: InlineArray<36, UInt64>,
  capabilities: X64GuestAPICCapabilities
) -> Bool {
  typealias L = X64GuestAPICStateLayout
  guard words[L.base] == capabilities.disabledBase,
    words[L.taskPriority] == 0,
    words[L.logicalDestination] == 0,
    words[L.destinationFormat] == 0xffff_ffff,
    words[L.spurious] == 0xff,
    words[L.errorVisible] == 0,
    words[L.errorPending] == 0,
    words[L.interruptCommand] == 0,
    words[L.timerDivide] == 0,
    words[L.timerInitialCount] == 0,
    words[L.timerCurrentCount] == 0,
    words[L.tscDeadline] == 0,
    words[L.nmiPending] == 0
  else { return false }
  for index in L.lvtTimer...L.lvtError {
    guard words[index] == 1 << 16 else { return false }
  }
  for bitmapBase in L.requestedBase..<L.reservedBase {
    guard words[bitmapBase] == 0 else { return false }
  }
  return true
}

/// Validate one four-word bitmap group at its transfer-format base.
@_semantics("tarwin.context.any")
private func x64GuestAPICVectorBitmapGroupValid(
  _ words: InlineArray<36, UInt64>, base: Int
) -> Bool {
  x64GuestAPICVectorBitmapLowWordValid(words[base])
}

/// Validate mode-specific destination state and the complete vector bitmaps.
@_semantics("tarwin.context.any")
private func x64GuestAPICModeAndBitmapStateValid(
  _ words: InlineArray<36, UInt64>,
  mode: X64GuestAPICMode,
  capabilities: X64GuestAPICCapabilities
) -> Bool {
  typealias L = X64GuestAPICStateLayout
  guard x64GuestAPIC32(words[L.logicalDestination]),
    x64GuestAPIC32(words[L.destinationFormat]),
    x64GuestAPICInterruptCommandValid(words[L.interruptCommand], mode: mode)
  else { return false }
  switch mode {
  case .disabled:
    break
  case .xapic:
    guard words[L.logicalDestination] & 0x00ff_ffff == 0,
      words[L.destinationFormat] | 0x0fff_ffff == words[L.destinationFormat]
    else { return false }
  case .x2apic:
    guard words[L.logicalDestination] == UInt64(capabilities.x2LogicalDestination),
      words[L.destinationFormat] == 0xffff_ffff
    else { return false }
  }
  guard x64GuestAPICVectorBitmapGroupValid(words, base: L.requestedBase),
    x64GuestAPICVectorBitmapGroupValid(words, base: L.inServiceBase),
    x64GuestAPICVectorBitmapGroupValid(words, base: L.triggerModeBase)
  else { return false }
  return true
}

/// Copy-validated, fixed-width local-APIC state of one stopped x64 vCPU.
///
/// Mutation is intentionally absent: capture and restoration are field
/// operations of the serialized virtual interrupt controller, and a transfer
/// value is either the complete admitted image or no image at all. This keeps
/// migration input all-or-nothing and prevents a caller from mutating a value
/// out from under its proof.
public struct X64GuestAPICState: Equatable, Sendable {
  /// Exact words in `X64GuestAPICStateLayout` order.
  public let words: InlineArray<36, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<X64GuestAPICStateLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// The architectural power-on state: xAPIC mode at the fixed page, reset
  /// destination and priority state, masked local vectors, no interrupt or
  /// error state, and the reset spurious vector.
  @_semantics("tarwin.context.any")
  public init(capabilities: X64GuestAPICCapabilities) {
    typealias L = X64GuestAPICStateLayout
    var words = InlineArray<36, UInt64>(repeating: 0)
    words[L.base] = capabilities.disabledBase | L.globalEnableBit
    words[L.destinationFormat] = 0xffff_ffff
    words[L.spurious] = 0xff
    for index in L.lvtTimer...L.lvtError {
      words[index] = 1 << 16
    }
    self.words = words
  }

  /// Validate and copy one complete candidate image for this vCPU identity.
  @_semantics("tarwin.context.any")
  public init?(
    words candidate: InlineArray<36, UInt64>,
    capabilities: X64GuestAPICCapabilities
  ) {
    guard Self.valid(candidate, capabilities: capabilities) else { return nil }
    words = candidate
  }

  /// Validate a fixed thirty-six-word buffer in transfer order. This is the
  /// boundary a register-set implementation calls before pinning or
  /// publishing user input, so malformed state is refused before any live
  /// vCPU object is entered. The fixed inline copy is caller-independent
  /// storage; no malformed input is published while it is being proved.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: UnsafeBufferPointer<UInt64>,
    capabilities: X64GuestAPICCapabilities
  ) -> Bool {
    guard words.count == X64GuestAPICStateLayout.wordCount else { return false }
    var copy = InlineArray<36, UInt64>(repeating: 0)
    for index in 0..<X64GuestAPICStateLayout.wordCount {
      copy[index] = unsafe words[index]
    }
    return valid(copy, capabilities: capabilities)
  }

  /// Validate the value form of the transfer format.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: InlineArray<36, UInt64>, capabilities: X64GuestAPICCapabilities
  ) -> Bool {
    typealias L = X64GuestAPICStateLayout
    for index in L.reservedBase..<L.wordCount {
      guard words[index] == 0 else { return false }
    }
    guard let mode = x64GuestAPICMode(base: words[L.base], capabilities: capabilities)
    else { return false }
    if mode == .disabled {
      return x64GuestAPICDisabledStateValid(words, capabilities: capabilities)
    }
    guard x64GuestAPICCommonStateValid(
      taskPriority: words[L.taskPriority],
      spurious: words[L.spurious],
      errorVisible: words[L.errorVisible],
      errorPending: words[L.errorPending],
      timerLvt: words[L.lvtTimer],
      machineCheck: words[L.lvtMachineCheck],
      thermal: words[L.lvtThermal],
      performance: words[L.lvtPerformance],
      lint0: words[L.lvtLint0],
      lint1: words[L.lvtLint1],
      error: words[L.lvtError],
      divide: words[L.timerDivide],
      initialCount: words[L.timerInitialCount],
      currentCount: words[L.timerCurrentCount],
      deadline: words[L.tscDeadline],
      nmiPending: words[L.nmiPending]),
      x64GuestAPICModeAndBitmapStateValid(
        words, mode: mode, capabilities: capabilities)
    else { return false }
    return true
  }

  /// Copy the canonical thirty-six words into caller-owned transfer storage.
  /// False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == X64GuestAPICStateLayout.wordCount else { return false }
    for index in 0..<X64GuestAPICStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}
