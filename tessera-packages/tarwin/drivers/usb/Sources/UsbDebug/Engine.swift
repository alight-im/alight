// The polled debug capability engine. Takes the xHCI debug capability over
// from whatever firmware or operating system ran before, programs its
// context, rings and device identity, and moves debugger bytes in both
// directions with no interrupt and no allocation: every poll is one bounded
// turn. The byte stream is lossy at the edges the hardware makes lossy — a
// cable pull or a port reset drops what was in flight — because the debug
// wire protocol above it already proves and retransmits what matters.

// TRB layout shared with the xHCI transfer rings: parameter 8 bytes,
// status 4, control 4. Control bit 0 is the cycle bit, bit 1 toggles the
// cycle at a link, bit 5 interrupts on completion, bits 15:10 the type.
private enum TRB {
  static let bytes = 16
  static let normal: UInt32 = 1 << 10
  static let link: UInt32 = 6 << 10
  static let transferEvent: UInt32 = 32 << 10
  static let portStatusEvent: UInt32 = 34 << 10
  static let interruptOnCompletion: UInt32 = 1 << 5
  static let toggleCycle: UInt32 = 1 << 1
  static let cycle: UInt32 = 1 << 0
  static let typeMask: UInt32 = 0x3f << 10
}

// Completion codes in a transfer event's status bits 31:24.
private enum Completion {
  static let success: UInt32 = 1
  static let shortPacket: UInt32 = 13
}

/// Where the engine is in bringing its debug device up. The cable state
/// machine belongs to the hardware: endpoint zero, enumeration, suspend
/// and resume never reach the engine.
public enum UsbDebugPhase: Equatable, Sendable {
  /// No debug host is on the cable, or the capability has not answered yet.
  case waitingCable
  /// A host is attached and enumerating the debug device; the hardware
  /// sets its run bit when the host configures it.
  case enumerating
  /// Configured: bytes move in both directions.
  case ready
  /// The enable bit went away under the engine: the controller was reset
  /// or the capability is broken. Nothing written to the port since is
  /// reliable, and the composition should not use this engine again.
  case failed
}

/// A polled byte pump for the xHCI debug capability. Generic over the
/// register access so the composition decides how the controller's
/// registers are reached; everything else lives in the one fixed memory
/// block `UsbDebugMemory` carves.
public struct PolledUsbDebug<Registers: UsbDebugRegisters> {
  private let registers: Registers
  /// Byte offset of the capability's register block in the register space.
  private let base: Int
  private let memory: UsbDebugMemory
  /// The max-burst the capability asked for, programmed into both endpoint
  /// contexts as the specification's context setup does.
  private let maxBurst: UInt32

  public private(set) var phase: UsbDebugPhase = .waitingCable

  // Producer state of the two transfer rings: the entry the next TRB
  // takes (entries 0...62; 63 is the link) and the producer cycle bit.
  private var outEnqueue = 0
  private var outCycle = true
  private var inEnqueue = 0
  private var inCycle = true
  // Consumer state of the event ring.
  private var eventDequeue = 0
  private var eventCycle = true

  // Receive slots. Completions arrive in ring order, which is the order
  // the host wrote the bytes, so consumption follows a queue of completed
  // slots in completion order: `rxQueue` packs up to four slot numbers in
  // two bits each, head in the low bits, and `rxQueued` how many it
  // holds. `rxLengths` packs each slot's byte count in ten bits and
  // `rxEntries` the ring entry each slot's TRB was posted at in six bits
  // under a posted flag, so an event finds its slot.
  private var rxQueue: UInt8 = 0
  private var rxQueued = 0
  private var rxLengths: UInt64 = 0
  private var rxEntries: UInt32 = 0
  private var rxConsumePosition = 0

  // Transmit run: a 4 KiB ring of bytes waiting for the wire, at most one
  // transfer in flight. `txHead` is where the next byte the composition
  // sends is written, `txTail` where the next untransmitted byte waits.
  private var txHead = 0
  private var txTail = 0
  private var txInFlightStart = 0
  private var txInFlightLength = 0

