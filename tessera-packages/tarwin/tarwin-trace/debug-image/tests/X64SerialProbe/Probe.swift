// Section 28.5 on one CPU of QEMU's q35 machine: the debug image's polled
// 16550 serial driver and transport-independent debugger byte pump carry
// a real remote-protocol session over a real serial port and a real wire.
// The host is the debugger peer at the other end of QEMU's serial server:
// it speaks the remote serial protocol — feature negotiation, exact
// register reads and writes, exact memory reads and writes in
// hexadecimal and binary form, exact memory-search, memory-checksum
// and breakpoint-mutation evidence, exact target-architecture,
// register-metadata and target-description discovery, exact
// thread-inventory, selection, halt-reason, per-thread register and
// register-save/restore evidence, exact monitor-console and
// per-processor attribute evidence, exact chunked query-transfer,
// memory-map, region-info and JSON inventory evidence, exact batched
// memory reads, negotiated error details, an out-of-range refusal
// and detach —
// against the production packet parser, stop session and machine
// operations, then closes. The probe is the
// kernel, entered through PVH in long mode; the serial line has no
// handshake, checksum or retransmission of its own, so every framing,
// checksum and acknowledgement rule is the byte pump's, exercised against
// a peer the probe does not control.
//
// The probe's debuggee is a machine model with real memory: four
// processors, each with its own architecture-sized register window seeded per
// thread, and a flat 2,048-byte memory whose addresses are
// their offsets, all in ordinary RAM the probe owns. What the peer reads
// back is exactly what was written, so the wire evidence covers the whole
// path from serial register to protocol reply and back.
//
// The probe is the machine's firmware, so what firmware does for a kernel
// is done here and is not kernel functionality: measuring the time stamp
// counter's rate against the event timer, whose period the hardware
// itself states.
//
// A nonzero result of `probe_main` is the step that failed.

import TarwinDebugImage

