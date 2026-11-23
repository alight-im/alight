// Tarwin §28.4 rule 2: a panic record goes "to the firmware's persistent
// error store where one exists". On machines with ACPI that store is
// described by the Error Record Serialization Table (ERST): the firmware
// lists, for each serialization action, the register instructions that
// perform it, and lends a memory range (the error log address range)
// through which one record at a time is handed over. A record in the store
// survives a cold reset and a power cut, which the reserved RAM region of
// §28.4 does not.
//
// The store takes records in the Common Platform Error Record format, each
// no longer than the error log address range, which is usually far smaller
// than a panic record. A panic record is therefore stored as a sequence of
// chunks, one error record per chunk, and put together again at the next
// boot. The chunks of the stored panic record are always a prefix of the
// chunk numbers: they are written in ascending order and cleared in
// descending order, so the stored set is found by bisection and nothing is
// ever left behind where no later boot would look.
//
// The table comes from firmware and is checked in full before any register
// is touched. Every wait is bounded by the time the caller allows, and
// every action by a step count, so a store that never answers cannot hold
// the panic path.

/// Register and memory access for the error record store. `space` is the
/// ACPI address space (0 system memory, 1 system I/O) and `width` the
/// access size in bytes (1, 2, 4 or 8; at most 4 in I/O space). Every
/// method must be callable with interrupts masked and must not block or
/// allocate: the store is written from the panic path.
public protocol ErrorStoreIO: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt64)
  /// Make the error log address range accessible. Called once, when the
  /// store is made. False refuses the store.
  @_semantics("tarwin.context.any")
  mutating func mapLog(physical: UInt64, length: UInt64) -> Bool
  @_semantics("tarwin.context.any")
  mutating func logByte(_ offset: UInt64) -> UInt8
  @_semantics("tarwin.context.any")
  mutating func setLogByte(_ offset: UInt64, _ value: UInt8)
  /// Copy `count` bytes of physical memory for the firmware's MOVE_DATA
  /// instruction. The composition decides which ranges firmware may name;
  /// false fails the action.
  @_semantics("tarwin.context.any")
  mutating func move(source: UInt64, destination: UInt64, count: UInt64) -> Bool
  /// Busy-wait for at least this long.
  @_semantics("tarwin.context.any")
  mutating func stall(microseconds: UInt64)
}