  /// Discovers the debug capability in the controller's extended
  /// capability list, programs its context, rings and device identity and
  /// enables it. Nil when the controller has no debug capability or the
  /// memory is not the fixed carve. `vendor`/`product`/`revision` are the
  /// device descriptor identity the debug host enumerates, `protocol` the
  /// interface protocol byte of the debug device.
  public init?(
    registers: Registers, memory: UsbDebugMemory,
    vendor: UInt16, product: UInt16, revision: UInt16, protocol debugProtocol: UInt16,
    manufacturer: String, productName: String, serial: String
  ) {
    guard let found = UsbDebugCapability.offset(in: registers) else { return nil }
    self.registers = registers
    base = found
    self.memory = memory
    // The capability knows before it is enabled which max-burst it wants.
    maxBurst = registers.load32(found + UsbDebugCapability.control) >> 16 & 0xff

    memory.zero(UsbDebugMemory.contextOffset, count: UsbDebugMemory.contextBytes)
    memory.zero(UsbDebugMemory.erstOffset, count: 64)
    memory.zero(UsbDebugMemory.eventRingOffset, count: UsbDebugMemory.ringEntries * TRB.bytes)
    memory.zero(UsbDebugMemory.outRingOffset, count: UsbDebugMemory.ringEntries * TRB.bytes)
    memory.zero(UsbDebugMemory.inRingOffset, count: UsbDebugMemory.ringEntries * TRB.bytes)
    memory.zero(UsbDebugMemory.stringsOffset, count: UsbDebugMemory.stringsBytes)

    // String descriptors: the info context points at them and packs the
    // four descriptor sizes in the length word, one byte each in the
    // specification's order.
    let languageLength = memory.writeLanguageDescriptor(UsbDebugMemory.stringsOffset)
    let manufacturerLength = memory.writeStringDescriptor(
      UsbDebugMemory.stringsOffset + 256, text: manufacturer, type: 3)
    let productLength = memory.writeStringDescriptor(
      UsbDebugMemory.stringsOffset + 512, text: productName, type: 3)
    let serialLength = memory.writeStringDescriptor(
      UsbDebugMemory.stringsOffset + 768, text: serial, type: 3)
    let info = UsbDebugMemory.contextOffset
    memory.store64(info, memory.deviceAddress(UsbDebugMemory.stringsOffset))
    memory.store64(info + 8, memory.deviceAddress(UsbDebugMemory.stringsOffset + 256))
    memory.store64(info + 16, memory.deviceAddress(UsbDebugMemory.stringsOffset + 512))
    memory.store64(info + 24, memory.deviceAddress(UsbDebugMemory.stringsOffset + 768))
    memory.store32(
      info + 32,
      UInt32(languageLength) | UInt32(manufacturerLength) << 8
        | UInt32(productLength) << 16 | UInt32(serialLength) << 24)

    // Endpoint contexts at context + 64 and + 128: no interval, bulk type
    // with the direction inside it, one maximum packet, and the dequeue
    // pointer at the ring start with the consumer cycle state.
    let burst = maxBurst
    let endpointInfo2: (UInt32) -> UInt32 = { type in
      type << 3 | burst << 8 | UsbDebugCapability.maxPacket << 16
    }
    let outContext = UsbDebugMemory.contextOffset + 64
    memory.store32(outContext, 0)
    memory.store32(outContext + 4, endpointInfo2(2))
    memory.store64(outContext + 8, memory.deviceAddress(UsbDebugMemory.outRingOffset) | 1)
    memory.store32(outContext + 16, 8)
    let inContext = UsbDebugMemory.contextOffset + 128
    memory.store32(inContext, 0)
    memory.store32(inContext + 4, endpointInfo2(6))
    memory.store64(inContext + 8, memory.deviceAddress(UsbDebugMemory.inRingOffset) | 1)
    memory.store32(inContext + 16, 8)

    // The segment table: one segment holding the whole event ring.
    memory.store64(UsbDebugMemory.erstOffset, memory.deviceAddress(UsbDebugMemory.eventRingOffset))
    memory.store32(UsbDebugMemory.erstOffset + 8, UInt32(UsbDebugMemory.ringEntries))
    memory.store32(UsbDebugMemory.erstOffset + 12, 0)

    store32(UsbDebugCapability.eventRingSegmentTableSize, 1)
    store64(
      UsbDebugCapability.eventRingSegmentTableBase,
      memory.deviceAddress(UsbDebugMemory.erstOffset))
    store64(
      UsbDebugCapability.eventRingDequeue, memory.deviceAddress(UsbDebugMemory.eventRingOffset))
    store64(UsbDebugCapability.contextPointer, memory.deviceAddress(UsbDebugMemory.contextOffset))
    store32(
      UsbDebugCapability.deviceInfo1, UInt32(vendor) << 16 | UInt32(debugProtocol) & 0xffff)
    store32(UsbDebugCapability.deviceInfo2, UInt32(revision) << 16 | UInt32(product))

    postReceives()
    store32(
      UsbDebugCapability.control,
      UsbDebugCapability.controlEnable | UsbDebugCapability.controlLinkStatusEvent)
  }

