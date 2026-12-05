import PrinterDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

// The generic IPP over USB class driver (DeviceKit.md sections 6.4 and 15).
// It holds a `UsbDevice` session on one printer interface and serves one
// channel's stream (`PrinterDevice`): bytes from the client go out on the
// bulk OUT endpoint and bytes from the printer go to the client in the
// order they arrived. What the bytes say (HTTP, IPP) is the print
// service's.
//
// Nothing here waits. Every USB request is a record on the session's ring
// and every step continues from its completion, so one loop serves the
// printer and the client: `service()` whenever either ring has news.

public struct UsbPrinterConfiguration: Equatable, Sendable {
  /// Bulk IN transfers kept on the bus.
  public var receiveLanes = 4
  /// Bulk OUT transfers on the bus at a time.
  public var transmitLanes = 2
  /// Bytes of the transfer region each lane has.
  public var laneBytes = 16384
  /// Entries of the stream's rings.
  public var streamBacklog = 1024
  public init() {}

  /// How large the session's transfer region has to be.
  public var regionBytes: Int {
    UsbPrinterLayout.lanes + (receiveLanes + transmitLanes) * laneBytes
  }
}

enum UsbPrinterLayout {
  static let control = 0
  /// Room for the device ID, which is as long as the printer likes.
  static let controlBytes = 2048
  static let lanes = 4096
}

public enum UsbPrinterEvent: Equatable, Sendable {
  /// The interface is set up and bytes flow.
  case ready(PrinterIdentity)
  /// The driver gave up on the function; `service()` does nothing more.
  case failed(DriverError)
  case removed
  /// The suspended device woke itself.
  case wokeUp
}

public struct UsbPrinterService: Sendable {
  public var events: [UsbPrinterEvent] = []
  /// Requests were put on the USB ring while the host had declared itself
  /// idle there: tell it (`UsbDeviceEndpoint.requestsWaiting`).
  public var notifyHost = false
  /// Events were put on the stream, or requests taken from it, while the
  /// client had declared itself idle there.
  public var notifyClient = false
}

public final class UsbPrinterDriver {
  public enum State: Equatable, Sendable {
    case idle, starting, running, suspended, failed, removed
  }

