// Section 28.5 on one hart of QEMU's virt machine: the debug image's
// polled virtio-net driver and fixed TCP endpoint carry the debugger byte
// stream over a real device and a real wire. The host is the peer through
// QEMU's user networking: it resolves the endpoint's address with ARP,
// completes the TCP handshake, sends a fixed pattern the probe echoes byte
// for byte, reads the echo back exactly and closes. The probe is the
// kernel, in supervisor mode as the machine's SBI firmware enters it; the
// wire endpoint's retransmission, acknowledgement and teardown rules are
// exercised against a peer the probe does not control.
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
private let echoTotal: UInt64 = 2000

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
  let start = nanoseconds()
  var finished = false
  while nanoseconds() &- start < 100_000_000_000 {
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
        now: nanoseconds(),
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
      now: nanoseconds(), stream: &stream,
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