  private func load32(_ offset: Int) -> UInt32 { registers.load32(base + offset) }
  private func store32(_ offset: Int, _ value: UInt32) {
    registers.store32(base + offset, value)
  }
  private func store64(_ offset: Int, _ value: UInt64) {
    registers.store64(base + offset, value)
  }

  // MARK: ring production

  /// Writes one transfer TRB at the ring's enqueue position and advances
  /// it, wrapping through the link entry. The caller rings the doorbell
  /// once for the batch it posted.
  private mutating func postTRB(ringOffset: Int, buffer: UInt64, bytes: UInt32) {
    let enqueue = ringOffset == UsbDebugMemory.outRingOffset ? outEnqueue : inEnqueue
    let cycle = ringOffset == UsbDebugMemory.outRingOffset ? outCycle : inCycle
    var control = TRB.normal | TRB.interruptOnCompletion
    if cycle { control |= TRB.cycle }
    let entry = ringOffset + enqueue * TRB.bytes
    memory.store64(entry, buffer)
    memory.store32(entry + 8, bytes)
    memory.store32(entry + 12, control)
    var next = enqueue + 1
    var nextCycle = cycle
    if next == UsbDebugMemory.ringEntries - 1 {
      // The link entry carries the ring's start and the producer's
      // current cycle; its toggle bit turns the cycle over for the wrap.
      let link = ringOffset + next * TRB.bytes
      var linkControl = TRB.link | TRB.toggleCycle
      if cycle { linkControl |= TRB.cycle }
      memory.store64(link, memory.deviceAddress(ringOffset))
      memory.store32(link + 8, 0)
      memory.store32(link + 12, linkControl)
      next = 0
      nextCycle = !cycle
    }
    if ringOffset == UsbDebugMemory.outRingOffset {
      outEnqueue = next
      outCycle = nextCycle
    } else {
      inEnqueue = next
      inCycle = nextCycle
    }
  }

  /// Posts every receive slot that holds no bytes and is not already on
  /// the ring, then rings the out doorbell once. The engine keeps the out
  /// ring full of offers: a debugger host that writes always finds a
  /// buffer, and what it writes completes the oldest offer first.
  /// Whether a completed-but-unconsumed slot currently holds bytes.
  private func rxHolds(_ slot: Int) -> Bool {
    for index in 0..<rxQueued where Int(rxQueue >> UInt8(index * 2) & 3) == slot { return true }
    return false
  }

  private mutating func postReceives() {
    var posted = false
    for slot in 0..<UsbDebugMemory.receiveSlots {
      if rxHolds(slot) { continue }
      if rxEntries >> UInt32(slot * 8) & 0x40 != 0 { continue }
      let entry = inEnqueue
      postTRB(
        ringOffset: UsbDebugMemory.inRingOffset,
        buffer: memory.deviceAddress(UsbDebugMemory.receiveOffset + slot * UsbDebugMemory.slotBytes),
        bytes: UInt32(UsbDebugMemory.slotBytes))
      rxEntries = rxEntries & ~(UInt32(0xff) << UInt32(slot * 8))
        | UInt32(entry | 0x40) << UInt32(slot * 8)
      posted = true
    }
    if posted { store32(UsbDebugCapability.doorbell, UsbDebugCapability.doorbellIn << 8) }
  }

  // MARK: polling

