import SerialPort
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

// The generic CDC ACM class driver (DeviceKit.md sections 6.4 and 15). It
// holds a `UsbDevice` session on the function's two interfaces and serves
// one serial stream (`SerialPort`): bytes from the client go out on the
// bulk OUT endpoint, bytes from the device go to the client in the order
// they arrived, and line requests become the class's control requests.
//
// Byte flow does not wait. Every USB request is a record on the session's
// ring and every step continues from its completion, so one loop serves the
// device and the client: `service()` whenever either ring has news. The
// timed parts are the CP210x input-line poll and the end of a bridge's
// break hold, which have no completion of their own to be driven by: the
// process is asked for `deadlinePassed()` through `UsbSerialService.wait`,
// and the passing of one wait certifies at least its own milliseconds,
// which is what a break's length is counted down from.

public struct UsbSerialConfiguration: Equatable, Sendable {
  /// Bulk IN transfers kept on the bus.
  public var receiveLanes = 4
  /// Bulk OUT transfers on the bus at a time.
  public var transmitLanes = 2
  /// Bytes of the transfer region each lane has.
  public var laneBytes = 4096
  /// Entries of the stream's rings.
  public var streamBacklog = 256
  /// How often a CP210x is asked for its input lines. CP210x bridges have
  /// no interrupt endpoint that reports them; their `GET_MDMSTS` answer is
  /// the only evidence. The default keeps modem-line changes visible at a
  /// telephony timescale without putting a control transfer on every USB
  /// frame. The first read is part of bring-up and proves the bridge has
  /// it. Zero disables the poll, and the port then does not claim to report
  /// input signals.
  public var statusPollMilliseconds: UInt32 = 100
  public init() {}

  /// How large the session's transfer region has to be.
  public var regionBytes: Int { UsbSerialLayout.lanes + (receiveLanes + transmitLanes) * laneBytes }
}

enum UsbSerialLayout {
  static let control = 0
  static let controlBytes = 64
  static let notification = 1024
  static let notificationBytes = 1024
  static let lanes = 4096
}

/// What the driver registers for the port.
public struct UsbSerialRegistration: Equatable, Sendable {
  public let sendsBreak: Bool
  public let reportsSignals: Bool
}

public enum UsbSerialEvent: Equatable, Sendable {
  /// The function is configured and bytes flow.
  case ready(UsbSerialRegistration)
  /// The driver gave up on the function; `service()` does nothing more.
  case failed(DriverError)
  case removed
  /// The suspended device woke itself.
  case wokeUp
}

public struct UsbSerialService: Sendable {
  public var events: [UsbSerialEvent] = []
  /// Requests were put on the USB ring while the host had declared itself
  /// idle there: tell it (`UsbDeviceEndpoint.requestsWaiting`).
  public var notifyHost = false
  /// Events were put on the stream, or requests taken from it, while the
  /// client had declared itself idle there.
  public var notifyClient = false
  /// Call `deadlinePassed()` after this many milliseconds, not sooner. A
  /// later wait replaces an earlier one exactly: the replaced call never
  /// fires, so one fire always belongs to the wait last asked for. Only
  /// the CP210x input-line poll and the end of a bridge's break hold ask
  /// for time; byte flow and every other bridge's signal evidence are
  /// completion-driven.
  public var wait: UInt32?
}

public final class UsbSerialDriver {
  public enum State: Equatable, Sendable {
    case idle, starting, running, suspended, failed, removed
  }

