import Synchronization
import UsbDeviceRing
import TarwinIPC
import UsbHost

// USB Attached SCSI over the `UsbDevice` ring session: the form a mass
// storage driver in its own process uses. The serialized SCSI contract is
// the same as the in-process boot transport, but every information unit and
// every data byte crosses the session's transfer region. One command is on
// the wire at a time; readiness, data and status can nevertheless complete
// in whatever order the host sees them, so the transport matches every
// completion by its own tag and keeps the rotating UAS tag only for the
// device. A completion left behind by a cancelled operation carries the
// operation count in its high bits and can never be mistaken for the next
// command's.

/// USB Attached SCSI over a `UsbDevice` ring session. The region layout is
/// fixed because the contract is serialized: status at `statusOffset`, the
/// command IU at `commandOffset`, and the data phase from `dataOffset` to
/// the end of the region.
public final class UsbRingUASTransport: SCSICommandTransport {
  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion
  private let pump: any UsbRingStoragePump
  /// One wire command at a time across every logical-unit channel sharing
  /// this session. The wait inside a command is the pump's synchronous park,
  /// so holding the gate is what serializes the SCSI contract itself.
  private let commandGate = Mutex(())
  private let timeoutMicroseconds: UInt64
  public let interface: UASInterface
  public let lun: UInt8
  private let usesStreams: Bool
  private var streamCount: Int
  private var nextTag = 1
  /// The high bits of every wire tag, as in the boot transport: stale
  /// completions from a cancelled operation cannot match a later command
  /// even when the small UAS tag is reused.
  private var operation: UInt64 = 0
  private var housekeeping: UInt64 = 0
  /// Transfer completions the host may still write into the region. They
  /// are drained before recovery reuses it.
  private var outstanding: Set<UInt64> = []
  private var haltedEndpoints: Set<UInt8> = []
  private var stopped = false
  private(set) var automaticSense: [UInt8]?
  var transferLimit: Int

  public static let statusOffset: UInt32 = 0
  public static let statusBytes = 112
  public static let commandOffset: UInt32 = 128
  public static let dataOffset: UInt32 = 4096

  private static let statusWire: UInt64 = 1
  private static let commandWire: UInt64 = 2
  private static let dataWire: UInt64 = 3
  private static let wireKinds: Set<UInt64> = [statusWire, commandWire, dataWire]

  /// `device` describes the function to claim; `client` and `region` are
  /// its open session. The initializer selects the UAS alternate setting
  /// and, at SuperSpeed, switches the status and data pipes to streams.
  /// Session teardown is the session owner's; the ring host disables those
  /// streams when the session is closed.
  public init(
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion,
    device: UsbDeviceInfo, interfaceNumber: UInt8, lun: UInt8 = 0,
    pump: any UsbRingStoragePump,
    timeoutMicroseconds: UInt64 = UInt64(UsbHostLimits.timeoutMicroseconds)
  ) throws {
    guard let interface = UASInterface.find(
      configuration: device.configurationBytes, number: interfaceNumber)
    else { throw StorageError.interface }
    guard region.count > Int(Self.dataOffset) else { throw StorageError.unsupported }
    self.client = client
    self.region = region
    self.interface = interface
    self.lun = lun
    self.pump = pump
    self.timeoutMicroseconds = timeoutMicroseconds
    transferLimit = min(1024 * 1024, region.count - Int(Self.dataOffset))
    usesStreams = device.speed.usesSuperSpeedEndpointCompanions
    streamCount = 255

    let selected = try setInterface(interface.number, alternate: interface.alternate)
    guard selected.status == .completed else {
      throw selected.status == .deviceRemoved ? StorageError.detached : .transport
    }

    var count = 255
    if usesStreams {
      var enabled: [UInt8] = []
      var granted = Int.max
      do {
        for endpoint in [interface.status, interface.input, interface.output] {
          let answer = try enableStreams(endpoint: endpoint, count: 4)
          guard answer.status == .completed, answer.transferred > 0 else {
            throw answer.status == .deviceRemoved ? StorageError.detached : .unsupported
          }
          enabled.append(endpoint)
          granted = min(granted, Int(answer.transferred))
        }
        count = granted
      } catch {
        for endpoint in enabled { _ = try? disableStreams(endpoint: endpoint) }
        throw error
      }
    }
    streamCount = count
  }

