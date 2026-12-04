import TarwinDeviceKit

// The xHCI host controller driver: the `UsbHost` family and DeviceKit's USB
// core (DeviceKit.md section 10.2). This file owns the controller: bring-up,
// the command and event rings, device slots and their transfer rings. The
// USB core (enumeration, configuration, hubs) is in Core.swift.
//
// The controller is hardware in the driver's slot and its event ring is
// device-written memory: an event naming a slot, endpoint or TRB the driver
// did not hand out is ignored, never indexed with.

struct PendingTransfer {
  let id: UInt64
  let tag: UInt64
  let synchronous: Bool
  let endpoint: UInt8
  let isInput: Bool
  let isControl: Bool
  let buffer: UInt64
  let bufferBytes: Int
  let length: Int
  /// Data-carrying TRBs in order, and the last TRB of the run.
  let dataTRBs: [(address: UInt64, length: Int)]
  let lastTRB: UInt64
  /// The setup stage's TRB, which an error event may name.
  let setupTRB: UInt64?
  let trbCount: Int
  var shortTransferred: Int?
  /// A queued control request only: the microframe by which the device has
  /// to have answered it. Nothing else has a time limit of the host's.
  var deadline: UInt64 = .max
  /// Isochronous transfers only: one entry per packet, in bus order, and
  /// the packet each transfer descriptor's address stands for.
  var packets: [IsochronousPacket] = []
  var packetIndex: [UInt64: Int] = [:]
  /// The bulk stream the transfer belongs to; zero on an endpoint without
  /// streams.
  var stream: UInt16 = 0
}

/// One packet of an isochronous transfer: a transfer descriptor of its own.
struct IsochronousPacket {
  /// Where the packet lies in the DMA buffer and in the caller's data.
  let bufferOffset: Int
  let dataOffset: Int
  let length: Int
  /// Unset until the controller reports the packet's outcome.
  var status: UsbTransferStatus?
  var moved = 0
}

final class Slot {
  let id: UInt8
  let rootPort: UInt8
  let route: UInt32
  let path: [UInt8]
  let speed: UsbSpeed
  /// The transaction translator serving this low- or full-speed device.
  let translator: (slot: UInt8, port: UInt8)?
  let parent: UInt8?
  let context: UInt64
  let input: UInt64
  var slotWords: [UInt32] = []
  var rings: [UInt8: ProducerRing] = [:]
  var pending: [UInt8: [PendingTransfer]] = [:]
  var halted: Set<UInt8> = []
  var endpoints: [UInt8: UsbEndpointDescription] = [:]
  /// The selected configuration and each interface's current alternate
  /// setting (absent means zero).
  var configuration: UsbConfigurationDescription?
  var alternates: [UInt8: UInt8] = [:]
  var hub: HubState?
  var published = false
  /// The device's link is in U3 (USB 2: the port is suspended).
  var suspended = false
  /// The device was told it may wake itself and the bus.
  var remoteWake = false
  /// The first interface of each function, for USB 3 function suspend.
  var functions: [UInt8] = []
  /// Link power management: what the device can do, what was worked out
  /// for it and what is switched on (LinkPower.swift).
  var link = LinkState()
  /// Endpoints running bulk streams, by device context index (Streams.swift).
  var streams: [UInt8: StreamSet] = [:]
  /// Most milliamps the upstream port may supply to this device. On a
  /// bus-powered hub this is the unit-load cap; on a root or self-powered
  /// hub port it is the port's full load.
  let upstreamPowerMilliamps: UInt32
  /// The selected configuration's declared greatest bus draw. For a hub this
  /// covers the hub controller and any non-removable functions whose power the
  /// hub reports, never removable devices on its downstream ports.
  var powerMilliamps: UInt32 = 0
  /// Whether `powerMilliamps` has been charged to the bus-powered hubs above.
  var powerChargedUpstream = false

  init(
    id: UInt8, rootPort: UInt8, route: UInt32, path: [UInt8], speed: UsbSpeed,
    translator: (slot: UInt8, port: UInt8)?, parent: UInt8?, context: UInt64, input: UInt64,
    upstreamPowerMilliamps: UInt32
  ) {
    self.id = id
    self.rootPort = rootPort
    self.route = route
    self.path = path
    self.speed = speed
    self.translator = translator
    self.parent = parent
    self.context = context
    self.input = input
    self.upstreamPowerMilliamps = upstreamPowerMilliamps
  }
}

public final class XHCIController {
  let mmio: any MmioRegisterBackend
  let memory: any UsbDmaMemory
  let delay: any UsbDelay

  let operational: UInt64
  let runtime: UInt64
  let doorbells: UInt64
  let contextBytes: Int
  public let slotCount: Int
  public let portCount: Int
  /// USB major revision of each root port (index 0 is port 1); 0 when no
  /// supported-protocol capability names the port.
  private(set) var portRevision: [UInt8]
  /// Whether each USB 2 root port does hardware link power management, and
  /// whether it speaks the BESL encoding (xHCI 1.2 section 7.2.2.1.3.2).
  let portHardwareLPM: [Bool]
  let portBESL: [Bool]
  /// What the root ports themselves need to leave U1 and U2, in
  /// microseconds (HCSPARAMS3).
  let rootExitLatency: (u1: UInt32, u2: UInt32)
  /// Entries in the largest primary stream array the controller takes; zero
  /// when it has no bulk streams.
  let streamArrayEntries: Int

  var command: ProducerRing
  let eventBase: UInt64
  static let eventSlots = 256
  var eventIndex = 0
  var eventCycle: UInt32 = 1
  let dcbaa: UInt64
  /// The scratchpad buffer array, or 0 when the controller asks for none.
  let scratchpad: UInt64
  let eventTable: UInt64

