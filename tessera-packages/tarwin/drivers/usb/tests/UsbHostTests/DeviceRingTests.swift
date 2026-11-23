import Foundation
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import XCTest

/// The `UsbDevice` family over a ring: a class driver's requests travel a
/// real A.4 ring pair to the host side, which drives QEMU's xHCI.
final class DeviceRingTests: XCTestCase {
  /// One class driver's connection: its ring, its transfer region and both ends.
  private final class Link {
    let ring = RingMemory()
    let bytes: UnsafeMutableRawBufferPointer
    let region: UsbTransferRegion
    var client: UsbDeviceRingClient
    let session: UsbDeviceRingSession
    let host: UsbDeviceRingHost
    let controller: XHCIController
    let machine: Machine
    var others: [UsbCompletion] = []

    init(
      _ machine: Machine, _ controller: XHCIController, _ host: UsbDeviceRingHost,
      device: UsbDeviceInfo, scope: UsbRingScope = .device, regionBytes: Int = 1 << 16
    ) throws {
      bytes = .allocate(byteCount: regionBytes, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      region = UsbTransferRegion(bytes)
      session = try host.open(device: device, scope: scope, ring: ring.view, region: region).get()
      client = UsbDeviceRingClient(ring: ring.view)!
      self.host = host
      self.controller = controller
      self.machine = machine
    }
    deinit { bytes.deallocate() }

    /// One turn of the driver's loop.
    @discardableResult func turn() throws -> UsbRingPump {
      let serviced = try controller.service().get()
      others += host.deliver(serviced.completions)
      return host.pump(session)
    }
    func drain() -> [UsbRingCompletion] {
      var seen: [UsbRingCompletion] = []
      while let completion = client.next().completion { seen.append(completion) }
      return seen
    }
    /// Runs the loop until `count` completions have reached the client.
    func wait(_ count: Int, turns: Int = 400) throws -> [UsbRingCompletion] {
      var seen: [UsbRingCompletion] = []
      for _ in 0..<turns {
        try turn()
        seen += drain()
        if seen.count >= count { return seen }
        machine.wait(microseconds: 1000)
      }
      return seen
    }
  }

  private func bringUp(_ devices: [String], extra: [String] = []) throws -> (
    Machine, XHCIController, UsbDeviceRingHost, [UsbDeviceInfo]
  ) {
    let machine = try Machine(devices: devices, extra: extra)
    let controller = try XHCIController(registers: machine.registers, memory: machine, delay: machine)
    let attached = try controller.service().get().events.compactMap { event -> UsbDeviceInfo? in
      if case .attached(let info) = event { return info }
      return nil
    }
    XCTAssertEqual(attached.count, devices.count)
    return (machine, controller, UsbDeviceRingHost(controller: controller), attached)
  }
  private func sent(_ step: RingStep, file: StaticString = #filePath, line: UInt = #line) {
    guard case .transferred = step else {
      return XCTFail("the request ring refused a record: \(step)", file: file, line: line)
    }
  }
  private let deviceDescriptor = UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0)

