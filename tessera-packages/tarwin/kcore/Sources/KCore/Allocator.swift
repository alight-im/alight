/// Execution context selected by kernel allocation flags. AnyContext
/// allocation never sleeps and fails immediately when no memory is available.
public enum KernelAllocationContext: UInt8, Equatable, Sendable {
  case sleepable = 0
  case anyContext = 1
}

/// Validated scalar parts of a kernel allocation. The Embedded Swift type
/// identity and exact object layout stay with the compiler and allocator
/// implementation.
public struct KernelAllocationRequest {
  public let size: UInt64
  public let alignment: UInt64
  public let type: UInt64
  public let context: KernelAllocationContext

  @_semantics("tarwin.context.any")
  public init?(size: UInt64, alignment: UInt64, type: UInt64, context: KernelAllocationContext) {
    guard size != 0, type != 0, isPowerOfTwo(alignment) else { return nil }
    self.size = size
    self.alignment = alignment
    self.type = type
    self.context = context
  }
}

/// The allocator entry-point contract of Tarwin §14.1. The implementation
/// lives in tarwin-mm; kcore defines the exact vocabulary so no kernel
/// subsystem creates a private allocation interface. Returned pointers are
/// zero-filled, type-isolated allocations and remain owned by the allocator
/// implementation until `free` or the final reference release destroys them.
///
/// `type` is the compile-time identity of the allocated Swift type. `flags`
/// is not caller-controlled data beyond the two §14.5 execution contexts:
/// `sleepable` may wait for reclamation, while `anyContext` is legal with
/// interrupts disabled or spinlocks held and must fail rather than sleep.
public protocol KernelAllocator: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func allocate(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer?

  @_semantics("tarwin.context.any")
  mutating func allocateCounted(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer?

  @_semantics("tarwin.context.any")
  mutating func allocateUnique(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer?

  @_semantics("tarwin.context.any")
  mutating func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer?

  /// Raw free, and destruction of unique and counted objects whose lifetime
  /// has already reached its end through the reference operations below.
  @_semantics("tarwin.context.any")
  mutating func free(_ pointer: UnsafeMutableRawPointer)

  @_semantics("tarwin.context.any")
  mutating func retain(_ pointer: UnsafeMutableRawPointer)
  @_semantics("tarwin.context.any")
  mutating func release(_ pointer: UnsafeMutableRawPointer)

  /// Create, load and release a weak-reference token. `weakLoad` either
  /// resurrects a strong reference to a still-live object or returns nil;
  /// the token itself is released only through `weakRelease`.
  @_semantics("tarwin.context.any")
  mutating func weakNew(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
  @_semantics("tarwin.context.any")
  mutating func weakLoad(_ token: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
  @_semantics("tarwin.context.any")
  mutating func weakRelease(_ token: UnsafeMutableRawPointer)
}

extension KernelAllocator {
  /// Request-object spelling used by fixed-size kernel collections. It is a
  /// forwarding convenience, not a second allocation contract: implementations
  /// only write the §14.1 entry points above.
  // Invariant: Forwards the caller's request unchanged to the allocator's own
  // requirement. Nothing is dereferenced here; the returned pointer is the
  // allocator's to vouch for.
  @_semantics("tarwin.context.any")
  public mutating func allocate(_ request: KernelAllocationRequest) -> UnsafeMutableRawPointer? {
    unsafe allocate(
      size: request.size, alignment: request.alignment, type: request.type,
      flags: request.context)
  }

  // Invariant: Forwards the caller's request unchanged to the allocator's own
  // requirement. Nothing is dereferenced here; the returned pointer is the
  // allocator's to vouch for.
  @_semantics("tarwin.context.any")
  public mutating func allocateCounted(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer
  ) -> UnsafeMutableRawPointer? {
    unsafe allocateCounted(
      size: request.size, alignment: request.alignment, descriptor: descriptor,
      type: request.type, flags: request.context)
  }

  // Invariant: Forwards the caller's request unchanged to the allocator's own
  // requirement. Nothing is dereferenced here; the returned pointer is the
  // allocator's to vouch for.
  @_semantics("tarwin.context.any")
  public mutating func allocateUnique(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer
  ) -> UnsafeMutableRawPointer? {
    unsafe allocateUnique(
      size: request.size, alignment: request.alignment, descriptor: descriptor,
      type: request.type, flags: request.context)
  }
}