  var slots: [UInt8: Slot] = [:]
  /// Configured downstream bus draw passing through each bus-powered hub,
  /// in milliamps. Every device's own configuration is charged to every
  /// bus-powered hub it passes through; downstream devices of a self-powered
  /// hub do not pass through it, so the charge stops there.
  var hubDownstreamPowerMilliamps: [UInt8: UInt32] = [:]
  var rootSlots: [UInt8: UInt8] = [:]
  var refusedRootPorts: Set<UInt8> = []
  /// Root ports whose over-current condition is active. Recovery is the
  /// condition's own change report, not unplugging the device.
  var overcurrentRootPorts: Set<UInt8> = []
  var changedPorts: Set<UInt8> = []
  /// Slots whose control endpoint halted with other requests still queued.
  var controlRestarts: Set<UInt8> = []
  var commandResults: [UInt64: (code: UInt32, slot: UInt8)] = [:]
  var finished: [UInt64: UsbCompletion] = [:]
  var completions: [UsbCompletion] = []
  var hubsToScan: Set<UInt8> = []
  /// Devices whose port is to be reset and enumerated anew (`requestReset`).
  var resetsWanted: Set<UInt8> = []
  var nextTransfer: UInt64 = 1
  /// Queued control requests in the order of their deadlines, which is the
  /// order they were queued in, and the ones among them not yet finished.
  var controlDeadlines: [(deadline: UInt64, slot: UInt8, id: UInt64)] = []
  var controlDeadlineHead = 0
  var timedControls: Set<UInt64> = []
  var frameEpoch: UInt64 = 0
  var lastFrame: UInt32 = 0
  var wrapCounted = false
  var bufferCache: [Int: [UInt64]] = [:]
  var dead = false
  /// Set between `suspendController` and `resumeController`: the controller
  /// is halted and nothing may be asked of it.
  var asleep = false
  /// What `suspendController` saved, and the devices it suspended itself.
  var saved: SavedRegisters?
  var systemSuspended: [UInt8] = []

  // MARK: Register access

  func read32(_ offset: UInt64) throws(DriverError) -> UInt32 {
    UInt32(truncatingIfNeeded: try mmio.load(offset: offset, width: .u32, ordering: .relaxed).get())
  }
  func write32(_ offset: UInt64, _ value: UInt32) throws(DriverError) {
    try mmio.store(offset: offset, width: .u32, value: UInt64(value), ordering: .relaxed).get()
  }
  /// 64-bit registers are written low half first; the controller latches on
  /// the high half (xHCI 1.2 section 5.1).
  func write64(_ offset: UInt64, _ value: UInt64) throws(DriverError) {
    try write32(offset, UInt32(truncatingIfNeeded: value))
    try write32(offset + 4, UInt32(truncatingIfNeeded: value >> 32))
  }
  func portRegister(_ port: UInt8) -> UInt64 { operational + 0x400 + 0x10 * UInt64(port - 1) }

  /// Polls `done`, taking events in between, for at most `timeout`.
  func waitFor(
    _ timeout: UInt64 = UsbHostLimits.timeoutMicroseconds, _ done: () -> Bool
  ) throws(DriverError) {
    var waited: UInt64 = 0
    while true {
      try takeEvents()
      if done() { return }
      guard waited < timeout else { throw .deviceNotResponding }
      delay.wait(microseconds: 1000)
      waited += 1000
      let status = try read32(operational + 0x04)
      if status & (1 << 2 | 1 << 12) != 0 {
        dead = true
        throw .hardware(status, "host controller reported a fatal error")
      }
    }
  }
  func awaitRegister(
    _ offset: UInt64, mask: UInt32, equals: UInt32, timeout: UInt64 = 1_000_000
  ) throws(DriverError) {
    var waited: UInt64 = 0
    while try read32(offset) & mask != equals {
      guard waited < timeout else { throw .deviceNotResponding }
      delay.wait(microseconds: 1000)
      waited += 1000
    }
  }

  // MARK: Bring-up

