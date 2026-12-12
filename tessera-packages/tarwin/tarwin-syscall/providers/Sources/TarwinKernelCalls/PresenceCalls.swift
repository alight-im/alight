import TarwinABI
import TarwinObject
import TarwinSyscall

public enum PresenceOutcome {
  case submitted
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notEntitled
  case notFound
  case quotaExceeded
  case notMainProcess
  case unsupported
  case internalError
}

/// Kernel boundary for grants, pickers and interactive authority
/// (LibTessera.md section 14; Tarwin §31 "Grants and presence"). The kernel
/// holds no grant policy: every call here is routed to the Presence service
/// over its channel and completes on the caller's port with kind Grant. What
/// the kernel does enforce is what only it can: the Presence handle is the
/// caller's own, of the right type and carrying the right the call needs; a
/// brokered process is one the caller manages inside its own job tree; and
/// every user span is inside the caller's address range before the boundary
/// copies it. The service decides the token, the prompt, the user's answer
/// and the grant's state, and reports those in the completion.
public protocol PresenceContext {
  /// §9.3.2 ordering: prove a handle's type and required rights, plus the
  /// completion port, before any user memory is inspected. A zero `handle`
  /// with a zero `kind` proves the port only. Returns nil when usable.
  mutating func preflight(handle: UInt64, kind: UInt32, need: UInt64, port: UInt64)
    -> PresenceOutcome?
  /// LibTessera.md §14.3: "the caller must hold Manage on it and the process
  /// must be in the caller's job tree". Returns nil when `process` is such a
  /// handle.
  mutating func brokered(process: UInt64) -> PresenceOutcome?
  /// Copy the validated request and send it to the Presence service.
  /// `number` is the exact call number; `words` are the caller's registers.
  mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> PresenceOutcome
  /// Validate one user span by address arithmetic alone. This is fixed wire
  /// shape and may run before capability evidence; it must not read the user
  /// memory the span names.
  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool
  /// Copy through the fault-recoverable unprivileged user accessor. The
  /// provider uses it only for the Appendix A.3 argument tail, whose span
  /// the dispatcher has already proved; a call's payload copies remain the
  /// boundary's own.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
}

public extension PresenceContext {
  /// Fail-closed default for a boundary composed before the tail copy was
  /// wired: the dispatcher refuses the argument tail as InvalidArgument
  /// rather than invoking the call with its registers alone. A composition
  /// whose calls carry tails implements this with its fault-recoverable
  /// unprivileged copy.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { false }
}

public struct PresenceCalls<C: PresenceContext>: CallProvider {
  /// InteractionToken and PickerOptions are fixed records (§14.2).
  public static var tokenBytes: UInt64 { 32 }
  public static var pickerOptionBytes: UInt64 { 96 }
  /// A capability or setting name the service will look up (EX-128).
  public static var maximumNameBytes: UInt64 { 4096 }
  /// Capability parameters travel in one channel message (Tarwin §16.1).
  public static var maximumParameterBytes: UInt64 { 65536 }

