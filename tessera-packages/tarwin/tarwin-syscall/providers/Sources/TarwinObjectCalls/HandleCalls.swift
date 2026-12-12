import TarwinABI
import TarwinObject
import TarwinSyscall

public protocol HandleRetirement {
  /// Enqueue final destruction; do not free storage until its epoch drains.
  @_semantics("tarwin.context.any")
  mutating func retire(_ header: UnsafePointer<ObjectHeader>)
  /// Arrange cancellation for this removed name, even when duplicates exist.
  @_semantics("tarwin.context.any")
  mutating func invalidate(_ name: UInt64)
  /// Propagate an atomic replacement: operations whose rights were withdrawn
  /// are cancelled through the old generation, while surviving operations
  /// remain owned by the replacement generation.
  @_semantics("tarwin.context.any")
  mutating func replaced(_ publication: HandleReplacementPublication)
  /// Called exactly once when the final closeable handle to an object leaves
  /// every table and in-transit transfer. The identity is a value copied before
  /// the close dropped its object reference, so implementations never have to
  /// dereference potentially retired storage. This one transition drives every
  /// handle-owned lifecycle: job kill-on-close policy and object-specific peer
  /// closure such as EventPair's PEER_CLOSED publication.
  mutating func lastHandleClosed(koid: UInt64, kind: UInt32)
}

extension HandleRetirement {
  /// A composition that has no selective operation evidence withdraws the
  /// invalidated generation as one unit. Implementations that distinguish
  /// rights-dependent operations override this edge with exact migration.
  @_semantics("tarwin.context.any")
  public mutating func replaced(_ publication: HandleReplacementPublication) {
    invalidate(publication.oldName)
  }
}

public protocol HandleCallContext {
  associatedtype Retirement: HandleRetirement
  var userRange: Range<UInt64> { get }
  /// Must resolve user faults and enforce user permissions. No table lock is held.
  mutating func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool
  /// Fault-recoverable unprivileged byte output. HandleInfo is a byte-granular
  /// user buffer: the destination need not be eight-byte aligned. There is no
  /// whole-word fallback: every composition must implement Tarwin §10.3's
  /// user-permission-checked copy primitive directly.
  mutating func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool
  mutating func withWriter<R>(_ body: (inout HandleTable, inout Retirement) -> R) -> R
  /// Hold the current process table's read epoch across body.
  mutating func withRead<R>(_ body: (HandleReadView, inout Retirement) -> R) -> R
}

public struct HandleCalls<C: HandleCallContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for n: UInt64) -> UInt32? {
    switch n {
    case TarwinCall.handleClose: return 1
    case TarwinCall.handleCloseMany, TarwinCall.handleDuplicate, TarwinCall.handleReplace,
      TarwinCall.handleInfo:
      return 2
    default: return nil
    }
  }
  // Invariant: Buffers are kernel scratch, sliced only inside the size they
  // were made with; a user address is never turned into a pointer and goes to
  // the context's fault-recoverable copy.
  public mutating func copyUserWords(
    from address: UInt64, into dest: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    return unsafe context.readWords(from: address, into: dest)
  }
  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: An object header comes from a pinned handle, a held grant or a
  // fresh mint and is alive for the whole use.
  private mutating func close(_ name: UInt64) -> Bool {
    context.withWriter { table, lifecycle in
      let outcome = unsafe table.closeDetailed(
        name,
        invalidate: { lifecycle.invalidate($0) },
        retire: { unsafe lifecycle.retire($0) })
      guard outcome.closed else { return false }
      if outcome.lastHandle {
        lifecycle.lastHandleClosed(koid: outcome.koid, kind: outcome.kind)
      }
      return true
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. An object header comes from
  // a pinned handle, a held grant or a fresh mint and is alive for the whole
  // use. Buffers are kernel scratch, sliced only inside the size they were made
  // with; a user address is never turned into a pointer and goes to the
  // context's fault-recoverable copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }
    let name = unsafe words[0]
    switch number {
    case TarwinCall.handleClose:
      return close(name) ? CallResult() : Self.error(2)
    case TarwinCall.handleCloseMany:
      let count = unsafe words[1]
      let r = context.userRange
      if count == 0 { return CallResult() }
      guard count <= UInt64(UInt32.max),
        syscallTailInRange(name, count * 8, r.lowerBound, r.upperBound)
      else { return Self.error(1) }
      var chunk: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (
        0, 0, 0, 0, 0, 0, 0, 0
      )
      return withUnsafeMutableBytes(of: &chunk) { raw in
        let storage = unsafe raw.bindMemory(to: UInt64.self)
        var done: UInt64 = 0
        var valid = true
        while done < count {
          let n = min(storage.count, Int(count - done))
          let batch = unsafe UnsafeMutableBufferPointer(rebasing: storage[..<n])
          guard unsafe context.readWords(from: name + done * 8, into: batch) else { return Self.error(1) }
          for unsafe value in unsafe batch { if !close(value) { valid = false } }
          done += UInt64(n)
        }
        return valid ? CallResult() : Self.error(2)
      }
    case TarwinCall.handleDuplicate, TarwinCall.handleReplace:
      let duplicate = number == TarwinCall.handleDuplicate
      let rights = unsafe words[1]
      // The all-ones same-rights sentinel exists only for duplication. Every
      // other request is a rights mask, so bits outside the object model are
      // malformed wire input rather than capability evidence. Reduction and
      // duplication authority remain the table's AccessDenied decision below.
      if rights == UInt64.max {
        guard duplicate else { return Self.error(1) }
      } else {
        guard rights & ~TarwinRights.validMask == 0 else { return Self.error(1) }
      }
      return context.withWriter { table, lifecycle in
        var publication: HandleReplacementPublication?
        switch unsafe table.derive(
          name, rights: rights, duplicate: duplicate,
          replacementPublished: { publication = $0 })
        {
        case .invalidHandle: return Self.error(2)
        case .accessDenied: return Self.error(4)
        case .limit: return Self.error(33)
        case .installed(let result):
          if !duplicate {
            guard let publication else {
              preconditionFailure("successful replacement did not publish exact evidence")
            }
            lifecycle.replaced(publication)
          }
          return CallResult(first: result)
        }
      }
    default:
      let address = unsafe words[1]
      let r = context.userRange
      guard userBufferInRange(address, 32, r.lowerBound, r.upperBound) else {
        return Self.error(1)
      }
      let info = context.withRead { view, lifecycle -> (kind: UInt64, rights: UInt64, koid: UInt64)? in
        guard case .found(let g) = view.pinWithinEpoch(name, kind: 0, need: 0) else { return nil }
        let result = unsafe (UInt64(g.header.pointee.kind), g.rights, g.header.pointee.koid)
        unsafe g.drop { unsafe lifecycle.retire($0) }
        return result
      }
      guard let info else { return Self.error(2) }
      // Serialize the four ABI words explicitly. In particular word zero is
      // type u32 @0 plus reserved u32 @4; never rely on Swift tuple layout.
      var wire = InlineArray<4, UInt64>(repeating: 0)
      wire[0] = info.kind
      wire[1] = info.rights
      wire[2] = info.koid
      wire[3] = 0
      return withUnsafeBytes(of: &wire) { bytes in
        unsafe context.writeBytes(to: address, from: bytes) ? CallResult() : Self.error(1)
      }
    }
  }
}