  private func sent(_ step: RingStep) throws {
    guard case .transferred = step else { throw StorageError.transport }
  }

  private func housekeepingTag() -> UInt64 {
    housekeeping &+= 1
    return UInt64(1) << 63 | housekeeping
  }

  private func elapsed(since start: UInt64) -> UInt64 {
    pump.microseconds &- start
  }

  /// Waits for one housekeeping completion, dropping anything else. These
  /// operations never carry transfer data, so their completions are safe
  /// to wait for outside the command state machine.
  private func awaitCompletion(tag wanted: UInt64) throws -> UsbRingCompletion {
    let start = pump.microseconds
    while true {
      while let completion = client.next().completion {
        outstanding.remove(completion.tag)
        guard completion.tag == wanted else { continue }
        switch completion.status {
        case .completed: return completion
        case .deviceRemoved: throw StorageError.detached
        default: throw StorageError.transport
        }
      }
      guard elapsed(since: start) < timeoutMicroseconds else { throw StorageError.transport }
      pump.awaitSession(deadlineMicroseconds: start &+ timeoutMicroseconds)
    }
  }

  private func setInterface(_ interface: UInt8, alternate: UInt8) throws -> UsbRingCompletion {
    let wanted = housekeepingTag()
    try sent(client.setInterface(interface, alternate: alternate, tag: wanted))
    return try awaitCompletion(tag: wanted)
  }

  private func enableStreams(endpoint: UInt8, count: UInt16) throws -> UsbRingCompletion {
    let wanted = housekeepingTag()
    try sent(client.enableStreams(endpoint: endpoint, count: count, tag: wanted))
    return try awaitCompletion(tag: wanted)
  }

  private func disableStreams(endpoint: UInt8) throws -> UsbRingCompletion {
    let wanted = housekeepingTag()
    try sent(client.disableStreams(endpoint: endpoint, tag: wanted))
    return try awaitCompletion(tag: wanted)
  }

  private func clearHalt(endpoint: UInt8) throws -> UsbRingCompletion {
    let wanted = housekeepingTag()
    try sent(client.clearHalt(endpoint: endpoint, tag: wanted))
    return try awaitCompletion(tag: wanted)
  }

  private func stream(_ tag: UInt16) -> UInt16 {
    usesStreams ? tag : 0
  }

  private func wire(_ tag: UInt16, _ kind: UInt64) -> UInt64 {
    operation << 32 | UInt64(tag) << 8 | kind
  }

  private func beginOperation() {
    operation &+= 1
  }

  private func matches(_ completion: UsbRingCompletion, tag: UInt16) -> Bool {
    completion.tag >> 32 == operation && UInt16(completion.tag >> 8 & 0xffff) == tag
  }

  private func submit(
    endpoint: UInt8, offset: UInt32, length: Int, tag: UInt16, kind: UInt64
  ) throws {
    guard length >= 0, UInt64(length) <= UInt64(UInt32.max) else { throw StorageError.bounds }
    let wireTag = wire(tag, kind)
    try sent(
      client.transfer(
        endpoint: endpoint, offset: offset, length: UInt32(length),
        stream: endpoint == interface.command ? 0 : stream(tag), tag: wireTag))
    outstanding.insert(wireTag)
  }

  private func submitStatus(_ tag: UInt16) throws {
    try submit(
      endpoint: interface.status, offset: Self.statusOffset, length: Self.statusBytes,
      tag: tag, kind: Self.statusWire)
  }

  private func submitData(_ transfer: Transfer, expectedBytes: Int, tag: UInt16) throws {
    switch transfer {
    case .input:
      try submit(
        endpoint: interface.input, offset: Self.dataOffset, length: expectedBytes,
        tag: tag, kind: Self.dataWire)
    case .output(let output):
      guard region.write(offset: Self.dataOffset, output) else { throw StorageError.bounds }
      try submit(
        endpoint: interface.output, offset: Self.dataOffset, length: output.count,
        tag: tag, kind: Self.dataWire)
    case .none:
      break
    }
  }

  private func submitCommand(_ bytes: [UInt8], tag: UInt16) throws {
    guard region.write(offset: Self.commandOffset, bytes) else { throw StorageError.bounds }
    try submit(
      endpoint: interface.command, offset: Self.commandOffset, length: bytes.count,
      tag: tag, kind: Self.commandWire)
  }

