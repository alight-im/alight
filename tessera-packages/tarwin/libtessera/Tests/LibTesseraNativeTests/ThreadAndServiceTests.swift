import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinObject
import TarwinObjectCalls
import Testing

// Thread creation composed in LibTessera and the synchronous-call server
// side, against the kernel's Thread.create, Thread.start, Service.receive and
// Service.reply providers.

/// The address space behind the Memory calls: reservations are real memory,
/// so what LibTessera writes into a new thread's area can be read back.
final class AddressSpace {
  var reservations: [UInt64: (pointer: UnsafeMutableRawPointer, length: Int)] = [:]
  var mapped: [(base: UInt64, length: UInt64, offset: UInt64)] = []
  var unmapped: [(base: UInt64, length: UInt64)] = []
  var protected: [(base: UInt64, length: UInt64, protection: UInt64)] = []
  var closed: [UInt64] = []
  var terminated: Set<UInt64> = []
  var names: [UInt64: String] = [:]
  var qos: [UInt64: UInt64] = [:]
  var currentThread: UInt64 = 0x77
  var refuse: UInt64?
  var nextHandle: UInt64 = 0x100
  let pageSize: Int

  init(pageSize: Int) { self.pageSize = pageSize }
  deinit { for r in reservations.values { r.pointer.deallocate() } }

  static let counts: [UInt64: UInt32] = [
    TarwinCall.memoryReserve: 3, TarwinCall.memoryCreate: 2, TarwinCall.memoryMap: 6,
    TarwinCall.memoryUnmap: 2, TarwinCall.memoryProtect: 3, TarwinCall.handleClose: 1,
    TarwinCall.handleDuplicate: 2,
    TarwinCall.objectSetName: 3, TarwinCall.threadSetQos: 2, TarwinCall.threadKill: 1,
    TarwinCall.objectWait: 3, TarwinCall.threadCurrent: 0,
    TarwinCall.handleInfo: 2,
    TarwinCall.threadExit: 1,
  ]

  func answer(_ number: UInt64, _ w: [UInt64]) -> CallResult {
    if number == refuse { return CallResult(status: 30 | 1 << 32) }
    switch number {
    case TarwinCall.memoryReserve:
      // As the kernel: the alignment is a power of two of whole pages.
      guard w[1] != 0, w[1] % UInt64(pageSize) == 0, w[1] & (w[1] - 1) == 0 else {
        return CallResult(status: 1 | 1 << 32)
      }
      let p = UnsafeMutableRawPointer.allocate(byteCount: Int(w[0]), alignment: pageSize)
      p.initializeMemory(as: UInt8.self, repeating: 0, count: Int(w[0]))
      let base = UInt64(UInt(bitPattern: p))
      reservations[base] = (p, Int(w[0]))
      return CallResult(first: base)
    case TarwinCall.memoryCreate, TarwinCall.handleDuplicate:
      nextHandle += 1
      return CallResult(first: nextHandle)
    case TarwinCall.memoryMap:
      var base = w[5]
      if base == 0 {
        let p = UnsafeMutableRawPointer.allocate(byteCount: Int(w[2]), alignment: pageSize)
        p.initializeMemory(as: UInt8.self, repeating: 0, count: Int(w[2]))
        base = UInt64(UInt(bitPattern: p))
        reservations[base] = (p, Int(w[2]))
      }
      mapped.append((base, w[2], w[1]))
      return CallResult(first: base)
    case TarwinCall.memoryUnmap:
      unmapped.append((w[0], w[1]))
    case TarwinCall.memoryProtect:
      protected.append((w[0], w[1], w[2]))
    case TarwinCall.handleClose:
      closed.append(w[0])
    case TarwinCall.objectSetName:
      names[w[0]] = String(decoding: load(w[1], Int(w[2])), as: UTF8.self)
    case TarwinCall.threadSetQos:
      qos[w[0]] = w[1]
    case TarwinCall.objectWait:
      return terminated.contains(w[0])
        ? CallResult(first: UInt64(Signals.terminated.rawValue)) : CallResult(status: 25 | 1 << 32)
    case TarwinCall.threadCurrent:
      return CallResult(first: currentThread)
    case TarwinCall.handleInfo:
      guard let out = UnsafeMutableRawPointer(bitPattern: UInt(w[1])) else {
        return CallResult(status: 1 | 1 << 32)
      }
      out.initializeMemory(as: UInt8.self, repeating: 0, count: 32)
      out.storeBytes(of: UInt64(0x1d00_0000_0000) + w[0], toByteOffset: 16, as: UInt64.self)
    default: break
    }
    return CallResult()
  }
}

