// Section 28.5 on one CPU of QEMU's virt machine: the debug image's
// polled PL011 serial driver and transport-independent debugger byte pump
// carry a real remote-protocol session over a real serial port and a real
// wire. The host is the debugger peer at the other end of QEMU's serial
// server: it speaks the remote serial protocol — feature negotiation,
// exact register reads and writes, exact memory reads and writes in
// hexadecimal and binary form, exact memory-search, memory-checksum
// and breakpoint-mutation evidence, an out-of-range refusal and detach —
// against the production packet parser, stop session and machine
// operations, then closes. The probe is the
// kernel, in EL2; the serial line has no handshake, checksum or
// retransmission of its own, so every framing, checksum and
// acknowledgement rule is the byte pump's, exercised against a peer the
// probe does not control.
//
// The probe's debuggee is a machine model with real memory: a fixed
// 128-byte register file and a flat 2,048-byte memory whose addresses are
// their offsets, both in ordinary RAM the probe owns. What the peer reads
// back is exactly what was written, so the wire evidence covers the whole
// path from serial register to protocol reply and back.
//
// A nonzero result of `probe_main` is the step that failed.

import TarwinDebugImage

@_extern(c, "probe_read32") func probeRead32(_ address: UInt64) -> UInt32
@_extern(c, "probe_write32") func probeWrite32(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_counter") func probeCounter() -> UInt64
@_extern(c, "probe_counter_frequency") func probeCounterFrequency() -> UInt64

/// The machine's PL011: word registers at word-aligned byte offsets from
/// 0x0900_0000 on a 24 MHz clock, the serial port QEMU's virt machine
/// wires as its first serial port and the UART of the device-tree machines
/// the port driver exists for.
private struct SerialPort: DebugSerialWordRegisters {
  func load(_ offset: UInt32) -> UInt32 {
    probeRead32(0x0900_0000 &+ UInt64(offset))
  }
  func store(_ offset: UInt32, _ value: UInt32) {
    probeWrite32(0x0900_0000 &+ UInt64(offset), value)
  }
}

private func nanoseconds() -> UInt64 {
  let frequency = probeCounterFrequency()
  guard frequency != 0 else { return 0 }
  let count = probeCounter()
  return count / frequency &* 1_000_000_000
    &+ (count % frequency) &* 1_000_000_000 / frequency
}

/// The debuggee machine model: a fixed register file and a flat memory in
/// ordinary RAM the probe owns, at physical addresses nothing else in the
/// machine uses: the machine's 128 MiB start at 0x4000_0000, so these sit
/// inside the last megabyte, above everything the image occupies. A
/// remote-protocol memory address is an offset into the flat memory:
/// address zero is the window's first byte.
private let registerWindowAddress: UInt = 0x47f0_0000
private let registerByteCount: UInt64 = 128
private let memoryWindowAddress: UInt = 0x47f0_1000
private let memoryWindowBytes: UInt64 = 2048

/// The register file's initial bytes and the flat memory's initial bytes,
/// in the exact patterns the peer independently requires back.
private func registerSeed(_ index: UInt64) -> UInt8 { UInt8((index &* 29 &+ 3) & 0xff) }
private func memorySeed(_ index: UInt64) -> UInt8 { UInt8((index &* 41 &+ 7) & 0xff) }

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  // The machine's serial clock is the twenty-four megahertz the virt
  // machine gives its PL011; 115,200 baud is the rate the machine's
  // serial compositions run at.
  guard let line = PolledSerialPL011(
    registers: SerialPort(), clockHertz: 24_000_000, bitsPerSecond: 115_200)
  else { return 1 }

  guard let registerWindow = UnsafeMutableRawPointer(bitPattern: registerWindowAddress),
    let memoryWindow = UnsafeMutableRawPointer(bitPattern: memoryWindowAddress)
  else { return 2 }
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

  // The wire protocol of the probe is the debugger's own: the production
  // byte pump parses framed remote-protocol packets out of the serial
  // line's byte stream and answers them against the machine model. The
  // peer independently requires exact register and memory bytes back, so
  // a byte damaged, dropped or reordered anywhere between the serial
  // register and the protocol reply fails the run on the host side.
  let start = nanoseconds()
  var sessionOpened = false
  var finished = false
  while nanoseconds() &- start < 100_000_000_000 {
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
  return 0
}
