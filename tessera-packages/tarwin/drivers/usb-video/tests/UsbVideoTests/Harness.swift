import CameraDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbVideo
import UsbVideoSimulation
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

/// The camera service's side of one camera.
final class StreamClient {
  let ring = Words(ring: 64)
  let header = Words(bytes: 4 * CameraBufferLayout.headerWords(slots: 8))
  let frames: UnsafeMutableRawBufferPointer
  var toDriver: RingEndpoint
  var fromDriver: RingEndpoint
  var buffer: CameraBufferClient!
  var replies: [UInt32: (status: CameraStatus, value: Int32)] = [:]
  /// The answers to still captures, by tag.
  var stills: [UInt32: (status: CameraStatus, frame: UInt64)] = [:]
  var events: [CameraEvent] = []
  var malformed = 0
  private var nextTag: UInt32 = 1
  /// Frames taken out of the buffer, in order, and how many were asked
  /// for and no longer there.
  var taken: [CameraFrame] = []
  var missed = 0
  var keepsFrames = true
  var next: UInt64 = 1

  init(frameBytes: Int) {
    frames = .allocate(byteCount: frameBytes, alignment: 4096)
    frames.initializeMemory(as: UInt8.self, repeating: 0)
    toDriver = RingEndpoint(fresh: ring.view, completion: false, producer: true)!
    fromDriver = RingEndpoint(fresh: ring.view, completion: true, producer: false)!
  }
  deinit { frames.deallocate() }

  var memory: UsbVideoStreamMemory {
    UsbVideoStreamMemory(stream: ring.view, header: header.view, frames: frames)
  }

  func read() {
    var record = RingRecord()
    while case .transferred = fromDriver.pop(into: &record) {
      guard let event = CameraEvent(record: record) else {
        malformed += 1
        continue
      }
      if case .reply(let tag, let status, let value) = event {
        replies[tag] = (status, value)
      } else if case .still(let tag, let status, let frame) = event {
        stills[tag] = (status, frame)
      } else {
        events.append(event)
      }
    }
  }

  /// Takes every frame delivered since the last call.
  func takeFrames() {
    guard let buffer else { return }
    let delivered = buffer.delivered
    while next <= delivered {
      if let frame = buffer.frame(next) {
        if keepsFrames { taken.append(frame) } else { taken = [frame] }
      } else {
        missed += 1
      }
      next += 1
    }
  }

  func tag() -> UInt32 {
    nextTag += 1
    return nextTag
  }

  @discardableResult func send(_ request: CameraRequest) -> Bool {
    // Frames are numbered from one each time the stream starts.
    if case .start = request { next = 1 }
    if case .transferred = toDriver.push(request.record()) { return true }
    return false
  }
}

/// A simulated camera on a simulated xHCI, the USB driver's ring session
/// in front of it, the class driver on that session, and the client of
/// its camera.
final class Rig {
  let camera: SimulatedCamera
  let model: SimulatedXHCI
  let controller: XHCIController
  let host: UsbDeviceRingHost
  let session: UsbDeviceRingSession
  let info: UsbDeviceInfo
  let function: UsbVideoFunction
  let driver: UsbVideoDriver
  let usbRing = Words(ring: 64)
  let regionBytes: UnsafeMutableRawBufferPointer
  let clients: [StreamClient]
  var client: StreamClient { clients[0] }
  var events: [UsbVideoEvent] = []
  var frameSignals = 0
  /// The monotonic clock runs this far ahead of the bus's.
  let clockOffset: UInt64 = 7_000_000_000
  var now: UInt64 { clockOffset + model.clock.microseconds * 1000 }
  /// Whether the client takes frames as they are signalled.
  var takes = true