func u64(_ address: UInt64, _ offset: Int = 0) -> UInt64 {
  UnsafeRawPointer(bitPattern: UInt(address))!.load(fromByteOffset: offset, as: UInt64.self)
}

/// Runs `body` per instruction set with two TLS images: an initialised
/// 24-byte block aligned to 16 and a zero-filled 100-byte block aligned to 64.
func withThreads(
  _ side: ThreadPointerSide, pageSize: Int = 16384,
  _ body: (inout LibTessera<KernelGate>, Seen, AddressSpace, borrowing ThreadRuntime, [UInt8])
    throws -> Void
) throws {
  let template: [UInt8] = (1...24).map { UInt8($0) }
  try template.withUnsafeBytes { raw in
    let images = [
      TLSImage(
        template: UInt64(UInt(bitPattern: raw.baseAddress)), initializedBytes: 24, size: 40,
        alignment: 16),
      TLSImage(template: 0, initializedBytes: 0, size: 100, alignment: 64),
    ]
    try images.withUnsafeBufferPointer { images in
      try onEveryISA(raw: AddressSpace.counts) { tessera, seen in
        let space = AddressSpace(pageSize: pageSize)
        seen.rawAnswer = { space.answer($0, $1) }
        guard
          let runtime = ThreadRuntime(
            side: side, pageSize: UInt64(pageSize), defaultStackSize: 1 << 20,
            stackProtector: 0x5EED_5EED_5EED_5EED, images: images)
        else {
          Issue.record("the thread-local storage images were refused")
          return
        }
        try body(&tessera, seen, space, runtime, template)
      }
    }
  }
}

