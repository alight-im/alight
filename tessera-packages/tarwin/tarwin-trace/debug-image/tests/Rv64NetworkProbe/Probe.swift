// Section 28.5 on one hart of QEMU's virt machine: the debug image's
// polled virtio-net driver, fixed TCP endpoint and transport-independent
// debugger byte pump carry a real remote-protocol session over a real
// device and a real wire. The host is the debugger peer through QEMU's
// user networking: it resolves the endpoint's address with ARP, completes
// the TCP handshake and speaks the remote serial protocol — feature
// negotiation, exact register reads and writes, exact memory reads and
// writes in hexadecimal and binary form, exact memory-search,
// memory-checksum and breakpoint-mutation evidence, exact
// target-architecture, register-metadata and target-description discovery,
// exact thread-inventory, selection, halt-reason, per-thread register and
// register-save/restore evidence, exact monitor-console and per-processor
// attribute evidence, exact chunked query-transfer, memory-map,
// region-info and JSON inventory evidence, exact batched memory reads,
// negotiated error details, an out-of-range refusal and detach — against the production packet parser, stop
// session and machine operations, then closes. The
// probe is the kernel, in supervisor mode as the machine's SBI firmware
// enters it; the wire endpoint's retransmission, acknowledgement and
// teardown rules and the byte pump's framing are exercised against a peer
// the probe does not control.
//
// The probe's debuggee is a machine model with real memory: four
// processors, each with its own architecture-sized register window seeded per
// thread, and a flat 2,048-byte memory whose addresses are
// their offsets, all in ordinary RAM the probe owns. What the peer reads
// back is exactly what was written, so the wire evidence covers the whole
// path from device ring to protocol reply and back.
//
// A nonzero result of `probe_main` is the step that failed.

import TarwinDebugImage