  /// The driver's entry for its package manifest (DeviceKit.md A.1): a
  /// generic class driver matching the communication interface, which a
  /// vendor's driver (a modem's, say) outranks, and the bridge chips it
  /// knows by vendor and product: the interface's node for a chip whose
  /// requests go to the interface, the device's for the others (the
  /// driver declines such a chip's interface nodes). The serial wake
  /// event is the function resuming itself: a suspended adapter whose
  /// line speaks, or whose modem lines change, is a wake source.
  public static let manifestEntry = DriverManifestEntry(
    name: "UsbSerial", executable: "UsbSerial.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [
          ("usb.interfaceClass", .scalar(.u64(2))),
          ("usb.interfaceSubclass", .scalar(.u64(2))),
        ], score: 400)!
    ]
      + UsbSerialBridge.known.map { bridge in
        var forms: [(key: String, form: MatchForm)] = [
          ("usb.vendor", .scalar(.u64(UInt64(bridge.vendor)))),
          ("usb.product", .scalar(.u64(UInt64(bridge.product)))),
        ]
        if !bridge.ownsDevice { forms.append(("usb.interfaceClass", .scalar(.u64(0xff)))) }
        return MatchDictionary(forms: forms, score: 400)!
      },
    familiesOffered: [SerialFamily.familyName], familiesUsed: [UsbDeviceFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["serial"]))

  public private(set) var function: UsbSerialFunction
  public let configuration: UsbSerialConfiguration
  public private(set) var state = State.idle
  public private(set) var counters = SerialPortCounters()
  public private(set) var registration: UsbSerialRegistration?
  /// The line coding in effect, when the device told or took one.
  public private(set) var lineCoding: SerialLineCoding?
  public private(set) var controlLines: SerialControlLines = []
  /// The levels the device last reported.
  public private(set) var signals: SerialSignals = []

  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion
  private var requests: RingEndpoint
  private var events: RingEndpoint

  // MARK: USB requests

  private enum Kind: UInt64 {
    case control = 1, notification, receive, transmit, clearHalt, setInterface, cancel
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

  private enum Purpose: Equatable {
    case lowerLines, readCoding
    /// The HX-status probe that tells a PL2303TA from a PL2303GT.
    case probePL2303
    /// The latency-timer probe that tells an FT232B whose corrupted
    /// release number is 2.00 from the FT8U232AM that legitimately has it.
    case probeFTDI
    /// The break-register read that tells a whole CH34x from the
    /// limited-prescaler variant that has no such register.
    case probeCH34x
    /// A bridge chip's bring-up, which leaves it with this coding.
    case bringUp(SerialLineCoding)
    case setCoding(SerialLineCoding, tag: UInt32)
    case setLines(SerialControlLines, tag: UInt32)
    case sendBreak(tag: UInt32)
    /// A bridge chip's break control, turning the hold on or off. The
    /// tag is the client's when the request came from one; the end of a
    /// timed hold has none. `milliseconds` is the hold's length when
    /// turning on, 0xffff standing for the indefinite form.
    case breakControl(on: Bool, milliseconds: UInt32, tag: UInt32?)
    /// The first input-line sample of a CP210x, which proves the bridge
    /// has `GET_MDMSTS` before the port claims signal evidence.
    case probeStatus
    /// One input-line sample of a CP210x, which reports nothing itself.
    case pollStatus
  }
  /// What the control requests on the bus are for: one at a time, the
  /// next of `steps` when the one before completed.
  private var control: Purpose?
  private var steps: [UsbSerialControl] = []
  private var stepNext = 0
  /// Whether the process has been asked for the next timed deadline.
  /// The environment replaces an unfired wait with a later one exactly,
  /// so one fire always belongs to the wait last asked for.
  private var statusPollWaiting = false
  /// Certified milliseconds until the CP210x input-line poll is due. The
  /// poll's interval is certified exactly as a break hold's length is:
  /// only the passing of a wait the driver asked for moves it, so a fire
  /// belonging to a shorter wait — a break's, say — never polls early,
  /// whatever the two clocks' interleaving.
  private var pollCountdown: UInt32 = 0
  /// The deadline passed while the control pipe was occupied or the
  /// function was suspended; the next running turn starts the poll.
  private var statusPollDue = false
  /// A periodic `GET_MDMSTS` request is with the bridge.
  private var statusPollInFlight = false
  /// The bridge refused the proving read, so no input-line capability is
  /// claimed or polled for. Bytes and the line requests still work.
  private var statusPollRefused = false
  /// Whether the ring indicator was last seen up: a ring is reported when
  /// it rises.
  private var ringing = false
  /// Whether a bridge chip is holding the line in the break state. ACM
  /// times its breaks on the device and never enters this state.
  private var breaking = false
  /// Certified milliseconds of the hold still to pass before the driver
  /// ends it; nil when the hold is the indefinite form of a break of
  /// 0xffff, or no hold stands. Only the passing of a wait the driver
  /// itself asked for is certified: a fired deadline proves at least the
  /// wait's own milliseconds went by, so the hold never ends early,
  /// whatever else the process's timers do.
  private var breakCountdown: UInt32?
  /// The hold's time has passed; the end waits for a free control-pipe
  /// turn, behind the client's own requests as the poll does.
  private var breakEndDue = false
  /// The milliseconds of the wait the outstanding `deadlinePassed` will
  /// certify. The environment replaces an unfired wait with a later one
  /// exactly: the replaced call never fires, so the one fire that
  /// arrives always belongs to the wait last asked for.
  private var waitCertifies: UInt32 = 0
  /// Counts every start or restart of a break hold's countdown. A wait
  /// taken out before the countdown began certifies nothing toward it —
  /// some of its milliseconds passed before the hold started — so the
  /// wait is replaced with one the countdown owns outright.
  private var breakEpoch = 0
  /// The `breakEpoch` of the outstanding wait; meaningless when none is.
  private var waitEpoch = -1

  // MARK: Bytes

  private let receiveBytes: Int
  private var receiveBusy: [Bool]
  private var notificationBusy = false
  private var notificationBytes: [UInt8] = []
  private var transmitLength: [Int]
  private var freeTransmit: [Int]
  /// Bytes taken from the client for the next transfer.
  private var filling: [UInt8] = []
  /// Transfers a suspend took off the bus before the device had them,
  /// oldest first from `resendHead`.
  private var resend: [[UInt8]] = []
  private var resendHead = 0
  /// The request the client's later records wait behind, until every byte
  /// before it has left and it is answered.
  private var barrier: SerialRequest?
  /// Endpoints being recovered from a halt.
  private var recovering: Set<UInt8> = []
  private var failures: [UInt8: Int] = [:]
  private static let failureLimit = 8

  /// What the client is owed, oldest first: received transfers, which
  /// keep their lanes until delivered, and replies and signals.
  private enum Owed {
    case received(lane: Int, bytes: [UInt8], next: Int)
    case event(SerialEvent)
  }
  private var owed: [Owed] = []
  private var owedHead = 0

  /// `client` and `region` are the driver's ends of a `UsbDevice` session
  /// whose scope holds the function's interfaces, the region at least
  /// `configuration.regionBytes` long. `stream` is the port's fresh ring
  /// pair, of which the driver takes the requests and produces the events.
  public init?(
    function: UsbSerialFunction, configuration: UsbSerialConfiguration = UsbSerialConfiguration(),
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion,
    stream: UnsafeBufferPointer<Atomic<UInt32>>
  ) {
    let packet = Int(function.bulkIn.maxPacketBytes)
    guard configuration.receiveLanes >= 1, configuration.transmitLanes >= 1,
      configuration.receiveLanes + configuration.transmitLanes <= 32,
      configuration.laneBytes >= SerialStreamLimits.recordBytes,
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
    // Whole packets, so that the device never sends more than was asked for.
    receiveBytes = configuration.laneBytes / packet * packet
    receiveBusy = .init(repeating: false, count: configuration.receiveLanes)
    transmitLength = .init(repeating: 0, count: configuration.transmitLanes)
    freeTransmit = Array((0..<configuration.transmitLanes).reversed())
  }

  // MARK: Entry points

  /// Begins bringing the function up; `ready` follows from `service()`.
  public func start() -> UsbSerialService {
    var result = UsbSerialService()
    guard state == .idle else { return result }
    state = .starting
    // Both lines down: nothing is the port's client yet. A bridge chip is
    // also given a line, having none to tell.
    if case .pl2303(.gtOrTa) = function.dialect {
      // A release 3.00 chip under the original PL2303 identity is a GT or
      // a TA. Only the TA answers the legacy HX-status read; the byte's
      // value is not itself evidence.
      run(
        .probePL2303,
        [UsbSerialControl(requestType: 0xc0, request: 1, value: 0x8080, inputLength: 1)])
    } else if case .ftdi8u232amOrB = function.dialect {
      // An FT232B answers its latency timer even when its missing serial
      // number corrupts the release to 2.00; the original FT8U232AM does
      // not have the request. Only that answer separates the two before
      // their incompatible baud-rate encodings are used.
      run(
        .probeFTDI,
        [UsbSerialControl(requestType: 0xc0, request: 0x0a, inputLength: 1)])
    } else if case .ch34x(.unknown) = function.dialect {
      // The CH34x identities do not say whether the chip has the break
      // register. Reading that register is the evidence: the variant
      // without it stalls the read, and that same variant requires the
      // lower base clock below the fastest prescaler. The decision is
      // made before version, serial mode or any baud-rate request.
      run(
        .probeCH34x,
        [UsbSerialControl(requestType: 0xc0, request: 0x95, value: 0x0005, inputLength: 2)])
    } else if let requests = function.bringUp(UsbSerialFunction.initialCoding) {
      run(.bringUp(UsbSerialFunction.initialCoding), requests)
    } else {
      run(.lowerLines, function.lineRequests([]))
    }
    flush(&result)
    return result
  }

  /// One turn: takes what the USB host completed, moves bytes both ways
  /// and publishes what the client is owed.
  public func service() -> UsbSerialService {
    var result = UsbSerialService()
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
    serviceDeadlines(&result)
    flush(&result)
    return result
  }

  /// The CP210x input-line poll has no interrupt endpoint or transfer
  /// completion of its own to be driven by. The driver runtime calls this
  /// once when the wait last returned in `UsbSerialService.wait` has
  /// passed; the next free control-pipe turn asks the bridge for its modem
  /// status.
  public func deadlinePassed() -> UsbSerialService {
    var result = UsbSerialService()
    guard state == .running || state == .suspended else { return result }
    if statusPollWaiting {
      statusPollWaiting = false
      if pollsCP210xStatus, !statusPollDue, !statusPollInFlight {
        pollCountdown = pollCountdown > waitCertifies ? pollCountdown - waitCertifies : 0
      }
      if pollCountdown == 0 { statusPollDue = true }
      // The fired wait certifies its own milliseconds: the hold's
      // countdown comes down by exactly that, and a hold whose time has
      // certifiedly passed is ended at the next free control-pipe turn.
      if breaking, let remaining = breakCountdown {
        if remaining <= waitCertifies {
          breakCountdown = 0
          breakEndDue = true
        } else {
          breakCountdown = remaining - waitCertifies
        }
      }
    }
    // Take what the client asked before the deadline was noticed: a
    // barrier already in its ring owns the control pipe ahead of the poll.
    pump(&result)
    serviceDeadlines(&result)
    flush(&result)
    return result
  }

  /// Takes the function's transfers off the bus, as before the device is
  /// suspended. Bytes the client sends meanwhile wait.
  public func suspend() -> UsbSerialService {
    var result = UsbSerialService()
    guard state == .running else { return result }
    state = .suspended
    send(.cancel(function.bulkIn.address))
    send(.cancel(function.bulkOut.address))
    if let notification = function.notification { send(.cancel(notification.address)) }
    flush(&result)
    return result
  }

  /// Puts the transfers back after the device resumed.
  public func resume() -> UsbSerialService {
    var result = UsbSerialService()
    guard state == .suspended else { return result }
    state = .running
    submitIdle()
    pump(&result)
    serviceDeadlines(&result)
    flush(&result)
    return result
  }

  // MARK: Sending requests

  private func send(_ request: Request) { outbox.append(request) }

  private func flush(_ result: inout UsbSerialService) {
    while outboxHead < outbox.count, state != .failed, state != .removed {
      let step: RingStep
      switch outbox[outboxHead] {
      case .control(let setup, let length):
        step = client.control(
          setup, offset: UInt32(UsbSerialLayout.control), length: length, tag: Self.tag(.control))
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

  /// Puts the requests of one line change on the bus, one after another.
  private func run(_ purpose: Purpose, _ requests: [UsbSerialControl]) {
    control = purpose
    steps = requests
    stepNext = 0
    sendStep()
  }

  private func sendStep() {
    let step = steps[stepNext]
    stepNext += 1
    if !step.output.isEmpty { region.write(offset: UInt32(UsbSerialLayout.control), step.output) }
    send(
      .control(
        UsbSetup(
          requestType: step.requestType, request: step.request, value: step.value,
          index: step.index),
        length: UInt16(max(step.output.count, step.inputLength))))
  }

  private func fail(_ error: DriverError, _ result: inout UsbSerialService) {
    guard state != .failed, state != .removed else { return }
    if error == .deviceRemoved {
      state = .removed
      result.events.append(.removed)
    } else {
      state = .failed
      result.events.append(.failed(error))
    }
    // Nothing more leaves: what the client sent and the device did not
    // take is lost, and a request that waits is answered.
    counters.bytesLost += UInt64(filling.count + transmitLength.reduce(0, +))
    for index in resendHead..<resend.count { counters.bytesLost += UInt64(resend[index].count) }
    resend = []
    resendHead = 0
    filling = []
    for lane in transmitLength.indices { transmitLength[lane] = 0 }
    if let barrier {
      self.barrier = nil
      control = nil
      if let tag = Self.replyTag(barrier) { owe(.reply(tag: tag, .failed)) }
    }
    publish(&result)
  }

  private static func replyTag(_ request: SerialRequest) -> UInt32? {
    switch request {
    case .data: return nil
    case .setLineCoding(_, let tag), .setControlLines(_, let tag), .sendBreak(_, let tag),
      .drain(let tag):
      return tag
    }
  }

  // MARK: Completions

  private func handle(_ completion: UsbRingCompletion, _ result: inout UsbSerialService) {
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
    case .control: controlCompleted(completion, &result)
    case .setInterface:
      guard state == .starting else { return }
      guard completion.status == .completed else {
        return fail(.hardware(UInt32(index), "the data interface's setting was refused"), &result)
      }
      ready(&result)
    case .notification: notificationCompleted(completion, &result)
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
    }
  }

  /// A transfer that did not complete. A halted endpoint is recovered and
  /// its transfers put back; an endpoint that keeps failing ends the
  /// function rather than spin.
  private func troubled(
    _ endpoint: UInt8, _ completion: UsbRingCompletion, _ result: inout UsbSerialService
  ) {
    if completion.status == .cancelled { return }
    failures[endpoint, default: 0] += 1
    guard failures[endpoint, default: 0] <= Self.failureLimit else {
      return fail(.hardware(UInt32(endpoint), "an endpoint keeps failing"), &result)
    }
    if recovering.insert(endpoint).inserted { send(.clearHalt(endpoint)) }
  }

  private func controlCompleted(_ completion: UsbRingCompletion, _ result: inout UsbSerialService) {
    guard let purpose = control else { return }
    let ok = completion.status == .completed
    // A change of several requests ends with its last, or its first failure.
    if ok, stepNext < steps.count { return sendStep() }
    control = nil
    // A request the function does not have is answered with a stall.
    let status: SerialStatus = ok ? .done : completion.status == .stalled ? .unsupported : .failed
    switch purpose {
    case .lowerLines:
      // Functions without the line requests stall them, and still carry bytes.
      guard ok || completion.status == .stalled else {
        return fail(.hardware(0x22, "the function does not answer"), &result)
      }
      run(
        .readCoding,
        [
          UsbSerialControl(
            requestType: 0xa1, request: 0x21, index: UInt16(function.controlInterface),
            inputLength: 7)
        ])
    case .probePL2303:
      let variant: PL2303Variant
      if ok, completion.transferred == 1 {
        variant = .ta
      } else if completion.status == .stalled {
        variant = .hxn
      } else {
        return fail(.hardware(0x01, "the chip does not answer its release probe"), &result)
      }
      function = UsbSerialFunction(
        dialect: .pl2303(variant), controlInterface: function.controlInterface,
        dataInterface: function.dataInterface, dataSetting: function.dataSetting,
        notification: function.notification, bulkIn: function.bulkIn, bulkOut: function.bulkOut,
        capabilities: function.capabilities)
      guard let requests = function.bringUp(UsbSerialFunction.initialCoding) else {
        return fail(.hardware(0x01, "the chip's resolved release has no bring-up"), &result)
      }
      run(.bringUp(UsbSerialFunction.initialCoding), requests)
    case .probeFTDI:
      let dialect: UsbSerialDialect
      if ok, completion.transferred == 1 {
        dialect = .ftdi(highSpeed: false, channelled: false)
      } else if completion.status == .stalled {
        dialect = .ftdi8u232am
      } else {
        return fail(.hardware(0x0a, "the chip does not answer its release probe"), &result)
      }
      function = UsbSerialFunction(
        dialect: dialect, controlInterface: function.controlInterface,
        dataInterface: function.dataInterface, dataSetting: function.dataSetting,
        notification: function.notification, bulkIn: function.bulkIn, bulkOut: function.bulkOut,
        capabilities: function.capabilities)
      guard let requests = function.bringUp(UsbSerialFunction.initialCoding) else {
        return fail(.hardware(0x0a, "the chip's resolved release has no bring-up"), &result)
      }
      run(.bringUp(UsbSerialFunction.initialCoding), requests)
    case .probeCH34x:
      let variant: CH34xVariant
      if ok, completion.transferred == 2 {
        variant = .full
      } else if completion.status == .stalled {
        variant = .limitedPrescaler
      } else {
        return fail(.hardware(0x95, "the chip does not answer its break-register probe"), &result)
      }
      function = UsbSerialFunction(
        dialect: .ch34x(variant), controlInterface: function.controlInterface,
        dataInterface: function.dataInterface, dataSetting: function.dataSetting,
        notification: function.notification, bulkIn: function.bulkIn, bulkOut: function.bulkOut,
        capabilities: function.capabilities)
      guard let requests = function.bringUp(UsbSerialFunction.initialCoding) else {
        return fail(.hardware(0x95, "the chip's resolved variant has no bring-up"), &result)
      }
      run(.bringUp(UsbSerialFunction.initialCoding), requests)
    case .bringUp(let coding):
      guard ok else {
        return fail(
          .hardware(UInt32(steps[stepNext - 1].request), "the chip refused its bring-up"), &result)
      }
      lineCoding = coding
      if pollsCP210xStatus {
        run(.probeStatus, [function.cp210xStatusRequest()])
      } else {
        ready(&result)
      }
    case .readCoding:
      guard ok || completion.status == .stalled else {
        return fail(.hardware(0x21, "the function does not answer"), &result)
      }
      if ok, completion.transferred >= 7,
        let bytes = region.read(offset: UInt32(UsbSerialLayout.control), count: 7)
      {
        lineCoding = Self.lineCoding(bytes)
      }
      if function.dataSetting != 0 {
        send(.setInterface(function.dataInterface, alternate: function.dataSetting))
      } else {
        ready(&result)
      }
    case .setCoding(let coding, let tag):
      if ok { lineCoding = coding }
      answered(tag, status)
    case .setLines(let lines, let tag):
      if ok { controlLines = lines }
      answered(tag, status)
    case .sendBreak(let tag):
      answered(tag, status)
    case .breakControl(let on, let milliseconds, let tag):
      if ok {
        breaking = on
        if on {
          breakCountdown = milliseconds == 0xffff ? nil : UInt32(milliseconds)
          breakEndDue = false
          breakEpoch += 1
        } else {
          breakCountdown = nil
          breakEndDue = false
        }
      } else if !on, tag == nil {
        // The autonomous end of a hold was refused: whether the line is
        // still held is not known, and every later byte may be more
        // break rather than data. The function cannot be trusted.
        return fail(.hardware(0x23, "the chip does not end its break"), &result)
      }
      if let tag { answered(tag, status) }
    case .probeStatus:
      // A bridge without the modem-status request still has a serial
      // line; only the signal capability is absent. Anything but a clear
      // refusal is the function not answering.
      if completion.status == .stalled {
        statusPollRefused = true
        ready(&result)
        return
      }
      guard ok, completion.transferred == 1,
        let bytes = region.read(offset: UInt32(UsbSerialLayout.control), count: 1)
      else {
        return fail(.hardware(0x08, "the bridge does not answer its modem-status probe"), &result)
      }
      // This is the port's initial state, not a change the client missed.
      let report = function.cp210xStatus(bytes[0])
      signals = report.levels
      ringing = report.ring
      ready(&result)
    case .pollStatus:
      statusPollInFlight = false
      guard ok, completion.transferred == 1,
        let bytes = region.read(offset: UInt32(UsbSerialLayout.control), count: 1)
      else {
        return fail(.hardware(0x08, "the bridge does not answer its modem-status poll"), &result)
      }
      told(function.cp210xStatus(bytes[0]))
      serviceDeadlines(&result)
    }
  }

  /// Whether this bridge's input lines are known only by polling. CP210x
  /// answers `GET_MDMSTS` but has no endpoint that reports a change.
  private var pollsCP210xStatus: Bool {
    if case .cp210x = function.dialect {
      return configuration.statusPollMilliseconds != 0 && !statusPollRefused
    }
    return false
  }

  /// Starts a due CP210x status poll when the control pipe is free, or
  /// asks the process for the next deadline after one. Client requests own
  /// the pipe first: a poll may delay behind them, never in front of them.
  /// Runs due timed work when the control pipe is free — the CP210x
  /// input-line poll and the end of a break hold, the client's own
  /// requests ahead of either — and asks the process for the nearest
  /// deadline nothing is already waited on for. One wait is outstanding
  /// at a time; when the nearest obligation closes in behind a longer
  /// wait, the wait is replaced, which the environment's contract makes
  /// exact: the replaced timer never fires. A wait is never cut short
  /// of its certified milliseconds, so a break lasts at least what the
  /// client asked and a poll never comes early.
  private func serviceDeadlines(_ result: inout UsbSerialService) {
    if pollsCP210xStatus, state == .running, statusPollDue, !statusPollInFlight,
      control == nil, barrier == nil
    {
      statusPollDue = false
      statusPollInFlight = true
      pollCountdown = configuration.statusPollMilliseconds
      run(.pollStatus, [function.cp210xStatusRequest()])
    }
    if breakEndDue, state == .running, control == nil, barrier == nil,
      let coding = lineCoding,
      let requests = function.breakRequests(on: false, coding: coding)
    {
      breakEndDue = false
      run(.breakControl(on: false, milliseconds: 0, tag: nil), requests)
    }
    // Nothing is timed for a suspended function: the poll does not run
    // there, and a hold's end cannot reach the device; the countdown is
    // resumed with the function, which can only make a break longer.
    guard state == .running else { return }
    // The nearest obligation in milliseconds, nothing of which is
    // already due or on the pipe.
    var nearest: UInt32?
    if pollsCP210xStatus, !statusPollDue, !statusPollInFlight, pollCountdown > 0 {
      nearest = pollCountdown
    }
    // The end of the hold is timed only while no control request is on
    // the pipe; the countdown is nil until the break-on completes, so a
    // hold whose start is still on the pipe owes nothing here yet.
    if breaking, breakCountdown != nil, !breakEndDue, control == nil,
      let remaining = breakCountdown, remaining > 0
    {
      nearest = min(nearest ?? remaining, remaining)
    }
    guard let nearest else { return }
    if statusPollWaiting {
      if waitEpoch != breakEpoch {
        // The outstanding wait predates the countdown it would be
        // certifying toward: only a wait taken out since the hold began
        // proves the hold's time, so the old one is replaced whatever
        // the lengths. The poll's share of the replaced wait was never
        // certified either, which can only make it late, never early.
      } else {
        // A shorter obligation than the one waited on: the later,
        // shorter wait replaces it exactly. Never replace it with a
        // longer one; the outstanding fire recomputes everything when
        // it arrives.
        guard nearest < waitCertifies else { return }
      }
    }
    statusPollWaiting = true
    waitCertifies = nearest
    waitEpoch = breakEpoch
    result.wait = nearest
  }

  private func answered(_ tag: UInt32, _ status: SerialStatus) {
    barrier = nil
    owe(.reply(tag: tag, status))
  }

  /// The seven bytes of a line coding (PSTN 1.2, table 17); nil when they
  /// describe no line this family names.
  static func lineCoding(_ bytes: [UInt8]) -> SerialLineCoding? {
    guard bytes.count >= 7, let stop = SerialStopBits(rawValue: bytes[4]),
      let parity = SerialParity(rawValue: bytes[5])
    else { return nil }
    let coding = SerialLineCoding(
      bitsPerSecond: UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
        | UInt32(bytes[3]) << 24, dataBits: bytes[6], parity: parity, stopBits: stop)
    return coding.isValid ? coding : nil
  }

  // MARK: Bring-up

  private func ready(_ result: inout UsbSerialService) {
    state = .running
    pollCountdown = configuration.statusPollMilliseconds
    let registration = UsbSerialRegistration(
      sendsBreak: function.sendsBreak,
      reportsSignals: function.reportsSignals || pollsCP210xStatus)
    self.registration = registration
    result.events.append(.ready(registration))
    submitIdle()
    serviceDeadlines(&result)
  }

  /// Puts every idle receive lane and the notification transfer on the bus.
  private func submitIdle() {
    guard state == .running else { return }
    if let notification = function.notification, !notificationBusy,
      !recovering.contains(notification.address)
    {
      notificationBusy = true
      send(
        .transfer(
          endpoint: notification.address, offset: UInt32(UsbSerialLayout.notification),
          length: UInt32(min(Int(notification.maxPacketBytes), UsbSerialLayout.notificationBytes)),
          tag: Self.tag(.notification)))
    }
    guard !recovering.contains(function.bulkIn.address) else { return }
    for lane in receiveBusy.indices where !receiveBusy[lane] {
      receiveBusy[lane] = true
      send(
        .transfer(
          endpoint: function.bulkIn.address, offset: receiveOffset(lane),
          length: UInt32(receiveBytes), tag: Self.tag(.receive, lane)))
    }
  }

  private func receiveOffset(_ lane: Int) -> UInt32 {
    UInt32(UsbSerialLayout.lanes + lane * configuration.laneBytes)
  }
  private func transmitOffset(_ lane: Int) -> UInt32 {
    UInt32(UsbSerialLayout.lanes + (configuration.receiveLanes + lane) * configuration.laneBytes)
  }

  // MARK: Line state

  private func notificationCompleted(
    _ completion: UsbRingCompletion, _ result: inout UsbSerialService
  ) {
    notificationBusy = false
    guard let endpoint = function.notification else { return }
    guard completion.status == .completed else {
      notificationBytes = []
      troubled(endpoint.address, completion, &result)
      return
    }
    failures[endpoint.address] = nil
    let pl2303: Bool
    if case .pl2303 = function.dialect { pl2303 = true } else { pl2303 = false }
    var ch34x = false
    if case .ch34x(_) = function.dialect { ch34x = true }
    if ch34x || pl2303 {
      // Every packet is the chip's status, whole.
      let packet =
        region.read(
          offset: UInt32(UsbSerialLayout.notification),
          count: min(Int(completion.transferred), UsbSerialLayout.notificationBytes)) ?? []
      let report = ch34x ? function.ch34xStatus(packet) : function.pl2303Status(packet)
      if let report { told(report) }
      return submitIdle()
    }
    notificationBytes +=
      region.read(
        offset: UInt32(UsbSerialLayout.notification),
        count: min(Int(completion.transferred), UsbSerialLayout.notificationBytes)) ?? []
    // A notification is an eight-byte header and the data it announces,
    // and may arrive over several packets.
    while notificationBytes.count >= 8 {
      let length = Int(notificationBytes[6]) | Int(notificationBytes[7]) << 8
      guard length <= 64 else {
        notificationBytes = []
        break
      }
      guard notificationBytes.count >= 8 + length else { break }
      // SERIAL_STATE (PSTN 1.2, 6.5.4) from this function's interface.
      if notificationBytes[0] == 0xa1, notificationBytes[1] == 0x20, length >= 2,
        notificationBytes[4] == function.controlInterface, notificationBytes[5] == 0
      {
        let reported = SerialSignals(
          rawValue: (UInt32(notificationBytes[8]) | UInt32(notificationBytes[9]) << 8) & 0x7f)
        let levels = reported.intersection(.levels)
        let occurred = reported.intersection(.occurrences)
        if levels != signals || !occurred.isEmpty {
          signals = levels
          oweSignals(reported)
        }
      }
      notificationBytes.removeFirst(8 + length)
    }
    // A short packet ends a notification: what is left of a partial one
    // belongs to nothing.
    if Int(completion.transferred) < Int(endpoint.maxPacketBytes) { notificationBytes = [] }
    submitIdle()
  }

  /// What a bridge chip said of its input lines: reported when a level
  /// moved, the ring indicator rose or something occurred.
  private func told(_ report: UsbSerialFunction.LineReport) {
    var reported = report.levels.union(report.occurred)
    if report.ring, !ringing { reported.insert(.ringIndicator) }
    ringing = report.ring
    if report.levels != signals || !reported.isDisjoint(with: .occurrences) {
      signals = report.levels
      oweSignals(reported)
    }
  }

  private func owe(_ event: SerialEvent) { owed.append(.event(event)) }

  /// Signals not yet delivered are folded into one report: the newest
  /// levels, and everything that occurred.
  private func oweSignals(_ reported: SerialSignals) {
    if owed.count > owedHead, case .event(.signals(let waiting)) = owed[owed.count - 1] {
      owed[owed.count - 1] = .event(
        .signals(reported.union(waiting.intersection(.occurrences))))
    } else {
      owe(.signals(reported))
    }
  }

  // MARK: Receiving

  private func receiveCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbSerialService
  ) {
    guard lane < receiveBusy.count, receiveBusy[lane] else { return }
    let count = min(Int(completion.transferred), receiveBytes)
    // What arrived before a transfer ended badly arrived all the same.
    var bytes = count > 0 ? region.read(offset: receiveOffset(lane), count: count) ?? [] : []
    var report: UsbSerialFunction.LineReport?
    if function.usesFTDIStatusBytes { (bytes, report) = function.ftdiReceived(bytes) }
    if !bytes.isEmpty {
      // The lane stays off the bus until the client has these bytes: a
      // client that does not read holds the device off, and loses nothing.
      owed.append(.received(lane: lane, bytes: bytes, next: 0))
    } else {
      receiveBusy[lane] = false
    }
    // What the chip said of the line with these bytes follows them.
    if let report { told(report) }
    guard completion.status == .completed else {
      if completion.status != .cancelled { counters.receiveErrors += 1 }
      troubled(function.bulkIn.address, completion, &result)
      return
    }
    failures[function.bulkIn.address] = nil
    submitIdle()
  }

  // MARK: Transmitting

  private func transmitCompleted(
    _ completion: UsbRingCompletion, lane: Int, _ result: inout UsbSerialService
  ) {
    guard lane < transmitLength.count, transmitLength[lane] > 0 else { return }
    let length = transmitLength[lane]
    transmitLength[lane] = 0
    freeTransmit.append(lane)
    let moved = min(Int(completion.transferred), length)
    if completion.status == .completed {
      counters.bytesSent += UInt64(length)
      failures[function.bulkOut.address] = nil
    } else if completion.status == .cancelled {
      // Taken off the bus for a suspend: what did not leave goes again,
      // in the order it was taken off.
      counters.bytesSent += UInt64(moved)
      if moved < length,
        let rest = region.read(offset: transmitOffset(lane) + UInt32(moved), count: length - moved)
      {
        resend.append(rest)
      }
    } else {
      counters.bytesSent += UInt64(moved)
      counters.bytesLost += UInt64(length - moved)
      troubled(function.bulkOut.address, completion, &result)
    }
  }

  private var transmitIdle: Bool { freeTransmit.count == transmitLength.count }

  /// Sends what was taken from the client, when a lane is free for it.
  private func submitFilling() {
    guard state == .running, !recovering.contains(function.bulkOut.address) else { return }
    func submit(_ bytes: [UInt8], lane: Int) {
      transmitLength[lane] = bytes.count
      region.write(offset: transmitOffset(lane), bytes)
      send(
        .transfer(
          endpoint: function.bulkOut.address, offset: transmitOffset(lane),
          length: UInt32(bytes.count), tag: Self.tag(.transmit, lane)))
    }
    // What came back from the bus unsent goes first.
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

  /// Carries out the request the stream waits behind, once every byte
  /// before it has left.
  private func serveBarrier() {
    guard let barrier, control == nil, state == .running, filling.isEmpty, resend.isEmpty,
      transmitIdle
    else {
      return
    }
    switch barrier {
    case .data: self.barrier = nil
    case .drain(let tag): answered(tag, .done)
    case .setLineCoding(let coding, let tag):
      guard coding.isValid else { return answered(tag, .invalid) }
      // A line the chip cannot be set to: a rate it has no divisor for,
      // a framing it does not have.
      // The hold in force outlives the change, its countdown
      // undisturbed. An FTDI chip's break bit stands in the very word
      // the framing is written with, so the write carries it; a CH34x
      // holds in its break register, which the framing write does not
      // touch but whose hold is put back behind it to keep the
      // transmitter out of the line; CP210x and PL2303 breaks are
      // latches of their own the coding never disturbs.
      let ftdiBreak: Bool
      switch function.dialect {
      case .ftdi, .ftdi8u232am: ftdiBreak = breaking
      default: ftdiBreak = false
      }
      guard var requests = function.codingRequests(coding, breaking: ftdiBreak) else {
        return answered(tag, .unsupported)
      }
      if breaking, !ftdiBreak, case .ch34x(_) = function.dialect,
        let hold = function.breakRequests(on: true, coding: coding)
      {
        requests += hold
      }
      run(.setCoding(coding, tag: tag), requests)
    case .setControlLines(let lines, let tag):
      run(.setLines(lines, tag: tag), function.lineRequests(lines))
    case .sendBreak(let milliseconds, let tag):
      guard function.sendsBreak else { return answered(tag, .unsupported) }
      if function.dialect == .acm {
        // The device times the break itself, 0xffff holding it until a
        // break of zero.
        run(
          .sendBreak(tag: tag),
          [
            UsbSerialControl(
              requestType: 0x21, request: 0x23, value: milliseconds,
              index: UInt16(function.controlInterface))
          ])
        return
      }
      // A bridge holds the break until told to end it; the driver is
      // the timer. Zero ends a hold, 0xffff holds until that zero, any
      // other length is certified against the waits of the process's
      // own deadline call, so the line is held at least the milliseconds
      // asked for and the end is never early, however the other timed
      // work interleaves.
      guard let coding = lineCoding else { return answered(tag, .failed) }
      if milliseconds == 0 {
        // Ending what does not stand is already done. The hold's state
        // is the completion's to move: a refused end leaves it in place,
        // still timed, so the autonomous end comes for it as before.
        guard breaking else { return answered(tag, .done) }
        guard let end = function.breakRequests(on: false, coding: coding)
        else { return answered(tag, .failed) }
        run(.breakControl(on: false, milliseconds: 0, tag: tag), end)
        return
      }
      if breaking {
        // The line is already held: the hold goes on without a glitch,
        // its length the new request's from here.
        breakCountdown = milliseconds == 0xffff ? nil : UInt32(milliseconds)
        breakEndDue = false
        breakEpoch += 1
        return answered(tag, .done)
      }
      guard let hold = function.breakRequests(on: true, coding: coding)
      else { return answered(tag, .failed) }
      run(.breakControl(on: true, milliseconds: UInt32(milliseconds), tag: tag), hold)
    }
  }

  // MARK: The stream

  private func pump(_ result: inout UsbSerialService) {
    publish(&result)
    var record = RingRecord()
    while state == .running || state == .suspended {
      serveBarrier()
      // Records are taken only while no request is waiting, what the
      // client is owed is being taken, and there is room for their bytes.
      guard barrier == nil, owed.count - owedHead < configuration.streamBacklog else { break }
      if filling.count + SerialStreamLimits.recordBytes > configuration.laneBytes {
        submitFilling()
        guard filling.isEmpty else { break }
      }
      let step = requests.pop(into: &record)
      guard case .transferred(let notify) = step else {
        if step != .wait { fail(.hardware(0, "the stream is broken"), &result) }
        break
      }
      result.notifyClient = result.notifyClient || notify
      guard let request = SerialRequest(record: record) else {
        counters.recordsRefused += 1
        continue
      }
      if case .data(let bytes) = request { filling += bytes } else { barrier = request }
    }
    // Everything the client had waiting goes out as one transfer.
    submitFilling()
    serveBarrier()
    publish(&result)
  }

  /// Moves what the client is owed onto the stream, oldest first, and puts
  /// a lane back on the bus once its bytes are delivered.
  private func publish(_ result: inout UsbSerialService) {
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
          let end = min(bytes.count, next + SerialStreamLimits.recordBytes)
          guard push(SerialEvent.dataRecord(bytes[next..<end]), &result) else {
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

  private func push(_ record: borrowing RingRecord, _ result: inout UsbSerialService) -> Bool {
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
