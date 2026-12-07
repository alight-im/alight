import TarwinDeviceKit
import Usb4
import UsbHost

// A simulated USB4 host interface and router network, for tests: memory the
// driver and the interface share, a register block implementing the NHI
// ring mechanics, and routers that answer configuration-space accesses and
// raise hot-plug events.

/// Flat memory both sides share. Addresses are offsets.
public final class SimulatedMemory: UsbDmaMemory {
  public var bytes: [UInt8]
  private var nextFree = 0
  /// Write or read counts, for tests that watch the cost of things.
  public private(set) var operations = 0

  public init(bytes: Int = 1 << 20) {
    self.bytes = [UInt8](repeating: 0, count: bytes)
  }

  public func allocate(bytes count: Int) -> Result<UInt64, DriverError> {
    let aligned = (nextFree + 4095) / 4096 * 4096
    guard aligned + count <= bytes.count else { return .failure(.outOfMemory) }
    nextFree = aligned + count
    return .success(UInt64(aligned))
  }

  public func release(_ address: UInt64, bytes: Int) {}

  public func read(_ address: UInt64, count: Int) -> Result<[UInt8], DriverError> {
    operations += 1
    guard address + UInt64(count) <= UInt64(bytes.count) else { return .failure(.invalidRequest("out of range")) }
    return .success(Array(bytes[Int(address)..<Int(address) + count]))
  }

  public func write(_ address: UInt64, _ data: [UInt8]) -> Result<Void, DriverError> {
    operations += 1
    guard address + UInt64(data.count) <= UInt64(bytes.count) else { return .failure(.invalidRequest("out of range")) }
    bytes.replaceSubrange(Int(address)..<Int(address) + data.count, with: data)
    return .success(())
  }
}

/// One router of the network: its ports and their configuration spaces.
public final class SimulatedRouter {
  public let route: Usb4Route
  public var ports: [Int: SimulatedPort] = [:]
  /// The router configuration space, dwords.
  public var routerSpace: [UInt32]
  /// The byte image the router's DROM_READ operation serves. Nil models a
  /// router that legitimately does not implement DROM access.
  public var dromBytes: [UInt8]?
  /// When true a started router operation never clears OV, modelling a
  /// router-local operation engine that dies after accepting the operation.
  public var operationsNeverComplete = false
  /// Frames this router wants the host interface to deliver (events).
  public var outbox: [(type: Usb4PacketType, packet: Usb4Packet)] = []

  public init(route: Usb4Route, portCount: Int, depth: Int, upstreamPort: Int = 0) {
    self.route = route
    var space = [UInt32](repeating: 0, count: 256)
    space[0] = 0x15ec << 16 | 0x8086  // vendor Intel low, device high
    space[1] =
      UInt32(8) | UInt32(upstreamPort & 0x3f) << 8 | UInt32(portCount & 0x3f) << 14
      | UInt32(depth & 7) << 20 | UInt32(1) << 24
    space[2] = UInt32(truncatingIfNeeded: route.raw)
    space[3] = UInt32(truncatingIfNeeded: route.raw >> 32) & 0x7fff_ffff | 1 << 31
    // A deterministic router-unique fixture identity in ROUTER_CS_7/8.
    // Tests override it when identity itself is the behavior under test.
    let uid = UInt64(0x4d15_ec00_0000_0000) | route.raw
    space[7] = UInt32(truncatingIfNeeded: uid)
    space[8] = UInt32(truncatingIfNeeded: uid >> 32)
    routerSpace = space
    for number in 0...portCount {
      ports[number] = SimulatedPort(number: number)
    }
    // Port 0 of every router is the upstream lane port but the host
    // router's, whose port 0 is inactive in this model.
    if route != .host, let up = ports[0] {
      up.type = .lane
      up.linkUp = true
    }
  }
}

public final class SimulatedPort {
  public let number: Int
  public var type: Usb4AdapterType = .inactive
  /// The adapter configuration space, dwords.
  public var space: [UInt32] = [UInt32](repeating: 0, count: 256)
  /// The HOPS configuration space: two dwords per entry by input hop ID.
  public var hops: [Int: [UInt32]] = [:]
  /// Lane ports: whether a trained link is up, and what it connects.
  public var linkUp = false
  public var linkPartner: (router: Usb4Route, port: Int)?
  /// DisplayPort OUT adapters: whether the connection-manager handshake is
  /// answered. A test clears this to model a display adapter that never
  /// becomes ready for the capability exchange.
  public var answersDisplayPortHandshake = true

