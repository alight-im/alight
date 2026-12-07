/// Entropy boundary for the random handle-table salt of Tarwin §9.3.
///
/// The object layer does not own the kernel random-number generator and must
/// never invent a weaker substitute. A composition implements this source with
/// its cryptographic entropy object; each process creation must draw a fresh
/// word. Passing a process counter or other predictable sequence through this
/// interface is a composition error: the type exists so audit and composition
/// review have one exact boundary at which that mistake is visible.
public protocol HandleSaltEntropySource {
  /// Return one fresh, unpredictable 64-bit entropy word, or nil when the
  /// composition's cryptographic randomness is not yet available. Implementations
  /// must not block in the object layer's any-context callers and must never
  /// substitute a counter, process identifier, time value or other predictable
  /// bit pattern for missing entropy: process creation fails closed instead.
  @_semantics("tarwin.context.any")
  mutating func nextHandleSaltEntropy() -> UInt64?
}

/// Process handle-namespace construction helpers. The salt is exactly eight
/// bits because that is the width the public handle layout carries. Taking the
/// low bits of a fresh uniform entropy word is unbiased; widening, hashing or
/// mixing with process identity would add no unpredictability and would make
/// the boundary less exact.
public enum HandleNamespaceRandomness {
  /// Draw and encode the salt for one new process table. Every valid process
  /// creation consumes fresh entropy independently of its koid or creation
  /// order; identical entropy input reproduces the same byte only because the
  /// input is the same, which is why production entropy must never be a
  /// counter. Nil is fail-closed evidence that cryptographic randomness is not
  /// available, never a request to invent a predictable replacement.
  @_semantics("tarwin.context.any")
  public static func drawSalt<Source: HandleSaltEntropySource>(from source: inout Source) -> UInt8? {
    guard let entropy = source.nextHandleSaltEntropy() else { return nil }
    return UInt8(truncatingIfNeeded: entropy)
  }

  /// Construct one process handle table after proving its storage shape. The
  /// entropy draw is part of successful creation rather than a pre-loop that
  /// can consume entropy for storage the process never receives. Storage
  /// refusal consumes no entropy, and entropy refusal constructs no table.
  // Invariant: `storage` is the pinned handle-cell backing promised to the
  // returned table; malformed storage is only inspected for count here and is
  // fully validated by `HandleTable.init`.
  @_semantics("tarwin.context.any")
  public static func makeTable<Source: HandleSaltEntropySource>(
    storage: UnsafeMutableBufferPointer<HandleCell>, entropy: inout Source
  ) -> HandleTable? {
    guard storage.count > 0, storage.count <= Int(HandleLayout.maximumSlots),
      unsafe storage.baseAddress != nil,
      let salt = drawSalt(from: &entropy)
    else { return nil }
    return unsafe HandleTable(storage: storage, salt: salt)
  }
}

/// The immutable userspace-visible description of one live handle. This is
/// object metadata copied under the table read epoch; it is not a capability
/// and does not keep the object alive after the epoch ends.
public struct ObjectHandleInfo: Equatable, Sendable {
  public static let wireByteCount = 32

  public let kind: UInt32
  public let rights: UInt64
  public let objectID: UInt64

  @_semantics("tarwin.context.any")
  public init(kind: UInt32, rights: UInt64, objectID: UInt64) {
    self.kind = kind
    self.rights = rights
    self.objectID = objectID
  }

  // Invariant: `prepare` checked that `output` holds the whole record, and
  // every store is at a constant offset inside it.
  @_semantics("tarwin.context.any")
  private static func put32(_ output: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt32) {
    for i in 0..<4 { unsafe output[offset + i] = UInt8(truncatingIfNeeded: value >> UInt32(i * 8)) }
  }

  // Invariant: `writeWire` checked that `output` holds the whole record, and
  // every store is at a constant offset inside it.
  @_semantics("tarwin.context.any")
  private static func put64(_ output: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt64) {
    for i in 0..<8 { unsafe output[offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8)) }
  }

  /// Serialize the exact 32-byte `HandleInfo` record of LibTessera §3.5.
  /// Reserved bytes are explicitly zero and bytes after the required record in
  /// a larger caller buffer are never touched. A short buffer receives no
  /// partial publication.
  // Invariant: `output` is the caller's writable byte buffer, written only
  // below the fixed record size after the size check succeeds.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func writeWire(into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard output.count >= Self.wireByteCount, unsafe output.baseAddress != nil else { return false }
    for i in 0..<Self.wireByteCount { unsafe output[i] = 0 }
    unsafe Self.put32(output, 0, kind)
    unsafe Self.put64(output, 8, rights)
    unsafe Self.put64(output, 16, objectID)
    return true
  }
}

/// Result of inspecting one local handle name. A stale, zero, wrong-salt or
/// out-of-range name is exactly `InvalidHandle`; a live publication yields a
/// copied metadata record whose lifetime is independent of the object.
public enum HandleInfoLookup: Equatable {
  case invalidHandle
  case found(ObjectHandleInfo)
}
