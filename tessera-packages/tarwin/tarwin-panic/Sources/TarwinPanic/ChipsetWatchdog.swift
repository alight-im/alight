// Tarwin §30.2.1 names three hardware watchdogs: the Arm generic watchdog,
// the chipset watchdog and the SoC's. On x64 the chipset watchdog is
// described by the ACPI Watchdog Action Table (WDAT): the firmware lists,
// for each watchdog action, the register instructions that perform it, so
// one driver serves every chipset.
//
// The table comes from firmware and is checked in full before any register
// is touched: a table that is damaged, names an unknown instruction or an
// unusable register, or lacks an action the kernel needs is refused.

/// Register access for the chipset watchdog. `space` is the ACPI address
/// space (0 system memory, 1 system I/O) and `width` the access size in
/// bytes (1, 2 or 4). The composition maps memory registers before use.
public protocol WatchdogRegisterIO: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt32
  @_semantics("tarwin.context.any")
  mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt32)
}

/// One instruction entry of the table, as validated.
public struct WatchdogInstruction: Sendable, Equatable {
  var action: UInt8 = 0
  var operation: UInt8 = 0
  var preserve = false
  var space: UInt8 = 0
  var bitWidth: UInt8 = 0
  var width: UInt8 = 0
  var shift: UInt8 = 0
  var address: UInt64 = 0
  var value: UInt32 = 0
  var mask: UInt32 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

public enum WatchdogTableError: Error, Sendable, Equatable {
  /// Shorter than its header says, wrong signature or checksum, an invalid
  /// watchdog header length, nonzero known-format reserved bytes, or an
  /// entry vector that does not fill the table exactly.
  case damaged
  /// The table is not the WDAT format revision this driver understands.
  /// Later or earlier instructions may look similar while meaning something
  /// else; guessing at them is not an option.
  case unsupportedRevision
  /// The firmware marked the watchdog disabled.
  case disabled
  /// An entry uses a reserved action, unknown instruction, unsupported
  /// address space or access size, invalid register geometry or wrapping
  /// address. Guessing at a register write is not an option.
  case unsupportedInstruction
  /// The table has more entries than the storage supplied.
  case tooManyInstructions
  /// The table lacks the reset, set-countdown or set-running action, a
  /// required action never writes hardware, its countdown writes cannot
  /// represent the declared count range, or its timer period or count range
  /// is empty.
  case incomplete
  /// The longest timeout the table describes (its timer period times its
  /// largest count) is more nanoseconds than 64 bits hold. Every timeout
  /// the kernel asks for is compared against that range, so a table whose
  /// range cannot be stated is not driven.
  case unrepresentableRange
}

@safe public struct ChipsetWatchdog<IO: WatchdogRegisterIO & ~Copyable>: PlatformWatchdog, ~Copyable {
  private enum Action {
    @_semantics("tarwin.context.any")
    static var reset: UInt8 { 0x01 }
    @_semantics("tarwin.context.any")
    static var setCountdown: UInt8 { 0x06 }
    @_semantics("tarwin.context.any")
    static var queryRunning: UInt8 { 0x08 }
    @_semantics("tarwin.context.any")
    static var setRunning: UInt8 { 0x09 }
    @_semantics("tarwin.context.any")
    static var queryStopped: UInt8 { 0x0a }
    @_semantics("tarwin.context.any")
    static var setStopped: UInt8 { 0x0b }
    @_semantics("tarwin.context.any")
    static var setReboot: UInt8 { 0x11 }
    @_semantics("tarwin.context.any")
    static var queryStatus: UInt8 { 0x20 }
    @_semantics("tarwin.context.any")
    static var setStatus: UInt8 { 0x21 }
  }
  private enum Operation {
    @_semantics("tarwin.context.any")
    static var readValue: UInt8 { 0 }
    @_semantics("tarwin.context.any")
    static var readCountdown: UInt8 { 1 }
    @_semantics("tarwin.context.any")
    static var writeValue: UInt8 { 2 }
    @_semantics("tarwin.context.any")
    static var writeCountdown: UInt8 { 3 }
  }

  private var io: IO
  private let instructions: UnsafeMutableBufferPointer<WatchdogInstruction>
  private let count: Int
  /// Milliseconds per count.
  public let periodMilliseconds: UInt32
  public let minimumCount: UInt32
  public let maximumCount: UInt32
  /// The hardware stops counting by itself in sleep states.
  public let stopsInSleep: Bool

