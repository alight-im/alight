import TarwinDeviceKit
import UsbHost

/// One USB Attached SCSI interface as its pipe-usage descriptors describe it
/// (UAS 1.0). Pipe identifiers, not endpoint order, decide which bulk endpoint
/// carries commands, status information units and data.
public struct UASInterface {
  public let number: UInt8
  public let alternate: UInt8
  public let command: UInt8
  public let status: UInt8
  public let input: UInt8
  public let output: UInt8

  private struct EndpointFact {
    let input: Bool
    let bulk: Bool
  }

  public init(configuration d: [UInt8], number: UInt8, alternate: UInt8) throws {
    guard d.count >= 9, d[0] == 9, d[1] == 2,
      Int(d[2]) | Int(d[3]) << 8 == d.count
    else { throw StorageError.interface }
    var found = false
    var selected = false
    var endpoint: UInt8?
    var facts: [UInt8: EndpointFact] = [:]
    var pipes: [UInt8: UInt8] = [:]
    var offset = 9
    while offset < d.count {
      guard d.count - offset >= 2, d[offset] >= 2, Int(d[offset]) <= d.count - offset
      else { throw StorageError.interface }
      let length = Int(d[offset])
      switch d[offset + 1] {
      case 4:
        guard length == 9 else { throw StorageError.interface }
        selected = d[offset + 2] == number && d[offset + 3] == alternate
        if selected {
          guard !found, d[offset + 5] == 8, d[offset + 6] == 6, d[offset + 7] == 0x62
          else { throw StorageError.interface }
          found = true
        }
        endpoint = nil
      case 5 where selected:
        guard length == 7 || length == 9 else { throw StorageError.interface }
        let address = d[offset + 2]
        guard address & 0x70 == 0, address & 0x0f != 0, facts[address] == nil
        else { throw StorageError.interface }
        facts[address] = EndpointFact(
          input: address & 0x80 != 0, bulk: d[offset + 3] & 3 == 2)
        endpoint = address
      case 0x24 where selected:
        // USB pipe usage: a four-byte class-specific endpoint descriptor.
        guard length == 4, let endpoint, d[offset + 3] == 0 else {
          throw StorageError.interface
        }
        let pipe = d[offset + 2]
        guard (1...4).contains(pipe), pipes[pipe] == nil else { throw StorageError.interface }
        pipes[pipe] = endpoint
      default:
        break
      }
      offset += length
    }
    guard found,
      let command = pipes[1], let status = pipes[2], let input = pipes[3],
      let output = pipes[4],
      let commandFact = facts[command], let statusFact = facts[status],
      let inputFact = facts[input], let outputFact = facts[output],
      commandFact.bulk, statusFact.bulk, inputFact.bulk, outputFact.bulk,
      !commandFact.input, statusFact.input, inputFact.input, !outputFact.input,
      Set([command, status, input, output]).count == 4
    else { throw StorageError.interface }
    self.number = number
    self.alternate = alternate
    self.command = command
    self.status = status
    self.input = input
    self.output = output
  }

  /// The first UAS alternate setting of `number` in descriptor order.
  public static func find(configuration bytes: [UInt8], number: UInt8) -> UASInterface? {
    guard bytes.count >= 9 else { return nil }
    var alternates: [UInt8] = []
    var offset = 9
    while offset + 2 <= bytes.count {
      let length = Int(bytes[offset])
      guard length >= 2, offset + length <= bytes.count else { return nil }
      if bytes[offset + 1] == 4, length == 9, bytes[offset + 2] == number,
        bytes[offset + 5] == 8, bytes[offset + 6] == 6, bytes[offset + 7] == 0x62
      {
        alternates.append(bytes[offset + 3])
      }
      offset += length
    }
    for alternate in alternates {
      if let found = try? UASInterface(configuration: bytes, number: number, alternate: alternate) {
        return found
      }
    }
    return nil
  }
}

