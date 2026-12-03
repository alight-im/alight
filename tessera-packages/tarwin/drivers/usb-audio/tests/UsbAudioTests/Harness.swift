import AudioDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbAudio
import UsbAudioSimulation
import UsbDeviceRing
import UsbHost
import UsbSimulation
import XCTest

/// Shared words as two processes would map them.
final class Words {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }

  init(bytes: Int) {
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = .init(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
  }
  /// An A.4 ring pair of `count` 64-byte records each way.
  convenience init(ring count: UInt32) {
    self.init(bytes: Int(RingFormat.records) + 2 * Int(count) * 64)
    cells[0].store(RingFormat.magic, ordering: .relaxed)
    cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(64, ordering: .relaxed)
  }
  deinit {
    cells.deinitialize()
    raw.deallocate()
  }
}

/// The audio service's side of one endpoint.
final class StreamClient {
  let ring = Words(ring: 64)
  let header = Words(bytes: 4 * AudioBufferLayout.headerWords)
  let samples: UnsafeMutableRawBufferPointer
  var toDriver: RingEndpoint
  var fromDriver: RingEndpoint
  var buffer: AudioBufferClient!
  var replies: [UInt32: (status: AudioStatus, value: Int16)] = [:]
  var events: [AudioEvent] = []
  var malformed = 0
  private var nextTag: UInt32 = 1
  /// Playback: frames written so far.
  var written: UInt64 = 0

  init(sampleBytes: Int) {
    samples = .allocate(byteCount: sampleBytes, alignment: 4096)
    samples.initializeMemory(as: UInt8.self, repeating: 0)
    toDriver = RingEndpoint(fresh: ring.view, completion: false, producer: true)!
    fromDriver = RingEndpoint(fresh: ring.view, completion: true, producer: false)!
  }
  deinit { samples.deallocate() }

  var memory: UsbAudioStreamMemory {
    UsbAudioStreamMemory(stream: ring.view, header: header.view, samples: samples)
  }

  func read() {
    var record = RingRecord()
    while case .transferred = fromDriver.pop(into: &record) {
      guard let event = AudioEvent(record: record) else {
        malformed += 1
        continue
      }
      if case .reply(let tag, let status, let value) = event {
        replies[tag] = (status, value)
      } else {
        events.append(event)
      }
    }
  }

  func tag() -> UInt32 {
    nextTag += 1
    return nextTag
  }

  @discardableResult func send(_ request: AudioRequest) -> Bool {
    if case .transferred = toDriver.push(request.record()) { return true }
    return false
  }

  /// Playback: writes as many whole frames of `bytes` from `offset` as the
  /// ring has room for; returns how many bytes it took.
  func write(_ bytes: [UInt8], from offset: Int) -> Int {
    guard let (capacity, frameBytes) = buffer.geometry, let position = buffer.position() else {
      return 0
    }
    let room = Int(position.taken) + capacity - Int(written)
    let frames = min(room, (bytes.count - offset) / frameBytes)
    guard frames > 0 else { return 0 }
    buffer.write(first: written, Array(bytes[offset..<offset + frames * frameBytes]))
    written += UInt64(frames)
    buffer.commit(written: written)
    return frames * frameBytes
  }
}

/// A simulated headset on a simulated xHCI, the USB driver's ring session
/// in front of it, the class driver on that session, and the clients of
/// its two endpoints: playback first, then capture.
final class Rig {
  let headset: SimulatedHeadset
  let model: SimulatedXHCI
  let controller: XHCIController
  let host: UsbDeviceRingHost
  let session: UsbDeviceRingSession
  let info: UsbDeviceInfo
  let function: UsbAudioFunction
  let driver: UsbAudioDriver
  let usbRing = Words(ring: 64)
  let regionBytes: UnsafeMutableRawBufferPointer
  let clients: [StreamClient]
  var playback: StreamClient { clients[0] }
  var capture: StreamClient { clients[1] }
  var events: [UsbAudioEvent] = []
  var periods: [Int: Int] = [:]
  /// The monotonic clock runs this far ahead of the bus's.
  let clockOffset: UInt64 = 7_000_000_000
  var now: UInt64 { clockOffset + model.clock.microseconds * 1000 }
  /// Called each turn, as the audio service's own loop would run.
  var eachTurn: (() -> Void)?

