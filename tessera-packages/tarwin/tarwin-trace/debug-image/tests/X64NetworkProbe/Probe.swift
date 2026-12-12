// Section 28.5 on one CPU of QEMU's q35 machine: the debug image's polled
// virtio-net driver and fixed TCP endpoint carry the debugger byte stream
// over a real device and a real wire. The host is the peer through QEMU's
// user networking: it resolves the endpoint's address with ARP, completes
// the TCP handshake, sends a fixed pattern the probe echoes byte for byte,
// reads the echo back exactly and closes. The probe is the kernel, entered
// through PVH in long mode; the wire endpoint's retransmission,
// acknowledgement and teardown rules are exercised against a peer the
// probe does not control.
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
private let echoTotal: UInt64 = 2000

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
  guard let transport = resolveVirtioPci(bus, deviceNumber, function) else { return 16 }

  let access = Registers(frequency: frequency)
  guard var device = PolledVirtioNet(access: access, transport: transport, work: work)
  else { return 4 }
  guard scratch.count >= Int(device.maximumFrameBytes) else { return 5 }

  var endpoint = DebugNetworkEndpoint(
    configuration: DebugNetworkConfiguration(
      localMAC: device.mac, localIPv4: guestIPv4, port: listenPort,
      initialSequence: 0x2457_9bdf))
  var stream = DebugOutputBuffer()
  var connected = false
  var disconnected = false
  var echoed: UInt64 = 0
  var transmitFailed = false

  // The wire protocol of the probe: every byte the peer writes is echoed
  // back unchanged. Echoing inside the receive ordering proves the byte
  // stream in both directions with no interpretation of its own.
  let start = nanoseconds(frequency: frequency)
  var finished = false
  while nanoseconds(frequency: frequency) &- start < 100_000_000_000 {
    if device.failed { return 6 }
    switch device.receiveFrame(into: scratch) {
    case .failed:
      return 7
    case .frame(let bytes):
      endpoint.receiveFrame(
        length: bytes,
        byte: { index in
          index < UInt64(scratch.count)
            ? scratch.load(fromByteOffset: Int(index), as: UInt8.self) : 0
        },
        now: nanoseconds(frequency: frequency),
        stream: &stream,
        connect: {
          if connected { return false }
          connected = true
          return true
        },
        disconnect: { disconnected = true },
        receiveByte: { byte, output in
          output.write(byte)
          echoed &+= 1
        },
        emitFrame: { length, byte in
          if !device.transmitFrame(length: length, byte: byte) {
            transmitFailed = true
          }
        })
    case .empty:
      break
    }
    endpoint.poll(
      now: nanoseconds(frequency: frequency), stream: &stream,
      disconnect: { disconnected = true },
      emitFrame: { length, byte in
        if !device.transmitFrame(length: length, byte: byte) {
          transmitFailed = true
        }
      })
    if stream.overflowed { return 8 }
    if transmitFailed { return 9 }
    // The peer closes after exactly the pattern's bytes came back. Finished
    // means the whole echo crossed the wire and the teardown completed.
    if disconnected {
      finished = echoed == echoTotal
      break
    }
  }
  guard connected else { return 11 }
  guard disconnected else { return 12 }
  guard finished else { return 13 }
  return 0
}