  public init(number: Int) {
    self.number = number
    space[0] = 0x15ec << 16 | 0x8086
    space[3] = UInt32(number) << 20
    // ADP_CS_5: input and output HopIDs through 31.
    space[5] = 31 | 31 << 11
  }

  /// Writes the adapter type into dword 2 where the hardware has it.
  public func publishType() {
    space[2] = type.rawValue & 0xff_ffff | UInt32(1) << 24
  }
}

/// The network: routers keyed by route, answering configuration accesses.
public final class SimulatedNetwork {
  public var routers: [UInt64: SimulatedRouter] = [:]
  /// Accesses answered, for cost tests.
  public private(set) var accesses = 0
  /// When true, nothing answers at all, as a fabric whose link is dead.
  public var silent = false

  public init() {}

  public func add(_ router: SimulatedRouter) {
    routers[router.route.raw] = router
    for port in router.ports.values { port.publishType() }
  }

  /// Links two lane ports both ways and has both routers raise a plug
  /// event for the port.
  public func plug(_ a: (route: Usb4Route, port: Int), _ b: (route: Usb4Route, port: Int)) {
    for (end, other) in [(a, b), (b, a)] {
      guard let router = routers[end.route.raw], let port = router.ports[end.port] else { continue }
      port.type = .lane
      port.linkUp = true
      port.linkPartner = (other.route, other.port)
      port.publishType()
      // LANE_ADP_CS_1: current speed gen3 (0x4 at bits 19:16), dual width
      // (0x2 at bits 25:20).
      port.space[1] = 0x4 << 16 | 0x2 << 20
      router.outbox.append((.event, .plugEvent(route: end.route, port: UInt8(end.port), unplug: false)))
    }
  }

  public func unplug(_ a: (route: Usb4Route, port: Int), _ b: (route: Usb4Route, port: Int)) {
    for (end, _) in [(a, b), (b, a)] {
      guard let router = routers[end.route.raw], let port = router.ports[end.port] else { continue }
      port.linkUp = false
      port.linkPartner = nil
      port.space[1] = 0
      router.outbox.append((.event, .plugEvent(route: end.route, port: UInt8(end.port), unplug: true)))
    }
  }

  /// Answers one control packet, or returns an error packet for it.
  public func answer(_ packet: Usb4Packet) -> (type: Usb4PacketType, packet: Usb4Packet)? {
    guard !silent else { return nil }
    accesses += 1
    switch packet {
    case let .readRequest(route, port, space, offset, length, seq):
      guard let router = routers[route.raw] else {
        return (.error, .error(route: .host, error: .portNotConnected, port: port, pg: 0))
      }
      guard let words = read(space: space, port: port, router: router, offset: offset, length: length)
      else {
        return (.error, .error(route: .host, error: .invalidConfigSpace, port: port, pg: 0))
      }
      // A read is answered in the write shape, data following the address.
      return (
        .write,
        .writeRequest(
          route: route, port: port, space: space, offset: offset, length: length, seq: seq,
          data: words))
    case let .writeRequest(route, port, space, offset, length, seq, data):
      guard let router = routers[route.raw] else {
        return (.error, .error(route: .host, error: .portNotConnected, port: port, pg: 0))
      }
      guard write(space: space, port: port, router: router, offset: offset, data: data) else {
        return (.error, .error(route: .host, error: .invalidConfigSpace, port: port, pg: 0))
      }
      return (.read, .readRequest(route: route, port: port, space: space, offset: offset, length: length, seq: seq))
    default:
      return nil
    }
  }

  private func read(space: Usb4ConfigSpace, port: UInt8, router: SimulatedRouter, offset: Int, length: Int)
    -> [UInt32]?
  {
    switch space {
    case .router:
      let backing = router.routerSpace
      guard length > 0, offset >= 0, offset + length <= backing.count else { return nil }
      return Array(backing[offset..<offset + length])
    case .port:
      guard let adapter = router.ports[Int(port)] else { return nil }
      let backing = adapter.space
      guard length > 0, offset >= 0, offset + length <= backing.count else { return nil }
      return Array(backing[offset..<offset + length])
    case .hops:
      guard let adapter = router.ports[Int(port)], length > 0, length % 2 == 0, offset % 2 == 0
      else { return nil }
      var out: [UInt32] = []
      for index in stride(from: offset, to: offset + length, by: 2) {
        out.append(contentsOf: adapter.hops[index] ?? [0, 0])
      }
      return out
    default:
      return nil
    }
  }

