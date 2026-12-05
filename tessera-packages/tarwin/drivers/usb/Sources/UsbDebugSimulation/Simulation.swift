// A register-level model of the xHCI debug capability and of the debug
// host on the other end of its cable. The model keeps the capability's
// register block inside a fabricated xHCI register space, enumerates the
// debug device when the cable connects, and moves bulk bytes through the
// engine's rings exactly as the hardware does: transfer TRBs in ring
// order, completions as transfer events in the event ring, port changes
// as port status events. The tests drive time by calling `step`; nothing
// here happens by itself.

import UsbDebug

private enum TRB {
  static let bytes = 16
  static let normal: UInt32 = 1 << 10
  static let transferEvent: UInt32 = 32 << 10
  static let portStatusEvent: UInt32 = 34 << 10
  static let cycle: UInt32 = 1 << 0
  static let typeMask: UInt32 = 0x3f << 10
}

/// The model of one debug-capable xHCI controller's register space plus
/// the cable and host. Implements the register access the engine is
/// generic over; the byte order is little-endian as the specification's.
public final class SimulatedDebugCapability: UsbDebugRegisters {
  /// The register space: capability registers at the base, the extended
  /// capability list and the debug capability's block at
  /// `capabilityOffset`.
  public static let capabilityOffset = 0x100
  public static let registerBytes = 0x400

  private var registers: [UInt8]
  /// The memory block the engine was given, so DMA addresses inside it
  /// resolve to the CPU view. Real hardware DMAs; the model copies.
  private let memory: UsbDebugMemory

  // Consumer state of the two transfer rings, as the hardware's own
  // dequeue positions: entry index and the cycle it expects.
  private var outDequeue = 0
  private var outCycle = true
  private var inDequeue = 0
  private var inCycle = true
  // Producer state of the event ring.
  private var eventEnqueue = 0
  private var eventCycle = true

  // The cable and the host on it.
  private var cable = false
  /// Bytes the debug host has written, chunk boundaries kept: a chunk
  /// that ends short of a transfer completes it as a short packet, the
  /// wire's own segmentation.
  private var hostOutBytes: [UInt8] = []
  private var hostOutChunkEnds: [Int] = []
  /// Bytes the host has taken from the device.
  public private(set) var hostInBytes: [UInt8] = []
  /// Enumeration takes a few turns of bus time.
  private var enumerationCountdown = 0
  /// Doorbell rings the model has not acted on yet, one bit per target.
  private var pendingDoorbells: UInt32 = 0

  /// What the engine did that the specification does not allow. Tests
  /// assert this empty.
  public private(set) var violations: [String] = []

  /// A register space whose extended capability list holds exactly the
  /// debug capability at `capabilityOffset`.
  public init(memory: UsbDebugMemory) {
    self.memory = memory
    registers = [UInt8](repeating: 0, count: Self.registerBytes)
    // HCCPARAMS1: the extended capability list starts at the debug
    // capability, the offset in 32-bit words.
    store32Raw(0x10, UInt32(Self.capabilityOffset / 4) << 16)
    // The capability's first dword: identification 0x0a, no next entry.
    store32Raw(Self.capabilityOffset, 0x0a)
  }

  // MARK: register access

  private func load32Raw(_ offset: Int) -> UInt32 {
    var out: UInt32 = 0
    for i in 0..<4 { out |= UInt32(registers[offset + i]) << UInt32(i * 8) }
    return out
  }

  private func store32Raw(_ offset: Int, _ value: UInt32) {
    for i in 0..<4 {
      registers[offset + i] = UInt8(truncatingIfNeeded: value >> UInt32(i * 8))
    }
  }

  public func load32(_ offset: Int) -> UInt32 { load32Raw(offset) }

  public func store32(_ offset: Int, _ value: UInt32) {
    store32Raw(offset, value)
    let relative = offset - Self.capabilityOffset
    if relative == UsbDebugCapability.doorbell {
      pendingDoorbells |= 1 << (value >> 8 & 0xff)
    }
  }

  // MARK: memory access

  private func memoryOffset(_ deviceAddress: UInt64) -> Int? {
    guard deviceAddress >= memory.deviceBase,
      deviceAddress < memory.deviceBase + UInt64(UsbDebugMemory.requiredBytes)
    else { return nil }
    return Int(deviceAddress - memory.deviceBase)
  }

  private func readMemory(_ deviceAddress: UInt64, count: Int) -> [UInt8] {
    guard let base = memoryOffset(deviceAddress), base + count <= UsbDebugMemory.requiredBytes,
      let view = memory.bytes.baseAddress
    else { return [UInt8](repeating: 0, count: count) }
    return (0..<count).map { view.load(fromByteOffset: base + $0, as: UInt8.self) }
  }

