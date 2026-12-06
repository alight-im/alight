import LibTesseraTarwin
import Synchronization
import TarwinABI

// Thread creation, end to end (LibTessera.md section 7.1, Tarwin.md section
// 11.3, TVISA.md section 19). The kernel only creates a suspended thread on
// a stack and a thread control block it is handed; LibTessera allocates the
// stack with its guard, lays out and fills thread-local storage, writes the
// thread control block, starts the thread, and reclaims all of it once the
// thread has terminated.

/// Which side of the thread pointer the static TLS blocks lie on (TVISA.md
/// section 19.2).
public enum ThreadPointerSide: Sendable {
  /// aarch64 and rv64: blocks above the thread control block.
  case blocksAbove
  /// x64: blocks below the thread control block.
  case blocksBelow

  /// The side the instruction set being compiled uses (TVISA.md section
  /// 19.2). This is architecture fact, never a runtime choice.
  public static var native: ThreadPointerSide {
    #if arch(x86_64)
      return .blocksBelow
    #else
      return .blocksAbove
    #endif
  }
}

/// One loaded image's TLS template, in load order (the executable first).
public struct TLSImage: Sendable {
  /// Address of the initialised bytes; ignored when there are none.
  public var template: UInt64
  /// Bytes copied from the template; the rest of the block is zero.
  public var initializedBytes: UInt64
  public var size: UInt64
  /// A power of two.
  public var alignment: UInt64
  public init(template: UInt64, initializedBytes: UInt64, size: UInt64, alignment: UInt64) {
    self.template = template
    self.initializedBytes = initializedBytes
    self.size = size
    self.alignment = alignment
  }
}

/// The 64-byte thread control block the thread pointer addresses.
public enum ThreadControlBlock {
  public static let byteCount: UInt64 = 64
  public static let alignment: UInt64 = 64
  public static let selfOffset = 0
  public static let stackProtectorOffset = 8
  public static let stackLimitOffset = 16
  public static let runtimeStateOffset = 24
  public static let libraryStateOffset = 32
  public static let shadowStackBaseOffset = 40
  // Bytes 48 through 63 remain the kernel-reserved zero words of TVISA
  // section 19. LibTessera's trace discovery facts live in ThreadRecord,
  // which the runtime-owned control-block state word already names.
}

/// Where every image's block sits relative to the thread pointer: the same
/// in every thread of the process.
public struct TLSLayout: Sendable {
  /// Room kept per thread for images loaded after process start.
  public static let surplusBytes: UInt64 = 64 * 1024

  public let side: ThreadPointerSide
  /// Bytes the area needs below the thread pointer.
  public let below: UInt64
  /// Bytes from the thread pointer up, the control block included.
  public let above: UInt64
  /// Alignment of the thread pointer.
  public let alignment: UInt64

  /// Nil when an image's block is malformed (alignment not a power of two,
  /// more initialised bytes than size) or the total overflows.
  public init?(side: ThreadPointerSide, images: UnsafeBufferPointer<TLSImage>) {
    var alignment = ThreadControlBlock.alignment
    var extent: UInt64 = side == .blocksAbove ? ThreadControlBlock.byteCount : 0
    for image in images {
      guard image.alignment != 0, image.alignment & (image.alignment - 1) == 0,
        image.initializedBytes <= image.size, image.alignment <= 1 << 30,
        image.initializedBytes == 0 || image.template != 0,
        let end = Self.place(image, after: extent, side: side)
      else { return nil }
      extent = end
      if image.alignment > alignment { alignment = image.alignment }
    }
    let (total, overflow) = extent.addingReportingOverflow(Self.surplusBytes)
    guard !overflow, total <= 1 << 40 else { return nil }
    self.side = side
    self.alignment = alignment
    switch side {
    case .blocksAbove:
      below = 0
      above = total
    case .blocksBelow:
      below = total
      above = ThreadControlBlock.byteCount
    }
  }

  /// The distance from the thread pointer to the far edge of `image`'s
  /// block when the previous blocks reach `extent` from it. Above the
  /// pointer a block starts at the next multiple of its alignment; below,
  /// it ends at the previous one. Both are `extent` rounded up, then the
  /// block.
  @inline(__always)
  static func place(_ image: TLSImage, after extent: UInt64, side: ThreadPointerSide) -> UInt64? {
    let mask = image.alignment - 1
    let (padded, o1) = extent.addingReportingOverflow(mask)
    guard !o1 else { return nil }
    let (end, o2) = (padded & ~mask).addingReportingOverflow(image.size)
    return o2 ? nil : end
  }