  private func write(space: Usb4ConfigSpace, port: UInt8, router: SimulatedRouter, offset: Int, data: [UInt32])
    -> Bool
  {
    switch space {
    case .router:
      guard offset >= 0, offset + data.count <= router.routerSpace.count else { return false }
      router.routerSpace.replaceSubrange(offset..<offset + data.count, with: data)
      // Starting a router operation is a write of opcode|OV to ROUTER_CS_26.
      // The model's operation engine completes immediately unless a test
      // explicitly makes it die with OV still set.
      if offset <= Usb4RouterOperationRegisters.control,
        Usb4RouterOperationRegisters.control < offset + data.count
      {
        runRouterOperation(router)
      }
      return true
    case .port:
      guard let adapter = router.ports[Int(port)], offset >= 0,
        offset + data.count <= adapter.space.count
      else { return false }
      adapter.space.replaceSubrange(offset..<offset + data.count, with: data)
      if adapter.type == .pcieUp || adapter.type == .pcieDown {
        trainPcie(adapter)
      }
      // A USB4 DisplayPort OUT adapter clears CMHS once it is ready for the
      // capability exchange. The model answers in the same control round,
      // unless a test made the adapter unresponsive.
      if adapter.type == .dpOut, adapter.answersDisplayPortHandshake,
        offset <= Usb4DisplayPortAdapter.statusControlRegister,
        Usb4DisplayPortAdapter.statusControlRegister < offset + data.count,
        adapter.space[Usb4DisplayPortAdapter.statusControlRegister]
          & Usb4DisplayPortAdapter.connectionManagerHandshake != 0
      {
        adapter.space[Usb4DisplayPortAdapter.statusControlRegister] &=
          ~Usb4DisplayPortAdapter.connectionManagerHandshake
      }
      return true
    case .hops:
      guard let adapter = router.ports[Int(port)], data.count % 2 == 0, offset % 2 == 0
      else { return false }
      for index in stride(from: 0, to: data.count, by: 2) {
        adapter.hops[offset + index] = [data[index], data[index + 1]]
      }
      return true
    default:
      return false
    }
  }

  /// The router-local operation engine for operations the model implements.
  /// Completion is written back to ROUTER_CS_26 in the same configuration
  /// write, which is a valid fast device: the driver still discovers it by
  /// polling OV clear rather than assuming synchronous completion.
  private func runRouterOperation(_ router: SimulatedRouter) {
    let controlIndex = Usb4RouterOperationRegisters.control
    let started = router.routerSpace[controlIndex]
    guard started & Usb4RouterOperationRegisters.valid != 0 else { return }
    guard !router.operationsNeverComplete else { return }

    let opcode = UInt16(truncatingIfNeeded: started)
    var completion = UInt32(opcode)
    if opcode == Usb4RouterOperationOpcode.dromRead.rawValue, let image = router.dromBytes {
      let metadata = router.routerSpace[Usb4RouterOperationRegisters.metadata]
      // DROM metadata: dword address in bits 14:2 and dword count in bits
      // 19:15. The operation data buffer is sixteen dwords.
      let dwordAddress = Int(metadata >> 2 & 0x1fff)
      let dwords = Int(metadata >> 15 & 0x1f)
      let byteAddress = dwordAddress * 4
      let byteCount = dwords * 4
      if dwords >= 1, dwords <= Usb4RouterOperationRegisters.dataDwords,
        byteAddress >= 0, byteCount >= 0, byteAddress < image.count
      {
        for index in 0..<Usb4RouterOperationRegisters.dataDwords {
          router.routerSpace[Usb4RouterOperationRegisters.data + index] = 0
        }
        // The architecture reads whole dwords while a DROM length is a byte
        // count. As with the backing flash the reference implementation's
        // reader assumes, bytes in the final aligned dword beyond the declared
        // image read as zero; a block wholly beyond the image is an operation
        // failure.
        for index in 0..<dwords {
          var word: UInt32 = 0
          for byte in 0..<4 {
            let position = byteAddress + index * 4 + byte
            if position < image.count {
              word |= UInt32(image[position]) << UInt32(byte * 8)
            }
          }
          router.routerSpace[Usb4RouterOperationRegisters.data + index] = word
        }
      } else {
        // Operation-specific failure: the router implements DROM_READ, but
        // this metadata does not name readable bytes.
        completion |= 1 << 24
      }
    } else {
      completion |= Usb4RouterOperationRegisters.notSupported
    }
    router.routerSpace[controlIndex] = completion
  }