/// One instruction entry of the table, as validated.
public struct ErrorStoreInstruction: Sendable, Equatable {
  var action: UInt8 = 0
  var instruction: UInt8 = 0
  var preserve = false
  var space: UInt8 = 0
  var width: UInt8 = 0
  var shift: UInt8 = 0
  var address: UInt64 = 0
  var value: UInt64 = 0
  var mask: UInt64 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

public enum ErrorStoreTableError: Error, Sendable, Equatable {
  /// Shorter than its header says, wrong signature, or a bad checksum.
  case damaged
  /// An entry uses an instruction, address space or access size this
  /// driver does not know.
  case unsupportedInstruction
  /// The table has more entries than the storage supplied.
  case tooManyInstructions
  /// The table lacks an action that writing, reading or clearing needs.
  case incomplete
  /// The error log address range is missing, too small to carry a chunk,
  /// non-volatile memory the kernel would have to manage itself, or the
  /// composition would not map it.
  case unusableRange
}

/// How an operation on the store ended. The first six are the firmware's
/// command status codes.
public enum ErrorStoreStatus: Sendable, Equatable {
  case success
  case notEnoughSpace
  case hardwareNotAvailable
  case failed
  case storeEmpty
  case recordNotFound
  /// The firmware stayed busy longer than it was allowed.
  case timedOut
}

/// What reading the stored panic record found.
public enum StoredPanicRecord: Sendable, Equatable {
  /// No panic record is stored.
  case none
  /// A whole record of this many bytes was copied out and its checksum
  /// holds.
  case record(length: UInt64)
  /// Chunks are stored but do not make one whole record: a write that was
  /// cut short, or damage. What was copied out must be discarded.
  case damaged
  /// The firmware could not perform the read.
  case unavailable(ErrorStoreStatus)
}

/// Sizes of what the store keeps per chunk.
public enum ErrorStoreLayout {
  /// Common Platform Error Record header.
  @_semantics("tarwin.context.any")
  public static var recordHeaderBytes: UInt64 { 128 }
  /// One section descriptor.
  @_semantics("tarwin.context.any")
  public static var sectionDescriptorBytes: UInt64 { 72 }
  /// The chunk header that starts the section:
  ///
  ///     0   u32  "TWPR"
  ///     4   u16  revision (1)
  ///     6   u16  chunk number
  ///     8   u16  chunk count
  ///     10  u16  zero
  ///     12  u32  length of the whole panic record
  ///     16  u32  offset of this chunk's bytes in it
  ///     20  u64  the panic's Monotonic time, the same in every chunk
  ///     28  u32  CRC-32 of the whole panic record
  @_semantics("tarwin.context.any")
  public static var chunkHeaderBytes: UInt64 { 32 }
  @_semantics("tarwin.context.any")
  public static var overheadBytes: UInt64 {
    recordHeaderBytes + sectionDescriptorBytes + chunkHeaderBytes
  }
  /// A range must carry at least this much of the panic record per chunk.
  @_semantics("tarwin.context.any")
  public static var minimumPayloadBytes: UInt64 { 256 }
  /// The longest panic record (§28.4).
  @_semantics("tarwin.context.any")
  public static var maximumRecordBytes: UInt64 { 1 << 20 }
  /// Record identifiers of the chunks: this with the chunk number in its
  /// low sixteen bits.
  @_semantics("tarwin.context.any")
  public static var recordIdentifierBase: UInt64 { 0x5441_5257_494e_0000 }
  @_semantics("tarwin.context.any")
  static var chunkMagic: UInt32 { 0x5250_5754 }
  @_semantics("tarwin.context.any")
  static var chunkRevision: UInt16 { 1 }

