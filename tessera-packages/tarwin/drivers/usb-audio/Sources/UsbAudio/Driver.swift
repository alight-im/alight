import AudioDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

// The USB audio class driver (DeviceKit.md sections 6.4 and 13.1; USB
// Audio 1.0 and 2.0): one audio function over a `UsbDevice` session, each
// of its streaming interfaces an `Audio` endpoint. Samples move between
// the endpoint's shared buffer and isochronous transfers; the position the
// driver reports is the count of frames in transfers the controller has
// completed, stamped from the controller's frame counter.

public struct UsbAudioConfiguration: Sendable {
  /// How many data transfers a running stream keeps on the bus.
  public var transfers = 4
  /// The longest stretch of bus time one transfer covers, in microseconds.
  /// A transfer never covers more than one period of the stream.
  public var transferMicroseconds = 1000
  /// How many events a client may leave untaken before its requests wait.
  public var streamBacklog = 32
  public init() {}
}

/// Where things are in the USB transfer region.
enum UsbAudioLayout {
  static let control = 0
  static let controlBytes = 512
  static let status = 512
  static let statusBytes = 64
  static let lanes = 1024
  /// Each lane begins with two feedback transfers: a packet word and four
  /// bytes of data each.
  static let feedbackBytes = 16
  static let tableBytes = 4 * UsbHostLimits.isochronousPackets
}

public enum UsbAudioEvent: Equatable, Sendable {
  /// The function is up: one endpoint for each of `function.streams`.
  case ready([AudioEndpointDescription])
  case failed(DriverError)
  case removed
  case wokeUp
}

public struct UsbAudioService: Sendable {
  public var events: [UsbAudioEvent] = []
  /// Requests were put on the USB ring while the host had declared itself
  /// idle there: tell it (`UsbDeviceEndpoint.requestsWaiting`).
  public var notifyHost = false
  /// Streams whose client had declared itself idle and has something to
  /// take, or room to send.
  public var notifyClients: Set<Int> = []
  /// Streams whose position passed the end of a period: their client is
  /// woken to read it.
  public var periodElapsed: Set<Int> = []
  public init() {}
}

/// What one streaming interface is given: its fresh ring pair, of which
/// the driver takes the requests and produces the events, and its sample
/// buffer. The caller keeps the mappings alive.
public struct UsbAudioStreamMemory {
  public var stream: UnsafeBufferPointer<Atomic<UInt32>>
  public var header: UnsafeBufferPointer<Atomic<UInt32>>
  public var samples: UnsafeMutableRawBufferPointer
  public init(
    stream: UnsafeBufferPointer<Atomic<UInt32>>, header: UnsafeBufferPointer<Atomic<UInt32>>,
    samples: UnsafeMutableRawBufferPointer
  ) {
    self.stream = stream
    self.header = header
    self.samples = samples
  }
}

/// Microseconds between an endpoint's service intervals.
func servicePeriod(_ endpoint: UsbEndpointDescription, speed: UsbSpeed) -> Int {
  let exponent = min(Int(max(1, endpoint.interval)) - 1, 15)
  return (speed == .full || speed == .low ? 1000 : 125) << exponent
}

/// The most bytes an endpoint moves in one service interval.
func servicePayload(_ endpoint: UsbEndpointDescription) -> Int {
  if case .periodic(_, _, let bytes)? = endpoint.companion { return Int(bytes) }
  return Int(endpoint.maxPacketBytes) * Int(max(1, endpoint.transactionsPerMicroframe))
}

private final class Stream {
  enum Pending {
    case configure(tag: UInt32)
    case start(tag: UInt32)
    case stop(tag: UInt32, close: Bool)
    case volume(tag: UInt32, Int16)
    case mute(tag: UInt32, Bool)
  }

  let index: Int
  let shape: UsbAudioStream
  var requests: RingEndpoint
  var events: RingEndpoint
  var buffer: AudioBufferDriver

  var state = AudioStreamState.closed
  var format: AudioStreamFormat?
  var setting: UsbAudioSetting?
  var periodFrames: UInt64 = 0
  /// Revision 2: the rates the stream's clock runs at.
  var rates: [AudioRateRange] = []
  var volumeRange: AudioVolumeRange?
  /// Which of the range's least (bit 0) and greatest (bit 1) the device gave.
  var volumeBounds: UInt8 = 0
  var volume: Int16?
  var muted = false
  var hasMute = false
  var connected = true
  var counters = AudioEndpointCounters()

  /// The request being carried out, and whether every step of it went well.
  var pending: Pending?
  var pendingStatus = AudioStatus.done
  var owed: [AudioEvent] = []
  var owedHead = 0

  // While running.
  var generation: UInt16 = 0
  var slotBusy: [Bool]
  var slotFrames: [Int]
  var feedbackBusy = [false, false]
  var implicitBusy = [false, false]
  /// Frame counts read from the implicit-feedback endpoint, one for each
  /// service interval, oldest first from `implicitHead`.
  var implicitFrames: [Int] = []
  var implicitHead = 0
  var implicitFailures = 0
  var position = AudioBufferPosition()
  var nextPeriod: UInt64 = 0
  var packets = 1
  var payload = 0
  var periodMicroseconds = 1000
  /// Frames a service interval, 16.16: what the rate asks for, what the
  /// device last asked for, and the fraction carried to the next packet.
  var nominalStep: UInt64 = 0
  var step: UInt64 = 0
  var carry: UInt64 = 0
  var failures = 0

  init(
    index: Int, shape: UsbAudioStream, requests: consuming RingEndpoint,
    events: consuming RingEndpoint, buffer: AudioBufferDriver, transfers: Int
  ) {
    self.index = index
    self.shape = shape
    self.requests = requests
    self.events = events
    self.buffer = buffer
    slotBusy = .init(repeating: false, count: transfers)
    slotFrames = .init(repeating: 0, count: transfers)
  }
}