@Test func aSpawnedThreadGetsAGuardedStackItsTLSAndItsControlBlock() throws {
  for side in [ThreadPointerSide.blocksAbove, .blocksBelow] {
    try withThreads(side) { tessera, seen, space, runtime, template in
      var options = ThreadOptions()
      options.stackSize = 100_000
      options.qos = .userInitiated
      let name = bytes("render")
      let thread = try name.withUnsafeBytes {
        try tessera.threadSpawn(
          entry: 0x4000, argument: 77, options: options, name: $0, runtime: runtime)
      }
      let launch = try #require(seen.created.first)
      #expect(seen.created.count == 1 && seen.started == [thread.raw])
      #expect(launch.entry == 0x4000 && launch.argument == 77)
      #expect(space.names[thread.raw] == "render")
      #expect(space.qos[thread.raw] == UInt64(Qos.userInitiated.rawValue))

      // The stack is whole pages, holds what was asked for, and the
      // reservation leaves the kernel's guard below it, never mapped.
      let (base, reservation) = try #require(space.reservations.first.map { ($0.key, $0.value) })
      #expect(launch.stackSize >= 100_000 && launch.stackSize % UInt64(space.pageSize) == 0)
      #expect(launch.stackBase - base >= ThreadLaunch.minimumGuardBytes)
      for mapping in space.mapped {
        #expect(mapping.base >= launch.stackBase)
        #expect(mapping.base + mapping.length <= base + UInt64(reservation.length))
      }
      #expect(space.mapped.contains { $0.base == launch.stackBase && $0.length == launch.stackSize })
      // Thread-local storage is not adjacent to the stack.
      let area = try #require(space.mapped.first { $0.base != launch.stackBase })
      #expect(area.base > launch.stackBase + launch.stackSize)

      // The control block names itself, the protector and the stack limit.
      let pointer = launch.threadControlBlock
      #expect(pointer % 64 == 0)
      #expect(u64(pointer, ThreadControlBlock.selfOffset) == pointer)
      #expect(u64(pointer, ThreadControlBlock.stackProtectorOffset) == 0x5EED_5EED_5EED_5EED)
      #expect(u64(pointer, ThreadControlBlock.stackLimitOffset) == launch.stackBase)
      #expect(u64(pointer, ThreadControlBlock.libraryStateOffset) != 0)

      // Each block is where the layout says, aligned, inside the area, on
      // the right side of the pointer, and initialised from its template.
      var offsets: [Int64] = []
      runtime.layout.forEachBlock(runtime.images) { _, offset in offsets.append(offset) }
      #expect(offsets.count == 2)
      for (offset, image) in zip(offsets, Array(runtime.images)) {
        let start = UInt64(bitPattern: Int64(bitPattern: pointer) + offset)
        #expect(start >= area.base && start + image.size <= area.base + area.length)
        switch side {
        case .blocksAbove:
          #expect(offset >= 64 && start % image.alignment == 0)
        case .blocksBelow:
          #expect(offset < 0 && (start + image.size) % image.alignment == 0)
          #expect(start + image.size <= pointer)
        }
      }
      let first = UInt64(bitPattern: Int64(bitPattern: pointer) + offsets[0])
      #expect(load(first, 24) == template)
      #expect(load(first + 24, 16).allSatisfy { $0 == 0 })
      // Blocks do not overlap each other or the control block.
      let spans = zip(offsets, Array(runtime.images)).map { ($0, $0 + Int64($1.size)) } + [(0, 64)]
      for (i, a) in spans.enumerated() {
        for b in spans[(i + 1)...] { #expect(a.1 <= b.0 || b.1 <= a.0) }
      }
    }
  }
}

@Test func aFailedSpawnLeavesNothingBehind() throws {
  // Whichever step the kernel refuses, the reservation is given back and
  // no thread runs.
  for refused in [
    TarwinCall.memoryCreate, TarwinCall.memoryMap, TarwinCall.handleDuplicate,
    TarwinCall.threadSetQos,
  ] {
    try withThreads(.blocksAbove) { tessera, seen, space, runtime, _ in
      space.refuse = refused
      var options = ThreadOptions()
      options.qos = .utility
      #expect(throws: TesseraError.self) {
        try tessera.threadSpawn(entry: 0x4000, argument: 0, options: options, runtime: runtime)
      }
      #expect(seen.started.isEmpty)
      let base = try #require(space.reservations.keys.first)
      #expect(space.unmapped.count == 1 && space.unmapped[0].base == base)
      #expect(space.unmapped[0].length == UInt64(space.reservations[base]!.length))
    }
  }
  try withThreads(.blocksBelow) { tessera, seen, space, runtime, _ in
    seen.createOutcome = .quotaExceeded
    do {
      _ = try tessera.threadSpawn(entry: 0x4000, argument: 0, runtime: runtime)
      Issue.record("the spawn was accepted")
    } catch let error as TesseraError {
      #expect(error.code == .quotaExceeded)
    }
    #expect(space.unmapped.count == 1)
  }
}

@Test func aThreadsStackIsReclaimedOnlyOnceItHasTerminated() throws {
  try withThreads(.blocksAbove) { tessera, seen, space, runtime, _ in
    var options = ThreadOptions()
    options.detached = true
    let detached = try tessera.threadSpawn(
      entry: 0x4000, argument: 1, options: options, runtime: runtime)
    #expect(!detached.isValid)
    let joinable = try tessera.threadSpawn(entry: 0x4000, argument: 2, runtime: runtime)
    #expect(joinable.isValid && seen.started.count == 2)
    #expect(tessera.reclaimExitedThreads(runtime: runtime) == 0)
    #expect(space.unmapped.isEmpty)

    // Both threads leave: each lists itself, then exits in the kernel.
    for launch in seen.created {
      seen.tlsBase = launch.threadControlBlock
      let state = u64(launch.threadControlBlock, ThreadControlBlock.libraryStateOffset)
      let record = UnsafeMutablePointer<ThreadRecord>(bitPattern: UInt(state))!
      #expect(record.pointee.stackBase == launch.stackBase)
      runtime.retire(record)
    }
    // Neither has terminated yet: nothing may be unmapped, however often
    // the list is walked.
    #expect(tessera.reclaimExitedThreads(runtime: runtime) == 0)
    #expect(tessera.reclaimExitedThreads(runtime: runtime) == 0)
    #expect(space.unmapped.isEmpty)

    // The detached thread is watched through its own handle, the joinable
    // one through a duplicate the caller cannot close.
    let detachedHandle = seen.started[0]
    space.terminated.insert(detachedHandle)
    #expect(tessera.reclaimExitedThreads(runtime: runtime) == 1)
    #expect(space.unmapped.count == 1)
    #expect(space.unmapped[0].base < seen.created[0].stackBase)
    #expect(space.closed.contains(detachedHandle))
    #expect(!space.closed.contains(joinable.raw))

    // The next spawn collects the other once it is gone.
    space.terminated = Set((0x100...0x140).map { UInt64($0) })
    _ = try tessera.threadSpawn(entry: 0x4000, argument: 3, runtime: runtime)
    #expect(space.unmapped.count == 2)
    #expect(space.unmapped[1].base < seen.created[1].stackBase)
    #expect(!space.closed.contains(joinable.raw))
    #expect(tessera.reclaimExitedThreads(runtime: runtime) == 0)
  }
}

