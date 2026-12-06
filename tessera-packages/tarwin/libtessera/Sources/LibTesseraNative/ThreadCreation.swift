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
  static let byteCount: UInt64 = 64
}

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
  /// Records of threads that have left, newest first.
  let exited = Atomic<UInt64>(0)

  /// The guard the kernel requires below every stack.
  public static let minimumGuardBytes: UInt64 = 64 * 1024

  public init?(
    side: ThreadPointerSide, pageSize: UInt64, defaultStackSize: UInt64, stackProtector: UInt64,
    images: UnsafeBufferPointer<TLSImage>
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
  /// returned runtime.
  public mutating func threadRuntime(
    stackProtector: UInt64, images: UnsafeBufferPointer<TLSImage>
  ) throws(TesseraError) -> ThreadRuntime {
    let machine = try machineInfo()
    let limits = try limitsInfo()
    guard
      let runtime = ThreadRuntime(
        side: .native, pageSize: UInt64(machine.pageSize),
        defaultStackSize: UInt64(limits.defaultStackSize), stackProtector: stackProtector,
        images: images)
    else { throw TesseraError(.badState, subsystem: .kernel) }
    return runtime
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

  /// `Thread.spawn` as LibTessera composes it on Tarwin: the stack is a
  /// Memory mapping with an inaccessible guard below it, thread-local
  /// storage is laid out and initialised from the images' templates, the
  /// control block is written, and only then does the thread run. A
  /// detached thread returns the invalid handle. Mappings of threads that
  /// have terminated are given back on the way.
  public mutating func threadSpawn(
    entry: UInt64, argument: UInt64, options: ThreadOptions = ThreadOptions(),
    name: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0),
    runtime: borrowing ThreadRuntime
  ) throws(TesseraError) -> Handle {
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
    // guard | stack | one inaccessible page | record, TLS and control block
    let gap = runtime.pageSize
    let length = guardBytes + stack + gap + area
    let base = try memoryReserve(length: length, alignment: runtime.pageSize)
    let stackBase = base + guardBytes
    let areaBase = stackBase + stack + gap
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

      let thread = try threadCreate(
        entry: entry, argument: argument, stackBase: stackBase, stackSize: stack,
        threadControlBlock: pointer)
      var watch = Handle.invalid
      do throws(TesseraError) {
        if !name.isEmpty { try objectSetName(thread, name: name) }
        if options.qos != .default { try threadSetQos(thread, qos: options.qos) }
        // A joinable thread's handle is the caller's to close, so the
        // library watches its own; a detached thread's is the library's.
        watch = options.detached ? thread : try handleDuplicate(thread, rights: .wait)
        record.pointee.watch = watch.raw
        try threadStart(thread)
      } catch {
        // Never started: nothing ran on the stack.
        try? threadKill(thread)
        if watch != .invalid, watch != thread { try? handleClose(watch) }
        try? handleClose(thread)
        throw error
      }
      return options.detached ? .invalid : thread
    } catch {
      try? memoryUnmap(base: base, length: length)
      throw error
    }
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
