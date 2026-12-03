import KCore

/// What a platform's firmware error store is like (section 28.4 rule 2: a
/// panic record also goes "to the firmware's persistent error store where
/// one exists").
public struct HostedErrorStoreConfiguration: Sendable {
  /// The error log address range: the memory a record is exchanged
  /// through, and so the largest record.
  public var rangeBytes: Int
  /// Bytes of records the non-volatile store holds.
  public var capacityBytes: Int
  /// How long the firmware takes over one operation.
  public var operationMicroseconds: UInt32
  /// The longest it says an operation may take; nil for firmware that
  /// publishes no timings.
  public var advertisedMaximumMicroseconds: UInt32?
  /// Which record GET_RECORD_IDENTIFIER names next: false for firmware that
  /// moves on once a record has been read, true for firmware that moves on
  /// each time it is asked. Both are in the field.
  public var advancesOnQuery: Bool

  public init(
    rangeBytes: Int = 64 * 1024, capacityBytes: Int = 1024 * 1024,
    operationMicroseconds: UInt32 = 200, advertisedMaximumMicroseconds: UInt32? = 50_000,
    advancesOnQuery: Bool = false
  ) {
    self.rangeBytes = rangeBytes
    self.capacityBytes = capacityBytes
    self.operationMicroseconds = operationMicroseconds
    self.advertisedMaximumMicroseconds = advertisedMaximumMicroseconds
    self.advancesOnQuery = advancesOnQuery
  }
}

/// The firmware's persistent error store (ACPI 6.5 section 18.5), as
/// hardware gives it to a kernel: a published Error Record Serialization
/// Table, the registers its instructions name, and the error log address
/// range. It belongs to a `HostedResetDomain`: what it holds outlives warm
/// and cold resets and every machine on the domain.
///
/// The kernel's side is the table (`table`), the registers (the store is a
/// `HostedDeviceRegisters` device of `registerBytes`, at physical address
/// `registerBase`) and the address range (`errorLogRange`, at physical
/// address `rangeBase`); `HostedErrorStoreAccess` puts the three together
/// for one machine. An operation takes the firmware time, counted on the
/// machine's counter: the store is busy until it is over, ignores what it
/// is asked meanwhile, and a write the machine resets under is lost whole.
/// Everything else here is the test's side: what the store holds and what
/// is wrong with it.
public final class HostedFirmwareErrorStore: HostedDeviceRegisters, @unchecked Sendable {
  /// The register block: the action register (4 bytes at 0), the value
  /// register (8 bytes at 8) and the status register (4 bytes at 16: bit 0
  /// busy, bits 8 to 15 the command status).
  public static var registerBytes: UInt64 { 24 }
  /// Where the table says the registers and the address range are.
  public static var registerBase: UInt64 { 0xFED9_0000 }
  public static var rangeBase: UInt64 { 0xFEA0_0000 }
  /// The smallest record: a common platform error record's header.
  public static var recordHeaderBytes: Int { 128 }
  public static var maximumRangeBytes: Int { 16 * 1024 * 1024 }
  public static var maximumCapacityBytes: Int { 256 * 1024 * 1024 }
  static let executeKey: UInt64 = 0x9C
  static let ticksPerMicrosecond: UInt64 = 1_000

  private enum Operation { case none, write, read, clear, dummyWrite }
  private enum Status {
    static let success: UInt64 = 0
    static let notEnoughSpace: UInt64 = 1
    static let hardwareNotAvailable: UInt64 = 2
    static let failed: UInt64 = 3
    static let recordStoreEmpty: UInt64 = 4
    static let recordNotFound: UInt64 = 5
  }
  private struct Pending {
    var operation: Operation
    var offset: UInt64
    var identifier: UInt64
    /// A write's record, taken from the range when the operation began.
    var record: [UInt8]?
    /// The status a refused operation ends with.
    var refusal: UInt64?
    var until: UInt64
  }
  private struct Slot {
    var identifier: UInt64
    var bytes: [UInt8]
    var previous: Int
    var next: Int
  }

  public let configuration: HostedErrorStoreConfiguration
  /// The Error Record Serialization Table as firmware published it.
  public let table: [UInt8]
  private let range: UnsafeMutableRawBufferPointer
  private let lock = HostMonitor()
  private var clock: HostedCounterState?

  // The registers and the operation in progress: lost at a reset.
  private var value: UInt64 = 0
  private var status: UInt64 = 0
  private var operation = Operation.none
  private var offset: UInt64 = 0
  private var identifier: UInt64 = 0
  private var pending: Pending?
  private var cursor = -1