  init(
    _ options: SimulatedCamera.Options = .init(),
    configuration: UsbVideoConfiguration = .init(), frameBytes: Int = 1 << 20
  ) throws {
    camera = SimulatedCamera(options)
    model = SimulatedXHCI()
    model.attach(camera, port: 1)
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
      UsbVideoFunction.functions(configuration: info.configuration, bytes: info.configurationBytes)
        .first)
    host = UsbDeviceRingHost(controller: controller)
    let bytes = UsbVideoDriver.regionBytes(
      function: function, speed: info.speed, configuration: configuration)
    regionBytes = .allocate(byteCount: bytes, alignment: 4096)
    regionBytes.initializeMemory(as: UInt8.self, repeating: 0)
    let region = UsbTransferRegion(regionBytes)
    session = try host.open(
      device: info, scope: .interfaces(function.interfaces), ring: usbRing.view, region: region
    ).get()
    clients = function.streams.map { _ in StreamClient(frameBytes: frameBytes) }
    driver = try XCTUnwrap(
      UsbVideoDriver(
        function: function, speed: info.speed, configuration: configuration,
        client: UsbDeviceRingClient(ring: usbRing.view)!, region: region,
        memory: clients.map(\.memory)))
    for client in clients {
      client.buffer = try XCTUnwrap(
        CameraBufferClient(header: client.header.view, frames: UnsafeRawBufferPointer(client.frames)))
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
    model.advance(microseconds: 125)
  }
  func collect(_ result: UsbVideoService) {
    events += result.events
    frameSignals += result.frameReady.count
    for client in clients {
      client.read()
      if takes, !result.frameReady.isEmpty { client.takeFrames() }
    }
  }

  @discardableResult func run(turns: Int = 4000, until finished: () -> Bool) throws -> Bool {
    for _ in 0..<turns {
      if finished() { return true }
      try turn()
    }
    return finished()
  }

  @discardableResult func start() throws -> [CameraDescription] {
    collect(driver.start())
    try run { self.driver.state != .starting }
    return driver.descriptions
  }

  /// Sends a request and runs until it is answered.
  @discardableResult func ask(
    _ make: (UInt32) -> CameraRequest, file: StaticString = #filePath, line: UInt = #line
  ) throws -> (status: CameraStatus, value: Int32)? {
    let tag = client.tag()
    XCTAssertTrue(client.send(make(tag)), file: file, line: line)
    try run { client.replies[tag] != nil }
    XCTAssertNotNil(client.replies[tag], "no reply", file: file, line: line)
    return client.replies[tag]
  }

  /// Configures and starts a stream; fails the test when either is refused.
  func stream(
    _ format: CameraStreamFormat, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(try ask { .configure(format, tag: $0) }?.status, .done, file: file, line: line)
    XCTAssertEqual(try ask { .start(tag: $0) }?.status, .done, file: file, line: line)
  }

  func assertClean(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(model.findings, [], file: file, line: line)
    XCTAssertEqual(camera.protocolErrors, [], file: file, line: line)
    for client in clients { XCTAssertEqual(client.malformed, 0, file: file, line: line) }
  }
}

let small = CameraStreamFormat(pixel: .yuy2, width: 160, height: 120, interval: 333_333)
let large = CameraStreamFormat(pixel: .yuy2, width: 320, height: 240, interval: 333_333)
let jpeg = CameraStreamFormat(pixel: .mjpeg, width: 640, height: 480, interval: 333_333)
let smallMode = SimulatedCamera.Mode(format: 1, frame: 1, width: 160, height: 120, mjpeg: false)
let largeMode = SimulatedCamera.Mode(format: 1, frame: 2, width: 320, height: 240, mjpeg: false)
let jpegMode = SimulatedCamera.Mode(format: 2, frame: 1, width: 640, height: 480, mjpeg: true)
let compressed = CameraStreamFormat(pixel: .h264, width: 640, height: 480, interval: 333_333)
let compressedMode = SimulatedCamera.Mode(
  format: 3, frame: 1, width: 640, height: 480, mjpeg: false, h264: true)
