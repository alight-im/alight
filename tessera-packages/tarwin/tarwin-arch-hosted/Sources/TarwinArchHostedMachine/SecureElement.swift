import KCore

/// What a platform's secure element is like (section 5.2: "a SoC secure
/// element implementing DICE, with monotonic counters and sealed storage").
public struct HostedSecureElementConfiguration: Sendable {
  /// The unique device secret the part was made with; nil for one drawn
  /// from the host's entropy, as a part's is drawn at manufacture.
  public var uniqueDeviceSecret: [UInt8]?
  /// The measurement of the first mutable code the boot ROM runs.
  public var firmwareMeasurement: [UInt8]
  /// How many monotonic counters and sealed slots it has, and the most a
  /// slot holds.
  public var counterCount: Int
  public var slotCount: Int
  public var slotBytes: Int
  /// The mailbox's message buffer.
  public var bufferBytes: Int
  /// How long a command takes, and one that writes non-volatile state.
  public var operationMicroseconds: UInt32
  public var writeMicroseconds: UInt32

  public init(
    uniqueDeviceSecret: [UInt8]? = nil, firmwareMeasurement: [UInt8] = [],
    counterCount: Int = 8, slotCount: Int = 8, slotBytes: Int = 256, bufferBytes: Int = 1024,
    operationMicroseconds: UInt32 = 50, writeMicroseconds: UInt32 = 2_000
  ) {
    self.uniqueDeviceSecret = uniqueDeviceSecret
    self.firmwareMeasurement = firmwareMeasurement
    self.counterCount = counterCount
    self.slotCount = slotCount
    self.slotBytes = slotBytes
    self.bufferBytes = bufferBytes
    self.operationMicroseconds = operationMicroseconds
    self.writeMicroseconds = writeMicroseconds
  }
}

/// A command the secure element runs. A message is the command as a
/// little-endian word followed by its operands; the answer is a
/// `HostedSecureElementStatus` word followed by what the command returns.
public enum HostedSecureElementCommand: UInt32, Sendable {
  /// Returns five words: the interface version, the counters, the slots,
  /// the bytes a slot holds and the bytes of the message buffer.
  case describe = 1
  /// Operand: 1 to `maximumDerivationBytes` bytes. The compound device
  /// identifier becomes the code of the operand under the identifier it
  /// was, and the operand joins the measurement chain.
  case derive
  /// No derivation until the next reset.
  case lockDerivation
  /// Returns the measurement chain (32 bytes), the derivations since
  /// reset and whether derivation is locked (a word each).
  case readState
  /// Operand: a 32-byte nonce. Returns the chain, the derivation count and
  /// a code over the nonce and both under a key of the compound identifier.
  case attest
  /// Operand: a label of up to `maximumLabelBytes` bytes. Returns 32
  /// bytes that depend on the label and on everything measured so far.
  case deriveKey
  /// Operand: a counter's index. Returns its value, two words, low first.
  case readCounter
  /// Operands: an index and a value (two words). Raises the counter to
  /// the value; a lower value is refused. Returns the counter.
  case advanceCounter
  /// Operand: an index. Adds one. Returns the counter.
  case incrementCounter
  /// Operands: a slot, a policy count of one or two, that many 32-byte
  /// measurement chains, a byte count and the bytes. The slot must be
  /// empty.
  case seal
  /// Operand: a slot. Returns its bytes when the measurement chain is one
  /// of the slot's and the slot is not locked.
  case unseal
  /// Operand: a slot. It cannot be unsealed until the next reset.
  case lockSlot
  /// Operand: a slot. Empties it, whatever it was sealed to.
  case erase
  /// Operand: a byte count. Returns that many bytes of the part's
  /// entropy source.
  case random
}

public enum HostedSecureElementStatus: UInt32, Equatable, Sendable {
  case done = 0
  case unknownCommand
  /// The message is not the command's operands and nothing else.
  case malformed
  /// No such counter or slot.
  case outOfRange
  /// Derivation or the slot is locked until the next reset.
  case locked
  /// The counter is already past the value asked for.
  case wouldDecrease
  /// The counter cannot count further.
  case exhausted
  /// The measurement chain is not one the slot was sealed to.
  case policyMismatch
  case empty
  case occupied
  /// More bytes than a slot or the buffer holds.
  case tooLarge
  /// The non-volatile store could not be written; nothing changed.
  case storageFailure
  /// The entropy source did not answer.
  case noEntropy
}