public final class UsbAudioDriver {
  public enum State: Equatable, Sendable {
    case idle, starting, running, suspended, failed, removed
  }

  /// The driver's entry for its package manifest (DeviceKit.md A.1): a
  /// generic class driver matching the AudioControl interface, which a
  /// vendor's driver outranks. It declares no wake event.
  public static let manifestEntry = DriverManifestEntry(
    name: "UsbAudio", executable: "UsbAudio.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [
          ("usb.interfaceClass", .scalar(.u64(1))),
          ("usb.interfaceSubclass", .scalar(.u64(1))),
        ], score: 400)!
    ],
    familiesOffered: [AudioFamily.familyName], familiesUsed: [UsbDeviceFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  public let function: UsbAudioFunction
  public let configuration: UsbAudioConfiguration
  public let speed: UsbSpeed
  public private(set) var state = State.idle
  /// The endpoints, once the function is up: one for each stream.
  public private(set) var descriptions: [AudioEndpointDescription] = []

  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion
  private let streams: [Stream]
  private let laneBytes: Int
  private let slotBytes: Int

  // MARK: USB requests

  private enum Kind: UInt64 {
    case control = 1, status, data, feedback, implicit, startInterface, stopInterface, idleInterface, cancel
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
    case cancel(UInt8)
  }
  /// Requests the USB ring had no room for, oldest first from `outboxHead`.
  private var outbox: [Request] = []
  private var outboxHead = 0

  private enum Purpose {
    case clockRange(UInt8)
    case clockCurrent(UInt8)
    /// Revision 1: the volume's least (0), greatest (1) and step (2).
    case volumeBound(stream: Int, Int)
    case volumeRange(stream: Int)
    case volumeCurrent(stream: Int)
    case muteCurrent(stream: Int)
    case connector(stream: Int)
    /// A selector unit or clock selector taking the stream's pin; the
    /// answer does not matter: a device that cannot take its pin carries
    /// nothing whatever the host does next.
    case selectInput
    case setClock(stream: Int, rate: UInt32)
    case setEndpointRate(stream: Int)
    case setVolume(stream: Int, Int16, last: Bool)
    case setMute(stream: Int, Bool, last: Bool)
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

  private var clockRate: [UInt8: UInt32] = [:]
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
    function: UsbAudioFunction, speed: UsbSpeed,
    configuration: UsbAudioConfiguration = UsbAudioConfiguration()
  ) -> Int {
    UsbAudioLayout.lanes + function.streams.count
      * laneBytes(function: function, speed: speed, configuration: configuration)
  }

  private static func packets(
    _ setting: UsbAudioSetting, speed: UsbSpeed, microseconds: Int
  ) -> Int {
    let period = servicePeriod(setting.endpoint, speed: speed)
    return max(1, min(microseconds / period, UsbHostLimits.isochronousPackets))
  }

  private static func slotBytes(
    function: UsbAudioFunction, speed: UsbSpeed, configuration: UsbAudioConfiguration
  ) -> Int {
    var data = 0
    for stream in function.streams {
      for setting in stream.settings {
        let transferPackets = packets(
          setting, speed: speed, microseconds: configuration.transferMicroseconds)
        data = max(data, transferPackets * servicePayload(setting.endpoint))
        if let implicit = setting.implicitFeedback {
          data = max(data, transferPackets * servicePayload(implicit))
        }
      }
    }
    return UsbAudioLayout.tableBytes + (data + 3) & ~3
  }

  private static func laneBytes(
    function: UsbAudioFunction, speed: UsbSpeed, configuration: UsbAudioConfiguration
  ) -> Int {
    // Two slots of the data size hold the transfers that read an
    // implicit-feedback endpoint.
    UsbAudioLayout.feedbackBytes + (configuration.transfers + 2)
      * slotBytes(function: function, speed: speed, configuration: configuration)
  }

  /// `client` and `region` are the driver's ends of a `UsbDevice` session
  /// whose scope holds `function.interfaces`, the region at least
  /// `regionBytes` long. `memory` has one entry for each of the function's
  /// streams, in their order.
  public init?(
    function: UsbAudioFunction, speed: UsbSpeed,
    configuration: UsbAudioConfiguration = UsbAudioConfiguration(),
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion,
    memory: [UsbAudioStreamMemory]
  ) {
    guard configuration.transfers >= 1, configuration.transferMicroseconds >= 125,
      configuration.streamBacklog >= 1, memory.count == function.streams.count,
      function.streams.count <= 16,
      // Every stream's transfers, the status transfer and a control
      // request fit the session's limit of requests in flight.
      function.streams.count * (configuration.transfers + 2) + 2 <= UsbRingLimits.inFlight,
      region.count
        >= Self.regionBytes(function: function, speed: speed, configuration: configuration)
    else { return nil }
    var streams: [Stream] = []
    for (index, shape) in function.streams.enumerated() {
      guard
        let requests = RingEndpoint(fresh: memory[index].stream, completion: false, producer: false),
        let events = RingEndpoint(fresh: memory[index].stream, completion: true, producer: true),
        let buffer = AudioBufferDriver(header: memory[index].header, samples: memory[index].samples)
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
    laneBytes = Self.laneBytes(function: function, speed: speed, configuration: configuration)
  }

  // MARK: Entry points

  /// Begins bringing the function up: reads what its clocks and controls
  /// can do. `ready` follows from `service`.
  public func start() -> UsbAudioService {
    var result = UsbAudioService()
    guard state == .idle else { return result }
    state = .starting
    var clocks: Set<UInt8> = []
    for stream in streams {
      let shape = stream.shape
      if let clock = shape.clock, clocks.insert(clock).inserted {
        // A clock the host may set says which rates it has; one it may
        // not runs at the rate it reports.
        enqueue(
          shape.clockSettable
            ? Job(setup: entityGet(range: true, 1, 0, clock), inputLength: 2 + 12 * 40, purpose: .clockRange(clock))
            : Job(setup: entityGet(range: false, 1, 0, clock), inputLength: 4, purpose: .clockCurrent(clock)))
      }
      if let control = shape.control, let unit = control.volumeUnit,
        let target = control.volumeTargets.first
      {
        switch function.version {
        case .one:
          for (which, request) in [UInt8(0x82), 0x83, 0x84].enumerated() {
            enqueue(
              Job(
                setup: featureGet(request, target.selector, target.channel, unit), inputLength: 2,
                purpose: .volumeBound(stream: stream.index, which)))
          }
        case .two:
          enqueue(
            Job(
              setup: entityGet(range: true, target.selector, target.channel, unit),
              inputLength: 2 + 6 * 16,
              purpose: .volumeRange(stream: stream.index)))
        }
      }
      for selection in shape.selections {
        enqueue(
          Job(
            setup: entitySet(selection.control, 0, selection.unit), output: [selection.pin],
            purpose: .selectInput))
      }
      readControls(stream)
      if let connector = shape.connector {
        enqueue(
          Job(
            setup: entityGet(range: false, 2, 0, connector), inputLength: 6,
            purpose: .connector(stream: stream.index)))
      }
    }
    pumpControl(&result)
    flush(&result)
    return result
  }

  /// One turn: takes what the USB host completed, moves samples and
  /// answers the clients. `now` is the monotonic clock, in nanoseconds.
  public func service(now: UInt64) -> UsbAudioService {
    var result = UsbAudioService()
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
  public func suspend() -> UsbAudioService {
    var result = UsbAudioService()
    guard state == .running else { return result }
    state = .suspended
    for stream in streams where stream.state == .running {
      if let setting = stream.setting {
        send(.cancel(setting.endpoint.address))
        if let feedback = setting.feedback { send(.cancel(feedback.address)) }
        if let implicit = setting.implicitFeedback { send(.cancel(implicit.address)) }
      }
    }
    if let status = function.status { send(.cancel(status.address)) }
    flush(&result)
    return result
  }

  /// Puts the transfers back after the device resumed.
  public func resume() -> UsbAudioService {
    var result = UsbAudioService()
    guard state == .suspended else { return result }
    state = .running
    listen()
    for stream in streams where stream.state == .running { fill(stream) }
    flush(&result)
    return result
  }

  /// The endpoint of stream `index` as it stands.
  public func endpointState(_ index: Int) -> AudioEndpointState? {
    guard streams.indices.contains(index) else { return nil }
    let stream = streams[index]
    return AudioEndpointState(
      stream: stream.state, format: stream.format, volume: stream.volume, muted: stream.muted,
      connected: stream.connected, counters: stream.counters)
  }

  // MARK: Sending requests

  private func send(_ request: Request) { outbox.append(request) }

  private func flush(_ result: inout UsbAudioService) {
    while outboxHead < outbox.count, state != .failed, state != .removed {
      let step: RingStep
      switch outbox[outboxHead] {
      case .control(let setup, let length):
        step = client.control(
          setup, offset: UInt32(UsbAudioLayout.control), length: length, tag: Self.tag(.control))
      case .transfer(let endpoint, let offset, let length, let tag):
        step = client.transfer(endpoint: endpoint, offset: offset, length: length, tag: tag)
      case .isochronous(let endpoint, let offset, let length, let packets, let table, let tag):
        step = client.isochronous(
          endpoint: endpoint, offset: offset, length: length, packets: packets, table: table,
          tag: tag)
      case .setInterface(let interface, let alternate, let tag):
        step = client.setInterface(interface, alternate: alternate, tag: tag)
      case .cancel(let endpoint):
        step = client.cancel(endpoint: endpoint, tag: Self.tag(.cancel))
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

  /// A revision 1 feature unit request that reads.
  private func featureGet(_ request: UInt8, _ selector: UInt8, _ channel: UInt8, _ unit: UInt8)
    -> UsbSetup
  {
    UsbSetup(
      requestType: 0xa1, request: request, value: UInt16(selector) << 8 | UInt16(channel),
      index: UInt16(unit) << 8 | UInt16(function.controlInterface))
  }
  /// A revision 2 request that reads an entity's control: its current
  /// value or its range.
  private func entityGet(range: Bool, _ selector: UInt8, _ channel: UInt8, _ entity: UInt8)
    -> UsbSetup
  {
    featureGet(range ? 0x02 : 0x01, selector, channel, entity)
  }
  /// Sets an entity's control; the request is the same in both revisions.
  private func entitySet(_ selector: UInt8, _ channel: UInt8, _ entity: UInt8) -> UsbSetup {
    UsbSetup(
      requestType: 0x21, request: 0x01, value: UInt16(selector) << 8 | UInt16(channel),
      index: UInt16(entity) << 8 | UInt16(function.controlInterface))
  }
  private func currentGet(_ selector: UInt8, _ channel: UInt8, _ unit: UInt8) -> UsbSetup {
    function.version == .one
      ? featureGet(0x81, selector, channel, unit)
      : entityGet(range: false, selector, channel, unit)
  }

  private func enqueue(_ job: Job) { jobs.append(job) }

  /// Asks the device where the stream's volume and mute stand.
  private func readControls(_ stream: Stream) {
    guard let control = stream.shape.control else { return }
    if let unit = control.volumeUnit, let target = control.volumeTargets.first {
      enqueue(
        Job(
          setup: currentGet(target.selector, target.channel, unit), inputLength: 2,
          purpose: .volumeCurrent(stream: stream.index)))
    }
    if let unit = control.muteUnit, let channel = control.muteChannels.first {
      enqueue(
        Job(
          setup: currentGet(1, channel, unit), inputLength: 1,
          purpose: .muteCurrent(stream: stream.index)))
    }
  }

  private func pumpControl(_ result: inout UsbAudioService) {
    guard state == .starting || state == .running else { return }
    if jobOnBus == nil, jobsHead < jobs.count {
      let job = jobs[jobsHead]
      jobsHead += 1
      if jobsHead == jobs.count {
        jobs.removeAll(keepingCapacity: true)
        jobsHead = 0
      }
      jobOnBus = job.purpose
      if !job.output.isEmpty { _ = region.write(offset: UInt32(UsbAudioLayout.control), job.output) }
      send(.control(job.setup, length: UInt16(max(job.output.count, job.inputLength))))
    }
    if jobOnBus == nil, state == .starting { ready(&result) }
  }

  private func controlCompleted(_ completion: UsbRingCompletion, _ result: inout UsbAudioService) {
    guard let purpose = jobOnBus else { return }
    jobOnBus = nil
    let ok = completion.status == .completed
    // A request the function does not have is answered with a stall.
    let status: AudioStatus = ok ? .done : completion.status == .stalled ? .unsupported : .failed
    let count = ok ? min(Int(completion.transferred), UsbAudioLayout.controlBytes) : 0
    let bytes = region.read(offset: UInt32(UsbAudioLayout.control), count: count) ?? []
    func word(_ at: Int) -> UInt32 {
      UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
        | UInt32(bytes[at + 3]) << 24
    }
    func short(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
    switch purpose {
    case .clockRange(let clock):
      var rates: [AudioRateRange] = []
      if bytes.count >= 2 {
        let ranges = min(Int(short(0)), (bytes.count - 2) / 12)
        for index in 0..<ranges {
          let range = AudioRateRange(word(2 + 12 * index), word(6 + 12 * index))
          if range.minimum > 0, range.minimum <= range.maximum { rates.append(range) }
        }
      }
      if rates.isEmpty {
        // A clock that will not say its range still runs at some rate.
        enqueue(
          Job(setup: entityGet(range: false, 1, 0, clock), inputLength: 4, purpose: .clockCurrent(clock)))
      }
      for stream in streams where stream.shape.clock == clock { stream.rates = rates }
    case .clockCurrent(let clock):
      guard bytes.count >= 4, word(0) > 0 else { break }
      clockRate[clock] = word(0)
      for stream in streams where stream.shape.clock == clock {
        stream.rates = [AudioRateRange(word(0), word(0))]
      }
    case .volumeBound(let index, let which):
      let stream = streams[index]
      guard bytes.count >= 2 else { break }
      var range = stream.volumeRange ?? AudioVolumeRange(minimum: 0, maximum: 0, step: 0)
      switch which {
      case 0: range.minimum = Int16(bitPattern: short(0))
      case 1: range.maximum = Int16(bitPattern: short(0))
      default: range.step = short(0)
      }
      if which < 2 { stream.volumeBounds |= 1 << UInt8(which) }
      stream.volumeRange = range
    case .volumeRange(let index):
      guard bytes.count >= 8, short(0) >= 1 else { break }
      var range = AudioVolumeRange(
        minimum: Int16(bitPattern: short(2)), maximum: Int16(bitPattern: short(4)), step: short(6))
      for sub in 1..<min(Int(short(0)), (bytes.count - 2) / 6) {
        range.minimum = min(range.minimum, Int16(bitPattern: short(2 + 6 * sub)))
        range.maximum = max(range.maximum, Int16(bitPattern: short(4 + 6 * sub)))
      }
      streams[index].volumeRange = range
      streams[index].volumeBounds = 3
    case .volumeCurrent(let index):
      let stream = streams[index]
      guard bytes.count >= 2, stream.volumeRange != nil else { break }
      let volume = Int16(bitPattern: short(0))
      if state == .running, stream.volume != volume {
        stream.owed.append(.controls(volume: volume, muted: stream.muted))
      }
      stream.volume = volume
    case .muteCurrent(let index):
      let stream = streams[index]
      guard bytes.count >= 1 else { break }
      let muted = bytes[0] != 0
      if state == .running, stream.muted != muted {
        stream.owed.append(.controls(volume: stream.volume ?? 0, muted: muted))
      }
      stream.hasMute = true
      stream.muted = muted
    case .selectInput:
      break
    case .connector(let index):
      let stream = streams[index]
      // bNrChannels: none when nothing is plugged in.
      guard bytes.count >= 1 else { break }
      let connected = bytes[0] != 0
      if state == .running, stream.connected != connected {
        stream.owed.append(.connection(connected))
      }
      stream.connected = connected
    case .setClock(let index, let rate):
      let stream = streams[index]
      guard case .configure(let tag)? = stream.pending else { break }
      stream.pending = nil
      if ok, let clock = stream.shape.clock {
        clockRate[clock] = rate
      } else {
        // The stream has no rate: it is as it was before the request.
        stream.format = nil
        stream.setting = nil
        stream.state = .closed
        stream.buffer.setState(.closed)
      }
      stream.owed.append(.reply(tag: tag, status, value: 0))
    case .setEndpointRate(let index):
      let stream = streams[index]
      guard case .start(let tag)? = stream.pending else { break }
      if ok {
        run(stream, tag: tag)
      } else {
        stream.pending = nil
        stream.generation &+= 1
        send(.setInterface(stream.shape.interface, alternate: 0, tag: Self.tag(.idleInterface)))
        stream.owed.append(.reply(tag: tag, status, value: 0))
      }
    case .setVolume(let index, let volume, let last):
      let stream = streams[index]
      if !ok { stream.pendingStatus = status }
      guard last, case .volume(let tag, _)? = stream.pending else { break }
      stream.pending = nil
      if stream.pendingStatus == .done { stream.volume = volume }
      stream.owed.append(.reply(tag: tag, stream.pendingStatus, value: stream.volume ?? 0))
    case .setMute(let index, let muted, let last):
      let stream = streams[index]
      if !ok { stream.pendingStatus = status }
      guard last, case .mute(let tag, _)? = stream.pending else { break }
      stream.pending = nil
      if stream.pendingStatus == .done { stream.muted = muted }
      stream.owed.append(.reply(tag: tag, stream.pendingStatus, value: 0))
    }
  }

  // MARK: Bring-up

  private func ready(_ result: inout UsbAudioService) {
    state = .running
    descriptions = streams.map { stream in
      let shape = stream.shape
      // A volume whose range the device would not give cannot be set.
      // Without a least and a greatest there is no range.
      if let range = stream.volumeRange, range.minimum > range.maximum || stream.volumeBounds != 3 {
        stream.volumeRange = nil
      }
      if stream.volumeRange == nil { stream.volume = nil }
      return AudioEndpointDescription(
        direction: shape.direction, kind: shape.kind,
        formats: shape.settings.compactMap { setting in
          let rates = (function.version == .one ? setting.rates : stream.rates).filter {
            rate in fits(setting, rate: rate.minimum)
          }
          guard !rates.isEmpty else { return nil }
          return AudioFormatDescription(
            sample: setting.sample, validBits: setting.validBits, channels: setting.channels,
            layout: setting.layout, rates: rates)
        }, volume: stream.volumeRange, hasMute: stream.hasMute,
        reportsConnection: shape.connector != nil)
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
        endpoint: status.address, offset: UInt32(UsbAudioLayout.status),
        length: UInt32(min(Int(status.maxPacketBytes), UsbAudioLayout.statusBytes)),
        tag: Self.tag(.status)))
  }

  /// The function says a control changed (Audio 1.0, section 3.7.1.2;
  /// Audio 2.0, section 6.1): read it again.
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
    let count = min(Int(completion.transferred), UsbAudioLayout.statusBytes)
    let bytes = region.read(offset: UInt32(UsbAudioLayout.status), count: count) ?? []
    var entity: UInt8?
    switch function.version {
    case .one:
      // bStatusType: the originator is the AudioControl interface.
      if bytes.count >= 2, bytes[0] & 0x0f == 0 { entity = bytes[1] }
    case .two:
      // bInfo: a class-specific message from an interface.
      if bytes.count >= 6, bytes[0] & 3 == 0, bytes[4] == function.controlInterface {
        entity = bytes[5]
      }
    }
    if let entity {
      for stream in streams {
        if stream.shape.control?.volumeUnit == entity || stream.shape.control?.muteUnit == entity {
          readControls(stream)
        }
        if stream.shape.connector == entity {
          enqueue(
            Job(
              setup: entityGet(range: false, 2, 0, entity), inputLength: 6,
              purpose: .connector(stream: stream.index)))
        }
      }
    }
    listen()
  }

  // MARK: Completions

  private func handle(_ completion: UsbRingCompletion, _ result: inout UsbAudioService) {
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
    case .cancel, .idleInterface: break
    case .data, .feedback, .implicit, .startInterface, .stopInterface:
      guard streams.indices.contains(index) else { return }
      let stream = streams[index]
      // What a stream left on the bus when it stopped is not its
      // business once it runs again.
      guard generation == stream.generation else { return }
      switch kind {
      case .data: dataCompleted(stream, slot, completion, &result)
      case .feedback: feedbackCompleted(stream, slot, completion)
      case .implicit: implicitCompleted(stream, slot, completion)
      case .startInterface: startInterfaceCompleted(stream, completion)
      default: stopInterfaceCompleted(stream, completion)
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

  private func lane(_ stream: Stream) -> Int { UsbAudioLayout.lanes + stream.index * laneBytes }
  private func implicitTable(_ stream: Stream, _ slot: Int) -> Int {
    lane(stream) + UsbAudioLayout.feedbackBytes + slot * slotBytes
  }

  private func table(_ stream: Stream, _ slot: Int) -> Int {
    lane(stream) + UsbAudioLayout.feedbackBytes + 2 * slotBytes + slot * slotBytes
  }

  /// Whether a setting's endpoint carries `rate`, with room for the
  /// packet that runs one frame over.
  private func fits(_ setting: UsbAudioSetting, rate: UInt32) -> Bool {
    let period = UInt64(servicePeriod(setting.endpoint, speed: speed))
    let frames = (UInt64(rate) * period + 999_999) / 1_000_000 + 1
    return frames * UInt64(setting.frameBytes) <= UInt64(servicePayload(setting.endpoint))
  }

  private func takeRequests(_ stream: Stream, _ result: inout UsbAudioService) {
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
      guard let request = AudioRequest(record: record) else {
        stream.counters.recordsRefused += 1
        continue
      }
      take(request, stream)
    }
  }

  private func take(_ request: AudioRequest, _ stream: Stream) {
    func reply(_ status: AudioStatus, value: Int16 = 0) {
      stream.owed.append(.reply(tag: request.tag, status, value: value))
    }
    switch request {
    case .configure(let format, let periodFrames, let tag):
      guard stream.state != .running, periodFrames >= 1 else { return reply(.invalid) }
      let version = function.version
      guard
        let setting = stream.shape.settings.first(where: { setting in
          setting.sample == format.sample && setting.channels == format.channels
            && (version == .one ? setting.rates : stream.rates).contains {
              $0.contains(format.rate)
            } && fits(setting, rate: format.rate)
        })
      else { return reply(.unsupported) }
      let period = servicePeriod(setting.endpoint, speed: speed)
      let step = UInt64(format.rate) * UInt64(period) * 65536 / 1_000_000
      // A transfer never covers more than a period, so that the position
      // is reported at least once in each.
      let periodMicroseconds = UInt64(periodFrames) * 1_000_000 / UInt64(format.rate)
      let packets = max(
        1,
        min(
          Int(min(UInt64(configuration.transferMicroseconds), periodMicroseconds)) / period,
          UsbHostLimits.isochronousPackets))
      // The ring holds two periods at least, and what is on the bus; a
      // transfer moves a frame at least.
      let capacity = UInt64(stream.buffer.frames(of: setting.frameBytes))
      guard capacity >= 2 * UInt64(periodFrames), step * UInt64(packets) >= 65536,
        capacity >= ((step * UInt64(packets * configuration.transfers)) >> 16) + 1
      else { return reply(.invalid) }
      var set: UInt8?
      if let clock = stream.shape.clock {
        // Streams on one clock run at one rate.
        for other in streams
        where other !== stream && other.shape.clock == clock && other.state != .closed {
          if other.format?.rate != format.rate { return reply(.busy) }
        }
        if clockRate[clock] != format.rate {
          guard stream.shape.clockSettable else { return reply(.unsupported) }
          set = clock
        }
      }
      stream.format = format
      stream.setting = setting
      stream.periodFrames = UInt64(periodFrames)
      stream.packets = packets
      stream.payload = servicePayload(setting.endpoint)
      stream.periodMicroseconds = period
      stream.nominalStep = step
      stream.buffer.configure(frameBytes: setting.frameBytes)
      stream.position = AudioBufferPosition()
      stream.state = .stopped
      stream.buffer.setState(.stopped)
      if let set {
        let rate = format.rate
        stream.pending = .configure(tag: tag)
        enqueue(
          Job(
            setup: entitySet(1, 0, set),
            output: [UInt8(rate & 0xff), UInt8(rate >> 8 & 0xff), UInt8(rate >> 16 & 0xff), UInt8(rate >> 24)],
            purpose: .setClock(stream: stream.index, rate: rate)))
      } else {
        reply(.done)
      }
    case .start(let tag):
      guard stream.state == .stopped, let setting = stream.setting else { return reply(.invalid) }
      stream.pending = .start(tag: tag)
      stream.generation &+= 1
      send(
        .setInterface(
          stream.shape.interface, alternate: setting.alternate,
          tag: Self.tag(.startInterface, stream: stream.index, generation: stream.generation)))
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
    case .setVolume(let asked, let tag):
      guard let control = stream.shape.control, let unit = control.volumeUnit,
        let range = stream.volumeRange, !control.volumeTargets.isEmpty
      else { return reply(.unsupported) }
      let volume = max(range.minimum, min(asked, range.maximum))
      stream.pending = .volume(tag: tag, volume)
      stream.pendingStatus = .done
      let raw = UInt16(bitPattern: volume)
      for target in control.volumeTargets {
        enqueue(
          Job(
            setup: entitySet(target.selector, target.channel, unit),
            output: [UInt8(raw & 0xff), UInt8(raw >> 8)],
            purpose: .setVolume(
              stream: stream.index, volume, last: target == control.volumeTargets.last)))
      }
    case .setMute(let muted, let tag):
      guard let control = stream.shape.control, let unit = control.muteUnit, stream.hasMute,
        !control.muteChannels.isEmpty
      else { return reply(.unsupported) }
      stream.pending = .mute(tag: tag, muted)
      stream.pendingStatus = .done
      for channel in control.muteChannels {
        enqueue(
          Job(
            setup: entitySet(1, channel, unit), output: [muted ? 1 : 0],
            purpose: .setMute(stream: stream.index, muted, last: channel == control.muteChannels.last)))
      }
    }
  }

  private func close(_ stream: Stream) {
    stream.state = .closed
    stream.format = nil
    stream.setting = nil
    stream.buffer.setState(.closed)
  }

  private func startInterfaceCompleted(_ stream: Stream, _ completion: UsbRingCompletion) {
    guard case .start(let tag)? = stream.pending, let setting = stream.setting,
      let format = stream.format
    else { return }
    guard completion.status == .completed else {
      stream.pending = nil
      stream.owed.append(.reply(tag: tag, .failed, value: 0))
      return
    }
    if setting.setsRate {
      // Revision 1: the endpoint is told the rate (Audio 1.0, section 5.2.3.2.3.1).
      let rate = format.rate
      enqueue(
        Job(
          setup: UsbSetup(
            requestType: 0x22, request: 0x01, value: 0x0100,
            index: UInt16(setting.endpoint.address)),
          output: [UInt8(rate & 0xff), UInt8(rate >> 8 & 0xff), UInt8(rate >> 16 & 0xff)],
          purpose: .setEndpointRate(stream: stream.index)))
    } else {
      run(stream, tag: tag)
    }
  }

  /// The stream's setting is selected and its rate set: samples move.
  private func run(_ stream: Stream, tag: UInt32) {
    stream.pending = nil
    stream.position = AudioBufferPosition(timestamp: stream.position.timestamp)
    stream.buffer.publish(stream.position)
    stream.nextPeriod = stream.periodFrames
    stream.step = stream.nominalStep
    stream.carry = 0
    stream.failures = 0
    for slot in stream.slotBusy.indices { stream.slotBusy[slot] = false }
    stream.feedbackBusy = [false, false]
    stream.implicitBusy = [false, false]
    stream.implicitFrames = []
    stream.implicitHead = 0
    stream.implicitFailures = 0
    stream.state = .running
    stream.buffer.setState(.running)
    stream.owed.append(.reply(tag: tag, .done, value: 0))
    if state == .running { fill(stream) }
  }

  private func stop(_ stream: Stream, _ pending: Stream.Pending) {
    stream.pending = pending
    // Leaving the setting takes its transfers off the bus.
    stream.generation &+= 1
    stream.state = .stopped
    stream.buffer.setState(.stopped)
    send(
      .setInterface(
        stream.shape.interface, alternate: 0,
        tag: Self.tag(.stopInterface, stream: stream.index, generation: stream.generation)))
  }

  private func stopInterfaceCompleted(_ stream: Stream, _ completion: UsbRingCompletion) {
    guard case .stop(let tag, let closes)? = stream.pending else { return }
    stream.pending = nil
    if closes { close(stream) }
    stream.owed.append(
      .reply(tag: tag, completion.status == .completed ? .done : .failed, value: 0))
  }

  /// The stream's endpoint does nothing but fail: it stops, and its
  /// client is told.
  private func stopFailed(_ stream: Stream) {
    stream.generation &+= 1
    stream.state = .stopped
    stream.buffer.setState(.stopped)
    send(.setInterface(stream.shape.interface, alternate: 0, tag: Self.tag(.idleInterface)))
    stream.owed.append(.stopped(.deviceFailed))
  }

  /// Puts a transfer on every idle slot of a running stream.
  private func fill(_ stream: Stream) {
    guard state == .running, stream.state == .running, let setting = stream.setting else { return }
    if let feedback = setting.feedback {
      for slot in 0..<2 where !stream.feedbackBusy[slot] {
        stream.feedbackBusy[slot] = true
        let table = UInt32(lane(stream) + 8 * slot)
        let length = UInt32(min(Int(feedback.maxPacketBytes), 4))
        _ = region.setWord(length, at: table)
        send(
          .isochronous(
            endpoint: feedback.address, offset: table + 4, length: length, packets: 1,
            table: table,
            tag: Self.tag(.feedback, stream: stream.index, generation: stream.generation, slot: slot)))
      }
    }
    if let implicit = setting.implicitFeedback {
      for slot in 0..<2 where !stream.implicitBusy[slot] {
        submitImplicit(stream, slot, implicit)
      }
    }
    for slot in stream.slotBusy.indices where !stream.slotBusy[slot] { submit(stream, slot, setting) }
  }

  /// Reads the data the device plays its output in time with. The input
  /// transfer covers the same number of service intervals as a playback
  /// transfer, so its completion is one round of playback packet sizes.
  private func submitImplicit(_ stream: Stream, _ slot: Int, _ endpoint: UsbEndpointDescription) {
    stream.implicitBusy[slot] = true
    let table = UInt32(implicitTable(stream, slot))
    let payload = servicePayload(endpoint)
    for packet in 0..<stream.packets {
      _ = region.setWord(UInt32(payload), at: table + UInt32(4 * packet))
    }
    send(
      .isochronous(
        endpoint: endpoint.address, offset: table + UInt32(UsbAudioLayout.tableBytes),
        length: UInt32(stream.packets * payload), packets: UInt32(stream.packets), table: table,
        tag: Self.tag(.implicit, stream: stream.index, generation: stream.generation, slot: slot)))
  }

  /// The next playback packet's size from the implicit-feedback endpoint,
  /// when one has been read. Until the first is read the nominal rate is
  /// used, so a stream starts instead of waiting on its own feedback.
  private func takeImplicitFrames(_ stream: Stream) -> Int? {
    guard stream.implicitHead < stream.implicitFrames.count else { return nil }
    let frames = stream.implicitFrames[stream.implicitHead]
    stream.implicitHead += 1
    if stream.implicitHead == stream.implicitFrames.count {
      stream.implicitFrames = []
      stream.implicitHead = 0
    } else if stream.implicitHead >= 128 {
      stream.implicitFrames.removeFirst(stream.implicitHead)
      stream.implicitHead = 0
    }
    return frames
  }

  private func submit(_ stream: Stream, _ slot: Int, _ setting: UsbAudioSetting) {
    let table = UInt32(table(stream, slot))
    let data = table + UInt32(UsbAudioLayout.tableBytes)
    let frameBytes = setting.frameBytes
    var length = 0
    switch stream.shape.direction {
    case .playback:
      let most = stream.payload / frameBytes
      var frames = 0
      for packet in 0..<stream.packets {
        let count: Int
        if setting.implicitFeedback != nil, let measured = takeImplicitFrames(stream) {
          // The input packet is the device's own measure of this interval.
          count = min(measured, most)
        } else {
          stream.carry += stream.step
          count = min(Int(stream.carry >> 16), most)
          stream.carry &= 0xffff
        }
        frames += count
        _ = region.setWord(UInt32(count * frameBytes), at: table + UInt32(4 * packet))
      }
      // What the client wrote, then silence for what it did not.
      let ready = min(frames, stream.buffer.available(after: stream.position.taken))
      var bytes: [UInt8] = []
      bytes.reserveCapacity(frames * frameBytes)
      stream.buffer.read(first: stream.position.taken, frames: ready, into: &bytes)
      bytes.append(contentsOf: repeatElement(0, count: (frames - ready) * frameBytes))
      _ = region.write(offset: data, bytes)
      stream.position.taken += UInt64(ready)
      stream.position.silentFrames &+= UInt32(frames - ready)
      stream.counters.silentFrames += UInt64(frames - ready)
      stream.buffer.publish(stream.position)
      stream.slotFrames[slot] = frames
      length = frames * frameBytes
    case .capture:
      for packet in 0..<stream.packets {
        _ = region.setWord(UInt32(stream.payload), at: table + UInt32(4 * packet))
      }
      length = stream.packets * stream.payload
    }
    stream.slotBusy[slot] = true
    send(
      .isochronous(
        endpoint: setting.endpoint.address, offset: data, length: UInt32(length),
        packets: UInt32(stream.packets), table: table,
        tag: Self.tag(.data, stream: stream.index, generation: stream.generation, slot: slot)))
  }

  private func dataCompleted(
    _ stream: Stream, _ slot: Int, _ completion: UsbRingCompletion,
    _ result: inout UsbAudioService
  ) {
    guard stream.state == .running, stream.slotBusy.indices.contains(slot), stream.slotBusy[slot],
      let setting = stream.setting
    else { return }
    stream.slotBusy[slot] = false
    let table = UInt32(table(stream, slot))
    var moved = 0
    switch stream.shape.direction {
    case .playback:
      // The frames' time on the bus has passed, whether or not the
      // device took them.
      moved = stream.slotFrames[slot]
      for packet in 0..<stream.packets {
        let word = region.word(at: table + UInt32(4 * packet)) ?? 0
        if UsbRingPacket(word: word)?.status != .completed { stream.counters.packetErrors += 1 }
      }
    case .capture:
      let frameBytes = setting.frameBytes
      let bytes =
        region.read(
          offset: table + UInt32(UsbAudioLayout.tableBytes), count: stream.packets * stream.payload)
        ?? []
      for packet in 0..<stream.packets {
        let word = region.word(at: table + UInt32(4 * packet)) ?? 0
        guard let report = UsbRingPacket(word: word), report.status == .completed,
          bytes.count >= (packet + 1) * stream.payload
        else {
          stream.counters.packetErrors += 1
          continue
        }
        // Whole frames only; a device that sends part of one is wrong.
        let frames = min(report.transferred, stream.payload) / frameBytes
        let first = packet * stream.payload
        stream.buffer.write(
          first: stream.position.frames + UInt64(moved), bytes[first..<first + frames * frameBytes])
        moved += frames
      }
    }
    stream.position.frames += UInt64(moved)
    if stream.shape.direction == .capture { stream.position.taken = stream.position.frames }
    stream.position.timestamp = max(stream.position.timestamp, timestamp(completion.microframe))
    stream.counters.frames += UInt64(moved)
    stream.buffer.publish(stream.position)
    if stream.position.frames >= stream.nextPeriod {
      stream.nextPeriod = (stream.position.frames / stream.periodFrames + 1) * stream.periodFrames
      result.periodElapsed.insert(stream.index)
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
    if state == .running { submit(stream, slot, setting) }
  }

  /// One implicit-feedback transfer has its input packet sizes become
  /// the next playback packet sizes, in the order the device made them.
  /// This is implicit feedback's meaning: the output stream is paced by
  /// the input data itself rather than by a small rate word.
  private func implicitCompleted(_ stream: Stream, _ slot: Int, _ completion: UsbRingCompletion) {
    guard stream.state == .running, slot < 2, let setting = stream.setting,
      let endpoint = setting.implicitFeedback
    else { return }
    stream.implicitBusy[slot] = false
    let table = UInt32(implicitTable(stream, slot))
    let frameBytes = setting.frameBytes
    var packetErrors = 0
    for packet in 0..<stream.packets {
      let word = region.word(at: table + UInt32(4 * packet)) ?? 0
      guard let report = UsbRingPacket(word: word), report.status == .completed else {
        packetErrors += 1
        // The missing input interval still passes: playback passes with
        // it, rather than inventing samples the device did not pace.
        stream.implicitFrames.append(0)
        continue
      }
      stream.implicitFrames.append(min(report.transferred / frameBytes, stream.payload / frameBytes))
    }
    stream.counters.packetErrors += UInt64(packetErrors)
    // The queue is only the pipeline's depth. If more than that gathers,
    // the oldest input is stale and would make playback late rather than
    // better timed.
    let limit = max(32, 2 * stream.packets * configuration.transfers)
    let excess = stream.implicitFrames.count - stream.implicitHead - limit
    if excess > 0 { stream.implicitHead += excess }
    switch completion.status {
    case .completed, .missed: stream.implicitFailures = 0
    case .cancelled:
      if state == .suspended { return }
      stream.implicitFailures += 1
    default: stream.implicitFailures += 1
    }
    guard stream.implicitFailures <= Self.failureLimit else { return stopFailed(stream) }
    guard completion.status != .cancelled || state == .running else { return }
    if state == .running { submitImplicit(stream, slot, endpoint) }
  }

  /// An asynchronous playback device says how many frames it takes in
  /// the time of a frame or microframe (USB 2.0, section 5.12.4.2).
  private func feedbackCompleted(_ stream: Stream, _ slot: Int, _ completion: UsbRingCompletion) {
    guard stream.state == .running, slot < 2, let setting = stream.setting else { return }
    stream.feedbackBusy[slot] = false
    let table = UInt32(lane(stream) + 8 * slot)
    if let word = region.word(at: table), let report = UsbRingPacket(word: word),
      report.status == .completed, report.transferred >= 3,
      let bytes = region.read(offset: table + 4, count: 4)
    {
      var value = UInt64(bytes[0]) | UInt64(bytes[1]) << 8 | UInt64(bytes[2]) << 16
      if report.transferred >= 4 {
        value |= UInt64(bytes[3]) << 24
      } else {
        // 10.14 to 16.16.
        value <<= 2
      }
      // The value counts frames in a frame at full speed and in a
      // microframe above it; the stream counts them in a service interval.
      let unit = UInt64(speed == .full || speed == .low ? 1000 : 125)
      let step = value * UInt64(stream.periodMicroseconds) / unit
      // A device asks for a rate near the nominal one; anything else is
      // not a rate.
      let slack = stream.nominalStep / 8
      if step >= stream.nominalStep - slack, step <= stream.nominalStep + slack {
        stream.step = step
      }
    }
    guard completion.status != .cancelled || state == .running else { return }
    if state == .running, let feedback = setting.feedback {
      stream.feedbackBusy[slot] = true
      let length = UInt32(min(Int(feedback.maxPacketBytes), 4))
      _ = region.setWord(length, at: table)
      send(
        .isochronous(
          endpoint: feedback.address, offset: table + 4, length: length, packets: 1, table: table,
          tag: Self.tag(.feedback, stream: stream.index, generation: stream.generation, slot: slot)))
    }
  }

  // MARK: Clients

  /// Puts what the stream's client is owed on its ring, as far as it has room.
  private func publish(_ stream: Stream, _ result: inout UsbAudioService) {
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

  private func fail(_ error: DriverError, _ result: inout UsbAudioService) {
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
        let tag: UInt32
        switch pending {
        case .configure(let t), .start(let t), .stop(let t, _), .volume(let t, _), .mute(let t, _):
          tag = t
        }
        stream.owed.append(.reply(tag: tag, .failed, value: 0))
      }
      if stream.state == .running {
        stream.owed.append(.stopped(removed ? .deviceRemoved : .deviceFailed))
      }
      stream.generation &+= 1
      close(stream)
      publish(stream, &result)
    }
  }
}
