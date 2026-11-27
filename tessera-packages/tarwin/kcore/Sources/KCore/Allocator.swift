/// Execution context selected by TIR heap flags. AnyContext allocation never
/// sleeps and fails immediately when no memory is available.
public enum KernelAllocationContext {
  case anyContext
  case sleepable
}

/// Validated scalar parts of a kernel allocation. The TIR typeid and exact
/// object layout stay with the compiler and allocator implementation.
public struct KernelAllocationRequest {
  public let size: UInt64
  public let alignment: UInt64
  public let type: UInt64
  public let context: KernelAllocationContext

  public init?(size: UInt64, alignment: UInt64, type: UInt64, context: KernelAllocationContext) {
    guard size != 0, type != 0, isPowerOfTwo(alignment) else { return nil }
    self.size = size
    self.alignment = alignment
    self.type = type
    self.context = context
  }
}

/// The allocator interface consumed by TIR kernel-profile lowering. The
/// implementation lives in tarwin-mm; kcore defines the contract so no kernel
/// subsystem creates a private allocation vocabulary. Returned pointers are
/// zero-filled, type-isolated allocations and remain owned by the allocator
/// protocol implementation until free.
public protocol KernelAllocator {
  mutating func allocate(_ request: KernelAllocationRequest) -> UnsafeMutableRawPointer?
  mutating func allocateCounted(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer
  ) -> UnsafeMutableRawPointer?
  mutating func allocateUnique(
    _ request: KernelAllocationRequest, descriptor: UnsafeRawPointer
  ) -> UnsafeMutableRawPointer?
  mutating func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64
  ) -> UnsafeMutableRawPointer?
  mutating func free(_ pointer: UnsafeMutableRawPointer)
  mutating func retain(_ pointer: UnsafeMutableRawPointer)
  mutating func release(_ pointer: UnsafeMutableRawPointer)
  mutating func weakNew(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
  mutating func weakLoad(_ token: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
  mutating func weakRelease(_ token: UnsafeMutableRawPointer)
}