/// A SoC secure element implementing DICE behind a mailbox (sections 4.2,
/// 5.2, 6.4 and 6.5), the root of trust of a platform with no TPM. It
/// belongs to a `HostedResetDomain`: a warm or cold reset starts its
/// compound device identifier over from the unique device secret and the
/// firmware's measurement and ends its locks; a soft reboot does neither;
/// its counters and sealed slots outlive every machine on the domain.
///
/// The kernel's side is the mailbox, a `HostedDeviceRegisters` device of
/// `registerBytes`, mapped like any other (`HostedSecureElementMailbox`):
/// a message buffer, its length, a control and a status register. A
/// command takes the part's time on the machine's counter; it is busy
/// until then, takes no register write meanwhile and changes nothing
/// before it is done, so a command the machine resets under never
/// happened. The secrets never leave the part: the mailbox carries
/// measurements in, and codes, derived keys and unsealed bytes out.
///
/// Everything else here is the test's side: the manufacturer, who knows
/// the device secret and so can check an attestation, and what is wrong
/// with the part.
public final class HostedSecureElement: HostedDeviceRegisters, @unchecked Sendable {
  /// The registers, four bytes each: `identity` reads `identityValue`;
  /// `status` reads `busy`, `ready` and `refused`; `control` takes
  /// `submit` and `acknowledge`; `length` is the bytes of the message.
  /// The buffer starts at `bufferOffset` and is reached at any width.
  public static var identityRegister: UInt64 { 0x00 }
  public static var statusRegister: UInt64 { 0x04 }
  public static var controlRegister: UInt64 { 0x08 }
  public static var lengthRegister: UInt64 { 0x0C }
  public static var bufferOffset: UInt64 { 0x100 }
  public static var identityValue: UInt32 { 0x4543_4944 }
  public static var interfaceVersion: UInt32 { 1 }
  /// Status: a command is running; an answer waits in the buffer; the
  /// last submission was not taken because its length is not a message's.
  public static var busy: UInt32 { 1 }
  public static var ready: UInt32 { 2 }
  public static var refused: UInt32 { 4 }
  /// Control: run the message in the buffer; the answer has been read
  /// (the buffer is cleared).
  public static var submit: UInt32 { 1 }
  public static var acknowledge: UInt32 { 2 }

  public static var maximumDerivationBytes: Int { 128 }
  public static var maximumLabelBytes: Int { 64 }
  public static var digestBytes: Int { 32 }
  public static var maximumCounters: Int { 4096 }
  public static var maximumSlots: Int { 4096 }
  public static var maximumBufferBytes: Int { 64 * 1024 }
  /// The bytes of a seal command beside the sealed bytes.
  static let sealOverhead = 16 + 2 * 32
  static let ticksPerMicrosecond: UInt64 = 1_000
  static let attestationLabel = Array("Tarwin DICE attestation 1".utf8)
  static let keyLabel = Array("Tarwin DICE key 1".utf8)

  private struct Slot {
    var policies: [[UInt8]]
    var bytes: [UInt8]
  }
  private struct Pending {
    var message: [UInt8]
    var writes: Bool
    var until: UInt64
  }

  public let configuration: HostedSecureElementConfiguration
  private let lock = HostMonitor()
  private var clock: HostedCounterState?
  private let secret: [UInt8]

  // Lost at a reset.
  private var buffer: [UInt8]
  private var length: UInt32 = 0
  private var answerReady = false
  private var submissionRefused = false
  private var pending: Pending?
  private var identifier: [UInt8] = []
  private var chain: [UInt8] = []
  private var derivations: UInt32 = 0
  private var derivationLocked = false
  /// Which boot of the part this is: a slot is locked while its stamp is
  /// this boot's.
  private var boot: UInt64 = 1
  private var slotLockedAt: [UInt64]