  /// Takes the controller from firmware, resets it and starts it. Devices
  /// already connected are reported by the first `service()`.
  public init(
    registers: any MmioRegisterBackend, memory: any UsbDmaMemory, delay: any UsbDelay
  ) throws(DriverError) {
    mmio = registers
    self.memory = memory
    self.delay = delay
    func load(_ offset: UInt64) throws(DriverError) -> UInt32 {
      UInt32(
        truncatingIfNeeded: try registers.load(offset: offset, width: .u32, ordering: .relaxed)
          .get())
    }
    func store(_ offset: UInt64, _ value: UInt32) throws(DriverError) {
      try registers.store(offset: offset, width: .u32, value: UInt64(value), ordering: .relaxed)
        .get()
    }
    func settle(_ offset: UInt64, _ mask: UInt32, _ equals: UInt32) throws(DriverError) {
      var waited = 0
      while try load(offset) & mask != equals {
        guard waited < 1_000_000 else { throw .deviceNotResponding }
        delay.wait(microseconds: 1000)
        waited += 1000
      }
    }
    let size = registers.byteCount
    guard size >= 0x40 else { throw .unsupported("register block is too small for xHCI") }
    let capability = try load(0)
    let length = UInt64(capability & 0xff)
    let structural1 = try load(0x04)
    let structural2 = try load(0x08)
    let structural3 = try load(0x0c)
    rootExitLatency = (structural3 & 0xff, structural3 >> 16)
    let parameters = try load(0x10)
    let doorbellOffset = UInt64(try load(0x14) & ~3)
    let runtimeOffset = UInt64(try load(0x18) & ~0x1f)
    let slotCount = Int(structural1 & 0xff)
    let portCount = Int(structural1 >> 24)
    // Every offset comes from the device: check each against the block.
    guard length >= 0x20, slotCount > 0, portCount > 0,
      length + 0x400 + 0x10 * UInt64(portCount) <= size,
      runtimeOffset >= 0x20, runtimeOffset + 0x40 <= size,
      doorbellOffset >= 0x20, doorbellOffset + 4 * UInt64(slotCount + 1) <= size
    else { throw .unsupported("xHCI capability registers describe an impossible layout") }
    operational = length
    runtime = runtimeOffset
    doorbells = doorbellOffset
    contextBytes = parameters & 1 << 2 != 0 ? 64 : 32
    let streamArraySize = parameters >> 12 & 0xf
    streamArrayEntries = streamArraySize == 0 ? 0 : 1 << Int(streamArraySize + 1)
    self.slotCount = slotCount
    self.portCount = portCount

    // Extended capabilities: firmware handoff and the protocol of each port.
    var revisions = [UInt8](repeating: 0, count: portCount)
    var hardwareLPM = [Bool](repeating: false, count: portCount)
    var besl = [Bool](repeating: false, count: portCount)
    var pointer = UInt64(parameters >> 16) << 2
    var visited = 0
    while pointer != 0, visited < 64 {
      guard pointer + 4 <= size else {
        throw .unsupported("xHCI extended capability lies outside the register block")
      }
      let header = try load(pointer)
      switch header & 0xff {
      case 1:
        // USB legacy support: claim ownership and wait for firmware to let go.
        if header & 1 << 16 != 0 || header & 1 << 24 == 0 {
          try store(pointer, header | 1 << 24)
          try settle(pointer, 1 << 16, 0)
        }
        if pointer + 8 <= size {
          // No SMI may reach firmware once the OS owns the controller.
          let enables: UInt32 = 1 | 1 << 4 | 0xf << 13
          try store(pointer + 4, try load(pointer + 4) & ~enables | 0xe000_0000)
        }
      case 2:
        guard pointer + 12 <= size else { break }
        let ports = try load(pointer + 8)
        let first = Int(ports & 0xff)
        let count = Int(ports >> 8 & 0xff)
        if first >= 1, first + count - 1 <= portCount {
          for port in first..<first + count {
            revisions[port - 1] = UInt8(header >> 24)
            hardwareLPM[port - 1] = header >> 24 == 2 && ports & 1 << 19 != 0
            besl[port - 1] = header >> 24 == 2 && ports & 1 << 20 != 0
          }
        }
      default: break
      }
      let next = UInt64(header >> 8 & 0xff) << 2
      if next == 0 { break }
      pointer += next
      visited += 1
    }
    portRevision = revisions
    portHardwareLPM = hardwareLPM
    portBESL = besl

    // Memory the controller keeps for as long as the driver runs. It is
    // allocated once; `start` clears and reuses it when the controller has
    // to be reset again (a resume that lost its state).
    let dcbaa = try memory.allocate(bytes: 4096).get()
    self.dcbaa = dcbaa
    let scratch = Int(structural2 >> 27 & 0x1f | (structural2 >> 21 & 0x1f) << 5)
    if scratch > 0 {
      let array = try memory.allocate(bytes: (scratch * 8 + 4095) & ~4095).get()
      var entries = [UInt8]()
      for _ in 0..<scratch {
        let page = try memory.allocate(bytes: 4096).get()
        for shift in stride(from: 0, to: 64, by: 8) {
          entries.append(UInt8(truncatingIfNeeded: page >> UInt64(shift)))
        }
      }
      try memory.write(array, entries).get()
      scratchpad = array
    } else {
      scratchpad = 0
    }
    command = ProducerRing(base: try memory.allocate(bytes: ProducerRing.bytes).get())
    eventBase = try memory.allocate(bytes: Self.eventSlots * 16).get()
    eventTable = try memory.allocate(bytes: 4096).get()
    try start()
  }

  /// Halts and resets the controller, programs it from nothing and runs it.
  /// Every device slot the controller had is gone afterwards.
  func start() throws(DriverError) {
    let status = operational + 0x04
    try write32(operational, try read32(operational) & ~1)
    try awaitRegister(status, mask: 1, equals: 1)
    try write32(operational, 1 << 1)
    try awaitRegister(operational, mask: 1 << 1, equals: 0)
    try awaitRegister(status, mask: 1 << 11, equals: 0)
    guard try read32(operational + 0x08) & 1 != 0 else {
      throw .unsupported("controller does not support 4 KiB pages")
    }
    try write32(operational + 0x38, UInt32(slotCount))
    var contexts = [UInt8](repeating: 0, count: 4096)
    for index in 0..<8 { contexts[index] = UInt8(truncatingIfNeeded: scratchpad >> UInt64(index * 8)) }
    try memory.write(dcbaa, contexts).get()
    try write64(operational + 0x30, dcbaa)
    try startCommandRing()

    // One event ring segment on interrupter 0.
    try memory.write(eventBase, [UInt8](repeating: 0, count: Self.eventSlots * 16)).get()
    eventIndex = 0
    eventCycle = 1
    try memory.write(
      eventTable,
      words([
        UInt32(truncatingIfNeeded: eventBase), UInt32(truncatingIfNeeded: eventBase >> 32),
        UInt32(Self.eventSlots), 0,
      ])
    ).get()
    try programInterrupter()
    // The frame counter starts again from zero; time does not go back.
    if lastFrame != 0 || frameEpoch != 0 { frameEpoch += 1 << 14 }
    lastFrame = 0
    wrapCounted = false
    // Run, with interrupts and with an event each time the frame counter wraps.
    try write32(operational, 1 | 1 << 2 | 1 << 10)
    try awaitRegister(status, mask: 1, equals: 0)

    // Power every port, then look at all of them on the next service.
    for port in 1...UInt8(portCount) {
      let register = portRegister(port)
      let value = try read32(register)
      if value & 1 << 9 == 0 { try write32(register, value & Self.portPreserve | 1 << 9) }
      changedPorts.insert(port)
    }
  }

