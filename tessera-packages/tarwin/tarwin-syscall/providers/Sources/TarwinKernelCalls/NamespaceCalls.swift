import TarwinABI
import TarwinObject
import TarwinSyscall

public enum NamespaceOutcome {
  case submitted
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notEntitled
  case notFound
  case invalidPath
  case notDirectory
  case alreadyExists
  case unsupported
  case noSpace
  case quotaExceeded
  case protectedNode
  case overrun
  case internalError
}

/// Kernel boundary for the namespace surface (§13). Asynchronous operations
/// are routed to the Namespace service over its channel; the boundary copies
/// paths, buffers and attribute structs through fault-recoverable accessors,
/// validates path syntax (§13.2), enforces per-component Traverse and rights
/// capping, and completes on the port with kind Namespace. Node.watch mints
/// the kernel Watch object synchronously; the service subscription is set up
/// lazily behind it. Watch.read drains packed WatchEvents from the object
/// synchronously. The provider validates the wire shape and nothing else.
public protocol NamespaceContext {
  /// §9.3.2 ordering: prove the node handle's type and required right, plus
  /// the completion port, before any user memory is inspected. `need` is the
  /// exact rights mask; a zero port means the call is synchronous. Returns
  /// nil when usable.
  mutating func preflight(handle: UInt64, kind: UInt64, need: UInt64, port: UInt64)
    -> NamespaceOutcome?
  /// Asynchronous namespace operations routed to the service: lookup, list,
  /// create, delete, rename, info, setAttributes, displayPath,
  /// sharedContainerOpen, fileOpen. `number` is the exact call number.
  mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> NamespaceOutcome
  /// Synchronous Node.watch. On success the second element is the new Watch
  /// handle.
  mutating func watch(node: UInt64, mask: UInt64) -> (NamespaceOutcome?, UInt64)
  /// Synchronous non-blocking Watch.read. On success the second element is
  /// the bytes written.
  mutating func watchRead(watch: UInt64, out: UInt64, outBytes: UInt64) -> (NamespaceOutcome?, UInt64)
  /// Validate one user span.
  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool
  /// Copy through the fault-recoverable unprivileged user accessor. The
  /// provider uses it only for the Appendix A.3 argument tail, whose span
  /// the dispatcher has already proved; a call's payload copies remain the
  /// boundary's own.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
}

public extension NamespaceContext {
  /// Fail-closed default for a boundary composed before the tail copy was
  /// wired: the dispatcher refuses the argument tail as InvalidArgument
  /// rather than invoking the call with its registers alone. A composition
  /// whose calls carry tails implements this with its fault-recoverable
  /// unprivileged copy.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { false }
}

public struct NamespaceCalls<C: NamespaceContext>: CallProvider {
  /// §13.2: a path is at most 4 KiB; a single component at most 255 bytes.
  /// The byte-level syntax is the boundary's because it requires copying user
  /// memory.
  public static var maximumPathBytes: UInt64 { 4096 }
  /// Object types for preflight (LibTessera.md §3.2).
  public static var nodeKind: UInt64 { UInt64(TarwinKind.node) }
  public static var watchKind: UInt64 { UInt64(TarwinKind.watch) }

  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.nodeLookup, TarwinCall.nodeList, TarwinCall.nodeDelete: return 6
    case TarwinCall.nodeCreate: return 8
    case TarwinCall.nodeRename: return 9
    case TarwinCall.nodeInfo, TarwinCall.nodeDisplayPath, TarwinCall.sharedContainerOpen: return 5
    case TarwinCall.nodeSetAttributes, TarwinCall.fileOpen: return 4
    case TarwinCall.nodeWatch: return 2
    case TarwinCall.watchRead: return 3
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

  private static func map(_ outcome: NamespaceOutcome) -> CallResult {
    switch outcome {
    case .submitted: return CallResult()
    case .invalidArgument: return error(1)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .notEntitled: return error(5)
    case .notFound: return error(20)
    case .invalidPath: return error(9)
    case .notDirectory: return error(40)
    case .alreadyExists: return error(21)
    case .unsupported: return error(10)
    case .noSpace: return error(31)
    case .quotaExceeded: return error(32)
    case .protectedNode: return error(43)
    case .overrun: return error(73)
    case .internalError: return error(90)
    }
  }

  private mutating func preflightResult(
    _ handle: UInt64, _ kind: UInt64, _ need: UInt64, _ port: UInt64
  ) -> CallResult? {
    guard let failure = context.preflight(handle: handle, kind: kind, need: need, port: port)
    else { return nil }
    return Self.map(failure)
  }

  private static func namespaceRightsValid(_ rights: UInt64, allowsSame: Bool) -> Bool {
    rights & ~UInt64(0xffff_ffff) == 0 || (allowsSame && rights == UInt64.max)
  }