  // The non-volatile store: records in the order they were first written.
  private var slots: [Slot?] = []
  private var free: [Int] = []
  private var index: [UInt64: Int] = [:]
  private var head = -1
  private var tail = -1
  private var used = 0

  private var available = true
  private var hung = false
  private var operationTicks: UInt64
  private var executed: UInt64 = 0
  private var ignored: UInt64 = 0
  private var interrupted: UInt64 = 0

  init?(_ configuration: HostedErrorStoreConfiguration) {
    guard configuration.rangeBytes >= Self.recordHeaderBytes,
      configuration.rangeBytes <= Self.maximumRangeBytes,
      configuration.capacityBytes >= 0, configuration.capacityBytes <= Self.maximumCapacityBytes
    else { return nil }
    self.configuration = configuration
    range = .allocate(byteCount: configuration.rangeBytes, alignment: 16)
    range.initializeMemory(as: UInt8.self, repeating: 0)
    operationTicks = UInt64(configuration.operationMicroseconds) * Self.ticksPerMicrosecond
    table = Self.makeTable(timings: configuration.advertisedMaximumMicroseconds != nil)
  }

  deinit { range.deallocate() }

  /// The error log address range. It is plain memory, as on hardware: the
  /// kernel fills it before a write and reads it after a read, and the
  /// firmware touches it only while it carries an operation out.
  public var errorLogRange: UnsafeMutableRawBufferPointer { range }

  // MARK: The published table