@_extern(c, "probe_read8") func probeRead8(_ address: UInt64) -> UInt32
@_extern(c, "probe_read16") func probeRead16(_ address: UInt64) -> UInt32
@_extern(c, "probe_read32") func probeRead32(_ address: UInt64) -> UInt32
@_extern(c, "probe_write8") func probeWrite8(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_write16") func probeWrite16(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_write32") func probeWrite32(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_counter") func probeCounter() -> UInt64
@_extern(c, "probe_counter_frequency") func probeCounterFrequency() -> UInt64
@_extern(c, "probe_work_address") func probeWorkAddress() -> UInt64
@_extern(c, "probe_work_bytes") func probeWorkBytes() -> UInt64
@_extern(c, "probe_scratch_address") func probeScratchAddress() -> UInt64
@_extern(c, "probe_scratch_bytes") func probeScratchBytes() -> UInt64

private struct Registers: PolledDeviceAccess {
  func load(_ address: UInt64, width: UInt8) -> UInt32 {
    switch width {
    case 1: return probeRead8(address)
    case 2: return probeRead16(address)
    default: return probeRead32(address)
    }
  }
  func store(_ address: UInt64, width: UInt8, _ value: UInt32) {
    switch width {
    case 1: probeWrite8(address, value)
    case 2: probeWrite16(address, value)
    default: probeWrite32(address, value)
    }
  }
  func stall(microseconds: UInt64) {
    let frequency = probeCounterFrequency()
    guard frequency != 0 else { return }
    let start = probeCounter()
    let ticks = microseconds &* frequency / 1_000_000 &+ 1
    while probeCounter() &- start < ticks {}
  }
}

private func nanoseconds() -> UInt64 {
  let frequency = probeCounterFrequency()
  guard frequency != 0 else { return 0 }
  let count = probeCounter()
  return count / frequency &* 1_000_000_000
    &+ (count % frequency) &* 1_000_000_000 / frequency
}

/// QEMU's user networking puts the guest at this address; the forwarded
/// host connection arrives as an ordinary peer. The endpoint's identity is
/// the device's configured MAC and this fixed guest address, exactly as a
/// debug image's composition would fix them.
private let guestIPv4: UInt32 = 0x0a00_020f
private let listenPort: UInt16 = 2159
/// The debuggee machine model: one flat register window per processor
/// and a flat memory in
/// ordinary RAM the probe owns, at physical addresses nothing else in the
/// machine uses: the machine's 128 MiB start at 0x8000_0000, so these sit
/// inside the last megabyte, above everything the image occupies. A
/// remote-protocol memory address is an offset into the flat memory:
/// address zero is the window's first byte.
private let registerWindowAddress: UInt = 0x87f0_0000
/// The debuggee machine model's processors: four remote-protocol
/// threads, each with its own register window a fixed stride apart
/// inside the same machine RAM. Thread one's window begins at the
/// window base exactly as a one-processor model's did. The 512-byte
/// stride is outside every supported target register file and well
/// inside the 4-KiB register area, so one thread's bytes stay out of
/// every other thread's evidence even under an off-by-one dispatch.
private let probeThreadCount: UInt64 = 4
private let registerWindowStride: UInt64 = 0x200
private let memoryWindowAddress: UInt = 0x87f0_1000
private let memoryWindowBytes: UInt64 = 2048

/// The register windows' initial bytes — one per processor, seeded per
/// thread so the peer's evidence distinguishes the processors — and
/// the flat memory's initial bytes, in the exact patterns the peer
/// independently requires back.
private func registerSeed(_ thread: UInt64, _ index: UInt64) -> UInt8 {
  UInt8((index &* 29 &+ 3 &+ (thread &- 1) &* 53) & 0xff)
}
private func memorySeed(_ index: UInt64) -> UInt8 { UInt8((index &* 41 &+ 7) & 0xff) }

/// Scan QEMU virt's virtio-mmio slots for the version 2 network device.
/// The rv64 machine's eight slots begin at 0x1000_1000, one 4,096-byte
/// register page apart.
private func findNetworkDevice() -> UInt64? {
  var slot: UInt64 = 0
  while slot < 8 {
    let base: UInt64 = 0x1000_1000 &+ slot &* 0x1000
    if probeRead32(base) == 0x7472_6976, probeRead32(base &+ 4) == 2,
      probeRead32(base &+ 8) == 1
    {
      return base
    }
    slot &+= 1
  }
  return nil
}

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  guard let deviceBase = findNetworkDevice() else { return 1 }
  guard let workBase = UnsafeMutableRawPointer(bitPattern: UInt(probeWorkAddress())),
    let work = PolledWorkArea(
      base: workBase, bus: probeWorkAddress(), bytes: probeWorkBytes())
  else { return 2 }
  guard let scratchBase = UnsafeMutableRawPointer(bitPattern: UInt(probeScratchAddress()))
  else { return 3 }
  let scratch = UnsafeMutableRawBufferPointer(start: scratchBase, count: Int(probeScratchBytes()))

  let access = Registers()
  guard var device = PolledVirtioNet(
    access: access, transport: .mmio(base: deviceBase), work: work)
  else { return 4 }
  guard scratch.count >= Int(device.maximumFrameBytes) else { return 5 }

  // The probe serves exactly one target architecture. Its byte count is
  // evaluated inside the machine entry point rather than through a global
  // initializer, so freestanding startup carries no runtime initialization.
  let targetArchitecture: DebugTargetArchitecture = .rv64
  let registerByteCount: UInt64 = targetArchitecture.registerBytes

  guard let registerWindow = UnsafeMutableRawPointer(bitPattern: registerWindowAddress),
    let memoryWindow = UnsafeMutableRawPointer(bitPattern: memoryWindowAddress)
  else { return 17 }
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

  var endpoint = DebugNetworkEndpoint(
    configuration: DebugNetworkConfiguration(
      localMAC: device.mac, localIPv4: guestIPv4, port: listenPort,
      initialSequence: 0x2457_9bdf))
  var transport = DebugTransport()
  var packetScratch = DebugPacketScratch()
  var stream = DebugOutputBuffer()
  var transmitFailed = false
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
  // byte pump parses framed remote-protocol packets out of the production
  // TCP endpoint's byte stream and answers them against the machine model.
  // The peer independently requires exact register and memory bytes back,
  // so a byte damaged or reordered anywhere between the device ring and
  // the protocol reply fails the run on the host side.
  let start = nanoseconds()
  var sessionOpened = false
  var finished = false
  while nanoseconds() &- start < 100_000_000_000 {
    if device.failed { return 6 }
    switch device.receiveFrame(into: scratch) {
    case .failed:
      return 7
    case .frame(let bytes):
      _ = receiveDebugNetworkTransportFrame(
        length: bytes,
        byte: { index in
          index < UInt64(scratch.count)
            ? scratch.load(fromByteOffset: Int(index), as: UInt8.self) : 0
        },
        now: nanoseconds(),
        endpoint: &endpoint, transport: &transport, stream: &stream,
        scratch: &packetScratch,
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
        },
        emitFrame: { length, byte in
          if !device.transmitFrame(length: length, byte: byte) {
            transmitFailed = true
          }
        })
    case .empty:
      break
    }
    pollDebugNetworkTransport(
      now: nanoseconds(),
      endpoint: &endpoint, transport: &transport, stream: &stream,
      resumeAll: {},
      emitFrame: { length, byte in
        if !device.transmitFrame(length: length, byte: byte) {
          transmitFailed = true
        }
      })
    if stream.overflowed { return 8 }
    if transmitFailed { return 9 }
    if transport.connected { sessionOpened = true }
    // Detach closes the byte pump inside the protocol processing; the
    // session is finished once the connection the peer opened has been
    // opened and exactly closed again.
    if sessionOpened && !transport.connected {
      finished = true
      break
    }
  }
  guard sessionOpened else { return 11 }
  guard finished else { return 12 }
  // Connecting stopped the machine exactly once, and the peer's session
  // reached registers and memory in both directions.
  guard stopRequests == 1 else { return 13 }
  guard registerBytesRead > 0, registerBytesWritten > 0 else { return 18 }
  guard memoryBytesRead > 0, memoryBytesWritten > 0 else { return 19 }
  // The session inserted exactly one breakpoint and removed exactly the
  // one it inserted; every refusal the peer required never mutated the
  // machine model.
  guard breakpointInsertions == 1, breakpointRemovals == 1 else { return 20 }
  // The peer selected exactly two processors through Hg —
  // thread two, then thread one back; the any-thread spelling
  // never reached the model and out-of-inventory selections
  // were refused before it.
  guard threadSelections == 2 else { return 21 }
  // Explicit per-thread register evidence flowed in both
  // directions.
  guard perThreadBytesRead > 0, perThreadBytesWritten > 0 else { return 22 }
  return 0
}