  /// One bounded turn: the cable state machine, the event ring, and one
  /// transmit offer. Never waits; whatever is not finished is the next
  /// turn's.
  public mutating func poll() {
    let portsc = load32(UsbDebugCapability.portStatusControl)
    let control = load32(UsbDebugCapability.control)

    // The enable the engine wrote going away underneath it — a controller
    // reset takes it — ends this engine in any phase: nothing written to
    // the port since is reliable.
    if phase != .failed, control & UsbDebugCapability.controlEnable == 0 {
      phase = .failed
    }

    switch phase {
    case .waitingCable:
      if portsc & UsbDebugCapability.portConnect != 0 {
        phase = .enumerating
      }
    case .enumerating:
      if control & UsbDebugCapability.controlRun != 0 {
        // The hardware sets its run bit when the debug host configures
        // the device. Bytes move from here.
        phase = .ready
        store32(UsbDebugCapability.portStatusControl, portsc)
      } else if portsc & UsbDebugCapability.portConnect == 0 {
        phase = .waitingCable
      }
    case .ready:
      if portsc & UsbDebugCapability.portConnect == 0,
        portsc & UsbDebugCapability.portEnabled == 0
      {
        // Cable pulled: every transfer in flight is lost, and what was
        // buffered for transmission goes with it — the next cable is a
        // new host and a new debug session, and stale bytes in its stream
        // are worse than dropped ones.
        reinitializeRings()
        phase = .waitingCable
      } else if portsc & UsbDebugCapability.portResetChange != 0 {
        // A port reset re-enumerates the device. The rings restart, the
        // engine waits for the run bit again.
        store32(
          UsbDebugCapability.portStatusControl, portsc & ~UsbDebugCapability.portResetChange)
        reinitializeRings()
        phase = .enumerating
      }
      // Halt bits are the debug host's own ClearFeature business: the
      // hardware clears them and re-rings are unnecessary because the
      // engine's rings never stopped being valid. The run-change bit is
      // write-one-to-clear in place.
      if control & UsbDebugCapability.controlRunChange != 0 {
        store32(UsbDebugCapability.control, control)
      }
    case .failed:
      break
    }

    consumeEvents()
    if phase == .ready { postTransmit() }
  }

  /// Empties the rings' TRBs back to their initial state and reposts the
  /// receive offers. Used when the host on the cable changes: the old
  /// host's partial transfers are abandoned memory the new host knows
  /// nothing about.
  private mutating func reinitializeRings() {
    outEnqueue = 0
    outCycle = true
    inEnqueue = 0
    inCycle = true
    memory.zero(UsbDebugMemory.outRingOffset, count: UsbDebugMemory.ringEntries * TRB.bytes)
    memory.zero(UsbDebugMemory.inRingOffset, count: UsbDebugMemory.ringEntries * TRB.bytes)
    rxQueue = 0
    rxQueued = 0
    rxLengths = 0
    rxEntries = 0
    rxConsumePosition = 0
    txTail = txHead
    txInFlightLength = 0
    postReceives()
  }

  /// Takes every event the hardware has produced up to this turn and
  /// hands the ring back by advancing the dequeue pointer.
  private mutating func consumeEvents() {
    var advanced = false
    while true {
      let entry = UsbDebugMemory.eventRingOffset + eventDequeue * TRB.bytes
      let control = memory.load32(entry + 12)
      let cycleMatches = control & TRB.cycle != 0
      guard cycleMatches == eventCycle else { break }
      let type = control & TRB.typeMask
      switch type {
      case TRB.transferEvent:
        transferEvent(
          parameter: (memory.load32(entry), memory.load32(entry + 4)),
          status: memory.load32(entry + 8), control: control)
      case TRB.portStatusEvent:
        // The port's change bits are read from the register every turn;
        // the event only says they are there.
        break
      default:
        break
      }
      eventDequeue += 1
      if eventDequeue == UsbDebugMemory.ringEntries {
        eventDequeue = 0
        eventCycle = !eventCycle
      }
      advanced = true
    }
    if advanced {
      store64(
        UsbDebugCapability.eventRingDequeue,
        memory.deviceAddress(UsbDebugMemory.eventRingOffset + eventDequeue * TRB.bytes) | 1 << 3)
    }
  }