  /// Creator of the records, their notification type and the type of the
  /// chunk section, as GUIDs in their stored byte order.
  @_semantics("tarwin.context.any")
  static func guidByte(_ which: Int, _ index: Int) -> UInt8 {
    let low: UInt64
    let high: UInt64
    switch which {
    case 0: (low, high) = (0x4a39_569b_b470_2204, 0x120f_d3ee_17b2_efb6)
    case 1: (low, high) = (0x4ecc_b533_098d_f534, 0x8a89_8fe2_610e_e998)
    default: (low, high) = (0x46f1_6289_a510_b65a, 0xdea7_38d5_0238_fcbc)
    }
    return UInt8(truncatingIfNeeded: index < 8 ? low >> (UInt64(index) * 8) : high >> (UInt64(index - 8) * 8))
  }
}

@safe public struct ErrorRecordStore<IO: ErrorStoreIO & ~Copyable>: ~Copyable {
  private enum Action {
    @_semantics("tarwin.context.any")
    static var beginWrite: UInt8 { 0x00 }
    @_semantics("tarwin.context.any")
    static var beginRead: UInt8 { 0x01 }
    @_semantics("tarwin.context.any")
    static var beginClear: UInt8 { 0x02 }
    @_semantics("tarwin.context.any")
    static var end: UInt8 { 0x03 }
    @_semantics("tarwin.context.any")
    static var setRecordOffset: UInt8 { 0x04 }
    @_semantics("tarwin.context.any")
    static var execute: UInt8 { 0x05 }
    @_semantics("tarwin.context.any")
    static var checkBusy: UInt8 { 0x06 }
    @_semantics("tarwin.context.any")
    static var commandStatus: UInt8 { 0x07 }
    @_semantics("tarwin.context.any")
    static var setRecordIdentifier: UInt8 { 0x09 }
    @_semantics("tarwin.context.any")
    static var logRange: UInt8 { 0x0d }
    @_semantics("tarwin.context.any")
    static var logLength: UInt8 { 0x0e }
    @_semantics("tarwin.context.any")
    static var logAttributes: UInt8 { 0x0f }
    @_semantics("tarwin.context.any")
    static var timings: UInt8 { 0x10 }
  }
  private enum Instruction {
    @_semantics("tarwin.context.any")
    static var readRegister: UInt8 { 0x00 }
    @_semantics("tarwin.context.any")
    static var readRegisterValue: UInt8 { 0x01 }
    @_semantics("tarwin.context.any")
    static var writeRegister: UInt8 { 0x02 }
    @_semantics("tarwin.context.any")
    static var writeRegisterValue: UInt8 { 0x03 }
    @_semantics("tarwin.context.any")
    static var noop: UInt8 { 0x04 }
    @_semantics("tarwin.context.any")
    static var loadVar1: UInt8 { 0x05 }
    @_semantics("tarwin.context.any")
    static var loadVar2: UInt8 { 0x06 }
    @_semantics("tarwin.context.any")
    static var storeVar1: UInt8 { 0x07 }
    @_semantics("tarwin.context.any")
    static var add: UInt8 { 0x08 }
    @_semantics("tarwin.context.any")
    static var subtract: UInt8 { 0x09 }
    @_semantics("tarwin.context.any")
    static var addValue: UInt8 { 0x0a }
    @_semantics("tarwin.context.any")
    static var subtractValue: UInt8 { 0x0b }
    @_semantics("tarwin.context.any")
    static var stall: UInt8 { 0x0c }
    @_semantics("tarwin.context.any")
    static var stallWhileTrue: UInt8 { 0x0d }
    @_semantics("tarwin.context.any")
    static var skipNextIfTrue: UInt8 { 0x0e }
    @_semantics("tarwin.context.any")
    static var goTo: UInt8 { 0x0f }
    @_semantics("tarwin.context.any")
    static var setSourceBase: UInt8 { 0x10 }
    @_semantics("tarwin.context.any")
    static var setDestinationBase: UInt8 { 0x11 }
    @_semantics("tarwin.context.any")
    static var moveData: UInt8 { 0x12 }
  }

  private var io: IO
  private let instructions: UnsafeMutableBufferPointer<ErrorStoreInstruction>
  private let count: Int
  /// Bytes of the error log address range.
  public private(set) var logBytes: UInt64 = 0
  /// The longest the firmware may stay busy on one operation.
  public private(set) var operationLimitMicroseconds: UInt64
  /// Microseconds stalled since the current budget began.
  private var stalled: UInt64 = 0
  /// Where `stalled` must stop.
  private var allowance: UInt64 = 0
  private var var1: UInt64 = 0
  private var var2: UInt64 = 0
  private var sourceBase: UInt64 = 0
  private var destinationBase: UInt64 = 0

  @_semantics("tarwin.context.any")
  private static var headerBytes: Int { 48 }
  @_semantics("tarwin.context.any")
  private static var entryBytes: Int { 32 }
  /// Instructions one action may execute, jumps and waits included.
  @_semantics("tarwin.context.any")
  private static var stepLimit: Int { 4096 }
  /// Stall between two looks at the busy status.
  @_semantics("tarwin.context.any")
  private static var pollMicroseconds: UInt64 { 50 }

