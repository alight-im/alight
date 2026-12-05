import Darwin
import Dispatch
import Foundation
import XPC
import XCTest
import HostedDeviceWire
import MacAudioWire
import MacAudioDriver
import MacAudioHost

private final class AnonymousXPCPair {
  private final class AcceptedBox: @unchecked Sendable {
    let lock = NSLock()
    var connection: xpc_connection_t?
  }

  let listener: xpc_connection_t
  let client: xpc_connection_t
  private let acceptedBox = AcceptedBox()

  init() {
    let queue = DispatchQueue(label: "tarwin.audio.xpc.test", qos: .userInteractive)
    let listener = xpc_connection_create(nil, queue)
    xpc_connection_set_event_handler(listener) { [acceptedBox] event in
      guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
      xpc_connection_set_event_handler(event) { _ in }
      acceptedBox.lock.lock()
      acceptedBox.connection = event
      acceptedBox.lock.unlock()
    }
    xpc_connection_resume(listener)
    self.listener = listener
    client = xpc_connection_create_from_endpoint(xpc_endpoint_create(listener))
  }

  func acceptedConnection() -> xpc_connection_t? {
    acceptedBox.lock.lock()
    defer { acceptedBox.lock.unlock() }
    return acceptedBox.connection
  }

  func primeClient() {
    xpc_connection_send_message(client, xpc_dictionary_create(nil, nil, 0))
  }

  func close() {
    xpc_connection_cancel(client)
    xpc_connection_cancel(listener)
  }
}

private final class PositionRecordingChannel: HostedDeviceChannel, @unchecked Sendable {
  var onReceive: ((UnsafeRawBufferPointer) -> Void)?
  private let underlying: XPCDeviceChannel
  private let lock = NSLock()
  private var positions: [AudioEndpoint: UInt64] = [:]

  init(_ underlying: XPCDeviceChannel) {
    self.underlying = underlying
    underlying.onReceive = { [weak self] bytes in self?.receiveFromPeer(bytes) }
  }

  private func receiveFromPeer(_ bytes: UnsafeRawBufferPointer) {
    if let frame = FrameView(bytes), frame.kind == AudioKind.position, frame.payload.count >= 12,
      let endpoint = AudioEndpoint(rawValue: UInt32(Wire.read(frame.payload, 0, 4))) {
      lock.lock()
      positions[endpoint] = Wire.read(frame.payload, 4, 8)
      lock.unlock()
    }
    onReceive?(bytes)
  }

  func position(_ endpoint: AudioEndpoint) -> UInt64? {
    lock.lock()
    defer { lock.unlock() }
    return positions[endpoint]
  }

  func send(frame bytes: UnsafeRawBufferPointer) { underlying.send(frame: bytes) }
  func close() { underlying.close() }
}

final class AudioLinkTests: XCTestCase {
  private let config = AudioConfiguration(sampleRate: 48000, channels: 2, format: .f32)!