  private static func makeTable(timings: Bool) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 48)
    func put(_ at: Int, _ value: UInt64, _ count: Int) {
      for byte in 0..<count { bytes[at + byte] = UInt8(truncatingIfNeeded: value >> UInt64(8 * byte)) }
    }
    var entries: UInt64 = 0
    /// One serialization instruction on a field of a register.
    func entry(
      _ action: UInt8, _ instruction: UInt8, register: UInt64, bits: UInt8, shift: UInt8 = 0,
      value: UInt64 = 0
    ) {
      let base = bytes.count
      bytes += [UInt8](repeating: 0, count: 32)
      bytes[base] = action
      bytes[base + 1] = instruction
      // The register as a generic address: system memory, the field's width
      // and place, and the access that reaches it.
      bytes[base + 5] = bits
      bytes[base + 6] = shift
      bytes[base + 7] = register == 8 ? 4 : 3
      put(base + 8, registerBase + register, 8)
      put(base + 16, value, 8)
      put(base + 24, bits == 64 ? .max : (1 << UInt64(bits)) - 1, 8)
      entries += 1
    }
    let read: UInt8 = 0, readValue: UInt8 = 1, write: UInt8 = 2, writeValue: UInt8 = 3
    func act(_ action: UInt8) { entry(action, writeValue, register: 0, bits: 32, value: UInt64(action)) }
    // Begin write, read, clear; end; begin dummy write.
    for action: UInt8 in [0x0, 0x1, 0x2, 0x3, 0xB] { act(action) }
    // A parameter: the value, then the action that takes it.
    for action: UInt8 in [0x4, 0x9] {
      entry(action, write, register: 8, bits: 64)
      act(action)
    }
    entry(0x5, writeValue, register: 8, bits: 64, value: executeKey)
    act(0x5)
    // Busy and the command status are fields of the status register.
    entry(0x6, readValue, register: 16, bits: 1, value: 1)
    entry(0x7, read, register: 16, bits: 8, shift: 8)
    // A query: the action, then its answer.
    for action: UInt8 in [0x8, 0xA, 0xD, 0xE, 0xF] + (timings ? [0x10] : []) {
      act(action)
      entry(action, read, register: 8, bits: 64)
    }
    bytes.replaceSubrange(0..<4, with: Array("ERST".utf8))
    put(4, UInt64(bytes.count), 4)
    bytes[8] = 1
    bytes.replaceSubrange(10..<16, with: Array("TARWIN".utf8))
    bytes.replaceSubrange(16..<24, with: Array("HOSTED  ".utf8))
    put(36, 12, 4)
    put(44, entries, 4)
    bytes[9] = 0 &- bytes.reduce(0, &+)
    return bytes
  }

  // MARK: The firmware

  /// The counter of the machine the store last ran under.
  private func now() -> UInt64 { clock?.now() ?? 0 }

  /// Finishes the operation in progress once its time is over.
  private func settle(at counter: UInt64) {
    guard let operation = pending, counter >= operation.until else { return }
    pending = nil
    status = complete(operation)
  }

  private func word(_ at: Int, _ count: Int) -> UInt64 {
    var value: UInt64 = 0
    for byte in 0..<count {
      value |= UInt64(range.load(fromByteOffset: at + byte, as: UInt8.self)) << UInt64(8 * byte)
    }
    return value
  }

  /// The record in the range at `offset`, when it is one: a common platform
  /// error record whose length lies inside the range, under an identifier a
  /// record can have.
  private func recordInRange(at offset: UInt64) -> [UInt8]? {
    guard offset <= UInt64(range.count - Self.recordHeaderBytes) else { return nil }
    let start = Int(offset)
    guard word(start, 4) == 0x5245_5043 else { return nil }
    let length = word(start + 20, 4)
    let identifier = word(start + 96, 8)
    guard length >= UInt64(Self.recordHeaderBytes), length <= UInt64(range.count - start),
      identifier != 0, identifier != .max
    else { return nil }
    return Array(UnsafeRawBufferPointer(rebasing: range[start..<start + Int(length)]))
  }

  private static func identifier(of record: [UInt8]) -> UInt64 {
    (0..<8).reduce(0) { $0 | UInt64(record[96 + $1]) << UInt64(8 * $1) }
  }

  /// EXECUTE_OPERATION: the firmware takes the operation, and the record of
  /// a write, and is busy with it.
  private func begin(at counter: UInt64) {
    executed &+= 1
    var taken = Pending(
      operation: operation, offset: offset, identifier: identifier, record: nil, refusal: nil,
      until: hung ? .max : counter &+ operationTicks)
    if taken.until < counter { taken.until = .max }
    switch operation {
    case .none: taken.refusal = Status.failed
    case .write, .dummyWrite:
      if let record = recordInRange(at: offset) {
        taken.record = record
      } else {
        taken.refusal = Status.failed
      }
    case .read, .clear: break
    }
    if !available { taken.refusal = Status.hardwareNotAvailable }
    pending = taken
    settle(at: counter)
  }

  private func successor(of slot: Int) -> Int {
    guard let next = slots[slot]?.next else { return -1 }
    return next >= 0 ? next : head
  }

  /// Carries a finished operation out; the command status it ends with.
  private func complete(_ operation: Pending) -> UInt64 {
    if let refusal = operation.refusal { return refusal }
    switch operation.operation {
    case .none: return Status.failed
    case .dummyWrite: return Status.success
    case .write:
      guard let record = operation.record else { return Status.failed }
      let identifier = Self.identifier(of: record)
      if let slot = index[identifier] {
        let old = slots[slot]?.bytes.count ?? 0
        guard used - old + record.count <= configuration.capacityBytes else {
          return Status.notEnoughSpace
        }
        used += record.count - old
        slots[slot]?.bytes = record
        return Status.success
      }
      guard used + record.count <= configuration.capacityBytes else { return Status.notEnoughSpace }
      let slot: Int
      if let reused = free.popLast() {
        slot = reused
      } else {
        slot = slots.count
        slots.append(nil)
      }
      slots[slot] = Slot(identifier: identifier, bytes: record, previous: tail, next: -1)
      if tail >= 0 { slots[tail]?.next = slot } else { head = slot }
      tail = slot
      index[identifier] = slot
      used += record.count
      return Status.success
    case .read:
      guard head >= 0 else { return Status.recordStoreEmpty }
      let slot: Int
      if operation.identifier == 0 {
        slot = cursor >= 0 ? cursor : head
      } else if let found = index[operation.identifier] {
        slot = found
      } else {
        return Status.recordNotFound
      }
      guard let record = slots[slot]?.bytes, operation.offset <= UInt64(range.count),
        record.count <= range.count - Int(operation.offset)
      else { return Status.failed }
      record.withUnsafeBytes {
        UnsafeMutableRawBufferPointer(rebasing: range[Int(operation.offset)...])
          .copyMemory(from: $0)
      }
      if !configuration.advancesOnQuery { cursor = successor(of: slot) }
      return Status.success
    case .clear:
      guard head >= 0 else { return Status.recordStoreEmpty }
      guard let slot = index[operation.identifier], let record = slots[slot] else {
        return Status.recordNotFound
      }
      if cursor == slot { cursor = record.next }
      if record.previous >= 0 { slots[record.previous]?.next = record.next } else { head = record.next }
      if record.next >= 0 { slots[record.next]?.previous = record.previous } else { tail = record.previous }
      slots[slot] = nil
      free.append(slot)
      index[record.identifier] = nil
      used -= record.bytes.count
      return Status.success
    }
  }

  private func act(_ action: UInt64, at counter: UInt64) {
    switch action {
    case 0x0: operation = .write
    case 0x1: operation = .read
    case 0x2: operation = .clear
    case 0x3: operation = .none
    case 0xB: operation = .dummyWrite
    case 0x4: offset = value
    case 0x9: identifier = value
    case 0x5: if value == Self.executeKey { begin(at: counter) }
    case 0x8:
      if head < 0 {
        value = .max
      } else {
        if cursor < 0 { cursor = head }
        value = slots[cursor]?.identifier ?? .max
        if configuration.advancesOnQuery { cursor = successor(of: cursor) }
      }
    case 0xA: value = UInt64(index.count)
    case 0xD: value = Self.rangeBase
    case 0xE: value = UInt64(range.count)
    case 0xF: value = 0
    case 0x10:
      guard let maximum = configuration.advertisedMaximumMicroseconds else { break }
      value = UInt64(maximum) << 32 | UInt64(configuration.operationMicroseconds)
    default: break
    }
  }

  // MARK: The registers

  public func load(offset: UInt64, width: Int) -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    settle(at: now())
    switch (offset, width) {
    case (8, 8): return value
    case (16, 4): return (pending == nil ? 0 : 1) | status << 8
    default: return 0
    }
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    let counter = now()
    settle(at: counter)
    guard pending == nil else {
      // Busy firmware takes nothing: the register write is lost.
      ignored &+= 1
      return
    }
    switch (offset, width) {
    case (0, 4): act(value, at: counter)
    case (8, 8): self.value = value
    default: break
    }
  }

  // MARK: The platform

  /// A machine booted on the domain: its counter is the store's time.
  func attach(clock: HostedCounterState) {
    lock.lock()
    self.clock = clock
    lock.unlock()
  }

  /// The machine reset with its counter at `counter`. An operation that
  /// had its time is in the store; one that had not is lost. The registers
  /// start over, and a cold reset loses the address range's contents.
  func platformReset(at counter: UInt64, cold: Bool) {
    lock.lock()
    settle(at: counter)
    if pending != nil {
      pending = nil
      interrupted &+= 1
    }
    value = 0
    status = 0
    operation = .none
    offset = 0
    identifier = 0
    cursor = -1
    if cold { range.initializeMemory(as: UInt8.self, repeating: 0) }
    lock.unlock()
  }

  // MARK: The test's side

  private func settled<R>(_ body: () -> R) -> R {
    lock.lock()
    defer { lock.unlock() }
    settle(at: now())
    return body()
  }

  /// How many records the store holds.
  public var recordCount: Int { settled { index.count } }
  /// Bytes of records it holds.
  public var storedBytes: Int { settled { used } }
  /// The record stored under `identifier`.
  public func record(identifier: UInt64) -> [UInt8]? {
    settled { index[identifier].flatMap { slots[$0]?.bytes } }
  }
  /// True while the firmware is carrying an operation out.
  public var isBusy: Bool { settled { pending != nil } }
  /// Operations the kernel asked the firmware to execute.
  public var executedOperationCount: UInt64 { settled { executed } }
  /// Register writes that arrived while the firmware was busy and were
  /// lost: a kernel that did not wait for the operation it started.
  public var ignoredWriteCount: UInt64 { settled { ignored } }
  /// Operations a reset cut short before the firmware had finished them.
  public var interruptedOperationCount: UInt64 { settled { interrupted } }

  /// Puts a record in the store as an earlier boot, or another operating
  /// system, left it. False when it is not a record the firmware would
  /// have taken or the store has no room for it.
  @discardableResult
  public func deposit(_ record: [UInt8]) -> Bool {
    guard record.count >= Self.recordHeaderBytes, Array(record[0..<4]) == Array("CPER".utf8) else {
      return false
    }
    let length = (0..<4).reduce(0) { $0 | Int(record[20 + $1]) << (8 * $1) }
    let identifier = Self.identifier(of: record)
    guard length == record.count, identifier != 0, identifier != .max else { return false }
    return settled {
      complete(
        Pending(
          operation: .write, offset: 0, identifier: 0, record: record, refusal: nil, until: 0))
        == Status.success
    }
  }

  /// Whether the store's hardware answers. While it does not, every
  /// operation ends with "hardware not available".
  public func setAvailable(_ available: Bool) { settled { self.available = available } }

  /// Firmware that never finishes: an operation begun while hung stays
  /// busy until a reset.
  public func setHung(_ hung: Bool) { settled { self.hung = hung } }

  /// How long the firmware really takes over an operation from now on,
  /// whatever it advertises.
  public func setOperationTime(microseconds: UInt64) {
    settled {
      let (ticks, overflow) = microseconds.multipliedReportingOverflow(by: Self.ticksPerMicrosecond)
      operationTicks = overflow ? .max : ticks
    }
  }
}