@Test func malformedThreadLocalStorageIsRefused() {
  func layout(_ images: [TLSImage]) -> TLSLayout? {
    images.withUnsafeBufferPointer { TLSLayout(side: .blocksBelow, images: $0) }
  }
  #expect(layout([]) != nil)
  #expect(layout([TLSImage(template: 0, initializedBytes: 0, size: 8, alignment: 24)]) == nil)
  #expect(layout([TLSImage(template: 0, initializedBytes: 0, size: 8, alignment: 0)]) == nil)
  #expect(layout([TLSImage(template: 1, initializedBytes: 9, size: 8, alignment: 8)]) == nil)
  // A block with initialised bytes must name the template they come from;
  // zero is valid only for a wholly zero-filled block.
  #expect(layout([TLSImage(template: 0, initializedBytes: 1, size: 8, alignment: 8)]) == nil)
  #expect(layout([TLSImage(template: 0, initializedBytes: 0, size: .max - 8, alignment: 8)]) == nil)
}

@Test func threadCreateRefusesWhatTheKernelWould() throws {
  try onEveryISA { tessera, seen in
    refused {
      _ = try tessera.threadCreate(
        entry: 0, argument: 0, stackBase: 0x10000, stackSize: 0x4000, threadControlBlock: 0x9000)
    }
    refused {
      _ = try tessera.threadCreate(
        entry: 1, argument: 0, stackBase: 0x10000, stackSize: 0x4000, threadControlBlock: 0x9001)
    }
    #expect(tessera.gate.entries == 0)
    let thread = try tessera.threadCreate(
      entry: 0x4000, argument: 9, stackBase: 0x10000, stackSize: 0x4000,
      threadControlBlock: 0x9000)
    #expect(seen.created.count == 1 && seen.started.isEmpty)
    try tessera.threadStart(thread)
    #expect(seen.started == [thread.raw])
    // A thread starts once.
    refused { try tessera.threadStart(thread) }
  }
}

@Test func aServerReceivesACallAndItsReplyReachesTheKernelWhole() throws {
  try onEveryISA { tessera, seen in
    var call = [UInt8](repeating: 0, count: 24 + 8)
    call.withUnsafeMutableBytes {
      MessageHeader(transactionId: 41, ordinal: 0xABC, version: 202_611).encode(into: $0)
      Wire.put(UInt64(0x1122), $0, 24)
    }
    seen.pendingCall = (41, call, [0x51, 0x52])

    var request = [UInt8](repeating: 0xFF, count: 256)
    var handles = [Handle](repeating: .invalid, count: 4)
    let got = try request.withUnsafeMutableBytes { request in
      try handles.withUnsafeMutableBufferPointer {
        try tessera.serviceReceive(Handle(raw: 0x30), request: request, handles: $0, deadline: 900)
      }
    }
    #expect(got == ServiceRequest(transaction: 41, bytes: 32, handles: 2))
    #expect(Array(request.prefix(32)) == call)
    #expect(handles.prefix(2).map(\.raw) == [0x51, 0x52])
    #expect(seen.receives.count == 1 && seen.receives[0].channel == 0x30)
    #expect(seen.receives[0].deadline == 900 && seen.receives[0].capacity == 256)

    var response = [UInt8](repeating: 0, count: 24 + 16)
    response.withUnsafeMutableBytes {
      MessageHeader(transactionId: 41, ordinal: 0xABC, flags: .response, version: 202_611)
        .encode(into: $0)
      Wire.put(UInt64(7), $0, 24)
    }
    let moved = [Handle(raw: 0x61)]
    try response.withUnsafeBytes { response in
      try moved.withUnsafeBufferPointer {
        try tessera.serviceReply(Handle(raw: 0x30), transaction: 41, response: response, handles: $0)
      }
    }
    #expect(seen.replies.count == 1)
    #expect(seen.replies[0].channel == 0x30 && seen.replies[0].transaction == 41)
    #expect(seen.replies[0].bytes == response && seen.replies[0].handles == [0x61])

    // No call waiting by the deadline is a timeout, not an empty request.
    do {
      _ = try request.withUnsafeMutableBytes {
        try tessera.serviceReceive(Handle(raw: 0x30), request: $0, deadline: 1)
      }
      Issue.record("an absent call was received")
    } catch let error as TesseraError {
      #expect(error.code == .timeout)
    }
  }
}