  private func poll(_ message: String, until condition: @escaping () -> Bool) async {
    for _ in 0..<100 {
      if condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail(message)
  }

  func testManagedLinkCrossesXPCObjectTransportBeforeCommands() async throws {
    let pair = AnonymousXPCPair()
    defer { pair.close() }
    let clientChannel = XPCDeviceChannel(connection: pair.client)
    defer { clientChannel.close() }
    let driverChannel = PositionRecordingChannel(clientChannel)
    let driver = MacAudioDriver(channel: driverChannel)
    pair.primeClient()

    var peer: xpc_connection_t?
    for _ in 0..<100 where peer == nil {
      peer = pair.acceptedConnection()
      if peer == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
    let accepted = try XCTUnwrap(peer, "anonymous XPC listener did not accept a client")
    let serverChannel = XPCDeviceChannel(connection: accepted)
    defer { serverChannel.close() }
    let host = MacAudioHost(channel: serverChannel, useHAL: false, automaticPositions: false)
    defer { host.shutdown() }

    final class AttachBox: @unchecked Sendable {
      private let lock = NSLock()
      private var attachedEndpoint: AudioEndpoint?
      private var attachError: Error?

      func finish(endpoint: AudioEndpoint?, error: Error?) {
        lock.lock()
        attachedEndpoint = endpoint
        attachError = error
        lock.unlock()
      }

      func result() -> (AudioEndpoint?, Error?) {
        lock.lock()
        defer { lock.unlock() }
        return (attachedEndpoint, attachError)
      }
    }
    let attachBox = AttachBox()
    serverChannel.onObject = { object in
      do { attachBox.finish(endpoint: try host.attach(object), error: nil) }
      catch { attachBox.finish(endpoint: nil, error: error) }
    }

    let object = try driver.makeLink(.playback, configuration: config, capacity: 1024)
    let local = try XCTUnwrap(driver.snapshot(.playback).ring)
    XCTAssertTrue(clientChannel.send(object: object))
    await poll("typed XPC object did not attach in the host") {
      let (endpoint, error) = attachBox.result()
      return endpoint != nil || error != nil
    }
    let (attachedEndpoint, attachError) = attachBox.result()
    XCTAssertNil(attachError)
    XCTAssertEqual(attachedEndpoint, .playback)

    try driver.open(.playback)
    try driver.configure(.playback)
    try driver.start(.playback)
    await poll("ordered command frames did not start the remotely attached processor") {
      host.playback?.running.load(ordering: .acquiring) == true
    }

    let remote = try XCTUnwrap(host.playback)
    let input: [Float] = [0.25,-0.5,0.75,-1]
    input.withUnsafeBufferPointer { XCTAssertEqual(local.write($0, frames: 2), 2) }
    var output = [Float](repeating: 99, count: 4)
    output.withUnsafeMutableBufferPointer { XCTAssertEqual(remote.render(into: $0, frames: 2, timestampNs: 42), 2) }
    XCTAssertEqual(output, input)
    host.flushPositions()
    await poll("position publication did not cross the same XPC channel") {
      driverChannel.position(.playback) == 2
    }
  }

  func testMappedLinkAndLifecycle() throws {
    let (a,b) = LoopbackChannel.pair()
    let driver = MacAudioDriver(channel: a)
    let host = MacAudioHost(channel: b, useHAL: false, automaticPositions: false)
    defer { host.shutdown() }
    XCTAssertNil(host.playback)
    XCTAssertThrowsError(try driver.configure(.playback))
    XCTAssertThrowsError(try driver.makeLink(.playback, configuration: config, capacity: 3))
    let object = try driver.makeLink(.playback, configuration: config, capacity: 1024)
    XCTAssertEqual(xpc_dictionary_get_uint64(object, "tw.endpoint"), 1)
    var mapped: UnsafeMutableRawPointer?
    let mappedCount = xpc_shmem_map(xpc_dictionary_get_value(object, "tw.shmem")!, &mapped)
    let mappedAddress = try XCTUnwrap(mapped)
    defer { munmap(mappedAddress, mappedCount) }
    XCTAssertEqual(mappedCount % Int(getpagesize()), 0)
    XCTAssertGreaterThanOrEqual(mappedCount, AudioRing.requiredBytes(capacity: 1024, configuration: config)!)
    let local = try XCTUnwrap(driver.snapshot(.playback).ring)
    XCTAssertEqual(UInt(bitPattern: local.region) % UInt(getpagesize()), 0)
    XCTAssertEqual(try host.attach(object), .playback)
    var remote: AudioProcessor? = try XCTUnwrap(host.playback)
    XCTAssertNotEqual(local.region, remote!.ring.region)
    weak let oldProcessor = remote
    for operation in [0,1,2] {
      if operation == 0 { try driver.open(.playback) }
      if operation == 1 { try driver.configure(.playback) }
      if operation == 2 { try driver.start(.playback) }
      XCTAssertEqual(driver.lastStatus, 0)
    }
    XCTAssertThrowsError(try driver.makeLink(.playback, configuration: config, capacity: 1024))
    let input: [Float] = [0.25,-0.5,0.75,-1]
    input.withUnsafeBufferPointer { XCTAssertEqual(local.write($0, frames: 2), 2) }
    var output = [Float](repeating: 99, count: 4)
    output.withUnsafeMutableBufferPointer { XCTAssertEqual(remote!.render(into: $0, frames: 2, timestampNs: 42), 2) }
    XCTAssertEqual(output, input); XCTAssertEqual(local.availableFrames, 0)
    host.flushPositions(); XCTAssertEqual(driver.playbackPosition, 2)
    try driver.stop(.playback)
    XCTAssertEqual(driver.lastStatus, 0)
    XCTAssertNil(driver.snapshot(.playback).ring); XCTAssertNil(host.playback)
    XCTAssertFalse(remote!.running.load(ordering: .acquiring))
    remote = nil; XCTAssertNil(oldProcessor)
    XCTAssertThrowsError(try driver.start(.playback))
    XCTAssertThrowsError(try driver.configure(.playback))
    driver.close(.playback)
    XCTAssertEqual(driver.snapshot(.playback).state, .closed)
    let replacement = try driver.makeLink(.playback, configuration: config, capacity: 2048)
    try host.attach(replacement)
    try driver.open(.playback); try driver.configure(.playback); try driver.start(.playback)
    XCTAssertEqual(driver.lastStatus, 0)
    weak let ring = driver.snapshot(.playback).ring
    weak let processor = host.playback
    driver.close(.playback)
    XCTAssertEqual(driver.lastStatus, 0)
    XCTAssertNil(ring); XCTAssertNil(processor); XCTAssertNil(host.playback)
    XCTAssertNil(driver.snapshot(.playback).ring)
  }

  func testInvalidAttachAndMissingProcessorReplies() throws {
    let (a,b) = LoopbackChannel.pair()
    let host = MacAudioHost(channel: b, useHAL: false, automaticPositions: false)
    defer { host.shutdown() }
    XCTAssertThrowsError(try host.attach(xpc_string_create("not a link")))
    XCTAssertThrowsError(try host.attach(xpc_dictionary_create(nil,nil,0)))
    let link = try AudioLink(endpoint: .capture, configuration: config, capacity: 8)
    try host.attach(link.object)
    let original = host.capture
    let bad = xpc_copy(link.object)!
    xpc_dictionary_set_uint64(bad, "tw.capacity", 16)
    XCTAssertThrowsError(try host.attach(bad))
    XCTAssertTrue(host.capture === original)
    xpc_dictionary_set_uint64(bad, "tw.endpoint", UInt64.max)
    XCTAssertThrowsError(try host.attach(bad))
    xpc_dictionary_set_uint64(bad, "tw.endpoint", 2)
    xpc_dictionary_set_value(bad, "tw.shmem", xpc_string_create("not memory"))
    XCTAssertThrowsError(try host.attach(bad))
    host.detach(.capture); XCTAssertNil(host.capture)
    var statuses: [(UInt64,UInt32,UInt16,UInt16)] = []
    a.onReceive = { bytes in
      guard let frame = FrameView(bytes), frame.kind == AudioKind.status else { return }
      statuses.append((frame.sequence, UInt32(Wire.read(frame.payload,0,4)),
        UInt16(Wire.read(frame.payload,4,2)), UInt16(Wire.read(frame.payload,6,2))))
    }
    for kind in [AudioKind.open, AudioKind.configure, AudioKind.start, AudioKind.close] {
      AudioWire.send(a, kind: kind, sequence: 99, payloadSize: 4) { Wire.write(1,to:$0,at:0,width:4) }
      XCTAssertEqual(statuses.last?.0, 99); XCTAssertEqual(statuses.last?.1, 1)
      XCTAssertEqual(statuses.last?.2, kind); XCTAssertEqual(statuses.last?.3, 2)
    }
    AudioWire.send(a, kind: AudioKind.open, payloadSize: 0) { _ in }
    XCTAssertEqual(statuses.last?.3, 1)
    AudioWire.send(a, kind: AudioKind.open, payloadSize: 4) { Wire.write(99,to:$0,at:0,width:4) }
    XCTAssertEqual(statuses.last?.1, 99); XCTAssertEqual(statuses.last?.3, 1)
  }

  func testAttachReplacementAndManagedRestart() throws {
    let (a,b) = LoopbackChannel.pair()
    let driver = MacAudioDriver(channel: a)
    let original = MacAudioHost(channel: b, useHAL: false, automaticPositions: false)
    let object = try driver.makeLink(.playback, configuration: config, capacity: 8)
    try original.attach(object)
    var old: AudioProcessor? = original.playback
    weak let oldRing = driver.snapshot(.playback).ring
    try driver.open(.playback); try driver.configure(.playback); try driver.start(.playback)
    try driver.setVolume(0.25); try driver.setMuted(true)
    XCTAssertThrowsError(try driver.restore(on: a))
    XCTAssertTrue(old!.running.load(ordering: .acquiring))
    original.shutdown()
    let (c,d) = LoopbackChannel.pair()
    let replacement = MacAudioHost(channel: d, useHAL: false, automaticPositions: false)
    defer { replacement.shutdown() }
    var attached = 0
    try driver.restore(on: c) { object in attached += 1; try replacement.attach(object) }
    XCTAssertEqual(attached, 1); XCTAssertNil(oldRing)
    XCTAssertEqual(driver.snapshot(.playback).ring?.availableFrames, 0)
    XCTAssertEqual(driver.snapshot(.playback).state, .running)
    XCTAssertEqual(driver.lastStatus, 0)
    XCTAssertTrue(replacement.playback!.muted.load(ordering: .acquiring))
    XCTAssertEqual(Float(bitPattern: replacement.playback!.gainBits.load(ordering: .acquiring)), 0.25)
    old = nil
    let replacementObject = try AudioLink(endpoint: .playback, configuration: config, capacity: 16)
    weak let previous = replacement.playback
    try replacement.attach(replacementObject.object)
    XCTAssertNil(previous)
    XCTAssertFalse(replacement.playback!.running.load(ordering: .acquiring))
    driver.close(.playback)
    XCTAssertNil(driver.snapshot(.playback).ring); XCTAssertNil(replacement.playback)
  }

  func testFailedRestartAttachReleasesLinks() throws {
    let (a,b) = LoopbackChannel.pair()
    let driver = MacAudioDriver(channel: a)
    let original = MacAudioHost(channel: b, useHAL: false, automaticPositions: false)
    try original.attach(driver.makeLink(.playback, configuration: config, capacity: 8))
    try driver.open(.playback); try driver.configure(.playback); try driver.start(.playback)
    weak let oldRing = driver.snapshot(.playback).ring
    original.shutdown()
    let (c,d) = LoopbackChannel.pair()
    let replacement = MacAudioHost(channel: d, useHAL: false, automaticPositions: false)
    defer { replacement.shutdown() }
    var called = false
    XCTAssertThrowsError(try driver.restore(on: c) { _ in called = true; throw AudioError.configuration })
    XCTAssertTrue(called); XCTAssertNil(oldRing)
    XCTAssertNil(driver.snapshot(.playback).ring)
    try replacement.attach(driver.makeLink(.playback, configuration: config, capacity: 8))
    try driver.open(.playback); try driver.configure(.playback); try driver.start(.playback)
    XCTAssertEqual(driver.lastStatus, 0)
    try driver.stop(.playback)
    try driver.restore(on: c)
    XCTAssertEqual(driver.snapshot(.playback).state, .stopped)
    XCTAssertNil(driver.snapshot(.playback).ring)
  }

  func testEmptyLinkedPlaybackAndCaptureRoundTrip() throws {
    let (a,b) = LoopbackChannel.pair()
    let driver = MacAudioDriver(channel: a)
    let host = MacAudioHost(channel: b, useHAL: false, automaticPositions: false)
    defer { host.shutdown() }
    for endpoint in AudioEndpoint.allCases {
      try host.attach(driver.makeLink(endpoint, configuration: config, capacity: 8))
      try driver.open(endpoint); try driver.configure(endpoint); try driver.start(endpoint)
      XCTAssertEqual(driver.lastStatus, 0)
    }
    var output = [Float](repeating: 99, count: 4)
    output.withUnsafeMutableBufferPointer { XCTAssertEqual(host.playback!.render(into: $0, frames: 2, timestampNs: 10), 0) }
    XCTAssertEqual(output, [0,0,0,0])
    let input: [Float] = [0.25,-0.25,0.5,-0.5]
    input.withUnsafeBufferPointer { XCTAssertEqual(host.capture!.capture($0, frames: 2, timestampNs: 11), 2) }
    output.withUnsafeMutableBufferPointer { XCTAssertEqual(driver.snapshot(.capture).ring!.read(into: $0, frames: 2), 2) }
    XCTAssertEqual(output, input)
    host.flushPositions(); XCTAssertEqual(driver.capturePosition, 2)
    try driver.drain()
    output.withUnsafeMutableBufferPointer { _ = host.playback!.render(into: $0, frames: 2, timestampNs: 12) }
    host.flushPositions()
    XCTAssertNil(host.playback); XCTAssertNil(driver.snapshot(.playback).ring)
    XCTAssertEqual(driver.snapshot(.playback).state, .stopped)
  }
}
