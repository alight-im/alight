import CameraDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

// The USB video class driver (DeviceKit.md sections 6.4 and 12.5; USB
// Video Class 1.0 to 1.5): one video function over a `UsbDevice` session,
// each of its capturing streaming interfaces a `Camera` endpoint. The
// driver negotiates the stream with the function (probe and commit),
// takes the payloads off an isochronous or a bulk endpoint, puts their
// frames together in the endpoint's shared buffer and delivers only
// frames that came whole.

public struct UsbVideoConfiguration: Sendable {
  /// How many data transfers a running stream keeps on the bus.
  public var transfers = 4
  /// The longest stretch of bus time one isochronous transfer covers, in
  /// microseconds.
  public var transferMicroseconds = 1000
  /// The most bytes one bulk transfer asks for.
  public var bulkTransferBytes = 1 << 14
  /// How many events a client may leave untaken before its requests wait.
  public var streamBacklog = 32
  public init() {}
}

/// Where things are in the USB transfer region.
enum UsbVideoLayout {
  static let control = 0
  static let controlBytes = 512
  static let status = 512
  static let statusBytes = 64
  static let lanes = 1024
  static let tableBytes = 4 * UsbHostLimits.isochronousPackets
}

public enum UsbVideoEvent: Equatable, Sendable {
  /// The function is up: one camera for each of `function.streams`.
  case ready([CameraDescription])
  case failed(DriverError)
  case removed
  case wokeUp
}

public struct UsbVideoService: Sendable {
  public var events: [UsbVideoEvent] = []
  /// Requests were put on the USB ring while the host had declared itself
  /// idle there: tell it (`UsbDeviceEndpoint.requestsWaiting`).
  public var notifyHost = false
  /// Streams whose client had declared itself idle and has something to
  /// take, or room to send.
  public var notifyClients: Set<Int> = []
  /// Streams that delivered a frame: their client is woken to read it.
  public var frameReady: Set<Int> = []
  public init() {}
}

/// What one streaming interface is given: its fresh ring pair, of which
/// the driver takes the requests and produces the events, and its frame
/// buffer. The caller keeps the mappings alive.
public struct UsbVideoStreamMemory {
  public var stream: UnsafeBufferPointer<Atomic<UInt32>>
  public var header: UnsafeBufferPointer<Atomic<UInt32>>
  public var frames: UnsafeMutableRawBufferPointer
  public init(
    stream: UnsafeBufferPointer<Atomic<UInt32>>, header: UnsafeBufferPointer<Atomic<UInt32>>,
    frames: UnsafeMutableRawBufferPointer
  ) {
    self.stream = stream
    self.header = header
    self.frames = frames
  }
}

/// Microseconds between an endpoint's service intervals.
func usbVideoPeriod(_ endpoint: UsbEndpointDescription, speed: UsbSpeed) -> Int {
  let exponent = min(Int(max(1, endpoint.interval)) - 1, 15)
  return (speed == .full || speed == .low ? 1000 : 125) << exponent
}

/// How a control of the class is read and written.
private struct ControlShape {
  enum Kind { case ranged, flag, lineFrequency, exposureMode }
  let control: CameraControl
  /// On the camera terminal; else on the processing unit.
  let onCamera: Bool
  let selector: UInt8
  /// Its bit in the entity's bmControls.
  let bit: UInt32
  let size: Int
  let signed: Bool
  let kind: Kind
  /// Which signed 32-bit half of one paired class control this is; nil for
  /// a control that is the whole value.
  let pairComponent: Int?

  init(
    control: CameraControl, onCamera: Bool, selector: UInt8, bit: UInt32, size: Int,
    signed: Bool, kind: Kind, pairComponent: Int? = nil
  ) {
    self.control = control
    self.onCamera = onCamera
    self.selector = selector
    self.bit = bit
    self.size = size
    self.signed = signed
    self.kind = kind
    self.pairComponent = pairComponent
  }

  static let all: [ControlShape] = [
    .init(control: .scanningMode, onCamera: true, selector: 0x01, bit: 0, size: 1, signed: false, kind: .ranged),
    .init(control: .iris, onCamera: true, selector: 0x09, bit: 7, size: 2, signed: false, kind: .ranged),
    .init(control: .roll, onCamera: true, selector: 0x0f, bit: 13, size: 2, signed: true, kind: .ranged),
    .init(control: .hueAutomatic, onCamera: false, selector: 0x10, bit: 11, size: 1, signed: false, kind: .flag),
    .init(control: .digitalMultiplier, onCamera: false, selector: 0x0e, bit: 14, size: 2, signed: false, kind: .ranged),
    .init(control: .brightness, onCamera: false, selector: 0x02, bit: 0, size: 2, signed: true, kind: .ranged),
    .init(control: .contrast, onCamera: false, selector: 0x03, bit: 1, size: 2, signed: false, kind: .ranged),
    .init(control: .hue, onCamera: false, selector: 0x06, bit: 2, size: 2, signed: true, kind: .ranged),
    .init(control: .saturation, onCamera: false, selector: 0x07, bit: 3, size: 2, signed: false, kind: .ranged),
    .init(control: .sharpness, onCamera: false, selector: 0x08, bit: 4, size: 2, signed: false, kind: .ranged),
    .init(control: .gamma, onCamera: false, selector: 0x09, bit: 5, size: 2, signed: false, kind: .ranged),
    .init(control: .gain, onCamera: false, selector: 0x04, bit: 9, size: 2, signed: false, kind: .ranged),
    .init(control: .backlightCompensation, onCamera: false, selector: 0x01, bit: 8, size: 2, signed: false, kind: .ranged),
    .init(control: .powerLineFrequency, onCamera: false, selector: 0x05, bit: 10, size: 1, signed: false, kind: .lineFrequency),
    .init(control: .whiteBalanceTemperature, onCamera: false, selector: 0x0a, bit: 6, size: 2, signed: false, kind: .ranged),
    .init(control: .whiteBalanceAutomatic, onCamera: false, selector: 0x0b, bit: 12, size: 1, signed: false, kind: .flag),
    .init(control: .exposureAutomatic, onCamera: true, selector: 0x02, bit: 1, size: 1, signed: false, kind: .exposureMode),
    .init(control: .exposureTime, onCamera: true, selector: 0x04, bit: 3, size: 4, signed: false, kind: .ranged),
    .init(control: .focus, onCamera: true, selector: 0x06, bit: 5, size: 2, signed: false, kind: .ranged),
    .init(control: .focusAutomatic, onCamera: true, selector: 0x08, bit: 17, size: 1, signed: false, kind: .flag),
    .init(control: .zoom, onCamera: true, selector: 0x0b, bit: 9, size: 2, signed: false, kind: .ranged),
    .init(
      control: .pan, onCamera: true, selector: 0x0d, bit: 11, size: 8, signed: true,
      kind: .ranged, pairComponent: 0),
    .init(
      control: .tilt, onCamera: true, selector: 0x0d, bit: 11, size: 8, signed: true,
      kind: .ranged, pairComponent: 1),
    .init(control: .privacyShutter, onCamera: true, selector: 0x11, bit: 18, size: 1, signed: false, kind: .flag),
  ]
}

/// One control of one stream, as the device described it.
private struct Control {
  let shape: ControlShape
  let entity: UInt8
  /// False once the device would not say what the control needs.
  var alive = true
  var settable = false
  var minimum: Int32?
  var maximum: Int32?
  var step: UInt32 = 0
  var initial: Int32?
  var current: Int32?
  /// The exposure modes the camera has, as the class numbers them.
  var modes: UInt8 = 0
}