  /// The PCIe link training model: a PCIe adapter reaches L0 when its
  /// own path is enabled and training is asked for. A link that never
  /// gets both stays in detect, which the driver's time limit catches.
  private func trainPcie(_ adapter: SimulatedPort) {
    let state = adapter.space[0]
    let control = adapter.space[1]
    let pathEnabled = state & 1 << 31 != 0
    let training = control & 1 != 0
    let ltssm = state >> 25 & 0xf
    if pathEnabled, training, ltssm != 6 {
      adapter.space[0] = state & ~(0xf << 25) | 6 << 25
    } else if !training {
      adapter.space[0] = state & ~(0xf << 25)
    }
  }
}

/// The simulated NHI: a register block over its own storage, ring mechanics
/// driven by `service`. Responses and events the network produces are
/// delivered into the driver's posted receive frames.
public final class SimulatedNhi: Usb4RegisterBlock {
  public let memory: SimulatedMemory
  public let network: SimulatedNetwork
  /// The register block, 256 KiB.
  public var registers: [UInt8] = [UInt8](repeating: 0, count: 1 << 18)
  private var txConsumer = 0
  private var rxFiller = 0
  /// Answers and events waiting for a receive frame.
  private var outbox: [(type: Usb4PacketType, packet: Usb4Packet)] = []
  /// Frames delivered, for tests.
  public private(set) var framesDelivered = 0
  /// Register writes the driver side made, for tests that watch what the
  /// hardware is asked while it should be left alone.
  public private(set) var writes = 0
  /// Corruption a test injects: bits to flip in the next delivered frame.
  public var corruptNextFrame = false

  public init(memory: SimulatedMemory, network: SimulatedNetwork) {
    self.memory = memory
    self.network = network
    // A version 2 host interface with twelve hops. The low eleven bits are
    // the hop count and bits 23:16 the host-interface version.
    write32(Usb4Registers.capabilities, 0x40 << 16 | 12)
  }

  public func read32(_ offset: UInt64) -> UInt32 {
    let at = Int(offset)
    guard at + 4 <= registers.count else { return 0 }
    return UInt32(registers[at]) | UInt32(registers[at + 1]) << 8 | UInt32(registers[at + 2]) << 16
      | UInt32(registers[at + 3]) << 24
  }

  /// The machine removing and restoring the interface's power, as one
  /// step because power is always back before the driver is resumed.
  /// Every programmable register returns to its power-on state — the ring
  /// entries, their enable bits and the interrupt masks are simply gone —
  /// while the hardwired capabilities stay. Transmit and receive positions
  /// the interface had consumed die with it, and answers it had not yet
  /// delivered are lost: the driver re-asks everything it still needs
  /// through its own restart.
  public func powerCycle() {
    registers = [UInt8](repeating: 0, count: 1 << 18)
    write32(Usb4Registers.capabilities, 0x40 << 16 | 12)
    txConsumer = 0
    rxFiller = 0
    outbox = []
  }