  /// Points the controller at an empty command ring.
  func startCommandRing() throws(DriverError) {
    try memory.write(command.base, [UInt8](repeating: 0, count: ProducerRing.bytes)).get()
    command = ProducerRing(base: command.base)
    commandResults = [:]
    try write64(operational + 0x18, command.base | 1)
  }

  /// Interrupter 0: the event ring segment table, the dequeue pointer at
  /// the driver's own position, and interrupts enabled.
  func programInterrupter() throws(DriverError) {
    let interrupter = runtime + 0x20
    try write32(interrupter + 0x08, 1)
    try write64(interrupter + 0x18, eventBase + UInt64(eventIndex * 16))
    try write64(interrupter + 0x10, eventTable)
    try write32(interrupter, 0b11)
  }

  /// Bits of PORTSC that must be written back unchanged; the rest are
  /// write-one-to-clear or commands and are written only on purpose.
  static let portPreserve: UInt32 = 1 << 9 | 3 << 14 | 7 << 25
  static let portChanges: UInt32 = 0x7f << 17

  // MARK: Events

  var microframe: UInt64 {
    get throws(DriverError) {
      // The counter wraps every two seconds. Each wrap raises an event, so
      // none is missed however long the bus was idle; a wrap seen here
      // before its event arrives is counted once and the event then skipped.
      let now = try read32(runtime) & 0x3fff
      if now < lastFrame, !wrapCounted {
        frameEpoch += 1 << 14
        wrapCounted = true
      }
      lastFrame = now
      return frameEpoch + UInt64(now)
    }
  }

  func takeEvents() throws(DriverError) {
    guard !dead else { throw .deviceNotResponding }
    let startIndex = eventIndex
    // Take everything pending first: the batch's frame-counter wraps are
    // counted before any of its transfers is stamped, whatever order the
    // controller wrote them in.
    var batch: [TRB] = []
    while batch.count < Self.eventSlots {
      let raw = try memory.read(eventBase + UInt64(eventIndex * 16), count: 16).get()
      guard raw.count == 16 else { throw .hardware(0, "event ring memory is unreadable") }
      let event = TRB(bytes: raw)
      guard event.control & 1 == eventCycle else { break }
      eventIndex += 1
      if eventIndex == Self.eventSlots {
        eventIndex = 0
        eventCycle ^= 1
      }
      if event.type == TRBType.frameWrap {
        if wrapCounted {
          wrapCounted = false
        } else {
          frameEpoch += 1 << 14
          lastFrame = 0
        }
      } else {
        batch.append(event)
      }
    }
    let consumed = !batch.isEmpty || eventIndex != startIndex
    var stamp: UInt64?
    for event in batch {
      let code = event.status >> 24
      switch event.type {
      case TRBType.commandCompletion:
        commandResults[event.parameter] = (code, UInt8(event.control >> 24))
      case TRBType.portStatusChange:
        let port = UInt8(truncatingIfNeeded: event.parameter >> 24)
        if port >= 1, Int(port) <= portCount { changedPorts.insert(port) }
      case TRBType.transferEvent:
        if stamp == nil { stamp = try microframe }
        try transferEvent(
          slot: UInt8(event.control >> 24), dci: UInt8(event.control >> 16 & 0x1f),
          pointer: event.parameter, code: code, residual: Int(event.status & 0xff_ffff),
          microframe: stamp!)
      default: break
      }
    }
    if consumed {
      let interrupter = runtime + 0x20
      try write64(interrupter + 0x18, eventBase + UInt64(eventIndex * 16) | 1 << 3)
      try write32(interrupter, 0b11)
      try write32(operational + 0x04, 1 << 3)
    }
    // Commands take events of their own, so this runs once the batch is done.
    while let id = controlRestarts.popFirst() {
      if let slot = slots[id] { try restartControl(slot) }
    }
  }

  /// Resets a halted control endpoint and resumes it at the first request
  /// still queued, leaving those requests in place.
  private func restartControl(_ slot: Slot) throws(DriverError) {
    guard slot.halted.contains(1), let ring = slot.rings[1],
      let first = slot.pending[1]?.first?.setupTRB
    else { return }
    try run(TRB(type: TRBType.resetEndpoint, flags: UInt32(slot.id) << 24 | 1 << 16))
    // The ring is one segment: a request at a higher address than the
    // enqueue point was written before the ring last wrapped and toggled.
    let cycle = first < ring.enqueueAddress ? ring.cycle : ring.cycle ^ 1
    try run(
      TRB(
        parameter: first | UInt64(cycle), type: TRBType.setDequeue,
        flags: UInt32(slot.id) << 24 | 1 << 16))
    slot.halted.remove(1)
    try write32(doorbells + 4 * UInt64(slot.id), 1)
  }