  /// Calls `body` with each image's index and its block's signed offset
  /// from the thread pointer.
  public func forEachBlock(
    _ images: UnsafeBufferPointer<TLSImage>, _ body: (Int, Int64) -> Void
  ) {
    var extent: UInt64 = side == .blocksAbove ? ThreadControlBlock.byteCount : 0
    for index in 0..<images.count {
      let image = images[index]
      guard let end = Self.place(image, after: extent, side: side) else { return }
      switch side {
      case .blocksAbove: body(index, Int64(end - image.size))
      case .blocksBelow: body(index, -Int64(end))
      }
      extent = end
    }
  }
}

/// LibTessera's per-thread state, addressed by the control block. It lives
/// in the thread's own mapping and carries what is needed to give that
/// mapping back once the thread has terminated.
public struct ThreadRecord {
  /// Link in the list of exited threads awaiting reclamation.
  var next: UInt64 = 0
  var reservationBase: UInt64 = 0
  var reservationLength: UInt64 = 0
  /// The handle LibTessera watches for termination; closed at reclaim.
  var watch: UInt64 = 0
  public var stackBase: UInt64 = 0
  public var stackSize: UInt64 = 0
  /// Base of this thread's canonical user trace ring, zero when it has none.
  /// Runtime-private discovery state, not service-side proof of ownership.
  public var traceRingBase: UInt64 = 0
  /// Base of the process's 4 KiB trace-category enable bitmap, zero when
  /// the thread has no ring.
  public var traceEnableMapBase: UInt64 = 0
  static let byteCount: UInt64 = 64
}

/// The process-local mapping and service authority of the trace-category
/// enable bitmap. `memory` is the caller-owned handle to give the trace
/// service; `base` is this process's read-only mapping.
public struct ThreadTraceEnablePublication: Sendable {
  public let memory: Handle
  public let base: UInt64
  public let bytes: UInt64
}

/// How the thread runtime makes per-thread trace rings (Tarwin.md section
/// 28.2). The bitmap is the process-wide shared page the trace service
/// writes; the capacity is the geometry of every ring this runtime makes.
public struct ThreadTraceConfiguration: Sendable {
  /// Address of the enable bitmap in this process. LibTessera's fixed extent
  /// is exactly 4 KiB (32,768 category bits), independent of the machine's
  /// possibly larger memory page.
  public let enableMapBase: UInt64
  public static let enableMapBytes: UInt64 = 4096
  /// Records in each thread's ring: a power of two from 64 to 65,536.
  public let ringCapacity: UInt64

  /// Nil when the base or ring geometry cannot describe a canonical ring.
  public init?(enableMapBase: UInt64, ringCapacity: UInt64) {
    guard enableMapBase != 0,
      enableMapBase % UserTraceRingLayout.pageBytes == 0,
      UserTraceRingLayout.validCapacity(ringCapacity),
      UserTraceRingLayout.regionBytes(capacity: ringCapacity) != nil
    else { return nil }
    self.enableMapBase = enableMapBase
    self.ringCapacity = ringCapacity
  }
}

/// The association evidence one traced spawn produces. `threadId` is the
/// thread object's boot-unique kernel identifier: Tarwin thread handles
/// deliberately cannot leave their process, so the service needs identity
/// rather than a thread capability. `ringMemory` is a duplicate handle to
/// the separate Memory object backing exactly that thread's ring. Hand the
/// pair to the trace service (or close the handle when tracing is not being
/// attached); the pairing is the association, since bytes inside user memory
/// cannot authenticate themselves.
public struct ThreadTraceAssociation: Sendable {
  public let threadId: UInt64
  public let ringMemory: Handle
  public let ringBase: UInt64
  public let ringBytes: UInt64
  public let capacity: UInt64
}

/// What a spawn returns when the runtime has tracing enabled. The optional
/// association is present exactly when a ring was made and initialized.
public struct ThreadSpawnResult: Sendable {
  public let thread: Handle
  public let trace: ThreadTraceAssociation?
}

