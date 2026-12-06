// An allocation-free polled xHCI and USB Mass Storage Bulk-Only writer for
// the debug kernel's dump path. The writer takes the controller over at panic
// time, resets it, enumerates one directly attached mass-storage device on a
// root port, and writes whole blocks through the reserved work area. Hubs,
// UAS and multi-device topology are deliberately outside this panic writer:
// taking down and retraining every hub on a dead system would multiply the
// failure surface without making the write itself more reliable.

private enum XHCI {
  static let capabilityLengthMask: UInt32 = 0xff
  static let operationalStatusHalted: UInt32 = 1
  static let operationalReset: UInt32 = 1 << 1
  static let operationalRun: UInt32 = 1
  static let operationalInterruptEnable: UInt32 = 1 << 2
  static let statusEventInterrupt: UInt32 = 1 << 3
  static let statusHostSystemError: UInt32 = 1 << 2
  static let statusControllerNotReady: UInt32 = 1 << 11
  static let statusHostControllerError: UInt32 = 1 << 12
  static let portPreserve: UInt32 = 1 << 9 | 3 << 14 | 7 << 25
  static let portChanges: UInt32 = 0x7f << 17

  static let trbNormal: UInt32 = 1
  static let trbSetup: UInt32 = 2
  static let trbData: UInt32 = 3
  static let trbStatus: UInt32 = 4
  static let trbLink: UInt32 = 6
  static let trbEnableSlot: UInt32 = 9
  static let trbDisableSlot: UInt32 = 10
  static let trbAddressDevice: UInt32 = 11
  static let trbConfigureEndpoint: UInt32 = 12
  static let trbEvaluateContext: UInt32 = 13
  static let trbTransferEvent: UInt32 = 32
  static let trbCommandCompletion: UInt32 = 33

  static let completionSuccess: UInt32 = 1
  static let completionShortPacket: UInt32 = 13
}

private struct PolledUSBRing {
  static let bytes = 4096
  static let slots = bytes / 16 - 1

  let base: UInt64
  var index = 0
  var cycle: UInt32 = 1

  init(base: UInt64) { self.base = base }
  var enqueueAddress: UInt64 { base + UInt64(index * 16) }
}

private struct PolledUSBEvent {
  let parameter: UInt64
  let status: UInt32
  let control: UInt32
  var type: UInt32 { control >> 10 & 0x3f }
  var completionCode: UInt32 { status >> 24 }
  var slot: UInt8 { UInt8(truncatingIfNeeded: control >> 24) }
  var endpoint: UInt8 { UInt8(truncatingIfNeeded: control >> 16 & 0x1f) }
  var residual: Int { Int(status & 0xff_ffff) }
}

private struct PolledUSBLayout {
  // Pages: 0 DCBAA, 1 scratchpad array, 2 command ring, 3 event-segment
  // table, 4 event ring, 5 device context, 6 input context, 7 endpoint-zero
  // ring, 8 bulk-out ring, 9 bulk-in ring, 10 control data, 11 CBW/CSW.
  static let fixedPages: UInt64 = 12
  static let dcbaaPage: UInt64 = 0
  static let scratchArrayPage: UInt64 = 1
  static let commandRingPage: UInt64 = 2
  static let eventTablePage: UInt64 = 3
  static let eventRingPage: UInt64 = 4
  static let deviceContextPage: UInt64 = 5
  static let inputContextPage: UInt64 = 6
  static let controlRingPage: UInt64 = 7
  static let bulkOutRingPage: UInt64 = 8
  static let bulkInRingPage: UInt64 = 9
  static let controlDataPage: UInt64 = 10
  static let massStoragePage: UInt64 = 11
  static let eventEntries = 256
  static let controlDataBytes = 4096

  let scratchpads: Int
  let transferPage: UInt64
  let transferBytes: UInt64

  init?(pages: UInt64, scratchpads: Int) {
    // One array page carries at most 512 scratchpad pointers. Anything more
    // is outside this fixed panic-writer layout rather than a reason to
    // allocate at panic time.
    guard scratchpads >= 0, scratchpads <= 512 else { return nil }
    self.scratchpads = scratchpads
    transferPage = Self.fixedPages + UInt64(scratchpads)
    guard transferPage < pages else { return nil }
    transferBytes = min((pages - transferPage) * 4096, 65_536)
  }
}

private struct PolledUSBMassStorageChoice {
  var configuration: UInt16 = 0
  var interfaceNumber: UInt8 = 0
  var inputEndpoint: UInt8 = 0
  var outputEndpoint: UInt8 = 0
  var inputPacket: UInt32 = 0
  var outputPacket: UInt32 = 0

  var complete: Bool {
    inputEndpoint & 0x80 != 0 && outputEndpoint & 0x80 == 0
      && inputEndpoint & 0x0f != 0 && outputEndpoint & 0x0f != 0
      && inputPacket != 0 && outputPacket != 0
  }
}

/// A polled Bulk-Only USB mass-storage boot-device writer over xHCI.
///
/// The value is constructed when the dump is written, not while the running
/// system still owns the controller: construction resets the controller. Its
/// scope is the boot device's common direct root-port attachment. The writer
/// uses no heap storage: every ring, context, descriptor buffer, CBW/CSW and
/// data block is in the composition's fixed work area.
public struct PolledUSBMassStorage<
  Registers: PolledUSBStorageRegisters, Memory: PolledUSBStorageMemory
