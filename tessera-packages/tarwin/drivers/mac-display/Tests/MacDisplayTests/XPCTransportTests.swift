import Dispatch
import Foundation
import HostedDeviceWire
import HostedMetalGPU
@testable import MacDisplay
import IOSurface
import Metal
import TarwinGPU
import XPC
import XCTest

@MainActor
private final class XPCGPUProbe: HostedGPUAccounting, HostedFenceSink {
  func charge(_ allocation: inout GpuAllocation, client: UInt64) -> Bool { true }
  func release(_ allocation: inout GpuAllocation, client: UInt64) -> Bool { true }
  func signal(_ value: UInt64) -> Bool { true }
  func disconnect() {}
}

private final class AnonymousXPCPair {
  private final class AcceptedBox: @unchecked Sendable {
    let lock = NSLock()
    var connection: xpc_connection_t?
  }

  let listener: xpc_connection_t
  let client: xpc_connection_t
  private let acceptedBox: AcceptedBox

  init() {
    let queue = DispatchQueue(label: "tarwin.display.xpc.test", qos: .userInteractive)
    let acceptedBox = AcceptedBox()
    let listenerConnection = xpc_connection_create(nil, queue)
    xpc_connection_set_event_handler(listenerConnection) { event in
      guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
      xpc_connection_set_event_handler(event) { _ in }
      acceptedBox.lock.lock()
      acceptedBox.connection = event
      acceptedBox.lock.unlock()
    }
    xpc_connection_resume(listenerConnection)
    listener = listenerConnection
    client = xpc_connection_create_from_endpoint(xpc_endpoint_create(listenerConnection))
    self.acceptedBox = acceptedBox
  }

  func acceptedConnection() -> xpc_connection_t? {
    acceptedBox.lock.lock()
    defer { acceptedBox.lock.unlock() }
    return acceptedBox.connection
  }

  /// XPC only materializes an anonymous listener peer after the client has
  /// both resumed and put bytes in flight. This malformed dictionary is dropped
  /// by the receiving display wire; it is connection establishment evidence only.
  func primeClient() {
    xpc_connection_send_message(client, xpc_dictionary_create(nil, nil, 0))
  }

  func close() {
    xpc_connection_cancel(client)
    xpc_connection_cancel(listener)
  }
}

final class XPCTransportTests: XCTestCase {
  func testAuthenticatedPeerInitializerInstallsRequirementBeforeStart() throws {
    let entitlement = try XCTUnwrap(
      HostedPeerEntitlementQuery.bool("dev.tessera.tarwin.display", is: true))
    let requirement = try XCTUnwrap(HostedXPCPeerRequirement(
      teamIdentifier: "8XCUU22SN2", signingIdentifier: "dev.tessera.tarwind",
      entitlements: [entitlement]))
    let connection = xpc_connection_create_mach_service(
      "dev.tessera.tarwind.display-peer-requirement-test.invalid", nil, 0)
    let peer = MacDisplayXPCPeer(connection: connection, requiring: requirement)
    XCTAssertNotNil(peer)
    peer?.start()
    peer?.close()
  }

  private func makeSurface(width: Int = 16, height: Int = 16) throws -> IOSurface {
    try XCTUnwrap(IOSurface(properties: [
      .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: 0x42475241,
    ]))
  }