  private func transferEvent(
    slot slotID: UInt8, dci: UInt8, pointer: UInt64, code: UInt32, residual: Int,
    microframe: UInt64
  ) throws(DriverError) {
    guard let slot = slots[slotID], let queue = slot.pending[dci],
      let position = queue.firstIndex(where: { transfer in
        transfer.lastTRB == pointer || transfer.setupTRB == pointer
          || transfer.packetIndex[pointer] != nil
          || transfer.dataTRBs.contains { $0.address == pointer }
      })
    else { return }
    if let packet = queue[position].packetIndex[pointer] {
      try isochronousEvent(
        slot, dci: dci, position: position, packet: packet, code: code, residual: residual,
        microframe: microframe)
      return
    }
    var transfer = queue[position]
    var moved = 0
    let onData = transfer.dataTRBs.contains { $0.address == pointer }
    if let index = transfer.dataTRBs.firstIndex(where: { $0.address == pointer }) {
      for earlier in transfer.dataTRBs[..<index] { moved += earlier.length }
      moved += transfer.dataTRBs[index].length - min(residual, transfer.dataTRBs[index].length)
    } else {
      moved = transfer.shortTransferred ?? transfer.length
    }
    let status: UsbTransferStatus
    switch code {
    case Completion.success, Completion.shortPacket:
      if pointer == transfer.setupTRB { return }  // a setup stage does not complete a transfer
      if transfer.isControl, pointer != transfer.lastTRB {
        // The data stage ended short; the status stage still follows.
        transfer.shortTransferred = moved
        slot.pending[dci]![position] = transfer
        return
      }
      status = .completed
    case Completion.stall:
      status = .stalled
      slot.halted.insert(dci)
    case Completion.transaction:
      status = .transactionError
      slot.halted.insert(dci)
    case Completion.babble:
      status = .babble
      slot.halted.insert(dci)
    case Completion.stopped, Completion.stoppedLengthInvalid:
      // Stopped under a control request whose time ran out: the host took
      // it back, nobody cancelled it.
      status = transfer.deadline <= microframe ? .timedOut : .cancelled
    default:
      status = .controller(code)
      slot.halted.insert(dci)
    }
    if status != .completed, !onData { moved = transfer.shortTransferred ?? 0 }
    // The stream's ring is left where the transfer broke off.
    if status != .completed, transfer.stream != 0 {
      slot.streams[dci]?.dirty.insert(transfer.stream)
    }
    slot.pending[dci]!.remove(at: position)
    // A control endpoint's halt ends with the request that caused it: the
    // requests queued behind it are other callers' and still run.
    if dci == 1, slot.halted.contains(dci), !slot.pending[dci]!.isEmpty {
      controlRestarts.insert(slotID)
    }
    try finish(transfer, slot: slot, dci: dci, status: status, moved: moved, microframe: microframe)
  }

  func finish(
    _ transfer: PendingTransfer, slot: Slot, dci: UInt8, status: UsbTransferStatus, moved: Int,
    microframe: UInt64
  ) throws(DriverError) {
    if transfer.deadline != .max { timedControls.remove(transfer.id) }
    if transfer.stream == 0 {
      slot.rings[dci]?.outstanding -= transfer.trbCount
    } else {
      slot.streams[dci]?.retire(transfer.stream, transfer.trbCount)
    }
    var data: [UInt8] = []
    var moved = min(moved, transfer.length)
    var packets: [UsbPacketResult] = []
    if !transfer.packets.isEmpty {
      // A packet the controller never reported takes the transfer's fate;
      // in a transfer that otherwise ran, its service interval was missed.
      let unreported: UsbTransferStatus = status == .completed ? .missed : status
      moved = 0
      var image: [UInt8] = []
      if transfer.isInput, status != .deviceRemoved,
        transfer.packets.contains(where: { $0.moved > 0 })
      {
        let last = transfer.packets[transfer.packets.count - 1]
        image = try memory.read(transfer.buffer, count: last.bufferOffset + last.length).get()
        data = [UInt8](repeating: 0, count: transfer.length)
      }
      packets.reserveCapacity(transfer.packets.count)
      for packet in transfer.packets {
        let count = min(packet.moved, packet.length)
        if count > 0, !image.isEmpty {
          data.replaceSubrange(
            packet.dataOffset..<packet.dataOffset + count,
            with: image[packet.bufferOffset..<packet.bufferOffset + count])
        }
        moved += count
        packets.append(
          UsbPacketResult(
            status: packet.status ?? unreported, offset: packet.dataOffset, transferred: count))
      }
    } else if transfer.isInput, moved > 0, status != .deviceRemoved {
      data = try memory.read(transfer.buffer, count: moved).get()
    }
    releaseBuffer(transfer.buffer, transfer.bufferBytes)
    let completion = UsbCompletion(
      tag: transfer.tag, slot: slot.id, endpoint: transfer.endpoint, status: status, data: data,
      transferred: moved, microframe: microframe, packets: packets)
    if transfer.synchronous {
      finished[transfer.id] = completion
    } else if slot.hub != nil, transfer.tag == HubState.statusTag, dci != 1 {
      if status == .completed { hubsToScan.insert(slot.id) }
    } else {
      completions.append(completion)
    }
  }

  // MARK: Commands

  @discardableResult
  func run(_ trb: TRB) throws(DriverError) -> UInt8 {
    guard !asleep else { throw .invalidRequest("host controller is suspended") }
    guard command.hasRoom(1) else { throw .outOfMemory }
    let address = try command.push(trb, chain: false, memory: memory)
    try write32(doorbells, 0)
    defer { command.outstanding -= 1 }
    try waitFor { self.commandResults[address] != nil }
    let result = commandResults.removeValue(forKey: address)!
    guard result.code == Completion.success else {
      throw .hardware(result.code, "xHCI command \(trb.type) failed")
    }
    return result.slot
  }