  // Non-volatile.
  private var firmware: [UInt8]
  private var nextFirmware: [UInt8]?
  private var counters: [UInt64]
  private var slots: [Slot?]

  private var hung = false
  private var storageFails = false
  private var entropyFails = false
  private var operationTicks: UInt64
  private var writeTicks: UInt64
  private var executed: UInt64 = 0
  private var ignored: UInt64 = 0
  private var interrupted: UInt64 = 0

  init?(_ configuration: HostedSecureElementConfiguration) {
    guard (0...Self.maximumCounters).contains(configuration.counterCount),
      (0...Self.maximumSlots).contains(configuration.slotCount),
      configuration.slotBytes >= 1,
      configuration.bufferBytes % 8 == 0, configuration.bufferBytes >= 256,
      configuration.bufferBytes <= Self.maximumBufferBytes,
      configuration.slotBytes <= configuration.bufferBytes - Self.sealOverhead,
      configuration.firmwareMeasurement.count <= Self.maximumDerivationBytes
    else { return nil }
    if let given = configuration.uniqueDeviceSecret {
      guard given.count == Self.digestBytes else { return nil }
      secret = given
    } else {
      var drawn = [UInt8](repeating: 0, count: Self.digestBytes)
      guard drawn.withUnsafeMutableBytes({ hostedFillEntropy($0) }) else { return nil }
      secret = drawn
    }
    self.configuration = configuration
    buffer = [UInt8](repeating: 0, count: configuration.bufferBytes)
    firmware = configuration.firmwareMeasurement
    counters = [UInt64](repeating: 0, count: configuration.counterCount)
    slots = [Slot?](repeating: nil, count: configuration.slotCount)
    slotLockedAt = [UInt64](repeating: 0, count: configuration.slotCount)
    operationTicks = UInt64(configuration.operationMicroseconds) * Self.ticksPerMicrosecond
    writeTicks = UInt64(configuration.writeMicroseconds) * Self.ticksPerMicrosecond
    start()
  }

  /// The size of the register block: the registers and the buffer.
  public var registerBytes: UInt64 { Self.bufferOffset + UInt64(configuration.bufferBytes) }

  // MARK: DICE

  private static func code(_ key: [UInt8], _ message: [UInt8]) -> [UInt8] {
    HostedSHA256.authenticationCode(key: key, message: message)
  }

  private static func extended(_ chain: [UInt8], by input: [UInt8]) -> [UInt8] {
    HostedSHA256.digest(chain + HostedSHA256.digest(input))
  }

  /// What the boot ROM does out of reset: the first identifier is the
  /// firmware's measurement under the device secret.
  private func start() {
    identifier = Self.code(secret, firmware)
    chain = Self.extended([UInt8](repeating: 0, count: Self.digestBytes), by: firmware)
    derivations = 0
    derivationLocked = false
  }

  private func derive(_ input: [UInt8]) {
    identifier = Self.code(identifier, input)
    chain = Self.extended(chain, by: input)
    derivations &+= 1
  }