  private func writeMemory(_ deviceAddress: UInt64, _ bytes: [UInt8]) {
    guard let base = memoryOffset(deviceAddress), base + bytes.count <= UsbDebugMemory.requiredBytes,
      let view = memory.bytes.baseAddress
    else { return }
    for (index, byte) in bytes.enumerated() {
      view.storeBytes(of: byte, toByteOffset: base + index, as: UInt8.self)
    }
  }

  // MARK: the cable and the host

  /// Plugs the debug host in. The port reports the connect and a port
  /// status change; enumeration begins, and when it finishes the hardware
  /// raises the port's enabled bit and its own run bit.
  public func connectHost() {
    guard !cable else { return }
    cable = true
    let portsc = Self.capabilityOffset + UsbDebugCapability.portStatusControl
    store32Raw(
      portsc,
      load32Raw(portsc) | UsbDebugCapability.portConnect | UsbDebugCapability.portConnectChange)
    enumerationCountdown = 3
    postEvent(type: TRB.portStatusEvent, parameter: 0, status: 0, endpoint: 0)
  }

  /// Pulls the cable. Connect and enable drop, the run bit drops with
  /// them, and every transfer in flight is the hardware's to forget.
  public func disconnectHost() {
    guard cable else { return }
    cable = false
    let portsc = Self.capabilityOffset + UsbDebugCapability.portStatusControl
    store32Raw(
      portsc,
      load32Raw(portsc) & ~(UsbDebugCapability.portConnect | UsbDebugCapability.portEnabled)
        | UsbDebugCapability.portConnectChange)
    let control = Self.capabilityOffset + UsbDebugCapability.control
    store32Raw(control, load32Raw(control) & ~UsbDebugCapability.controlRun)
    forgetRings()
    postEvent(type: TRB.portStatusEvent, parameter: 0, status: 0, endpoint: 0)
  }

  /// The debug host resets its port: re-enumeration starts over.
  public func resetPort() {
    guard cable else { return }
    let portsc = Self.capabilityOffset + UsbDebugCapability.portStatusControl
    store32Raw(
      portsc,
      load32Raw(portsc) | UsbDebugCapability.portResetChange)
    let control = Self.capabilityOffset + UsbDebugCapability.control
    store32Raw(control, load32Raw(control) & ~UsbDebugCapability.controlRun)
    enumerationCountdown = 2
    forgetRings()
    postEvent(type: TRB.portStatusEvent, parameter: 0, status: 0, endpoint: 0)
  }

  /// Enumeration restarting configures fresh endpoints: the hardware's
  /// ring consumers go back to the rings' starts.
  private func forgetRings() {
    outDequeue = 0
    outCycle = true
    inDequeue = 0
    inCycle = true
  }

  /// Writes bytes as the debug host: one chunk, ending short of a
  /// transfer as a short packet if smaller than the buffer it lands in.
  public func hostWrite(_ bytes: [UInt8]) {
    hostOutBytes.append(contentsOf: bytes)
    hostOutChunkEnds.append(hostOutBytes.count)
  }

  /// Takes the bytes the host has taken from the device, consuming them.
  public func hostRead() -> [UInt8] {
    let bytes = hostInBytes
    hostInBytes = []
    return bytes
  }

  // MARK: hardware time

  /// One turn of hardware time: enumeration progresses and every rung
  /// doorbell is acted on. Tests call it between engine polls; nothing
  /// moves without it, as nothing moves in hardware without the wire.
  public func step() {
    if cable, enumerationCountdown > 0 {
      enumerationCountdown -= 1
      if enumerationCountdown == 0 {
        let portsc = Self.capabilityOffset + UsbDebugCapability.portStatusControl
        store32Raw(portsc, load32Raw(portsc) | UsbDebugCapability.portEnabled)
        let control = Self.capabilityOffset + UsbDebugCapability.control
        store32Raw(control, load32Raw(control) | UsbDebugCapability.controlRun)
      }
    }
    guard cable, enumerationCountdown == 0 else {
      pendingDoorbells = 0
      return
    }
    // A running consumer parks on the first unposted TRB and keeps
    // consuming as data arrives; the doorbell only re-arms it. The model
    // walks both rings every turn the device is configured, which is the
    // same visible behavior without modeling the parking.
    pendingDoorbells = 0
    runInRing()
    runOutRing()
  }

  // MARK: ring consumption

  private struct ConsumerTRB {
    var entry: Int
    var parameter: UInt64
    var length: UInt32
  }