@Test func aReplyThatCouldNotBeRoutedNeverEntersTheKernel() throws {
  try onEveryISA { tessera, seen in
    func reply(transaction: UInt64, header: MessageHeader, count: Int = 24) throws {
      var response = [UInt8](repeating: 0, count: max(count, 24))
      response.withUnsafeMutableBytes { header.encode(into: $0) }
      try response.withUnsafeBytes {
        try tessera.serviceReply(
          Handle(raw: 0x30), transaction: transaction,
          response: UnsafeRawBufferPointer(rebasing: $0[..<count]))
      }
    }
    // Another call's transaction, a request, an event, no transaction, a
    // truncated header.
    refused {
      try reply(transaction: 5, header: MessageHeader(transactionId: 6, ordinal: 1, flags: .response, version: 1))
    }
    refused { try reply(transaction: 5, header: MessageHeader(transactionId: 5, ordinal: 1, version: 1)) }
    refused {
      try reply(
        transaction: 5,
        header: MessageHeader(transactionId: 5, ordinal: 1, flags: [.response, .event], version: 1))
    }
    refused {
      try reply(transaction: 0, header: MessageHeader(transactionId: 0, ordinal: 1, flags: .response, version: 1))
    }
    refused {
      try reply(
        transaction: 5, header: MessageHeader(transactionId: 5, ordinal: 1, flags: .response, version: 1),
        count: 23)
    }
    var small = [UInt8](repeating: 0, count: 8)
    refused {
      _ = try small.withUnsafeMutableBytes { try tessera.serviceReceive(Handle(raw: 0x30), request: $0) }
    }
    #expect(tessera.gate.entries == 0 && seen.replies.isEmpty && seen.receives.isEmpty)

    // An error reply is still a reply.
    try reply(
      transaction: 5,
      header: MessageHeader(transactionId: 5, ordinal: 1, flags: [.response, .error], version: 1))
    #expect(seen.replies.count == 1)
  }
}