  private mutating func pathChecked(
    _ pointer: UInt64, _ length: UInt64, singleComponent: Bool
  ) -> CallResult? {
    let cap = singleComponent ? UInt64(255) : Self.maximumPathBytes
    guard length <= cap, length == 0 || context.spanInRange(pointer, length) else {
      return Self.error(1)
    }
    return nil
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number), words.count == Int(count) else {
      return Self.error(argumentCount(for: number) == nil ? 10 : 1)
    }
    switch number {
    case TarwinCall.nodeLookup:
      // Traverse cannot be preflighted statically: whether the path descends
      // is content. The boundary enforces it per component; the handle's
      // type and the port are still proved before any user memory is read.
      let requestedRights = unsafe words[3]
      guard Self.namespaceRightsValid(requestedRights, allowsSame: true) else {
        return Self.error(1)
      }
      if let failure = unsafe preflightResult(words[0], Self.nodeKind, 0, words[4]) { return failure }
      if let failure = unsafe pathChecked(words[1], words[2], singleComponent: false) { return failure }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.nodeList:
      if let failure = unsafe preflightResult(words[0], Self.nodeKind, 2048, words[4]) { return failure }
      guard unsafe words[3] <= UInt64(UInt32.max), unsafe words[3] == 0 || context.spanInRange(words[2], words[3])
      else { return Self.error(1) }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.nodeCreate:
      let requestedRights = unsafe words[5]
      guard unsafe words[3] <= 1, unsafe words[4] & ~3 == 0, unsafe words[4] != 3,
        Self.namespaceRightsValid(requestedRights, allowsSame: false)
      else {
        return Self.error(1)
      }
      if let failure = unsafe preflightResult(words[0], Self.nodeKind, 4096, words[6]) { return failure }
      if let failure = unsafe pathChecked(words[1], words[2], singleComponent: true) { return failure }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.nodeDelete:
      guard unsafe words[3] & ~3 == 0 else { return Self.error(1) }
      if let failure = unsafe preflightResult(words[0], Self.nodeKind, 8192, words[4]) { return failure }
      if let failure = unsafe pathChecked(words[1], words[2], singleComponent: true) { return failure }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.nodeRename:
      // Both directories are proved before user memory: Delete on the
      // source, Create on the destination.
      guard unsafe words[6] & ~3 == 0, unsafe words[6] != 3 else { return Self.error(1) }
      if let failure = unsafe preflightResult(words[0], Self.nodeKind, 8192, words[7]) { return failure }
      if let failure = unsafe preflightResult(words[3], Self.nodeKind, 4096, words[7]) { return failure }
      if let failure = unsafe pathChecked(words[1], words[2], singleComponent: true) { return failure }
      if let failure = unsafe pathChecked(words[4], words[5], singleComponent: true) { return failure }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.nodeInfo, TarwinCall.nodeDisplayPath:
      if let failure = unsafe preflightResult(words[0], Self.nodeKind, 256, words[3]) { return failure }
      guard unsafe words[2] <= UInt64(UInt32.max), unsafe words[2] == 0 || context.spanInRange(words[1], words[2])
      else { return Self.error(1) }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.nodeSetAttributes:
      // SetProperty | Write, per spec.
      if let failure = unsafe preflightResult(words[0], Self.nodeKind, 1024 + 8, words[2]) {
        return failure
      }
      guard unsafe context.spanInRange(words[1], 32) else { return Self.error(1) }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.sharedContainerOpen:
      // The id buffer names the container; the entitlement check is the
      // boundary's because it depends on the caller's entitlement set. A zero
      // handle with a zero kind preflights the completion port only.
      let requestedRights = unsafe words[2]
      guard Self.namespaceRightsValid(requestedRights, allowsSame: false) else {
        return Self.error(1)
      }
      if let failure = unsafe preflightResult(0, 0, 0, words[3]) { return failure }
      guard unsafe words[1] != 0, unsafe words[1] <= 4096,
        unsafe context.spanInRange(words[0], words[1])
      else { return Self.error(1) }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.fileOpen:
      // OpenMode bits 0-5, with at least one access bit 0-3; rights derive
      // from the mode: Read mode needs Read, Write/Append/Truncate need Write.
      guard unsafe words[1] & ~0x3F == 0, unsafe words[1] & 0xF != 0 else { return Self.error(1) }
      var need: UInt64 = 0
      if unsafe words[1] & 1 != 0 { need |= 4 }
      if unsafe words[1] & 0xE != 0 { need |= 8 }
      if let failure = unsafe preflightResult(words[0], Self.nodeKind, need, words[2]) { return failure }
      return unsafe Self.map(context.forward(number: number, words: words))
    case TarwinCall.nodeWatch:
      // WatchMask bits 0-4 and 8, with at least one event class in bits 0-4.
      // Whether Recursive's Traverse or the Enumerate/Read requirement applies
      // is type-dependent and so the boundary's; the object type is still proved here.
      guard unsafe words[1] & ~0x11F == 0, unsafe words[1] & 0x1F != 0 else { return Self.error(1) }
      if let failure = unsafe preflightResult(words[0], Self.nodeKind, 0, 0) { return failure }
      let (outcome, handle) = unsafe context.watch(node: words[0], mask: words[1])
      if let outcome { return Self.map(outcome) }
      return CallResult(first: handle)
    default:
      // Watch.read: synchronous non-blocking drain into validated memory.
      if let failure = unsafe preflightResult(words[0], Self.watchKind, 4, 0) { return failure }
      guard unsafe words[2] <= UInt64(UInt32.max), unsafe words[2] == 0 || context.spanInRange(words[1], words[2])
      else { return Self.error(1) }
      let (outcome, size) = unsafe context.watchRead(watch: words[0], out: words[1], outBytes: words[2])
      if let outcome { return Self.map(outcome) }
      return CallResult(first: size)
    }
  }
}