/// The authority a trace service needs in a trace Memory handle: map it, read
/// its bytes and write the consumer tail or enable bits; duplicate or
/// transfer it as service ownership requires. It receives no object-management
/// authority.
let threadTraceMemoryRights: Rights = [.duplicate, .transfer, .read, .write, .map]

/// The process-wide thread state: one per process, shared by every thread.
public struct ThreadRuntime: ~Copyable {
  public let side: ThreadPointerSide
  public let pageSize: UInt64
  /// `System.info(.limits).defaultStackSize`.
  public let defaultStackSize: UInt64
  /// The process's stack protector value, copied into every thread.
  public let stackProtector: UInt64
  /// The loaded images' TLS templates, in load order.
  public let images: UnsafeBufferPointer<TLSImage>
  public let layout: TLSLayout
  /// Trace-ring publication facts shared by spawned threads, or nil for a
  /// runtime that does not make rings.
  public let trace: ThreadTraceConfiguration?
  /// Records of threads that have left, newest first.
  let exited = Atomic<UInt64>(0)

  /// The guard the kernel requires below every stack.
  public static let minimumGuardBytes: UInt64 = 64 * 1024

  public init?(
    side: ThreadPointerSide, pageSize: UInt64, defaultStackSize: UInt64, stackProtector: UInt64,
    images: UnsafeBufferPointer<TLSImage>, trace: ThreadTraceConfiguration? = nil
  ) {
    guard pageSize != 0, pageSize & (pageSize - 1) == 0, defaultStackSize != 0,
      let layout = TLSLayout(side: side, images: images)
    else { return nil }
    self.side = side
    self.pageSize = pageSize
    self.defaultStackSize = defaultStackSize
    self.stackProtector = stackProtector
    self.images = images
    self.layout = layout
    self.trace = trace
  }

  @inline(__always) func pages(_ bytes: UInt64) -> UInt64? {
    let (sum, overflow) = bytes.addingReportingOverflow(pageSize - 1)
    return overflow ? nil : sum & ~(pageSize - 1)
  }
}

extension LibTessera {
  /// Builds the process-wide thread runtime from the kernel's own Machine
  /// and Limits system-information records. This is the correct starting
  /// point for `threadSpawn(…runtime:)`: the page size and default stack
  /// size are never assumed, while the TLS side is the architecture's fixed
  /// TVISA rule. `images` must remain valid for every spawn that uses the
  /// returned runtime. Pass a trace configuration made from
  /// `threadTraceEnableMapCreate()` when every spawned thread is to receive
  /// its own initialized user trace ring.
  public mutating func threadRuntime(
    stackProtector: UInt64, images: UnsafeBufferPointer<TLSImage>,
    trace: ThreadTraceConfiguration? = nil
  ) throws(TesseraError) -> ThreadRuntime {
    let machine = try machineInfo()
    let limits = try limitsInfo()
    guard
      let runtime = ThreadRuntime(
        side: .native, pageSize: UInt64(machine.pageSize),
        defaultStackSize: UInt64(limits.defaultStackSize), stackProtector: stackProtector,
        images: images, trace: trace)
    else { throw TesseraError(.badState, subsystem: .kernel) }
    return runtime
  }