  /// Bytes of the smallest watchdog-specific header. The field at offset
  /// 36 is the length after ACPI's 36-byte standard header, so entries of
  /// a table with a larger backwards-compatible header begin after it.
  @_semantics("tarwin.context.any")
  private static var minimumTableBytes: Int { 68 }
  @_semantics("tarwin.context.any")
  private static var minimumHeaderBytes: Int { 32 }
  @_semantics("tarwin.context.any")
  private static var entryBytes: Int { 24 }

  /// Whether WDAT format revision 1 defines this action. The gaps are
  /// reserved, not optional actions a driver may ignore.
  @_semantics("tarwin.context.any")
  private static func definedAction(_ action: UInt8) -> Bool {
    switch action {
    case 0x01, 0x04, 0x05, 0x06, 0x08, 0x09, 0x0a, 0x0b,
      0x10, 0x11, 0x12, 0x13, 0x20, 0x21:
      return true
    default:
      return false
    }
  }

  /// Parse and validate the table of `length` bytes read through `byte`.
  /// `storage` receives the instructions, grouped by action; it must stay
  /// pinned and exclusively owned.
  // Invariant: every index written below is under `entries`, which is at
  // most `storage.count`; the caller hands the storage over exclusively.
  @_semantics("tarwin.context.any")
  @unsafe public static func make(
    io: consuming IO, storage: UnsafeMutableBufferPointer<WatchdogInstruction>, length: Int,
    byte: (Int) -> UInt8
  ) -> Result<ChipsetWatchdog<IO>, WatchdogTableError> {
    @_semantics("tarwin.context.any")
    func u32(_ offset: Int) -> UInt32 {
      UInt32(byte(offset)) | UInt32(byte(offset + 1)) << 8 | UInt32(byte(offset + 2)) << 16
        | UInt32(byte(offset + 3)) << 24
    }
    guard length >= minimumTableBytes, byte(0) == 0x57, byte(1) == 0x44, byte(2) == 0x41,
      byte(3) == 0x54, u32(4) <= UInt32(clamping: length), Int(u32(4)) >= minimumTableBytes
    else { return .failure(.damaged) }
    guard byte(8) == 1 else { return .failure(.unsupportedRevision) }
    let total = Int(u32(4))
    let watchdogHeaderBytes = Int(u32(36))
    guard watchdogHeaderBytes >= minimumHeaderBytes,
      watchdogHeaderBytes <= total - 36
    else { return .failure(.damaged) }
    let headerBytes = 36 + watchdogHeaderBytes
    // Header fields marked Reserved in the WDAT format carry no meaning.
    // Nonzero bytes are damage, not forward-compatible data: the header
    // length already says where any future extension ends.
    for offset in [45, 46, 47, 61, 62, 63] where byte(offset) != 0 {
      return .failure(.damaged)
    }
    var sum: UInt8 = 0
    var index = 0
    while index < total {
      sum &+= byte(index)
      index += 1
    }
    guard sum == 0 else { return .failure(.damaged) }
    let entries = Int(u32(64))
    guard entries == (total - headerBytes) / entryBytes,
      (total - headerBytes) % entryBytes == 0
    else { return .failure(.damaged) }
    let flags = byte(60)
    guard flags & 1 != 0 else { return .failure(.disabled) }
    let period = u32(48)
    let maximum = u32(52)
    let minimum = u32(56)
    guard period > 0, maximum > 0, minimum <= maximum else { return .failure(.incomplete) }
    // Firmware chose both factors; neither product may be assumed to fit.
    let (periodNanoseconds, periodOverflows) = UInt64(period).multipliedReportingOverflow(
      by: 1_000_000)
    let (_, rangeOverflows) = periodNanoseconds.multipliedReportingOverflow(by: UInt64(maximum))
    guard !periodOverflows, !rangeOverflows else { return .failure(.unrepresentableRange) }
    guard entries <= storage.count else { return .failure(.tooManyInstructions) }

    var stored = 0
    while stored < entries {
      let base = headerBytes + stored * entryBytes
      var entry = WatchdogInstruction()
      entry.action = byte(base)
      let operation = byte(base + 1)
      entry.operation = operation & 0x7f
      entry.preserve = operation & 0x80 != 0
      entry.space = byte(base + 4)
      let bits = byte(base + 5)
      entry.bitWidth = bits
      entry.shift = byte(base + 6)
      let access = byte(base + 7)
      entry.address = UInt64(u32(base + 8)) | UInt64(u32(base + 12)) << 32
      entry.value = u32(base + 16)
      entry.mask = u32(base + 20)
      // Access size 0 is "undefined": the register width then decides.
      switch access {
      case 1: entry.width = 1
      case 2: entry.width = 2
      case 3: entry.width = 4
      case 0 where bits == 8 || bits == 16 || bits == 32: entry.width = bits / 8
      default: return .failure(.unsupportedInstruction)
      }
      let registerBits = UInt32(bits == 0 ? entry.width * 8 : bits)
      let highestMaskBit = entry.mask == 0 ? 0 : UInt32(31 - entry.mask.leadingZeroBitCount)
      let (endAddress, addressOverflow) = entry.address.addingReportingOverflow(
        UInt64(entry.width) - 1)
      guard definedAction(entry.action), byte(base + 2) == 0, byte(base + 3) == 0,
        entry.operation <= Operation.writeCountdown, entry.space <= 1, entry.address != 0,
        bits == 0 || bits == 8 || bits == 16 || bits == 32,
        entry.mask != 0, UInt32(entry.shift) < registerBits,
        UInt32(entry.shift) + highestMaskBit < registerBits,
        !addressOverflow, entry.space == 0 || endAddress <= 0xffff
      else { return .failure(.unsupportedInstruction) }
      // Keep the entries grouped by action and, within an action, in table
      // order: an action is its instructions executed in sequence.
      var slot = stored
      while slot > 0, unsafe storage[slot - 1].action > entry.action {
        unsafe storage[slot] = storage[slot - 1]
        slot -= 1
      }
      unsafe storage[slot] = entry
      stored += 1
    }
    let watchdog = unsafe ChipsetWatchdog(
      io: io, instructions: storage, count: entries, period: period, minimum: minimum,
      maximum: maximum, stopsInSleep: flags & 0x80 != 0)
    guard watchdog.has(Action.reset), watchdog.has(Action.setCountdown),
      watchdog.has(Action.setRunning),
      watchdog.actionPerformsWrite(Action.reset), watchdog.actionPerformsWrite(Action.setRunning)
    else { return .failure(.incomplete) }
    // A countdown instruction whose mask cannot hold the whole count range
    // silently truncates large timeouts. The masks of every write-countdown
    // instruction form one value-wide coverage union; because every count up
    // to the maximum is programmable, every bit below its highest bit must be
    // covered. Write-value instructions may unlock or configure the action,
    // but at least one real countdown write is required.
    var coverage: UInt32 = 0
    var writes = 0
    var scan = watchdog.first(Action.setCountdown)
    while scan < entries, unsafe storage[scan].action == Action.setCountdown {
      let instruction = unsafe storage[scan]
      if instruction.operation == Operation.writeCountdown {
        coverage |= instruction.mask
        writes += 1
      }
      scan += 1
    }
    let highestCountBit = UInt32(31 - maximum.leadingZeroBitCount)
    let needed = highestCountBit == 31 ? UInt32.max : (UInt32(1) << (highestCountBit + 1)) - 1
    guard writes > 0, coverage & needed == needed else { return .failure(.incomplete) }
    return .success(watchdog)
  }

