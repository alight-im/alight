import BluetoothTransport
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

// The generic driver of a Bluetooth controller on USB (DeviceKit.md
// sections 6.4 and 15; Bluetooth Core 5.4, Vol 4, Part B). It holds a
// `UsbDevice` session on the controller and serves one HCI stream
// (`BluetoothTransport`): commands from the service become class requests
// on the default endpoint, its data packets go out on the bulk OUT
// endpoint, and events and data from the controller reach the service
// whole, in the order their transfers completed.
//
// Nothing here waits. Every USB request is a record on the session's ring
// and every step continues from its completion, so one loop serves the
// controller and the service: `service()` whenever either ring has news.

public struct UsbBluetoothConfiguration: Equatable, Sendable {
  /// Bulk IN transfers kept on the bus.
  public var receiveLanes = 4
  /// Bulk OUT transfers on the bus at a time.
  public var transmitLanes = 2
  /// Bytes of the transfer region each lane has, which is also the
  /// largest data packet taken from the service.
  public var laneBytes = 8192
  /// Entries of the stream's rings.
  public var streamBacklog = 256
  /// Isochronous transfers of either direction kept on the bus while
  /// voice runs.
  public var voiceLanes = 2
  /// Service intervals one voice transfer covers.
  public var voiceIntervals = 8
  public init() {}

  /// How large the session's transfer region has to be for `function`:
  /// the pipes, and the voice lanes sized for the largest packet the
  /// controller's voice settings carry.
  public func regionBytes(function: UsbBluetoothFunction) -> Int {
    let voicePacket = function.voice?.largestPacketBytes ?? 0
    let lane = 4 * voiceIntervals + voiceIntervals * voicePacket
    return UsbBluetoothLayout.lanes + (receiveLanes + transmitLanes) * laneBytes
      + 2 * voiceLanes * lane
  }
}

enum UsbBluetoothLayout {
  static let command = 0
  static let commandBytes = 512
  static let events = 1024
  static let eventBytes = 1024
  static let lanes = 4096
}

/// What the driver registers for the controller.
public struct UsbBluetoothRegistration: Equatable, Sendable {
  public let dataPacketBytes: Int
  /// The voice settings' bandwidths, smallest first; empty without voice.
  public let voiceSettings: [Int]
  public init(dataPacketBytes: Int, voiceSettings: [Int] = []) {
    self.dataPacketBytes = dataPacketBytes
    self.voiceSettings = voiceSettings
  }
}

public enum UsbBluetoothEvent: Equatable, Sendable {
  /// Packets flow.
  case ready(UsbBluetoothRegistration)
  /// The driver gave up on the controller; `service()` does nothing more.
  case failed(DriverError)
  case removed
  /// The suspended device woke itself.
  case wokeUp
}

public struct UsbBluetoothService: Sendable {
  public var events: [UsbBluetoothEvent] = []
  /// Requests were put on the USB ring while the host had declared itself
  /// idle there: tell it (`UsbDeviceEndpoint.requestsWaiting`).
  public var notifyHost = false
  /// Records were put on the stream, or taken from it, while the service
  /// had declared itself idle there.
  public var notifyClient = false
  public init() {}
}

public final class UsbBluetoothDriver {
  public enum State: Equatable, Sendable {
    case idle, running, suspended, failed, removed
  }