  /// Creates and maps the process-wide trace-category enable bitmap. The
  /// object is one machine page; its first 4 KiB are LibTessera's fixed
  /// bitmap extent (32,768 bits). The process initializes every word to zero
  /// and then reduces its own mapping to read-only, while the returned Memory
  /// handle is the reduced writable publication authority the caller gives
  /// the trace service. Tracing is therefore disabled by default. The handle
  /// is caller-owned.
  public mutating func threadTraceEnableMapCreate() throws(TesseraError) -> ThreadTraceEnablePublication {
    let machine = try machineInfo()
    let pageBytes = UInt64(machine.pageSize)
    guard pageBytes >= ThreadTraceConfiguration.enableMapBytes,
      MemoryLayout<Atomic<UInt64>>.stride == 8
    else { throw TesseraError(.badState, subsystem: .kernel) }
    let memory = try memoryCreate(size: pageBytes)
    var base: UInt64 = 0
    var serviceMemory = Handle.invalid
    var memoryOpen = true
    do throws(TesseraError) {
      base = try memoryMap(
        memory, offset: 0, length: pageBytes, protection: Protection.read.union(.write))
      guard base % UserTraceRingLayout.pageBytes == 0,
        let wordsPointer = UnsafeMutableRawPointer(bitPattern: UInt(base))
      else { throw TesseraError(.badState, subsystem: .kernel) }
      // The process initializes the publication once, then gives up write
      // permission. The service's later writable mapping is the only writer.
      let words = wordsPointer.assumingMemoryBound(to: Atomic<UInt64>.self)
      for index in 0..<Int(ThreadTraceConfiguration.enableMapBytes / 8) {
        words.advanced(by: index).initialize(to: Atomic<UInt64>(0))
      }
      try memoryProtect(base: base, length: pageBytes, protection: .read)
      serviceMemory = try handleDuplicate(memory, rights: threadTraceMemoryRights)
      try handleClose(memory)
      memoryOpen = false
      return ThreadTraceEnablePublication(
        memory: serviceMemory, base: base, bytes: ThreadTraceConfiguration.enableMapBytes)
    } catch {
      if serviceMemory.isValid { try? handleClose(serviceMemory) }
      if base != 0 { try? memoryUnmap(base: base, length: pageBytes) }
      if memoryOpen { try? handleClose(memory) }
      throw error
    }
  }

  /// Gives the calling thread its own trace ring after that thread has
  /// already started. This is the path for the initial thread and for threads
  /// not made by `threadSpawnTraced`: their control blocks are not necessarily
  /// LibTessera's writable layout, so the ring base is returned in the
  /// association rather than written as runtime discovery state. The caller
  /// uses it with the enable base to make `ThreadTrace` on this same thread,
  /// and hands the thread identifier and ring Memory handle to the trace
  /// service. The association handle is caller-owned. Adopt at most one
  /// ring for a thread; the second writer would violate the ring's one-writer
  /// rule, and the library has no hidden global state in which to refuse it.
  public mutating func threadTraceAdopt(
    trace: ThreadTraceConfiguration
  ) throws(TesseraError) -> ThreadTraceAssociation {
    guard let ringBytes = UserTraceRingLayout.regionBytes(capacity: trace.ringCapacity) else {
      throw TesseraError(.invalidArgument)
    }
    let ringObject = try memoryCreate(size: ringBytes)
    var ringBase: UInt64 = 0
    var serviceRing = Handle.invalid
    var ringObjectOpen = true
    do throws(TesseraError) {
      ringBase = try memoryMap(
        ringObject, offset: 0, length: ringBytes, protection: Protection.read.union(.write))
      guard let ringPointer = UnsafeMutableRawPointer(bitPattern: UInt(ringBase)),
        UserTraceRingLayout.initialize(
          region: UnsafeMutableRawBufferPointer(start: ringPointer, count: Int(ringBytes)),
          capacity: trace.ringCapacity)
      else { throw TesseraError(.badState, subsystem: .kernel) }
      serviceRing = try handleDuplicate(ringObject, rights: threadTraceMemoryRights)
      ringObjectOpen = false
      try handleClose(ringObject)
      return ThreadTraceAssociation(
        threadId: try handleInfo(threadCurrent()).objectId, ringMemory: serviceRing,
        ringBase: ringBase, ringBytes: ringBytes, capacity: trace.ringCapacity)
    } catch {
      if serviceRing.isValid { try? handleClose(serviceRing) }
      if ringObjectOpen { try? handleClose(ringObject) }
      if ringBase != 0 { try? memoryUnmap(base: ringBase, length: ringBytes) }
      throw error
    }
  }

  /// Discovers this thread's trace addresses once and makes its no-entry
  /// trace surface. Nil means the thread has no ring (or its control block is
  /// not the spawning composition's), in which case the kernel-entering
  /// `trace*` methods are the applicable implementation.
  public mutating func threadTrace<C: CounterSource>(clock: TimePage<C>) -> ThreadTrace<C>? {
    guard let addresses = threadTraceAddresses() else { return nil }
    return ThreadTrace(
      clock: clock, ringBase: addresses.ringBase, enableMapBase: addresses.enableMapBase)
  }