  private func big16(_ value: UInt16) -> [UInt8] {
    [UInt8(value >> 8), UInt8(value & 0xff)]
  }

  private func lunBytes(_ lun: UInt8) -> [UInt8] {
    [0, lun, 0, 0, 0, 0, 0, 0]
  }

  private func commandBytes(_ cdb: [UInt8], tag: UInt16, lun: UInt8) -> [UInt8] {
    // The fixed CDB field is sixteen bytes; every command USBDisk issues
    // fits it, so the extension length is zero.
    [1, 0] + big16(tag) + [0, 0, 0, 0] + lunBytes(lun) + cdb
      + [UInt8](repeating: 0, count: 16 - cdb.count)
  }

  private func takeTag() -> UInt16 {
    let tag = nextTag
    nextTag = nextTag % streamCount + 1
    return UInt16(tag)
  }

  private final class CommandState {
    var commandDone = false
    var commandLength = 0
    var dataStarted = false
    var dataDone = false
    var dataMoved = 0
    var data: [UInt8] = []
    var dataFailed = false
    var statusDone = false
    var sense: [UInt8] = []
    var scsiStatus: UInt8 = 0
    var cancellationAsked = false
  }

  private func postCancel(_ endpoint: UInt8) throws {
    try sent(client.cancel(endpoint: endpoint, tag: housekeepingTag()))
  }

  private func transferIsInput(_ transfer: Transfer) -> Bool {
    if case .input = transfer { return true }
    return false
  }

  private func processStatus(
    _ completion: UsbRingCompletion, tag: UInt16, transfer: Transfer, expectedBytes: Int,
    state: CommandState
  ) throws {
    guard completion.status == .completed, Int(completion.transferred) <= Self.statusBytes,
      let bytes = region.read(offset: Self.statusOffset, count: Int(completion.transferred))
    else { throw StorageError.transport }
    guard bytes.count >= 4, bytes[1] == 0,
      Int(bytes[2]) << 8 | Int(bytes[3]) == Int(tag)
    else { throw StorageError.invalidStatus }
    switch bytes[0] {
    case 6:  // READ_READY
      guard case .input = transfer else { throw StorageError.invalidStatus }
      try submitStatus(tag)
      guard !state.dataStarted else { return }
      state.dataStarted = true
      try submitData(transfer, expectedBytes: expectedBytes, tag: tag)
    case 7:  // WRITE_READY
      guard case .output = transfer else { throw StorageError.invalidStatus }
      try submitStatus(tag)
      guard !state.dataStarted else { return }
      state.dataStarted = true
      try submitData(transfer, expectedBytes: expectedBytes, tag: tag)
    case 3:  // STATUS
      guard bytes.count >= 16, !state.statusDone else { throw StorageError.invalidStatus }
      let senseBytes = Int(bytes[14]) << 8 | Int(bytes[15])
      guard bytes.count >= 16 + senseBytes else { throw StorageError.invalidStatus }
      state.statusDone = true
      state.sense = Array(bytes[16..<16 + senseBytes])
      state.scsiStatus = bytes[6]
      if state.scsiStatus != 0, state.dataStarted, !state.dataDone, !state.cancellationAsked {
        state.cancellationAsked = true
        try postCancel(transferIsInput(transfer) ? interface.input : interface.output)
      }
    default:
      throw StorageError.invalidStatus
    }
  }

  private func process(
    _ completion: UsbRingCompletion, tag: UInt16, transfer: Transfer, expectedBytes: Int,
    state: CommandState
  ) throws {
    if completion.status == .deviceRemoved { throw StorageError.detached }
    if completion.status == .stalled || completion.status == .transactionError
      || completion.status == .babble || completion.status == .controller
    {
      haltedEndpoints.insert(completion.endpoint)
    }
    switch completion.tag & 0xff {
    case Self.commandWire:
      guard completion.endpoint == interface.command, completion.status == .completed,
        Int(completion.transferred) == state.commandLength
      else { throw StorageError.transport }
      state.commandDone = true
    case Self.dataWire:
      if completion.status != .completed {
        guard state.statusDone, state.scsiStatus != 0, completion.status == .cancelled else {
          throw StorageError.transport
        }
        state.dataFailed = true
      } else {
        state.dataMoved = Int(completion.transferred)
        if case .input = transfer {
          guard Int(completion.transferred) <= expectedBytes,
            let data = region.read(offset: Self.dataOffset, count: Int(completion.transferred))
          else { throw StorageError.transport }
          state.data = data
        }
      }
      state.dataDone = true
    case Self.statusWire:
      guard completion.endpoint == interface.status else { throw StorageError.invalidStatus }
      try processStatus(
        completion, tag: tag, transfer: transfer, expectedBytes: expectedBytes, state: state)
    default:
      break
    }
  }

