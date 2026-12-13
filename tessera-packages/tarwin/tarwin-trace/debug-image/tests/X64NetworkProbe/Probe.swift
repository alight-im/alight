// Section 28.5 on one CPU of QEMU's q35 machine: the debug image's polled
// virtio-net driver, fixed TCP endpoint and transport-independent debugger
// byte pump carry a real remote-protocol session over a real device and a
// real wire. The host is the debugger peer through QEMU's user networking:
// it resolves the endpoint's address with ARP, completes the TCP handshake
// and speaks the remote serial protocol — feature negotiation, exact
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
// kernel, entered through PVH in long mode; the wire endpoint's
// retransmission, acknowledgement and teardown rules and the byte pump's
// framing are exercised against a peer the probe does not control.
//
// The probe's debuggee is a machine model with real memory: four
// processors, each with its own architecture-sized register window seeded per
// thread, and a flat 2,048-byte memory whose addresses are
// their offsets, all in ordinary RAM the probe owns. What the peer reads
// back is exactly what was written, so the wire evidence covers the whole
// path from device ring to protocol reply and back.
//
// The probe is the machine's firmware, so what firmware does for a kernel
// is done here and is not kernel functionality: finding the virtio network
// function through the PCI configuration mechanism, resolving the memory
// resources the firmware of the machine assigned it, enabling its memory
// decoding and measuring the time stamp counter's rate against the event
// timer, whose period the hardware itself states.
//
// A nonzero result of `probe_main` is the step that failed.

import TarwinDebugImage

@_extern(c, "probe_read8") func probeRead8(_ address: UInt64) -> UInt32
@_extern(c, "probe_read16") func probeRead16(_ address: UInt64) -> UInt32
@_extern(c, "probe_read32") func probeRead32(_ address: UInt64) -> UInt32
@_extern(c, "probe_write8") func probeWrite8(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_write16") func probeWrite16(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_write32") func probeWrite32(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_in32") func probeIn32(_ port: UInt32) -> UInt32
@_extern(c, "probe_out32") func probeOut32(_ port: UInt32, _ value: UInt32)
@_extern(c, "probe_counter") func probeCounter() -> UInt64
@_extern(c, "probe_work_address") func probeWorkAddress() -> UInt64
@_extern(c, "probe_work_bytes") func probeWorkBytes() -> UInt64
@_extern(c, "probe_scratch_address") func probeScratchAddress() -> UInt64
@_extern(c, "probe_scratch_bytes") func probeScratchBytes() -> UInt64

private struct Registers: PolledDeviceAccess {
  let frequency: UInt64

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
    guard frequency != 0 else { return }
    let start = probeCounter()
    let ticks = microseconds &* frequency / 1_000_000 &+ 1
    while probeCounter() &- start < ticks {}
  }
}