  // MARK: Buffers

  func takeBuffer(_ bytes: Int) throws(DriverError) -> (address: UInt64, bytes: Int) {
    let rounded = max(4096, (bytes + 4095) & ~4095)
    if let cached = bufferCache[rounded]?.popLast() { return (cached, rounded) }
    return (try memory.allocate(bytes: rounded).get(), rounded)
  }
  func releaseBuffer(_ address: UInt64, _ bytes: Int) {
    if bytes <= 65536, (bufferCache[bytes]?.count ?? 0) < 8 {
      bufferCache[bytes, default: []].append(address)
    } else {
      memory.release(address, bytes: bytes)
    }
  }

  // MARK: Transfers

  static func dci(_ endpoint: UInt8) -> UInt8 {
    endpoint & 0x0f == 0 ? 1 : (endpoint & 0x0f) * 2 + (endpoint & 0x80 != 0 ? 1 : 0)
  }

  /// Clears a halt left by a failed transfer: resets the endpoint and moves
  /// its dequeue pointer past everything queued, cancelling what is left.
  func recover(_ slot: Slot, dci: UInt8) throws(DriverError) {
    guard let ring = slot.rings[dci] else { return }
    try run(
      TRB(type: TRBType.resetEndpoint, flags: UInt32(slot.id) << 24 | UInt32(dci) << 16))
    try rewind(slot, dci: dci, ring)
    slot.halted.remove(dci)
  }

  func discard(_ slot: Slot, dci: UInt8, status: UsbTransferStatus) throws(DriverError) {
    let stamp = dead ? 0 : try microframe
    for transfer in slot.pending[dci] ?? [] {
      if transfer.stream != 0 { slot.streams[dci]?.dirty.insert(transfer.stream) }
      // A control request taken back because its time ran out says so; what
      // was queued behind it on the endpoint is cancelled like any other.
      let expired = status == .cancelled && transfer.deadline <= stamp
      try finish(
        transfer, slot: slot, dci: dci, status: expired ? .timedOut : status,
        moved: transfer.shortTransferred ?? 0, microframe: stamp)
    }
    slot.pending[dci] = []
    slot.rings[dci]?.outstanding = 0
  }

  /// Cancels everything queued on a stopped endpoint and moves the
  /// controller's dequeue pointer to where the next transfer will be
  /// written: on the endpoint's ring, or on the ring of every stream a
  /// transfer was left on.
  func rewind(_ slot: Slot, dci: UInt8, _ ring: ProducerRing) throws(DriverError) {
    try discard(slot, dci: dci, status: .cancelled)
    guard let set = slot.streams[dci] else {
      try run(
        TRB(
          parameter: ring.enqueueAddress | UInt64(ring.cycle), type: TRBType.setDequeue,
          flags: UInt32(slot.id) << 24 | UInt32(dci) << 16))
      return
    }
    for stream in set.dirty.sorted() {
      guard let ring = set.ring(stream) else { continue }
      // Stream context type 1: the pointer is a transfer ring.
      try run(
        TRB(
          parameter: ring.enqueueAddress | 1 << 1 | UInt64(ring.cycle),
          status: UInt32(stream) << 16, type: TRBType.setDequeue,
          flags: UInt32(slot.id) << 24 | UInt32(dci) << 16))
      slot.streams[dci]?.reset(stream)
    }
    slot.streams[dci]?.dirty = []
  }

  /// Stops an endpoint and cancels every transfer queued on it.
  /// `suspending` tells the controller the device is about to be suspended
  /// (xHCI 1.2 section 4.15.1.1).
  func stop(_ slot: Slot, dci: UInt8, suspending: Bool = false) throws(DriverError) {
    guard let ring = slot.rings[dci] else { return }
    try run(
      TRB(
        type: TRBType.stopEndpoint,
        flags: UInt32(slot.id) << 24 | UInt32(dci) << 16 | (suspending ? 1 << 23 : 0)))
    try rewind(slot, dci: dci, ring)
  }

