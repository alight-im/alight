import LibTesseraTarwin
import TarwinABI

/// LibTessera.md section 5.2. Open like every code a newer kernel may extend.
public struct CompletionKind: RawRepresentable, Equatable, Hashable, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let user = CompletionKind(rawValue: 0)
  public static let signal = CompletionKind(rawValue: 1)
  public static let timer = CompletionKind(rawValue: 2)
  public static let io = CompletionKind(rawValue: 3)
  public static let namespace = CompletionKind(rawValue: 4)
  public static let launch = CompletionKind(rawValue: 5)
  public static let grant = CompletionKind(rawValue: 6)
  public static let net = CompletionKind(rawValue: 7)
  public static let stream = CompletionKind(rawValue: 8)
  public static let power = CompletionKind(rawValue: 9)
  public static let service = CompletionKind(rawValue: 10)
  public static let device = CompletionKind(rawValue: 11)
}

/// The 64-byte completion record, stored exactly as it crosses the boundary:
/// eight little-endian words, so an array of them is the `Port.wait` output
/// and the port ring's entry array with no conversion.
public struct Completion: Sendable {
  public var words: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)
  public static let byteCount = 64
  public static let more: UInt32 = 1 << 0

  public init() { words = (0, 0, 0, 0, 0, 0, 0, 0) }

  /// A user packet for `Port.post`; the kernel forces kind and timestamp.
  public init(key: UInt64, result0: UInt64 = 0, result1: UInt64 = 0, aux: UInt64 = 0) {
    words = (key, 0, 0, 0, result0, result1, aux, 0)
  }

  public var key: UInt64 {
    get { UInt64(littleEndian: words.0) }
    set { words.0 = newValue.littleEndian }
  }
  /// Nil when the operation succeeded.
  public var error: TesseraError? {
    let head = UInt64(littleEndian: words.1)
    let code = ErrorCode(rawValue: UInt32(truncatingIfNeeded: head))
    guard code != .ok else { return nil }
    return TesseraError(
      code, subsystem: Subsystem(rawValue: UInt16(truncatingIfNeeded: head >> 32)),
      flags: UInt16(truncatingIfNeeded: head >> 48), detail: UInt64(littleEndian: words.2))
  }
  public var kind: CompletionKind {
    CompletionKind(rawValue: UInt32(truncatingIfNeeded: UInt64(littleEndian: words.3)))
  }
  public var flags: UInt32 { UInt32(truncatingIfNeeded: UInt64(littleEndian: words.3) >> 32) }
  /// More completions follow for the same operation.
  public var hasMore: Bool { flags & Self.more != 0 }
  public var result0: UInt64 {
    get { UInt64(littleEndian: words.4) }
    set { words.4 = newValue.littleEndian }
  }
  public var result1: UInt64 {
    get { UInt64(littleEndian: words.5) }
    set { words.5 = newValue.littleEndian }
  }
  public var aux: UInt64 {
    get { UInt64(littleEndian: words.6) }
    set { words.6 = newValue.littleEndian }
  }
  /// Clock.Monotonic instant at which the kernel queued the completion.
  public var timestamp: UInt64 { UInt64(littleEndian: words.7) }

  /// The operation's outcome: throws its error, else returns the record.
  public func get() throws(TesseraError) -> Completion {
    if let error { throw error }
    return self
  }
}

/// Options of `Port.create` (LibTessera.md section 5.1). Version 1 defines
/// only `none`; ring-backed ports are Tarwin's train-private descriptor form.
public enum PortOptions: UInt32, Sendable {
  case none = 0
}

/// Train-private descriptor for a ring-backed port (Tarwin.md section 10.5):
/// the Memory object holding the rings, the page-aligned offset and exact
/// byte length of the ring region, and the entry count (a power of two from
/// 64 to 65,536). Records are 64 bytes.
public struct PortRingDescriptor: Sendable {
  public var memory: Handle
  public var offset: UInt64
  public var length: UInt64
  public var entryCount: UInt32
  public init(memory: Handle, offset: UInt64, length: UInt64, entryCount: UInt32) {
    self.memory = memory
    self.offset = offset
    self.length = length
    self.entryCount = entryCount
  }
  public static func isValidEntryCount(_ n: UInt32) -> Bool {
    n >= 64 && n <= 65_536 && n & (n - 1) == 0
  }
}

extension LibTessera {
  /// A plain port: completions are dequeued by `portWait` in the kernel.
  public mutating func portCreate(options: PortOptions = .none) throws(TesseraError) -> Handle {
    Handle(raw: try call(TarwinCall.portCreate, UInt64(options.rawValue)).first)
  }

  /// A port whose submission and completion rings live in `ring.memory`.
  /// Read it with the ring reader; `portEnter` is the only kernel entry.
  public mutating func portCreate(ring: PortRingDescriptor) throws(TesseraError) -> Handle {
    guard PortRingDescriptor.isValidEntryCount(ring.entryCount) else {
      throw TesseraError(.outOfRange)
    }
    var words = (
      ring.memory.raw.littleEndian, ring.offset.littleEndian, ring.length.littleEndian,
      UInt64(ring.entryCount).littleEndian, UInt64(64).littleEndian, UInt64(0)
    )
    let result = withUnsafeBytes(of: &words) { raw in
      gate.enter(number: TarwinCall.portCreate, registers: CallRegisters(address(raw.baseAddress)))
    }
    return Handle(raw: try checked(result).first)
  }

  /// Dequeues up to `out.count` completions. Returns 0 only for a poll
  /// (deadline 0) of an empty port; an expired deadline throws `timeout`.
  public mutating func portWait(
    _ port: Handle, out: UnsafeMutableBufferPointer<Completion>, deadline: UInt64
  ) throws(TesseraError) -> Int {
    guard !out.isEmpty, out.count <= Int(UInt32.max) else { throw TesseraError(.invalidArgument) }
    do throws(TesseraError) {
      let r = try call(
        TarwinCall.portWait, port.raw, address(out.baseAddress), UInt64(out.count), deadline)
      return Int(r.first)
    } catch {
      if error.code == .timeout, deadline == Deadline.poll { return 0 }
      throw error
    }
  }

  public mutating func portPost(_ port: Handle, packet: Completion) throws(TesseraError) {
    var copy = packet
    let result = withUnsafeBytes(of: &copy) { raw in
      gate.enter(
        number: TarwinCall.portPost, registers: CallRegisters(port.raw, address(raw.baseAddress)))
    }
    _ = try checked(result)
  }

  /// Cancels every pending operation registered with `key`; each completes
  /// with `Cancelled`. Returns how many were cancelled.
  public mutating func portCancel(_ port: Handle, key: UInt64) throws(TesseraError) -> UInt32 {
    UInt32(truncatingIfNeeded: try call(TarwinCall.portCancel, port.raw, key).first)
  }

  /// Train-private: have the kernel consume the submission ring, flush
  /// completions, and sleep until one is available or `deadline` passes.
  public mutating func portEnter(_ port: Handle, deadline: UInt64) throws(TesseraError) {
    _ = try call(TarwinCall.portEnter, port.raw, deadline)
  }
}
