// The SoC secure element's mailbox (Tarwin.md sections 4.2 and 5.2): the
// root of trust of a platform with no TPM, a part implementing DICE with
// monotonic counters and sealed storage. This is the driver `tarboot` and
// the kernel reach it through (decision BO-080): a message buffer, its
// length, a control and a status register, one command at a time. It
// allocates nothing and waits a bounded time for every answer.

/// The mailbox's registers as one machine reaches them. The platform binds
/// these to ordered 32-bit device accesses and serializes all commands.
public protocol SecureElementRegisters {
  /// The four bytes at `offset` of the register block, little-endian.
  mutating func load(_ offset: UInt32) -> UInt32
  mutating func store(_ offset: UInt32, _ value: UInt32)
  /// Lets a little time pass between two looks at a busy part.
  mutating func pause()
}

/// The register block of interface version 1.
public enum SecureElementRegister {
  public static var identity: UInt32 { 0x00 }
  public static var status: UInt32 { 0x04 }
  public static var control: UInt32 { 0x08 }
  public static var length: UInt32 { 0x0C }
  public static var buffer: UInt32 { 0x100 }
  /// What `identity` reads on a secure element.
  public static var identityValue: UInt32 { 0x4543_4944 }
  public static var interfaceVersion: UInt32 { 1 }
  static var busy: UInt32 { 1 }
  static var ready: UInt32 { 2 }
  static var refused: UInt32 { 4 }
  static var submit: UInt32 { 1 }
  static var acknowledge: UInt32 { 2 }
}

/// A command of interface version 1: the first word of a message.
public enum SecureElementCommand: UInt32, Sendable {
  case describe = 1
  case derive
  case lockDerivation
  case readState
  case attest
  case deriveKey
  case readCounter
  case advanceCounter
  case incrementCounter
  case seal
  case unseal
  case lockSlot
  case erase
  case random
}

/// The first word of an answer.
public enum SecureElementStatus: UInt32, Equatable, Sendable {
  case done = 0
  case unknownCommand
  case malformed
  case outOfRange
  case locked
  case wouldDecrease
  case exhausted
  case policyMismatch
  case empty
  case occupied
  case tooLarge
  case storageFailure
  case noEntropy
}

/// What a part says of itself.
public struct SecureElementDescription: Equatable, Sendable {
  public var interfaceVersion: UInt32
  public var counters: UInt32
  public var slots: UInt32
  public var slotBytes: UInt32
  public var bufferBytes: UInt32
}

/// The public state of the part's DICE layer: the chain of everything
/// measured since reset, how many derivations that was, and whether
/// derivation is closed until the next reset.
@available(macOS 26, *)
public struct SecureElementState {
  /// The public measurement chain of the element's DICE derivation state.
  public var chain: InlineArray<32, UInt8>
  /// The number of derivations the element has performed since boot-chain
  /// derivation accounting began.
  public var derivations: UInt32
  /// Whether further derivation is machine-state refused.
  public var derivationLocked: Bool

  /// Construct one public state snapshot, normally for a host model or test
  /// register implementation. A production caller reads this through
  /// `SecureElementMailbox.state()` rather than inventing state.
  public init(
    chain: InlineArray<32, UInt8>, derivations: UInt32, derivationLocked: Bool
  ) {
    self.chain = chain
    self.derivations = derivations
    self.derivationLocked = derivationLocked
  }
}

/// One secure element behind its mailbox. A transport failure (a part that
/// is absent, stays busy, refuses the message or answers with a length no
/// answer has) is terminal: `stopped` is set and nothing more is sent,
/// because the command may or may not have run.
public struct SecureElementMailbox<R: SecureElementRegisters> {
  private var io: R
  private let bytes: UnsafeMutableRawBufferPointer
  private let polls: Int
  public private(set) var stopped = false

  /// The largest measurement `derive` takes and the largest label
  /// `deriveKey` takes.
  public static var maximumDerivationBytes: Int { 128 }
  public static var maximumLabelBytes: Int { 64 }

