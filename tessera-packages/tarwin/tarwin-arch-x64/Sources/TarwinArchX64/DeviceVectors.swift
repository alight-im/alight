/// Device-vector allocation for x64 interrupt composition (Tarwin §18.2).
///
/// x64 vectors are a small architectural space shared by exceptions, device
/// interrupts, kernel IPIs and the local APIC's spurious interrupt. Tarwin's
/// split is fixed: device vectors live below `X64KernelIPI.firstVector`, the
/// two fixed kernel IPIs occupy the top class and the spurious vector is
/// placed above them. Until now that split existed only as a comment every
/// composition had to reimplement. This file is the architecture-owned exact
/// allocator for the device part of the space.
///
/// The allocator is fixed storage and allocation-free. It does not know lease
/// identities, CPU placement, IOAPIC pins or VT-d table positions; those are
/// composition facts. It guarantees the architecture invariants those
/// compositions must not drift on: device vectors never collide with the
/// kernel IPI class, every allocation is a contiguous run, multi-message MSI
/// runs preserve the aligned power-of-two shape direct MSI requires, a failed
/// allocation changes nothing, and a vector becomes reusable only after the
/// exact run that owned it is released.

/// The x64 vector-space split Tarwin interrupt composition must preserve.
public enum X64DeviceVectorSpace {
  /// The first vector after the architectural exception range.
  public static let firstVector: UInt8 = 32
  /// Number of vectors available to devices: 32 through 251 inclusive. The
  /// kernel's fixed IPIs start at 252 (`X64KernelIPI.firstVector`).
  public static let count: UInt32 = UInt32(X64KernelIPI.firstVector) - UInt32(firstVector)
  /// The first vector after the two fixed IPI vectors. A spurious vector must
  /// be here or above; 252 and 253 are remote-call and reschedule IPIs.
  public static let firstSpuriousVector: UInt8 = X64KernelIPI.firstVector + 2

  @_semantics("tarwin.context.any")
  public static func validDeviceVector(_ vector: UInt8) -> Bool {
    vector >= firstVector && vector < X64KernelIPI.firstVector
  }

  @_semantics("tarwin.context.any")
  public static func validSpuriousVector(_ vector: UInt8) -> Bool {
    vector >= firstSpuriousVector
  }
}

/// One contiguous owned run of x64 device vectors.
public struct X64DeviceVectorRun: Equatable, Sendable {
  public let firstVector: UInt8
  public let count: UInt32

  @_semantics("tarwin.context.any")
  public init?(firstVector: UInt8, count: UInt32) {
    guard count != 0, count <= X64DeviceVectorSpace.count,
      X64DeviceVectorSpace.validDeviceVector(firstVector),
      UInt32(firstVector) - UInt32(X64DeviceVectorSpace.firstVector)
        <= X64DeviceVectorSpace.count - count
    else { return nil }
    self.firstVector = firstVector
    self.count = count
  }

  /// One-past-end in architectural vector numbering. This can be 252, the
  /// first kernel-IPI vector, without itself being a device vector.
  @_semantics("tarwin.context.any")
  public var endVectorExclusive: UInt32 { UInt32(firstVector) + count }

  @_semantics("tarwin.context.any")
  public func contains(_ vector: UInt8) -> Bool {
    UInt32(vector) >= UInt32(firstVector) && UInt32(vector) < endVectorExclusive
  }
}

/// Exact allocator for the 220 x64 device vectors. Allocation order is the
/// lowest suitable run, so behavior is deterministic and independent of the
/// caller's enumeration order. A run is deliberately not owner-tagged here:
/// the lease table already owns object identity and epoch evidence, while
/// this type owns only vector-set mechanics. Releasing anything but the exact
/// previously allocated run refuses before mutation.
public struct X64DeviceVectorAllocator: Sendable {
  // 220 device vectors fit in four 64-bit words. Bit zero of word zero is
  // architectural vector 32. Separate start/end boundary bitmaps preserve
  // lease run identity: an allocated bitmap alone cannot distinguish one run
  // of four from two adjacent runs of two.
  private var words = InlineArray<4, UInt64>(repeating: 0)
  private var starts = InlineArray<4, UInt64>(repeating: 0)
  private var ends = InlineArray<4, UInt64>(repeating: 0)
  public private(set) var allocatedCount: UInt32 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  private static func wordAndBit(position: UInt32) -> (word: Int, mask: UInt64) {
    (Int(position >> 6), UInt64(1) << UInt64(position & 63))
  }

  @_semantics("tarwin.context.any")
  private static func bit(_ bitmap: borrowing InlineArray<4, UInt64>, _ position: UInt32) -> Bool {
    let location = wordAndBit(position: position)
    return bitmap[location.word] & location.mask != 0
  }