private func nanoseconds(frequency: UInt64) -> UInt64 {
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
/// machine uses. The machine's 256 MiB are identity-mapped, so these are
/// the addresses the probe reads and writes them through. A remote-protocol
/// memory address is an offset into the flat memory: address zero is the
/// window's first byte.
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

// MARK: The PCI configuration mechanism scan

/// One configuration-space dword. Mechanism 1 takes the bus, device,
/// function and aligned offset in the address port and answers at the data
/// port.
private func pciRead32(_ bus: UInt32, _ device: UInt32, _ function: UInt32, _ offset: UInt32)
  -> UInt32
{
  probeOut32(
    0xcf8,
    0x8000_0000 | bus << 16 | device << 11 | function << 8 | (offset & 0xfc))
  return probeIn32(0xcfc)
}

private func pciRead8(_ bus: UInt32, _ device: UInt32, _ function: UInt32, _ offset: UInt32)
  -> UInt32
{
  let word = pciRead32(bus, device, function, offset)
  return (word >> ((offset & 3) * 8)) & 0xff
}

/// Scan every bus, device and function for the virtio network function:
/// vendor 0x1af4 with the transitional or modern network device identity.
/// The machine's firmware has already assigned bus numbers, so a whole
/// scan needs no bridge recursion of its own.
private func findNetworkFunction() -> (UInt32, UInt32, UInt32)? {
  var bus: UInt32 = 0
  while bus < 256 {
    var device: UInt32 = 0
    while device < 32 {
      var function: UInt32 = 0
      while function < 8 {
        let identity = pciRead32(bus, device, function, 0)
        if identity & 0xffff == 0x1af4 {
          let product = identity >> 16
          if product == 0x1000 || product == 0x1041 {
            return (bus, device, function)
          }
        }
        function &+= 1
      }
      device &+= 1
    }
    bus &+= 1
  }
  return nil
}

/// The machine-memory base of one base address register, or nothing when
/// the register is a port resource or unassigned.
private func memoryResource(_ bus: UInt32, _ device: UInt32, _ function: UInt32, _ index: UInt32)
  -> UInt64?
{
  let low = pciRead32(bus, device, function, 0x10 &+ index &* 4)
  guard low & 1 == 0, low & 0xffff_fff0 != 0 else { return nil }
  if (low >> 1) & 3 == 2 {
    let high = pciRead32(bus, device, function, 0x10 &+ index &* 4 &+ 4)
    return (UInt64(high) << 32) | UInt64(low & 0xffff_fff0)
  }
  return UInt64(low & 0xffff_fff0)
}

/// Walk the function's capability list for the virtio vendor capabilities
/// and resolve each against the memory resources the firmware assigned.
/// The common configuration, the notification area with its multiplier and
/// the device configuration are all required; anything missing, malformed
/// or in a port resource is not a device the driver can use.
private func resolveVirtioPci(_ bus: UInt32, _ device: UInt32, _ function: UInt32)
  -> PolledVirtioTransport?
{
  let status = pciRead32(bus, device, function, 4) >> 16
  guard status & 0x10 != 0 else { return nil }
  var common: UInt64 = 0
  var notify: UInt64 = 0
  var deviceArea: UInt64 = 0
  var multiplier: UInt32 = 0
  var pointer = pciRead8(bus, device, function, 0x34) & 0xfc
  var steps = 0
  while pointer != 0, steps < 32 {
    steps &+= 1
    if pciRead8(bus, device, function, pointer) == 0x09 {
      let kind = pciRead8(bus, device, function, pointer &+ 3)
      let bar = pciRead8(bus, device, function, pointer &+ 4)
      let offset = UInt64(pciRead32(bus, device, function, pointer &+ 8))
      if bar < 6, let base = memoryResource(bus, device, function, bar) {
        switch kind {
        case 1: common = base &+ offset
        case 2:
          notify = base &+ offset
          multiplier = pciRead32(bus, device, function, pointer &+ 16)
        case 4: deviceArea = base &+ offset
        default: break
        }
      }
    }
    pointer = pciRead8(bus, device, function, pointer &+ 1) & 0xfc
  }
  guard common != 0, notify != 0, deviceArea != 0, multiplier != 0 else { return nil }
  // Memory decoding and bus mastering are part of resource resolution: the
  // rings the driver publishes must be reachable both ways.
  let command = pciRead32(bus, device, function, 4)
  probeOut32(
    0xcf8, 0x8000_0000 | bus << 16 | device << 11 | function << 8 | 4)
  probeOut32(0xcfc, command | 6)
  return .pci(
    common: common, notify: notify, notifyMultiplier: multiplier, device: deviceArea)
}

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  let frequency = measureFrequency()
  guard frequency != 0 else { return 14 }
  guard let workBase = UnsafeMutableRawPointer(bitPattern: UInt(probeWorkAddress())),
    let work = PolledWorkArea(
      base: workBase, bus: probeWorkAddress(), bytes: probeWorkBytes())
  else { return 2 }
  guard let scratchBase = UnsafeMutableRawPointer(bitPattern: UInt(probeScratchAddress()))
  else { return 3 }
  let scratch = UnsafeMutableRawBufferPointer(start: scratchBase, count: Int(probeScratchBytes()))

  guard let (bus, deviceNumber, function) = findNetworkFunction() else { return 15 }
  guard let deviceTransport = resolveVirtioPci(bus, deviceNumber, function) else { return 16 }

  let access = Registers(frequency: frequency)
  guard var device = PolledVirtioNet(access: access, transport: deviceTransport, work: work)
  else { return 4 }
  guard scratch.count >= Int(device.maximumFrameBytes) else { return 5 }

  // The probe serves exactly one target architecture. Its byte count is
  // evaluated inside the machine entry point rather than through a global
  // initializer, so freestanding startup carries no runtime initialization.
  let targetArchitecture: DebugTargetArchitecture = .x64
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
  let start = nanoseconds(frequency: frequency)
  var sessionOpened = false
  var finished = false
  while nanoseconds(frequency: frequency) &- start < 100_000_000_000 {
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
        now: nanoseconds(frequency: frequency),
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
      now: nanoseconds(frequency: frequency),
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