  private func enqueue(
    _ slot: Slot, endpoint: UInt8, setup: UsbSetup?, data: UsbTransferData, tag: UInt64,
    synchronous: Bool, stream: UInt16 = 0
  ) throws(DriverError) -> UInt64 {
    let dci = Self.dci(endpoint)
    guard slot.rings[dci] != nil else { throw .invalidRequest("no such endpoint") }
    // An endpoint running streams moves data on a stream and nowhere else.
    if let set = slot.streams[dci] {
      guard set.ring(stream) != nil else { throw .invalidRequest("no such stream") }
    } else {
      guard stream == 0 else { throw .invalidRequest("endpoint has no streams") }
    }
    guard !asleep, !slot.suspended else { throw .invalidRequest("device is suspended") }
    if slot.halted.contains(dci) {
      // Control endpoints recover from a protocol stall on their own; other
      // endpoints stay halted until the class driver clears the halt.
      guard dci == 1 else { throw .invalidRequest("endpoint is halted") }
      try recover(slot, dci: dci)
    }
    let length: Int
    let isInput: Bool
    switch data {
    case .input(let count):
      length = count
      isInput = true
    case .output(let bytes):
      length = bytes.count
      isInput = false
    }
    guard length >= 0, length <= UsbHostLimits.transferBytes else {
      throw .invalidRequest("transfer is larger than the host accepts")
    }
    if setup == nil {
      guard let description = slot.endpoints[endpoint & 0x8f], description.isInput == isInput
      else { throw .invalidRequest("transfer direction does not match the endpoint") }
      guard description.transferType != .isochronous else {
        throw .invalidRequest("an isochronous endpoint takes isochronous transfers only")
      }
    } else {
      guard length <= 0xffff else { throw .invalidRequest("control data exceeds wLength") }
    }
    // Read before anything is written to the ring: a failed read leaves
    // nothing half queued.
    let deadline =
      setup != nil && !synchronous
      ? try microframe + UsbHostLimits.timeoutMicroseconds / 125 : UInt64.max
    let (buffer, bufferBytes) = try takeBuffer(length)
    if case .output(let bytes) = data, !bytes.isEmpty {
      if case .failure(let error) = memory.write(buffer, bytes) {
        releaseBuffer(buffer, bufferBytes)
        throw error
      }
    }
    var ring = slot.streams[dci]?.ring(stream) ?? slot.rings[dci]!
    // Split data at 64 KiB boundaries, as a TRB's buffer may not cross one.
    var chunks: [(address: UInt64, length: Int)] = []
    var offset = 0
    while offset < length {
      let address = buffer + UInt64(offset)
      let chunk = min(length - offset, 0x10000 - Int(address & 0xffff))
      chunks.append((address, chunk))
      offset += chunk
    }
    let trbCount = setup == nil ? max(1, chunks.count) : 2 + (length > 0 ? 1 : 0)
    guard ring.hasRoom(trbCount) else {
      releaseBuffer(buffer, bufferBytes)
      throw .outOfMemory
    }
    var dataTRBs: [(address: UInt64, length: Int)] = []
    var last: UInt64 = 0
    var setupTRB: UInt64?
    do throws(DriverError) {
      if let setup {
        guard chunks.count <= 1 else { throw .invalidRequest("control data too long") }
        let packet =
          UInt64(setup.requestType) | UInt64(setup.request) << 8 | UInt64(setup.value) << 16
          | UInt64(setup.index) << 32 | UInt64(length) << 48
        let direction: UInt32 = length == 0 ? 0 : isInput ? 3 : 2
        setupTRB = try ring.push(
          TRB(parameter: packet, status: 8, type: TRBType.setup, flags: 1 << 6 | direction << 16),
          chain: false, memory: memory)
        if length > 0 {
          let address = try ring.push(
            TRB(
              parameter: buffer, status: UInt32(length), type: TRBType.data,
              flags: 1 << 2 | (isInput ? 1 << 16 : 0)), chain: false, memory: memory)
          dataTRBs.append((address, length))
        }
        last = try ring.push(
          TRB(type: TRBType.status, flags: 1 << 5 | (length > 0 && isInput ? 0 : 1 << 16)),
          chain: false, memory: memory)
      } else {
        let packet = max(1, Int(slot.endpoints[endpoint & 0x8f]!.maxPacketBytes))
        if chunks.isEmpty { chunks.append((buffer, 0)) }
        var remaining = length
        for (index, chunk) in chunks.enumerated() {
          remaining -= chunk.length
          let final = index == chunks.count - 1
          let packetsLeft = UInt32(min(31, (remaining + packet - 1) / packet))
          last = try ring.push(
            TRB(
              parameter: chunk.address, status: UInt32(chunk.length) | packetsLeft << 17,
              type: TRBType.normal, flags: 1 << 2 | (final ? 1 << 5 : 1 << 4)),
            chain: !final, memory: memory)
          dataTRBs.append((last, chunk.length))
        }
      }
    } catch {
      // A ring write failed part-way: the controller has not been told, and
      // the cycle bits written so far are not yet followed by a doorbell.
      releaseBuffer(buffer, bufferBytes)
      dead = true
      throw error
    }
    if stream == 0 { slot.rings[dci] = ring } else { slot.streams[dci]!.store(stream, ring) }
    let id = nextTransfer
    nextTransfer += 1
    var transfer = PendingTransfer(
      id: id, tag: tag, synchronous: synchronous, endpoint: endpoint, isInput: isInput,
      isControl: setup != nil, buffer: buffer, bufferBytes: bufferBytes, length: length,
      dataTRBs: dataTRBs, lastTRB: last, setupTRB: setupTRB, trbCount: trbCount,
      shortTransferred: nil)
    transfer.stream = stream
    if setup != nil, !synchronous {
      // A waited-for request is taken back by its caller; a queued one has
      // nobody waiting, so the host gives it the same time and takes it
      // back from `service()`.
      transfer.deadline = deadline
      controlDeadlines.append((transfer.deadline, slot.id, id))
      timedControls.insert(id)
    }
    slot.pending[dci, default: []].append(transfer)
    try write32(doorbells + 4 * UInt64(slot.id), UInt32(dci) | UInt32(stream) << 16)
    return id
  }

  /// Takes back the queued control requests whose device has not answered
  /// in time: each completes with `timedOut`, and the default endpoint is
  /// usable again. The frame counter's wrap event brings `service()` here
  /// at least every two seconds, so no timer is needed. Costs nothing per
  /// request that finished in time beyond stepping over its entry.
  func expireControls() throws(DriverError) {
    guard controlDeadlineHead < controlDeadlines.count else { return }
    let now = try microframe
    while controlDeadlineHead < controlDeadlines.count {
      let entry = controlDeadlines[controlDeadlineHead]
      if timedControls.contains(entry.id) {
        guard entry.deadline <= now else { break }
        // A suspended device's endpoints are stopped already and hold nothing.
        if let slot = slots[entry.slot] { try stop(slot, dci: 1) }
        timedControls.remove(entry.id)
      }
      controlDeadlineHead += 1
    }
    if controlDeadlineHead == controlDeadlines.count {
      controlDeadlines.removeAll(keepingCapacity: true)
      controlDeadlineHead = 0
    } else if controlDeadlineHead >= 64, controlDeadlineHead * 2 >= controlDeadlines.count {
      controlDeadlines.removeFirst(controlDeadlineHead)
      controlDeadlineHead = 0
    }
  }

