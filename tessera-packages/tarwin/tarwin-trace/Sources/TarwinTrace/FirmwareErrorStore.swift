// §28.4 rule 2: a kernel panic also writes its record "to the firmware's
// persistent error store where one exists". On ACPI machines that store is
// the Error Record Serialization Table (ERST, ACPI 6.5 section 18.5): a list
// of instructions the operating system interprets to ask the firmware to
// write, read or clear one record, which it exchanges through the error log
// address range the table names. A record is a UEFI common platform error
// record (CPER, UEFI 2.10 appendix N); the panic record is its one section.
//
// Everything here runs on the panic path of a stopped machine: nothing
// allocates, takes a lock or waits without a bound.

/// What the composition supplies: the ERST as firmware published it, the
/// registers its instructions name, physical memory, and a calibrated delay.
public protocol ErstPlatform {
  /// The length of the ERST, from its header.
  var tableBytes: UInt64 { get }
  func tableByte(_ offset: UInt64) -> UInt8
  /// Read `bytes` (1, 2, 4 or 8) at `address` of system memory (`space` 0) or
  /// port I/O (`space` 1). Nil when the platform cannot reach the register.
  func readRegister(space: UInt8, address: UInt64, bytes: UInt8) -> UInt64?
  func writeRegister(space: UInt8, address: UInt64, bytes: UInt8, value: UInt64) -> Bool
  func loadByte(physical: UInt64) -> UInt8?
  func storeByte(physical: UInt64, _ value: UInt8) -> Bool
  func stall(microseconds: UInt64)
}

public enum ErstLayout {
  public static let headerBytes: UInt64 = 48
  public static let serializationHeaderBytes: UInt64 = 12
  public static let entryCountOffset: UInt64 = 44
  public static let entryBytes: UInt64 = 32
  /// "No record" from GET_RECORD_IDENTIFIER; also not a record's identifier.
  public static let noRecord: UInt64 = .max
  /// "The first record" to SET_RECORD_IDENTIFIER; also not a record's identifier.
  public static let firstRecord: UInt64 = 0
  /// Attribute bit 1: the address range is itself the nonvolatile store.
  static let nonvolatileRange: UInt64 = 2
}

public enum ErstAction: UInt8 {
  case beginWrite = 0, beginRead, beginClear, end, setRecordOffset, executeOperation
  case checkBusyStatus, getCommandStatus, getRecordIdentifier, setRecordIdentifier
  case getRecordCount, beginDummyWrite
  case getErrorLogAddressRange = 13, getErrorLogAddressRangeLength
  case getErrorLogAddressRangeAttributes, getExecuteOperationTimings
}

enum ErstInstruction: UInt8 {
  case readRegister = 0, readRegisterValue, writeRegister, writeRegisterValue, noop
  case loadVar1, loadVar2, storeVar1, add, subtract, addValue, subtractValue
  case stall, stallWhileTrue, skipNextInstructionIfTrue, goto
  case setSourceAddressBase, setDestinationAddressBase, moveData
}

/// How one operation on the store ended.
public enum ErstResult: Equatable, Sendable {
  case done
  /// The firmware's own command status (ACPI table 18.20).
  case notEnoughSpace, hardwareNotAvailable, failed, recordStoreEmpty, recordNotFound
  /// The firmware stayed busy past the wait bound.
  case timedOut
  /// An instruction could not be run: an unknown instruction, an unreachable
  /// register, or an instruction list that did not end within its step bound.
  case instructionFault
  /// The record does not fit the error log address range.
  case tooLarge
  /// Not a record identifier a record can have.
  case invalidIdentifier
}

/// The bounds this kernel puts on firmware it does not trust to terminate.
public struct ErstLimits: Sendable {
  /// Instructions one action may run, loops included.
  public var steps: UInt64
  /// Longest wait for one EXECUTE_OPERATION when the firmware reports none
  /// or a shorter one, and the longest this kernel honours at all.
  public var minimumWaitMicroseconds: UInt64
  public var maximumWaitMicroseconds: UInt64
  /// Delay between two busy checks.
  public var pollMicroseconds: UInt64
  /// Most bytes one MOVE_DATA instruction may move.
  public var moveBytes: UInt64