/// USB Attached SCSI over the xHCI USB core, in the synchronous form boot and
/// early storage use. One command is on the wire at a time; readiness and
/// status information units are driven through the host controller's
/// asynchronous transfer completion path rather than by pretending UAS were
/// Bulk-Only's fixed three phases. On SuperSpeed the status and data pipes use
/// the command tag as their stream and data is posted before the command, as
/// UAS requires; streamless operation instead waits for READ_READY or
/// WRITE_READY. The caller serializes use, so a small rotating tag set is
/// enough and no transfer is ever replayed.
public final class XHCIUASTransport: SCSICommandTransport {
  private let controller: XHCIController
  private let slot: UInt8
  private let timeoutMicroseconds: UInt64
  private let delay: any UsbDelay
  public let interface: UASInterface
  public let lun: UInt8
  private let usesStreams: Bool
  private let streamCount: Int
  private var nextTag = 1
  /// The high bits of every host completion tag. They make a completion
  /// left behind by a cancelled operation unmatchable after recovery moves
  /// on, even when a small stream inventory reuses the same UAS tag.
  private var operation: UInt64 = 0
  private var haltedEndpoints: Set<UInt8> = []
  private var stopped = false
  private(set) var automaticSense: [UInt8]?
  var transferLimit: Int { 1024 * 1024 }

  private static let statusBytes = 112
  private static let statusWire: UInt64 = 1
  private static let commandWire: UInt64 = 2
  private static let dataWire: UInt64 = 3

  public init(
    controller: XHCIController, device: UsbDeviceInfo, interfaceNumber: UInt8, lun: UInt8 = 0,
    delay: any UsbDelay,
    timeoutMicroseconds: UInt64 = UInt64(UsbHostLimits.timeoutMicroseconds)
  ) throws {
    guard let interface = UASInterface.find(
      configuration: device.configurationBytes, number: interfaceNumber)
    else { throw StorageError.interface }
    self.controller = controller
    slot = device.slot
    self.interface = interface
    self.lun = lun
    self.timeoutMicroseconds = timeoutMicroseconds
    self.delay = delay

    if controller.alternateSetting(slot: device.slot, interface: interfaceNumber) != interface.alternate {
      switch controller.setInterface(
        slot: device.slot, interface: interfaceNumber, alternate: interface.alternate)
      {
      case .success: break
      case .failure(let error): throw error == .deviceRemoved ? StorageError.detached : .transport
      }
    }

    var count = 0
    if device.speed.usesSuperSpeedEndpointCompanions {
      count = min(
        controller.streamLimit(slot: device.slot, endpoint: interface.status),
        controller.streamLimit(slot: device.slot, endpoint: interface.input),
        controller.streamLimit(slot: device.slot, endpoint: interface.output), 4)
      guard count > 0 else { throw StorageError.unsupported }
      var enabled: [UInt8] = []
      for endpoint in [interface.status, interface.input, interface.output] {
        switch controller.enableStreams(slot: device.slot, endpoint: endpoint, count: count) {
        case .success(let granted) where granted >= count:
          enabled.append(endpoint)
        case .success:
          for added in enabled { _ = controller.disableStreams(slot: device.slot, endpoint: added) }
          throw StorageError.unsupported
        case .failure(let error):
          for added in enabled { _ = controller.disableStreams(slot: device.slot, endpoint: added) }
          throw error == .deviceRemoved ? StorageError.detached : .transport
        }
      }
    } else {
      count = 255
    }
    usesStreams = device.speed.usesSuperSpeedEndpointCompanions
    streamCount = count
  }