  public func write32(_ offset: UInt64, _ value: UInt32) {
    writes += 1
    let at = Int(offset)
    guard at + 4 <= registers.count else { return }
    registers[at] = UInt8(truncatingIfNeeded: value)
    registers[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
    registers[at + 2] = UInt8(truncatingIfNeeded: value >> 16)
    registers[at + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private func ringEntry(tx: Bool) -> UInt64 {
    tx ? Usb4Registers.txRingBase : Usb4Registers.rxRingBase
  }

  /// The packed fields of one ring descriptor, for tests checking what the
  /// driver asked the interface to do.
  public func descriptorFields(tx: Bool, index: Int) -> UInt32? {
    let entry = ringEntry(tx: tx)
    let descriptors = UInt64(read32(entry)) | UInt64(read32(entry + 4)) << 32
    guard case let .success(bytes) = memory.read(descriptors + UInt64(index * 16 + 8), count: 4)
    else { return nil }
    return UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
  }

  /// Runs the interface: consumes posted transmit descriptors, answers
  /// their packets through the network, fills posted receive descriptors
  /// with answers and events.
  public func service() {
    // A host-router reset completes as the interface runs. Reset is issued
    // before the driver programs the rings, so the model only clears the
    // request bit.
    if read32(Usb4Registers.reset) & Usb4Registers.hostRouterReset != 0 {
      write32(Usb4Registers.reset, 0)
    }
    let ringSize = 32
    // Transmit: the driver's producer position is the high half of +8.
    let txEntry = ringEntry(tx: true)
    let txProducer = Int(read32(txEntry + 8) >> 16)
    let txDescriptors = UInt64(read32(txEntry)) | UInt64(read32(txEntry + 4)) << 32
    while txConsumer != txProducer {
      let descriptorAt = txDescriptors + UInt64(txConsumer * 16)
      guard case let .success(descriptorBytes) = memory.read(descriptorAt, count: 16) else { return }
      let phys = UInt64(descriptorBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) })
      let fields = UInt32(descriptorBytes[8]) | UInt32(descriptorBytes[9]) << 8
        | UInt32(descriptorBytes[10]) << 16 | UInt32(descriptorBytes[11]) << 24
      let length = Int(fields & 0xfff)
      let eof = (fields >> 12) & 0xf
      txConsumer = (txConsumer + 1) % ringSize
      // Mark completed in place (set bit 2 of the flags, bits 20+2).
      var updated = fields | (1 << 22)
      if let type = Usb4PacketType(rawValue: eof), length >= 8, length <= 256,
        case let .success(frame) = memory.read(phys, count: length)
      {
        let payload = Array(frame.dropLast(4))
        guard Crc32c.checksum(payload)
          == UInt32(frame[frame.count - 4]) << 24 | UInt32(frame[frame.count - 3]) << 16
            | UInt32(frame[frame.count - 2]) << 8 | UInt32(frame[frame.count - 1])
        else {
          writeBack(descriptorAt, fields: updated)
          continue
        }
        var words: [UInt32] = []
        words.reserveCapacity(payload.count / 4)
        for wordIndex in 0..<payload.count / 4 {
          let base = wordIndex * 4
          words.append(
            UInt32(payload[base]) << 24 | UInt32(payload[base + 1]) << 16
              | UInt32(payload[base + 2]) << 8 | UInt32(payload[base + 3]))
        }
        if let packet = Usb4Packet.decode(type: type.rawValue, words: words),
          let answer = network.answer(packet)
        {
          outbox.append(answer)
        }
      }
      writeBack(descriptorAt, fields: updated)
      updated = 0
    }

    // Events the routers raised join the outbox.
    for router in network.routers.values {
      while !router.outbox.isEmpty {
        outbox.append(router.outbox.removeFirst())
      }
    }

    // Receive: fill posted descriptors while the driver keeps them coming.
    let rxEntry = ringEntry(tx: false)
    let rxPosted = Int(read32(rxEntry + 8) & 0xffff)
    let rxDescriptors = UInt64(read32(rxEntry)) | UInt64(read32(rxEntry + 4)) << 32
    while !outbox.isEmpty, rxFiller != rxPosted {
      let descriptorAt = rxDescriptors + UInt64(rxFiller * 16)
      guard case let .success(descriptorBytes) = memory.read(descriptorAt, count: 16) else { return }
      let phys = UInt64(descriptorBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) })
      let (type, packet) = outbox.removeFirst()
      var bytes = beBytes(packet.words)
      let crc = Crc32c.checksum(bytes)
      bytes.append(UInt8(truncatingIfNeeded: crc >> 24))
      bytes.append(UInt8(truncatingIfNeeded: crc >> 16))
      bytes.append(UInt8(truncatingIfNeeded: crc >> 8))
      bytes.append(UInt8(truncatingIfNeeded: crc))
      if corruptNextFrame {
        bytes[0] ^= 0xff
        corruptNextFrame = false
      }
      _ = memory.write(phys, bytes)
      var fields = UInt32(bytes.count & 0xfff) | type.rawValue << 12 | type.rawValue << 16
      fields |= 1 << 22  // COMPLETED
      writeBack(descriptorAt, fields: fields)
      framesDelivered += 1
      rxFiller = (rxFiller + 1) % ringSize
    }
  }

  private func writeBack(_ descriptorAt: UInt64, fields: UInt32) {
    _ = memory.write(
      descriptorAt + 8,
      [
        UInt8(truncatingIfNeeded: fields), UInt8(truncatingIfNeeded: fields >> 8),
        UInt8(truncatingIfNeeded: fields >> 16), UInt8(truncatingIfNeeded: fields >> 24),
      ])
  }
}