  /// Reads the ring once. Late completions of older operations are still
  /// important for recovery because they end the host's writes into the
  /// region, but only the current operation's three wire kinds enter the
  /// state machine.
  private func drainCommand(
    tag: UInt16, transfer: Transfer, expectedBytes: Int, state: CommandState
  ) throws {
    while let completion = client.next().completion {
      outstanding.remove(completion.tag)
      guard matches(completion, tag: tag), Self.wireKinds.contains(completion.tag & 0xff)
      else { continue }
      try process(
        completion, tag: tag, transfer: transfer, expectedBytes: expectedBytes, state: state)
    }
  }

  private func outcome(
    _ transfer: Transfer, expectedBytes: Int, state: CommandState
  ) throws -> [UInt8]? {
    guard state.commandDone, state.statusDone else { return nil }
    if state.dataStarted, !state.dataDone { return nil }
    if state.scsiStatus != 0 {
      automaticSense = state.sense
      throw StorageError.commandFailed
    }
    switch transfer {
    case .none:
      guard !state.dataStarted else { throw StorageError.invalidStatus }
      return []
    case .input:
      guard state.dataStarted, state.dataDone, !state.dataFailed else {
        throw StorageError.invalidStatus
      }
      return state.data
    case .output:
      guard state.dataStarted, state.dataDone, !state.dataFailed else {
        throw StorageError.invalidStatus
      }
      guard state.dataMoved == expectedBytes else { throw StorageError.shortTransfer }
      return []
    }
  }

  func run(_ cdb: [UInt8], _ transfer: Transfer) throws -> [UInt8] {
    try run(lun: lun, cdb, transfer)
  }

  /// Run one serialized command addressed to `lun`. This is the shared
  /// channel operation below the per-unit transports; callers outside the
  /// package still see the transport's own logical unit through `run`.
  func run(lun: UInt8, _ cdb: [UInt8], _ transfer: Transfer) throws -> [UInt8] {
    try commandGate.withLock { _ in
      try runLocked(lun: lun, cdb: cdb, transfer: transfer)
    }
  }

  private func runLocked(lun: UInt8, cdb: [UInt8], transfer: Transfer) throws -> [UInt8] {
    guard !stopped else { throw StorageError.detached }
    let expectedBytes: Int
    switch transfer {
    case .none: expectedBytes = 0
    case .input(let count): expectedBytes = count
    case .output(let bytes): expectedBytes = bytes.count
    }
    guard (1...16).contains(cdb.count), (0...transferLimit).contains(expectedBytes)
    else { throw StorageError.bounds }
    beginOperation()
    let tag = takeTag()
    automaticSense = nil
    do {
      let state = CommandState()
      let command = commandBytes(cdb, tag: tag, lun: lun)
      state.commandLength = command.count
      try submitStatus(tag)
      if usesStreams {
        // Streams are selected by the command tag, so UAS expects the
        // tagged data transfer to be posted before the command. Without
        // streams the readiness IU must come first.
        switch transfer {
        case .input, .output:
          state.dataStarted = true
          try submitData(transfer, expectedBytes: expectedBytes, tag: tag)
        case .none:
          break
        }
      }
      try submitCommand(command, tag: tag)
      let start = pump.microseconds
      while true {
        try drainCommand(tag: tag, transfer: transfer, expectedBytes: expectedBytes, state: state)
        if let answer = try outcome(transfer, expectedBytes: expectedBytes, state: state) {
          return answer
        }
        guard elapsed(since: start) < timeoutMicroseconds else { throw StorageError.transport }
        pump.awaitSession(deadlineMicroseconds: start &+ timeoutMicroseconds)
      }
    } catch StorageError.commandFailed {
      throw StorageError.commandFailed
    } catch StorageError.shortTransfer {
      throw StorageError.shortTransfer
    } catch {
      guard recoverAfterFailure(lun: lun) else { throw StorageError.detached }
      throw error
    }
  }

