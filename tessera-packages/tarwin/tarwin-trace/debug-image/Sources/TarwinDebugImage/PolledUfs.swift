// The polled dump writer for a UFS boot device (JEDEC JESD223, UFS Host
// Controller Interface; JESD220, Universal Flash Storage; MIPI UniPro for
// the link attributes).
//
// The host controller is reset, which drops whatever the storage driver
// process had in its transfer list together with the link, and brought up
// again: link start-up, the link raised from the low-speed mode a reset
// leaves it in, one transfer request list in the debug image's work area
// with interrupts off, and the device initialised. One request is in flight
// at a time, always in slot 0 of the single-doorbell list, and its
// completion is found by reading the doorbell.
//
// Work area pages: 0 the transfer request list, 1 the command descriptor of
// slot 0 (request at byte 0, response at byte 512, data regions from byte
// 1024), 2 and up the transfer buffer.
public enum PolledUfsLayout {
  public static let controlPages: UInt64 = 2
  /// Data regions the descriptor page holds, of at most 256 KiB each.
  public static let maxRegions: UInt64 = 192
  static let regionBytes: UInt64 = 256 * 1024
  static let responseOffset: UInt64 = 512
  static let regionOffset: UInt64 = 1024
  /// The longest transfer a WRITE(10) names.
  static let maxBlocks: UInt64 = 65_535
}

/// The points at which a controller-specific UFS link composition runs.
///
/// UFS itself standardizes link start-up and the UniPro power-mode change,
/// while several controllers also need vendor register programming before
/// either step. The debug image cannot know those registers generically, so
/// the verified composition supplies them as one bounded callback. Within one
/// reset generation the callback is invoked only in this order; a retried
/// link start-up is a new reset generation and begins at
/// `afterControllerReset` again because reset also discards vendor link
/// state. The callback may perform bounded MMIO and stall work, never
/// allocation, sleeping or storage I/O.
public enum PolledUfsVendorLinkPhase: UInt32, Equatable, Sendable {
  /// The controller has been reset and enabled, interrupts are off, and no
  /// link start-up has been attempted for this reset generation.
  case afterControllerReset = 1
  /// Link start-up completed and a device is present, before any high-speed
  /// attribute or power-mode work.
  case afterLinkStartUp = 2
  /// Both ends were found capable of a high-speed gear and the composition
  /// allows one, before the standard lane, gear, termination and series
  /// attributes are programmed.
  case beforeHighSpeedConfiguration = 3
  /// The power-mode change completed and the controller reports its requested
  /// power mode, before the writer accepts the resulting gear.
  case afterHighSpeedChange = 4
}

/// One controller-specific UFS link step. `context` is the pinned composition
/// object the step was built for, `registers` the controller's MMIO base and
/// `phase` the exact point being run. False fails the writer's device
/// bring-up closed; there is no partial vendor setup fallback because the
/// link state a failed proprietary sequence leaves behind is unknown.
public typealias PolledUfsVendorLinkSetup =
  (UnsafeMutableRawPointer?, UInt64, PolledUfsVendorLinkPhase) -> Bool

/// The link the writer asks for after start-up.
///
/// `vendorSetup` is optional composition evidence, not a driver policy knob:
/// controllers that need proprietary link programming must supply every phase
/// they implement through one function, while controllers that do not need it
/// leave it nil and use the standard sequence unchanged. The context pointer
/// is opaque to the writer and must remain pinned for the writer's life.
public struct PolledUfsLink: @unchecked Sendable {
  /// Highest high-speed gear to use; zero stays in the low-speed mode link
  /// start-up leaves. A composition may choose zero for policy or for a
  /// controller whose high-speed operation it cannot prove.
  public var maxGear: UInt32
  /// Rate series B (false: series A).
  public var seriesB: Bool
  /// Opaque pinned context passed to `vendorSetup`.
  public var vendorSetupContext: UnsafeMutableRawPointer?
  /// Controller-specific bounded link programming, or nil for a controller
  /// whose standard UniPro sequence is sufficient.
  public var vendorSetup: PolledUfsVendorLinkSetup?

  public init(
    maxGear: UInt32 = 3, seriesB: Bool = true,
    vendorSetupContext: UnsafeMutableRawPointer? = nil,
    vendorSetup: PolledUfsVendorLinkSetup? = nil
  ) {
    self.maxGear = maxGear
    self.seriesB = seriesB
    self.vendorSetupContext = vendorSetupContext
    self.vendorSetup = vendorSetup
  }
}