  private static func word(_ value: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32(8 * $0)) }
  }

  private static func words(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
  }

  private static func statement(
    identifier: [UInt8], chain: [UInt8], derivations: UInt32, nonce: [UInt8]
  ) -> [UInt8] {
    let count = word(derivations)
    let key = code(identifier, attestationLabel)
    return chain + count + code(key, nonce + chain + count)
  }

  // MARK: Commands

  private static func readWord(_ bytes: ArraySlice<UInt8>, _ at: Int) -> UInt32? {
    let start = bytes.startIndex + at
    guard at >= 0, start + 4 <= bytes.endIndex else { return nil }
    return (0..<4).reduce(0) { $0 | UInt32(bytes[start + $1]) << UInt32(8 * $1) }
  }

  /// Whether a message asks for a write of non-volatile state.
  private static func writes(_ message: [UInt8]) -> Bool {
    guard let raw = readWord(message[...], 0), let command = HostedSecureElementCommand(rawValue: raw)
    else { return false }
    switch command {
    case .advanceCounter, .incrementCounter, .seal, .erase: return true
    default: return false
    }
  }

  private func answer(_ status: HostedSecureElementStatus, _ body: [UInt8] = []) -> [UInt8] {
    Self.word(status.rawValue) + body
  }

  /// Runs one message; the answer.
  private func run(_ message: [UInt8]) -> [UInt8] {
    guard let raw = Self.readWord(message[...], 0),
      let command = HostedSecureElementCommand(rawValue: raw)
    else { return answer(.unknownCommand) }
    let operands = message[4...]
    func index(_ limit: Int) -> Int? {
      guard let value = Self.readWord(operands, 0), value < UInt32(limit) else { return nil }
      return Int(value)
    }
    switch command {
    case .describe:
      guard operands.isEmpty else { return answer(.malformed) }
      return answer(
        .done,
        Self.word(Self.interfaceVersion) + Self.word(UInt32(counters.count))
          + Self.word(UInt32(slots.count)) + Self.word(UInt32(configuration.slotBytes))
          + Self.word(UInt32(buffer.count)))
    case .derive:
      guard (1...Self.maximumDerivationBytes).contains(operands.count) else { return answer(.malformed) }
      guard !derivationLocked else { return answer(.locked) }
      derive(Array(operands))
      return answer(.done)
    case .lockDerivation:
      guard operands.isEmpty else { return answer(.malformed) }
      derivationLocked = true
      return answer(.done)
    case .readState:
      guard operands.isEmpty else { return answer(.malformed) }
      return answer(.done, chain + Self.word(derivations) + Self.word(derivationLocked ? 1 : 0))
    case .attest:
      guard operands.count == Self.digestBytes else { return answer(.malformed) }
      return answer(
        .done,
        Self.statement(
          identifier: identifier, chain: chain, derivations: derivations, nonce: Array(operands)))
    case .deriveKey:
      guard operands.count <= Self.maximumLabelBytes else { return answer(.malformed) }
      return answer(.done, Self.code(identifier, Self.keyLabel + operands))
    case .readCounter:
      guard operands.count == 4 else { return answer(.malformed) }
      guard let counter = index(counters.count) else { return answer(.outOfRange) }
      return answer(.done, Self.words(counters[counter]))
    case .advanceCounter:
      guard operands.count == 12, let low = Self.readWord(operands, 4),
        let high = Self.readWord(operands, 8)
      else { return answer(.malformed) }
      guard let counter = index(counters.count) else { return answer(.outOfRange) }
      let value = UInt64(high) << 32 | UInt64(low)
      guard value >= counters[counter] else { return answer(.wouldDecrease) }
      guard !storageFails else { return answer(.storageFailure) }
      counters[counter] = value
      return answer(.done, Self.words(value))
    case .incrementCounter:
      guard operands.count == 4 else { return answer(.malformed) }
      guard let counter = index(counters.count) else { return answer(.outOfRange) }
      guard counters[counter] != .max else { return answer(.exhausted) }
      guard !storageFails else { return answer(.storageFailure) }
      counters[counter] += 1
      return answer(.done, Self.words(counters[counter]))
    case .seal:
      guard let policyCount = Self.readWord(operands, 4), (1...2).contains(policyCount) else {
        return answer(.malformed)
      }
      let header = 8 + Int(policyCount) * Self.digestBytes
      guard let count = Self.readWord(operands, header), operands.count - header - 4 == Int(count)
      else { return answer(.malformed) }
      guard let slot = index(slots.count) else { return answer(.outOfRange) }
      guard count >= 1 else { return answer(.malformed) }
      guard Int(count) <= configuration.slotBytes else { return answer(.tooLarge) }
      guard slots[slot] == nil else { return answer(.occupied) }
      guard !storageFails else { return answer(.storageFailure) }
      let base = operands.startIndex
      let policies = (0..<Int(policyCount)).map {
        Array(operands[base + 8 + $0 * Self.digestBytes..<base + 8 + ($0 + 1) * Self.digestBytes])
      }
      slots[slot] = Slot(policies: policies, bytes: Array(operands[(base + header + 4)...]))
      return answer(.done)
    case .unseal:
      guard operands.count == 4 else { return answer(.malformed) }
      guard let slot = index(slots.count) else { return answer(.outOfRange) }
      guard slotLockedAt[slot] != boot else { return answer(.locked) }
      guard let held = slots[slot] else { return answer(.empty) }
      guard held.policies.contains(chain) else { return answer(.policyMismatch) }
      return answer(.done, held.bytes)
    case .lockSlot:
      guard operands.count == 4 else { return answer(.malformed) }
      guard let slot = index(slots.count) else { return answer(.outOfRange) }
      slotLockedAt[slot] = boot
      return answer(.done)
    case .erase:
      guard operands.count == 4 else { return answer(.malformed) }
      guard let slot = index(slots.count) else { return answer(.outOfRange) }
      guard slots[slot] != nil else { return answer(.empty) }
      guard !storageFails else { return answer(.storageFailure) }
      slots[slot] = nil
      return answer(.done)
    case .random:
      guard operands.count == 4, let count = Self.readWord(operands, 0) else {
        return answer(.malformed)
      }
      guard Int(count) <= buffer.count - 4 else { return answer(.tooLarge) }
      var bytes = [UInt8](repeating: 0, count: Int(count))
      guard !entropyFails, bytes.withUnsafeMutableBytes({ hostedFillEntropy($0) }) else {
        return answer(.noEntropy)
      }
      return answer(.done, bytes)
    }
  }

  // MARK: The mailbox

  private func now() -> UInt64 { clock?.now() ?? 0 }

  private func clearBuffer() {
    _ = buffer.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
  }

  /// Finishes the command in progress once its time is over: only then
  /// does it change anything, and its answer replaces the message.
  private func settle(at counter: UInt64) {
    guard let command = pending, counter >= command.until else { return }
    pending = nil
    let response = run(command.message)
    clearBuffer()
    buffer.replaceSubrange(0..<response.count, with: response)
    length = UInt32(response.count)
    answerReady = true
  }

  private func begin(at counter: UInt64) {
    answerReady = false
    guard length >= 4, Int(length) <= buffer.count else {
      submissionRefused = true
      return
    }
    submissionRefused = false
    executed &+= 1
    let message = Array(buffer[0..<Int(length)])
    let writes = Self.writes(message)
    let (until, overflow) = counter.addingReportingOverflow(writes ? writeTicks : operationTicks)
    pending = Pending(message: message, writes: writes, until: hung || overflow ? .max : until)
    settle(at: counter)
  }

  public func load(offset: UInt64, width: Int) -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    settle(at: now())
    if offset >= Self.bufferOffset {
      // The buffer is the part's while it runs a command.
      guard pending == nil else { return 0 }
      let start = Int(offset - Self.bufferOffset)
      guard start + width <= buffer.count else { return 0 }
      return (0..<width).reduce(0) { $0 | UInt64(buffer[start + $1]) << UInt64(8 * $1) }
    }
    guard width == 4 else { return 0 }
    switch offset {
    case Self.identityRegister: return UInt64(Self.identityValue)
    case Self.statusRegister:
      return UInt64(
        (pending != nil ? Self.busy : 0) | (answerReady ? Self.ready : 0)
          | (submissionRefused ? Self.refused : 0))
    case Self.lengthRegister: return pending == nil ? UInt64(length) : 0
    default: return 0
    }
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    let counter = now()
    settle(at: counter)
    guard pending == nil else {
      // A busy part takes nothing: the register write is lost.
      ignored &+= 1
      return
    }
    if offset >= Self.bufferOffset {
      let start = Int(offset - Self.bufferOffset)
      guard start + width <= buffer.count else { return }
      for byte in 0..<width { buffer[start + byte] = UInt8(truncatingIfNeeded: value >> UInt64(8 * byte)) }
      return
    }
    guard width == 4 else { return }
    switch offset {
    case Self.lengthRegister: length = UInt32(truncatingIfNeeded: value)
    case Self.controlRegister:
      let bits = UInt32(truncatingIfNeeded: value)
      if bits & Self.acknowledge != 0 {
        clearBuffer()
        length = 0
        answerReady = false
      }
      if bits & Self.submit != 0 { begin(at: counter) }
    default: break
    }
  }

  // MARK: The platform

  /// A machine booted on the domain: its counter is the part's time.
  func attach(clock: HostedCounterState) {
    lock.lock()
    self.clock = clock
    lock.unlock()
  }

  /// The machine reset with its counter at `counter`. A command that had
  /// its time has happened; one that had not never did. The boot ROM
  /// runs again: the identifier starts over and every lock is gone.
  func platformReset(at counter: UInt64) {
    lock.lock()
    settle(at: counter)
    if pending != nil {
      pending = nil
      interrupted &+= 1
    }
    clearBuffer()
    length = 0
    answerReady = false
    submissionRefused = false
    boot &+= 1
    if let updated = nextFirmware {
      firmware = updated
      nextFirmware = nil
    }
    start()
    lock.unlock()
  }

  // MARK: The test's side

  private func settled<R>(_ body: () -> R) -> R {
    lock.lock()
    defer { lock.unlock() }
    settle(at: now())
    return body()
  }

  /// A counter as the store holds it; nil for one the part does not have.
  public func counterValue(_ index: Int) -> UInt64? {
    settled { counters.indices.contains(index) ? counters[index] : nil }
  }
  /// Whether a slot holds sealed bytes.
  public func isSealed(slot: Int) -> Bool { settled { slots.indices.contains(slot) && slots[slot] != nil } }
  /// True while the part is running a command.
  public var isBusy: Bool { settled { pending != nil } }
  /// Commands the part took.
  public var executedCommandCount: UInt64 { settled { executed } }
  /// Register writes that arrived while the part was busy and were lost:
  /// a kernel that did not wait for the command it started.
  public var ignoredWriteCount: UInt64 { settled { ignored } }
  /// Commands a reset cut short before the part had finished them.
  public var interruptedCommandCount: UInt64 { settled { interrupted } }

  /// A part that never finishes: a command begun while hung stays busy
  /// until a reset.
  public func setHung(_ hung: Bool) { settled { self.hung = hung } }
  /// A worn non-volatile store: every write to it fails and changes
  /// nothing.
  public func setStorageFailing(_ failing: Bool) { settled { storageFails = failing } }
  /// An entropy source that has failed its health test.
  public func setEntropyFailing(_ failing: Bool) { settled { entropyFails = failing } }
  /// How long the part really takes from now on.
  public func setCommandTime(microseconds: UInt64, writeMicroseconds: UInt64) {
    func ticks(_ microseconds: UInt64) -> UInt64 {
      let (ticks, overflow) = microseconds.multipliedReportingOverflow(by: Self.ticksPerMicrosecond)
      return overflow ? .max : ticks
    }
    settled {
      operationTicks = ticks(microseconds)
      writeTicks = ticks(writeMicroseconds)
    }
  }
  /// A firmware update: the boot ROM measures this from the next reset on.
  /// False for more bytes than a measurement has.
  @discardableResult
  public func updateFirmware(measurement: [UInt8]) -> Bool {
    guard measurement.count <= Self.maximumDerivationBytes else { return false }
    settled { nextFirmware = measurement }
    return true
  }

  /// The measurement chain of a boot whose firmware measured as
  /// `firmware` and which then derived with `inputs`, in order. It holds
  /// no secret: anyone who knows what booted can work it out, which is how
  /// a kernel seals to the chain of the kernel that replaces it.
  public static func measurementChain(firmware: [UInt8], inputs: [[UInt8]]) -> [UInt8] {
    inputs.reduce(extended([UInt8](repeating: 0, count: digestBytes), by: firmware)) {
      extended($0, by: $1)
    }
  }

  /// The manufacturer's check of an attestation: whether `statement` is
  /// this part's answer to `nonce` after a boot of `firmware` that derived
  /// with exactly `inputs`. Only the holder of the device secret can tell.
  public func verifies(
    attestation statement: [UInt8], nonce: [UInt8], firmware: [UInt8], inputs: [[UInt8]]
  ) -> Bool {
    let identifier = inputs.reduce(Self.code(secret, firmware)) { Self.code($0, $1) }
    let expected = Self.statement(
      identifier: identifier, chain: Self.measurementChain(firmware: firmware, inputs: inputs),
      derivations: UInt32(truncatingIfNeeded: inputs.count), nonce: nonce)
    guard statement.count == expected.count else { return false }
    return zip(statement, expected).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
  }
}