@Test func aTracedSpawnCreatesMapsInitializesAndAssociatesASeparateRing() throws {
  try withThreads(.blocksAbove) { tessera, seen, space, runtime, _ in
    guard
      let trace = ThreadTraceConfiguration(enableMapBase: 0x2_0000_0000, ringCapacity: 64),
      let traced = ThreadRuntime(
        side: runtime.side, pageSize: runtime.pageSize,
        defaultStackSize: runtime.defaultStackSize, stackProtector: runtime.stackProtector,
        images: runtime.images, trace: trace)
    else {
      Issue.record("no traced runtime")
      return
    }
    let spawned = try tessera.threadSpawnTraced(entry: 0x5000, argument: 91, runtime: traced)
    let association = try #require(spawned.trace)
    #expect(spawned.thread.isValid && association.threadId != 0)
    #expect(association.ringMemory.isValid && association.capacity == 64)
    #expect(association.ringBase % UserTraceRingLayout.pageBytes == 0)
    #expect(association.ringBytes == UserTraceRingLayout.regionBytes(capacity: 64))

    // The ring is after stack, guard, TLS and control block, and is its own
    // Memory mapping rather than part of the stack object.
    let launch = try #require(seen.created.first)
    #expect(association.ringBase > launch.stackBase + launch.stackSize)
    #expect(space.mapped.count == 3)
    #expect(space.mapped.contains { $0.base == association.ringBase && $0.length == association.ringBytes })

    // Its bytes are already canonical before the thread runs: the service
    // can validate the object immediately when the association reaches it.
    let ring = UnsafeRawPointer(bitPattern: UInt(association.ringBase))!
    let header = UnsafeRawBufferPointer(start: ring, count: 16)
    #expect(Wire.u32(header, 0) == UserTraceRingLayout.magic)
    #expect(Wire.u16(header, 4) == UserTraceRingLayout.version)
    #expect(Wire.u16(header, 6) == UInt16(UserTraceRecord.byteCount))
    #expect(Wire.u32(header, 8) == 64)
    #expect(u64(association.ringBase, Int(UserTraceRingLayout.headOffset)) == 0)
    #expect(u64(association.ringBase, Int(UserTraceRingLayout.tailOffset)) == 0)
    #expect(u64(association.ringBase, Int(UserTraceRingLayout.droppedOffset)) == 0)

    // The control block's kernel-reserved words stay zero. The thread
    // instead follows its runtime-state word into LibTessera's record once;
    // those are runtime cues, not service-side association proof.
    #expect(u64(launch.threadControlBlock, 48) == 0)
    #expect(u64(launch.threadControlBlock, 56) == 0)
    let state = u64(launch.threadControlBlock, ThreadControlBlock.libraryStateOffset)
    let ringOffset = try #require(MemoryLayout<ThreadRecord>.offset(of: \.traceRingBase))
    let mapOffset = try #require(MemoryLayout<ThreadRecord>.offset(of: \.traceEnableMapBase))
    #expect(u64(state, ringOffset) == association.ringBase)
    #expect(u64(state, mapOffset) == trace.enableMapBase)
    seen.tlsBase = launch.threadControlBlock
    let addresses = try #require(tessera.threadTraceAddresses())
    #expect(addresses.ringBase == association.ringBase)
    #expect(addresses.enableMapBase == trace.enableMapBase)
  }
}

@Test func anUntracedSpawnPublishesNoTraceAddresses() throws {
  try withThreads(.blocksAbove) { tessera, seen, space, runtime, _ in
    let thread = try tessera.threadSpawn(entry: 0x5000, argument: 0, runtime: runtime)
    let launch = try #require(seen.created.first)
    #expect(thread.isValid)
    #expect(u64(launch.threadControlBlock, 48) == 0)
    #expect(u64(launch.threadControlBlock, 56) == 0)
    let state = u64(launch.threadControlBlock, ThreadControlBlock.libraryStateOffset)
    let ringOffset = try #require(MemoryLayout<ThreadRecord>.offset(of: \.traceRingBase))
    let mapOffset = try #require(MemoryLayout<ThreadRecord>.offset(of: \.traceEnableMapBase))
    #expect(u64(state, ringOffset) == 0)
    #expect(u64(state, mapOffset) == 0)
    seen.tlsBase = launch.threadControlBlock
    var discovered = false
    if let _ = tessera.threadTraceAddresses() { discovered = true }
    #expect(!discovered)
  }
}

@Test func theTraceEnableMapIsCreatedInitializedAndMadeReadOnlyInProcess() throws {
  try onEveryISA { tessera, seen in
    let space = AddressSpace(pageSize: 16_384)
    seen.rawAnswer = { space.answer($0, $1) }
    var machine = [UInt8](repeating: 0, count: MachineInfo.byteCount)
    machine.withUnsafeMutableBytes {
      Wire.put(UInt32(16_384), $0, 4)
      Wire.put(UInt32(1), $0, 8)
    }
    seen.info[InfoTopic.machine.rawValue] = machine

    let publication = try tessera.threadTraceEnableMapCreate()
    #expect(publication.memory.isValid)
    #expect(publication.base % UserTraceRingLayout.pageBytes == 0)
    #expect(publication.bytes == ThreadTraceConfiguration.enableMapBytes)
    #expect(space.mapped.count == 1 && space.mapped[0].length == 16_384)
    #expect(space.protected.count == 1)
    #expect(space.protected[0].base == publication.base && space.protected[0].length == 16_384)
    #expect(load(publication.base, Int(publication.bytes)).allSatisfy { $0 == 0 })
    #expect(space.closed.count == 1 && !space.closed.contains(publication.memory.raw))
  }
}