  // Invariant: `make` initialized `count` entries of `instructions` before
  // calling this, and hands the storage on from its own caller.
  @_semantics("tarwin.context.any")
  @unsafe private init(
    io: consuming IO, instructions: UnsafeMutableBufferPointer<WatchdogInstruction>, count: Int,
    period: UInt32, minimum: UInt32, maximum: UInt32, stopsInSleep: Bool
  ) {
    self.io = io
    unsafe self.instructions = instructions
    self.count = count
    periodMilliseconds = period
    minimumCount = minimum
    maximumCount = maximum
    self.stopsInSleep = stopsInSleep
  }

  /// Index of the first instruction of `action`, by binary search.
  // Invariant: `count` entries of `instructions` were initialized by `make`,
  // and every index used here is below `count`.
  @_semantics("tarwin.context.any")
  private func first(_ action: UInt8) -> Int {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      if unsafe instructions[middle].action < action { low = middle + 1 } else { high = middle }
    }
    return low
  }

  // Invariant: `count` entries of `instructions` were initialized by `make`,
  // and every index used here is below `count`.
  @_semantics("tarwin.context.any")
  private func has(_ action: UInt8) -> Bool {
    let index = first(action)
    guard index < count else { return false }
    return unsafe instructions[index].action == action
  }

  /// Whether an action has at least one instruction that changes hardware.
  // Invariant: `count` entries of `instructions` were initialized by `make`.
  @_semantics("tarwin.context.any")
  private func actionPerformsWrite(_ action: UInt8) -> Bool {
    var index = first(action)
    while index < count, unsafe instructions[index].action == action {
      let operation = unsafe instructions[index].operation
      if operation == Operation.writeValue || operation == Operation.writeCountdown { return true }
      index += 1
    }
    return false
  }