  /// The addresses this thread's spawning composition put in its runtime
  /// record, or nil when it has no trace ring. This is a once-at-thread-start
  /// discovery operation; it is intentionally not part of writing an event.
  /// The control block's kernel-reserved words stay zero: discovery follows
  /// its runtime-owned library-state word instead. After it returns, the
  /// thread can make `TraceEnableMap` over 4 KiB at the enable base and
  /// `ThreadTraceRing(attaching:)` over its ring.
  public mutating func threadTraceAddresses() -> (ringBase: UInt64, enableMapBase: UInt64)? {
    let tls = threadTlsBase()
    guard tls != 0, tls % ThreadControlBlock.alignment == 0,
      let block = UnsafeRawPointer(bitPattern: UInt(tls))
    else { return nil }
    let state = block.load(
      fromByteOffset: ThreadControlBlock.libraryStateOffset, as: UInt64.self)
    guard state != 0, state % 8 == 0,
      let recordAddress = UnsafeRawPointer(bitPattern: UInt(state))
    else { return nil }
    let record = recordAddress.assumingMemoryBound(to: ThreadRecord.self)
    let ring = record.pointee.traceRingBase
    let enables = record.pointee.traceEnableMapBase
    return ring != 0 && enables != 0 ? (ring, enables) : nil
  }

  /// Train-private `Thread.create`: a suspended thread on a stack mapping
  /// with at least 64 KiB of guard below it and a control block address.
  public mutating func threadCreate(
    entry: UInt64, argument: UInt64, stackBase: UInt64, stackSize: UInt64,
    threadControlBlock: UInt64
  ) throws(TesseraError) -> Handle {
    guard entry != 0, stackBase != 0, stackSize != 0, threadControlBlock != 0,
      threadControlBlock & (ThreadControlBlock.alignment - 1) == 0,
      stackBase <= UInt64.max - stackSize
    else { throw TesseraError(.invalidArgument) }
    return Handle(
      raw: try call(
        TarwinCall.threadCreate, entry, argument, stackBase, stackSize, threadControlBlock
      ).first)
  }