  func testControlAndInterruptTransfersTravelTheRing() throws {
    let (machine, controller, host, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let keyboard = devices[0]
    let link = try Link(machine, controller, host, device: keyboard)
    let input = try XCTUnwrap(
      keyboard.configuration.interfaces.first?.endpoints.first { $0.isInput })

    // A control read lands in the region where the request said.
    sent(link.client.control(deviceDescriptor, offset: 256, length: 18, tag: 0xabcd_0000_0000_0001))
    let read = try link.wait(1)
    XCTAssertEqual(read.map(\.tag), [0xabcd_0000_0000_0001])
    XCTAssertEqual(read.first?.status, .completed)
    XCTAssertEqual(read.first?.transferred, 18)
    let direct = try controller.control(slot: keyboard.slot, deviceDescriptor, .input(length: 18)).get()
    XCTAssertEqual(link.region.read(offset: 256, count: 18), direct.data)
    XCTAssertEqual(link.region.read(offset: 256 + 18, count: 8), [UInt8](repeating: 0, count: 8))

    // A control write takes its data from the region: SET_REPORT lights a
    // keyboard LED, and GET_REPORT is not needed to see the device took it.
    link.region.write(offset: 512, [0x02])
    sent(
      link.client.control(
        UsbSetup(requestType: 0x21, request: 9, value: 0x0200, index: 0), offset: 512, length: 1,
        tag: 2))
    XCTAssertEqual(try link.wait(1).map(\.status), [.completed])

    // Interrupt transfers wait in the controller until the device has a report.
    sent(link.client.transfer(endpoint: input.address, offset: 1024, length: 8, tag: 3))
    sent(link.client.transfer(endpoint: input.address, offset: 1032, length: 8, tag: 4))
    try link.turn()
    XCTAssertTrue(link.drain().isEmpty)
    XCTAssertEqual(link.session.outstanding, 2)
    try machine.key("q", down: true)
    machine.wait(microseconds: 20_000)
    try machine.key("q", down: false)
    let reports = try link.wait(2)
    XCTAssertEqual(reports.map(\.tag), [3, 4])
    XCTAssertEqual(reports.map(\.status), [.completed, .completed])
    XCTAssertEqual(reports.map(\.transferred), [8, 8])
    XCTAssertGreaterThanOrEqual(reports[1].microframe, reports[0].microframe)
    XCTAssertGreaterThan(reports[0].microframe, 0)
    let down = try XCTUnwrap(link.region.read(offset: 1024, count: 8))
    let up = try XCTUnwrap(link.region.read(offset: 1032, count: 8))
    XCTAssertNotEqual(down[2], 0)  // a key is held in the first report
    XCTAssertEqual(up, [UInt8](repeating: 0, count: 8))
    XCTAssertEqual(link.session.outstanding, 0)

    // A stall reaches the client as a stall, and the endpoint stays usable.
    sent(
      link.client.control(
        UsbSetup(requestType: 0x80, request: 6, value: 0x7f00, index: 0), offset: 0, length: 64,
        tag: 5))
    sent(link.client.control(deviceDescriptor, offset: 0, length: 18, tag: 6))
    XCTAssertEqual(try link.wait(2).map(\.status), [.stalled, .completed])

    // Cancelling gives back what was queued, then says it is done.
    sent(link.client.transfer(endpoint: input.address, offset: 1024, length: 8, tag: 7))
    try link.turn()
    sent(link.client.cancel(endpoint: input.address, tag: 8))
    let cancelled = try link.wait(2)
    XCTAssertEqual(Set(cancelled.map(\.tag)), [7, 8])
    XCTAssertEqual(cancelled.first { $0.tag == 7 }?.status, .cancelled)
    XCTAssertEqual(cancelled.first { $0.tag == 8 }?.status, .completed)
    // The driver's own transfers are not the ring's.
    XCTAssertTrue(link.others.isEmpty)
    try controller.submit(slot: keyboard.slot, endpoint: input.address, .input(length: 8), tag: 77).get()
    try controller.cancel(slot: keyboard.slot, endpoint: input.address).get()
    try link.turn()
    XCTAssertEqual(link.others.map(\.tag), [77])
    XCTAssertTrue(link.drain().isEmpty)
  }

  func testBulkStreamsTravelTheRing() throws {
    let machine = try Machine(extra: StreamTests.uas())
    defer { machine.stop() }
    let controller = try XHCIController(registers: machine.registers, memory: machine, delay: machine)
    let disk = try XCTUnwrap(
      try controller.service().get().events.compactMap { event -> UsbDeviceInfo? in
        if case .attached(let info) = event { return info }
        return nil
      }.first)
    let host = UsbDeviceRingHost(controller: controller)
    let link = try Link(machine, controller, host, device: disk)

    // The class driver switches its three stream pipes over and is told
    // how many streams each has.
    let pipes = [StreamTests.status, StreamTests.dataIn, StreamTests.dataOut]
    for (index, endpoint) in pipes.enumerated() {
      sent(link.client.enableStreams(endpoint: endpoint, count: 8, tag: UInt64(index)))
    }
    let switched = try link.wait(3)
    XCTAssertEqual(switched.map(\.status), [.completed, .completed, .completed])
    let streams = try XCTUnwrap(switched.first?.transferred)
    XCTAssertGreaterThan(streams, 1)
    XCTAssertEqual(Set(switched.map(\.transferred)), [streams])
    XCTAssertEqual(controller.streamCount(slot: disk.slot, endpoint: StreamTests.status), Int(streams))
    // The command pipe has none to give, and a stream the endpoint lacks
    // is refused before the bus.
    sent(link.client.enableStreams(endpoint: StreamTests.command, count: 8, tag: 10))
    sent(
      link.client.transfer(
        endpoint: StreamTests.status, offset: 0, length: 64, stream: UInt16(streams) + 1, tag: 11))
    let refused = try link.wait(2)
    XCTAssertEqual(refused.map(\.status), [.rejected, .rejected])

    // One command on the last stream: status at 0, data at 256, the
    // command unit at 512.
    let stream = UInt16(streams)
    link.region.write(offset: 512, StreamTests.commandUnit(tag: stream, StreamTests.inquiry))
    sent(link.client.transfer(endpoint: StreamTests.status, offset: 0, length: 64, stream: stream, tag: 20))
    sent(link.client.transfer(endpoint: StreamTests.dataIn, offset: 256, length: 36, stream: stream, tag: 21))
    sent(link.client.transfer(endpoint: StreamTests.command, offset: 512, length: 32, tag: 22))
    let done = try link.wait(3)
    XCTAssertEqual(Set(done.map(\.tag)), [20, 21, 22])
    XCTAssertTrue(done.allSatisfy { $0.status == .completed })
    XCTAssertEqual(done.first { $0.tag == 21 }?.transferred, 36)
    XCTAssertEqual(
      String(decoding: try XCTUnwrap(link.region.read(offset: 256 + 8, count: 4)), as: UTF8.self),
      "QEMU")
    let unit = try XCTUnwrap(link.region.read(offset: 0, count: 7))
    XCTAssertEqual(unit[0], 3)
    XCTAssertEqual(UInt16(unit[2]) << 8 | UInt16(unit[3]), stream)
    XCTAssertEqual(unit[6], 0)

    // A driver that goes away leaves the endpoints as the next one expects
    // them: without streams.
    sent(link.client.transfer(endpoint: StreamTests.status, offset: 0, length: 64, stream: 1, tag: 30))
    try link.turn()
    host.close(link.session)
    for endpoint in pipes {
      XCTAssertEqual(controller.streamCount(slot: disk.slot, endpoint: endpoint), 0)
    }
    let next = try Link(machine, controller, host, device: disk)
    sent(next.client.enableStreams(endpoint: StreamTests.status, count: 8, tag: 40))
    XCTAssertEqual(try next.wait(1).first?.transferred, streams)
  }

  func testAnIsochronousStreamTravelsTheRing() throws {
    let capture = FileManager.default.temporaryDirectory.appendingPathComponent(
      "usbhost-" + UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: capture) }
    let (machine, controller, host, devices) = try bringUp(
      ["usb-audio,bus=xhci.0,port=1,audiodev=snd"],
      extra: ["-audiodev", "wav,id=snd,path=\(capture.path),out.frequency=48000"])
    defer { machine.stop() }
    let speaker = devices[0]
    let streaming = try XCTUnwrap(
      speaker.configuration.interfaces.first {
        $0.endpoints.contains { $0.transferType == .isochronous && !$0.isInput }
      })
    let endpoint = try XCTUnwrap(streaming.endpoints.first { $0.transferType == .isochronous })
    let packet = Int(endpoint.maxPacketBytes)
    // The streaming interface's own class driver: it holds that interface only.
    let link = try Link(machine, controller, host, device: speaker, scope: .interfaces([streaming.number]))

    sent(link.client.setInterface(streaming.number, alternate: streaming.alternateSetting, tag: 1))
    XCTAssertEqual(try link.wait(1).map(\.status), [.completed])
    XCTAssertEqual(
      controller.alternateSetting(slot: speaker.slot, interface: streaming.number),
      streaming.alternateSetting)

    // Two transfers of eight packets; data at 4096, packet tables at 0 and 64.
    var state: UInt64 = 99
    let samples = (0..<16 * packet).map { _ -> UInt8 in
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return UInt8(truncatingIfNeeded: state >> 33)
    }
    link.region.write(offset: 4096, samples)
    for transfer in 0..<2 {
      for index in 0..<8 {
        link.region.setWord(UInt32(packet), at: UInt32(64 * transfer + 4 * index))
      }
      sent(
        link.client.isochronous(
          endpoint: endpoint.address, offset: UInt32(4096 + transfer * 8 * packet),
          length: UInt32(8 * packet), packets: 8, table: UInt32(64 * transfer),
          tag: UInt64(10 + transfer)))
    }
    let done = try link.wait(2)
    XCTAssertEqual(done.map(\.tag), [10, 11])
    XCTAssertEqual(done.map(\.status), [.completed, .completed])
    XCTAssertEqual(done.map(\.transferred), [UInt32(8 * packet), UInt32(8 * packet)])
    for transfer in 0..<2 {
      for index in 0..<8 {
        let word = try XCTUnwrap(link.region.word(at: UInt32(64 * transfer + 4 * index)))
        XCTAssertEqual(
          UsbRingPacket(word: word), UsbRingPacket(word: UInt32(packet)),
          "packet \(index) of transfer \(transfer)")
      }
    }
    machine.wait(microseconds: 200_000)
    machine.stop()
    let heard = Array(try Data(contentsOf: capture).dropFirst(44))
    XCTAssertEqual(heard.count, samples.count)
    func pcm(_ bytes: [UInt8]) -> [Double] {
      stride(from: 0, to: bytes.count - 1, by: 2).map {
        Double(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8))
      }
    }
    let played = pcm(heard)
    let wanted = pcm(samples)
    let gain = played.map(abs).reduce(0, +) / wanted.map(abs).reduce(0, +)
    XCTAssertGreaterThan(gain, 0.25)
    XCTAssertEqual(zip(played, wanted).filter { abs($0 - $1 * gain) > 4 }.count, 0)
  }

  func testRequestsOutsideTheSessionsAuthorityOrRegionNeverReachTheDevice() throws {
    let (machine, controller, host, devices) = try bringUp([
      "usb-audio,bus=xhci.0,port=1", "usb-hub,bus=xhci.0,port=2",
    ])
    defer { machine.stop() }
    let speaker = try XCTUnwrap(devices.first { !$0.isHub })
    let hub = try XCTUnwrap(devices.first { $0.isHub })
    let streaming = try XCTUnwrap(
      speaker.configuration.interfaces.first { !$0.endpoints.isEmpty })
    let other = try XCTUnwrap(
      speaker.configuration.interfaces.first { $0.number != streaming.number })
    let endpoint = streaming.endpoints[0].address

    // The USB core keeps hubs; an interface scope names interfaces that exist.
    let spare = RingMemory()
    let nowhere = UsbTransferRegion(UnsafeMutableRawBufferPointer(start: nil, count: 0))
    guard case .failure = host.open(device: hub, scope: .device, ring: spare.view, region: nowhere)
    else { return XCTFail("a session was opened on a hub") }
    guard
      case .failure = host.open(
        device: speaker, scope: .interfaces([200]), ring: spare.view, region: nowhere)
    else { return XCTFail("a session was opened on an interface the device lacks") }
    XCTAssertEqual(host.sessionCount, 0)

    // The control interface's driver cannot reach the streaming interface.
    let narrow = try Link(machine, controller, host, device: speaker, scope: .interfaces([other.number]))
    sent(narrow.client.setInterface(streaming.number, alternate: streaming.alternateSetting, tag: 1))
    sent(narrow.client.transfer(endpoint: endpoint, offset: 0, length: 4, tag: 2))
    narrow.region.setWord(4, at: 0)
    sent(narrow.client.isochronous(endpoint: endpoint, offset: 64, length: 4, packets: 1, table: 0, tag: 3))
    sent(narrow.client.clearHalt(endpoint: endpoint, tag: 4))
    sent(narrow.client.cancel(endpoint: 0, tag: 5))
    // Requests addressed to the other interface, its endpoint, or the device as a whole.
    sent(
      narrow.client.control(
        UsbSetup(requestType: 0x21, request: 1, value: 0x0100, index: UInt16(streaming.number)),
        tag: 6))
    sent(
      narrow.client.control(
        UsbSetup(requestType: 0x22, request: 1, value: 0x0100, index: UInt16(endpoint)), tag: 7))
    sent(narrow.client.control(UsbSetup(requestType: 0x00, request: 3, value: 1, index: 0), tag: 8))
    sent(narrow.client.control(UsbSetup(requestType: 0x40, request: 1, value: 0, index: 0), tag: 9))
    let refused = try narrow.wait(9)
    XCTAssertEqual(refused.map(\.tag), Array(1...9))
    XCTAssertTrue(refused.allSatisfy { $0.status == .rejected })
    XCTAssertTrue(refused.allSatisfy { $0.detail == UsbRingRefusal.notPermitted.rawValue })
    XCTAssertEqual(controller.alternateSetting(slot: speaker.slot, interface: streaming.number), 0)
    // What it does own still works: reading descriptors, talking to its interface.
    sent(narrow.client.control(deviceDescriptor, offset: 0, length: 18, tag: 10))
    sent(
      narrow.client.control(
        UsbSetup(requestType: 0x81, request: 10, value: 0, index: UInt16(other.number)), offset: 32,
        length: 1, tag: 11))
    XCTAssertEqual(try narrow.wait(2).map(\.status), [.completed, .completed])

    // Even the device's own driver does not readdress or reconfigure it, or
    // move an interface behind the controller's back.
    let whole = try Link(machine, controller, host, device: speaker, regionBytes: 4096)
    sent(whole.client.control(UsbSetup(requestType: 0x00, request: 5, value: 9, index: 0), tag: 1))
    sent(whole.client.control(UsbSetup(requestType: 0x00, request: 9, value: 0, index: 0), tag: 2))
    sent(
      whole.client.control(
        UsbSetup(
          requestType: 0x01, request: 11, value: UInt16(streaming.alternateSetting),
          index: UInt16(streaming.number)), tag: 3))
    sent(
      whole.client.control(
        UsbSetup(requestType: 0x02, request: 1, value: 0, index: UInt16(endpoint)), tag: 4))
    let kept = try whole.wait(4)
    XCTAssertTrue(kept.allSatisfy { $0.detail == UsbRingRefusal.notPermitted.rawValue })

    // Ranges that leave the region are refused whole, in either direction,
    // and nothing beyond the region is read or written.
    sent(whole.client.control(deviceDescriptor, offset: 4090, length: 18, tag: 5))
    sent(whole.client.control(deviceDescriptor, offset: 0xffff_fff0, length: 18, tag: 6))
    sent(
      whole.client.control(
        UsbSetup(requestType: 0x21, request: 1, value: 0x0100, index: UInt16(streaming.number)),
        offset: 4095, length: 2, tag: 7))
    sent(whole.client.setInterface(streaming.number, alternate: streaming.alternateSetting, tag: 8))
    whole.region.setWord(4, at: 0)
    sent(whole.client.isochronous(endpoint: endpoint, offset: 4094, length: 4, packets: 1, table: 0, tag: 9))
    sent(whole.client.isochronous(endpoint: endpoint, offset: 64, length: 4, packets: 1, table: 4096, tag: 10))
    // A table whose lengths do not add up to the data, and one with no packets.
    sent(whole.client.isochronous(endpoint: endpoint, offset: 64, length: 8, packets: 1, table: 0, tag: 11))
    sent(whole.client.isochronous(endpoint: endpoint, offset: 64, length: 0, packets: 0, table: 0, tag: 12))
    // A setup packet whose length disagrees with the record's.
    sent(whole.client.control(deviceDescriptor, offset: 0, length: 18, tag: 13))
    let bounds = try whole.wait(9)
    XCTAssertEqual(bounds.map(\.tag), Array(5...13))
    let reasons = Dictionary(uniqueKeysWithValues: bounds.map { ($0.tag, $0) })
    for tag: UInt64 in [5, 6, 7, 9, 10] {
      XCTAssertEqual(reasons[tag]?.status, .rejected, "request \(tag)")
      XCTAssertEqual(reasons[tag]?.detail, UsbRingRefusal.outOfRegion.rawValue, "request \(tag)")
    }
    XCTAssertEqual(reasons[8]?.status, .completed)
    XCTAssertEqual(reasons[11]?.status, .rejected)
    XCTAssertEqual(reasons[12]?.status, .rejected)
    XCTAssertEqual(reasons[13]?.status, .completed)
    XCTAssertEqual(whole.session.outstanding, 0)
    XCTAssertFalse(whole.session.failed)
  }

  func testAClientThatDoesNotReadItsCompletionsLosesNoneAndHoldsNoMemory() throws {
    let (machine, controller, host, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let link = try Link(machine, controller, host, device: devices[0])
    // Fill the request ring three times over without reading a completion.
    var next: UInt64 = 0
    var received: [UInt64] = []
    var stalled = 0
    let total: UInt64 = 200
    for _ in 0..<2000 where received.count < Int(total) {
      while next < total {
        guard
          case .transferred = link.client.control(
            deviceDescriptor, offset: UInt32(next % 16) * 32, length: 18, tag: next)
        else { break }
        next += 1
      }
      for _ in 0..<4 {
        try link.turn()
        machine.wait(microseconds: 500)
      }
      // The session never has more on the bus than its limit, however
      // many requests wait and however slowly completions are read.
      XCTAssertLessThanOrEqual(link.session.outstanding, UsbRingLimits.inFlight)
      stalled += 1
      // Read a few completions only every other round.
      if stalled % 2 == 0 {
        for _ in 0..<24 {
          guard let completion = link.client.next().completion else { break }
          XCTAssertEqual(completion.status, .completed)
          received.append(completion.tag)
        }
      }
    }
    XCTAssertEqual(received, Array(0..<total))
  }

  func testABrokenOrClosedClientLeavesTheDeviceToOthers() throws {
    let (machine, controller, host, devices) = try bringUp([
      "usb-kbd,bus=xhci.0,port=1", "usb-mouse,bus=xhci.0,port=2",
    ])
    defer { machine.stop() }
    let keyboard = try XCTUnwrap(devices.first { $0.configuration.interfaces.first?.interfaceProtocol == 1 })
    let mouse = try XCTUnwrap(devices.first { $0.configuration.interfaces.first?.interfaceProtocol == 2 })
    let keys = try XCTUnwrap(keyboard.configuration.interfaces.first?.endpoints.first).address
    let moves = try XCTUnwrap(mouse.configuration.interfaces.first?.endpoints.first).address
    // Let the controller take the transfer buffers it keeps for reuse.
    try controller.submit(slot: keyboard.slot, endpoint: keys, .input(length: 8), tag: 1).get()
    try controller.submit(slot: mouse.slot, endpoint: moves, .input(length: 8), tag: 2).get()
    try controller.cancel(slot: keyboard.slot, endpoint: keys).get()
    try controller.cancel(slot: mouse.slot, endpoint: moves).get()
    _ = try controller.service().get()
    let live = machine.live.count

    // A client that corrupts its ring is cut off; its transfers are taken back.
    let hostile = try Link(machine, controller, host, device: keyboard)
    sent(hostile.client.transfer(endpoint: keys, offset: 0, length: 8, tag: 1))
    XCTAssertEqual(try hostile.turn(), UsbRingPump())
    XCTAssertEqual(hostile.session.outstanding, 1)
    hostile.ring.cells[Int(RingFormat.requestProducer) / 4].store(0x7000_0000, ordering: .sequentiallyConsistent)
    XCTAssertTrue(try hostile.turn().failed)
    XCTAssertTrue(hostile.session.failed)
    try hostile.turn()
    XCTAssertEqual(hostile.session.outstanding, 0)
    XCTAssertTrue(try hostile.turn().failed)
    host.close(hostile.session)

    // A second driver on another device was never disturbed, and a new
    // session on the same device works.
    let pointer = try Link(machine, controller, host, device: mouse)
    let again = try Link(machine, controller, host, device: keyboard)
    XCTAssertEqual(host.sessions(slot: keyboard.slot).count, 1)
    sent(pointer.client.transfer(endpoint: moves, offset: 0, length: 8, tag: 21))
    sent(again.client.transfer(endpoint: keys, offset: 0, length: 8, tag: 22))
    try pointer.turn()
    try again.turn()
    try machine.key("a", down: true)
    try machine.pointer(dx: 5, dy: 3)
    machine.wait(microseconds: 20_000)
    // One `service()` carries both devices' completions; each goes to its own ring.
    let serviced = try controller.service().get()
    XCTAssertTrue(host.deliver(serviced.completions).isEmpty)
    _ = host.pump(pointer.session)
    _ = host.pump(again.session)
    XCTAssertEqual(pointer.drain().map(\.tag), [21])
    XCTAssertEqual(again.drain().map(\.tag), [22])

    // Closing a session with a transfer queued cancels it; nothing is
    // written to the closed client's ring or region afterwards.
    sent(again.client.transfer(endpoint: keys, offset: 128, length: 8, tag: 23))
    try again.turn()
    host.close(again.session)
    try machine.key("a", down: false)
    machine.wait(microseconds: 20_000)
    try again.turn()
    XCTAssertTrue(again.drain().isEmpty)
    XCTAssertEqual(again.region.read(offset: 128, count: 8), [UInt8](repeating: 0, count: 8))
    XCTAssertEqual(host.sessions(slot: keyboard.slot).count, 0)

    // A session closed with a transfer queued takes it back at once.
    sent(pointer.client.transfer(endpoint: moves, offset: 0, length: 8, tag: 31))
    try pointer.turn()
    host.close(pointer.session)
    try pointer.turn()
    // Everything the sessions took from the controller has been given back.
    XCTAssertEqual(machine.live.count, live)
    XCTAssertEqual(host.sessionCount, 0)
  }

  func testRemovalCompletesQueuedRequestsAndRefusesLaterOnes() throws {
    let (machine, controller, host, _) = try bringUp([])
    defer { machine.stop() }
    try machine.plug("usb-kbd", id: "keys", port: "1")
    machine.wait(microseconds: 200_000)
    var keyboard: UsbDeviceInfo?
    for event in try controller.service().get().events {
      if case .attached(let info) = event { keyboard = info }
    }
    let device = try XCTUnwrap(keyboard)
    let link = try Link(machine, controller, host, device: device)
    let input = try XCTUnwrap(device.configuration.interfaces.first?.endpoints.first).address
    sent(link.client.transfer(endpoint: input, offset: 0, length: 8, tag: 1))
    try link.turn()
    try machine.unplug(id: "keys")
    machine.wait(microseconds: 200_000)
    let gone = try link.wait(1)
    XCTAssertEqual(gone.map(\.tag), [1])
    XCTAssertEqual(gone.first?.status, .deviceRemoved)
    sent(link.client.transfer(endpoint: input, offset: 0, length: 8, tag: 2))
    sent(link.client.control(deviceDescriptor, offset: 0, length: 18, tag: 3))
    XCTAssertEqual(try link.wait(2).map(\.status), [.deviceRemoved, .deviceRemoved])
    for session in host.sessions(slot: device.slot) { host.close(session) }
    XCTAssertEqual(host.sessionCount, 0)
  }

  func testAClassDriverSuspendsItsDeviceAndHearsItWake() throws {
    let (machine, controller, host, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let device = devices[0]
    let link = try Link(machine, controller, host, device: device)
    let input = try XCTUnwrap(device.configuration.interfaces.first?.endpoints.first).address
    // A session that holds only an interface cannot put the device to sleep.
    let part = try Link(machine, controller, host, device: device, scope: .interfaces([0]))
    sent(part.client.suspend(remoteWakeup: true, tag: 9))
    _ = host.pump(part.session)
    let refused = try XCTUnwrap(part.drain().first)
    XCTAssertEqual(refused.status, .rejected)
    XCTAssertEqual(controller.isSuspended(slot: device.slot), false)

    sent(link.client.transfer(endpoint: input, offset: 0, length: 8, tag: 1))
    try link.turn()
    sent(link.client.suspend(remoteWakeup: true, tag: 2))
    let slept = try link.wait(2)
    // The suspend is answered, armed, and the queued transfer comes back.
    XCTAssertEqual(Set(slept.map(\.tag)), [1, 2])
    XCTAssertEqual(slept.first { $0.tag == 1 }?.status, .cancelled)
    XCTAssertEqual(slept.first { $0.tag == 2 }?.status, .completed)
    XCTAssertEqual(slept.first { $0.tag == 2 }?.transferred, 1)
    XCTAssertEqual(controller.isSuspended(slot: device.slot), true)
    sent(link.client.transfer(endpoint: input, offset: 0, length: 8, tag: 3))
    XCTAssertEqual(try link.wait(1).map(\.status), [.rejected])

    // The device wakes itself; every session on it hears, with no request.
    try machine.key("a", down: true)
    machine.wait(microseconds: 20_000)
    for event in try controller.service().get().events {
      if case .wokeUp(let slot) = event { host.wokeUp(slot: slot) }
    }
    _ = host.pump(link.session)
    _ = host.pump(part.session)
    for client in [link, part] {
      let woke = client.drain()
      XCTAssertEqual(woke.count, 1)
      XCTAssertEqual(woke.first.flatMap { UsbRingOperation(rawValue: $0.operation) }, .wokeUp)
    }
    sent(link.client.transfer(endpoint: input, offset: 0, length: 8, tag: 4))
    let report = try XCTUnwrap(try link.wait(1).first)
    XCTAssertEqual(report.status, .completed)
    XCTAssertEqual(link.region.read(offset: 0, count: 8)?[2], 0x04)

    // Suspended again and resumed by the driver, it answers requests.
    sent(link.client.suspend(remoteWakeup: false, tag: 5))
    sent(link.client.resume(tag: 6))
    sent(link.client.control(deviceDescriptor, offset: 0, length: 18, tag: 7))
    let last = try link.wait(3)
    XCTAssertEqual(last.map(\.tag), [5, 6, 7])
    XCTAssertEqual(last.map(\.status), [.completed, .completed, .completed])
    XCTAssertEqual(last.first?.transferred, 0)
    XCTAssertEqual(last.last?.transferred, 18)
  }

  /// Requests keep flowing until the rings' cursors have gone round many
  /// times. Prints the cost per request and checks it does not grow.
  func testRingRequestCostStaysFlat() throws {
    let (machine, controller, host, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let link = try Link(machine, controller, host, device: devices[0])
    let clock = ContinuousClock()
    var tag: UInt64 = 0
    func batch(_ count: Int) throws -> Duration {
      try clock.measure {
        var finished = 0
        var queued = 0
        var turns = 0
        while finished < count {
          while queued < count, queued - finished < 32 {
            sent(link.client.control(deviceDescriptor, offset: 0, length: 18, tag: tag))
            tag += 1
            queued += 1
          }
          try link.turn()
          finished += link.drain().count
          turns += 1
          guard turns < count * 50 else { return XCTFail("requests stopped completing") }
        }
      }
    }
    // The work is counted in accesses to the machine: the time they take
    // depends on what else the host is doing.
    func counted(_ count: Int) throws -> (accesses: UInt64, time: Duration) {
      let before = machine.exchanges
      let time = try batch(count)
      return (machine.exchanges - before, time)
    }
    _ = try batch(200)
    let live = machine.live.count
    let early = try counted(1000)
    _ = try batch(3000)
    let late = try counted(1000)
    XCTAssertEqual(machine.live.count, live)
    print(
      "control transfer over the UsbDevice ring: \(late.accesses / 1000) machine accesses,",
      "\(late.time / 1000) each (\(early.time / 1000) early)")
    XCTAssertLessThanOrEqual(late.accesses * 10, early.accesses * 12)
  }
}