  public init(
    steps: UInt64 = 4_096, minimumWaitMicroseconds: UInt64 = 100_000,
    maximumWaitMicroseconds: UInt64 = 5_000_000, pollMicroseconds: UInt64 = 50,
    moveBytes: UInt64 = 2 * 1_048_576
  ) {
    self.steps = steps
    self.minimumWaitMicroseconds = minimumWaitMicroseconds
    self.maximumWaitMicroseconds = maximumWaitMicroseconds
    self.pollMicroseconds = pollMicroseconds
    self.moveBytes = moveBytes
  }
}

/// One serialization instruction entry.
struct ErstEntry {
  let action: UInt8
  let instruction: UInt8
  let preserve: Bool
  let space: UInt8
  let bitOffset: UInt64
  let accessBytes: UInt8
  let address: UInt64
  let value: UInt64
  let mask: UInt64
}

/// The interpreter's registers, which live for one operation.
struct ErstContext {
  var value: UInt64 = 0
  var var1: UInt64 = 0
  var var2: UInt64 = 0
  var source: UInt64 = 0
  var destination: UInt64 = 0
  var stalled: UInt64 = 0
}

/// The instruction interpreter over the table's entries.
struct ErstMachine<Platform: ErstPlatform> {
  let platform: Platform
  let limits: ErstLimits
  let entries: UInt64

  func field(_ at: UInt64, bytes: UInt64) -> UInt64 {
    var value: UInt64 = 0
    var index: UInt64 = 0
    while index < bytes {
      value |= UInt64(platform.tableByte(at + index)) << (index * 8)
      index += 1
    }
    return value
  }

  func action(_ index: UInt64) -> UInt8 {
    platform.tableByte(ErstLayout.headerBytes + index * ErstLayout.entryBytes)
  }

  /// Entry `index`, or nil when its register cannot be addressed.
  func entry(_ index: UInt64) -> ErstEntry? {
    let at = ErstLayout.headerBytes + index * ErstLayout.entryBytes
    let space = platform.tableByte(at + 4)
    let bitWidth = UInt64(platform.tableByte(at + 5))
    let bitOffset = UInt64(platform.tableByte(at + 6))
    let accessBytes: UInt8
    switch platform.tableByte(at + 7) {
    case 1: accessBytes = 1
    case 2: accessBytes = 2
    case 3: accessBytes = 4
    case 4: accessBytes = 8
    case 0:
      // Access size left undefined: the smallest access that covers the field.
      let bits = bitOffset + bitWidth
      if bits == 0 || bits > 64 { return nil }
      accessBytes = bits <= 8 ? 1 : bits <= 16 ? 2 : bits <= 32 ? 4 : 8
    default: return nil
    }
    guard space <= 1, bitOffset < UInt64(accessBytes) * 8 else { return nil }
    return ErstEntry(
      action: platform.tableByte(at), instruction: platform.tableByte(at + 1),
      preserve: platform.tableByte(at + 2) & 1 != 0, space: space, bitOffset: bitOffset,
      accessBytes: accessBytes, address: field(at + 8, bytes: 8), value: field(at + 16, bytes: 8),
      mask: field(at + 24, bytes: 8))
  }

  func read(_ entry: ErstEntry) -> UInt64? {
    guard
      let raw = platform.readRegister(
        space: entry.space, address: entry.address, bytes: entry.accessBytes)
    else { return nil }
    return (raw >> entry.bitOffset) & entry.mask
  }

  func write(_ entry: ErstEntry, _ value: UInt64) -> Bool {
    var raw = (value & entry.mask) << entry.bitOffset
    if entry.preserve {
      guard
        let old = platform.readRegister(
          space: entry.space, address: entry.address, bytes: entry.accessBytes)
      else { return false }
      raw |= old & ~(entry.mask << entry.bitOffset)
    }
    return platform.writeRegister(
      space: entry.space, address: entry.address, bytes: entry.accessBytes, value: raw)
  }

  /// Stall, counted against the operation's longest wait.
  func stall(_ microseconds: UInt64, _ context: inout ErstContext) -> Bool {
    guard microseconds <= limits.maximumWaitMicroseconds - context.stalled else { return false }
    context.stalled += microseconds
    if microseconds != 0 { platform.stall(microseconds: microseconds) }
    return true
  }

  func move(_ context: ErstContext, offset: UInt64) -> Bool {
    let count = context.var2
    guard count <= limits.moveBytes else { return false }
    let source = context.source &+ offset
    let destination = context.destination &+ offset
    // The two ranges may overlap: copy in the direction that reads a byte
    // before it is overwritten.
    let forward = destination <= source
    var done: UInt64 = 0
    while done < count {
      let index = forward ? done : count - 1 - done
      guard let byte = platform.loadByte(physical: source &+ index),
        platform.storeByte(physical: destination &+ index, byte)
      else { return false }
      done += 1
    }
    return true
  }