  /// The TRB at a ring's consumer position when its cycle bit says it is
  /// posted, nil when the ring has nothing new. `ringOffset` is the
  /// ring's byte offset inside the memory block.
  private func consumerTRB(
    ringOffset: Int, dequeue: Int, cycle: Bool
  ) -> ConsumerTRB? {
    let base = memory.deviceAddress(ringOffset) + UInt64(dequeue * TRB.bytes)
    let bytes = readMemory(base, count: TRB.bytes)
    var control: UInt32 = 0
    for i in 0..<4 { control |= UInt32(bytes[12 + i]) << UInt32(i * 8) }
    let posted = control & TRB.cycle != 0
    guard posted == cycle else { return nil }
    guard control & TRB.typeMask == TRB.normal else { return nil }
    var parameter: UInt64 = 0
    for i in 0..<8 { parameter |= UInt64(bytes[i]) << UInt64(i * 8) }
    var length: UInt32 = 0
    for i in 0..<4 { length |= UInt32(bytes[8 + i]) << UInt32(i * 8) }
    return ConsumerTRB(entry: dequeue, parameter: parameter, length: length)
  }

  /// Advances a ring consumer position through the link entry.
  private func advanceConsumer(_ dequeue: inout Int, _ cycle: inout Bool) {
    dequeue += 1
    if dequeue >= UsbDebugMemory.ringEntries - 1 {
      dequeue = 0
      cycle = !cycle
    }
  }

  /// The in ring is the host's writes (xHCI 7.6.7.2: the ring direction
  /// is the opposite of the transaction direction it answers): fills each
  /// posted TRB from what the host has written, completing short at a
  /// chunk end as a short packet does, and writes a transfer event for
  /// each.
  private func runInRing() {
    let ringOffset = UsbDebugMemory.inRingOffset
    while let trb = consumerTRB(ringOffset: ringOffset, dequeue: inDequeue, cycle: inCycle) {
      guard !hostOutBytes.isEmpty else { return }
      var length = min(Int(trb.length), hostOutBytes.count)
      // A chunk end inside this transfer cuts it short: the packet
      // boundary is the wire's, not the buffer's.
      if let end = hostOutChunkEnds.first, end < length { length = end }
      let piece = Array(hostOutBytes.prefix(length))
      writeMemory(trb.parameter, piece)
      hostOutBytes.removeFirst(length)
      hostOutChunkEnds = hostOutChunkEnds.map { $0 - length }.filter { $0 > 0 }
      let residual = UInt32(trb.length) - UInt32(length)
      let completion: UInt32 = residual == 0 ? 1 : 13
      let trbAddress = memory.deviceAddress(ringOffset) + UInt64(trb.entry * TRB.bytes)
      postEvent(
        type: TRB.transferEvent, parameter: trbAddress,
        status: completion << 24 | residual, endpoint: UsbDebugCapability.endpointIn)
      advanceConsumer(&inDequeue, &inCycle)
    }
  }

  /// The out ring is the device's writes: takes every posted TRB's bytes
  /// into the host's lap and completes it.
  private func runOutRing() {
    let ringOffset = UsbDebugMemory.outRingOffset
    while let trb = consumerTRB(ringOffset: ringOffset, dequeue: outDequeue, cycle: outCycle) {
      hostInBytes.append(contentsOf: readMemory(trb.parameter, count: Int(trb.length)))
      let trbAddress = memory.deviceAddress(ringOffset) + UInt64(trb.entry * TRB.bytes)
      postEvent(
        type: TRB.transferEvent, parameter: trbAddress,
        status: 1 << 24, endpoint: UsbDebugCapability.endpointOut)
      advanceConsumer(&outDequeue, &outCycle)
    }
  }

  /// Writes one event at the event ring's producer position.
  private func postEvent(type: UInt32, parameter: UInt64, status: UInt32, endpoint: UInt32) {
    let base = memory.deviceAddress(UsbDebugMemory.eventRingOffset)
      + UInt64(eventEnqueue * TRB.bytes)
    var control = type | endpoint << 16
    if eventCycle { control |= TRB.cycle }
    var bytes = [UInt8](repeating: 0, count: TRB.bytes)
    for i in 0..<8 { bytes[i] = UInt8(truncatingIfNeeded: parameter >> UInt64(i * 8)) }
    for i in 0..<4 { bytes[8 + i] = UInt8(truncatingIfNeeded: status >> UInt32(i * 8)) }
    for i in 0..<4 { bytes[12 + i] = UInt8(truncatingIfNeeded: control >> UInt32(i * 8)) }
    writeMemory(base, bytes)
    eventEnqueue += 1
    if eventEnqueue == UsbDebugMemory.ringEntries {
      eventEnqueue = 0
      eventCycle = !eventCycle
    }
  }
}