  func perform(
    _ slot: Slot, endpoint: UInt8, setup: UsbSetup?, data: UsbTransferData,
    timeout: UInt64, stream: UInt16 = 0
  ) throws(DriverError) -> UsbCompletion {
    let id = try enqueue(
      slot, endpoint: endpoint, setup: setup, data: data, tag: 0, synchronous: true, stream: stream)
    do throws(DriverError) {
      try waitFor(timeout) { self.finished[id] != nil }
    } catch {
      guard error == .deviceNotResponding, !dead else { throw error }
      // Timed out: take the transfer back from the controller.
      try stop(slot, dci: Self.dci(endpoint))
      if let late = finished.removeValue(forKey: id), late.status != .cancelled { return late }
      return UsbCompletion(
        tag: 0, slot: slot.id, endpoint: endpoint, status: .timedOut, data: [], transferred: 0,
        microframe: try microframe, packets: [])
    }
    return finished.removeValue(forKey: id)!
  }

  // MARK: The UsbDevice family

  /// A control transfer on the default endpoint, waited for.
  public func control(
    slot: UInt8, _ setup: UsbSetup, _ data: UsbTransferData = .output([]),
    timeoutMicroseconds: UInt64 = UsbHostLimits.timeoutMicroseconds
  ) -> Result<UsbCompletion, DriverError> {
    guard let slot = slots[slot] else { return .failure(.deviceRemoved) }
    if case .input = data, setup.requestType & 0x80 == 0 {
      return .failure(.invalidRequest("request direction does not match its data"))
    }
    do throws(DriverError) {
      return .success(
        try perform(slot, endpoint: 0, setup: setup, data: data, timeout: timeoutMicroseconds))
    } catch { return .failure(error) }
  }

  /// A bulk or interrupt transfer, waited for. `stream` names the bulk
  /// stream on an endpoint that runs streams and is zero on any other.
  public func transfer(
    slot: UInt8, endpoint: UInt8, _ data: UsbTransferData, stream: UInt16 = 0,
    timeoutMicroseconds: UInt64 = UsbHostLimits.timeoutMicroseconds
  ) -> Result<UsbCompletion, DriverError> {
    guard let slot = slots[slot] else { return .failure(.deviceRemoved) }
    guard endpoint & 0x0f != 0 else { return .failure(.invalidRequest("not a data endpoint")) }
    do throws(DriverError) {
      return .success(
        try perform(
          slot, endpoint: endpoint, setup: nil, data: data, timeout: timeoutMicroseconds,
          stream: stream))
    } catch { return .failure(error) }
  }

  /// Queues a bulk or interrupt transfer; its completion comes back from
  /// `service()` carrying `tag`.
  public func submit(
    slot: UInt8, endpoint: UInt8, _ data: UsbTransferData, stream: UInt16 = 0, tag: UInt64
  ) -> Result<Void, DriverError> {
    guard let slot = slots[slot] else { return .failure(.deviceRemoved) }
    guard endpoint & 0x0f != 0 else { return .failure(.invalidRequest("not a data endpoint")) }
    do throws(DriverError) {
      _ = try enqueue(
        slot, endpoint: endpoint, setup: nil, data: data, tag: tag, synchronous: false,
        stream: stream)
      return .success(())
    } catch { return .failure(error) }
  }

  /// Queues a control transfer on the default endpoint; its completion comes
  /// back from `service()` carrying `tag`.
  public func submitControl(
    slot: UInt8, _ setup: UsbSetup, _ data: UsbTransferData = .output([]), tag: UInt64
  ) -> Result<Void, DriverError> {
    guard let slot = slots[slot] else { return .failure(.deviceRemoved) }
    if case .input = data, setup.requestType & 0x80 == 0 {
      return .failure(.invalidRequest("request direction does not match its data"))
    }
    do throws(DriverError) {
      _ = try enqueue(slot, endpoint: 0, setup: setup, data: data, tag: tag, synchronous: false)
      return .success(())
    } catch { return .failure(error) }
  }

  /// Cancels everything queued on an endpoint; each transfer completes with
  /// `cancelled` (or its real outcome, if it finished first).
  public func cancel(slot: UInt8, endpoint: UInt8) -> Result<Void, DriverError> {
    guard let slot = slots[slot] else { return .failure(.deviceRemoved) }
    do throws(DriverError) {
      try stop(slot, dci: Self.dci(endpoint))
      return .success(())
    } catch { return .failure(error) }
  }

  /// Recovers a halted endpoint: resets it in the controller and clears
  /// ENDPOINT_HALT on the device, which also resets the data toggle.
  public func clearHalt(slot: UInt8, endpoint: UInt8) -> Result<Void, DriverError> {
    guard let state = slots[slot] else { return .failure(.deviceRemoved) }
    do throws(DriverError) {
      let dci = Self.dci(endpoint)
      if state.halted.contains(dci) { try recover(state, dci: dci) }
      let cleared = try perform(
        state, endpoint: 0,
        setup: UsbSetup(requestType: 0x02, request: 1, value: 0, index: UInt16(endpoint)),
        data: .output([]), timeout: UsbHostLimits.timeoutMicroseconds)
      guard cleared.status == .completed else {
        return .failure(.hardware(0, "device refused to clear the endpoint halt"))
      }
      return .success(())
    } catch { return .failure(error) }
  }
}