  /// Ends every wire phase that might still write into the transfer
  /// region, then resets the logical unit. Cancellation of a transfer is
  /// not finished when the cancel operation is answered: the transfer's
  /// own completion is what proves that the host has made its last write.
  private func recoverAfterFailure(lun: UInt8) -> Bool {
    do {
      for endpoint in [interface.status, interface.input, interface.output, interface.command] {
        try postCancel(endpoint)
      }
      guard drainOutstanding() else { throw StorageError.transport }
      // Cancellation leaves synchronized endpoints synchronized. Only a
      // pipe the controller reported halted has its toggle and endpoint reset.
      for endpoint in haltedEndpoints.sorted() {
        let answer = try clearHalt(endpoint: endpoint)
        guard answer.status == .completed else { throw StorageError.transport }
      }
      haltedEndpoints.removeAll()
      try logicalUnitReset(lun: lun)
      return true
    } catch {
      stopped = true
      return false
    }
  }

  private func drainOutstanding() -> Bool {
    let start = pump.microseconds
    while !outstanding.isEmpty {
      while let completion = client.next().completion {
        outstanding.remove(completion.tag)
      }
      guard !outstanding.isEmpty else { return true }
      guard elapsed(since: start) < timeoutMicroseconds else { return false }
      pump.awaitSession(deadlineMicroseconds: start &+ timeoutMicroseconds)
    }
    return true
  }

  private func logicalUnitReset(lun: UInt8) throws {
    beginOperation()
    let tag = takeTag()
    let task = [5, 0] + big16(tag) + [0x08, 0, 0, 0] + lunBytes(lun)
    try submitStatus(tag)
    try submitCommand(task, tag: tag)
    var response: UInt8?
    var commandDone = false
    let start = pump.microseconds
    while response == nil || !commandDone {
      while let completion = client.next().completion {
        outstanding.remove(completion.tag)
        guard matches(completion, tag: tag) else { continue }
        if completion.status == .deviceRemoved { throw StorageError.detached }
        switch completion.tag & 0xff {
        case Self.commandWire:
          guard completion.endpoint == interface.command, completion.status == .completed,
            Int(completion.transferred) == task.count
          else { throw StorageError.transport }
          commandDone = true
        case Self.statusWire:
          guard completion.endpoint == interface.status, completion.status == .completed,
            Int(completion.transferred) <= Self.statusBytes,
            let bytes = region.read(offset: Self.statusOffset, count: Int(completion.transferred)),
            bytes.count >= 8, bytes[0] == 4,
            Int(bytes[2]) << 8 | Int(bytes[3]) == Int(tag)
          else { throw StorageError.invalidStatus }
          response = bytes[7]
        default:
          break
        }
      }
      guard response == nil || !commandDone else { break }
      guard elapsed(since: start) < timeoutMicroseconds else { throw StorageError.transport }
      pump.awaitSession(deadlineMicroseconds: start &+ timeoutMicroseconds)
    }
    // A logical-unit reset has completed only when the target says it succeeded.
    guard response == 8 else { throw StorageError.transport }
  }

  /// A logical-unit view of this session. All such views share the session's
  /// fixed transfer lanes and are serialized by the transport's command gate.
  func logicalUnit(_ lun: UInt8) -> UsbRingUASLogicalUnit {
    UsbRingUASLogicalUnit(transport: self, lun: lun)
  }
}

/// One logical unit addressed over a shared UAS ring session. The channel
/// owns no wire state of its own: tags, readiness, data lanes and recovery
/// remain the shared transport's, while the channel supplies only the unit
/// number every command and logical-unit reset carries.
final class UsbRingUASLogicalUnit: SCSICommandTransport {
  private let transport: UsbRingUASTransport
  let lun: UInt8

  init(transport: UsbRingUASTransport, lun: UInt8) {
    self.transport = transport
    self.lun = lun
  }

  var transferLimit: Int { transport.transferLimit }
  var automaticSense: [UInt8]? { transport.automaticSense }

  func run(_ cdb: [UInt8], _ transfer: Transfer) throws -> [UInt8] {
    try transport.run(lun: lun, cdb, transfer)
  }
}