  init(
    _ options: SimulatedHeadset.Options = .init(),
    configuration: UsbAudioConfiguration = .init(), sampleBytes: Int = 1 << 16
  ) throws {
    headset = SimulatedHeadset(options)
    model = SimulatedXHCI()
    model.attach(headset, port: 1)
    controller = try XHCIController(registers: model, memory: model, delay: model)
    var found: UsbDeviceInfo?
    for _ in 0..<64 where found == nil {
      for event in try controller.service().get().events {
        if case .attached(let info) = event { found = info }
      }
      model.advance(microseconds: 1000)
    }
    info = try XCTUnwrap(found)
    function = try XCTUnwrap(
      UsbAudioFunction.functions(configuration: info.configuration, bytes: info.configurationBytes)
        .first)
    host = UsbDeviceRingHost(controller: controller)
    let bytes = UsbAudioDriver.regionBytes(
      function: function, speed: info.speed, configuration: configuration)
    regionBytes = .allocate(byteCount: bytes, alignment: 4096)
    regionBytes.initializeMemory(as: UInt8.self, repeating: 0)
    let region = UsbTransferRegion(regionBytes)
    session = try host.open(
      device: info, scope: .interfaces(function.interfaces), ring: usbRing.view, region: region
    ).get()
    clients = function.streams.map { _ in StreamClient(sampleBytes: sampleBytes) }
    driver = try XCTUnwrap(
      UsbAudioDriver(
        function: function, speed: info.speed, configuration: configuration,
        client: UsbDeviceRingClient(ring: usbRing.view)!, region: region,
        memory: clients.map(\.memory)))
    for client in clients {
      client.buffer = try XCTUnwrap(
        AudioBufferClient(header: client.header.view, samples: client.samples))
    }
  }
  deinit { regionBytes.deallocate() }

  /// One turn of every loop: the class driver, the USB driver, the bus.
  func turn() throws {
    collect(driver.service(now: now))
    let serviced = try controller.service().get()
    _ = host.deliver(serviced.completions)
    _ = host.pump(session)
    collect(driver.service(now: now))
    eachTurn?()
    model.advance(microseconds: 125)
  }
  func collect(_ result: UsbAudioService) {
    events += result.events
    for index in result.periodElapsed { periods[index, default: 0] += 1 }
    for client in clients { client.read() }
  }

  @discardableResult func run(turns: Int = 4000, until finished: () -> Bool) throws -> Bool {
    for _ in 0..<turns {
      if finished() { return true }
      try turn()
    }
    return finished()
  }

  @discardableResult func start() throws -> [AudioEndpointDescription] {
    collect(driver.start())
    try run { self.driver.state != .starting }
    return driver.descriptions
  }

  /// Sends a request and runs until it is answered.
  @discardableResult func ask(
    _ client: StreamClient, _ make: (UInt32) -> AudioRequest,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> (status: AudioStatus, value: Int16)? {
    let tag = client.tag()
    XCTAssertTrue(client.send(make(tag)), file: file, line: line)
    try run { client.replies[tag] != nil }
    XCTAssertNotNil(client.replies[tag], "no reply", file: file, line: line)
    return client.replies[tag]
  }

  func assertClean(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(model.findings, [], file: file, line: line)
    XCTAssertEqual(headset.protocolErrors, [], file: file, line: line)
    for client in clients { XCTAssertEqual(client.malformed, 0, file: file, line: line) }
  }
}

/// `count` bytes whose content says which they are.
func pattern(_ count: Int, seed: Int) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(count)
  var state = UInt32(truncatingIfNeeded: seed &* 2_654_435_761 &+ 12345)
  for _ in 0..<count {
    state = state &* 1_664_525 &+ 1_013_904_223
    bytes.append(UInt8(state >> 24) | 1)
  }
  return bytes
}

func stereo16(_ rate: UInt32) -> AudioStreamFormat {
  AudioStreamFormat(sample: .signed16, channels: 2, rate: rate)
}
func mono16(_ rate: UInt32) -> AudioStreamFormat {
  AudioStreamFormat(sample: .signed16, channels: 1, rate: rate)
}