private enum Read { case info, minimum, maximum, resolution, initial, current }

private final class Stream {
  enum Pending {
    case configure(tag: UInt32)
    case start(tag: UInt32)
    case stop(tag: UInt32, close: Bool)
    case control(tag: UInt32)
    case still(tag: UInt32)
  }

  let index: Int
  let shape: UsbVideoStream
  var requests: RingEndpoint
  var events: RingEndpoint
  var buffer: CameraBufferDriver
  var controls: [Control] = []

  var state = CameraStreamState.closed
  var format: CameraStreamFormat?
  /// What a configure asked for, while the device is being asked.
  var asked: (format: CameraStreamFormat, formatIndex: UInt8, frameIndex: UInt8)?
  /// The stream parameters the device agreed to, as it gave them.
  var probe: [UInt8] = []
  var setting: UsbVideoSetting?
  /// The most bytes a frame has, and exactly so many for an uncompressed one.
  var frameBytes = 0
  var exact = false
  /// dwMaxPayloadTransferSize.
  var payloadLimit = 0
  var counters = CameraCounters()

  /// Whether the streaming interface has the class's still image
  /// trigger control, read once while the function comes up.
  var hasStill = false
  /// A trigger the device accepted whose still frame has yet to arrive.
  var stilling = false
  /// Whether the frame being put together carries the still image mark.
  var frameIsStill = false

  var pending: Pending?
  var owed: [CameraEvent] = []
  var owedHead = 0

  // While running.
  var generation: UInt16 = 0
  var slotBusy: [Bool]
  var packets = 1
  /// Bytes a packet of an isochronous transfer, or a whole bulk one, asks for.
  var payload = 0
  var failures = 0

  // Putting a frame together.
  var assembling = false
  var bad = false
  var fid: UInt8 = 0
  /// The frame identifier of the frame that last ended.
  var ended: UInt8?
  var frameTime: UInt64 = 0
  /// dwClockFrequency the stream was committed with: the units the
  /// camera stamps its payload headers in, in hertz. Zero below revision
  /// 1.1 of the class, which does not carry it.
  var clockFrequency: UInt32 = 0
  /// The presentation stamp of the frame being put together, and the
  /// source clock reading and arrival time of the first payload that
  /// carried a clock reference, all as the camera gave them.
  var pts: UInt32?
  var stc: UInt32?
  var anchorTime: UInt64 = 0
  // The payload that is arriving: whether its bytes belong to the frame
  // being put together, whether it ends the frame, how much of it came.
  var inPayload = false
  var taking = false
  var endsFrame = false
  var payloadBytes = 0

  init(
    index: Int, shape: UsbVideoStream, requests: consuming RingEndpoint,
    events: consuming RingEndpoint, buffer: CameraBufferDriver, transfers: Int
  ) {
    self.index = index
    self.shape = shape
    self.requests = requests
    self.events = events
    self.buffer = buffer
    slotBusy = .init(repeating: false, count: transfers)
    for control in ControlShape.all {
      guard let entity = control.onCamera ? shape.camera : shape.processing,
        entity.controls & 1 << control.bit != 0
      else { continue }
      controls.append(Control(shape: control, entity: entity.id))
    }
  }
}

public final class UsbVideoDriver {
  public enum State: Equatable, Sendable {
    case idle, starting, running, suspended, failed, removed
  }