>: ~Copyable {
  private let registers: Registers
  private let memory: Memory
  private let registerBase: UInt64
  private let area: PolledUSBStorageWorkArea
  private let partition: PolledUSBStoragePartition
  private let limits: PolledUSBStorageLimits

  private var operational: UInt64 = 0
  private var runtime: UInt64 = 0
  private var doorbells: UInt64 = 0
  private var extendedCapabilities: UInt64 = 0
  private var contextBytes = 32
  private var slotCount = 0
  private var portCount = 0
  private var layout: PolledUSBLayout?

  private var commandRing = PolledUSBRing(base: 0)
  private var controlRing = PolledUSBRing(base: 0)
  private var bulkOutRing = PolledUSBRing(base: 0)
  private var bulkInRing = PolledUSBRing(base: 0)
  private var eventIndex = 0
  private var eventCycle: UInt32 = 1

  private var slot: UInt8 = 0
  private var speed: UInt8 = 0
  private var choice = PolledUSBMassStorageChoice()
  private var inputDCI: UInt8 = 0
  private var outputDCI: UInt8 = 0
  private var tag: UInt32 = 1
  private var failed = false
  private var usableTransferBytes: UInt64 = 0

  public private(set) var blockBytes: UInt64 = 0
  public private(set) var deviceBlocks: UInt64 = 0

  public var blockCount: UInt64 { partition.blockCount }

  /// The buffer blocks are written from. It is a whole number of device
  /// blocks and never leaves the reserved work area.
  public var transfer: UnsafeMutableRawBufferPointer {
    guard let layout, usableTransferBytes != 0 else {
      return UnsafeMutableRawBufferPointer(start: nil, count: 0)
    }
    return UnsafeMutableRawBufferPointer(
      start: area.base + Int(layout.transferPage * 4096), count: Int(usableTransferBytes))
  }

  /// Take over the xHCI controller at `registerBase` and prepare to write
  /// `partition` of the first directly attached Bulk-Only mass-storage
  /// device found on its root ports. Nil when no such device is present or
  /// any bounded wait, descriptor, transport command or capacity check fails.
  public init?(
    registers: Registers,
    memory: Memory,
    registerBase: UInt64,
    workArea: PolledUSBStorageWorkArea,
    partition: PolledUSBStoragePartition,
    limits: PolledUSBStorageLimits = PolledUSBStorageLimits()
  ) {
    self.registers = registers
    self.memory = memory
    self.registerBase = registerBase
    area = workArea
    self.partition = partition
    self.limits = limits
    guard start() else { return nil }
  }

  @inline(__always)
  private func register32(_ offset: UInt64) -> UInt32 {
    registers.load32(registerBase + offset)
  }

  @inline(__always)
  private func setRegister32(_ offset: UInt64, _ value: UInt32) {
    registers.store32(registerBase + offset, value)
  }

  private func setRegister64(_ offset: UInt64, _ value: UInt64) {
    // xHCI 64-bit registers latch on the high half.
    setRegister32(offset, UInt32(truncatingIfNeeded: value))
    setRegister32(offset + 4, UInt32(truncatingIfNeeded: value >> 32))
  }

  private func pageBus(_ page: UInt64) -> UInt64 {
    area.bus + page * PolledUSBStorageWorkArea.pageBytes
  }

  private func busInArea(_ bus: UInt64, bytes: Int) -> Bool {
    guard bus >= area.bus, bytes >= 0 else { return false }
    let offset = bus - area.bus
    return offset <= area.bytes && UInt64(bytes) <= area.bytes - offset
  }

  private func cpuRange(_ bus: UInt64, count: Int) -> UnsafeRawBufferPointer {
    guard busInArea(bus, bytes: count) else {
      return UnsafeRawBufferPointer(start: nil, count: 0)
    }
    return UnsafeRawBufferPointer(start: area.base + Int(bus - area.bus), count: count)
  }

  private func stall(_ microseconds: UInt64) {
    if microseconds != 0 { registers.stall(microseconds: microseconds) }
  }

  private func awaitRegister(
    _ offset: UInt64, mask: UInt32, equals value: UInt32, timeout: UInt64
  ) -> Bool {
    var waited: UInt64 = 0
    while register32(offset) & mask != value {
      guard waited < timeout else { return false }
      stall(1000)
      waited += 1000
    }
    return true
  }

  // MARK: Fixed memory and TRB rings

  private static func writeTRB(
    memory: Memory, address: UInt64, parameter: UInt64, status: UInt32, type: UInt32,
    flags: UInt32
  ) {
    memory.store64(address, parameter)
    memory.store32(address + 8, status)
    memory.store32(address + 12, type << 10 | flags)
  }

  /// Push one TRB. The cycle bit is owned here, as is the ring's link back
  /// to its first entry when the producer wraps.
  private static func push(
    memory: Memory, ring: inout PolledUSBRing, parameter: UInt64, status: UInt32,
    type: UInt32, flags: UInt32
  ) -> UInt64 {
    let address = ring.enqueueAddress
    writeTRB(
      memory: memory, address: address, parameter: parameter, status: status, type: type,
      flags: flags & ~1 | ring.cycle)
    ring.index += 1
    if ring.index == PolledUSBRing.slots {
      let link = ring.base + UInt64(ring.index * 16)
      writeTRB(
        memory: memory, address: link, parameter: ring.base, status: 0,
        type: XHCI.trbLink, flags: (1 << 1) | ring.cycle | (flags & (1 << 4)))
      ring.index = 0
      ring.cycle ^= 1
    }
    return address
  }

  private func writeEventDequeue() {
    guard layout != nil else { return }
    let address = pageBus(PolledUSBLayout.eventRingPage) + UInt64(eventIndex * 16)
    setRegister64(runtime + 0x20 + 0x18, address | 1 << 3)
    setRegister32(runtime + 0x20, 0b11)
    setRegister32(operational + 0x04, XHCI.statusEventInterrupt)
  }

  /// Consume one event-ring entry if the controller has written it.
  private mutating func takeEvent() -> PolledUSBEvent? {
    guard layout != nil else { return nil }
    let base = pageBus(PolledUSBLayout.eventRingPage)
    let address = base + UInt64(eventIndex * 16)
    let control = memory.load32(address + 12)
    guard control & 1 == eventCycle else { return nil }
    let event = PolledUSBEvent(
      parameter: memory.load64(address), status: memory.load32(address + 8), control: control)
    eventIndex += 1
    if eventIndex == PolledUSBLayout.eventEntries {
      eventIndex = 0
      eventCycle ^= 1
    }
    writeEventDequeue()
    return event
  }

  /// Wait for an event of `type`, discarding port-status and frame-wrap
  /// events that are irrelevant to the one outstanding operation.
  private mutating func waitEvent(type: UInt32) -> PolledUSBEvent? {
    var spins: UInt64 = 0
    var waited: UInt64 = 0
    while true {
      while let event = takeEvent() {
        if event.type == type { return event }
      }
      let status = register32(operational + 0x04)
      if status & (XHCI.statusHostSystemError | XHCI.statusHostControllerError) != 0 {
        failed = true
        return nil
      }
      if spins < limits.spins {
        spins += 1
        continue
      }
      guard waited < limits.commandMicroseconds else { return nil }
      stall(limits.pollMicroseconds)
      waited += limits.pollMicroseconds
    }
  }

  private mutating func runCommand(type: UInt32, parameter: UInt64 = 0, flags: UInt32 = 0)
    -> (code: UInt32, slot: UInt8)?
  {
    let address = Self.push(
      memory: memory, ring: &commandRing, parameter: parameter, status: 0, type: type,
      flags: flags)
    setRegister32(doorbells, 0)
    while let event = waitEvent(type: XHCI.trbCommandCompletion) {
      guard event.parameter == address else { continue }
      return (event.completionCode, event.slot)
    }
    return nil
  }

  private func endpointDCI(_ endpoint: UInt8) -> UInt8 {
    endpoint & 0x0f == 0 ? 1 : (endpoint & 0x0f) * 2 + (endpoint & 0x80 != 0 ? 1 : 0)
  }

  // MARK: Controller bring-up

  private func portRegister(_ port: Int) -> UInt64 {
    operational + 0x400 + 0x10 * UInt64(port - 1)
  }

  private func portMajor(_ wanted: Int) -> UInt8 {
    var pointer = extendedCapabilities
    var visited = 0
    while pointer != 0, visited < 64 {
      let header = register32(pointer)
      if header & 0xff == 2 {
        let ports = register32(pointer + 8)
        let first = Int(ports & 0xff)
        let count = Int(ports >> 8 & 0xff)
        if first >= 1, wanted >= first, wanted < first + count {
          return UInt8(truncatingIfNeeded: header >> 24)
        }
      }
      let next = UInt64(header >> 8 & 0xff) << 2
      guard next != 0 else { break }
      pointer += next
      visited += 1
    }
    return 0
  }

  private func claimFirmware() -> Bool {
    var pointer = extendedCapabilities
    var visited = 0
    while pointer != 0, visited < 64 {
      let header = register32(pointer)
      if header & 0xff == 1 {
        if header & 1 << 16 != 0 || header & 1 << 24 == 0 {
          setRegister32(pointer, header | 1 << 24)
          guard awaitRegister(pointer, mask: 1 << 16, equals: 0, timeout: limits.resetMicroseconds)
          else { return false }
        }
        // Mask every firmware SMI enable once the OS owns the controller.
        let enables: UInt32 = 1 | 1 << 4 | 0xf << 13
        setRegister32(pointer + 4, register32(pointer + 4) & ~enables | 0xe000_0000)
      }
      let next = UInt64(header >> 8 & 0xff) << 2
      guard next != 0 else { break }
      pointer += next
      visited += 1
    }
    return true
  }

  private mutating func programController(scratchpads: Int) -> Bool {
    guard layout != nil else { return false }

    // Clear every fixed control page. The transfer buffer is not cleared:
    // the controller is never asked to interpret bytes before the writer
    // publishes exactly the bytes of one command or write.
    for page in 0..<PolledUSBLayout.fixedPages {
      memory.zero(pageBus(page), count: 4096)
    }
    for index in 0..<scratchpads {
      let page = PolledUSBLayout.fixedPages + UInt64(index)
      memory.zero(pageBus(page), count: 4096)
      memory.store64(
        pageBus(PolledUSBLayout.scratchArrayPage) + UInt64(index * 8), pageBus(page))
    }
    if scratchpads != 0 {
      memory.store64(pageBus(PolledUSBLayout.dcbaaPage), pageBus(PolledUSBLayout.scratchArrayPage))
    }
    setRegister64(operational + 0x30, pageBus(PolledUSBLayout.dcbaaPage))

    commandRing = PolledUSBRing(base: pageBus(PolledUSBLayout.commandRingPage))
    setRegister64(operational + 0x18, commandRing.base | 1)

    let eventBase = pageBus(PolledUSBLayout.eventRingPage)
    memory.store64(pageBus(PolledUSBLayout.eventTablePage), eventBase)
    memory.store64(pageBus(PolledUSBLayout.eventTablePage) + 8, 0)
    memory.store32(pageBus(PolledUSBLayout.eventTablePage) + 8, UInt32(PolledUSBLayout.eventEntries))
    memory.store32(pageBus(PolledUSBLayout.eventTablePage) + 12, 0)
    eventIndex = 0
    eventCycle = 1
    let interrupter = runtime + 0x20
    setRegister32(interrupter + 0x08, 1)
    setRegister64(interrupter + 0x10, pageBus(PolledUSBLayout.eventTablePage))
    setRegister64(interrupter + 0x18, eventBase)
    setRegister32(interrupter, 0b11)

    setRegister32(
      operational,
      XHCI.operationalRun | XHCI.operationalInterruptEnable | 1 << 10)
    guard awaitRegister(
      operational + 0x04, mask: XHCI.operationalStatusHalted, equals: 0,
      timeout: limits.resetMicroseconds)
    else { return false }

    // Power every root port. Ports are reset individually only when a
    // connected device is being considered.
    for port in 1...portCount {
      let portSC = portRegister(port)
      let value = register32(portSC)
      if value & 1 << 9 == 0 {
        setRegister32(portSC, value & XHCI.portPreserve | 1 << 9)
      }
    }
    stall(20_000)
    return true
  }

  private mutating func resetController(scratchpads: Int) -> Bool {
    setRegister32(operational, register32(operational) & ~XHCI.operationalRun)
    guard awaitRegister(
      operational + 0x04, mask: XHCI.operationalStatusHalted,
      equals: XHCI.operationalStatusHalted, timeout: limits.resetMicroseconds)
    else { return false }
    setRegister32(operational, XHCI.operationalReset)
    guard awaitRegister(
      operational, mask: XHCI.operationalReset, equals: 0, timeout: limits.resetMicroseconds),
      awaitRegister(
        operational + 0x04, mask: XHCI.statusControllerNotReady, equals: 0,
        timeout: limits.resetMicroseconds)
    else { return false }
    // PAGE_SIZE bit zero is the 4 KiB page size the fixed layout uses.
    guard register32(operational + 0x08) & 1 != 0 else { return false }
    setRegister32(operational + 0x38, UInt32(slotCount))
    return programController(scratchpads: scratchpads)
  }

  // MARK: xHCI contexts and control transfers

  private func contextAddress(contextIndex: Int, word: Int) -> UInt64 {
    guard layout != nil else { return 0 }
    return pageBus(PolledUSBLayout.inputContextPage)
      + UInt64(contextIndex * contextBytes + word * 4)
  }

  private func writeContextWord(contextIndex: Int, word: Int, _ value: UInt32) {
    memory.store32(contextAddress(contextIndex: contextIndex, word: word), value)
  }

  private func writeSlotContext(rootPort: Int, highestDCI: UInt8) {
    // Route string zero, protocol speed ID, number of context entries, and
    // the root hub port number in the slot context's first two words.
    writeContextWord(
      contextIndex: 1, word: 0,
      UInt32(speed) << 20 | UInt32(highestDCI) << 27)
    writeContextWord(contextIndex: 1, word: 1, UInt32(rootPort) << 16)
    writeContextWord(contextIndex: 1, word: 2, 0)
    writeContextWord(contextIndex: 1, word: 3, 0)
  }

  private func writeEndpointContext(
    dci: UInt8, type: UInt32, packet: UInt32, ring: UInt64, average: UInt32
  ) {
    let index = 1 + Int(dci)
    writeContextWord(contextIndex: index, word: 0, 0)
    writeContextWord(contextIndex: index, word: 1, 3 << 1 | type << 3 | packet << 16)
    writeContextWord(contextIndex: index, word: 2, UInt32(truncatingIfNeeded: ring) | 1)
    writeContextWord(contextIndex: index, word: 3, UInt32(truncatingIfNeeded: ring >> 32))
    writeContextWord(contextIndex: index, word: 4, average)
    writeContextWord(contextIndex: index, word: 5, 0)
    writeContextWord(contextIndex: index, word: 6, 0)
    writeContextWord(contextIndex: index, word: 7, 0)
  }

  private func clearInputContext() {
    memory.zero(pageBus(PolledUSBLayout.inputContextPage), count: 4096)
  }

  private mutating func controlTransfer(
    requestType: UInt8, request: UInt8, value: UInt16, index: UInt16,
    input: Bool, length: Int
  ) -> Bool {
    guard !failed, length >= 0, length <= PolledUSBLayout.controlDataBytes else { return false }
    let dataBus = pageBus(PolledUSBLayout.controlDataPage)
    let packet =
      UInt64(requestType) | UInt64(request) << 8 | UInt64(value) << 16
      | UInt64(index) << 32 | UInt64(length) << 48
    let direction: UInt32 = length == 0 ? 0 : input ? 3 : 2
    _ = Self.push(
      memory: memory, ring: &controlRing, parameter: packet, status: 8,
      type: XHCI.trbSetup, flags: 1 << 6 | direction << 16)
    if length != 0 {
      _ = Self.push(
        memory: memory, ring: &controlRing, parameter: dataBus, status: UInt32(length),
        type: XHCI.trbData, flags: 1 << 2 | (input ? 1 << 16 : 0))
    }
    _ = Self.push(
      memory: memory, ring: &controlRing, parameter: 0, status: 0,
      type: XHCI.trbStatus, flags: 1 << 5 | (length != 0 && input ? 0 : 1 << 16))
    setRegister32(doorbells + 4 * UInt64(slot), 1)
    guard let event = waitEvent(type: XHCI.trbTransferEvent),
      event.slot == slot, event.endpoint == 1,
      event.completionCode == XHCI.completionSuccess
    else { return false }
    return true
  }

  private func controlData8(_ offset: Int) -> UInt8 {
    memory.load8(pageBus(PolledUSBLayout.controlDataPage) + UInt64(offset))
  }

  private func controlData16(_ offset: Int) -> UInt16 {
    UInt16(controlData8(offset)) | UInt16(controlData8(offset + 1)) << 8
  }

  // MARK: Enumeration

  private mutating func resetPort(_ port: Int) -> UInt8? {
    let portSC = portRegister(port)
    var value = register32(portSC)
    guard value & 1 != 0 else { return nil }
    let usb3 = portMajor(port) == 3
    // The running system's device state cannot be trusted after controller
    // takeover, so every connected device is reset. Only a USB 3 link that
    // did not train needs warm reset; a trained link receives hot reset.
    let trained = usb3 && value & 1 << 1 != 0 && value >> 5 & 0xf == 0
    let warm = usb3 && !trained
    let reset: UInt32 = warm ? 1 << 31 : 1 << 4
    let completion: UInt32 = warm ? 1 << 19 : 1 << 21
    setRegister32(portSC, value & XHCI.portPreserve | reset | completion)
    guard awaitRegister(portSC, mask: 1 << 4, equals: 0, timeout: limits.resetMicroseconds),
      awaitRegister(portSC, mask: completion, equals: completion, timeout: limits.resetMicroseconds)
    else { return nil }
    value = register32(portSC)
    setRegister32(portSC, value & XHCI.portPreserve | value & XHCI.portChanges)
    stall(10_000)
    value = register32(portSC)
    guard value & 1 != 0, value & 1 << 1 != 0 else { return nil }
    let id = UInt8(truncatingIfNeeded: value >> 10 & 0xf)
    guard id >= 1, id <= 5 else { return nil }
    return id
  }

  private mutating func commandSucceeded(_ result: (code: UInt32, slot: UInt8)?) -> Bool {
    result?.code == XHCI.completionSuccess
  }

  private mutating func abandonSlot() {
    guard slot != 0 else { return }
    _ = runCommand(type: XHCI.trbDisableSlot, flags: UInt32(slot) << 24)
    memory.store64(pageBus(PolledUSBLayout.dcbaaPage) + UInt64(slot) * 8, 0)
    slot = 0
  }

  private mutating func parseConfiguration(total: Int) -> PolledUSBMassStorageChoice? {
    var active = false
    var current = PolledUSBMassStorageChoice()
    var offset = 9
    while offset + 2 <= total {
      let length = Int(controlData8(offset))
      let type = controlData8(offset + 1)
      guard length >= 2, length <= total - offset else { return nil }
      if type == 4, length >= 9 {
        if active, current.complete { return current }
        current = PolledUSBMassStorageChoice()
        active =
          controlData8(offset + 3) == 0  // alternate setting zero
          && controlData8(offset + 5) == 8
          && controlData8(offset + 6) == 6
          && controlData8(offset + 7) == 0x50
        if active {
          current.interfaceNumber = controlData8(offset + 2)
        }
      } else if type == 5, length >= 7, active {
        let address = controlData8(offset + 2)
        let attributes = controlData8(offset + 3)
        let packet = UInt32(controlData16(offset + 4) & 0x07ff)
        guard packet != 0 else { return nil }
        if attributes & 3 == 2, address & 0x80 != 0, current.inputEndpoint == 0 {
          current.inputEndpoint = address
          current.inputPacket = packet
        } else if attributes & 3 == 2, address & 0x80 == 0, current.outputEndpoint == 0 {
          current.outputEndpoint = address
          current.outputPacket = packet
        }
      }
      offset += length
    }
    return active && current.complete ? current : nil
  }

  private mutating func findMassStorage(configurationCount: UInt8) -> PolledUSBMassStorageChoice? {
    let count = min(configurationCount, 16)
    for index in 0..<count {
      let value = UInt16(0x0200 | UInt16(index))
      guard controlTransfer(
        requestType: 0x80, request: 6, value: value, index: 0, input: true, length: 9)
      else { continue }
      let total = Int(controlData16(2))
      guard controlData8(0) == 9, controlData8(1) == 2,
        total >= 9, total <= PolledUSBLayout.controlDataBytes
      else { continue }
      guard controlTransfer(
        requestType: 0x80, request: 6, value: value, index: 0, input: true, length: total),
        controlData8(0) == 9, controlData8(1) == 2,
        Int(controlData16(2)) == total
      else { continue }
      if var found = parseConfiguration(total: total) {
        // bConfigurationValue is byte 5 of the configuration descriptor.
        found.configuration = UInt16(controlData8(5))
        if found.configuration != 0 { return found }
      }
    }
    return nil
  }

  private mutating func configureMassStorage(rootPort: Int) -> Bool {
    inputDCI = endpointDCI(choice.inputEndpoint)
    outputDCI = endpointDCI(choice.outputEndpoint)
    bulkOutRing = PolledUSBRing(base: pageBus(PolledUSBLayout.bulkOutRingPage))
    bulkInRing = PolledUSBRing(base: pageBus(PolledUSBLayout.bulkInRingPage))
    clearInputContext()
    let highest = max(inputDCI, outputDCI)
    writeContextWord(contextIndex: 0, word: 0, 0)
    writeContextWord(
      contextIndex: 0, word: 1, 1 | 1 << UInt32(inputDCI) | 1 << UInt32(outputDCI))
    writeSlotContext(rootPort: rootPort, highestDCI: highest)
    writeEndpointContext(
      dci: inputDCI, type: 6, packet: choice.inputPacket, ring: bulkInRing.base, average: 3072)
    writeEndpointContext(
      dci: outputDCI, type: 2, packet: choice.outputPacket, ring: bulkOutRing.base, average: 3072)
    guard commandSucceeded(
      runCommand(
        type: XHCI.trbConfigureEndpoint,
        parameter: pageBus(PolledUSBLayout.inputContextPage), flags: UInt32(slot) << 24)),
      controlTransfer(
        requestType: 0, request: 9, value: choice.configuration, index: 0,
        input: false, length: 0)
    else { return false }
    return true
  }

  private mutating func enumerateMassStorage(on port: Int, speed portSpeed: UInt8) -> Bool {
    guard let enable = runCommand(type: XHCI.trbEnableSlot),
      enable.code == XHCI.completionSuccess, enable.slot != 0
    else { return false }
    slot = enable.slot
    speed = portSpeed
    controlRing = PolledUSBRing(base: pageBus(PolledUSBLayout.controlRingPage))
    memory.store64(
      pageBus(PolledUSBLayout.dcbaaPage) + UInt64(slot) * 8,
      pageBus(PolledUSBLayout.deviceContextPage))

    var packet: UInt32
    switch speed {
    case 1, 2: packet = 8
    case 3: packet = 64
    default: packet = 512
    }
    clearInputContext()
    writeContextWord(contextIndex: 0, word: 0, 0)
    writeContextWord(contextIndex: 0, word: 1, 0b11)
    writeSlotContext(rootPort: port, highestDCI: 1)
    writeEndpointContext(dci: 1, type: 4, packet: packet, ring: controlRing.base, average: 8)
    guard commandSucceeded(
      runCommand(
        type: XHCI.trbAddressDevice,
        parameter: pageBus(PolledUSBLayout.inputContextPage), flags: UInt32(slot) << 24))
    else {
      abandonSlot()
      return false
    }
    stall(2000)

    if speed == 1 {
      // Full-speed endpoint zero's real packet size is in the first eight
      // device descriptor bytes; correct it before the rest of enumeration.
      guard controlTransfer(
        requestType: 0x80, request: 6, value: 0x0100, index: 0, input: true, length: 8)
      else {
        abandonSlot()
        return false
      }
      let stated = UInt32(controlData8(7))
      guard stated == 8 || stated == 16 || stated == 32 || stated == 64 else {
        abandonSlot()
        return false
      }
      if stated != packet {
        packet = stated
        clearInputContext()
        writeContextWord(contextIndex: 0, word: 0, 0)
        writeContextWord(contextIndex: 0, word: 1, 0b10)
        writeSlotContext(rootPort: port, highestDCI: 1)
        writeEndpointContext(dci: 1, type: 4, packet: packet, ring: controlRing.base, average: 8)
        guard commandSucceeded(
          runCommand(
            type: XHCI.trbEvaluateContext,
            parameter: pageBus(PolledUSBLayout.inputContextPage), flags: UInt32(slot) << 24))
        else {
          abandonSlot()
          return false
        }
      }
    }

    guard controlTransfer(
      requestType: 0x80, request: 6, value: 0x0100, index: 0, input: true, length: 18),
      controlData8(0) == 18, controlData8(1) == 1
    else {
      abandonSlot()
      return false
    }
    let configurations = controlData8(17)
    guard configurations != 0, let found = findMassStorage(configurationCount: configurations)
    else {
      abandonSlot()
      return false
    }
    choice = found
    guard configureMassStorage(rootPort: port) else {
      abandonSlot()
      return false
    }
    guard probeDisk() else {
      abandonSlot()
      return false
    }
    return true
  }

  // MARK: USB bulk transfers and Bulk-Only transport

  private mutating func publishOutput(_ bus: UInt64, bytes: Int) {
    memory.publish(bus, cpu: cpuRange(bus, count: bytes))
  }

  /// Move `bytes` on one bulk endpoint. Input returns the number of bytes
  /// the device moved; output succeeds only when the whole buffer moved.
  private mutating func bulkTransfer(
    input: Bool, bus: UInt64, bytes: Int, maxPacket: UInt32
  ) -> Int? {
    guard !failed, bytes > 0, maxPacket != 0 else { return nil }
    if !input { publishOutput(bus, bytes: bytes) }
    var ring = input ? bulkInRing : bulkOutRing
    var offset = 0
    while offset < bytes {
      let address = bus + UInt64(offset)
      let chunk = min(bytes - offset, 0x10000 - Int(address & 0xffff))
      let remaining = bytes - offset - chunk
      let packetsLeft = UInt32(min(31, (remaining + Int(maxPacket) - 1) / Int(maxPacket)))
      let final = remaining == 0
      _ = Self.push(
        memory: memory, ring: &ring, parameter: address,
        status: UInt32(chunk) | packetsLeft << 17, type: XHCI.trbNormal,
        flags: 1 << 2 | (final ? 1 << 5 : 1 << 4))
      offset += chunk
    }
    if input { bulkInRing = ring } else { bulkOutRing = ring }
    let dci = input ? inputDCI : outputDCI
    setRegister32(doorbells + 4 * UInt64(slot), UInt32(dci))
    guard let event = waitEvent(type: XHCI.trbTransferEvent),
      event.slot == slot, event.endpoint == dci,
      event.completionCode == XHCI.completionSuccess
        || event.completionCode == XHCI.completionShortPacket
    else { return nil }
    if input { return max(0, bytes - event.residual) }
    return event.completionCode == XHCI.completionSuccess ? bytes : nil
  }

  private mutating func beginCBW(dataBytes: Int, input: Bool, cdbLength: Int) {
    let cbw = pageBus(PolledUSBLayout.massStoragePage)
    memory.zero(cbw, count: 64)
    memory.store32(cbw, 0x4342_5355)  // wire bytes 55 53 42 43
    memory.store32(cbw + 4, tag)
    memory.store32(cbw + 8, UInt32(dataBytes))
    memory.store8(cbw + 12, input ? 0x80 : 0)
    memory.store8(cbw + 13, 0)
    memory.store8(cbw + 14, UInt8(cdbLength))
  }

  private func setCDB(_ index: Int, _ value: UInt8) {
    memory.store8(pageBus(PolledUSBLayout.massStoragePage) + 15 + UInt64(index), value)
  }

  private func setCDBBig16(_ index: Int, _ value: UInt16) {
    setCDB(index, UInt8(truncatingIfNeeded: value >> 8))
    setCDB(index + 1, UInt8(truncatingIfNeeded: value))
  }

  private func setCDBBig32(_ index: Int, _ value: UInt32) {
    for byte in 0..<4 { setCDB(index + byte, UInt8(truncatingIfNeeded: value >> (24 - byte * 8))) }
  }

  private func setCDBBig64(_ index: Int, _ value: UInt64) {
    for byte in 0..<8 { setCDB(index + byte, UInt8(truncatingIfNeeded: value >> (56 - byte * 8))) }
  }

  private mutating func finishCBW(dataBytes: Int, input: Bool) -> Bool {
    guard !failed else { return false }
    let thisTag = tag
    tag &+= 1
    let cbw = pageBus(PolledUSBLayout.massStoragePage)
    let csw = cbw + 64
    guard bulkTransfer(
      input: false, bus: cbw, bytes: 31, maxPacket: choice.outputPacket) == 31
    else { return false }
    if dataBytes != 0 {
      guard let layout else { return false }
      let moved = bulkTransfer(
        input: input, bus: pageBus(layout.transferPage), bytes: dataBytes,
        maxPacket: input ? choice.inputPacket : choice.outputPacket)
      guard moved == dataBytes else { return false }
    }
    guard let received = bulkTransfer(
      input: true, bus: csw, bytes: 13, maxPacket: choice.inputPacket), received == 13
    else { return false }
    // Wire bytes 55 53 42 53 are the CSW signature.
    guard memory.load32(csw) == 0x5342_5355, memory.load32(csw + 4) == thisTag,
      memory.load32(csw + 8) == 0, memory.load8(csw + 12) == 0
    else { return false }
    return true
  }

  private func transferData8(_ offset: Int) -> UInt8 {
    guard let layout else { return 0 }
    return memory.load8(pageBus(layout.transferPage) + UInt64(offset))
  }

  private func transferDataBig32(_ offset: Int) -> UInt32 {
    UInt32(transferData8(offset)) << 24 | UInt32(transferData8(offset + 1)) << 16
      | UInt32(transferData8(offset + 2)) << 8 | UInt32(transferData8(offset + 3))
  }

  private func transferDataBig64(_ offset: Int) -> UInt64 {
    UInt64(transferDataBig32(offset)) << 32 | UInt64(transferDataBig32(offset + 4))
  }

  private mutating func inquiry() -> Bool {
    beginCBW(dataBytes: 36, input: true, cdbLength: 6)
    setCDB(0, 0x12)
    setCDB(4, 36)
    return finishCBW(dataBytes: 36, input: true)
  }

  private mutating func testUnitReady() -> Bool {
    beginCBW(dataBytes: 0, input: false, cdbLength: 6)
    return finishCBW(dataBytes: 0, input: false)
  }

  private mutating func requestSense() -> Bool {
    beginCBW(dataBytes: 18, input: true, cdbLength: 6)
    setCDB(0, 3)
    setCDB(4, 18)
    return finishCBW(dataBytes: 18, input: true)
  }

  private mutating func readCapacity() -> Bool {
    beginCBW(dataBytes: 8, input: true, cdbLength: 10)
    setCDB(0, 0x25)
    guard finishCBW(dataBytes: 8, input: true) else { return false }
    var last = UInt64(transferDataBig32(0))
    var bytes = UInt64(transferDataBig32(4))
    if last == UInt64(UInt32.max) {
      beginCBW(dataBytes: 32, input: true, cdbLength: 16)
      setCDB(0, 0x9e)
      setCDB(1, 0x10)
      setCDB(13, 32)
      guard finishCBW(dataBytes: 32, input: true) else { return false }
      last = transferDataBig64(0)
      bytes = UInt64(transferDataBig32(8))
    }
    guard last != UInt64.max, bytes >= 512, bytes <= 65_536,
      bytes.nonzeroBitCount == 1
    else { return false }
    deviceBlocks = last + 1
    blockBytes = bytes
    return true
  }

  private mutating func modeSenseWritable() -> Bool {
    beginCBW(dataBytes: 4, input: true, cdbLength: 6)
    setCDB(0, 0x1a)
    setCDB(1, 8)
    setCDB(2, 0x3f)
    setCDB(4, 4)
    guard finishCBW(dataBytes: 4, input: true) else { return false }
    // DBD current-mode header byte 2 bit 7 is software write protect.
    return transferData8(0) >= 3 && transferData8(2) & 0x80 == 0
  }

  private mutating func probeDisk() -> Bool {
    guard inquiry(), transferData8(0) == 0, transferData8(4) >= 31 else { return false }
    if !testUnitReady() {
      // A power-on UNIT ATTENTION is normal media evidence. Consume it once
      // and retry only the harmless readiness check.
      guard requestSense(), testUnitReady() else { return false }
    }
    guard readCapacity(), partition.fits(deviceBlocks: deviceBlocks), modeSenseWritable()
    else { return false }
    guard let layout else { return false }
    usableTransferBytes = layout.transferBytes / blockBytes * blockBytes
    guard usableTransferBytes != 0 else { return false }
    return true
  }

  // MARK: Public block-device operations

  /// Write the first `blocks` blocks of `transfer` at `block` of the dump
  /// partition. False when the range is outside the partition, the device
  /// refused, or any transfer failed. A write whose outcome is unknown is
  /// never replayed.
  public mutating func write(block: UInt64, blocks count: UInt64) -> Bool {
    guard !failed, count != 0, block < blockCount, count <= blockCount - block,
      layout != nil
    else { return false }
    guard blockBytes != 0, count <= usableTransferBytes / blockBytes else { return false }
    let bytes64 = count * blockBytes
    guard bytes64 <= UInt64(Int.max), count <= UInt64(UInt16.max) else { return false }
    let bytes = Int(bytes64)
    let lba = partition.firstBlock + block
    let useWide = lba + count - 1 > UInt64(UInt32.max)

    beginCBW(dataBytes: bytes, input: false, cdbLength: useWide ? 16 : 10)
    if useWide {
      setCDB(0, 0x8a)
      setCDBBig64(2, lba)
      setCDBBig32(10, UInt32(count))
    } else {
      setCDB(0, 0x2a)
      setCDBBig32(2, UInt32(lba))
      setCDBBig16(7, UInt16(count))
    }
    guard finishCBW(dataBytes: bytes, input: false) else {
      failed = true
      return false
    }
    return true
  }

  /// Make everything written durable. Flushing a failed transport is not
  /// retried: the dump is already incomplete and its writer is fail-closed.
  public mutating func flush() -> Bool {
    guard !failed else { return false }
    beginCBW(dataBytes: 0, input: false, cdbLength: 10)
    setCDB(0, 0x35)
    guard finishCBW(dataBytes: 0, input: false) else {
      failed = true
      return false
    }
    return true
  }

  // MARK: Initial discovery

  private mutating func start() -> Bool {
    let capability = register32(0)
    let length = UInt64(capability & XHCI.capabilityLengthMask)
    let structural1 = register32(0x04)
    let structural2 = register32(0x08)
    let parameters = register32(0x10)
    slotCount = Int(structural1 & 0xff)
    portCount = Int(structural1 >> 24)
    guard length >= 0x20, slotCount != 0, portCount != 0, portCount <= 255 else { return false }
    operational = length
    doorbells = UInt64(register32(0x14) & ~3)
    runtime = UInt64(register32(0x18) & ~0x1f)
    extendedCapabilities = UInt64(parameters >> 16) << 2
    contextBytes = parameters & 1 << 2 != 0 ? 64 : 32
    guard claimFirmware() else { return false }
    let scratchpads = Int(structural2 >> 27 & 0x1f | (structural2 >> 21 & 0x1f) << 5)
    guard let fixed = PolledUSBLayout(pages: area.pages, scratchpads: scratchpads) else {
      return false
    }
    layout = fixed
    guard resetController(scratchpads: scratchpads) else { return false }

    for port in 1...portCount {
      guard let portSpeed = resetPort(port) else { continue }
      if enumerateMassStorage(on: port, speed: portSpeed) { return true }
    }
    return false
  }
}