extension HostedResetDomain {
  /// Gives the platform a firmware error store. Nil when it already has
  /// one or the configuration is not one a store can have. A platform
  /// never given one has none, and publishes no table.
  public func installErrorStore(
    _ configuration: HostedErrorStoreConfiguration = HostedErrorStoreConfiguration()
  ) -> HostedFirmwareErrorStore? {
    withState { domain in
      guard domain.errorStoreSlot == nil, let store = HostedFirmwareErrorStore(configuration) else {
        return nil
      }
      if let clock = domain.machineClock { store.attach(clock: clock) }
      domain.errorStoreSlot = store
      return store
    }
  }

  /// The platform's firmware error store, when it has one.
  public var errorStore: HostedFirmwareErrorStore? { withState { $0.errorStoreSlot } }
}

/// The firmware error store as one machine's kernel reaches it, in the
/// member shapes of tarwin-trace's `ErstPlatform`: the table, the registers
/// its instructions name (through a device mapping, like any device), the
/// address range as physical memory, and a calibrated delay.
public struct HostedErrorStoreAccess: Sendable {
  public let machine: HostedMachine
  public let store: HostedFirmwareErrorStore
  private let mapping: HostedDeviceMapping
  private let table: [UInt8]

  /// Nil when the platform has no store or the machine has no room for
  /// the mapping.
  public init?(machine: HostedMachine) {
    guard let store = machine.resetDomain.errorStore,
      let mapping = machine.mapDeviceMemory(store, byteCount: HostedFirmwareErrorStore.registerBytes)
    else { return nil }
    self.machine = machine
    self.store = store
    self.mapping = mapping
    table = store.table
  }