  deinit {
    guard usesStreams else { return }
    for endpoint in [interface.status, interface.input, interface.output] {
      _ = controller.disableStreams(slot: slot, endpoint: endpoint)
    }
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
  private func matches(_ completion: UsbCompletion, tag: UInt16) -> Bool {
    completion.slot == slot && completion.tag >> 32 == operation
      && UInt16(completion.tag >> 8 & 0xffff) == tag
  }
  private func error(_ error: DriverError) -> StorageError {
    error == .deviceRemoved ? .detached : .transport
  }
  private func submit(
    _ endpoint: UInt8, _ data: UsbTransferData, tag: UInt16, kind: UInt64
  ) throws {
    switch controller.submit(
      slot: slot, endpoint: endpoint, data, stream: endpoint == interface.command ? 0 : stream(tag),
      tag: wire(tag, kind))
    {
    case .success: return
    case .failure(let failure): throw error(failure)
    }
  }
  private func submitStatus(_ tag: UInt16) throws {
    try submit(
      interface.status, .input(length: Self.statusBytes), tag: tag, kind: Self.statusWire)
  }
  private func big16(_ value: UInt16) -> [UInt8] {
    [UInt8(value >> 8), UInt8(value & 0xff)]
  }
  private func lunBytes(_ lun: UInt8) -> [UInt8] {
    [0, lun, 0, 0, 0, 0, 0, 0]
  }
  private func commandBytes(_ cdb: [UInt8], tag: UInt16, lun: UInt8) -> [UInt8] {
    // A command IU's CDB field is sixteen bytes here; every command USBDisk
    // issues is at most sixteen bytes, so the extension length is zero.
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

  private func cancel(_ endpoint: UInt8) {
    _ = controller.cancel(slot: slot, endpoint: endpoint)
  }
  private func drain() {
    for _ in 0..<32 {
      _ = controller.service()
      delay.wait(microseconds: 1000)
    }
  }

  private func processStatus(
    _ completion: UsbCompletion, tag: UInt16, transfer: Transfer, expectedBytes: Int,
    state: CommandState
  ) throws {
    guard completion.status == .completed else { throw StorageError.transport }
    let bytes = completion.data
    guard bytes.count >= 4, bytes[1] == 0,
      Int(bytes[2]) << 8 | Int(bytes[3]) == Int(tag)
    else { throw StorageError.invalidStatus }
    switch bytes[0] {
    case 6:  // READ_READY
      guard case .input = transfer else { throw StorageError.invalidStatus }
      // Streams carry the command tag, so a SuperSpeed data transfer is
      // already posted before the command. A streamless pipe instead cannot
      // receive data until this readiness IU names the command. Either way
      // this status transfer has been consumed and the next one must listen
      // for the final status IU.
      try submitStatus(tag)
      guard !state.dataStarted else { return }
      state.dataStarted = true
      try submit(interface.input, .input(length: expectedBytes), tag: tag, kind: Self.dataWire)
    case 7:  // WRITE_READY
      guard case .output(let output) = transfer else { throw StorageError.invalidStatus }
      try submitStatus(tag)
      guard !state.dataStarted else { return }
      state.dataStarted = true
      try submit(interface.output, .output(output), tag: tag, kind: Self.dataWire)
    case 3:  // STATUS
      guard bytes.count >= 16, !state.statusDone else { throw StorageError.invalidStatus }
      let senseBytes = Int(bytes[14]) << 8 | Int(bytes[15])
      guard bytes.count >= 16 + senseBytes else { throw StorageError.invalidStatus }
      state.statusDone = true
      state.sense = Array(bytes[16..<16 + senseBytes])
      state.scsiStatus = bytes[6]
      if state.scsiStatus != 0, state.dataStarted, !state.dataDone, !state.cancellationAsked {
        state.cancellationAsked = true
        cancel(transferIsInput(transfer) ? interface.input : interface.output)
      }
    default:
      throw StorageError.invalidStatus
    }
  }

  private func transferIsInput(_ transfer: Transfer) -> Bool {
    if case .input = transfer { return true }
    return false
  }

  private func process(
    _ completion: UsbCompletion, tag: UInt16, transfer: Transfer, expectedBytes: Int,
    state: CommandState
  ) throws {
    if completion.status == .stalled || completion.status == .transactionError
      || completion.status == .babble
    {
      haltedEndpoints.insert(completion.endpoint)
    }
    if case .controller = completion.status { haltedEndpoints.insert(completion.endpoint) }
    switch completion.tag & 0xff {
    case Self.commandWire:
      guard completion.endpoint == interface.command, completion.status == .completed,
        completion.transferred == state.commandLength
      else { throw StorageError.transport }
      state.commandDone = true
    case Self.dataWire:
      if completion.status != .completed {
        guard state.statusDone, state.scsiStatus != 0, completion.status == .cancelled else {
          throw StorageError.transport
        }
        state.dataFailed = true
      } else {
        state.dataMoved = completion.transferred
        state.data = completion.data
      }
      state.dataDone = true
    case Self.statusWire:
      guard completion.endpoint == interface.status else { throw StorageError.invalidStatus }
      try processStatus(completion, tag: tag, transfer: transfer, expectedBytes: expectedBytes, state: state)
    default:
      break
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

  /// Run one serialized command addressed to `lun`. Logical-unit channels
  /// share this transport's endpoint state, tags and recovery; the synchronous
  /// boot composition serializes their callers just as it does for LUN zero.
  func run(lun: UInt8, _ cdb: [UInt8], _ transfer: Transfer) throws -> [UInt8] {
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
      state.commandLength = 32
      try submitStatus(tag)
      if usesStreams {
        // A SuperSpeed device selects the tagged stream when it is ready;
        // unlike a streamless USB 2 pipe there is no ambiguity in posting
        // the data transfer before the command. This is the order UAS
        // expects for streams: status, data, then command.
        switch transfer {
        case .input:
          state.dataStarted = true
          try submit(interface.input, .input(length: expectedBytes), tag: tag, kind: Self.dataWire)
        case .output(let output):
          state.dataStarted = true
          try submit(interface.output, .output(output), tag: tag, kind: Self.dataWire)
        case .none:
          break
        }
      }
      try submit(
        interface.command, .output(commandBytes(cdb, tag: tag, lun: lun)), tag: tag,
        kind: Self.commandWire)
      var waited: UInt64 = 0
      while true {
        switch controller.service() {
        case .success(let serviced):
          for completion in serviced.completions
          where matches(completion, tag: tag) {
            try process(
              completion, tag: tag, transfer: transfer, expectedBytes: expectedBytes,
              state: state)
          }
        case .failure(let failure):
          throw error(failure)
        }
        if let answer = try outcome(transfer, expectedBytes: expectedBytes, state: state) {
          return answer
        }
        guard waited < timeoutMicroseconds else { throw StorageError.transport }
        delay.wait(microseconds: 1000)
        waited += 1000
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

  /// Ends every wire phase that might still name the failed command, then asks
  /// the target for a logical-unit reset. A write whose outcome is unknown is
  /// never sent again; recovery exists only to make later commands well defined.
  private func recoverAfterFailure(lun: UInt8) -> Bool {
    for endpoint in [interface.status, interface.input, interface.output, interface.command] {
      cancel(endpoint)
    }
    drain()
    do {
      // Cancellation leaves synchronized endpoints synchronized, so clearing
      // every endpoint would wrongly rewind only the device side. Only a pipe
      // the controller actually halted has its toggle and xHCI endpoint reset.
      for endpoint in haltedEndpoints.sorted() {
        if case .failure(let failure) = controller.clearHalt(slot: slot, endpoint: endpoint) {
          throw error(failure)
        }
      }
      haltedEndpoints.removeAll()
      try logicalUnitReset(lun: lun)
      return true
    } catch {
      stopped = true
      return false
    }
  }

  private func logicalUnitReset(lun: UInt8) throws {
    beginOperation()
    let tag = takeTag()
    let task = [5, 0] + big16(tag) + [0x08, 0, 0, 0] + lunBytes(lun)
    try submitStatus(tag)
    try submit(interface.command, .output(task), tag: tag, kind: Self.commandWire)
    var response: UInt8?
    var waited: UInt64 = 0
    while response == nil {
      switch controller.service() {
      case .success(let serviced):
        for completion in serviced.completions
        where matches(completion, tag: tag) && completion.tag & 0xff == Self.statusWire {
          let bytes = completion.data
          guard completion.status == .completed, bytes.count >= 8, bytes[0] == 4,
            Int(bytes[2]) << 8 | Int(bytes[3]) == Int(tag)
          else { throw StorageError.invalidStatus }
          response = bytes[7]
        }
      case .failure(let failure):
        throw error(failure)
      }
      if response == nil {
        guard waited < timeoutMicroseconds else { throw StorageError.transport }
        delay.wait(microseconds: 1000)
        waited += 1000
      }
    }
    // A logical-unit reset has completed only when the target says it succeeded.
    guard response == 8 else { throw StorageError.transport }
  }

  /// A logical-unit view of this transport. All such views share the xHCI
  /// endpoint state, stream inventory, tags and recovery of the one boot
  /// transport; the channel supplies only the unit number every command and
  /// logical-unit reset carries.
  func logicalUnit(_ lun: UInt8) -> XHCIUASLogicalUnit {
    XHCIUASLogicalUnit(transport: self, lun: lun)
  }
}

/// One logical unit addressed over a shared in-process UAS boot transport.
/// The channel owns no wire state of its own: the synchronous transport below
/// remains the single serialized SCSI command contract for the interface.
final class XHCIUASLogicalUnit: SCSICommandTransport {
  private let transport: XHCIUASTransport
  let lun: UInt8

  init(transport: XHCIUASTransport, lun: UInt8) {
    self.transport = transport
    self.lun = lun
  }

  var transferLimit: Int { transport.transferLimit }
  var automaticSense: [UInt8]? { transport.automaticSense }

  func run(_ cdb: [UInt8], _ transfer: Transfer) throws -> [UInt8] {
    try transport.run(lun: lun, cdb, transfer)
  }
}