@_extern(c, "probe_read32") func probeRead32(_ address: UInt64) -> UInt32
@_extern(c, "probe_write32") func probeWrite32(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_in8") func probeIn8(_ port: UInt32) -> UInt32
@_extern(c, "probe_out8") func probeOut8(_ port: UInt32, _ value: UInt32)
@_extern(c, "probe_counter") func probeCounter() -> UInt64

/// The machine's first serial port: byte-wide registers as consecutive I/O
/// ports from 0x3f8, where machine firmware has always put it.
private struct SerialPort: DebugSerialRegisters {
  func load(_ register: UInt8) -> UInt8 {
    UInt8(truncatingIfNeeded: probeIn8(0x3f8 &+ UInt32(register)))
  }
  func store(_ register: UInt8, _ value: UInt8) {
    probeOut8(0x3f8 &+ UInt32(register), UInt32(value))
  }
}

private func nanoseconds(frequency: UInt64) -> UInt64 {
  guard frequency != 0 else { return 0 }
  let count = probeCounter()
  return count / frequency &* 1_000_000_000
    &+ (count % frequency) &* 1_000_000_000 / frequency
}

/// The debuggee machine model: one flat register window per processor
/// and a flat memory in
/// ordinary RAM the probe owns, at physical addresses nothing else in the
/// machine uses. The machine's 256 MiB are identity-mapped, so these are
/// the addresses the probe reads and writes them through. A
/// remote-protocol memory address is an offset into the flat memory:
/// address zero is the window's first byte.
private let registerWindowAddress: UInt = 0x0f00_0000
/// The debuggee machine model's processors: four remote-protocol
/// threads, each with its own register window a fixed stride apart
/// inside the same machine RAM. Thread one's window begins at the
/// window base exactly as a one-processor model's did. The 512-byte
/// stride is outside every supported target register file and well
/// inside the 4-KiB register area, so one thread's bytes stay out of
/// every other thread's evidence even under an off-by-one dispatch.
private let probeThreadCount: UInt64 = 4
private let registerWindowStride: UInt64 = 0x200
private let memoryWindowAddress: UInt = 0x0f00_1000
private let memoryWindowBytes: UInt64 = 2048

/// The register windows' initial bytes — one per processor, seeded per
/// thread so the peer's evidence distinguishes the processors — and
/// the flat memory's initial bytes, in the exact patterns the peer
/// independently requires back.
private func registerSeed(_ thread: UInt64, _ index: UInt64) -> UInt8 {
  UInt8((index &* 29 &+ 3 &+ (thread &- 1) &* 53) & 0xff)
}
private func memorySeed(_ index: UInt64) -> UInt8 { UInt8((index &* 41 &+ 7) & 0xff) }

/// The machine's event timer, whose main counter period it states in
/// femtoseconds in the high half of its capabilities.
private let eventTimer: UInt64 = 0xfed0_0000

/// Measure the time stamp counter against fifty milliseconds of the event
/// timer. Zero means the machine states no counter period and calibration
/// cannot run.
private func measureFrequency() -> UInt64 {
  let femtoseconds = UInt64(probeRead32(eventTimer &+ 4))
  guard femtoseconds != 0 else { return 0 }
  probeWrite32(eventTimer &+ 0x10, probeRead32(eventTimer &+ 0x10) | 1)
  let span = 50_000_000_000_000 / femtoseconds
  let start = probeRead32(eventTimer &+ 0xf0)
  let counterStart = probeCounter()
  var elapsed: UInt32 = 0
  while UInt64(elapsed) < span {
    elapsed = probeRead32(eventTimer &+ 0xf0) &- start
  }
  let counted = probeCounter() &- counterStart
  let nanos = UInt64(elapsed) &* femtoseconds / 1_000_000
  guard nanos != 0 else { return 0 }
  return counted &* 1_000_000_000 / nanos
}

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  let frequency = measureFrequency()
  guard frequency != 0 else { return 8 }
  // Divisor one is the fastest the port runs; the wire's baud rate is a
  // host attachment detail, not protocol evidence.
  guard let line = PolledSerial16550(registers: SerialPort(), divisor: 1)
  else { return 1 }

  // The probe serves exactly one target architecture. Its byte count is
  // evaluated inside the machine entry point rather than through a global
  // initializer, so freestanding startup carries no runtime initialization.
  let targetArchitecture: DebugTargetArchitecture = .x64
  let registerByteCount: UInt64 = targetArchitecture.registerBytes

  guard let registerWindow = UnsafeMutableRawPointer(bitPattern: registerWindowAddress),
    let memoryWindow = UnsafeMutableRawPointer(bitPattern: memoryWindowAddress)
  else { return 2 }
  var index: UInt64 = 0
  var seedThread: UInt64 = 1
  while seedThread <= probeThreadCount {
    index = 0
    while index < registerByteCount {
      registerWindow.storeBytes(
        of: registerSeed(seedThread, index),
        toByteOffset: Int((seedThread &- 1) &* registerWindowStride &+ index), as: UInt8.self)
      index &+= 1
    }
    seedThread &+= 1
  }
  index = 0
  while index < memoryWindowBytes {
    memoryWindow.storeBytes(of: memorySeed(index), toByteOffset: Int(index), as: UInt8.self)
    index &+= 1
  }

  var transport = DebugTransport()
  var output = DebugOutputBuffer()
  var packetScratch = DebugPacketScratch()
  var stopRequests: UInt64 = 0
  var registerBytesRead: UInt64 = 0
  var registerBytesWritten: UInt64 = 0
  var memoryBytesRead: UInt64 = 0
  var memoryBytesWritten: UInt64 = 0
  var breakpointInsertions: UInt64 = 0
  var breakpointRemovals: UInt64 = 0
  var breakpointPresent = false
  var breakpointAddress: UInt64 = 0
  var selectedThread: UInt64 = 1
  var threadSelections: UInt64 = 0
  var perThreadBytesRead: UInt64 = 0
  var perThreadBytesWritten: UInt64 = 0

  // The wire protocol of the probe is the debugger's own: the production
  // byte pump parses framed remote-protocol packets out of the serial
  // line's byte stream and answers them against the machine model. The
  // peer independently requires exact register and memory bytes back, so
  // a byte damaged, dropped or reordered anywhere between the serial
  // register and the protocol reply fails the run on the host side.
  let start = nanoseconds(frequency: frequency)
  var sessionOpened = false
  var finished = false
  while nanoseconds(frequency: frequency) &- start < 100_000_000_000 {
    _ = pollDebugSerialTransport(
      line: line,
      transport: &transport, output: &output, scratch: &packetScratch,
      verifiedDebug: true, exclusiveTransport: true,
      stopAll: {
        stopRequests &+= 1
        return true
      },
      resumeAll: {},
      registerBytes: registerByteCount,
      getRegisterByte: { index in
        // Plain register packets act on the processor Hg last
        // selected: the selection is the machine model's own state,
        // exactly as the composition contract leaves it.
        registerBytesRead &+= 1
        return index < registerByteCount
          ? registerWindow.load(
            fromByteOffset: Int((selectedThread &- 1) &* registerWindowStride &+ index),
            as: UInt8.self) : 0
      },
      setRegisterByte: { index, value in
        guard index < registerByteCount else { return false }
        registerWindow.storeBytes(
          of: value,
          toByteOffset: Int((selectedThread &- 1) &* registerWindowStride &+ index),
          as: UInt8.self)
        registerBytesWritten &+= 1
        return true
      },
      threadRegisterByte: { thread, index in
        guard thread >= 1, thread <= probeThreadCount, index < registerByteCount
        else { return nil }
        perThreadBytesRead &+= 1
        return registerWindow.load(
          fromByteOffset: Int((thread &- 1) &* registerWindowStride &+ index),
          as: UInt8.self)
      },
      setThreadRegisterByte: { thread, index, value in
        guard thread >= 1, thread <= probeThreadCount, index < registerByteCount
        else { return false }
        registerWindow.storeBytes(
          of: value,
          toByteOffset: Int((thread &- 1) &* registerWindowStride &+ index),
          as: UInt8.self)
        perThreadBytesWritten &+= 1
        return true
      },
      threadProgramCounter: { thread in
        // The execution point is exact per-processor evidence: a
        // fixed function of the processor number rather than a
        // register window byte the debugger could rewrite, so the
        // stop reply's thread-pcs relation is machine evidence
        // rather than mutable register state.
        guard thread >= 1, thread <= probeThreadCount else { return nil }
        return thread &* 0x1000
      },
      readMemory: { address in
        guard address < memoryWindowBytes else { return nil }
        memoryBytesRead &+= 1
        return memoryWindow.load(fromByteOffset: Int(address), as: UInt8.self)
      },
      writeMemory: { address, value in
        guard address < memoryWindowBytes else { return false }
        memoryWindow.storeBytes(of: value, toByteOffset: Int(address), as: UInt8.self)
        memoryBytesWritten &+= 1
        return true
      },
      continueAll: { true },
      stepAll: { true },
      setBreakpoint: { type, address, kind in
        // The debuggee's breakpoint model is exact dispatch evidence:
        // one software breakpoint of kind 4 inside the flat memory.
        // Any other type, kind or address the packet parser hands down
        // is refused, so the peer's acceptance and refusal evidence
        // proves the exact tuple the wire carried.
        guard type == .software, kind == 4, address < memoryWindowBytes,
          !breakpointPresent
        else { return false }
        breakpointPresent = true
        breakpointAddress = address
        breakpointInsertions &+= 1
        return true
      },
      clearBreakpoint: { type, address, kind in
        guard type == .software, kind == 4, breakpointPresent,
          address == breakpointAddress
        else { return false }
        breakpointPresent = false
        breakpointRemovals &+= 1
        return true
      },
      targetXmlBytes: targetArchitecture.targetXmlBytes,
      targetXmlByte: { offset in targetArchitecture.targetXmlByte(offset) },
      targetArchitecture: targetArchitecture,
      threadCount: probeThreadCount,
      currentThread: 1,
      selectThread: { thread in
        // Hg's selection is exact dispatch evidence: only a
        // processor of the machine model may be selected, and
        // every accepted selection is counted so the probe
        // proves exactly how many selections the wire carried.
        guard thread >= 1, thread <= probeThreadCount else { return false }
        selectedThread = thread
        threadSelections &+= 1
        return true
      },
      registerSpan: { number -> (offset: UInt64, bytes: UInt64)? in
        // Register discovery, expedited stop evidence and program-counter
        // mutation all use the exact contiguous layout of the target
        // architecture whose bytes fill one processor's window.
        return targetArchitecture.registerSpan(number)
      },
      memoryMapRegionCount: 1,
      memoryMapRegion: { index -> (start: UInt64, length: UInt64, type: DebugMemoryType)? in
        // The flat memory window is the machine model's
        // one exact memory region: ram the debugger may
        // patch, after which the address space is a hole.
        guard index == 0 else { return nil }
        return (start: 0, length: memoryWindowBytes, type: DebugMemoryType.ram)
      })
    if transport.connected { sessionOpened = true }
    // Detach closes the byte pump inside the protocol processing; the
    // session is finished once the session the peer opened has been
    // opened and exactly closed again.
    if sessionOpened && !transport.connected {
      finished = true
      break
    }
  }
  guard sessionOpened else { return 3 }
  guard finished else { return 4 }
  // Connecting stopped the machine exactly once, and the peer's session
  // reached registers and memory in both directions.
  guard stopRequests == 1 else { return 5 }
  guard registerBytesRead > 0, registerBytesWritten > 0 else { return 6 }
  guard memoryBytesRead > 0, memoryBytesWritten > 0 else { return 7 }
  // The session inserted exactly one breakpoint and removed exactly the
  // one it inserted; every refusal the peer required never mutated the
  // machine model.
  guard breakpointInsertions == 1, breakpointRemovals == 1 else { return 8 }
  // The peer selected exactly two processors through Hg —
  // thread two, then thread one back; the any-thread spelling
  // never reached the model and out-of-inventory selections
  // were refused before it.
  guard threadSelections == 2 else { return 9 }
  // Explicit per-thread register evidence flowed in both
  // directions.
  guard perThreadBytesRead > 0, perThreadBytesWritten > 0 else { return 10 }
  return 0
}