  @_semantics("tarwin.context.any")
  private static func setBit(
    _ bitmap: inout InlineArray<4, UInt64>, _ position: UInt32, allocated: Bool
  ) {
    let location = wordAndBit(position: position)
    if allocated {
      bitmap[location.word] |= location.mask
    } else {
      bitmap[location.word] &= ~location.mask
    }
  }

  @_semantics("tarwin.context.any")
  private func bit(_ position: UInt32) -> Bool { Self.bit(words, position) }

  @_semantics("tarwin.context.any")
  private mutating func set(_ position: UInt32, allocated: Bool) {
    Self.setBit(&words, position, allocated: allocated)
  }

  /// Whether one architectural device vector is currently allocated. A
  /// vector outside the device space is simply not allocatable and answers
  /// false; use `X64DeviceVectorSpace.validDeviceVector` for admission.
  @_semantics("tarwin.context.any")
  public func isAllocated(_ vector: UInt8) -> Bool {
    guard X64DeviceVectorSpace.validDeviceVector(vector) else { return false }
    return bit(UInt32(vector) - UInt32(X64DeviceVectorSpace.firstVector))
  }

  /// Allocate the lowest contiguous run of `count` device vectors. A failed
  /// allocation changes no bit. `alignment` is an architectural requirement
  /// of the consumer, not a performance hint: one means unaligned, otherwise
  /// it must be a nonzero power of two no larger than `count` and the first
  /// architectural vector number is a multiple of it.
  @_semantics("tarwin.context.any")
  public mutating func allocate(count: UInt32, alignment: UInt32 = 1) -> X64DeviceVectorRun? {
    guard count != 0, count <= X64DeviceVectorSpace.count,
      count <= X64DeviceVectorSpace.count - allocatedCount,
      alignment != 0, alignment <= count, alignment & (alignment - 1) == 0
    else { return nil }

    let first = UInt32(X64DeviceVectorSpace.firstVector)
    let lastStart = X64DeviceVectorSpace.count - count
    var start: UInt32 = 0
    while start <= lastStart {
      let vector = first + start
      if alignment > 1, vector & (alignment - 1) != 0 {
        start += alignment - (vector & (alignment - 1))
        continue
      }
      var offset: UInt32 = 0
      while offset < count, !bit(start + offset) { offset += 1 }
      if offset == count {
        guard let run = X64DeviceVectorRun(
          firstVector: UInt8(first + start), count: count)
        else { return nil }
        var mark: UInt32 = 0
        while mark < count {
          set(start + mark, allocated: true)
          mark += 1
        }
        Self.setBit(&starts, start, allocated: true)
        Self.setBit(&ends, start + count - 1, allocated: true)
        allocatedCount += count
        return run
      }
      start += offset + 1
    }
    return nil
  }

  /// Allocate the run for one multiple-message MSI capability. The count is
  /// architectural: nonzero, a power of two and at most the MSI limit of 32.
  /// The run is also aligned to the count. Interrupt remapping does not need
  /// vector alignment because each table entry carries its own vector, but
  /// keeping the stricter direct-MSI shape means one allocation never becomes
  /// unusable when a composition programs a compatibility-format route.
  @_semantics("tarwin.context.any")
  public mutating func allocateMSI(messageCount: UInt32) -> X64DeviceVectorRun? {
    guard messageCount != 0, messageCount <= 32,
      messageCount & (messageCount - 1) == 0
    else { return nil }
    return allocate(count: messageCount, alignment: messageCount)
  }

  /// Release exactly one previously allocated run. False means at least one
  /// vector was already free or the supplied shape is not one live allocation
  /// run; in either case no bit changes. Composition calls this only after
  /// lease teardown
  /// has quiesced every interrupt of the run, so reuse can never retarget a
  /// still-pending device interrupt through this allocator's state alone.
  @_semantics("tarwin.context.any")
  public mutating func release(_ run: X64DeviceVectorRun) -> Bool {
    let first = UInt32(X64DeviceVectorSpace.firstVector)
    let start = UInt32(run.firstVector) - first
    let end = start + run.count - 1
    guard Self.bit(starts, start), Self.bit(ends, end) else { return false }
    var offset: UInt32 = 0
    while offset < run.count {
      guard bit(start + offset) else { return false }
      if offset != 0, Self.bit(starts, start + offset) { return false }
      if offset != run.count - 1, Self.bit(ends, start + offset) { return false }
      offset += 1
    }
    offset = 0
    while offset < run.count {
      set(start + offset, allocated: false)
      offset += 1
    }
    Self.setBit(&starts, start, allocated: false)
    Self.setBit(&ends, end, allocated: false)
    allocatedCount -= run.count
    return true
  }
}