  /// The driver's entry for its package manifest (DeviceKit.md A.1): a
  /// generic class driver matching printer interfaces, which a vendor's
  /// driver outranks. Whether an interface speaks IPP over USB is in its
  /// settings, which `probe` reads.
  public static let manifestEntry = DriverManifestEntry(
    name: "UsbPrinter", executable: "UsbPrinter.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [
          ("usb.interfaceClass", .scalar(.u64(UInt64(UsbPrinterFunction.interfaceClass)))),
          ("usb.interfaceSubclass", .scalar(.u64(UInt64(UsbPrinterFunction.interfaceSubclass)))),
        ], score: 400)!
    ],
    familiesOffered: [PrinterFamily.familyName], familiesUsed: [UsbDeviceFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["printer"]))

  public let function: UsbPrinterFunction
  public let configuration: UsbPrinterConfiguration
  public private(set) var state = State.idle
  public private(set) var counters = PrinterChannelCounters()
  /// What the printer said it is, once the function is ready.
  public private(set) var identity: PrinterIdentity?
  /// The port status last read.
  public private(set) var portStatus: PrinterPortStatus?
  /// Whether an abort is under way.
  public var isAborting: Bool { abort != nil }

  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion
  private var requests: RingEndpoint
  private var events: RingEndpoint

  // MARK: USB requests

  private enum Kind: UInt64 {
    case control = 1, receive, transmit, clearHalt, setInterface, cancel
  }
  private static func tag(_ kind: Kind, _ index: Int = 0) -> UInt64 {
    kind.rawValue << 56 | UInt64(index)
  }
  private enum Request {
    case control(UsbSetup, length: UInt16)
    case transfer(endpoint: UInt8, offset: UInt32, length: UInt32, tag: UInt64)
    case setInterface(UInt8, alternate: UInt8)
    case clearHalt(UInt8)
    case cancel(UInt8)
  }
  /// Requests the USB ring had no room for, oldest first from `outboxHead`.
  private var outbox: [Request] = []
  private var outboxHead = 0

  private enum Purpose { case deviceID, portStatus, softReset }
  /// The one control request on the bus.
  private var control: Purpose?
  /// The client asked for the port status and has no answer yet.
  private var statusWanted = false

  /// An abort, by what it waits for.
  private enum Abort {
    /// The endpoints to be idle: so many cancels, and every transfer.
    case cancelling(cancels: Int)
    /// The control endpoint to be free for the reset.
    case waitingToReset
    case resetting
    /// The client to have taken `restarted`.
    case announcing
  }
  private var abort: Abort?

  // MARK: Bytes

  private let receiveBytes: Int
  /// A receive lane is busy while its transfer is on the bus and then
  /// until the client has its bytes.
  private var receiveBusy: [Bool]
  /// Receive lanes whose transfer is on the bus.
  private var receiveOnBus = 0
  private var transmitLength: [Int]
  private var freeTransmit: [Int]
  /// Bytes taken from the client for the next transfer.
  private var filling: [UInt8] = []
  /// Transfers a suspend took off the bus before the printer had them,
  /// oldest first from `resendHead`.
  private var resend: [[UInt8]] = []
  private var resendHead = 0
  /// The drain the client's later records wait behind.
  private var draining: UInt32?
  /// Endpoints being recovered from a halt.
  private var recovering: Set<UInt8> = []
  private var failures: [UInt8: Int] = [:]
  private static let failureLimit = 8

  /// What the client is owed, oldest first: received transfers, which
  /// keep their lanes until delivered, and everything else.
  private enum Owed {
    case received(lane: Int, bytes: [UInt8], next: Int)
    case event(PrinterEvent)
  }
  private var owed: [Owed] = []
  private var owedHead = 0

  /// `client` and `region` are the driver's ends of a `UsbDevice` session
  /// whose scope holds the function's interface, the region at least
  /// `configuration.regionBytes` long. `stream` is the channel's fresh ring
  /// pair, of which the driver takes the requests and produces the events.
  public init?(
    function: UsbPrinterFunction,
    configuration: UsbPrinterConfiguration = UsbPrinterConfiguration(),
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion,
    stream: UnsafeBufferPointer<Atomic<UInt32>>
  ) {
    let packet = Int(function.bulkIn.maxPacketBytes)
    guard configuration.receiveLanes >= 1, configuration.transmitLanes >= 1,
      configuration.receiveLanes + configuration.transmitLanes <= 32,
      configuration.laneBytes >= PrinterStreamLimits.recordBytes,
      configuration.laneBytes <= UsbHostLimits.transferBytes, packet > 0,
      configuration.laneBytes >= packet, configuration.streamBacklog >= 1,
      region.count >= configuration.regionBytes,
      let requests = RingEndpoint(fresh: stream, completion: false, producer: false),
      let events = RingEndpoint(fresh: stream, completion: true, producer: true)
    else { return nil }
    self.function = function
    self.configuration = configuration
    self.client = client
    self.region = region
    self.requests = requests
    self.events = events
    // Whole packets, so that the printer never sends more than was asked for.
    receiveBytes = configuration.laneBytes / packet * packet
    receiveBusy = .init(repeating: false, count: configuration.receiveLanes)
    transmitLength = .init(repeating: 0, count: configuration.transmitLanes)
    freeTransmit = Array((0..<configuration.transmitLanes).reversed())
  }

  // MARK: Entry points

  /// Begins bringing the function up; `ready` follows from `service()`.
  public func start() -> UsbPrinterService {
    var result = UsbPrinterService()
    guard state == .idle else { return result }
    state = .starting
    // The setting first: the device ID is asked of the setting in use.
    if function.setting != 0 || function.hasOtherSettings {
      send(.setInterface(function.interface, alternate: function.setting))
    } else {
      askDeviceID()
    }
    flush(&result)
    return result
  }

  /// One turn: takes what the USB host completed, moves bytes both ways
  /// and publishes what the client is owed.
  public func service() -> UsbPrinterService {
    var result = UsbPrinterService()
    guard state != .idle else { return result }
    while state != .failed, state != .removed {
      let (completion, step) = client.next()
      guard let completion else {
        if step != .wait { fail(.hardware(0, "the USB host's ring is broken"), &result) }
        break
      }
      handle(completion, &result)
    }
    if state == .running || state == .suspended { pump(&result) }
    flush(&result)
    return result
  }

  /// Takes the function's transfers off the bus, as before the device is
  /// suspended. Bytes the client sends meanwhile wait.
  public func suspend() -> UsbPrinterService {
    var result = UsbPrinterService()
    guard state == .running else { return result }
    state = .suspended
    // An abort that is cancelling already takes them off.
    if case .cancelling = abort {
    } else {
      send(.cancel(function.bulkIn.address))
      send(.cancel(function.bulkOut.address))
    }
    flush(&result)
    return result
  }

  /// Puts the transfers back after the device resumed.
  public func resume() -> UsbPrinterService {
    var result = UsbPrinterService()
    guard state == .suspended else { return result }
    state = .running
    restoreTransfers()
    pump(&result)
    flush(&result)
    return result
  }

  /// Asks the printer for its port status; a `portStatus` event answers.
  /// Nothing is asked of a function that is not running.
  public func requestStatus() -> UsbPrinterService {
    var result = UsbPrinterService()
    guard state == .running else { return result }
    statusWanted = true
    serveControl()
    flush(&result)
    return result
  }

  /// Gives up the exchange under way (`PrinterChannelEndpoint.abort`). One
  /// asked for while another is under way is that one.
  public func abortExchange() -> UsbPrinterService {
    var result = UsbPrinterService()
    guard state == .running, abort == nil else { return result }
    counters.aborts += 1
    // Nothing more leaves for the printer, and nothing of what it sent
    // reaches the client.
    discardOutgoing()
    var kept: [Owed] = []
    for index in owedHead..<owed.count {
      switch owed[index] {
      case .received(let lane, _, _): receiveBusy[lane] = false
      case .event(let event): if case .data = event {} else { kept.append(owed[index]) }
      }
    }
    owed = kept
    owedHead = 0
    discardRequests(&result)
    abort = .cancelling(cancels: 2)
    send(.cancel(function.bulkIn.address))
    send(.cancel(function.bulkOut.address))
    publish(&result)
    flush(&result)
    return result
  }

  // MARK: Sending requests

  private func send(_ request: Request) { outbox.append(request) }

  private func flush(_ result: inout UsbPrinterService) {
    while outboxHead < outbox.count, state != .failed, state != .removed {
      let step: RingStep
      switch outbox[outboxHead] {
      case .control(let setup, let length):
        step = client.control(
          setup, offset: UInt32(UsbPrinterLayout.control), length: length, tag: Self.tag(.control))
      case .transfer(let endpoint, let offset, let length, let tag):
        step = client.transfer(endpoint: endpoint, offset: offset, length: length, tag: tag)
      case .setInterface(let interface, let alternate):
        step = client.setInterface(
          interface, alternate: alternate, tag: Self.tag(.setInterface, Int(alternate)))
      case .clearHalt(let endpoint):
        step = client.clearHalt(endpoint: endpoint, tag: Self.tag(.clearHalt, Int(endpoint)))
      case .cancel(let endpoint):
        step = client.cancel(endpoint: endpoint, tag: Self.tag(.cancel, Int(endpoint)))
      }
      switch step {
      case .transferred(let notify):
        outboxHead += 1
        result.notifyHost = result.notifyHost || notify
      case .wait: return
      default:
        fail(.hardware(0, "the USB host's ring is broken"), &result)
        return
      }
    }
    if outboxHead == outbox.count {
      outbox.removeAll(keepingCapacity: true)
      outboxHead = 0
    }
  }

  /// Puts a printer class request to the interface on the bus; with
  /// `inputLength` the printer answers with data.
  private func sendControl(
    _ purpose: Purpose, request: UInt8, value: UInt16 = 0, index: UInt16, inputLength: Int = 0
  ) {
    control = purpose
    send(
      .control(
        UsbSetup(
          requestType: inputLength > 0 ? 0xa1 : 0x21, request: request, value: value, index: index),
        length: UInt16(inputLength)))
  }

  /// GET_DEVICE_ID (USB printer class 1.1, section 4.2.1), of the setting
  /// in use.
  private func askDeviceID() {
    sendControl(
      .deviceID, request: 0, value: function.configurationIndex,
      index: UInt16(function.interface) << 8 | UInt16(function.setting),
      inputLength: UsbPrinterLayout.controlBytes)
  }

  /// Puts the next control request on the bus, when it is free: the reset
  /// of an abort before a status query.
  private func serveControl() {
    guard control == nil, state == .running else { return }
    if case .waitingToReset = abort {
      abort = .resetting
      // SOFT_RESET (section 4.2.3).
      sendControl(.softReset, request: 2, index: UInt16(function.interface))
    } else if statusWanted {
      // GET_PORT_STATUS (section 4.2.2).
      sendControl(.portStatus, request: 1, index: UInt16(function.interface), inputLength: 1)
    }
  }

  private func fail(_ error: DriverError, _ result: inout UsbPrinterService) {
    guard state != .failed, state != .removed else { return }
    if error == .deviceRemoved {
      state = .removed
      result.events.append(.removed)
    } else {
      state = .failed
      result.events.append(.failed(error))
    }
    // Nothing more leaves: what the client sent and the printer did not
    // take is lost, and what waits for an answer is answered.
    discardOutgoing(status: .failed)
    for lane in transmitLength.indices {
      counters.bytesDiscarded += UInt64(transmitLength[lane])
      transmitLength[lane] = 0
    }
    if statusWanted {
      statusWanted = false
      owe(.portStatus([], .failed))
    }
    control = nil
    abort = nil
    publish(&result)
  }

  /// Drops every byte taken from the client that the printer does not
  /// have, and answers a drain that waits. Transfers on the bus keep their
  /// lanes until they complete.
  private func discardOutgoing(status: PrinterStatus = .aborted) {
    var count = filling.count
    for index in resendHead..<resend.count { count += resend[index].count }
    counters.bytesDiscarded += UInt64(count)
    resend = []
    resendHead = 0
    filling = []
    if let tag = draining {
      draining = nil
      owe(.reply(tag: tag, status))
    }
  }

  /// Takes what the client has on the stream and drops it. A client that
  /// does not read its answers keeps the rest on its ring until it does.
  private func discardRequests(_ result: inout UsbPrinterService) {
    var record = RingRecord()
    while owed.count - owedHead < configuration.streamBacklog {
      let step = requests.pop(into: &record)
      guard case .transferred(let notify) = step else {
        if step != .wait { fail(.hardware(0, "the stream is broken"), &result) }
        return
      }
      result.notifyClient = result.notifyClient || notify
      if let count = PrinterRequest.dataBytes(of: record) {
        counters.bytesDiscarded += UInt64(count)
      } else if case .drain(let tag)? = PrinterRequest(record: record) {
        owe(.reply(tag: tag, .aborted))
      } else {
        counters.recordsRefused += 1
      }
    }
  }

  // MARK: Completions

  private func handle(_ completion: UsbRingCompletion, _ result: inout UsbPrinterService) {
    if completion.operation == UsbRingOperation.wokeUp.rawValue, completion.tag == 0 {
      result.events.append(.wokeUp)
      // The USB core has already brought the device back: the transfers
      // suspend took off the bus belong there again at once. Completions
      // arrive ahead of it, so every cancellation the suspend caused has
      // been accounted for when this event arrives.
      if state == .suspended {
        state = .running
        restoreTransfers()
      }
      return
    }
    if completion.status == .deviceRemoved { return fail(.deviceRemoved, &result) }
    guard let kind = Kind(rawValue: completion.tag >> 56) else { return }
    let index = Int(completion.tag & 0xffff_ffff)
    switch kind {
    case .control: controlCompleted(completion, &result)
    case .setInterface:
      guard state == .starting else { return }
      guard completion.status == .completed else {
        return fail(.hardware(UInt32(index), "the interface's setting was refused"), &result)
      }
      askDeviceID()
    case .receive: receiveCompleted(completion, lane: index, &result)
    case .transmit: transmitCompleted(completion, lane: index, &result)
    case .clearHalt:
      let endpoint = UInt8(truncatingIfNeeded: index)
      guard completion.status == .completed else {
        // A recovery the suspend took off the bus is tried again after the
        // device runs; any other failure is the endpoint's.
        guard state != .suspended else { return }
        recovering.remove(endpoint)
        return fail(.hardware(UInt32(endpoint), "an endpoint could not be recovered"), &result)
      }
      recovering.remove(endpoint)
      submitIdle()
    case .cancel:
      if case .cancelling(let cancels) = abort, cancels > 0 {
        abort = .cancelling(cancels: cancels - 1)
        abortAdvanced()
      }
    }
  }

  /// An abort goes on to the reset once nothing of the exchange is on the
  /// bus any more.
  private func abortAdvanced() {
    guard case .cancelling(let cancels) = abort, cancels == 0, receiveOnBus == 0, transmitIdle
    else { return }
    abort = .waitingToReset
    serveControl()
  }

  /// Whether the transfer was taken back before the device had it. Requests
  /// still waiting for the USB session when the device went to sleep are
  /// rejected rather than cancelled; both are put back on resume. A busy
  /// host is retried the same way: nothing was transferred.
  private func takenOffBus(_ completion: UsbRingCompletion) -> Bool {
    completion.status == .cancelled
      || (completion.status == .rejected
        && (completion.detail == UsbRingRefusal.invalid.rawValue
          || completion.detail == UsbRingRefusal.busy.rawValue))
  }

  /// Puts control and recovery requests suspend interrupted, and the
  /// transfer lanes, back on the bus once the device is running.
  private func restoreTransfers() {
    for endpoint in recovering.sorted() { send(.clearHalt(endpoint)) }
    serveControl()
    submitIdle()
  }

  /// A transfer that did not complete. A halted endpoint is recovered and
  /// its transfers put back; an endpoint that keeps failing ends the
  /// function rather than spin.
  private func troubled(
    _ endpoint: UInt8, _ completion: UsbRingCompletion, _ result: inout UsbPrinterService
  ) {
    if takenOffBus(completion) { return }
    failures[endpoint, default: 0] += 1
    guard failures[endpoint, default: 0] <= Self.failureLimit else {
      return fail(.hardware(UInt32(endpoint), "an endpoint keeps failing"), &result)
    }
    if recovering.insert(endpoint).inserted { send(.clearHalt(endpoint)) }
  }

  private func controlCompleted(_ completion: UsbRingCompletion, _ result: inout UsbPrinterService)
  {
    guard let purpose = control else { return }
    control = nil
    let ok = completion.status == .completed
    // A request the printer does not have is answered with a stall.
    let stalled = completion.status == .stalled
    switch purpose {
    case .deviceID:
      guard state == .starting else { return }
      guard ok || stalled else {
        return fail(.hardware(0, "the printer does not answer"), &result)
      }
      var answer: [UInt8] = []
      if ok {
        let count = min(Int(completion.transferred), UsbPrinterLayout.controlBytes)
        answer = region.read(offset: UInt32(UsbPrinterLayout.control), count: count) ?? []
      }
      let identity = PrinterIdentity(
        deviceID: UsbPrinterFunction.deviceID(
          answer: answer, asked: UsbPrinterLayout.controlBytes))
      self.identity = identity
      state = .running
      result.events.append(.ready(identity))
      submitIdle()
    case .portStatus:
      if takenOffBus(completion) { break }
      statusWanted = false
      if ok, completion.transferred >= 1,
        let byte = region.read(offset: UInt32(UsbPrinterLayout.control), count: 1)?.first
      {
        var status: PrinterPortStatus = []
        if byte & 1 << 5 != 0 { status.insert(.paperEmpty) }
        if byte & 1 << 4 != 0 { status.insert(.selected) }
        // The bit is set while there is no error.
        if byte & 1 << 3 == 0 { status.insert(.fault) }
        portStatus = status
        owe(.portStatus(status, .done))
      } else {
        owe(.portStatus([], stalled ? .unsupported : .failed))
      }
    case .softReset:
      guard case .resetting = abort else { return }
      if takenOffBus(completion) {
        abort = .waitingToReset
        break
      }
      // A printer without the request has nothing of the exchange left
      // either: its transfers were taken off the bus.
      guard ok || stalled else {
        return fail(.hardware(2, "the printer did not reset the channel"), &result)
      }
      // What the client put on the stream while this went on belongs to
      // the exchange given up.
      discardRequests(&result)
      owe(.restarted)
      abort = .announcing
      submitIdle()
    }
    serveControl()
  }

  // MARK: Bring-up

  /// Whether an abort is still taking the exchange off the bus: what
  /// completes meanwhile is discarded.
  private var clearing: Bool {
    switch abort {
    case nil, .announcing: return false
    case .cancelling, .waitingToReset, .resetting: return true
    }
  }

  /// Whether transfers may be put on the bus.
  private var flowing: Bool { state == .running && !clearing }

  /// Puts every idle receive lane on the bus.
  private func submitIdle() {
    guard flowing, !recovering.contains(function.bulkIn.address) else { return }
    for lane in receiveBusy.indices where !receiveBusy[lane] {
      receiveBusy[lane] = true
      receiveOnBus += 1
      send(
        .transfer(
          endpoint: function.bulkIn.address, offset: receiveOffset(lane),
          length: UInt32(receiveBytes), tag: Self.tag(.receive, lane)))
    }
  }

  private func receiveOffset(_ lane: Int) -> UInt32 {
    UInt32(UsbPrinterLayout.lanes + lane * configuration.laneBytes)
  }
  private func transmitOffset(_ lane: Int) -> UInt32 {
    UInt32(UsbPrinterLayout.lanes + (configuration.receiveLanes + lane) * configuration.laneBytes)
  }

  private func owe(_ event: PrinterEvent) { owed.append(.event(event)) }

  /// Losses not yet delivered are one report.
  private func oweLoss(_ bytes: Int) {
    guard bytes > 0 else { return }
    if owed.count > owedHead, case .event(.lost(let waiting)) = owed[owed.count - 1] {
      let sum = UInt64(waiting) + UInt64(bytes)
      owed[owed.count - 1] = .event(.lost(bytes: UInt32(min(sum, UInt64(UInt32.max)))))
    } else {
      owe(.lost(bytes: UInt32(min(bytes, Int(UInt32.max)))))
    }
  }

  // MARK: Receiving

  private func receiveCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbPrinterService
  ) {
    guard lane < receiveBusy.count, receiveBusy[lane], receiveOnBus > 0 else { return }
    receiveOnBus -= 1
    if clearing {
      // The exchange was given up: what the printer still sent of it is
      // nobody's.
      receiveBusy[lane] = false
      return abortAdvanced()
    }
    let count = min(Int(completion.transferred), receiveBytes)
    // What arrived before a transfer ended badly arrived all the same.
    if count > 0, let bytes = region.read(offset: receiveOffset(lane), count: count) {
      // The lane stays off the bus until the client has these bytes: a
      // client that does not read holds the printer off, and loses nothing.
      owed.append(.received(lane: lane, bytes: bytes, next: 0))
    } else {
      receiveBusy[lane] = false
    }
    guard completion.status == .completed else {
      if !takenOffBus(completion) { counters.receiveErrors += 1 }
      troubled(function.bulkIn.address, completion, &result)
      return
    }
    failures[function.bulkIn.address] = nil
    submitIdle()
  }

  // MARK: Transmitting

  private func transmitCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbPrinterService
  ) {
    guard lane < transmitLength.count, transmitLength[lane] > 0 else { return }
    let length = transmitLength[lane]
    transmitLength[lane] = 0
    freeTransmit.append(lane)
    let moved = min(Int(completion.transferred), length)
    counters.bytesSent += UInt64(completion.status == .completed ? length : moved)
    if clearing {
      if completion.status != .completed { counters.bytesDiscarded += UInt64(length - moved) }
      return abortAdvanced()
    }
    if completion.status == .completed {
      failures[function.bulkOut.address] = nil
    } else if takenOffBus(completion) {
      // Taken off the bus for a suspend: what did not leave goes again,
      // in the order it was taken off.
      if moved < length,
        let rest = region.read(offset: transmitOffset(lane) + UInt32(moved), count: length - moved)
      {
        resend.append(rest)
      }
    } else {
      counters.bytesDiscarded += UInt64(length - moved)
      oweLoss(length - moved)
      troubled(function.bulkOut.address, completion, &result)
    }
  }

  private var transmitIdle: Bool { freeTransmit.count == transmitLength.count }

  /// Sends what was taken from the client, when a lane is free for it.
  private func submitFilling() {
    guard flowing, !recovering.contains(function.bulkOut.address) else { return }
    func submit(_ bytes: [UInt8], lane: Int) {
      transmitLength[lane] = bytes.count
      region.write(offset: transmitOffset(lane), bytes)
      send(
        .transfer(
          endpoint: function.bulkOut.address, offset: transmitOffset(lane),
          length: UInt32(bytes.count), tag: Self.tag(.transmit, lane)))
    }
    // What came back from the bus unsent goes first, one transfer at a
    // time: transfers of one endpoint leave in the order they were queued.
    while resendHead < resend.count, let lane = freeTransmit.popLast() {
      submit(resend[resendHead], lane: lane)
      resendHead += 1
    }
    if resendHead == resend.count {
      resend.removeAll(keepingCapacity: true)
      resendHead = 0
    } else {
      return
    }
    guard !filling.isEmpty, let lane = freeTransmit.popLast() else { return }
    submit(filling, lane: lane)
    filling.removeAll(keepingCapacity: true)
  }

  /// Answers the drain the stream waits behind, once every byte before it
  /// has left.
  private func serveDrain() {
    guard let tag = draining, !clearing, filling.isEmpty, resend.isEmpty, transmitIdle else { return }
    draining = nil
    owe(.reply(tag: tag, .done))
  }

  // MARK: The stream

  private func pump(_ result: inout UsbPrinterService) {
    publish(&result)
    if case .announcing = abort {
      // Until the client has `restarted`, what it sends is of the
      // exchange it gave up.
      if owedHead == owed.count { abort = nil } else { discardRequests(&result) }
    }
    var record = RingRecord()
    while abort == nil, state == .running || state == .suspended {
      serveDrain()
      // Records are taken only while no drain is waiting, what the client
      // is owed is being taken, and there is room for their bytes.
      guard draining == nil, owed.count - owedHead < configuration.streamBacklog else { break }
      if filling.count + PrinterStreamLimits.recordBytes > configuration.laneBytes {
        submitFilling()
        guard filling.isEmpty else { break }
      }
      let step = requests.pop(into: &record)
      guard case .transferred(let notify) = step else {
        if step != .wait { fail(.hardware(0, "the stream is broken"), &result) }
        break
      }
      result.notifyClient = result.notifyClient || notify
      guard let request = PrinterRequest(record: record) else {
        counters.recordsRefused += 1
        continue
      }
      switch request {
      case .data(let bytes): filling += bytes
      case .drain(let tag): draining = tag
      }
    }
    // Everything the client had waiting goes out as one transfer.
    submitFilling()
    serveDrain()
    publish(&result)
  }

  /// Moves what the client is owed onto the stream, oldest first, and puts
  /// a lane back on the bus once its bytes are delivered.
  private func publish(_ result: inout UsbPrinterService) {
    var freed = false
    loop: while owedHead < owed.count {
      switch owed[owedHead] {
      case .event(let event):
        guard let record = event.record() else {
          owedHead += 1
          continue
        }
        guard push(record, &result) else { break loop }
        owedHead += 1
      case .received(let lane, let bytes, var next):
        while next < bytes.count {
          let end = min(bytes.count, next + PrinterStreamLimits.recordBytes)
          guard push(PrinterEvent.dataRecord(bytes[next..<end]), &result) else {
            if owedHead < owed.count {
              owed[owedHead] = .received(lane: lane, bytes: bytes, next: next)
            }
            break loop
          }
          counters.bytesReceived += UInt64(end - next)
          next = end
        }
        owedHead += 1
        receiveBusy[lane] = false
        freed = true
      }
    }
    if owedHead == owed.count {
      owed.removeAll(keepingCapacity: true)
      owedHead = 0
    } else if owedHead >= 64, owedHead * 2 >= owed.count {
      owed.removeFirst(owedHead)
      owedHead = 0
    }
    if freed { submitIdle() }
  }

  private func push(_ record: borrowing RingRecord, _ result: inout UsbPrinterService) -> Bool {
    switch events.push(record) {
    case .transferred(let notify):
      result.notifyClient = result.notifyClient || notify
      return true
    case .wait: return false
    default:
      // Nothing can be delivered any more.
      owedHead = owed.count
      fail(.hardware(0, "the stream is broken"), &result)
      return false
    }
  }
}