  /// The driver's entry for its package manifest (DeviceKit.md A.1): a
  /// generic class driver, which a vendor's driver (one that loads the
  /// controller's firmware, say) outranks. A device that is nothing but a
  /// controller is matched as a device, a controller inside a composite
  /// device by its interface. A controller asking for attention can wake
  /// the system where its configuration advertises remote wakeup.
  public static let manifestEntry = DriverManifestEntry(
    name: "UsbBluetooth", executable: "UsbBluetooth.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [
          ("usb.deviceClass", .scalar(.u64(UInt64(UsbBluetoothFunction.classCode.class)))),
          ("usb.deviceSubclass", .scalar(.u64(UInt64(UsbBluetoothFunction.classCode.subclass)))),
          ("usb.deviceProtocol", .scalar(.u64(UInt64(UsbBluetoothFunction.classCode.protocol)))),
        ], score: 400)!,
      MatchDictionary(
        forms: [
          ("usb.interfaceClass", .scalar(.u64(UInt64(UsbBluetoothFunction.classCode.class)))),
          ("usb.interfaceSubclass", .scalar(.u64(UInt64(UsbBluetoothFunction.classCode.subclass)))),
          ("usb.interfaceProtocol", .scalar(.u64(UInt64(UsbBluetoothFunction.classCode.protocol)))),
        ], score: 400)!,
    ],
    familiesOffered: [BluetoothFamily.familyName], familiesUsed: [UsbDeviceFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["bluetooth"]))

  public let function: UsbBluetoothFunction
  public let configuration: UsbBluetoothConfiguration
  public private(set) var state = State.idle
  public private(set) var counters = BluetoothTransportCounters()
  public private(set) var registration: UsbBluetoothRegistration?

  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion
  private var requests: RingEndpoint
  private var events: RingEndpoint

  // MARK: USB requests

  private enum Kind: UInt64 {
    case command = 1, events, receive, transmit, clearHalt, cancel, voiceInterface
    case voiceReceive, voiceTransmit
  }
  private static func tag(_ kind: Kind, _ index: Int = 0) -> UInt64 {
    kind.rawValue << 56 | UInt64(index)
  }
  private enum Request {
    case control(UsbSetup, length: UInt16)
    case transfer(endpoint: UInt8, offset: UInt32, length: UInt32, tag: UInt64)
    case isochronous(endpoint: UInt8, offset: UInt32, length: UInt32, packets: UInt32, table: UInt32, tag: UInt64)
    case clearHalt(UInt8)
    case cancel(UInt8)
    case setInterface(UInt8, alternate: UInt8)
  }
  /// Requests the USB ring had no room for, oldest first from `outboxHead`.
  private var outbox: [Request] = []
  private var outboxHead = 0

  // MARK: Packets to the controller

  private var assembler = BluetoothPacketAssembler()
  /// A command is on the default endpoint.
  private var commandBusy = false
  /// Whole packets taken from the service that wait for their pipe. While
  /// either waits nothing more is taken from the service.
  private var waitingCommand: [UInt8]?
  private var waitingData: [UInt8]?
  private var transmitLength: [Int]
  private var freeTransmit: [Int]
  /// What a suspend took off the bus before the controller had it, oldest
  /// first from `resendHead`.
  private var resend: [[UInt8]] = []
  private var resendHead = 0

  // MARK: Packets from the controller

  private enum Pipe: Equatable {
    case events
    case data(lane: Int)
    case voice(lane: Int)
  }
  private let receiveBytes: Int
  private let eventBytes: Int
  private var receiveBusy: [Bool]
  private var eventsBusy = false
  /// The bytes of each pipe that are not yet a whole packet.
  private var eventBytesHeld: [UInt8] = []
  private var dataBytesHeld: [UInt8] = []
  /// Endpoints being recovered from a halt.
  private var recovering: Set<UInt8> = []
  private var failures: [UInt8: Int] = [:]
  private static let failureLimit = 8

  /// What the service is owed, oldest first. A packet received keeps the
  /// transfer it ended in off the bus until it is delivered.
  private enum Owed {
    case packet(BluetoothPacketKind, bytes: [UInt8], next: Int, frees: Pipe?)
    case lost(BluetoothPacketKind)
  }
  private var owed: [Owed] = []
  private var owedHead = 0

  // MARK: Voice

  /// The settings in the order the service indexes them, smallest
  /// bandwidth first.
  private let voiceSettings: [UsbBluetoothFunction.VoiceInterface.Setting]
  /// The setting the service last asked for, zero being off.
  private var voiceAsked = 0
  /// The alternate on the bus, zero when the interface has no bandwidth.
  private var voiceAlternate: UInt8 = 0
  /// A set-interface is on the bus, bringing this alternate.
  private var voiceBusy = false
  private var voicePending: UInt8 = 0
  /// Which round of lanes the tags name: a change of setting retires the
  /// transfers of the one before, whose late completions are not the new
  /// lanes'.
  private var voiceGeneration = 0
  private var voiceReceiveBusy: [Bool]
  private var voiceTransmitBusy: [Bool]
  /// Synchronous bytes of the service's packets that wait for the pipe:
  /// whole packets in order, the stream's bytes exactly. Synchronous data
  /// has no flow control; more than fits is lost as it arrives.
  private var voiceOutHeld: [UInt8] = []
  /// Whole packets in flight on each transmit lane, by lane.
  private var voiceOutFlight: [Int]
  /// The bytes of the input pipe that are not yet a whole packet.
  private var voiceInHeld: [UInt8] = []
  /// How many bytes of outgoing voice the pipe holds at most.
  private var voiceHeldLimit: Int

  /// `client` and `region` are the driver's ends of a `UsbDevice` session
  /// that reaches the function, the region at least
  /// `configuration.regionBytes(function:)` long. `stream` is the transport's fresh
  /// ring pair, of which the driver takes the submissions and produces
  /// the completions.
  public init?(
    function: UsbBluetoothFunction,
    configuration: UsbBluetoothConfiguration = UsbBluetoothConfiguration(),
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion,
    stream: UnsafeBufferPointer<Atomic<UInt32>>
  ) {
    let packet = Int(function.dataIn.maxPacketBytes)
    let eventPacket = Int(function.events.maxPacketBytes)
    guard configuration.receiveLanes >= 1, configuration.transmitLanes >= 1,
      configuration.receiveLanes + configuration.transmitLanes <= 32,
      configuration.laneBytes >= BluetoothPacketKind.data.headerBytes,
      configuration.laneBytes <= UsbHostLimits.transferBytes, packet > 0,
      configuration.laneBytes >= packet, eventPacket > 0,
      eventPacket <= UsbBluetoothLayout.eventBytes, configuration.streamBacklog >= 1,
      configuration.voiceLanes >= 1, configuration.voiceLanes <= 4,
      configuration.voiceIntervals >= 1,
      configuration.voiceIntervals <= UsbHostLimits.isochronousPackets,
      region.count >= configuration.regionBytes(function: function),
      let requests = RingEndpoint(fresh: stream, completion: false, producer: false),
      let events = RingEndpoint(fresh: stream, completion: true, producer: true)
    else { return nil }
    self.function = function
    self.configuration = configuration
    self.client = client
    self.region = region
    self.requests = requests
    self.events = events
    // Whole packets, so that the controller never sends more than was
    // asked for.
    receiveBytes = configuration.laneBytes / packet * packet
    // One packet at a time from the interrupt endpoint: an event that
    // fills its last packet is followed by nothing that would end a longer
    // transfer, and would wait in it for the next event.
    eventBytes = eventPacket
    receiveBusy = .init(repeating: false, count: configuration.receiveLanes)
    transmitLength = .init(repeating: 0, count: configuration.transmitLanes)
    freeTransmit = Array((0..<configuration.transmitLanes).reversed())
    voiceSettings = function.voice?.settings.sorted(by: { $0.packetBytes < $1.packetBytes }) ?? []
    voiceReceiveBusy = .init(repeating: false, count: configuration.voiceLanes)
    voiceTransmitBusy = .init(repeating: false, count: configuration.voiceLanes)
    voiceOutFlight = .init(repeating: 0, count: configuration.voiceLanes)
    let largest = voiceSettings.last?.packetBytes ?? 0
    voiceHeldLimit = 4 * configuration.voiceLanes * configuration.voiceIntervals * max(1, largest)
  }

  // MARK: Entry points

  /// Puts the controller's pipes to work. The transport sends the
  /// controller nothing of its own: resetting it is the service's.
  public func start() -> UsbBluetoothService {
    var result = UsbBluetoothService()
    guard state == .idle else { return result }
    state = .running
    let registration = UsbBluetoothRegistration(
      dataPacketBytes: min(configuration.laneBytes, BluetoothPacketKind.data.largestPacketBytes),
      voiceSettings: voiceSettings.map(\.packetBytes))
    self.registration = registration
    result.events.append(.ready(registration))
    submitIdle()
    pump(&result)
    flush(&result)
    return result
  }

  /// One turn: takes what the USB host completed, moves packets both ways
  /// and publishes what the service is owed.
  public func service() -> UsbBluetoothService {
    var result = UsbBluetoothService()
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

  /// Takes the controller's transfers off the bus, as before the device
  /// is suspended. Packets the service sends meanwhile wait.
  public func suspend() -> UsbBluetoothService {
    var result = UsbBluetoothService()
    guard state == .running else { return result }
    state = .suspended
    send(.cancel(function.dataIn.address))
    send(.cancel(function.dataOut.address))
    send(.cancel(function.events.address))
    if let voice = function.voice {
      for setting in voice.settings {
        send(.cancel(setting.input.address))
        send(.cancel(setting.output.address))
      }
    }
    flush(&result)
    return result
  }

  /// Puts the transfers back after the device resumed.
  public func resume() -> UsbBluetoothService {
    var result = UsbBluetoothService()
    guard state == .suspended else { return result }
    state = .running
    submitIdle()
    pump(&result)
    flush(&result)
    return result
  }

  // MARK: Sending requests

  private func send(_ request: Request) { outbox.append(request) }

  private func flush(_ result: inout UsbBluetoothService) {
    while outboxHead < outbox.count, state != .failed, state != .removed {
      let step: RingStep
      switch outbox[outboxHead] {
      case .control(let setup, let length):
        step = client.control(
          setup, offset: UInt32(UsbBluetoothLayout.command), length: length,
          tag: Self.tag(.command))
      case .transfer(let endpoint, let offset, let length, let tag):
        step = client.transfer(endpoint: endpoint, offset: offset, length: length, tag: tag)
      case .isochronous(let endpoint, let offset, let length, let packets, let table, let tag):
        step = client.isochronous(
          endpoint: endpoint, offset: offset, length: length, packets: packets, table: table,
          tag: tag)
      case .setInterface(let interface, let alternate):
        step = client.setInterface(interface, alternate: alternate, tag: Self.tag(.voiceInterface))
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

  private func fail(_ error: DriverError, _ result: inout UsbBluetoothService) {
    guard state != .failed, state != .removed else { return }
    if error == .deviceRemoved {
      state = .removed
      result.events.append(.removed)
    } else {
      state = .failed
      result.events.append(.failed(error))
    }
    // Nothing more leaves: what the service sent and the controller did
    // not take is lost.
    var lost = (commandBusy ? 1 : 0) + (waitingCommand == nil ? 0 : 1)
    lost += (waitingData == nil ? 0 : 1) + (resend.count - resendHead)
    lost += transmitLength.count(where: { $0 > 0 })
    counters.packetsLost += UInt64(lost)
    // Voice: the stream's bytes and what is in flight on the lanes.
    var voiceLost = voiceOutFlight.reduce(0, +)
    var scan = 0
    while scan + 3 <= voiceOutHeld.count {
      let length = 3 + Int(voiceOutHeld[scan + 2])
      guard scan + length <= voiceOutHeld.count else { break }
      scan += length
      voiceLost += 1
    }
    counters.packetsLost += UInt64(voiceLost)
    voiceOutHeld.removeAll(keepingCapacity: true)
    voiceInHeld.removeAll(keepingCapacity: true)
    for lane in voiceOutFlight.indices { voiceOutFlight[lane] = 0 }
    for lane in voiceReceiveBusy.indices { voiceReceiveBusy[lane] = false }
    for lane in voiceTransmitBusy.indices { voiceTransmitBusy[lane] = false }
    voiceBusy = false
    voiceAlternate = 0
    commandBusy = false
    waitingCommand = nil
    waitingData = nil
    resend = []
    resendHead = 0
    for lane in transmitLength.indices { transmitLength[lane] = 0 }
    publish(&result)
  }

  // MARK: Completions

  private func handle(_ completion: UsbRingCompletion, _ result: inout UsbBluetoothService) {
    if completion.operation == UsbRingOperation.wokeUp.rawValue, completion.tag == 0 {
      result.events.append(.wokeUp)
      // The USB core has already brought the device back: the transfers
      // suspend took off the bus belong there again at once. Completions
      // arrive ahead of it, so every cancellation the suspend caused has
      // been accounted for when this event arrives.
      if state == .suspended {
        state = .running
        submitIdle()
      }
      return
    }
    if completion.status == .deviceRemoved { return fail(.deviceRemoved, &result) }
    guard let kind = Kind(rawValue: completion.tag >> 56) else { return }
    let index = Int(completion.tag & 0xffff_ffff)
    switch kind {
    case .command: commandCompleted(completion)
    case .events: eventsCompleted(completion, &result)
    case .receive: receiveCompleted(completion, lane: index, &result)
    case .transmit: transmitCompleted(completion, lane: index, &result)
    case .clearHalt:
      let endpoint = UInt8(truncatingIfNeeded: index)
      recovering.remove(endpoint)
      guard completion.status == .completed else {
        return fail(.hardware(UInt32(endpoint), "an endpoint could not be recovered"), &result)
      }
      if state == .running { submitIdle() }
    case .cancel: break
    case .voiceInterface: voiceInterfaceCompleted(completion, &result)
    case .voiceReceive: voiceReceiveCompleted(completion, lane: index, &result)
    case .voiceTransmit: voiceTransmitCompleted(completion, lane: index, &result)
    }
  }

  /// A transfer that did not complete. A halted endpoint is recovered and
  /// its transfers put back; an endpoint that keeps failing ends the
  /// controller rather than spin.
  private func troubled(
    _ endpoint: UInt8, _ completion: UsbRingCompletion, _ result: inout UsbBluetoothService
  ) {
    if completion.status == .cancelled { return }
    failures[endpoint, default: 0] += 1
    guard failures[endpoint, default: 0] <= Self.failureLimit else {
      return fail(.hardware(UInt32(endpoint), "an endpoint keeps failing"), &result)
    }
    if recovering.insert(endpoint).inserted { send(.clearHalt(endpoint)) }
  }

  // MARK: Commands

  private func commandCompleted(_ completion: UsbRingCompletion) {
    guard commandBusy else { return }
    commandBusy = false
    if completion.status == .completed {
      counters.commandsSent += 1
    } else {
      // The default endpoint needs no recovery; the service is told that
      // no answer is coming.
      counters.packetsLost += 1
      owed.append(.lost(.command))
    }
  }

  private func submitCommand(_ bytes: [UInt8]) {
    commandBusy = true
    region.write(offset: UInt32(UsbBluetoothLayout.command), bytes)
    let setup: UsbSetup
    switch function.commandRecipient {
    case .device: setup = UsbSetup(requestType: 0x20, request: 0, value: 0, index: 0)
    case .interface:
      setup = UsbSetup(
        requestType: 0x21, request: 0, value: 0, index: UInt16(function.interface))
    }
    send(.control(setup, length: UInt16(bytes.count)))
  }

  // MARK: Receiving

  /// Puts the event transfer and every idle receive lane on the bus.
  private func submitIdle() {
    guard state == .running else { return }
    if !eventsBusy, !recovering.contains(function.events.address) {
      eventsBusy = true
      send(
        .transfer(
          endpoint: function.events.address, offset: UInt32(UsbBluetoothLayout.events),
          length: UInt32(eventBytes), tag: Self.tag(.events)))
    }
    guard !recovering.contains(function.dataIn.address) else { return }
    for lane in receiveBusy.indices where !receiveBusy[lane] {
      receiveBusy[lane] = true
      send(
        .transfer(
          endpoint: function.dataIn.address, offset: receiveOffset(lane),
          length: UInt32(receiveBytes), tag: Self.tag(.receive, lane)))
    }
  }

  private func receiveOffset(_ lane: Int) -> UInt32 {
    UInt32(UsbBluetoothLayout.lanes + lane * configuration.laneBytes)
  }
  private func transmitOffset(_ lane: Int) -> UInt32 {
    UInt32(
      UsbBluetoothLayout.lanes + (configuration.receiveLanes + lane) * configuration.laneBytes)
  }

  /// Takes the whole packets out of what a pipe has delivered so far. A
  /// pipe is a stream of bytes: a packet ends where its header says, not
  /// where a transfer does. Returns whether the
  /// pipe has to stay off the bus until the service has what it ended.
  private func extract(
    _ kind: BluetoothPacketKind, from held: inout [UInt8], frees pipe: Pipe
  ) -> Bool {
    var start = 0
    var packets = 0
    while let length = kind.packetBytes(header: held[start...]), held.count - start >= length {
      owed.append(
        .packet(kind, bytes: Array(held[start..<start + length]), next: 0, frees: nil))
      start += length
      packets += 1
    }
    if start > 0 { held.removeFirst(start) }
    guard packets > 0, case .packet(let kind, let bytes, let next, _) = owed[owed.count - 1]
    else { return false }
    owed[owed.count - 1] = .packet(kind, bytes: bytes, next: next, frees: pipe)
    return true
  }

  private func eventsCompleted(
    _ completion: UsbRingCompletion, _ result: inout UsbBluetoothService
  ) {
    guard eventsBusy else { return }
    let count = min(Int(completion.transferred), eventBytes)
    // What arrived before a transfer ended badly arrived all the same.
    if count > 0,
      let bytes = region.read(offset: UInt32(UsbBluetoothLayout.events), count: count)
    {
      eventBytesHeld += bytes
    }
    eventsBusy = extract(.event, from: &eventBytesHeld, frees: .events)
    guard completion.status == .completed else {
      if completion.status != .cancelled {
        counters.receiveErrors += 1
        // Where the next packet begins is no longer known from this one.
        counters.bytesDiscarded += UInt64(eventBytesHeld.count)
        eventBytesHeld.removeAll(keepingCapacity: true)
      }
      troubled(function.events.address, completion, &result)
      return
    }
    failures[function.events.address] = nil
    submitIdle()
  }

  private func receiveCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbBluetoothService
  ) {
    guard lane < receiveBusy.count, receiveBusy[lane] else { return }
    let count = min(Int(completion.transferred), receiveBytes)
    if count > 0, let bytes = region.read(offset: receiveOffset(lane), count: count) {
      dataBytesHeld += bytes
    }
    receiveBusy[lane] = extract(.data, from: &dataBytesHeld, frees: .data(lane: lane))
    guard completion.status == .completed else {
      if completion.status != .cancelled {
        counters.receiveErrors += 1
        counters.bytesDiscarded += UInt64(dataBytesHeld.count)
        dataBytesHeld.removeAll(keepingCapacity: true)
      }
      troubled(function.dataIn.address, completion, &result)
      return
    }
    failures[function.dataIn.address] = nil
    submitIdle()
  }

  // MARK: Transmitting

  private func transmitCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbBluetoothService
  ) {
    guard lane < transmitLength.count, transmitLength[lane] > 0 else { return }
    let length = transmitLength[lane]
    transmitLength[lane] = 0
    freeTransmit.append(lane)
    let moved = min(Int(completion.transferred), length)
    if completion.status == .completed {
      counters.dataPacketsSent += 1
      failures[function.dataOut.address] = nil
    } else if completion.status == .cancelled {
      // Taken off the bus for a suspend: what did not leave goes again,
      // in the order it was taken off.
      if moved < length,
        let rest = region.read(offset: transmitOffset(lane) + UInt32(moved), count: length - moved)
      {
        resend.append(rest)
      } else {
        counters.dataPacketsSent += 1
      }
    } else {
      counters.packetsLost += 1
      owed.append(.lost(.data))
      troubled(function.dataOut.address, completion, &result)
    }
  }

  private func submitData(_ bytes: [UInt8], lane: Int) {
    transmitLength[lane] = bytes.count
    region.write(offset: transmitOffset(lane), bytes)
    send(
      .transfer(
        endpoint: function.dataOut.address, offset: transmitOffset(lane),
        length: UInt32(bytes.count), tag: Self.tag(.transmit, lane)))
  }

  /// Sends the packets that wait for their pipes.
  private func submitWaiting() {
    guard state == .running else { return }
    submitVoice()
    if !commandBusy, let command = waitingCommand {
      waitingCommand = nil
      submitCommand(command)
    }
    guard !recovering.contains(function.dataOut.address) else { return }
    // What came back from the bus unsent goes first.
    while resendHead < resend.count, let lane = freeTransmit.popLast() {
      submitData(resend[resendHead], lane: lane)
      resendHead += 1
    }
    guard resendHead == resend.count else { return }
    resend.removeAll(keepingCapacity: true)
    resendHead = 0
    if let data = waitingData, let lane = freeTransmit.popLast() {
      waitingData = nil
      submitData(data, lane: lane)
    }
  }


  // MARK: Voice

  /// The service chose a voice setting: zero is off, otherwise an index
  /// into the registration's settings. Refused when the controller has no
  /// voice interface or the setting is not one of them.
  public func selectVoice(setting: Int) -> DriverError? {
    guard let voice = function.voice, !voiceSettings.isEmpty else {
      return .invalidRequest("the controller has no voice")
    }
    guard setting >= 0, setting <= voiceSettings.count else {
      return .invalidRequest("not a voice setting")
    }
    _ = voice
    voiceAsked = setting
    return nil
  }

  /// The setting in force or being put on the bus, when voice is active:
  /// the one `voiceAlternate` names or the interface change will bring.
  private var voiceCurrentSetting: UsbBluetoothFunction.VoiceInterface.Setting? {
    voiceSettings.first { $0.alternate == voiceAlternate }
  }

  // The voice lanes follow the bulk lanes in the transfer region. A lane
  // is its packet table, then the frames' bytes; the stride is sized for
  // the largest packet any setting carries, so a change of setting does
  // not move them.
  private func voiceLaneBytes() -> Int {
    let packet = max(1, voiceSettings.last?.packetBytes ?? 0)
    return 4 * configuration.voiceIntervals + configuration.voiceIntervals * packet
  }
  private func voiceBase() -> Int {
    UsbBluetoothLayout.lanes + (configuration.receiveLanes + configuration.transmitLanes)
      * configuration.laneBytes
  }
  private func voiceReceiveTable(_ lane: Int) -> UInt32 {
    UInt32(voiceBase() + lane * voiceLaneBytes())
  }
  private func voiceTransmitTable(_ lane: Int) -> UInt32 {
    UInt32(voiceBase() + (configuration.voiceLanes + lane) * voiceLaneBytes())
  }
  private func voiceData(_ table: UInt32) -> UInt32 {
    table + UInt32(4 * configuration.voiceIntervals)
  }

  /// Puts the voice interface where the service asked, and the lanes of
  /// an active setting on the bus.
  private func submitVoice() {
    guard state == .running, function.voice != nil else { return }
    if !voiceBusy {
      let wanted: UInt8 = voiceAsked == 0 ? 0 : voiceSettings[voiceAsked - 1].alternate
      if wanted != voiceAlternate {
        voiceBusy = true
        voicePending = wanted
        voiceGeneration += 1
        if let voice = function.voice {
          send(.setInterface(voice.number, alternate: wanted))
        }
        // The lanes belong to the setting that is leaving: what was in
        // flight never reaches the controller. Their completions, when
        // they arrive, are of another generation and are dropped.
        var lost = 0
        for lane in voiceTransmitBusy.indices where voiceTransmitBusy[lane] {
          lost += max(1, voiceOutFlight[lane])
        }
        if lost > 0 {
          counters.packetsLost += UInt64(lost)
          for _ in 0..<lost { owed.append(.lost(.synchronous)) }
        }
        voiceInHeld.removeAll(keepingCapacity: true)
        for lane in voiceReceiveBusy.indices { voiceReceiveBusy[lane] = false }
        for lane in voiceTransmitBusy.indices {
          voiceTransmitBusy[lane] = false
          voiceOutFlight[lane] = 0
        }
        return
      }
    }
    guard let setting = voiceCurrentSetting else { return }
    for lane in voiceReceiveBusy.indices where !voiceReceiveBusy[lane] {
      voiceReceiveBusy[lane] = true
      let table = voiceReceiveTable(lane)
      let packet = Int(setting.input.maxPacketBytes)
      for frame in 0..<configuration.voiceIntervals {
        _ = region.setWord(UInt32(packet), at: table + UInt32(4 * frame))
      }
      send(
        .isochronous(
          endpoint: setting.input.address, offset: voiceData(table),
          length: UInt32(configuration.voiceIntervals * packet),
          packets: UInt32(configuration.voiceIntervals), table: table,
          tag: Self.tag(.voiceReceive, lane | voiceGeneration << 8)))
    }
    for lane in voiceTransmitBusy.indices where !voiceTransmitBusy[lane] {
      submitVoiceOut(lane, setting)
    }
  }

  /// Fills one frame per interval with whole synchronous packets, never
  /// straddling one across frames: what a frame does not take waits for
  /// the next. A lane with nothing to send carries empty frames, so the
  /// pipe never has a gap the controller would hear.
  private func submitVoiceOut(_ lane: Int, _ setting: UsbBluetoothFunction.VoiceInterface.Setting) {
    voiceTransmitBusy[lane] = true
    let table = voiceTransmitTable(lane)
    let data = voiceData(table)
    let packet = Int(setting.output.maxPacketBytes)
    var written = 0
    var frames = 0
    var whole = 0
    while frames < configuration.voiceIntervals {
      // The packets in the stream, whole: each ends where its header says.
      var count = 0
      var scan = written
      while scan < voiceOutHeld.count, scan + 3 <= voiceOutHeld.count {
        let length = 3 + Int(voiceOutHeld[scan + 2])
        guard scan + length <= voiceOutHeld.count, count + length <= packet else { break }
        count += length
        scan += length
      }
      _ = region.setWord(UInt32(count), at: table + UInt32(4 * frames))
      if count > 0 {
        let part = Array(voiceOutHeld[written..<written + count])
        _ = region.write(offset: data + UInt32(written), part)
        written += count
      }
      frames += 1
    }
    // Whole packets among the bytes in flight, for the loss report.
    var scan = 0
    while scan + 3 <= written {
      let length = 3 + Int(voiceOutHeld[scan + 2])
      guard scan + length <= written else { break }
      scan += length
      whole += 1
    }
    voiceOutFlight[lane] = whole
    if written > 0 { voiceOutHeld.removeFirst(written) }
    send(
      .isochronous(
        endpoint: setting.output.address, offset: data, length: UInt32(written),
        packets: UInt32(configuration.voiceIntervals), table: table,
        tag: Self.tag(.voiceTransmit, lane | voiceGeneration << 8)))
  }

  private func voiceInterfaceCompleted(_ completion: UsbRingCompletion, _ result: inout UsbBluetoothService) {
    guard voiceBusy else { return }
    voiceBusy = false
    guard completion.status == .completed else {
      if completion.status != .cancelled {
        return fail(.hardware(0, "the voice interface would not switch"), &result)
      }
      return
    }
    // One change is on the bus at a time: what it carried is what the
    // interface is now.
    voiceAlternate = voicePending
    submitVoice()
  }

  private func voiceReceiveCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbBluetoothService
  ) {
    guard lane >> 8 == voiceGeneration else { return }
    let lane = lane & 0xff
    guard lane < voiceReceiveBusy.count, voiceReceiveBusy[lane] else { return }
    if completion.status == .cancelled {
      voiceReceiveBusy[lane] = false
      return submitVoice()
    }
    // The pipe is a stream, as the bulk one is: packets end where their
    // headers say. Every frame's bytes are at their own place in the
    // buffer, a packet's room apart whether the frame filled it or not;
    // a frame the bus lost is a hole in the sound, not in the stream.
    guard let setting = voiceCurrentSetting else {
      voiceReceiveBusy[lane] = false
      return submitVoice()
    }
    let packet = Int(setting.input.maxPacketBytes)
    var damaged = false
    let table = voiceReceiveTable(lane)
    let data = voiceData(table)
    for frame in 0..<configuration.voiceIntervals {
      guard let word = region.word(at: table + UInt32(4 * frame)),
        let outcome = UsbRingPacket(word: word)
      else { damaged = true; break }
      switch outcome.status {
      case .completed:
        if outcome.transferred > 0,
          let bytes = region.read(
            offset: data + UInt32(frame * packet), count: min(outcome.transferred, packet))
        {
          voiceInHeld += bytes
        }
      case .cancelled: break
      default:
        // What the frame carried is not known: nothing of it enters the
        // stream, and the hole is counted.
        if outcome.transferred > 0 { damaged = true }
      }
    }
    if damaged { counters.receiveErrors += 1 }
    voiceReceiveBusy[lane] = extract(.synchronous, from: &voiceInHeld, frees: .voice(lane: lane))
    submitVoice()
  }

  private func voiceTransmitCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbBluetoothService
  ) {
    guard lane >> 8 == voiceGeneration else { return }
    let lane = lane & 0xff
    guard lane < voiceTransmitBusy.count, voiceTransmitBusy[lane] else { return }
    voiceTransmitBusy[lane] = false
    let flight = voiceOutFlight[lane]
    voiceOutFlight[lane] = 0
    switch completion.status {
    case .completed:
      counters.synchronousPacketsSent += UInt64(flight)
    default:
      // A failure, or a suspend's cancellation: these bytes never reach
      // the controller, and voice that is late is worth nothing, so they
      // are lost rather than sent after the gap. One report per packet.
      counters.packetsLost += UInt64(max(1, flight))
      for _ in 0..<max(1, flight) { owed.append(.lost(.synchronous)) }
    }
    submitVoice()
  }

  // MARK: The stream

  private func pump(_ result: inout UsbBluetoothService) {
    publish(&result)
    var record = RingRecord()
    while state == .running || state == .suspended {
      submitWaiting()
      // Records are taken only while every whole packet has gone to its
      // pipe and what the service is owed is being taken.
      guard waitingCommand == nil, waitingData == nil,
        owed.count - owedHead < configuration.streamBacklog
      else { break }
      let step = requests.pop(into: &record)
      guard case .transferred(let notify) = step else {
        if step != .wait { fail(.hardware(0, "the stream is broken"), &result) }
        break
      }
      result.notifyClient = result.notifyClient || notify
      guard let fragment = BluetoothFragment(record: record), fragment.kind != .event else {
        counters.recordsRefused += 1
        continue
      }
      switch assembler.add(fragment) {
      case .more: break
      case .refused: counters.recordsRefused += 1
      case .packet(let packet):
        switch packet.kind {
        case .command: waitingCommand = packet.bytes
        case .data:
          if packet.bytes.count <= configuration.laneBytes {
            waitingData = packet.bytes
          } else {
            // Longer than the transport said it takes.
            counters.packetsLost += 1
            owed.append(.lost(.data))
          }
        case .synchronous:
          // Synchronous data has no flow control: the pipe takes what it
          // holds and the rest is lost as it arrives. Bytes wait whole,
          // so a frame never carries part of a packet.
          if packet.bytes.count <= BluetoothPacketKind.synchronous.largestPacketBytes,
            voiceOutHeld.count + packet.bytes.count <= voiceHeldLimit
          {
            voiceOutHeld += packet.bytes
          } else {
            counters.packetsLost += 1
            owed.append(.lost(.synchronous))
          }
        case .event: break
        }
      }
    }
    publish(&result)
  }

  /// Moves what the service is owed onto the stream, oldest first, and
  /// puts a pipe back on the bus once what it delivered is taken.
  private func publish(_ result: inout UsbBluetoothService) {
    var freed = false
    loop: while owedHead < owed.count {
      switch owed[owedHead] {
      case .lost(let kind):
        guard let record = BluetoothTransportEvent.lost(kind).record() else {
          owedHead += 1
          continue
        }
        guard push(record, &result) else { break loop }
        owedHead += 1
      case .packet(let kind, let bytes, var next, let frees):
        while next < bytes.count {
          let end = min(bytes.count, next + BluetoothStreamLimits.recordBytes)
          let record = BluetoothFragment.record(
            kind: kind, bytes[next..<end], continues: end < bytes.count)
          guard push(record, &result) else {
            if owedHead < owed.count {
              owed[owedHead] = .packet(kind, bytes: bytes, next: next, frees: frees)
            }
            break loop
          }
          next = end
        }
        owedHead += 1
        switch kind {
        case .event: counters.eventsReceived += 1
        case .synchronous: counters.synchronousPacketsReceived += 1
        default: counters.dataPacketsReceived += 1
        }
        switch frees {
        case .events:
          eventsBusy = false
          freed = true
        case .data(let lane):
          receiveBusy[lane] = false
          freed = true
        case .voice(let lane):
          voiceReceiveBusy[lane] = false
          freed = true
        case nil: break
        }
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

  private func push(_ record: borrowing RingRecord, _ result: inout UsbBluetoothService) -> Bool {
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