  /// Run every instruction of `action`, in table order. The comparison,
  /// stall, add and jump instructions take their operand from the context
  /// value, as Linux's interpreter does (decision OB-048).
  func run(_ action: ErstAction, _ context: inout ErstContext) -> Bool {
    var ip: UInt64 = 0
    var steps: UInt64 = 0
    while ip < entries {
      guard self.action(ip) == action.rawValue else {
        ip += 1
        continue
      }
      steps += 1
      guard steps <= limits.steps, let entry = entry(ip),
        let instruction = ErstInstruction(rawValue: entry.instruction)
      else { return false }
      switch instruction {
      case .readRegister:
        guard let value = read(entry) else { return false }
        context.value = value
      case .readRegisterValue:
        guard let value = read(entry) else { return false }
        context.value = value == entry.value ? 1 : 0
      case .writeRegister:
        guard write(entry, context.value) else { return false }
      case .writeRegisterValue:
        guard write(entry, entry.value) else { return false }
      case .noop: break
      case .loadVar1:
        guard let value = read(entry) else { return false }
        context.var1 = value
      case .loadVar2:
        guard let value = read(entry) else { return false }
        context.var2 = value
      case .storeVar1:
        guard write(entry, context.var1) else { return false }
      case .add: context.var1 &+= context.var2
      case .subtract: context.var1 &-= context.var2
      case .addValue:
        guard let value = read(entry), write(entry, value &+ context.value) else { return false }
      case .subtractValue:
        guard let value = read(entry), write(entry, value &- context.value) else { return false }
      case .stall:
        guard stall(context.value, &context) else { return false }
      case .stallWhileTrue:
        while true {
          guard let value = read(entry) else { return false }
          if value != context.value { break }
          // A zero VAR1 would spin without the bound ever advancing.
          guard stall(max(context.var1, 1), &context) else { return false }
        }
      case .skipNextInstructionIfTrue:
        guard let value = read(entry) else { return false }
        if value == context.value {
          ip += 2
          continue
        }
      case .goto:
        ip = context.value
        continue
      case .setSourceAddressBase:
        guard let value = read(entry) else { return false }
        context.source = value
      case .setDestinationAddressBase:
        guard let value = read(entry) else { return false }
        context.destination = value
      case .moveData:
        guard let offset = read(entry), move(context, offset: offset) else { return false }
      }
      ip += 1
    }
    return true
  }
}

/// The record a panic is stored as: a CPER header, one section descriptor,
/// and the panic record as the section.
public enum PanicErrorRecordLayout {
  public static let headerBytes: UInt64 = 128
  public static let descriptorBytes: UInt64 = 72
  public static let sectionOffset: UInt64 = headerBytes + descriptorBytes
  static let signature: UInt64 = 0x5245_5043  // "CPER"
  static let revision: UInt64 = 0x0100
  static let signatureEnd: UInt64 = 0xffff_ffff
  static let fatal: UInt64 = 1
  static let primarySection: UInt64 = 1
  /// Creator: this kernel. fab54b6f-2a59-4aea-aa32-755c045adb11.
  static let creator: (UInt64, UInt64) = (0x4aea_2a59_fab5_4b6f, 0x11db_5a04_5c75_32aa)
  /// Notification type: a kernel panic. b045fe72-5abe-4128-8972-b9b1016a23b9.
  static let notification: (UInt64, UInt64) = (0x4128_5abe_b045_fe72, 0xb923_6a01_b1b9_7289)
  /// Section type: a Tarwin panic record. afeba1f8-8d65-42bd-8af8-fe1def4eeee6.
  static let section: (UInt64, UInt64) = (0x42bd_8d65_afeb_a1f8, 0xe6ee_4eef_1dfe_f88a)
  /// The one identifier a panic is stored under ("TWPANIC1"): like the
  /// reserved RAM region, the store holds the newest uncollected panic.
  public static let recordIdentifier: UInt64 = 0x3143_494e_4150_5754
}

/// The panic record inside the record now in the error log address range.
public struct FirmwarePanicSection: Sendable {
  public let recordIdentifier: UInt64
  /// Physical address of the section's first byte.
  public let base: UInt64
  public let bytes: UInt64
}