  /// The caller owns the registers and pins `scratch`, the staging of one
  /// message or answer (a multiple of four bytes, at least 256), until the
  /// last command. `pollLimit` bounds the looks at a busy part for one
  /// command. Nil when the registers are not a secure element's.
  @unsafe public init?(registers: R, scratch: UnsafeMutableRawBufferPointer, pollLimit: Int) {
    guard scratch.count >= 256, scratch.count % 4 == 0, scratch.baseAddress != nil, pollLimit > 0
    else { return nil }
    io = registers
    bytes = scratch
    polls = pollLimit
    guard io.load(SecureElementRegister.identity) == SecureElementRegister.identityValue else {
      return nil
    }
  }

  private func word(_ at: Int) -> UInt32 {
    UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
      | UInt32(bytes[at + 3]) << 24
  }

  private func put(_ value: UInt32, _ at: Int) {
    for i in 0..<4 { bytes[at + i] = UInt8(truncatingIfNeeded: value >> UInt32(8 * i)) }
  }

  private func clear() {
    for i in 0..<bytes.count { bytes[i] = 0 }
  }

  /// Waits until the part is not busy; its status then, nil when it is
  /// absent or stayed busy.
  private mutating func idle(_ left: inout Int) -> UInt32? {
    while true {
      let status = io.load(SecureElementRegister.status)
      if status == .max { return nil }
      if status & SecureElementRegister.busy == 0 { return status }
      guard left > 0 else { return nil }
      left -= 1
      io.pause()
    }
  }

  /// Runs the message staged in the first `count` bytes of the scratch.
  /// The answer replaces it; its byte count, status word included, or
  /// nil after a transport failure.
  private mutating func exchange(_ count: Int) -> Int? {
    guard !stopped, count >= 4, count <= bytes.count else { return nil }
    stopped = true
    var left = polls
    guard let before = idle(&left) else { return nil }
    if before & SecureElementRegister.ready != 0 {
      // An answer nobody took: the part clears it.
      io.store(SecureElementRegister.control, SecureElementRegister.acknowledge)
    }
    var at = 0
    while at < count {
      io.store(SecureElementRegister.buffer + UInt32(at), word(at))
      at += 4
    }
    io.store(SecureElementRegister.length, UInt32(count))
    io.store(SecureElementRegister.control, SecureElementRegister.submit)
    clear()
    guard let after = idle(&left), after & SecureElementRegister.refused == 0,
      after & SecureElementRegister.ready != 0
    else { return nil }
    let length = Int(io.load(SecureElementRegister.length))
    guard length >= 4, length <= bytes.count else { return nil }
    at = 0
    while at < length {
      put(io.load(SecureElementRegister.buffer + UInt32(at)), at)
      at += 4
    }
    // Bytes of the last word past the answer are not part of it.
    while at > length {
      at -= 1
      bytes[at] = 0
    }
    io.store(SecureElementRegister.control, SecureElementRegister.acknowledge)
    stopped = false
    return length
  }

  /// One command with its operands. The answer's body is in the scratch
  /// behind the status word when the closure runs; the scratch is cleared
  /// afterwards. Nil after a transport failure or for a status this
  /// interface does not define.
  private mutating func call<T>(
    _ command: SecureElementCommand, operands: Int,
    _ result: (SecureElementStatus, UnsafeRawBufferPointer) -> T?
  ) -> T? {
    put(command.rawValue, 0)
    defer { clear() }
    guard let length = exchange(4 + operands), let status = SecureElementStatus(rawValue: word(0))
    else { return nil }
    return result(status, UnsafeRawBufferPointer(rebasing: bytes[4..<length]))
  }

  private mutating func succeeds(_ command: SecureElementCommand, operands: Int) -> Bool {
    call(command, operands: operands) { status, body in
      status == .done && body.isEmpty ? true : nil
    } ?? false
  }

