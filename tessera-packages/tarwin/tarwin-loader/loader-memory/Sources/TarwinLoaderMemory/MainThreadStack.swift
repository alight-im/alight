import TarwinMM

// The initial user thread's descending stack (Tarwin.md section 11.2 step 1
// and the first-entry contract of the three architecture ports). Unlike a
// `Thread.spawn` region this stack is made before the process or its main
// thread exists: the loader/process creator owns the object and mapping until
// process teardown, and the thread-control block is the separate static-TLS
// area made by `ProcessMainThreadArea`.
//
// The occupied layout is exact: a minimum 64 KiB inaccessible guard below the
// stack, then the whole requested stack rounded up to the machine's pages.
// The guard is collision-checked address-space occupancy, never an accessible
// mapping. There is no guard above the stack because the first frame begins
// at its upper bound and the architecture's first-entry validation treats the
// interval `[base, upperBound)` as the committed descending stack.

/// The memory of a process's initial user stack. Pinned with the process and
/// used under the same exclusion as its address space.
public struct ProcessThreadStack {
  var object: MemoryObjectHandle?
  var base: UInt64 = 0
  var bytes: UInt64 = 0
  var guardBytes: UInt64 = 0
  public init() {}

  /// Whether the stack exists.
  public var isMade: Bool { object != nil }
  /// The accessible descending-stack extent. The initial stack pointer is
  /// `range.upperBound`; nothing writes a frame here before user entry.
  public var range: Range<UInt64> { base..<(base + bytes) }
  /// The inaccessible extent immediately below the accessible stack.
  public var guardRange: Range<UInt64> { (base - guardBytes)..<base }
}

public enum ProcessThreadStackResult: Equatable {
  /// The stack is mapped at its requested base.
  case made
  /// The process already has its initial stack.
  case alreadyMade
  /// The requested or default size cannot be represented as nonzero whole
  /// pages, the base is misaligned, the guarded extent cannot be represented
  /// in the address space, or startup composition cannot prove the pinned
  /// stack record separate from the other memory it mutates.
  case layoutRefused
  /// No anonymous object or frame for the stack.
  case outOfMemory
  /// The requested occupied extent is already occupied, reserved or outside
  /// the user range. No object remains.
  case mapFailed
}

public enum ProcessMainThreadStack {
  /// Tarwin's minimum inaccessible bytes below the first user stack.
  public static var minimumGuardBytes: UInt64 { 64 * 1024 }

  /// Round `requested` up to nonzero whole pages, substituting
  /// `defaultBytes` when it is zero. This is the process-creation form of
  /// the same size rule `Thread.spawn` uses; process creation has no guard
  /// option, so the guard is always the architectural minimum rounded to
  /// whole pages.
  public static func geometry(
    requestedBytes: UInt64, defaultBytes: UInt64, pageSize: UInt64
  ) -> (stackBytes: UInt64, guardBytes: UInt64)? {
    guard pageSize != 0, pageSize & (pageSize - 1) == 0 else { return nil }
    func rounded(_ value: UInt64) -> UInt64? {
      guard value <= UInt64.max - (pageSize - 1) else { return nil }
      return (value + pageSize - 1) & ~(pageSize - 1)
    }
    guard let stack = rounded(requestedBytes == 0 ? defaultBytes : requestedBytes), stack != 0,
      let guardBytes = rounded(minimumGuardBytes), guardBytes != 0
    else { return nil }
    return (stack, guardBytes)
  }

  /// Make and map the process's initial descending stack at `base`, the
  /// first accessible byte. The caller draws `base` under the same
  /// section 13.9 placement ownership as the image and thread-control area:
  /// `guardBytes` bytes below `base` through `base + stackBytes` must be
  /// free user address space. The object is anonymous zero-filled memory,
  /// mapped read-write, never executable. It is created and mapped before
  /// the process can run, so no partial user-visible initialization state
  /// exists.
  ///
  /// `stack` is the process's pinned record and must be unmade. On every
  /// failure no mapping or object is left behind. On success `stack.range`
  /// is the exact interval the architecture initial-state validator must
  /// receive; passing any other interval would detach the entry evidence
  /// from the mapping actually created.
  public static func make(
    requestedBytes: UInt64, defaultBytes: UInt64,
    space: UnsafePointer<UserAddressSpace>, base: UInt64,
    objects: UnsafePointer<MemoryObjectSpace>, stack: UnsafeMutablePointer<ProcessThreadStack>
  ) -> ProcessThreadStackResult {
    guard stack.pointee.object == nil else { return .alreadyMade }
    let pageSize = UInt64(objects.pointee.pageSize)
    guard pageSize == space.pointee.pageSize,
      let geometry = geometry(
        requestedBytes: requestedBytes, defaultBytes: defaultBytes, pageSize: pageSize),
      base % pageSize == 0, base >= geometry.guardBytes,
      geometry.stackBytes / pageSize <= UInt64(Int.max),
      base <= UInt64.max - geometry.stackBytes
    else { return .layoutRefused }

    guard let object = objects.pointee.create(
      kind: .anonymous, pages: Int(geometry.stackBytes / pageSize))
    else { return .outOfMemory }
    func fail(_ result: ProcessThreadStackResult) -> ProcessThreadStackResult {
      _ = objects.pointee.destroy(object)
      return result
    }

    let mapped = space.pointee.map(
      space: objects.pointee, object: object, objectOffset: 0, size: geometry.stackBytes,
      fixedBase: nil, dynamicBase: base, protection: .readWrite, writeRight: true,
      executeRight: false, guardBefore: geometry.guardBytes, guardAfter: 0)
    guard mapped == base else {
      if let mapped { _ = space.pointee.unmapRange(base: mapped, size: geometry.stackBytes) }
      return fail(.mapFailed)
    }
    objects.pointee.noteMapping(object)
    stack.pointee.object = object
    stack.pointee.base = base
    stack.pointee.bytes = geometry.stackBytes
    stack.pointee.guardBytes = geometry.guardBytes
    return .made
  }

  /// The process was not made, or has ended: unmap and destroy its initial
  /// stack. True when no stack object remains afterwards. The exact object and
  /// extent startup published must still be the live mapping: an empty interval
  /// is not withdrawal evidence, so the operation then answers false and keeps
  /// the pinned record for retry. Translation revocation and object destruction
  /// go through the same image-data machine boundary as process image data, so
  /// a hosted or machine-specific memory owner cannot keep a writable alias
  /// after the mapping is gone.
  public static func discard<Machine: ImageDataMachine>(
    space: UnsafePointer<UserAddressSpace>, stack: UnsafeMutablePointer<ProcessThreadStack>,
    machine: inout Machine
  ) -> Bool {
    guard let object = stack.pointee.object else { return true }
    // `unmapRange` is idempotent over an empty interval. Teardown needs the
    // stronger ownership fact that the exact object mapping startup published
    // is still there to withdraw; otherwise the pinned record must survive
    // as explicit partial-teardown evidence.
    guard let mapping = space.pointee.queryMapping(stack.pointee.base),
      mapping.base == stack.pointee.base, mapping.size == stack.pointee.bytes,
      mapping.object == object, mapping.objectOffset == 0,
      space.pointee.unmapRange(base: stack.pointee.base, size: stack.pointee.bytes)
    else { return false }
    machine.revokeTranslations(space: space, base: stack.pointee.base, size: stack.pointee.bytes)
    machine.destroyDataObject(object)
    stack.pointee = ProcessThreadStack()
    return true
  }
}