/// The firmware's persistent error store, through its ERST.
public struct ErstStore<Platform: ErstPlatform> {
  let machine: ErstMachine<Platform>
  /// The error log address range: where a record is exchanged.
  public let rangeBase: UInt64
  public let rangeBytes: UInt64
  /// Longest wait for one EXECUTE_OPERATION.
  public let waitMicroseconds: UInt64

  public var platform: Platform { machine.platform }

  /// Nil when there is no usable store: the table is not a well-formed ERST,
  /// it lacks an action a record operation needs, its address range cannot
  /// hold a record header, or the range is the nonvolatile store itself (a
  /// layout the operating system would have to manage; not supported).
  public init?(_ platform: Platform, limits: ErstLimits = ErstLimits()) {
    let length = platform.tableBytes
    guard length >= ErstLayout.headerBytes, length <= UInt64(UInt32.max),
      limits.pollMicroseconds != 0,
      limits.minimumWaitMicroseconds <= limits.maximumWaitMicroseconds
    else { return nil }
    var word: UInt64 = 0
    var sum: UInt8 = 0
    var at: UInt64 = 0
    while at < length {
      let byte = platform.tableByte(at)
      if at < 4 { word |= UInt64(byte) << (at * 8) }
      sum &+= byte
      at += 1
    }
    // "ERST", and bytes that sum to zero.
    guard word == 0x5453_5245, sum == 0 else { return nil }
    let machine = ErstMachine(platform: platform, limits: limits, entries: 0)
    let count = machine.field(ErstLayout.entryCountOffset, bytes: 4)
    guard machine.field(4, bytes: 4) == length,
      machine.field(36, bytes: 4) == ErstLayout.serializationHeaderBytes,
      count != 0, count <= (length - ErstLayout.headerBytes) / ErstLayout.entryBytes
    else { return nil }
    self.machine = ErstMachine(platform: platform, limits: limits, entries: count)

    var present: UInt32 = 0
    at = 0
    while at < count {
      let action = self.machine.action(at)
      if action < 32 { present |= 1 << UInt32(action) }
      at += 1
    }
    func bit(_ action: ErstAction) -> UInt32 { 1 << UInt32(action.rawValue) }
    let needed =
      bit(.beginWrite) | bit(.beginRead) | bit(.beginClear) | bit(.end) | bit(.setRecordOffset)
      | bit(.executeOperation) | bit(.checkBusyStatus) | bit(.getCommandStatus)
      | bit(.getRecordIdentifier) | bit(.setRecordIdentifier) | bit(.getRecordCount)
      | bit(.getErrorLogAddressRange) | bit(.getErrorLogAddressRangeLength)
      | bit(.getErrorLogAddressRangeAttributes)
    guard present & needed == needed else { return nil }

    var context = ErstContext()
    guard self.machine.run(.getErrorLogAddressRange, &context) else { return nil }
    let base = context.value
    guard self.machine.run(.getErrorLogAddressRangeLength, &context) else { return nil }
    let bytes = context.value
    guard self.machine.run(.getErrorLogAddressRangeAttributes, &context),
      context.value & ErstLayout.nonvolatileRange == 0,
      bytes >= PanicErrorRecordLayout.sectionOffset, bytes <= UInt64(UInt32.max),
      base <= UInt64.max - bytes
    else { return nil }
    rangeBase = base
    rangeBytes = bytes
    var wait = limits.minimumWaitMicroseconds
    if present & bit(.getExecuteOperationTimings) != 0 {
      context.value = 0
      guard self.machine.run(.getExecuteOperationTimings, &context) else { return nil }
      // Bits 63:32 are the longest time the firmware expects to take. ACPI
      // gives the unit as microseconds and Linux reads milliseconds; the
      // longer reading only matters when the firmware is late (OB-048).
      let (reported, overflow) = (context.value >> 32).multipliedReportingOverflow(by: 1_000)
      wait = overflow ? limits.maximumWaitMicroseconds : max(wait, reported)
    }
    waitMicroseconds = min(wait, limits.maximumWaitMicroseconds)
  }

  /// Run one record operation: BEGIN, its parameters, EXECUTE_OPERATION, the
  /// bounded busy wait, the command status, and END whatever happened.
  func operate(_ begin: ErstAction, offset: Bool, identifier: UInt64?) -> ErstResult {
    var context = ErstContext()
    guard machine.run(begin, &context) else { return .instructionFault }
    let result = parameters(&context, offset: offset, identifier: identifier)
    guard machine.run(.end, &context) else { return result == .done ? .instructionFault : result }
    return result
  }