  func testFrameAndControlMessagesRoundTripExactly() throws {
    let surface = try makeSurface()
    let id = HostedFrameID(output: 3, generation: 4, serial: 5)
    let frameMessage = try XCTUnwrap(MacDisplayXPCWire.frameMessage(HostedOutputFrame(id: id, surface: surface)))
    guard case .frame(let frame)? = MacDisplayXPCWire.decode(frameMessage) else {
      return XCTFail("frame message did not decode")
    }
    XCTAssertEqual(frame.id, id)
    XCTAssertEqual(frame.surface.surfaceID, surface.surfaceID)
    XCTAssertEqual(frame.surface.width, 16)
    XCTAssertEqual(frame.surface.height, 16)

    let mode = try XCTUnwrap(
      HostedOutputMode(output: 3, generation: 4, width: 640, height: 480, scale: 2, refreshHz: 60))
    guard case .mode(let decodedMode)? = MacDisplayXPCWire.decode(MacDisplayXPCWire.modeMessage(mode)) else {
      return XCTFail("mode message did not decode")
    }
    XCTAssertEqual(decodedMode, mode)

    let timing = MacDisplayTiming(output: 3, generation: 4, deadline: 100, targetPresentation: 120)
    let timingMessage = try XCTUnwrap(MacDisplayXPCWire.timingMessage(timing))
    guard case .timing(let decodedTiming)? = MacDisplayXPCWire.decode(timingMessage) else {
      return XCTFail("timing message did not decode")
    }
    XCTAssertEqual(decodedTiming.output, 3)
    XCTAssertEqual(decodedTiming.generation, 4)
    XCTAssertEqual(decodedTiming.deadline, 100)
    XCTAssertEqual(decodedTiming.targetPresentation, 120)

    for presentation in [HostedPresentation.presented(id, time: 12.5), .discarded(id)] {
      let message = try XCTUnwrap(MacDisplayXPCWire.presentationMessage(presentation))
      guard case .presentation(let decoded)? = MacDisplayXPCWire.decode(message) else {
        return XCTFail("presentation message did not decode")
      }
      XCTAssertEqual(decoded, presentation)
    }

    let removalMessage = try XCTUnwrap(MacDisplayXPCWire.removalMessage(output: 3, generation: 4))
    guard case .removal(let output, let generation)? = MacDisplayXPCWire.decode(removalMessage) else {
      return XCTFail("removal message did not decode")
    }
    XCTAssertEqual(output, 3)
    XCTAssertEqual(generation, 4)

    let seedMessage = try XCTUnwrap(MacDisplayXPCWire.generationSeedMessage(output: 3, seed: 9))
    guard case .generationSeed(let seedOutput, let seed)? = MacDisplayXPCWire.decode(seedMessage) else {
      return XCTFail("generation seed message did not decode")
    }
    XCTAssertEqual(seedOutput, 3)
    XCTAssertEqual(seed, 9)
  }

  func testMalformedWireMessagesAreRejectedBeforeState() throws {
    let surface = try makeSurface()
    let id = HostedFrameID(output: 3, generation: 4, serial: 5)
    let frameMessage = try XCTUnwrap(MacDisplayXPCWire.frameMessage(HostedOutputFrame(id: id, surface: surface)))
    let badSerial = try XCTUnwrap(xpc_copy(frameMessage))
    xpc_dictionary_set_uint64(badSerial, "tw.display.serial", 0)
    XCTAssertNil(MacDisplayXPCWire.decode(badSerial))

    let badVersion = try XCTUnwrap(xpc_copy(frameMessage))
    xpc_dictionary_set_uint64(badVersion, "tw.display.version", 2)
    XCTAssertNil(MacDisplayXPCWire.decode(badVersion))

    let noSurface = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_uint64(noSurface, "tw.display.version", 1)
    xpc_dictionary_set_uint64(noSurface, "tw.display.kind", 1)
    xpc_dictionary_set_uint64(noSurface, "tw.display.output", 3)
    xpc_dictionary_set_uint64(noSurface, "tw.display.generation", 4)
    xpc_dictionary_set_uint64(noSurface, "tw.display.serial", 5)
    XCTAssertNil(MacDisplayXPCWire.decode(noSurface))

    XCTAssertNil(MacDisplayXPCWire.presentationMessage(.presented(id, time: 0)))
    XCTAssertNil(MacDisplayXPCWire.presentationMessage(.presented(id, time: .infinity)))
    XCTAssertNil(MacDisplayXPCWire.timingMessage(
      MacDisplayTiming(output: 3, generation: 4, deadline: 10, targetPresentation: 9)))
  }

  @MainActor
  func testXPCCarriesAnIOSurfaceFrame() async throws {
    let pair = AnonymousXPCPair()
    defer { pair.close() }
    let client = MacDisplayXPCPeer(connection: pair.client)
    client.start()
    pair.primeClient()
    let serverConnection = try await poll("anonymous XPC peer was not accepted") {
      pair.acceptedConnection()
    }
    let server = MacDisplayXPCPeer(connection: serverConnection)
    let lock = NSLock()
    var receivedStorage: HostedOutputFrame?
    server.onFrame = { frame in
      lock.lock()
      receivedStorage = frame
      lock.unlock()
    }
    server.start()
    defer {
      client.close()
      server.close()
    }

    let surface = try makeSurface(width: 8, height: 8)
    let id = HostedFrameID(output: 9, generation: 2, serial: 1)
    XCTAssertTrue(client.send(frame: HostedOutputFrame(id: id, surface: surface)))
    let received = try await poll("XPC frame did not arrive") {
      lock.lock()
      defer { lock.unlock() }
      return receivedStorage
    }
    XCTAssertEqual(received.id, id)
    XCTAssertEqual(received.surface.surfaceID, surface.surfaceID)
    XCTAssertEqual(received.surface.width, 8)
    XCTAssertEqual(received.surface.height, 8)
  }