enum UfsRegister {
  static let capabilities: UInt64 = 0x00
  static let interruptStatus: UInt64 = 0x20
  static let interruptEnable: UInt64 = 0x24
  static let status: UInt64 = 0x30
  static let enable: UInt64 = 0x34
  static let dataLinkErrors: UInt64 = 0x3c
  static let listBase: UInt64 = 0x50
  static let doorbell: UInt64 = 0x58
  static let run: UInt64 = 0x60
  static let completed: UInt64 = 0x64
  static let linkCommand: UInt64 = 0x90
  static let linkArgument1: UInt64 = 0x94
  static let linkArgument2: UInt64 = 0x98
  static let linkArgument3: UInt64 = 0x9c
}

enum UfsInterrupt {
  static let transferComplete: UInt32 = 1 << 0
  static let linkError: UInt32 = 1 << 2
  static let powerMode: UInt32 = 1 << 4
  static let linkLost: UInt32 = 1 << 8
  static let linkCommandComplete: UInt32 = 1 << 10
  /// Device, transfer, controller, system bus and crypto engine fatal
  /// errors, and a lost link.
  static let fatal: UInt32 = 1 << 11 | 1 << 12 | 1 << 16 | 1 << 17 | 1 << 18 | linkLost
}

enum UfsLinkCommand {
  static let get: UInt32 = 0x01
  static let set: UInt32 = 0x02
  static let peerGet: UInt32 = 0x03
  static let linkStartUp: UInt32 = 0x16
}

enum UfsLinkAttribute {
  static let activeTxLanes: UInt32 = 0x1560
  static let connectedTxLanes: UInt32 = 0x1561
  static let txGear: UInt32 = 0x1568
  static let txTermination: UInt32 = 0x1569
  static let series: UInt32 = 0x156a
  static let powerMode: UInt32 = 0x1571
  static let activeRxLanes: UInt32 = 0x1580
  static let connectedRxLanes: UInt32 = 0x1581
  static let rxGear: UInt32 = 0x1583
  static let rxTermination: UInt32 = 0x1584
  static let maxRxHighSpeedGear: UInt32 = 0x1587
}

enum UfsTransaction {
  static let nopOut: UInt8 = 0x00
  static let command: UInt8 = 0x01
  static let query: UInt8 = 0x16
  static let nopIn: UInt8 = 0x20
  static let response: UInt8 = 0x21
  static let queryResponse: UInt8 = 0x36
}

public struct PolledUfs<Access: PolledDeviceAccess>: PolledBlockDevice, ~Copyable {
  let access: Access
  let registers: UInt64
  let work: PolledWorkArea
  let limits: PolledLimits
  let unit: UInt8
  let partition: DumpPartition
  let link: PolledUfsLink
  var failed = false
  var transferBytes: UInt64 = 0

  public private(set) var blockBytes: UInt64 = 0
  /// The last request's outcome (zero: success), for the panic log: the
  /// controller's completion status in the high byte, and in the low byte
  /// the SCSI status of a command or the device's answer to a query.
  public private(set) var lastStatus: UInt16 = 0
  /// The high-speed gear in use; zero while the link is in low-speed mode.
  public private(set) var gear: UInt32 = 0
  /// Link errors the controller reported and recovered from.
  public private(set) var linkErrors: UInt32 = 0

  public var blockCount: UInt64 { partition.blockCount }