  /// Perform `action`. Returns nil when the table does not define it;
  /// otherwise the last value read (a comparison reads as 1 or 0), or 0
  /// for an action that only writes.
  // Invariant: `count` entries of `instructions` were initialized by `make`,
  // and every index used here is below `count`.
  @_semantics("tarwin.context.any")
  private mutating func run(_ action: UInt8, parameter: UInt32 = 0) -> UInt32? {
    var index = first(action)
    guard index < count, unsafe instructions[index].action == action else { return nil }
    var result: UInt32 = 0
    // A query action is the conjunction of its value tests: executing the
    // sequence and keeping only the last answer would let one stopped bit
    // be hidden by a later unrelated pass.
    var sawValueTest = false
    var valueTestsPassed = true
    while index < count {
      let entry = unsafe instructions[index]
      guard entry.action == action else { break }
      let shift = UInt32(entry.shift)
      switch entry.operation {
      case Operation.readValue:
        let read = io.read(space: entry.space, address: entry.address, width: entry.width)
        sawValueTest = true
        valueTestsPassed = valueTestsPassed && (read >> shift) & entry.mask == entry.value
      case Operation.readCountdown:
        let read = io.read(space: entry.space, address: entry.address, width: entry.width)
        result = (read >> shift) & entry.mask
      default:
        let source = entry.operation == Operation.writeValue ? entry.value : parameter
        var value = (source & entry.mask) << shift
        if entry.preserve {
          let old = io.read(space: entry.space, address: entry.address, width: entry.width)
          value |= old & ~(entry.mask << shift)
        }
        io.write(space: entry.space, address: entry.address, width: entry.width, value)
      }
      index += 1
    }
    return sawValueTest ? (valueTestsPassed ? 1 : 0) : result
  }

  // MARK: PlatformWatchdog

  @_semantics("tarwin.context.any")
  public var maximumTimeoutNanoseconds: UInt64 {
    UInt64(maximumCount) * UInt64(periodMilliseconds) * 1_000_000
  }

  @_semantics("tarwin.context.any")
  public mutating func start(timeoutNanoseconds: UInt64) -> Bool {
    let period = UInt64(periodMilliseconds) * 1_000_000
    // Round up: the hardware must never reset earlier than asked.
    let counts = max(
      timeoutNanoseconds / period + (timeoutNanoseconds % period == 0 ? 0 : 1),
      UInt64(minimumCount))
    guard timeoutNanoseconds > 0, counts <= UInt64(maximumCount) else { return false }
    // Expiry must reset the machine, where the firmware lets us choose.
    _ = run(Action.setReboot)
    guard run(Action.setCountdown, parameter: UInt32(counts)) != nil,
      run(Action.setRunning) != nil, run(Action.reset) != nil
    else { return false }
    // Where the hardware can say so, believe only what it says.
    if let running = run(Action.queryRunning), running == 0 { return false }
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func service() -> Bool {
    guard run(Action.reset) != nil else { return false }
    // A reload write to hardware that is no longer running guards nothing.
    // Firmware does not always expose a query, but where it does the answer
    // is the authoritative evidence of whether the service was accepted.
    if let running = run(Action.queryRunning), running == 0 { return false }
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func stop() -> Bool {
    guard run(Action.setStopped) != nil else { return stopsInSleep }
    if let stopped = run(Action.queryStopped), stopped == 0 { return stopsInSleep }
    return true
  }

  /// Whether the previous boot ended in a watchdog reset, clearing the
  /// hardware's indication so that it describes one boot only. Nil when
  /// the chipset does not report it.
  @_semantics("tarwin.context.any")
  public mutating func takeWatchdogResetIndication() -> Bool? {
    guard let status = run(Action.queryStatus) else { return nil }
    if status != 0 { _ = run(Action.setStatus) }
    return status != 0
  }
}