extension HostedResetDomain {
  /// Gives the platform a secure element. Nil when it already has one or
  /// the configuration is not one a part can have. A platform never given
  /// one has none.
  public func installSecureElement(
    _ configuration: HostedSecureElementConfiguration = HostedSecureElementConfiguration()
  ) -> HostedSecureElement? {
    withState { domain in
      guard domain.secureElementSlot == nil, let element = HostedSecureElement(configuration) else {
        return nil
      }
      if let clock = domain.machineClock { element.attach(clock: clock) }
      domain.secureElementSlot = element
      return element
    }
  }

  /// The platform's secure element, when it has one.
  public var secureElement: HostedSecureElement? { withState { $0.secureElementSlot } }
}

/// The secure element's mailbox as one machine's kernel reaches it: the
/// registers through a device mapping, like any device, and a calibrated
/// delay. Each call is one register access. Once the mapping is gone every
/// load reads all ones and every store is lost, which a driver takes for
/// an absent device. The mailbox does not serialize: one command at a
/// time is the caller's to arrange.
public struct HostedSecureElementMailbox: Sendable {
  public let machine: HostedMachine
  public let element: HostedSecureElement
  private let mapping: HostedDeviceMapping
  /// The bytes of the message buffer.
  public let bufferBytes: Int

  /// Nil when the platform has no secure element or the machine has no
  /// room for the mapping.
  public init?(machine: HostedMachine) {
    guard let element = machine.resetDomain.secureElement,
      let mapping = machine.mapDeviceMemory(element, byteCount: element.registerBytes)
    else { return nil }
    self.machine = machine
    self.element = element
    self.mapping = mapping
    bufferBytes = element.configuration.bufferBytes
  }