@Test func aDetachedTracedSpawnStillHasAssociationEvidence() throws {
  try withThreads(.blocksAbove) { tessera, seen, _, runtime, _ in
    guard
      let trace = ThreadTraceConfiguration(enableMapBase: 0x2_0000_0000, ringCapacity: 64),
      let traced = ThreadRuntime(
        side: runtime.side, pageSize: runtime.pageSize,
        defaultStackSize: runtime.defaultStackSize, stackProtector: runtime.stackProtector,
        images: runtime.images, trace: trace)
    else {
      Issue.record("no traced runtime")
      return
    }
    var options = ThreadOptions()
    options.detached = true
    let spawned = try tessera.threadSpawnTraced(
      entry: 0x5000, argument: 0, options: options, runtime: traced)
    let association = try #require(spawned.trace)
    #expect(!spawned.thread.isValid)
    #expect(association.threadId != 0 && association.ringMemory.isValid)
    #expect(seen.started.count == 1)
  }
}

@Test func anAlreadyRunningThreadCanAdoptAnInitializedTracedRing() throws {
  try onEveryISA { tessera, seen in
    let space = AddressSpace(pageSize: 16_384)
    seen.rawAnswer = { space.answer($0, $1) }
    guard let trace = ThreadTraceConfiguration(enableMapBase: 0x2_0000_0000, ringCapacity: 64)
    else {
      Issue.record("no trace configuration")
      return
    }
    let association = try tessera.threadTraceAdopt(trace: trace)
    #expect(association.threadId != 0 && association.ringMemory.isValid)
    #expect(association.ringBase % UserTraceRingLayout.pageBytes == 0)
    #expect(association.ringBytes == UserTraceRingLayout.regionBytes(capacity: 64))
    #expect(space.mapped.count == 1 && space.mapped[0].base == association.ringBase)
    let ring = UnsafeRawPointer(bitPattern: UInt(association.ringBase))!
    let header = UnsafeRawBufferPointer(start: ring, count: 16)
    #expect(Wire.u32(header, 0) == UserTraceRingLayout.magic)
    #expect(Wire.u32(header, 8) == 64)
    #expect(space.unmapped.isEmpty)
  }
}

// MARK: Current-thread control

/// Thread.yield, Thread.sleep, Thread.tlsBase and Thread.setTlsBase have no
/// handle or user-memory argument, but they still cross the same trap
/// decoder and provider boundary as every other call. These tests run the
/// typed methods on every instruction-set encoding against the kernel's own
/// `ThreadControlCalls` provider rather than treating the words as an
/// unowned raw call.
@Test func currentThreadControlCrossesTheKernelBoundaryOnEveryISA() throws {
  try onEveryISA { tessera, seen in
    #expect(tessera.threadTlsBase() == 0)

    let base: UInt64 = 0x0000_4000_2000_1000
    try tessera.threadSetTlsBase(base)
    #expect(seen.tlsBase == base)
    #expect(tessera.threadTlsBase() == base)

    #expect(seen.yields == 0)
    tessera.threadYield()
    #expect(seen.yields == 1)

    try tessera.threadSleep(deadline: 0x1020_3040_5060_7080)
    #expect(seen.sleeps == [0x1020_3040_5060_7080])
    #expect(seen.raw.isEmpty)
  }
}

@Test func currentThreadControlKeepsTheProvidersExactFailureMeaning() throws {
  try onEveryISA { tessera, seen in
    seen.cancelSleeps = true
    do throws(TesseraError) {
      try tessera.threadSleep(deadline: 777)
      Issue.record("a cancelled sleep was accepted")
    } catch {
      #expect(error.code == .cancelled && error.detail == 0)
    }
    #expect(seen.sleeps == [777])

    let base: UInt64 = 0x0000_5000_3000_7000
    try tessera.threadSetTlsBase(base)
    seen.refuseTlsBase = true
    do throws(TesseraError) {
      try tessera.threadSetTlsBase(0xFFFF_0000_0000_0000)
      Issue.record("a thread-pointer replacement the machine refused was accepted")
    } catch {
      #expect(error.code == .invalidArgument && error.detail == 0)
    }
    #expect(seen.tlsBase == base)
    #expect(seen.raw.isEmpty)
  }
}