  private func parameters(
    _ context: inout ErstContext, offset: Bool, identifier: UInt64?
  ) -> ErstResult {
    if offset {
      context.value = 0
      guard machine.run(.setRecordOffset, &context) else { return .instructionFault }
    }
    if let identifier {
      context.value = identifier
      guard machine.run(.setRecordIdentifier, &context) else { return .instructionFault }
    }
    guard machine.run(.executeOperation, &context) else { return .instructionFault }
    var waited: UInt64 = 0
    while true {
      guard machine.run(.checkBusyStatus, &context) else { return .instructionFault }
      if context.value == 0 { break }
      guard waited < waitMicroseconds else { return .timedOut }
      platform.stall(microseconds: machine.limits.pollMicroseconds)
      waited += machine.limits.pollMicroseconds
    }
    guard machine.run(.getCommandStatus, &context) else { return .instructionFault }
    switch context.value {
    case 0: return .done
    case 1: return .notEnoughSpace
    case 2: return .hardwareNotAvailable
    case 4: return .recordStoreEmpty
    case 5: return .recordNotFound
    default: return .failed
    }
  }

  private func store(_ at: UInt64, _ value: UInt64, bytes: UInt64) -> Bool {
    var index: UInt64 = 0
    while index < bytes {
      guard
        platform.storeByte(
          physical: rangeBase + at + index, UInt8(truncatingIfNeeded: value >> (index * 8)))
      else { return false }
      index += 1
    }
    return true
  }

  private func load(_ at: UInt64, bytes: UInt64) -> UInt64? {
    var value: UInt64 = 0
    var index: UInt64 = 0
    while index < bytes {
      guard let byte = platform.loadByte(physical: rangeBase + at + index) else { return nil }
      value |= UInt64(byte) << (index * 8)
      index += 1
    }
    return value
  }

  static func usable(_ identifier: UInt64) -> Bool {
    identifier != ErstLayout.firstRecord && identifier != ErstLayout.noRecord
  }

  /// Store a committed panic record of `length` bytes under `identifier`,
  /// replacing a record the store already holds under it.
  public func writePanic(
    identifier: UInt64, length: UInt64, byte: (UInt64) -> UInt8
  ) -> ErstResult {
    guard Self.usable(identifier) else { return .invalidIdentifier }
    let layout = PanicErrorRecordLayout.self
    guard length != 0, length <= rangeBytes - layout.sectionOffset else { return .tooLarge }
    let total = layout.sectionOffset + length
    var at: UInt64 = 0
    while at < layout.sectionOffset {
      guard store(at, 0, bytes: 1) else { return .instructionFault }
      at += 1
    }
    guard store(0, layout.signature, bytes: 4), store(4, layout.revision, bytes: 2),
      store(6, layout.signatureEnd, bytes: 4), store(10, 1, bytes: 2),
      store(12, layout.fatal, bytes: 4), store(20, total, bytes: 4),
      store(64, layout.creator.0, bytes: 8), store(72, layout.creator.1, bytes: 8),
      store(80, layout.notification.0, bytes: 8), store(88, layout.notification.1, bytes: 8),
      store(96, identifier, bytes: 8)
    else { return .instructionFault }
    let descriptor = layout.headerBytes
    guard store(descriptor, layout.sectionOffset, bytes: 4),
      store(descriptor + 4, length, bytes: 4), store(descriptor + 8, layout.revision, bytes: 2),
      store(descriptor + 12, layout.primarySection, bytes: 4),
      store(descriptor + 16, layout.section.0, bytes: 8),
      store(descriptor + 24, layout.section.1, bytes: 8),
      store(descriptor + 48, layout.fatal, bytes: 4)
    else { return .instructionFault }
    at = 0
    while at < length {
      guard platform.storeByte(physical: rangeBase + layout.sectionOffset + at, byte(at)) else {
        return .instructionFault
      }
      at += 1
    }
    return operate(.beginWrite, offset: true, identifier: nil)
  }

  /// The `mirrorCommitted` step of `capturePanic`: store the committed record
  /// of `length` bytes that `byte` reads from the reserved RAM region.
  public func mirrorPanic(length: UInt64, byte: (UInt64) -> UInt8) -> Bool {
    writePanic(
      identifier: PanicErrorRecordLayout.recordIdentifier, length: length, byte: byte) == .done
  }