  @MainActor
  func testConnectionLossDrainsOfferedFrameAtGPU() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let pair = AnonymousXPCPair()
    defer { pair.close() }
    let client = MacDisplayXPCPeer(connection: pair.client)
    let probe = XPCGPUProbe()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: probe))
    let driver = try XCTUnwrap(MacDisplayXPCGPUTransport(gpu: gpu, compositor: 7, peer: client))
    pair.primeClient()
    let serverConnection = try await poll("anonymous XPC peer was not accepted") {
      pair.acceptedConnection()
    }
    let server = MacDisplayXPCPeer(connection: serverConnection)
    server.start()
    defer {
      driver.peer.close()
      server.close()
    }

    let mode = try XCTUnwrap(
      HostedOutputMode(output: 41, generation: 1, width: 16, height: 16, scale: 1, refreshHz: 60))
    XCTAssertTrue(gpu.configure(mode, compositor: 7))
    XCTAssertTrue(gpu.compose(output: 41, generation: 1, compositor: 7, importedPlacements: []))
    let copy = try await poll("empty composition was not collected") {
      driver.offerCompletedFrame(output: 41)
    }
    let frame = try XCTUnwrap(copy.frame)
    var acknowledgements: [(HostedPresentation, Bool)] = []
    driver.presentationHandler = { acknowledgements.append(($0, $1)) }
    server.close()

    let acknowledgement = try await poll("connection loss did not drain the offered frame") {
      acknowledgements.first
    }
    XCTAssertEqual(acknowledgement.0, .discarded(frame.id))
    XCTAssertTrue(acknowledgement.1)
    XCTAssertNil(gpu.hit(output: 41, generation: 1, x: 0, y: 0))
  }

  @MainActor
  func testReplacementOutputRecoversFromDriverGenerationSeed() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let pair = AnonymousXPCPair()
    defer { pair.close() }
    let driverPeer = MacDisplayXPCPeer(connection: pair.client)
    let probe = XPCGPUProbe()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: probe))
    let driver = try XCTUnwrap(MacDisplayXPCGPUTransport(gpu: gpu, compositor: 7, peer: driverPeer))
    pair.primeClient()
    let serverConnection = try await poll("anonymous XPC peer was not accepted") {
      pair.acceptedConnection()
    }
    let scanout = MacDisplayXPCScanoutTransport(connection: serverConnection)
    defer {
      driver.peer.close()
      scanout.peer.close()
    }

    let output = try XCTUnwrap(scanout.makeOutput(id: 31, device: device))
    XCTAssertTrue(output.updateMode(width: 64, height: 64, scale: 1, refreshHz: 60))
    let firstGeneration = try await poll("driver did not configure the first mode") {
      driver.mode(forOutput: 31)?.generation
    }
    XCTAssertEqual(firstGeneration, 1)
    output.stop()
    _ = try await poll("driver did not retire the first mode") {
      driver.mode(forOutput: 31) == nil ? true : nil
    }

    let replacement = try XCTUnwrap(scanout.makeOutput(id: 31, device: device))
    XCTAssertEqual(replacement.generation, 0)
    XCTAssertTrue(replacement.updateMode(width: 64, height: 64, scale: 1, refreshHz: 60))
    let recoveredGeneration = try await poll("driver seed did not recover the replacement generation") {
      let generation = driver.mode(forOutput: 31)?.generation
      return generation == 2 ? generation : nil
    }
    XCTAssertEqual(recoveredGeneration, 2)
    XCTAssertEqual(replacement.generation, 2)
    replacement.stop()
  }

  @MainActor
  private func poll<T>(_ message: String, _ body: () -> T?) async throws -> T {
    let limit = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < limit {
      if let value = body() { return value }
      try await Task.sleep(for: .milliseconds(1))
    }
    XCTFail(message)
    throw CancellationError()
  }
}