  /// The driver's entry for its package manifest (DeviceKit.md A.1): a
  /// generic class driver matching the VideoControl interface, which a
  /// vendor's driver outranks. It declares no wake event.
  public static let manifestEntry = DriverManifestEntry(
    name: "UsbVideo", executable: "UsbVideo.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [
          ("usb.interfaceClass", .scalar(.u64(0x0e))),
          ("usb.interfaceSubclass", .scalar(.u64(1))),
        ], score: 400)!
    ],
    familiesOffered: [CameraFamily.familyName], familiesUsed: [UsbDeviceFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  public let function: UsbVideoFunction
  public let configuration: UsbVideoConfiguration
  public let speed: UsbSpeed
  public private(set) var state = State.idle
  /// The cameras, once the function is up: one for each stream.
  public private(set) var descriptions: [CameraDescription] = []

  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion
  private let streams: [Stream]
  private let slotBytes: Int
  private var laneBytes: Int { configuration.transfers * slotBytes }
  /// How long the stream parameters are in this revision of the class.
  private var probeBytes: Int { function.version >= 0x0150 ? 48 : function.version >= 0x0110 ? 34 : 26 }

  // MARK: USB requests

  private enum Kind: UInt64 {
    case control = 1, status, data, startInterface, stopped, idle
  }
  private static func tag(_ kind: Kind, stream: Int = 0, generation: UInt16 = 0, slot: Int = 0)
    -> UInt64
  {
    kind.rawValue << 56 | UInt64(stream) << 48 | UInt64(generation) << 32 | UInt64(slot)
  }
  private enum Request {
    case control(UsbSetup, length: UInt16)
    case transfer(endpoint: UInt8, offset: UInt32, length: UInt32, tag: UInt64)
    case isochronous(
      endpoint: UInt8, offset: UInt32, length: UInt32, packets: UInt32, table: UInt32, tag: UInt64)
    case setInterface(UInt8, alternate: UInt8, tag: UInt64)
    case cancel(UInt8, tag: UInt64)
  }
  /// Requests the USB ring had no room for, oldest first from `outboxHead`.
  private var outbox: [Request] = []
  private var outboxHead = 0

  private enum Purpose {
    case read(stream: Int, control: Int, Read)
    case probeSet(stream: Int)
    case probeGet(stream: Int)
    case commit(stream: Int)
    case setControl(stream: Int, control: Int, Int32)
    case readStillInfo(stream: Int)
    case stillProbeSet(stream: Int)
    case stillProbeGet(stream: Int)
    case stillCommit(stream: Int)
    case stillTrigger(stream: Int)
  }
  private struct Job {
    var setup: UsbSetup
    var output: [UInt8] = []
    var inputLength = 0
    var purpose: Purpose
  }
  /// Control requests wait their turn: one is on the bus at a time.
  private var jobs: [Job] = []
  private var jobsHead = 0
  private var jobOnBus: Purpose?

  private var statusBusy = false
  private var statusFailures = 0
  private static let failureLimit = 16

  // The distance from the controller's frame counter to the monotonic
  // clock: the least seen over the last two windows of completions. A
  // completion is taken no earlier than it happened, so the least is the
  // nearest to true, and windows let the two clocks drift.
  private var offsetCurrent = Int64.max
  private var offsetPrevious = Int64.max
  private var offsetSamples = 0
  private static let offsetWindow = 256
  private var now: UInt64 = 0

  /// How long a region the function needs.
  public static func regionBytes(
    function: UsbVideoFunction, speed: UsbSpeed,
    configuration: UsbVideoConfiguration = UsbVideoConfiguration()
  ) -> Int {
    UsbVideoLayout.lanes + function.streams.count * configuration.transfers
      * slotBytes(function: function, speed: speed, configuration: configuration)
  }

  private static func packets(
    _ setting: UsbVideoSetting, speed: UsbSpeed, microseconds: Int
  ) -> Int {
    let period = usbVideoPeriod(setting.endpoint, speed: speed)
    return max(1, min(microseconds / period, UsbHostLimits.isochronousPackets))
  }

  /// What one bulk transfer asks for: whole packets.
  private static func bulkBytes(
    _ endpoint: UsbEndpointDescription, configuration: UsbVideoConfiguration
  ) -> Int {
    let packet = max(1, Int(endpoint.maxPacketBytes))
    return max(1, min(configuration.bulkTransferBytes, UsbHostLimits.transferBytes) / packet) * packet
  }

  private static func slotBytes(
    function: UsbVideoFunction, speed: UsbSpeed, configuration: UsbVideoConfiguration
  ) -> Int {
    var data = 0
    for stream in function.streams {
      if let bulk = stream.bulk { data = max(data, bulkBytes(bulk, configuration: configuration)) }
      for setting in stream.settings {
        data = max(
          data,
          packets(setting, speed: speed, microseconds: configuration.transferMicroseconds)
            * usbVideoPayload(setting.endpoint))
      }
    }
    return UsbVideoLayout.tableBytes + (data + 3) & ~3
  }

  /// `client` and `region` are the driver's ends of a `UsbDevice` session
  /// whose scope holds `function.interfaces`, the region at least
  /// `regionBytes` long. `memory` has one entry for each of the function's
  /// streams, in their order.
  public init?(
    function: UsbVideoFunction, speed: UsbSpeed,
    configuration: UsbVideoConfiguration = UsbVideoConfiguration(),
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion,
    memory: [UsbVideoStreamMemory]
  ) {
    guard configuration.transfers >= 1, configuration.transferMicroseconds >= 125,
      configuration.bulkTransferBytes >= 1, configuration.streamBacklog >= 1,
      memory.count == function.streams.count, function.streams.count <= 16,
      // Every stream's transfers and requests, the status transfer and a
      // control request fit the session's limit of requests in flight.
      function.streams.count * (configuration.transfers + 2) + 2 <= UsbRingLimits.inFlight,
      region.count
        >= Self.regionBytes(function: function, speed: speed, configuration: configuration)
    else { return nil }
    var streams: [Stream] = []
    for (index, shape) in function.streams.enumerated() {
      guard
        let requests = RingEndpoint(fresh: memory[index].stream, completion: false, producer: false),
        let events = RingEndpoint(fresh: memory[index].stream, completion: true, producer: true),
        let buffer = CameraBufferDriver(header: memory[index].header, frames: memory[index].frames)
      else { return nil }
      streams.append(
        Stream(
          index: index, shape: shape, requests: requests, events: events, buffer: buffer,
          transfers: configuration.transfers))
    }
    self.function = function
    self.speed = speed
    self.configuration = configuration
    self.client = client
    self.region = region
    self.streams = streams
    slotBytes = Self.slotBytes(function: function, speed: speed, configuration: configuration)
  }

  // MARK: Entry points

  /// Begins bringing the function up: reads what its controls can do.
  /// `ready` follows from `service`.
  public func start() -> UsbVideoService {
    var result = UsbVideoService()
    guard state == .idle else { return result }
    state = .starting
    for stream in streams {
      for (slot, control) in stream.controls.enumerated() {
        // A paired control is one class control: its first half's exchange
        // reads both halves.
        guard (control.shape.pairComponent ?? 0) == 0 else { continue }
        var reads: [Read] = [.info]
        switch control.shape.kind {
        case .ranged: reads += [.minimum, .maximum, .resolution, .initial, .current]
        case .flag, .lineFrequency: reads += [.initial, .current]
        case .exposureMode: reads += [.resolution, .initial, .current]
        }
        for read in reads { enqueue(readJob(stream, slot, read)) }
      }
      // Whether the streaming interface takes still image triggers.
      enqueue(
        Job(
          setup: streaming(0x86, 5, stream), inputLength: 1,
          purpose: .readStillInfo(stream: stream.index)))
    }
    pumpControl(&result)
    flush(&result)
    return result
  }

  /// One turn: takes what the USB host completed, puts frames together
  /// and answers the clients. `now` is the monotonic clock, in nanoseconds.
  public func service(now: UInt64) -> UsbVideoService {
    var result = UsbVideoService()
    guard state != .idle else { return result }
    self.now = now
    while state != .failed, state != .removed {
      let (completion, step) = client.next()
      guard let completion else {
        if step != .wait { fail(.hardware(0, "the USB host's ring is broken"), &result) }
        break
      }
      handle(completion, &result)
    }
    if state == .running {
      for stream in streams { takeRequests(stream, &result) }
    }
    pumpControl(&result)
    for stream in streams { publish(stream, &result) }
    flush(&result)
    return result
  }

  /// Takes the function's transfers off the bus, as before the device is
  /// suspended. Streams stand still meanwhile and requests wait.
  public func suspend() -> UsbVideoService {
    var result = UsbVideoService()
    guard state == .running else { return result }
    state = .suspended
    for stream in streams where stream.state == .running {
      if let endpoint = dataEndpoint(stream) { send(.cancel(endpoint.address, tag: Self.tag(.idle))) }
    }
    if let status = function.status { send(.cancel(status.address, tag: Self.tag(.idle))) }
    flush(&result)
    return result
  }

  /// Puts the transfers back after the device resumed.
  public func resume() -> UsbVideoService {
    var result = UsbVideoService()
    guard state == .suspended else { return result }
    state = .running
    listen()
    for stream in streams where stream.state == .running {
      // What was on its way when the bus stopped is not a whole frame.
      interrupt(stream)
      fill(stream)
    }
    flush(&result)
    return result
  }

  /// The camera of stream `index` as it stands.
  public func cameraState(_ index: Int) -> CameraState? {
    guard streams.indices.contains(index) else { return nil }
    let stream = streams[index]
    var controls: [CameraControl: Int32] = [:]
    if descriptions.indices.contains(index) {
      for control in stream.controls where control.alive {
        if let current = control.current { controls[control.shape.control] = current }
      }
    }
    return CameraState(
      stream: stream.state, format: stream.format, controls: controls, counters: stream.counters)
  }

  // MARK: Sending requests

  private func send(_ request: Request) { outbox.append(request) }

  private func flush(_ result: inout UsbVideoService) {
    while outboxHead < outbox.count, state != .failed, state != .removed {
      let step: RingStep
      switch outbox[outboxHead] {
      case .control(let setup, let length):
        step = client.control(
          setup, offset: UInt32(UsbVideoLayout.control), length: length, tag: Self.tag(.control))
      case .transfer(let endpoint, let offset, let length, let tag):
        step = client.transfer(endpoint: endpoint, offset: offset, length: length, tag: tag)
      case .isochronous(let endpoint, let offset, let length, let packets, let table, let tag):
        step = client.isochronous(
          endpoint: endpoint, offset: offset, length: length, packets: packets, table: table,
          tag: tag)
      case .setInterface(let interface, let alternate, let tag):
        step = client.setInterface(interface, alternate: alternate, tag: tag)
      case .cancel(let endpoint, let tag):
        step = client.cancel(endpoint: endpoint, tag: tag)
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

  // MARK: Control requests

  /// A request to a terminal or unit of the VideoControl interface.
  private func entity(_ request: UInt8, _ selector: UInt8, _ entity: UInt8) -> UsbSetup {
    UsbSetup(
      requestType: request & 0x80 != 0 ? 0xa1 : 0x21, request: request,
      value: UInt16(selector) << 8,
      index: UInt16(entity) << 8 | UInt16(function.controlInterface))
  }
  /// A request to a VideoStreaming interface: 1 the probe control, 2 commit.
  private func streaming(_ request: UInt8, _ selector: UInt8, _ stream: Stream) -> UsbSetup {
    UsbSetup(
      requestType: request & 0x80 != 0 ? 0xa1 : 0x21, request: request,
      value: UInt16(selector) << 8, index: UInt16(stream.shape.interface))
  }

  private func readJob(_ stream: Stream, _ slot: Int, _ read: Read) -> Job {
    let control = stream.controls[slot]
    let request: UInt8
    switch read {
    case .info: request = 0x86
    case .minimum: request = 0x82
    case .maximum: request = 0x83
    case .resolution: request = 0x84
    case .initial: request = 0x87
    case .current: request = 0x81
    }
    return Job(
      setup: entity(request, control.shape.selector, control.entity),
      inputLength: read == .info ? 1 : control.shape.size,
      purpose: .read(stream: stream.index, control: slot, read))
  }

  private func enqueue(_ job: Job) { jobs.append(job) }

  private func pumpControl(_ result: inout UsbVideoService) {
    guard state == .starting || state == .running else { return }
    if jobOnBus == nil, jobsHead < jobs.count {
      let job = jobs[jobsHead]
      jobsHead += 1
      if jobsHead == jobs.count {
        jobs.removeAll(keepingCapacity: true)
        jobsHead = 0
      }
      jobOnBus = job.purpose
      if !job.output.isEmpty { _ = region.write(offset: UInt32(UsbVideoLayout.control), job.output) }
      send(.control(job.setup, length: UInt16(max(job.output.count, job.inputLength))))
    }
    if jobOnBus == nil, state == .starting { ready(&result) }
  }

  /// A control's value as the wire carries it, in the family's terms.
  private func decode(_ shape: ControlShape, _ bytes: [UInt8]) -> Int32 {
    let width = shape.pairComponent == nil ? shape.size : 4
    let start = (shape.pairComponent ?? 0) * 4
    var raw: UInt32 = 0
    for index in 0..<width { raw |= UInt32(bytes[start + index]) << (8 * UInt32(index)) }
    switch shape.kind {
    case .flag: return raw != 0 ? 1 : 0
    // Automatic, or with the iris left to the person.
    case .exposureMode: return raw == 2 || raw == 8 ? 1 : 0
    case .ranged, .lineFrequency:
      if shape.signed {
        switch width {
        case 1: return Int32(Int8(truncatingIfNeeded: raw))
        case 2: return Int32(Int16(truncatingIfNeeded: raw))
        default: return Int32(bitPattern: raw)
        }
      }
      return raw > UInt32(Int32.max) ? Int32.max : Int32(raw)
    }
  }

  private func encode(_ control: Control, _ value: Int32) -> [UInt8] {
    var raw = UInt32(bitPattern: value)
    if control.shape.kind == .exposureMode {
      raw = value != 0 ? (control.modes & 8 != 0 ? 8 : 2) : (control.modes & 1 != 0 ? 1 : 4)
    }
    return (0..<control.shape.size).map { UInt8(truncatingIfNeeded: raw >> (8 * UInt32($0))) }
  }

  /// Pan and tilt are one eight-byte class control. Setting either half
  /// carries the other as it stands, never zeroed or invented.
  private func encodePaired(_ control: Control, _ value: Int32, other: Int32) -> [UInt8] {
    let first = control.shape.pairComponent == 0 ? value : other
    let second = control.shape.pairComponent == 0 ? other : value
    var bytes = [UInt8](repeating: 0, count: control.shape.size)
    for (component, componentValue) in [first, second].enumerated() {
      let raw = UInt32(bitPattern: componentValue)
      for byte in 0..<4 {
        bytes[component * 4 + byte] = UInt8(truncatingIfNeeded: raw >> (8 * UInt32(byte)))
      }
    }
    return bytes
  }

  private func controlCompleted(_ completion: UsbRingCompletion, _ result: inout UsbVideoService) {
    guard let purpose = jobOnBus else { return }
    jobOnBus = nil
    let ok = completion.status == .completed
    let count = ok ? min(Int(completion.transferred), UsbVideoLayout.controlBytes) : 0
    let bytes = region.read(offset: UInt32(UsbVideoLayout.control), count: count) ?? []
    func word(_ at: Int) -> UInt32 {
      UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
        | UInt32(bytes[at + 3]) << 24
    }
    switch purpose {
    case .read(let index, let slot, let read):
      let stream = streams[index]
      guard stream.controls[slot].alive else { break }
      let asked = stream.controls[slot]
      var positions = [slot]
      if asked.shape.pairComponent != nil {
        positions += stream.controls.indices.filter {
          $0 != slot && stream.controls[$0].entity == asked.entity
            && stream.controls[$0].shape.selector == asked.shape.selector
            && stream.controls[$0].shape.pairComponent != nil
        }
      }
      // One answer describes both halves of a paired class control.
      for position in positions {
        var control = stream.controls[position]
        let shape = control.shape
        let got = bytes.count >= (read == .info ? 1 : shape.size)
        switch read {
        case .info:
          // Bit 0: the control can be read; bit 1: it can be set.
          if got, bytes[0] & 1 != 0 {
            control.settable = bytes[0] & 2 != 0 && shape.control != .privacyShutter
          } else {
            control.alive = false
          }
        case .minimum: if got { control.minimum = decode(shape, bytes) } else { control.alive = false }
        case .maximum: if got { control.maximum = decode(shape, bytes) } else { control.alive = false }
        case .resolution:
          // A control that will not say its step, or its first value, is
          // still a control.
          guard got else { break }
          if shape.kind == .exposureMode {
            control.modes = bytes[0]
          } else {
            control.step = UInt32(max(0, decode(shape, bytes)))
          }
        case .initial: if got { control.initial = decode(shape, bytes) }
        case .current:
          guard got else {
            if state == .starting { control.alive = false }
            break
          }
          let value = decode(shape, bytes)
          if state != .starting, control.current != value {
            stream.owed.append(.control(shape.control, value))
          }
          control.current = value
        }
        stream.controls[position] = control
      }
    case .probeSet(let index):
      let stream = streams[index]
      guard case .configure(let tag)? = stream.pending else { break }
      if ok {
        enqueue(
          Job(
            setup: streaming(0x81, 1, stream), inputLength: probeBytes,
            purpose: .probeGet(stream: index)))
      } else {
        stream.pending = nil
        stream.asked = nil
        // A function that has no such stream answers with a stall.
        stream.owed.append(
          .reply(tag: tag, completion.status == .stalled ? .unsupported : .failed, value: 0))
      }
    case .probeGet(let index):
      let stream = streams[index]
      guard case .configure(let tag)? = stream.pending, let asked = stream.asked else { break }
      stream.pending = nil
      stream.asked = nil
      guard ok, bytes.count >= 26 else {
        stream.owed.append(.reply(tag: tag, .failed, value: 0))
        break
      }
      stream.owed.append(.reply(tag: tag, agree(stream, asked, bytes, word(4), word(18), word(22)), value: Int32(truncatingIfNeeded: stream.format?.interval ?? 0)))
    case .commit(let index):
      let stream = streams[index]
      guard case .start(let tag)? = stream.pending else { break }
      guard ok else {
        stream.pending = nil
        stream.owed.append(.reply(tag: tag, .failed, value: 0))
        break
      }
      stream.generation &+= 1
      if let setting = stream.setting {
        send(
          .setInterface(
            stream.shape.interface, alternate: setting.alternate,
            tag: Self.tag(.startInterface, stream: index, generation: stream.generation)))
      } else {
        run(stream, tag: tag)
      }
    case .setControl(let index, let slot, let value):
      let stream = streams[index]
      guard case .control(let tag)? = stream.pending else { break }
      stream.pending = nil
      let control = stream.controls[slot]
      if ok {
        // Every stream the entity serves sees the control move.
        for other in streams {
          for position in other.controls.indices
          where other.controls[position].entity == control.entity
            && other.controls[position].shape.control == control.shape.control
            && other.controls[position].alive
          {
            if other !== stream, other.controls[position].current != value {
              other.owed.append(.control(control.shape.control, value))
            }
            other.controls[position].current = value
          }
        }
        stream.owed.append(.reply(tag: tag, .done, value: value))
      } else {
        // A camera stalls a control it holds itself for the moment, as
        // the exposure time while its exposure is automatic.
        stream.owed.append(
          .reply(
            tag: tag, completion.status == .stalled ? .invalid : .failed,
            value: control.current ?? 0))
      }
    case .readStillInfo(let index):
      // Bit 1 of the information byte: the trigger can be set, which is
      // the whole of still capture. A stall means no such control.
      streams[index].hasStill = ok && !bytes.isEmpty && bytes[0] & 2 != 0
    case .stillProbeSet(let index):
      guard case .still? = streams[index].pending else { break }
      if ok {
        enqueue(
          Job(
            setup: streaming(0x81, 3, streams[index]), inputLength: 11,
            purpose: .stillProbeGet(stream: index)))
      } else {
        stillRefused(index, completion.status == .stalled ? .unsupported : .failed)
      }
    case .stillProbeGet(let index):
      let stream = streams[index]
      guard case .still? = stream.pending else { break }
      // The still the device agreed to is the stream's own format and
      // frame, or there is no capture.
      guard ok, bytes.count >= 11, bytes[0] == stream.probe[2], bytes[1] == stream.probe[3]
      else {
        stillRefused(index, .failed)
        break
      }
      enqueue(
        Job(
          setup: streaming(0x01, 4, stream), output: Array(bytes.prefix(11)),
          purpose: .stillCommit(stream: index)))
    case .stillCommit(let index):
      guard case .still? = streams[index].pending else { break }
      if ok {
        // 1: transmit one still image.
        enqueue(
          Job(
            setup: streaming(0x01, 5, streams[index]), output: [1],
            purpose: .stillTrigger(stream: index)))
      } else {
        stillRefused(index, .failed)
      }
    case .stillTrigger(let index):
      let stream = streams[index]
      guard case .still? = stream.pending else { break }
      if ok {
        // The still comes as a marked frame of the running stream.
        stream.stilling = true
      } else {
        stillRefused(index, .failed)
      }
    }
  }

  /// Answers a capture its device would not carry out or answer.
  private func stillRefused(_ index: Int, _ status: CameraStatus) {
    let stream = streams[index]
    guard case .still(let tag)? = stream.pending else { return }
    stream.pending = nil
    stream.stilling = false
    stream.owed.append(.still(tag: tag, status, frame: 0))
  }

  /// Takes the stream parameters the device answered a probe with. The
  /// stream is configured when they are what was asked for and fit the
  /// stream's endpoint and buffer.
  private func agree(
    _ stream: Stream, _ asked: (format: CameraStreamFormat, formatIndex: UInt8, frameIndex: UInt8),
    _ bytes: [UInt8], _ interval: UInt32, _ frameSize: UInt32, _ payloadSize: UInt32
  ) -> CameraStatus {
    guard bytes[2] == asked.formatIndex, bytes[3] == asked.frameIndex,
      let format = stream.shape.formats.first(where: { $0.index == asked.formatIndex }),
      let frame = format.frames.first(where: { $0.index == asked.frameIndex }),
      // The device may move the interval to one it has.
      frame.intervals.contains(interval), payloadSize > 2
    else { return .unsupported }
    let exact = format.pixel.frameBytes(width: frame.width, height: frame.height)
    let frameBytes = exact ?? Int(min(frameSize, UInt32(Int32.max)))
    // A buffer of fewer than two frames has no frame a client can read
    // while the next one is written.
    guard frameBytes > 0, stream.buffer.slots(of: frameBytes) >= 2 else { return .invalid }
    var setting: UsbVideoSetting?
    if stream.shape.bulk == nil {
      guard
        let fits = stream.shape.settings.first(where: {
          usbVideoPayload($0.endpoint) >= Int(payloadSize)
        })
      else { return .unsupported }
      setting = fits
    }
    stream.setting = setting
    stream.probe = Array(bytes.prefix(probeBytes))
    // dwClockFrequency, a revision 1.1 field.
    stream.clockFrequency =
      bytes.count >= 30
      ? UInt32(bytes[26]) | UInt32(bytes[27]) << 8 | UInt32(bytes[28]) << 16
        | UInt32(bytes[29]) << 24
      : 0
    stream.frameBytes = frameBytes
    stream.exact = exact != nil
    stream.payloadLimit = Int(min(payloadSize, UInt32(Int32.max)))
    var agreed = asked.format
    agreed.interval = interval
    stream.format = agreed
    stream.state = .stopped
    stream.buffer.configure(frameBytes: frameBytes)
    stream.buffer.setState(.stopped)
    return .done
  }

  // MARK: Bring-up

  private func ready(_ result: inout UsbVideoService) {
    state = .running
    descriptions = streams.map { stream in
      var controls: [CameraControlDescription] = []
      for slot in stream.controls.indices {
        var control = stream.controls[slot]
        guard control.alive, let current = control.current else {
          stream.controls[slot].alive = false
          continue
        }
        switch control.shape.kind {
        case .ranged: break
        case .flag:
          control.minimum = 0
          control.maximum = 1
          control.step = 1
        case .lineFrequency:
          control.minimum = 0
          control.maximum = function.version >= 0x0150 ? 3 : 2
          control.step = 1
        case .exposureMode:
          control.minimum = 0
          control.maximum = 1
          control.step = 1
          // Setting it takes a mode of each kind to choose between.
          control.settable = control.settable && control.modes & 0x0a != 0 && control.modes & 0x05 != 0
        }
        guard let minimum = control.minimum, let maximum = control.maximum, minimum <= maximum else {
          stream.controls[slot].alive = false
          continue
        }
        stream.controls[slot] = control
        controls.append(
          CameraControlDescription(
            control: control.shape.control, minimum: minimum, maximum: maximum, step: control.step,
            initial: control.initial ?? current, settable: control.settable))
      }
      var modes: [CameraModeDescription] = []
      for format in stream.shape.formats {
        for frame in format.frames {
          modes.append(
            CameraModeDescription(
              pixel: format.pixel, width: frame.width, height: frame.height,
              intervals: frame.intervals))
        }
      }
      return CameraDescription(
        modes: modes, controls: controls,
        hasButton: stream.shape.hasButton && function.status != nil,
        hasStillCapture: stream.hasStill)
    }
    result.events.append(.ready(descriptions))
    listen()
  }

  /// Keeps one transfer waiting on the status endpoint.
  private func listen() {
    guard state == .running, let status = function.status, !statusBusy,
      statusFailures < Self.failureLimit
    else { return }
    statusBusy = true
    send(
      .transfer(
        endpoint: status.address, offset: UInt32(UsbVideoLayout.status),
        length: UInt32(min(Int(status.maxPacketBytes), UsbVideoLayout.statusBytes)),
        tag: Self.tag(.status)))
  }

  /// The function says a control changed or its button moved (USB Video
  /// Class 1.5, section 2.4.2.2).
  private func statusCompleted(_ completion: UsbRingCompletion) {
    statusBusy = false
    guard completion.status == .completed else {
      // An endpoint that only fails is left alone: the controls still
      // answer when asked.
      if completion.status != .cancelled { statusFailures += 1 }
      if state == .running, completion.status != .cancelled { listen() }
      return
    }
    statusFailures = 0
    let count = min(Int(completion.transferred), UsbVideoLayout.statusBytes)
    let bytes = region.read(offset: UInt32(UsbVideoLayout.status), count: count) ?? []
    if bytes.count >= 5, bytes[0] & 0x0f == 1, bytes[2] == 0, bytes[4] == 0 {
      // A VideoControl entity's control has a new value: read it.
      for stream in streams {
        for slot in stream.controls.indices
        where stream.controls[slot].alive && stream.controls[slot].entity == bytes[1]
          && stream.controls[slot].shape.selector == bytes[3]
          && (stream.controls[slot].shape.pairComponent ?? 0) == 0
        {
          enqueue(readJob(stream, slot, .current))
        }
      }
    } else if bytes.count >= 4, bytes[0] & 0x0f == 2, bytes[2] == 0 {
      // A VideoStreaming interface's button.
      if let stream = streams.first(where: { $0.shape.interface == bytes[1] }),
        stream.shape.hasButton
      {
        stream.owed.append(.button(bytes[3] != 0))
      }
    }
    listen()
  }

  // MARK: Completions

  private func handle(_ completion: UsbRingCompletion, _ result: inout UsbVideoService) {
    if completion.operation == UsbRingOperation.wokeUp.rawValue, completion.tag == 0 {
      result.events.append(.wokeUp)
      return
    }
    if completion.status == .deviceRemoved { return fail(.deviceRemoved, &result) }
    guard let kind = Kind(rawValue: completion.tag >> 56) else { return }
    let index = Int(completion.tag >> 48 & 0xff)
    let generation = UInt16(truncatingIfNeeded: completion.tag >> 32)
    let slot = Int(completion.tag & 0xffff_ffff)
    switch kind {
    case .control: controlCompleted(completion, &result)
    case .status: statusCompleted(completion)
    case .idle: break
    case .data, .startInterface, .stopped:
      guard streams.indices.contains(index) else { return }
      let stream = streams[index]
      // What a stream left on the bus when it stopped is not its
      // business once it runs again.
      guard generation == stream.generation else { return }
      switch kind {
      case .data: dataCompleted(stream, slot, completion, &result)
      case .startInterface: startInterfaceCompleted(stream, completion)
      default: stopCompleted(stream, completion)
      }
    }
  }

  /// The monotonic time at which the controller's frame counter stood at
  /// `microframe`.
  private func timestamp(_ microframe: UInt64) -> UInt64 {
    let bus = Int64(truncatingIfNeeded: microframe &* 125_000)
    offsetCurrent = min(offsetCurrent, Int64(truncatingIfNeeded: now) &- bus)
    offsetSamples += 1
    let offset = min(offsetCurrent, offsetPrevious)
    if offsetSamples >= Self.offsetWindow {
      offsetPrevious = offsetCurrent
      offsetCurrent = .max
      offsetSamples = 0
    }
    return UInt64(truncatingIfNeeded: bus &+ offset)
  }

  // MARK: Streams

  private func table(_ stream: Stream, _ slot: Int) -> Int {
    UsbVideoLayout.lanes + stream.index * laneBytes + slot * slotBytes
  }

  /// The endpoint a configured stream's payloads come from.
  private func dataEndpoint(_ stream: Stream) -> UsbEndpointDescription? {
    stream.shape.bulk ?? stream.setting?.endpoint
  }

  private func takeRequests(_ stream: Stream, _ result: inout UsbVideoService) {
    var record = RingRecord()
    while stream.pending == nil, stream.owed.count - stream.owedHead < configuration.streamBacklog,
      state == .running
    {
      let step = stream.requests.pop(into: &record)
      guard case .transferred(let notify) = step else {
        if step != .wait { fail(.hardware(0, "a stream is broken"), &result) }
        return
      }
      if notify { result.notifyClients.insert(stream.index) }
      guard let request = CameraRequest(record: record) else {
        stream.counters.recordsRefused += 1
        continue
      }
      take(request, stream)
    }
  }

  private func take(_ request: CameraRequest, _ stream: Stream) {
    func reply(_ status: CameraStatus, value: Int32 = 0) {
      stream.owed.append(.reply(tag: request.tag, status, value: value))
    }
    switch request {
    case .configure(let asked, let tag):
      guard stream.state != .running else { return reply(.invalid) }
      // The stream has no format until the device agrees to this one.
      close(stream)
      var found: (UInt8, UInt8)?
      for format in stream.shape.formats where format.pixel == asked.pixel {
        if let frame = format.frames.first(where: {
          $0.width == asked.width && $0.height == asked.height
            && $0.intervals.contains(asked.interval)
        }) {
          found = (format.index, frame.index)
          break
        }
      }
      guard let (formatIndex, frameIndex) = found else { return reply(.unsupported) }
      stream.pending = .configure(tag: tag)
      stream.asked = (asked, formatIndex, frameIndex)
      // bmHint: the frame interval is the one to keep.
      var probe = [UInt8](repeating: 0, count: probeBytes)
      probe[0] = 1
      probe[2] = formatIndex
      probe[3] = frameIndex
      for byte in 0..<4 { probe[4 + byte] = UInt8(truncatingIfNeeded: asked.interval >> (8 * UInt32(byte))) }
      enqueue(
        Job(setup: streaming(0x01, 1, stream), output: probe, purpose: .probeSet(stream: stream.index)))
    case .start(let tag):
      guard stream.state == .stopped else { return reply(.invalid) }
      stream.pending = .start(tag: tag)
      enqueue(
        Job(
          setup: streaming(0x01, 2, stream), output: stream.probe,
          purpose: .commit(stream: stream.index)))
    case .stop(let tag):
      switch stream.state {
      case .closed: reply(.invalid)
      case .stopped: reply(.done)
      case .running: stop(stream, .stop(tag: tag, close: false))
      }
    case .close(let tag):
      if stream.state == .running {
        stop(stream, .stop(tag: tag, close: true))
      } else {
        close(stream)
        reply(.done)
      }
    case .captureStill(let tag):
      func answer(_ status: CameraStatus) {
        stream.owed.append(.still(tag: tag, status, frame: 0))
      }
      guard stream.hasStill else { return answer(.unsupported) }
      // The still travels in the video stream (the class's method 2),
      // so there is no capture while the stream does not run.
      guard stream.state == .running else { return answer(.invalid) }
      stream.pending = .still(tag: tag)
      // The still has the stream's own format and frame: its first two
      // bytes are the indexes the video negotiation committed. The rest
      // is the most the still may move, as the stream agreed it.
      var parameters = [UInt8](repeating: 0, count: 11)
      parameters[0] = stream.probe[2]
      parameters[1] = stream.probe[3]
      for byte in 0..<4 {
        parameters[3 + byte] = UInt8(truncatingIfNeeded: stream.frameBytes >> (8 * byte))
        parameters[7 + byte] = UInt8(truncatingIfNeeded: stream.payloadLimit >> (8 * byte))
      }
      enqueue(
        Job(
          setup: streaming(0x01, 3, stream), output: parameters,
          purpose: .stillProbeSet(stream: stream.index)))
    case .setControl(let which, let asked, let tag):
      guard
        let slot = stream.controls.firstIndex(where: { $0.alive && $0.shape.control == which }),
        stream.controls[slot].settable, let minimum = stream.controls[slot].minimum,
        let maximum = stream.controls[slot].maximum
      else { return reply(.unsupported) }
      var value = max(minimum, min(asked, maximum))
      let step = Int64(stream.controls[slot].step)
      if step > 1 { value = Int32(Int64(minimum) + (Int64(value) - Int64(minimum)) / step * step) }
      let control = stream.controls[slot]
      let output: [UInt8]
      if control.shape.pairComponent != nil {
        guard
          let other = stream.controls.first(where: {
            $0.alive && $0.entity == control.entity && $0.shape.selector == control.shape.selector
              && ($0.shape.pairComponent ?? -1) != (control.shape.pairComponent ?? -2)
          })?.current
        else { return reply(.invalid) }
        output = encodePaired(control, value, other: other)
      } else {
        output = encode(control, value)
      }
      stream.pending = .control(tag: tag)
      enqueue(
        Job(
          setup: entity(0x01, control.shape.selector, control.entity),
          output: output,
          purpose: .setControl(stream: stream.index, control: slot, value)))
    }
  }

  private func close(_ stream: Stream) {
    stream.state = .closed
    stream.format = nil
    stream.setting = nil
    stream.probe = []
    stream.clockFrequency = 0
    stream.stilling = false
    stream.buffer.setState(.closed)
  }

  private func startInterfaceCompleted(_ stream: Stream, _ completion: UsbRingCompletion) {
    guard case .start(let tag)? = stream.pending else { return }
    guard completion.status == .completed else {
      stream.pending = nil
      stream.owed.append(.reply(tag: tag, .failed, value: 0))
      return
    }
    run(stream, tag: tag)
  }

  /// The stream is committed and its endpoint selected: frames move.
  private func run(_ stream: Stream, tag: UInt32) {
    stream.pending = nil
    if let setting = stream.setting {
      stream.packets = Self.packets(
        setting, speed: speed, microseconds: configuration.transferMicroseconds)
      stream.payload = usbVideoPayload(setting.endpoint)
    } else if let bulk = stream.shape.bulk {
      stream.packets = 1
      stream.payload = Self.bulkBytes(bulk, configuration: configuration)
    }
    stream.failures = 0
    for slot in stream.slotBusy.indices { stream.slotBusy[slot] = false }
    stream.buffer.configure(frameBytes: stream.frameBytes)
    stream.assembling = false
    stream.ended = nil
    stream.inPayload = false
    stream.stilling = false
    stream.state = .running
    stream.buffer.setState(.running)
    stream.owed.append(.reply(tag: tag, .done, value: 0))
    if state == .running { fill(stream) }
  }

  /// Takes the stream's transfers off the bus: leaving an isochronous
  /// setting does, and a bulk endpoint is cancelled.
  private func quiesce(_ stream: Stream, _ kind: Kind) {
    stream.generation &+= 1
    stream.state = .stopped
    stream.buffer.drop()
    stream.assembling = false
    stream.buffer.setState(.stopped)
    let tag = Self.tag(kind, stream: stream.index, generation: stream.generation)
    if let bulk = stream.shape.bulk {
      send(.cancel(bulk.address, tag: tag))
    } else {
      send(.setInterface(stream.shape.interface, alternate: 0, tag: tag))
    }
  }

  private func stop(_ stream: Stream, _ pending: Stream.Pending) {
    stream.pending = pending
    quiesce(stream, .stopped)
  }

  private func stopCompleted(_ stream: Stream, _ completion: UsbRingCompletion) {
    guard case .stop(let tag, let closes)? = stream.pending else { return }
    stream.pending = nil
    if closes { close(stream) }
    stream.owed.append(
      .reply(tag: tag, completion.status == .completed ? .done : .failed, value: 0))
  }

  /// The stream's endpoint does nothing but fail: it stops, and its
  /// client is told.
  private func stopFailed(_ stream: Stream) {
    quiesce(stream, .idle)
    stream.owed.append(.stopped(.deviceFailed))
  }

  /// Puts a transfer on every idle slot of a running stream.
  private func fill(_ stream: Stream) {
    guard state == .running, stream.state == .running else { return }
    for slot in stream.slotBusy.indices where !stream.slotBusy[slot] { submit(stream, slot) }
  }

  private func submit(_ stream: Stream, _ slot: Int) {
    guard let endpoint = dataEndpoint(stream) else { return }
    let table = UInt32(table(stream, slot))
    let data = table + UInt32(UsbVideoLayout.tableBytes)
    let tag = Self.tag(.data, stream: stream.index, generation: stream.generation, slot: slot)
    stream.slotBusy[slot] = true
    if stream.setting == nil {
      send(.transfer(endpoint: endpoint.address, offset: data, length: UInt32(stream.payload), tag: tag))
    } else {
      for packet in 0..<stream.packets {
        _ = region.setWord(UInt32(stream.payload), at: table + UInt32(4 * packet))
      }
      send(
        .isochronous(
          endpoint: endpoint.address, offset: data, length: UInt32(stream.packets * stream.payload),
          packets: UInt32(stream.packets), table: table, tag: tag))
    }
  }

  private func dataCompleted(
    _ stream: Stream, _ slot: Int, _ completion: UsbRingCompletion,
    _ result: inout UsbVideoService
  ) {
    guard stream.state == .running, stream.slotBusy.indices.contains(slot), stream.slotBusy[slot]
    else { return }
    stream.slotBusy[slot] = false
    let table = UInt32(table(stream, slot))
    let data = table + UInt32(UsbVideoLayout.tableBytes)
    let time = timestamp(completion.microframe)
    if stream.setting == nil {
      let moved = min(Int(completion.transferred), stream.payload)
      if completion.status == .completed {
        let bytes = region.read(offset: data, count: moved) ?? []
        bulk(stream, bytes[...], time, &result)
      } else if completion.status != .cancelled {
        lost(stream)
        stream.inPayload = false
      }
    } else {
      let bytes = region.read(offset: data, count: stream.packets * stream.payload) ?? []
      for packet in 0..<stream.packets {
        let word = region.word(at: table + UInt32(4 * packet)) ?? 0
        guard let report = UsbRingPacket(word: word), report.status == .completed,
          bytes.count >= (packet + 1) * stream.payload
        else {
          // A service interval the controller missed carried nothing;
          // one that went wrong may have carried part of a frame.
          if UsbRingPacket(word: word)?.status != .missed { lost(stream) }
          continue
        }
        let first = packet * stream.payload
        let count = min(report.transferred, stream.payload)
        guard count > 0 else { continue }
        if let header = begin(stream, bytes[first..<first + count], time, &result) {
          take(stream, bytes[first + header..<first + count])
        }
        end(stream, &result)
      }
    }
    switch completion.status {
    case .completed, .missed: stream.failures = 0
    case .cancelled:
      // Taken off the bus for a suspend; put back on resume.
      if state == .suspended { return }
      stream.failures += 1
    default: stream.failures += 1
    }
    guard stream.failures <= Self.failureLimit else { return stopFailed(stream) }
    if state == .running { submit(stream, slot) }
  }

  // MARK: Frames

  /// Part of the stream did not arrive: the frame it belonged to is not whole.
  private func lost(_ stream: Stream) {
    stream.counters.payloadErrors += 1
    if stream.assembling { stream.bad = true }
  }

  /// The stream stood still: nothing that was arriving goes on.
  private func interrupt(_ stream: Stream) {
    if stream.assembling { stream.bad = true }
    stream.inPayload = false
  }

  /// One bulk transfer's bytes. A payload goes on from transfer to
  /// transfer until one comes short or the payload has its full size
  /// (USB Video Class 1.5, section 2.4.3.2.1).
  private func bulk(
    _ stream: Stream, _ bytes: ArraySlice<UInt8>, _ time: UInt64, _ result: inout UsbVideoService
  ) {
    if stream.inPayload {
      take(stream, bytes)
    } else {
      guard !bytes.isEmpty else { return }
      stream.inPayload = true
      stream.payloadBytes = 0
      if let header = begin(stream, bytes, time, &result) { take(stream, bytes.dropFirst(header)) }
    }
    stream.payloadBytes += bytes.count
    if bytes.count < stream.payload || stream.payloadBytes >= stream.payloadLimit {
      stream.inPayload = false
      end(stream, &result)
    }
  }

  /// Reads a payload's header (USB Video Class 1.5, section 2.4.3.3) and
  /// decides what its bytes belong to. Gives the header's length; nil for
  /// a payload that has no header.
  private func begin(
    _ stream: Stream, _ bytes: ArraySlice<UInt8>, _ time: UInt64, _ result: inout UsbVideoService
  ) -> Int? {
    stream.taking = false
    stream.endsFrame = false
    let first = bytes.startIndex
    guard bytes.count >= 2, bytes[first] >= 2, Int(bytes[first]) <= bytes.count else {
      lost(stream)
      return nil
    }
    let info = bytes[first + 1]
    let fid = info & 1
    if stream.assembling, fid != stream.fid {
      // The next frame began: the one before it never said it ended.
      finish(stream, &result)
    }
    if !stream.assembling {
      // More of a frame that has already ended is not a new frame.
      if stream.ended == fid { return Int(bytes[first]) }
      stream.assembling = true
      stream.bad = false
      stream.fid = fid
      stream.frameTime = time
      stream.pts = nil
      stream.stc = nil
      // Bit 5: the frame is a still image capture.
      stream.frameIsStill = info & 0x20 != 0
      stream.buffer.begin()
    }
    // The presentation stamp is the frame's own in every payload; the
    // clock reference of the first payload that carries one is the
    // frame's anchor. Both sit in the header after its two first bytes,
    // the stamp before the reference (USB Video Class 1.5, section
    // 2.4.3.3).
    let length = Int(bytes[first])
    func word(_ at: Int) -> UInt32 {
      UInt32(bytes[first + at]) | UInt32(bytes[first + at + 1]) << 8
        | UInt32(bytes[first + at + 2]) << 16 | UInt32(bytes[first + at + 3]) << 24
    }
    if info & 4 != 0, length >= 6 {
      if stream.pts == nil { stream.pts = word(2) }
      if info & 8 != 0, length >= 12, stream.stc == nil {
        stream.stc = word(6)
        stream.anchorTime = time
      }
    } else if info & 8 != 0, length >= 8, stream.stc == nil {
      stream.stc = word(2)
      stream.anchorTime = time
    }
    stream.taking = true
    stream.endsFrame = info & 2 != 0
    // The device says the frame went wrong on its side.
    if info & 0x40 != 0 { lost(stream) }
    return Int(bytes[first])
  }

  private func take(_ stream: Stream, _ bytes: ArraySlice<UInt8>) {
    guard stream.taking, stream.assembling, !stream.bad else { return }
    if !stream.buffer.append(bytes) { stream.bad = true }
  }

  /// The payload is over.
  private func end(_ stream: Stream, _ result: inout UsbVideoService) {
    guard stream.taking, stream.assembling else { return }
    // An uncompressed frame is whole when it has its bytes, said or not.
    if stream.endsFrame || (stream.exact && !stream.bad && stream.buffer.filled == stream.frameBytes) {
      finish(stream, &result)
    }
  }

  /// The monotonic time at which the frame being finished was captured.
  /// A camera that stamps its payloads with a presentation time and a
  /// clock reference gives both in the units of its own clock: the
  /// reference is the clock read as the frame's first bytes went on the
  /// bus, so the capture is the reference's arrival less the ticks
  /// between the two stamps. The ticks are subtracted in the camera's
  /// own units, where wrap of the 32-bit clock cancels, and a camera
  /// whose stamps are more than a second apart is not believed. A frame
  /// the camera does not stamp is timed as its first bytes arrive.
  private func captureTime(_ stream: Stream) -> UInt64 {
    guard stream.clockFrequency != 0, let pts = stream.pts, let stc = stream.stc else {
      return stream.frameTime
    }
    let frequency = UInt64(stream.clockFrequency)
    let elapsed = UInt64(stc &- pts)
    guard elapsed <= frequency else { return stream.frameTime }
    let nanos = elapsed * 1_000_000_000 / frequency
    guard nanos <= stream.anchorTime else { return stream.frameTime }
    return stream.anchorTime - nanos
  }

  private func finish(_ stream: Stream, _ result: inout UsbVideoService) {
    guard stream.assembling else { return }
    stream.assembling = false
    stream.taking = false
    stream.ended = stream.fid
    var whole = !stream.bad
    if whole {
      if stream.exact {
        whole = stream.buffer.filled == stream.frameBytes
      } else if stream.format?.pixel == .mjpeg {
        // A JPEG image begins with its start marker.
        whole = stream.buffer.prefix(2) == [0xff, 0xd8]
      } else {
        // A compressed bitstream frame has no fixed shape: whole is
        // having come to its end with something in it.
        whole = stream.buffer.filled > 0
      }
    }
    if whole {
      stream.buffer.finish(timestamp: captureTime(stream))
      stream.counters.frames += 1
      result.frameReady.insert(stream.index)
    } else {
      stream.buffer.drop()
      stream.counters.framesDropped += 1
    }
    // The device transmits one still for a trigger: whether it arrived
    // whole or not, the capture is answered here. Frames that are no
    // still pass by while it is waited for.
    if stream.stilling, stream.frameIsStill {
      stream.stilling = false
      if case .still(let tag)? = stream.pending {
        stream.pending = nil
        stream.owed.append(
          .still(
            tag: tag, whole ? .done : .failed,
            frame: whole ? stream.buffer.delivered : 0))
      }
    }
  }

  // MARK: Clients

  /// Puts what the stream's client is owed on its ring, as far as it has room.
  private func publish(_ stream: Stream, _ result: inout UsbVideoService) {
    while stream.owedHead < stream.owed.count {
      switch stream.events.push(stream.owed[stream.owedHead].record()) {
      case .transferred(let notify):
        stream.owedHead += 1
        if notify { result.notifyClients.insert(stream.index) }
      case .wait: return
      default:
        stream.owedHead = stream.owed.count
        fail(.hardware(0, "a stream is broken"), &result)
        return
      }
    }
    stream.owed.removeAll(keepingCapacity: true)
    stream.owedHead = 0
  }

  private func fail(_ error: DriverError, _ result: inout UsbVideoService) {
    guard state != .failed, state != .removed else { return }
    let removed = error == .deviceRemoved
    state = removed ? .removed : .failed
    result.events.append(removed ? .removed : .failed(error))
    jobs = []
    jobsHead = 0
    jobOnBus = nil
    // Nothing more moves: a request that waits is answered, and a stream
    // that ran is told why it no longer does.
    for stream in streams {
      if let pending = stream.pending {
        stream.pending = nil
        stream.stilling = false
        switch pending {
        case .configure(let tag), .start(let tag), .stop(let tag, _), .control(let tag):
          stream.owed.append(.reply(tag: tag, .failed, value: 0))
        case .still(let tag):
          stream.owed.append(.still(tag: tag, .failed, frame: 0))
        }
      }
      if stream.state == .running {
        stream.owed.append(.stopped(removed ? .deviceRemoved : .deviceFailed))
      }
      stream.generation &+= 1
      stream.buffer.drop()
      stream.assembling = false
      close(stream)
      publish(stream, &result)
    }
  }
}