  /// Stages operand bytes behind the command word. False when they do not
  /// fit the scratch.
  private func stage(_ operands: UnsafeRawBufferPointer, at offset: Int = 4) -> Bool {
    guard operands.count <= bytes.count - offset else { return false }
    for i in 0..<operands.count { bytes[offset + i] = operands[i] }
    return true
  }

  /// The part's own description; nil for a part of another interface
  /// version.
  public mutating func describe() -> SecureElementDescription? {
    call(.describe, operands: 0) { status, body in
      guard status == .done, body.count == 20 else { return nil }
      func field(_ i: Int) -> UInt32 {
        UInt32(body[4 * i]) | UInt32(body[4 * i + 1]) << 8 | UInt32(body[4 * i + 2]) << 16
          | UInt32(body[4 * i + 3]) << 24
      }
      let description = SecureElementDescription(
        interfaceVersion: field(0), counters: field(1), slots: field(2), slotBytes: field(3),
        bufferBytes: field(4))
      return description.interfaceVersion == SecureElementRegister.interfaceVersion
        ? description : nil
    }
  }

  /// Derives the next compound device identifier from `measurement` (1 to
  /// `maximumDerivationBytes` bytes), which joins the measurement chain.
  /// False means the identifier may or may not have moved on.
  public mutating func derive(_ measurement: UnsafeRawBufferPointer) -> Bool {
    guard (1...Self.maximumDerivationBytes).contains(measurement.count), stage(measurement) else {
      return false
    }
    return succeeds(.derive, operands: measurement.count)
  }

  /// Closes derivation until the next reset.
  public mutating func lockDerivation() -> Bool { succeeds(.lockDerivation, operands: 0) }

  @available(macOS 26, *)
  public mutating func state() -> SecureElementState? {
    call(.readState, operands: 0) { status, body in
      guard status == .done, body.count == 40 else { return nil }
      var chain = InlineArray<32, UInt8>(repeating: 0)
      for i in 0..<32 { chain[i] = body[i] }
      let derivations =
        UInt32(body[32]) | UInt32(body[33]) << 8 | UInt32(body[34]) << 16 | UInt32(body[35]) << 24
      let locked = body[36] | body[37] | body[38] | body[39]
      return SecureElementState(chain: chain, derivations: derivations, derivationLocked: locked != 0)
    }
  }

  /// The part's statement for `nonce` (32 bytes): the measurement chain,
  /// the derivation count and a code over the nonce and both under a key of
  /// the compound device identifier. Returns the statement's byte count,
  /// written to `statement`.
  public mutating func attest(
    nonce: UnsafeRawBufferPointer, into statement: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard nonce.count == 32, stage(nonce) else { return nil }
    return call(.attest, operands: 32) { status, body in
      guard status == .done, body.count == 68, statement.count >= body.count else { return nil }
      for i in 0..<body.count { statement[i] = body[i] }
      return body.count
    }
  }

  /// A 32-byte key bound to `label` and to everything measured so far.
  @available(macOS 26, *)
  public mutating func deriveKey(
    label: UnsafeRawBufferPointer, into key: inout InlineArray<32, UInt8>
  ) -> Bool {
    guard label.count <= Self.maximumLabelBytes, stage(label) else { return false }
    let derived: InlineArray<32, UInt8>? = call(.deriveKey, operands: label.count) { status, body in
      guard status == .done, body.count == 32 else { return nil }
      var bytes = InlineArray<32, UInt8>(repeating: 0)
      for i in 0..<32 { bytes[i] = body[i] }
      return bytes
    }
    guard let derived else { return false }
    key = derived
    return true
  }

  private static func counterValue(_ body: UnsafeRawBufferPointer) -> UInt64? {
    guard body.count == 8 else { return nil }
    var value: UInt64 = 0
    for i in 0..<8 { value |= UInt64(body[i]) << UInt64(8 * i) }
    return value
  }

  /// A monotonic counter's value; nil for a counter the part has not.
  public mutating func counter(_ index: UInt32) -> UInt64? {
    put(index, 4)
    return call(.readCounter, operands: 4) { status, body in
      status == .done ? Self.counterValue(body) : nil
    }
  }