  /// Ends the mapping.
  @discardableResult
  public func unmap() -> Bool { machine.unmapDeviceMemory(mapping) }

  private func loadRaw(_ offset: UInt64) -> UInt32 {
    UInt32(truncatingIfNeeded: machine.mmioLoad(mapping.base + offset, width: 4) ?? .max)
  }

  private func storeRaw(_ offset: UInt64, _ value: UInt32) {
    _ = machine.mmioStore(UInt64(value), to: mapping.base + offset, width: 4)
  }

  /// The four bytes at `offset` of the register block, little-endian.
  /// This is the exact register-window shape tarwin-boot's
  /// `SecureElementRegisters` names; out-of-range accesses read as an
  /// absent device answers, as they do through the mapping itself.
  public mutating func load(_ offset: UInt32) -> UInt32 {
    guard UInt64(offset) + 4 <= element.registerBytes else { return .max }
    return loadRaw(UInt64(offset))
  }

  /// Writes the four bytes at `offset` of the register block,
  /// little-endian.
  public mutating func store(_ offset: UInt32, _ value: UInt32) {
    guard UInt64(offset) + 4 <= element.registerBytes else { return }
    storeRaw(UInt64(offset), value)
  }

  /// Lets a little time pass between two looks at a busy part.
  public mutating func pause() { stall(microseconds: 1) }

  public func identity() -> UInt32 { loadRaw(HostedSecureElement.identityRegister) }
  public func status() -> UInt32 { loadRaw(HostedSecureElement.statusRegister) }
  public func setControl(_ value: UInt32) { storeRaw(HostedSecureElement.controlRegister, value) }
  public func length() -> UInt32 { loadRaw(HostedSecureElement.lengthRegister) }
  public func setLength(_ value: UInt32) { storeRaw(HostedSecureElement.lengthRegister, value) }

  /// The buffer's four bytes at `offset`, a multiple of four inside it.
  public func word(at offset: Int) -> UInt32 {
    guard offset >= 0, offset % 4 == 0, offset + 4 <= bufferBytes else { return .max }
    return loadRaw(HostedSecureElement.bufferOffset + UInt64(offset))
  }

  public func setWord(at offset: Int, _ value: UInt32) {
    guard offset >= 0, offset % 4 == 0, offset + 4 <= bufferBytes else { return }
    storeRaw(HostedSecureElement.bufferOffset + UInt64(offset), value)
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