  public var context: C
  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.grantRequest: return 8
    case TarwinCall.pickerPresent, TarwinCall.grantInfo, TarwinCall.settingsRedirect: return 6
    case TarwinCall.grantRestore, TarwinCall.grantList: return 5
    case TarwinCall.grantRelease: return 4
    case TarwinCall.authorizationRequest: return 9
    default: return nil
    }
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe copyTailWordsThroughBytes(from: address, into: destination) { from, bytes in
      unsafe context.readBytes(from: from, into: bytes)
    }
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func map(_ outcome: PresenceOutcome) -> CallResult {
    switch outcome {
    case .submitted: return CallResult()
    case .invalidArgument: return error(1)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .notEntitled: return error(5)
    case .notFound: return error(20)
    case .quotaExceeded: return error(32)
    case .notMainProcess: return error(52)
    case .unsupported: return error(10)
    case .internalError: return error(90)
    }
  }

  /// The caller's Presence, with the right the call needs, and its port.
  private mutating func presence(_ handle: UInt64, need: UInt64, port: UInt64) -> CallResult? {
    guard
      let failure = context.preflight(
        handle: handle, kind: TarwinKind.presence, need: need, port: port)
    else { return nil }
    return Self.map(failure)
  }

  /// Zero is "the caller itself"; anything else must be a managed process
  /// in the caller's job tree.
  private mutating func brokered(_ process: UInt64) -> CallResult? {
    guard process != 0, let failure = context.brokered(process: process) else { return nil }
    return Self.map(failure)
  }

  private mutating func token(_ address: UInt64) -> Bool {
    context.spanInRange(address, Self.tokenBytes)
  }

  private mutating func output(_ address: UInt64, _ count: UInt64) -> Bool {
    count <= UInt64(UInt32.max) && (count == 0 || context.spanInRange(address, count))
  }

  private mutating func name(_ address: UInt64, _ count: UInt64) -> Bool {
    count != 0 && count <= Self.maximumNameBytes && context.spanInRange(address, count)
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number), words.count == Int(count) else {
      return Self.error(argumentCount(for: number) == nil ? 10 : 1)
    }
    // Every check before the first handle proof is register-only wire-shape
    // validation: proving a user range here is not a user-memory access. The
    // fixed records themselves are copied only after the capability chain in
    // `forward`, so a missing or underprivileged handle can never be probed
    // through a faulting or malformed copy, while malformed trap words can
    // never be hidden behind mutable handle state.
    switch number {
    case TarwinCall.grantRequest:
      // presence, target, rights, lifetime, forProcess, token, port, key.
      guard unsafe words[2] != 0, unsafe words[2] & ~TarwinRights.validMask == 0, unsafe words[3] <= 2,
        unsafe token(words[5])
      else { return Self.error(1) }
      if let failure = unsafe presence(words[0], need: TarwinRights.grant, port: words[6]) {
        return failure
      }
      // The Node the caller already holds. Which rights it carries now, and
      // so whether the request widens them, is the boundary's to read when
      // the request is republished for forwarding.
      if let failure = unsafe context.preflight(
        handle: words[1], kind: TarwinKind.node, need: 0, port: words[6])
      {
        return Self.map(failure)
      }
      if let failure = unsafe brokered(words[4]) { return failure }
    case TarwinCall.pickerPresent:
      // presence, mode, options, token, port, key.
      guard unsafe words[1] <= 5, unsafe context.spanInRange(words[2], Self.pickerOptionBytes),
        unsafe token(words[3])
      else { return Self.error(1) }
      if let failure = unsafe presence(words[0], need: TarwinRights.grant, port: words[4]) {
        return failure
      }
    case TarwinCall.grantRestore:
      // presence, grant id (two words), port, key.
      if let failure = unsafe presence(words[0], need: TarwinRights.grant, port: words[3]) {
        return failure
      }
    case TarwinCall.grantRelease:
      // grant id (two words), port, key. Any holder of a Node from the
      // grant may release it, so there is no Presence to prove.
      if let failure = unsafe context.preflight(handle: 0, kind: 0, need: 0, port: words[2]) {
        return Self.map(failure)
      }
    case TarwinCall.grantList:
      // presence, out, out length, port, key.
      guard unsafe output(words[1], words[2]) else { return Self.error(1) }
      if let failure = unsafe presence(words[0], need: TarwinRights.inspect, port: words[3]) {
        return failure
      }
    case TarwinCall.grantInfo:
      // grant id (two words), out, out length, port, key.
      guard unsafe output(words[2], words[3]) else { return Self.error(1) }
      if let failure = unsafe context.preflight(handle: 0, kind: 0, need: 0, port: words[4]) {
        return Self.map(failure)
      }
    case TarwinCall.authorizationRequest:
      // presence, capability, its length, parameters, their length,
      // forProcess, token, port, key.
      guard unsafe name(words[1], words[2]), unsafe words[4] <= Self.maximumParameterBytes,
        unsafe words[4] == 0 || context.spanInRange(words[3], words[4]),
        unsafe token(words[6])
      else { return Self.error(1) }
      if let failure = unsafe presence(words[0], need: TarwinRights.grant, port: words[7]) {
        return failure
      }
      if let failure = unsafe brokered(words[5]) { return failure }
    default:
      // Settings.redirect: presence, setting, its length, token, port, key.
      guard unsafe name(words[1], words[2]), unsafe token(words[3]) else { return Self.error(1) }
      if let failure = unsafe presence(words[0], need: TarwinRights.grant, port: words[4]) {
        return failure
      }
    }
    return unsafe Self.map(context.forward(number: number, words: words))
  }
}