  /// Ask the firmware to put record `identifier` in the address range.
  public func read(identifier: UInt64) -> ErstResult {
    guard Self.usable(identifier) else { return .invalidIdentifier }
    return operate(.beginRead, offset: true, identifier: identifier)
  }

  /// Remove record `identifier` from the store.
  public func clear(identifier: UInt64) -> ErstResult {
    guard Self.usable(identifier) else { return .invalidIdentifier }
    return operate(.beginClear, offset: false, identifier: identifier)
  }

  /// The identifier of a record the store holds, which the firmware advances
  /// as records are read; nil when it holds none or cannot say.
  public func nextRecordIdentifier() -> UInt64? {
    var context = ErstContext()
    guard machine.run(.getRecordIdentifier, &context), Self.usable(context.value) else {
      return nil
    }
    return context.value
  }

  public func recordCount() -> UInt64? {
    var context = ErstContext()
    return machine.run(.getRecordCount, &context) ? context.value : nil
  }

  /// Whether the record in the address range was written by this kernel.
  public func holdsOwnRecord() -> Bool {
    let layout = PanicErrorRecordLayout.self
    return load(0, bytes: 4) == layout.signature && load(6, bytes: 4) == layout.signatureEnd
      && load(64, bytes: 8) == layout.creator.0 && load(72, bytes: 8) == layout.creator.1
  }

  /// The panic record section of the record in the address range; nil when
  /// the record is not one `writePanic` wrote or its lengths do not agree.
  public func panicSection() -> FirmwarePanicSection? {
    let layout = PanicErrorRecordLayout.self
    guard holdsOwnRecord(), load(10, bytes: 2) == 1,
      let total = load(20, bytes: 4), total > layout.sectionOffset, total <= rangeBytes,
      let identifier = load(96, bytes: 8),
      load(layout.headerBytes, bytes: 4) == layout.sectionOffset,
      load(layout.headerBytes + 4, bytes: 4) == total - layout.sectionOffset,
      load(layout.headerBytes + 16, bytes: 8) == layout.section.0,
      load(layout.headerBytes + 24, bytes: 8) == layout.section.1
    else { return nil }
    return FirmwarePanicSection(
      recordIdentifier: identifier, base: rangeBase + layout.sectionOffset,
      bytes: total - layout.sectionOffset)
  }

  /// Byte `offset` of a section `panicSection` returned; zero outside it or
  /// when the platform cannot read it, which a panic record's checksum rejects.
  public func byte(_ section: FirmwarePanicSection, _ offset: UInt64) -> UInt8 {
    guard offset < section.bytes else { return 0 }
    return platform.loadByte(physical: section.base + offset) ?? 0
  }
}

/// §28.4 rule 2 at the next boot: hand the panic record the firmware store
/// holds to the logger's archive, then remove it from the store. Records of
/// other creators are left where they are. A record of this kernel that is
/// not a valid panic record is removed, since nothing else ever would. At
/// most `limit` records are examined. True when a record was archived.
///
/// The archive key must be idempotent: the same panic may also be collected
/// from the reserved RAM region, and a reset may fall between archiving and
/// clearing.
public func collectFirmwarePanic<Platform: ErstPlatform>(
  _ store: ErstStore<Platform>, limit: UInt64 = 64,
  beginArchive: (UInt64) -> Bool,
  archiveByte: (UInt64, UInt8) -> Bool,
  finishArchive: () -> Bool
) -> Bool {
  guard let count = store.recordCount() else { return false }
  var examined: UInt64 = 0
  while examined < min(count, limit) {
    examined += 1
    guard let identifier = store.nextRecordIdentifier() else { return false }
    guard store.read(identifier: identifier) == .done, store.holdsOwnRecord() else { continue }
    guard let section = store.panicSection(), section.recordIdentifier == identifier,
      panicSize(section.bytes, { store.byte(section, $0) }) == section.bytes
    else {
      _ = store.clear(identifier: identifier)
      continue
    }
    if !beginArchive(section.bytes) { return false }
    var index: UInt64 = 0
    while index < section.bytes {
      if !archiveByte(index, store.byte(section, index)) { return false }
      index += 1
    }
    if !finishArchive() { return false }
    return store.clear(identifier: identifier) == .done
  }
  return false
}