  /// One transfer event: frees the transmit run it covers or turns a
  /// receive slot into bytes the composition can read.
  private mutating func transferEvent(
    parameter: (UInt32, UInt32), status: UInt32, control: UInt32
  ) {
    let trbAddress = UInt64(parameter.1) << 32 | UInt64(parameter.0)
    let endpoint = control >> 16 & 0x1f
    let residual = status & 0xff_ffff
    if endpoint == UsbDebugCapability.endpointOut {
      // The transmit in flight is over whatever its completion: a host
      // that stopped reading drops the bytes, and the wire protocol above
      // retransmits what it never acknowledged. Its bytes leave the run.
      if txInFlightLength != 0 {
        txTail = (txInFlightStart + txInFlightLength) % UsbDebugMemory.transmitBytes
        txInFlightLength = 0
      }
    } else if endpoint == UsbDebugCapability.endpointIn {
      let ringBase = memory.deviceAddress(UsbDebugMemory.inRingOffset)
      guard trbAddress >= ringBase else { return }
      let entry = Int(trbAddress - ringBase) / TRB.bytes
      // The slot whose TRB sat at this entry now holds bytes. Bit 6 of a
      // slot's packed entry marks it posted; completion clears it.
      for slot in 0..<UsbDebugMemory.receiveSlots {
        let packed = rxEntries >> UInt32(slot * 8) & 0xff
        guard packed & 0x40 != 0, Int(packed & 0x3f) == entry else { continue }
        rxEntries = rxEntries & ~(UInt32(0xff) << UInt32(slot * 8))
        let length = UInt64(UsbDebugMemory.slotBytes) - UInt64(residual)
        rxLengths = rxLengths & ~(UInt64(0x3ff) << UInt64(slot * 16))
          | (length & 0x3ff) << UInt64(slot * 16)
        // Completions are consumed in the order they arrived: that is
        // the wire's byte order across slots.
        if rxQueued < UsbDebugMemory.receiveSlots {
          rxQueue |= UInt8(slot) << UInt8(rxQueued * 2)
          rxQueued += 1
        }
      }
      // Completion can leave slots unposted when the ring had nothing
      // free; the offers go back out now.
      postReceives()
    }
  }

  /// Posts one transmit transfer when none is in flight and bytes wait.
  private mutating func postTransmit() {
    guard txInFlightLength == 0, txHead != txTail else { return }
    // The run from the tail to the head, bounded by the region's end and
    // one maximum-size transfer.
    var length = txHead > txTail ? txHead - txTail : UsbDebugMemory.transmitBytes - txTail
    length = min(length, UsbDebugMemory.slotBytes)
    guard length > 0 else { return }
    postTRB(
      ringOffset: UsbDebugMemory.outRingOffset,
      buffer: memory.deviceAddress(UsbDebugMemory.transmitOffset + txTail),
      bytes: UInt32(length))
    txInFlightStart = txTail
    txInFlightLength = length
    store32(UsbDebugCapability.doorbell, UsbDebugCapability.doorbellOut << 8)
  }

  // MARK: byte stream

  /// The next byte the debug host sent, or nil when the wire has none.
  /// Bytes come in the order they were written; a slot whose bytes are
  /// finished leaves the completion queue and goes back onto the ring as
  /// a fresh offer.
  public mutating func receive() -> UInt8? {
    guard rxQueued > 0 else { return nil }
    let slot = Int(rxQueue & 3)
    let length = Int(rxLengths >> UInt64(slot * 16) & 0x3ff)
    guard rxConsumePosition < length else {
      rxQueue >>= 2
      rxQueued -= 1
      rxConsumePosition = 0
      postReceives()
      return receive()
    }
    let offset =
      UsbDebugMemory.receiveOffset + slot * UsbDebugMemory.slotBytes + rxConsumePosition
    let byte = memory.load8(offset)
    rxConsumePosition += 1
    return byte
  }

  /// Buffers one byte for the wire without waiting, or returns false when
  /// the 4 KiB transmit run is full. The byte reaches the controller on a
  /// later poll's transfer; a cable pull before then loses it.
  public mutating func sendNow(_ byte: UInt8) -> Bool {
    let next = (txHead + 1) % UsbDebugMemory.transmitBytes
    guard next != txTail else { return false }
    memory.store8(UsbDebugMemory.transmitOffset + txHead, byte)
    txHead = next
    return true
  }

  /// Whether bytes wait for the wire or are on it. A composition that
  /// drains output before stopping the machine polls until this is clear.
  public var transmitPending: Bool { txHead != txTail }

  /// Bytes the wire holds right now, receive slots and transmit run
  /// together. Diagnostic only.
  public var heldByteCount: Int {
    var count = 0
    for index in 0..<rxQueued {
      let slot = Int(rxQueue >> UInt8(index * 2) & 3)
      count += Int(rxLengths >> UInt64(slot * 16) & 0x3ff)
    }
    return count
  }
}