  /// Ends the mapping; every register access fails afterwards.
  @discardableResult
  public func unmap() -> Bool { machine.unmapDeviceMemory(mapping) }

  public var tableBytes: UInt64 { UInt64(table.count) }
  public func tableByte(_ offset: UInt64) -> UInt8 { offset < UInt64(table.count) ? table[Int(offset)] : 0 }

  private func registerAddress(space: UInt8, address: UInt64, bytes: UInt8) -> UInt64? {
    let base = HostedFirmwareErrorStore.registerBase
    // There is no port I/O on the hosted machine.
    guard space == 0, address >= base, address - base < HostedFirmwareErrorStore.registerBytes
    else { return nil }
    return mapping.base + (address - base)
  }

  public func readRegister(space: UInt8, address: UInt64, bytes: UInt8) -> UInt64? {
    guard let virtual = registerAddress(space: space, address: address, bytes: bytes) else { return nil }
    return machine.mmioLoad(virtual, width: Int(bytes))
  }

  public func writeRegister(space: UInt8, address: UInt64, bytes: UInt8, value: UInt64) -> Bool {
    guard let virtual = registerAddress(space: space, address: address, bytes: bytes) else { return false }
    return machine.mmioStore(value, to: virtual, width: Int(bytes))
  }

  private func rangeOffset(_ physical: UInt64) -> Int? {
    let base = HostedFirmwareErrorStore.rangeBase
    guard physical >= base, physical - base < UInt64(store.errorLogRange.count) else { return nil }
    return Int(physical - base)
  }

  public func loadByte(physical: UInt64) -> UInt8? {
    rangeOffset(physical).map { store.errorLogRange.load(fromByteOffset: $0, as: UInt8.self) }
  }

  public func storeByte(physical: UInt64, _ value: UInt8) -> Bool {
    guard let offset = rangeOffset(physical) else { return false }
    store.errorLogRange.storeBytes(of: value, toByteOffset: offset, as: UInt8.self)
    return true
  }

  /// The calibrated delay: the counter is this much further on when it
  /// returns. A manual counter is moved; the host's is waited for.
  public func stall(microseconds: UInt64) {
    let (ticks, overflow) = microseconds.multipliedReportingOverflow(
      by: machine.counterFrequency / 1_000_000)
    let start = machine.counter()
    let (end, wrapped) = start.addingReportingOverflow(overflow ? .max : ticks)
    if machine.advanceCounter(by: (wrapped ? .max : end) - start) { return }
    while machine.counter() < (wrapped ? .max : end) { hostedSpinPause() }
  }
}