  /// Raises a counter to `value`. True only when the part answers that the
  /// counter now holds exactly `value`; a counter already past it, a store
  /// that could not be written and a transport failure are all false, and
  /// after the last the counter must be read again before anything is
  /// concluded.
  public mutating func advanceCounter(_ index: UInt32, to value: UInt64) -> Bool {
    put(index, 4)
    put(UInt32(truncatingIfNeeded: value), 8)
    put(UInt32(truncatingIfNeeded: value >> 32), 12)
    return call(.advanceCounter, operands: 12) { status, body in
      status == .done ? Self.counterValue(body) : nil
    } == value
  }

  /// Adds one to a counter; its new value.
  public mutating func incrementCounter(_ index: UInt32) -> UInt64? {
    put(index, 4)
    return call(.incrementCounter, operands: 4) { status, body in
      status == .done ? Self.counterValue(body) : nil
    }
  }

  /// Seals `secret` in an empty slot to one or two measurement chains of
  /// 32 bytes each (`policies` is their concatenation): the slot unseals
  /// only on a boot whose chain is one of them. The part's status, nil
  /// after a transport failure or for operands no seal has.
  public mutating func seal(
    slot: UInt32, policies: UnsafeRawBufferPointer, secret: UnsafeRawBufferPointer
  ) -> SecureElementStatus? {
    guard policies.count == 32 || policies.count == 64, secret.count >= 1,
      secret.count <= bytes.count - 16 - policies.count
    else { return nil }
    put(slot, 4)
    put(UInt32(policies.count / 32), 8)
    _ = stage(policies, at: 12)
    put(UInt32(secret.count), 12 + policies.count)
    _ = stage(secret, at: 16 + policies.count)
    return call(.seal, operands: 12 + policies.count + secret.count) { status, body in
      body.isEmpty ? status : nil
    }
  }

  /// Unseals a slot into `secret`. The byte count on success; otherwise the
  /// part's refusal, or nil after a transport failure or when `secret` is
  /// too small (nothing is written then).
  public mutating func unseal(slot: UInt32, into secret: UnsafeMutableRawBufferPointer)
    -> Result<Int, SecureElementRefusal>?
  {
    put(slot, 4)
    return call(.unseal, operands: 4) { status, body in
      guard status == .done else { return body.isEmpty ? .failure(.init(status)) : nil }
      guard body.count >= 1, body.count <= secret.count else { return nil }
      for i in 0..<body.count { secret[i] = body[i] }
      return .success(body.count)
    }
  }

  /// A slot cannot be unsealed again until the next reset.
  public mutating func lockSlot(_ slot: UInt32) -> Bool {
    put(slot, 4)
    return succeeds(.lockSlot, operands: 4)
  }

  /// Empties a slot, whatever it was sealed to. The part's status.
  public mutating func erase(slot: UInt32) -> SecureElementStatus? {
    put(slot, 4)
    return call(.erase, operands: 4) { status, body in body.isEmpty ? status : nil }
  }

  /// Thirty-two bytes of the part's entropy source. An error clears the
  /// sample: no stale or partial bytes are reported as fresh.
  @available(macOS 26, *)
  public mutating func entropy32(into sample: inout InlineArray<32, UInt8>) -> Bool {
    put(32, 4)
    let drawn: InlineArray<32, UInt8>? = call(.random, operands: 4) { status, body in
      guard status == .done, body.count == 32 else { return nil }
      var bytes = InlineArray<32, UInt8>(repeating: 0)
      for i in 0..<32 { bytes[i] = body[i] }
      return bytes
    }
    sample = drawn ?? .init(repeating: 0)
    return drawn != nil
  }
}

/// Why the part did not do what a command asked.
public struct SecureElementRefusal: Error, Equatable, Sendable {
  public let status: SecureElementStatus
  init(_ status: SecureElementStatus) { self.status = status }
}