  /// Parse and validate the table of `length` bytes read through `byte`,
  /// then ask the firmware for its error log address range and map it.
  /// `storage` receives the instructions, grouped by action; it must stay
  /// pinned and exclusively owned. `operationLimitMicroseconds` bounds how
  /// long the firmware may stay busy on one operation, whatever it claims
  /// for itself.
  // Invariant: every index written below is under `entries`, which is at
  // most `storage.count`; the caller hands the storage over exclusively.
  @_semantics("tarwin.context.any")
  @unsafe public static func make(
    io: consuming IO, storage: UnsafeMutableBufferPointer<ErrorStoreInstruction>, length: Int,
    operationLimitMicroseconds: UInt64, byte: (Int) -> UInt8
  ) -> Result<ErrorRecordStore<IO>, ErrorStoreTableError> {
    @_semantics("tarwin.context.any")
    func u32(_ offset: Int) -> UInt32 {
      UInt32(byte(offset)) | UInt32(byte(offset + 1)) << 8 | UInt32(byte(offset + 2)) << 16
        | UInt32(byte(offset + 3)) << 24
    }
    @_semantics("tarwin.context.any")
    func u64(_ offset: Int) -> UInt64 { UInt64(u32(offset)) | UInt64(u32(offset + 4)) << 32 }
    guard length >= headerBytes, byte(0) == 0x45, byte(1) == 0x52, byte(2) == 0x53,
      byte(3) == 0x54, u32(4) <= UInt32(clamping: length), Int(u32(4)) >= headerBytes,
      operationLimitMicroseconds > 0
    else { return .failure(.damaged) }
    let total = Int(u32(4))
    var sum: UInt8 = 0
    var index = 0
    while index < total {
      sum &+= byte(index)
      index += 1
    }
    guard sum == 0 else { return .failure(.damaged) }
    let entries = Int(u32(44))
    guard entries <= (total - headerBytes) / entryBytes else { return .failure(.damaged) }
    guard entries <= storage.count else { return .failure(.tooManyInstructions) }

    var stored = 0
    while stored < entries {
      let base = headerBytes + stored * entryBytes
      var entry = ErrorStoreInstruction()
      entry.action = byte(base)
      entry.instruction = byte(base + 1)
      entry.preserve = byte(base + 2) & 1 != 0
      entry.space = byte(base + 4)
      let bits = byte(base + 5)
      entry.shift = byte(base + 6)
      let access = byte(base + 7)
      entry.address = u64(base + 8)
      entry.value = u64(base + 16)
      entry.mask = u64(base + 24)
      guard entry.instruction <= Instruction.moveData else {
        return .failure(.unsupportedInstruction)
      }
      // These five touch no register; firmware may leave theirs empty.
      let registerless =
        entry.instruction == Instruction.noop || entry.instruction == Instruction.add
        || entry.instruction == Instruction.subtract || entry.instruction == Instruction.stall
        || entry.instruction == Instruction.goTo
      if registerless {
        entry.width = 0
      } else {
        // Access size 0 is "undefined": the register width then decides.
        switch access {
        case 1: entry.width = 1
        case 2: entry.width = 2
        case 3: entry.width = 4
        case 4: entry.width = 8
        case 0 where bits == 8 || bits == 16 || bits == 32 || bits == 64: entry.width = bits / 8
        default: return .failure(.unsupportedInstruction)
        }
        guard entry.space <= 1, entry.address != 0, entry.shift < entry.width * 8,
          entry.space == 0 || (entry.address <= 0xffff && entry.width <= 4)
        else { return .failure(.unsupportedInstruction) }
      }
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
    var store = unsafe ErrorRecordStore(
      io: io, instructions: storage, count: entries, limit: operationLimitMicroseconds)
    guard store.has(Action.beginWrite), store.has(Action.beginRead), store.has(Action.beginClear),
      store.has(Action.end), store.has(Action.setRecordOffset), store.has(Action.execute),
      store.has(Action.checkBusy), store.has(Action.commandStatus),
      store.has(Action.setRecordIdentifier), store.has(Action.logRange),
      store.has(Action.logLength)
    else { return .failure(.incomplete) }

    store.allowance = operationLimitMicroseconds
    guard let range = store.run(Action.logRange), let bytes = store.run(Action.logLength),
      range != 0, !range.addingReportingOverflow(bytes).overflow,
      bytes >= ErrorStoreLayout.overheadBytes + ErrorStoreLayout.minimumPayloadBytes
    else { return .failure(.unusableRange) }
    // A non-volatile range is a store the kernel would have to lay out and
    // scan by itself; the reads and clears below would mean nothing there.
    if let attributes = store.run(Action.logAttributes), attributes & 2 != 0 {
      return .failure(.unusableRange)
    }
    // A record's length is 32 bits wide; no chunk needs more than a panic
    // record and its framing.
    let usable = min(bytes, ErrorStoreLayout.maximumRecordBytes + ErrorStoreLayout.overheadBytes)
    guard store.io.mapLog(physical: range, length: usable) else { return .failure(.unusableRange) }
    store.logBytes = usable
    if let timings = store.run(Action.timings), timings >> 32 != 0 {
      store.operationLimitMicroseconds = min(timings >> 32, operationLimitMicroseconds)
    }
    return .success(store)
  }

  // Invariant: `make` initialized `count` entries of `instructions` before
  // calling this, and hands the storage on from its own caller.
  @_semantics("tarwin.context.any")
  @unsafe private init(
    io: consuming IO, instructions: UnsafeMutableBufferPointer<ErrorStoreInstruction>, count: Int,
    limit: UInt64
  ) {
    self.io = io
    unsafe self.instructions = instructions
    self.count = count
    operationLimitMicroseconds = limit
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

  @_semantics("tarwin.context.any")
  private mutating func region(_ entry: ErrorStoreInstruction) -> UInt64 {
    (io.read(space: entry.space, address: entry.address, width: entry.width) >> UInt64(entry.shift))
      & entry.mask
  }

  @_semantics("tarwin.context.any")
  private mutating func setRegion(_ entry: ErrorStoreInstruction, _ source: UInt64) {
    let shift = UInt64(entry.shift)
    var value = (source & entry.mask) << shift
    if entry.preserve {
      let old = io.read(space: entry.space, address: entry.address, width: entry.width)
      value |= old & ~(entry.mask << shift)
    }
    io.write(space: entry.space, address: entry.address, width: entry.width, value)
  }

  /// Stall, charging the current allowance. False once it is spent.
  @_semantics("tarwin.context.any")
  private mutating func wait(_ microseconds: UInt64) -> Bool {
    guard stalled < allowance else { return false }
    let granted = min(max(microseconds, 1), allowance - stalled)
    io.stall(microseconds: granted)
    stalled += granted
    return granted >= microseconds
  }

  /// Perform `action`. Returns nil when the table does not define it or the
  /// firmware's instructions could not be carried out (a jump outside the
  /// action, a refused move, a wait past the allowance, too many steps);
  /// otherwise the last value read (a comparison reads as 1 or 0), or 0
  /// for an action that only writes.
  // Invariant: `count` entries of `instructions` were initialized by `make`,
  // and every index used here is checked to be below `count`.
  @_semantics("tarwin.context.any")
  private mutating func run(_ action: UInt8, parameter: UInt64 = 0) -> UInt64? {
    let start = first(action)
    guard start < count, unsafe instructions[start].action == action else { return nil }
    var index = start
    var result: UInt64 = 0
    var steps = 0
    while index < count {
      let entry = unsafe instructions[index]
      guard entry.action == action else { break }
      steps += 1
      guard steps <= ErrorRecordStore.stepLimit else { return nil }
      index += 1
      switch entry.instruction {
      case Instruction.readRegister: result = region(entry)
      case Instruction.readRegisterValue: result = region(entry) == entry.value ? 1 : 0
      case Instruction.writeRegister: setRegion(entry, parameter)
      case Instruction.writeRegisterValue: setRegion(entry, entry.value)
      case Instruction.noop: break
      case Instruction.loadVar1: var1 = region(entry)
      case Instruction.loadVar2: var2 = region(entry)
      case Instruction.storeVar1: setRegion(entry, var1)
      case Instruction.add: var1 = var1 &+ var2
      case Instruction.subtract: var1 = var2 &- var1
      case Instruction.addValue: setRegion(entry, region(entry) &+ entry.value)
      case Instruction.subtractValue: setRegion(entry, region(entry) &- entry.value)
      case Instruction.stall: guard wait(entry.value) else { return nil }
      case Instruction.stallWhileTrue:
        while region(entry) == entry.value {
          guard wait(var1) else { return nil }
        }
      case Instruction.skipNextIfTrue: if region(entry) == entry.value { index += 1 }
      case Instruction.goTo:
        // The target is an index among this action's own instructions.
        guard entry.value < UInt64(count - start) else { return nil }
        let target = start + Int(entry.value)
        guard unsafe instructions[target].action == action else { return nil }
        index = target
      case Instruction.setSourceBase: sourceBase = region(entry)
      case Instruction.setDestinationBase: destinationBase = region(entry)
      default:
        let offset = region(entry)
        let (source, sourceOverflows) = sourceBase.addingReportingOverflow(offset)
        let (destination, destinationOverflows) = destinationBase.addingReportingOverflow(offset)
        guard !sourceOverflows, !destinationOverflows,
          io.move(source: source, destination: destination, count: var2)
        else { return nil }
      }
    }
    return result
  }

  /// Execute the operation that was begun, wait for the firmware and end
  /// the operation whatever happened.
  @_semantics("tarwin.context.any")
  private mutating func complete() -> ErrorStoreStatus {
    var status = ErrorStoreStatus.failed
    let limit = min(allowance, stalled.addingReportingOverflow(operationLimitMicroseconds).partialValue)
    let outer = allowance
    allowance = max(limit, stalled)
    if run(Action.execute) != nil {
      var busy = run(Action.checkBusy)
      while let still = busy, still != 0, wait(ErrorRecordStore.pollMicroseconds) {
        busy = run(Action.checkBusy)
      }
      if let still = busy {
        if still != 0 {
          status = .timedOut
        } else if let code = run(Action.commandStatus) {
          switch code {
          case 0: status = .success
          case 1: status = .notEnoughSpace
          case 2: status = .hardwareNotAvailable
          case 4: status = .storeEmpty
          case 5: status = .recordNotFound
          default: status = .failed
          }
        }
      }
    }
    allowance = outer
    _ = run(Action.end)
    return status
  }

  // MARK: The log range

  @_semantics("tarwin.context.any")
  private mutating func put(_ offset: UInt64, _ value: UInt64, bytes: UInt64) {
    var index: UInt64 = 0
    while index < bytes {
      io.setLogByte(offset + index, UInt8(truncatingIfNeeded: value >> (index * 8)))
      index += 1
    }
  }

  @_semantics("tarwin.context.any")
  private mutating func get(_ offset: UInt64, bytes: UInt64) -> UInt64 {
    var value: UInt64 = 0
    var index: UInt64 = 0
    while index < bytes {
      value |= UInt64(io.logByte(offset + index)) << (index * 8)
      index += 1
    }
    return value
  }

  @_semantics("tarwin.context.any")
  private mutating func putGUID(_ offset: UInt64, _ which: Int) {
    var index = 0
    while index < 16 {
      io.setLogByte(offset + UInt64(index), ErrorStoreLayout.guidByte(which, index))
      index += 1
    }
  }

  // MARK: Panic records

  /// Bytes of a panic record one chunk carries.
  @_semantics("tarwin.context.any")
  public var chunkPayloadBytes: UInt64 { logBytes - ErrorStoreLayout.overheadBytes }

  /// Chunks a panic record of `length` bytes takes.
  @_semantics("tarwin.context.any")
  public func chunkCount(length: UInt64) -> UInt64 {
    (length + chunkPayloadBytes - 1) / chunkPayloadBytes
  }

  @_semantics("tarwin.context.any")
  private static func identifier(_ chunk: UInt64) -> UInt64 {
    ErrorStoreLayout.recordIdentifierBase | chunk
  }

  /// Store the panic record of `length` bytes read through `byte`,
  /// replacing the one stored before. `time` is the panic's Monotonic
  /// time. The whole write may stall for at most `budgetMicroseconds`.
  /// Anything but `.success` means the store holds no whole record: the
  /// next boot will find the chunks that were written, see that they do
  /// not make a record and clear them.
  @_semantics("tarwin.context.any")
  public mutating func writePanicRecord(
    length: UInt64, time: UInt64, budgetMicroseconds: UInt64, byte: (UInt64) -> UInt8
  ) -> ErrorStoreStatus {
    guard length > 0, length <= ErrorStoreLayout.maximumRecordBytes else { return .failed }
    let payload = chunkPayloadBytes
    let chunks = chunkCount(length: length)
    var crc: UInt32 = 0xffff_ffff
    var offset: UInt64 = 0
    while offset < length {
      crc = crc32Step(crc, byte(offset))
      offset += 1
    }
    crc ^= 0xffff_ffff
    stalled = 0
    allowance = budgetMicroseconds

    let header = ErrorStoreLayout.recordHeaderBytes
    let descriptor = ErrorStoreLayout.sectionDescriptorBytes
    let framing = ErrorStoreLayout.overheadBytes
    var chunk: UInt64 = 0
    offset = 0
    while chunk < chunks {
      let carried = min(payload, length - offset)
      let section = ErrorStoreLayout.chunkHeaderBytes + carried
      // The record header.
      var index: UInt64 = 0
      while index < framing {
        io.setLogByte(index, 0)
        index += 1
      }
      put(0, 0x5245_5043, bytes: 4)
      put(4, 0x0100, bytes: 2)
      put(6, 0xffff_ffff, bytes: 4)
      put(10, 1, bytes: 2)
      put(12, 1, bytes: 4)  // fatal
      put(20, framing + carried, bytes: 4)
      putGUID(64, 0)
      putGUID(80, 1)
      put(96, ErrorRecordStore.identifier(chunk), bytes: 8)
      put(108, 0x5245, bytes: 2)  // the serialization signature
      // The section descriptor.
      put(header, header + descriptor, bytes: 4)
      put(header + 4, section, bytes: 4)
      put(header + 8, 0x0100, bytes: 2)
      put(header + 12, 1, bytes: 4)  // primary
      putGUID(header + 16, 2)
      put(header + 48, 1, bytes: 4)
      // The chunk.
      let body = header + descriptor
      put(body, UInt64(ErrorStoreLayout.chunkMagic), bytes: 4)
      put(body + 4, UInt64(ErrorStoreLayout.chunkRevision), bytes: 2)
      put(body + 6, chunk, bytes: 2)
      put(body + 8, chunks, bytes: 2)
      put(body + 12, length, bytes: 4)
      put(body + 16, offset, bytes: 4)
      put(body + 20, time, bytes: 8)
      put(body + 28, UInt64(crc), bytes: 4)
      index = 0
      while index < carried {
        io.setLogByte(framing + index, byte(offset + index))
        index += 1
      }

      guard run(Action.beginWrite) != nil, run(Action.setRecordOffset, parameter: 0) != nil
      else {
        _ = run(Action.end)
        return .failed
      }
      let status = complete()
      guard status == .success else { return status }
      offset += carried
      chunk += 1
    }
    return .success
  }

  /// Ask the firmware for chunk `chunk` and leave it in the log range.
  @_semantics("tarwin.context.any")
  private mutating func fetch(_ chunk: UInt64) -> ErrorStoreStatus {
    stalled = 0
    allowance = operationLimitMicroseconds
    guard run(Action.beginRead) != nil, run(Action.setRecordOffset, parameter: 0) != nil,
      run(Action.setRecordIdentifier, parameter: ErrorRecordStore.identifier(chunk)) != nil
    else {
      _ = run(Action.end)
      return .failed
    }
    return complete()
  }

  /// Copy the stored panic record out through `put`, at most `capacity`
  /// bytes. Nothing is cleared: call `clearPanicRecord` once the record is
  /// safe elsewhere, or when the store holds chunks that make no record.
  @_semantics("tarwin.context.any")
  public mutating func readPanicRecord(capacity: UInt64, put: (UInt64, UInt8) -> Void)
    -> StoredPanicRecord
  {
    let header = ErrorStoreLayout.recordHeaderBytes
    let body = header + ErrorStoreLayout.sectionDescriptorBytes
    let framing = ErrorStoreLayout.overheadBytes
    var chunk: UInt64 = 0
    var chunks: UInt64 = 1
    var length: UInt64 = 0
    var time: UInt64 = 0
    var expected: UInt64 = 0
    var offset: UInt64 = 0
    var crc: UInt32 = 0xffff_ffff
    while chunk < chunks {
      let status = fetch(chunk)
      if status == .recordNotFound || status == .storeEmpty {
        return chunk == 0 ? .none : .damaged
      }
      guard status == .success else { return .unavailable(status) }
      let recordLength = get(20, bytes: 4)
      let section = get(header + 4, bytes: 4)
      guard get(0, bytes: 4) == 0x5245_5043, recordLength >= framing, recordLength <= logBytes,
        get(96, bytes: 8) == ErrorRecordStore.identifier(chunk), get(header, bytes: 4) == body,
        section == recordLength - body,
        get(body, bytes: 4) == UInt64(ErrorStoreLayout.chunkMagic),
        get(body + 4, bytes: 2) == UInt64(ErrorStoreLayout.chunkRevision),
        get(body + 6, bytes: 2) == chunk, get(body + 16, bytes: 4) == offset
      else { return .damaged }
      var index = 0
      while index < 16 {
        guard io.logByte(header + 16 + UInt64(index)) == ErrorStoreLayout.guidByte(2, index) else {
          return .damaged
        }
        index += 1
      }
      let carried = recordLength - framing
      if chunk == 0 {
        chunks = get(body + 8, bytes: 2)
        length = get(body + 12, bytes: 4)
        time = get(body + 20, bytes: 8)
        expected = get(body + 28, bytes: 4)
        guard chunks > 0, length > 0, length <= ErrorStoreLayout.maximumRecordBytes,
          length <= capacity
        else { return .damaged }
      } else {
        guard get(body + 8, bytes: 2) == chunks, get(body + 12, bytes: 4) == length,
          get(body + 20, bytes: 8) == time, get(body + 28, bytes: 4) == expected
        else { return .damaged }
      }
      // Every chunk carries something, and only the last one ends the record.
      guard carried > 0, carried <= length - offset,
        (chunk + 1 == chunks) == (offset + carried == length)
      else { return .damaged }
      var copied: UInt64 = 0
      while copied < carried {
        let value = io.logByte(framing + copied)
        crc = crc32Step(crc, value)
        put(offset + copied, value)
        copied += 1
      }
      offset += carried
      chunk += 1
    }
    guard UInt64(crc ^ 0xffff_ffff) == expected else { return .damaged }
    return .record(length: length)
  }

  /// Clear every stored chunk, last first, so that an interrupted clear
  /// still leaves a prefix. Costs one read per halving of the largest
  /// possible chunk count, then one clear per stored chunk. Returns
  /// `.success` when nothing is stored afterwards.
  @_semantics("tarwin.context.any")
  public mutating func clearPanicRecord() -> ErrorStoreStatus {
    // The stored chunks are 0..<stored; find `stored` by bisection.
    var low: UInt64 = 0
    var high = chunkCount(length: ErrorStoreLayout.maximumRecordBytes)
    while low < high {
      let middle = (low + high) / 2
      switch fetch(middle) {
      case .recordNotFound, .storeEmpty: high = middle
      case .hardwareNotAvailable: return .hardwareNotAvailable
      case .timedOut: return .timedOut
      // Stored, readable or not.
      default: low = middle + 1
      }
    }
    while low > 0 {
      low -= 1
      stalled = 0
      allowance = operationLimitMicroseconds
      guard run(Action.beginClear) != nil,
        run(Action.setRecordIdentifier, parameter: ErrorRecordStore.identifier(low)) != nil
      else {
        _ = run(Action.end)
        return .failed
      }
      let status = complete()
      guard status == .success || status == .recordNotFound || status == .storeEmpty else {
        return status
      }
    }
    return .success
  }
}
