// Section 28.5 on one hart of QEMU's virt machine: the debug image's
// polled virtio-net driver, fixed TCP endpoint and transport-independent
// debugger byte pump carry a real remote-protocol session over a real
// device and a real wire. The host is the debugger peer through QEMU's
// user networking: it resolves the endpoint's address with ARP, completes
// the TCP handshake and speaks the remote serial protocol — feature
// negotiation, exact register reads and writes, exact memory reads and
// writes in hexadecimal and binary form, exact memory-search,
// memory-checksum and breakpoint-mutation evidence, an out-of-range
// refusal and detach — against the production packet parser, stop
// session and machine operations, then closes. The
// probe is the kernel, in supervisor mode as the machine's SBI firmware
// enters it; the wire endpoint's retransmission, acknowledgement and
// teardown rules and the byte pump's framing are exercised against a peer
// the probe does not control.
//
// The probe's debuggee is a machine model with real memory: a fixed
// 128-byte register file and a flat 2,048-byte memory whose addresses are
// their offsets, both in ordinary RAM the probe owns. What the peer reads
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
/// The debuggee machine model: a fixed register file and a flat memory in
/// ordinary RAM the probe owns, at physical addresses nothing else in the
/// machine uses: the machine's 128 MiB start at 0x8000_0000, so these sit
/// inside the last megabyte, above everything the image occupies. A
/// remote-protocol memory address is an offset into the flat memory:
/// address zero is the window's first byte.
private let registerWindowAddress: UInt = 0x87f0_0000
private let registerByteCount: UInt64 = 128
private let memoryWindowAddress: UInt = 0x87f0_1000
private let memoryWindowBytes: UInt64 = 2048

/// The register file's initial bytes and the flat memory's initial bytes,
/// in the exact patterns the peer independently requires back.
private func registerSeed(_ index: UInt64) -> UInt8 { UInt8((index &* 29 &+ 3) & 0xff) }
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

  guard let registerWindow = UnsafeMutableRawPointer(bitPattern: registerWindowAddress),
    let memoryWindow = UnsafeMutableRawPointer(bitPattern: memoryWindowAddress)
  else { return 17 }
  var index: UInt64 = 0
  while index < registerByteCount {
    registerWindow.storeBytes(of: registerSeed(index), toByteOffset: Int(index), as: UInt8.self)
    index &+= 1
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
          registerBytesRead &+= 1
          return index < registerByteCount
            ? registerWindow.load(fromByteOffset: Int(index), as: UInt8.self) : 0
        },
        setRegisterByte: { index, value in
          guard index < registerByteCount else { return false }
          registerWindow.storeBytes(of: value, toByteOffset: Int(index), as: UInt8.self)
          registerBytesWritten &+= 1
          return true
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
  return 0
}