  /// Train-private `Thread.start`: makes a created thread runnable.
  public mutating func threadStart(_ thread: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.threadStart, thread.raw)
  }

  /// `Thread.spawn` as LibTessera composes it on Tarwin, with trace-ring
  /// association returned when `runtime` has tracing enabled. The ring is a
  /// separate Memory object from the stack: sharing it with the trace service
  /// never shares one byte of stack or TLS. The service-facing handle in the
  /// result is a duplicate owned by the caller.
  public mutating func threadSpawnTraced(
    entry: UInt64, argument: UInt64, options: ThreadOptions = ThreadOptions(),
    name: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0),
    runtime: borrowing ThreadRuntime
  ) throws(TesseraError) -> ThreadSpawnResult {
    guard entry != 0 else { throw TesseraError(.invalidArgument) }
    guard name.count <= 64 else { throw TesseraError(.nameTooLong) }
    guard wireValidUTF8(name) else { throw TesseraError(.invalidArgument) }
    reclaimExitedThreads(runtime: runtime)

    let layout = runtime.layout
    let requestedGuard = options.guardSize == 0 ? runtime.pageSize : options.guardSize
    guard
      let stack = runtime.pages(options.stackSize == 0 ? runtime.defaultStackSize : options.stackSize),
      let guardBytes = runtime.pages(max(requestedGuard, ThreadRuntime.minimumGuardBytes)),
      let area = runtime.pages(
        ThreadRecord.byteCount &+ layout.below &+ layout.above &+ layout.alignment - 1),
      stack <= 1 << 40, guardBytes <= 1 << 40
    else { throw TesseraError(.invalidArgument) }
    var ringBytes: UInt64 = 0
    if let trace = runtime.trace {
      guard let bytes = UserTraceRingLayout.regionBytes(capacity: trace.ringCapacity) else {
        throw TesseraError(.invalidArgument)
      }
      ringBytes = bytes
    }
    // guard | stack | one inaccessible page | record, TLS and control block | trace ring
    let gap = runtime.pageSize
    let length = guardBytes + stack + gap + area + ringBytes
    let base = try memoryReserve(length: length, alignment: runtime.pageSize)
    let stackBase = base + guardBytes
    let areaBase = stackBase + stack + gap
    let ringBase = areaBase + area
    var serviceRing = Handle.invalid
    do throws(TesseraError) {
      let memory = try memoryCreate(size: stack + area)
      do throws(TesseraError) {
        _ = try memoryMap(
          memory, offset: 0, length: stack, protection: Protection.read.union(.write), options: .fixed,
          hint: stackBase)
        _ = try memoryMap(
          memory, offset: stack, length: area, protection: Protection.read.union(.write), options: .fixed,
          hint: areaBase)
      } catch {
        try? handleClose(memory)
        throw error
      }
      // The mappings keep the object alive.
      try handleClose(memory)

      if let trace = runtime.trace {
        let ringObject = try memoryCreate(size: ringBytes)
        do throws(TesseraError) {
          _ = try memoryMap(
            ringObject, offset: 0, length: ringBytes, protection: Protection.read.union(.write),
            options: .fixed, hint: ringBase)
        } catch {
          try? handleClose(ringObject)
          throw error
        }
        guard let ringPointer = UnsafeMutableRawPointer(bitPattern: UInt(ringBase)),
          UserTraceRingLayout.initialize(
            region: UnsafeMutableRawBufferPointer(start: ringPointer, count: Int(ringBytes)),
            capacity: trace.ringCapacity)
        else {
          try? handleClose(ringObject)
          throw TesseraError(.badState, subsystem: .kernel)
        }
        // The service association handle is made before the creator closes
        // its own name. The mapping keeps the ring alive for the thread even
        // after both handles move or close.
        serviceRing = try handleDuplicate(ringObject, rights: threadTraceMemoryRights)
        try handleClose(ringObject)
      }

      let mask = layout.alignment - 1
      let pointer = (areaBase + ThreadRecord.byteCount + layout.below + mask) & ~mask
      // Fresh Memory is zero: only initialised bytes are written.
      layout.forEachBlock(runtime.images) { index, offset in
        let image = runtime.images[index]
        guard image.initializedBytes != 0,
          let from = UnsafeRawPointer(bitPattern: UInt(image.template)),
          let to = UnsafeMutableRawPointer(
            bitPattern: UInt(truncatingIfNeeded: Int64(bitPattern: pointer) &+ offset))
        else { return }
        to.copyMemory(from: from, byteCount: Int(image.initializedBytes))
      }
      let record = UnsafeMutablePointer<ThreadRecord>(bitPattern: UInt(areaBase))!
      record.initialize(
        to: ThreadRecord(
          reservationBase: base, reservationLength: length, stackBase: stackBase,
          stackSize: stack))
      let block = UnsafeMutableRawPointer(bitPattern: UInt(pointer))!
      block.storeBytes(of: pointer, toByteOffset: ThreadControlBlock.selfOffset, as: UInt64.self)
      block.storeBytes(
        of: runtime.stackProtector, toByteOffset: ThreadControlBlock.stackProtectorOffset,
        as: UInt64.self)
      block.storeBytes(
        of: stackBase, toByteOffset: ThreadControlBlock.stackLimitOffset, as: UInt64.self)
      block.storeBytes(
        of: areaBase, toByteOffset: ThreadControlBlock.libraryStateOffset, as: UInt64.self)
      record.pointee.traceRingBase = runtime.trace == nil ? 0 : ringBase
      record.pointee.traceEnableMapBase = runtime.trace?.enableMapBase ?? 0
      // TVISA reserves the last two control-block words and Thread.create
      // requires them zero; trace discovery reaches ThreadRecord through
      // the runtime-state word above instead.

      let thread = try threadCreate(
        entry: entry, argument: argument, stackBase: stackBase, stackSize: stack,
        threadControlBlock: pointer)
      var watch = Handle.invalid
      var traceThreadId: UInt64 = 0
      do throws(TesseraError) {
        if !name.isEmpty { try objectSetName(thread, name: name) }
        if options.qos != .default { try threadSetQos(thread, qos: options.qos) }
        // A joinable thread's handle is the caller's to close, so the
        // library watches its own; a detached thread's is the library's.
        // Traced association uses the immutable kernel object identifier:
        // thread handles intentionally cannot leave this process, and the
        // trace service needs identity rather than control authority.
        watch = options.detached ? thread : try handleDuplicate(thread, rights: .wait)
        if runtime.trace != nil {
          traceThreadId = try handleInfo(thread).objectId
        }
        record.pointee.watch = watch.raw
        try threadStart(thread)
      } catch {
        // Never started: nothing ran on the stack.
        try? threadKill(thread)
        if watch != .invalid, watch != thread { try? handleClose(watch) }
        try? handleClose(thread)
        throw error
      }
      let userThread = options.detached ? Handle.invalid : thread
      var traceAssociation: ThreadTraceAssociation?
      if let trace = runtime.trace {
        traceAssociation = ThreadTraceAssociation(
          threadId: traceThreadId, ringMemory: serviceRing, ringBase: ringBase,
          ringBytes: ringBytes, capacity: trace.ringCapacity)
      }
      return ThreadSpawnResult(thread: userThread, trace: traceAssociation)
    } catch {
      if serviceRing.isValid { try? handleClose(serviceRing) }
      try? memoryUnmap(base: base, length: length)
      throw error
    }
  }

  /// `Thread.spawn` as LibTessera composes it on Tarwin: the stack is a
  /// Memory mapping with an inaccessible guard below it, thread-local
  /// storage is laid out and initialised from the images' templates, the
  /// control block is written, and only then does the thread run. A
  /// detached thread returns the invalid handle. Mappings of threads that
  /// have terminated are given back on the way. When the runtime has tracing
  /// enabled but the caller does not need the service association handle,
  /// that duplicate is closed here; the thread's own mapping still keeps the
  /// ring object alive.
  public mutating func threadSpawn(
    entry: UInt64, argument: UInt64, options: ThreadOptions = ThreadOptions(),
    name: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0),
    runtime: borrowing ThreadRuntime
  ) throws(TesseraError) -> Handle {
    let spawned = try threadSpawnTraced(
      entry: entry, argument: argument, options: options, name: name, runtime: runtime)
    if let trace = spawned.trace {
      try? handleClose(trace.ringMemory)
    }
    return spawned.thread
  }

  /// `Thread.exit` for a thread made by `threadSpawn(…runtime:)`: hands the
  /// thread's stack and TLS to the reclaim list, then leaves. The mapping
  /// is only released after the kernel reports the thread terminated.
  public mutating func threadExit(code: Int64, runtime: borrowing ThreadRuntime) -> Never {
    let pointer = threadTlsBase()
    if let block = UnsafeRawPointer(bitPattern: UInt(pointer)) {
      let state = block.load(fromByteOffset: ThreadControlBlock.libraryStateOffset, as: UInt64.self)
      if let record = UnsafeMutablePointer<ThreadRecord>(bitPattern: UInt(state)),
        record.pointee.watch != 0
      {
        runtime.retire(record)
      }
    }
    threadExit(code: code)
  }

  /// Gives back the stack and TLS of every exited thread the kernel now
  /// reports terminated; the others stay listed. Returns how many were
  /// reclaimed. The cost follows the threads that exited since the last
  /// call, never the threads alive.
  @discardableResult
  public mutating func reclaimExitedThreads(runtime: borrowing ThreadRuntime) -> Int {
    var next = runtime.exited.exchange(0, ordering: .acquiring)
    var reclaimed = 0
    while let record = UnsafeMutablePointer<ThreadRecord>(bitPattern: UInt(next)) {
      next = record.pointee.next
      let watch = Handle(raw: record.pointee.watch)
      do throws(TesseraError) {
        _ = try objectWait(watch, signals: .terminated, deadline: Deadline.poll)
      } catch {
        // Still running its last instructions: look again later. Any other
        // failure leaves the mapping in place; a stack is never unmapped
        // without proof that its thread is gone.
        if error.code == .timeout || error.code == .shouldWait { runtime.retire(record) }
        continue
      }
      let base = record.pointee.reservationBase
      let length = record.pointee.reservationLength
      try? handleClose(watch)
      if (try? memoryUnmap(base: base, length: length)) != nil { reclaimed += 1 }
    }
    return reclaimed
  }
}

extension ThreadRuntime {
  /// Lists `record` as exited. Lock-free; safe from any thread.
  public func retire(_ record: UnsafeMutablePointer<ThreadRecord>) {
    let address = UInt64(UInt(bitPattern: record))
    var head = exited.load(ordering: .relaxed)
    while true {
      record.pointee.next = head
      let (done, seen) = exited.compareExchange(
        expected: head, desired: address, successOrdering: .releasing, failureOrdering: .relaxed)
      if done { return }
      head = seen
    }
  }
}