  public var transfer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: work.pointer(page: PolledUfsLayout.controlPages), count: Int(transferBytes))
  }

  /// Take over the host controller whose registers are at `registers` and
  /// prepare to write `partition` of logical unit `unit`. Nil when the
  /// controller has no single-doorbell mode, cannot address the work area,
  /// cannot be brought up or its link started within the limits, the device
  /// does not initialise, the unit is absent, disabled or write-protected,
  /// the partition is not inside the unit, or the work area holds no
  /// transfer block.
  public init?(
    access: Access, registers: UInt64, work: PolledWorkArea, unit: UInt8,
    partition: DumpPartition, link: PolledUfsLink = PolledUfsLink(),
    limits: PolledLimits = PolledLimits()
  ) {
    self.access = access
    self.registers = registers
    self.work = work
    self.limits = limits
    self.unit = unit
    self.partition = partition
    self.link = link
    guard unit < 32, work.pages > PolledUfsLayout.controlPages, start() else { return nil }
  }

  func register(_ offset: UInt64) -> UInt32 { access.load(registers + offset, width: 4) }

  func setRegister(_ offset: UInt64, _ value: UInt32) {
    access.store(registers + offset, width: 4, value)
  }

  /// Wait until `register & mask == value`. False when the controller is
  /// gone, reports a fatal error, or the bound passes.
  func awaitRegister(_ offset: UInt64, _ mask: UInt32, _ value: UInt32, microseconds: UInt64) -> Bool {
    var waited: UInt64 = 0
    while true {
      let read = register(offset)
      if read == UInt32.max { return false }
      if read & mask == value { return true }
      if register(UfsRegister.interruptStatus) & UfsInterrupt.fatal != 0 { return false }
      if waited >= microseconds { return false }
      access.stall(microseconds: 1000)
      waited += 1000
    }
  }

  /// Whether the controller can go on. A link error the link recovered from
  /// is counted and acknowledged; one it did not recover from is fatal.
  mutating func healthy() -> Bool {
    let status = register(UfsRegister.interruptStatus)
    if status == UInt32.max || status & UfsInterrupt.fatal != 0 { return false }
    if status & UfsInterrupt.linkError != 0 {
      // Reading the register clears it. Bit 13: the link was re-initialised
      // and lost what was in flight.
      let errors = register(UfsRegister.dataLinkErrors)
      setRegister(UfsRegister.interruptStatus, UfsInterrupt.linkError)
      if errors & (1 << 13) != 0 { return false }
      linkErrors &+= 1
    }
    return true
  }

  /// Run one link command. The value read for a get; nil when the link
  /// refused it or the controller did not finish it.
  func linkCommand(_ command: UInt32, _ attribute: UInt32, _ value: UInt32 = 0) -> UInt32? {
    guard awaitRegister(UfsRegister.status, 1 << 3, 1 << 3, microseconds: limits.resetMicroseconds)
    else { return nil }
    setRegister(UfsRegister.interruptStatus, UfsInterrupt.linkCommandComplete)
    setRegister(UfsRegister.linkArgument1, attribute << 16)
    setRegister(UfsRegister.linkArgument2, 0)
    setRegister(UfsRegister.linkArgument3, value)
    setRegister(UfsRegister.linkCommand, command)
    guard
      awaitRegister(
        UfsRegister.interruptStatus, UfsInterrupt.linkCommandComplete,
        UfsInterrupt.linkCommandComplete, microseconds: limits.resetMicroseconds)
    else { return nil }
    setRegister(UfsRegister.interruptStatus, UfsInterrupt.linkCommandComplete)
    if register(UfsRegister.linkArgument2) & 0xff != 0 { return nil }
    return register(UfsRegister.linkArgument3)
  }

  /// Run the controller-specific composition step at `phase`. No configured
  /// step is the standard-controller case and therefore success; a configured
  /// step must itself succeed before generic bring-up may continue.
  func vendorSetup(_ phase: PolledUfsVendorLinkPhase) -> Bool {
    guard let setup = link.vendorSetup else { return true }
    return setup(link.vendorSetupContext, registers, phase)
  }

  /// Reset the controller and start the link. False when the controller
  /// does not come back, its required vendor programming fails, or no device
  /// answers.
  func resetAndStartLink() -> Bool {
    setRegister(UfsRegister.enable, 0)
    guard awaitRegister(UfsRegister.enable, 1, 0, microseconds: limits.resetMicroseconds) else {
      return false
    }
    setRegister(UfsRegister.enable, 1)
    guard awaitRegister(UfsRegister.enable, 1, 1, microseconds: limits.resetMicroseconds) else {
      return false
    }
    setRegister(UfsRegister.interruptEnable, 0)
    guard vendorSetup(.afterControllerReset) else { return false }
    guard linkCommand(UfsLinkCommand.linkStartUp, 0) != nil else { return false }
    // HCS.DP: a device is attached.
    guard register(UfsRegister.status) & 1 != 0 else { return false }
    return vendorSetup(.afterLinkStartUp)
  }

  /// Raise the link to the highest high-speed gear both ends and the
  /// composition allow. False only when a change that was begun did not
  /// complete: the link is then in no known mode.
  mutating func raiseLink() -> Bool {
    guard link.maxGear != 0,
      let local = linkCommand(UfsLinkCommand.get, UfsLinkAttribute.maxRxHighSpeedGear),
      let peer = linkCommand(UfsLinkCommand.peerGet, UfsLinkAttribute.maxRxHighSpeedGear),
      let txLanes = linkCommand(UfsLinkCommand.get, UfsLinkAttribute.connectedTxLanes),
      let rxLanes = linkCommand(UfsLinkCommand.get, UfsLinkAttribute.connectedRxLanes)
    else { return true }
    let wanted = min(min(local, peer), link.maxGear)
    if wanted == 0 || txLanes == 0 || rxLanes == 0 { return true }
    guard vendorSetup(.beforeHighSpeedConfiguration) else { return false }
    guard linkCommand(UfsLinkCommand.set, UfsLinkAttribute.rxGear, wanted) != nil,
      linkCommand(UfsLinkCommand.set, UfsLinkAttribute.activeRxLanes, rxLanes) != nil,
      linkCommand(UfsLinkCommand.set, UfsLinkAttribute.rxTermination, 1) != nil,
      linkCommand(UfsLinkCommand.set, UfsLinkAttribute.txGear, wanted) != nil,
      linkCommand(UfsLinkCommand.set, UfsLinkAttribute.activeTxLanes, txLanes) != nil,
      linkCommand(UfsLinkCommand.set, UfsLinkAttribute.txTermination, 1) != nil,
      linkCommand(UfsLinkCommand.set, UfsLinkAttribute.series, link.seriesB ? 2 : 1) != nil
    else { return false }
    setRegister(UfsRegister.interruptStatus, UfsInterrupt.powerMode)
    // Fast mode in both directions.
    guard linkCommand(UfsLinkCommand.set, UfsLinkAttribute.powerMode, 0x11) != nil,
      awaitRegister(
        UfsRegister.interruptStatus, UfsInterrupt.powerMode, UfsInterrupt.powerMode,
        microseconds: limits.resetMicroseconds)
    else { return false }
    setRegister(UfsRegister.interruptStatus, UfsInterrupt.powerMode)
    // HCS.UPMCRS: 1, the change this side asked for was made.
    guard (register(UfsRegister.status) >> 8) & 7 == 1 else { return false }
    guard vendorSetup(.afterHighSpeedChange) else { return false }
    gear = wanted
    return true
  }

  mutating func start() -> Bool {
    let capabilities = register(UfsRegister.capabilities)
    if capabilities == UInt32.max { return false }
    // CAP.LSDBS: set when the controller has only multiple queues.
    if capabilities & (1 << 29) != 0 { return false }
    // CAP.64AS.
    if capabilities & (1 << 24) == 0, work.bus + work.bytes - 1 > UInt64(UInt32.max) {
      return false
    }
    var attempt = 0
    while !resetAndStartLink() {
      attempt += 1
      if attempt == 3 { return false }
    }
    guard raiseLink() else { return false }

    work.zero(page: 0, count: PolledUfsLayout.controlPages)
    let list = work.busAddress(page: 0)
    setRegister(UfsRegister.listBase, UInt32(truncatingIfNeeded: list))
    setRegister(UfsRegister.listBase + 4, UInt32(truncatingIfNeeded: list >> 32))
    // HCS.UTRLRDY, then run the list.
    guard awaitRegister(UfsRegister.status, 1 << 1, 1 << 1, microseconds: limits.resetMicroseconds)
    else { return false }
    setRegister(UfsRegister.run, 1)
    guard awaitRegister(UfsRegister.run, 1, 1, microseconds: limits.resetMicroseconds) else {
      return false
    }

    // The device answers; then it is told to finish initialising
    // (fDeviceInit), which it reports by clearing the flag.
    prepare(UfsTransaction.nopOut)
    guard transact(direction: 0, regions: 0, expect: UfsTransaction.nopIn) else { return false }
    guard query(function: 0x81, opcode: 6, identifier: 1, index: 0, length: 0) else {
      return false
    }
    var waited: UInt64 = 0
    while true {
      guard query(function: 0x01, opcode: 5, identifier: 1, index: 0, length: 0) else {
        return false
      }
      if responseByte(23) == 0 { break }
      if waited >= limits.resetMicroseconds { return false }
      access.stall(microseconds: 1000)
      waited += 1000
    }

    // The unit descriptor: enabled, writable, its block size and count.
    guard query(function: 0x01, opcode: 1, identifier: 2, index: unit, length: 255) else {
      return false
    }
    let length = UInt64(responseByte(18)) << 8 | UInt64(responseByte(19))
    guard length >= 19, length <= 255, responseByte(32) >= 19, responseByte(33) == 2,
      responseByte(34) == unit, responseByte(35) == 1, responseByte(37) == 0
    else { return false }
    let shift = UInt64(responseByte(42))
    if shift < 9 || shift > 16 { return false }
    blockBytes = 1 << shift
    var blocks: UInt64 = 0
    var index: UInt64 = 43
    while index < 51 {
      blocks = blocks << 8 | UInt64(responseByte(index))
      index += 1
    }
    guard partition.fits(deviceBlocks: blocks) else { return false }

    let room = min(
      (work.pages - PolledUfsLayout.controlPages) * PolledWorkArea.pageBytes,
      PolledUfsLayout.maxRegions * PolledUfsLayout.regionBytes)
    transferBytes = min(room / blockBytes, PolledUfsLayout.maxBlocks) * blockBytes
    if transferBytes == 0 { return false }

    // TEST UNIT READY. A unit reports the reset once, as a unit attention,
    // on the first command it gets.
    attempt = 0
    while true {
      prepareCommand(flags: 0, bytes: 0)
      if transact(direction: 0, regions: 0, expect: UfsTransaction.response) { break }
      attempt += 1
      if failed || lastStatus != 2 || attempt == 3 { return false }
    }
    return true
  }

  var descriptor: UnsafeMutableRawPointer { work.pointer(page: 1) }

  /// A byte of the response, read from memory the controller writes.
  func responseByte(_ index: UInt64) -> UInt8 {
    let word = deviceWord32(descriptor, PolledUfsLayout.responseOffset + (index & ~3))
    return UInt8(truncatingIfNeeded: word >> (8 * (index & 3)))
  }

  func setRequestByte(_ index: Int, _ value: UInt8) {
    descriptor.storeBytes(of: value, toByteOffset: index, as: UInt8.self)
  }

  /// Start a request of `type` for task tag 0 (the slot it is sent in).
  func prepare(_ type: UInt8) {
    descriptor.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    setRequestByte(0, type)
  }

  /// A SCSI command to the unit, its command block still zero.
  func prepareCommand(flags: UInt8, bytes: UInt64) {
    prepare(UfsTransaction.command)
    setRequestByte(1, flags)
    setRequestByte(2, unit)
    setRequestByte(12, UInt8(truncatingIfNeeded: bytes >> 24))
    setRequestByte(13, UInt8(truncatingIfNeeded: bytes >> 16))
    setRequestByte(14, UInt8(truncatingIfNeeded: bytes >> 8))
    setRequestByte(15, UInt8(truncatingIfNeeded: bytes))
  }

  mutating func query(
    function: UInt8, opcode: UInt8, identifier: UInt8, index: UInt8, length: UInt8
  ) -> Bool {
    prepare(UfsTransaction.query)
    setRequestByte(5, function)
    setRequestByte(12, opcode)
    setRequestByte(13, identifier)
    setRequestByte(14, index)
    setRequestByte(19, length)
    guard transact(direction: 0, regions: 0, expect: UfsTransaction.queryResponse) else {
      return false
    }
    // The answer is to this query.
    return responseByte(12) == opcode && responseByte(13) == identifier
      && responseByte(14) == index
  }

  /// Send the prepared request and wait for its response. False when the
  /// device refused it, the controller reported an error, answered with
  /// something else or did not answer within the bound; after the last
  /// three the controller is not used again.
  mutating func transact(direction: UInt32, regions: UInt32, expect: UInt8) -> Bool {
    if failed { return false }
    let entry = work.pointer(page: 0)
    let response = descriptor + Int(PolledUfsLayout.responseOffset)
    response.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    let descriptorBus = work.busAddress(page: 1)
    // A UFS command (type 1), its data direction, no interrupt.
    storeWord32(entry, 0, 1 << 28 | direction << 25)
    storeWord32(entry, 4, 0)
    // Overall command status: invalid until the controller writes one.
    storeWord32(entry, 8, 0x0f)
    storeWord32(entry, 12, 0)
    storeWord64(entry, 16, descriptorBus)
    // Response and data regions: offsets and the response's length in
    // 32-bit words, the regions as a count.
    storeWord32(entry, 24, UInt32(PolledUfsLayout.responseOffset / 4) << 16 | 128)
    storeWord32(entry, 28, UInt32(PolledUfsLayout.regionOffset / 4) << 16 | regions)
    setRegister(UfsRegister.doorbell, 1)

    var spins: UInt64 = 0
    var waited: UInt64 = 0
    while true {
      let bell = register(UfsRegister.doorbell)
      if bell == UInt32.max {
        failed = true
        return false
      }
      if bell & 1 == 0 { break }
      if spins < limits.spins {
        spins += 1
        continue
      }
      if !healthy() || waited >= limits.commandMicroseconds {
        failed = true
        return false
      }
      access.stall(microseconds: limits.pollMicroseconds)
      waited += limits.pollMicroseconds
    }
    setRegister(UfsRegister.completed, 1)
    setRegister(UfsRegister.interruptStatus, UfsInterrupt.transferComplete)

    let status = deviceWord32(entry, 8) & 0xff
    guard status == 0, healthy() else {
      lastStatus = UInt16(status) << 8
      failed = true
      return false
    }
    // The response is for this request: its kind, the unit of a command,
    // task tag 0.
    guard responseByte(0) == expect, responseByte(3) == 0,
      expect != UfsTransaction.response || responseByte(2) == unit
    else {
      lastStatus = 0xff
      failed = true
      return false
    }
    if expect == UfsTransaction.response {
      // A transfer shorter or longer than asked is a failure whatever the
      // status. Otherwise the SCSI status says what happened: a device
      // reports every status but GOOD as a target failure, so the response
      // code only decides when the status claims success.
      let answer = responseByte(6)
      let scsi = responseByte(7)
      if responseByte(1) & 0x60 != 0 || (answer != 0 && scsi == 0) {
        lastStatus = 0xff
      } else {
        lastStatus = UInt16(scsi)
      }
    } else {
      lastStatus = UInt16(responseByte(6))
    }
    return lastStatus == 0
  }

  public mutating func write(block: UInt64, blocks: UInt64) -> Bool {
    guard blocks != 0, blocks <= transferBytes / blockBytes, block <= partition.blockCount,
      blocks <= partition.blockCount - block
    else { return false }
    let bytes = blocks * blockBytes
    let start = partition.firstBlock + block
    // Bit 5 of the flags: data goes to the device.
    prepareCommand(flags: 0x20, bytes: bytes)
    if start + blocks - 1 <= UInt64(UInt32.max) {
      // WRITE(10).
      setRequestByte(16, 0x2a)
      var shift: UInt64 = 32
      var at = 18
      while shift != 0 {
        shift -= 8
        setRequestByte(at, UInt8(truncatingIfNeeded: start >> shift))
        at += 1
      }
      setRequestByte(23, UInt8(truncatingIfNeeded: blocks >> 8))
      setRequestByte(24, UInt8(truncatingIfNeeded: blocks))
    } else {
      // WRITE(16).
      setRequestByte(16, 0x8a)
      var shift: UInt64 = 64
      var at = 18
      while shift != 0 {
        shift -= 8
        setRequestByte(at, UInt8(truncatingIfNeeded: start >> shift))
        at += 1
      }
      setRequestByte(28, UInt8(truncatingIfNeeded: blocks >> 8))
      setRequestByte(29, UInt8(truncatingIfNeeded: blocks))
    }

    // The transfer buffer is contiguous for the controller: regions of the
    // largest size, the last one shorter.
    var bus = work.busAddress(page: PolledUfsLayout.controlPages)
    var left = bytes
    var regions: UInt32 = 0
    while left != 0 {
      let step = min(left, PolledUfsLayout.regionBytes)
      let region = descriptor + Int(PolledUfsLayout.regionOffset) + Int(regions) * 16
      storeWord64(region, 0, bus)
      storeWord32(region, 8, 0)
      storeWord32(region, 12, UInt32(step - 1))
      bus += step
      left -= step
      regions += 1
    }
    return transact(direction: 1, regions: regions, expect: UfsTransaction.response)
  }

  public mutating func flush() -> Bool {
    // SYNCHRONIZE CACHE(10) of the whole unit.
    prepareCommand(flags: 0, bytes: 0)
    setRequestByte(16, 0x35)
    return transact(direction: 0, regions: 0, expect: UfsTransaction.response)
  }
}
