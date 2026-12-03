import Foundation
import TarwinDeviceKit
import UsbHost
import XCTest

/// Alternate settings and isochronous transfers against QEMU's USB audio
/// device, whose output is captured by QEMU's WAV audio backend: what the
/// driver streams is what the file holds.
final class IsochronousTests: XCTestCase {
  private struct Speaker {
    let machine: Machine
    let controller: XHCIController
    let device: UsbDeviceInfo
    let capture: URL
    /// The streaming interface and its isochronous OUT endpoint.
    let interface: UInt8
    let alternate: UInt8
    let endpoint: UsbEndpointDescription
  }
  private func speaker() throws -> Speaker {
    let capture = FileManager.default.temporaryDirectory.appendingPathComponent(
      "usbhost-" + UUID().uuidString + ".wav")
    let machine = try Machine(
      devices: ["usb-audio,bus=xhci.0,port=1,audiodev=snd"],
      extra: ["-audiodev", "wav,id=snd,path=\(capture.path),out.frequency=48000"])
    let controller = try XHCIController(registers: machine.registers, memory: machine, delay: machine)
    let events = try controller.service().get().events
    guard case .attached(let device)? = events.first, events.count == 1 else {
      machine.stop()
      throw Machine.Failure(reason: "the audio device did not enumerate: \(events)")
    }
    let streaming = try XCTUnwrap(
      device.configuration.interfaces.first {
        $0.endpoints.contains { $0.transferType == .isochronous && !$0.isInput }
      })
    return Speaker(
      machine: machine, controller: controller, device: device, capture: capture,
      interface: streaming.number, alternate: streaming.alternateSetting,
      endpoint: try XCTUnwrap(streaming.endpoints.first { $0.transferType == .isochronous }))
  }
  /// Sample data no silence or repetition could be mistaken for.
  private func samples(_ count: Int, seed: UInt64) -> [UInt8] {
    var state = seed
    return (0..<count).map { _ in
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return UInt8(truncatingIfNeeded: state >> 33) | 1
    }
  }
  private func captured(_ speaker: Speaker) throws -> [UInt8] {
    speaker.machine.stop()  // QEMU finishes the file when it exits
    defer { try? FileManager.default.removeItem(at: speaker.capture) }
    return Array(try Data(contentsOf: speaker.capture).dropFirst(44))
  }
  private func pcm(_ bytes: [UInt8]) -> [Double] {
    stride(from: 0, to: bytes.count - 1, by: 2).map {
      Double(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8))
    }
  }

  func testAStreamReachesTheDeviceOncePerServiceInterval() throws {
    let speaker = try speaker()
    defer { speaker.machine.stop() }
    let controller = speaker.controller
    let slot = speaker.device.slot
    let address = speaker.endpoint.address
    let packet = Int(speaker.endpoint.maxPacketBytes)

    // The idle setting has no endpoint: nothing can be queued on it.
    XCTAssertEqual(controller.alternateSetting(slot: slot, interface: speaker.interface), 0)
    guard
      case .failure(.invalidRequest) = controller.submitIsochronous(
        slot: slot, endpoint: address, .output([UInt8](repeating: 0, count: packet)),
        packetBytes: [packet], tag: 1)
    else { return XCTFail("a transfer was queued on an endpoint of a setting not selected") }

    try controller.setInterface(
      slot: slot, interface: speaker.interface, alternate: speaker.alternate
    ).get()
    XCTAssertEqual(
      controller.alternateSetting(slot: slot, interface: speaker.interface), speaker.alternate)
    // The device agrees about the setting it is in.
    let asked = try controller.control(
      slot: slot,
      UsbSetup(requestType: 0x81, request: 10, value: 0, index: UInt16(speaker.interface)),
      .input(length: 1)
    ).get()
    XCTAssertEqual(asked.data, [speaker.alternate])

    // Three transfers of eight packets each, queued ahead of the bus.
    let sent = samples(24 * packet, seed: 7)
    for index in 0..<3 {
      try controller.submitIsochronous(
        slot: slot, endpoint: address,
        .output(Array(sent[index * 8 * packet..<(index + 1) * 8 * packet])),
        packetBytes: [Int](repeating: packet, count: 8), tag: UInt64(100 + index)
      ).get()
    }
    var done: [UsbCompletion] = []
    for _ in 0..<200 where done.count < 3 {
      speaker.machine.wait(microseconds: 1000)
      done += try controller.service().get().completions
    }
    XCTAssertEqual(done.map(\.tag), [100, 101, 102])
    for completion in done {
      XCTAssertEqual(completion.status, .completed)
      XCTAssertEqual(completion.transferred, 8 * packet)
      XCTAssertEqual(completion.packets.map(\.status), [UsbTransferStatus](repeating: .completed, count: 8))
      XCTAssertEqual(completion.packets.map(\.offset), (0..<8).map { $0 * packet })
    }
    // One packet per service interval: the stream took as long as its
    // packets, and completions follow the bus.
    let first = try XCTUnwrap(done.first).microframe
    let last = try XCTUnwrap(done.last).microframe
    XCTAssertGreaterThanOrEqual(last - first, 15 * 8)
    XCTAssertLessThanOrEqual(last - first, 17 * 8)

    speaker.machine.wait(microseconds: 200_000)
    let heard = try captured(speaker)
    // The device plays at its own volume, so what is heard is what was sent
    // scaled by one gain: same samples, same order, none lost or repeated.
    let played = pcm(heard)
    let wanted = pcm(sent)
    XCTAssertEqual(played.count, wanted.count)
    let gain = played.map(abs).reduce(0, +) / wanted.map(abs).reduce(0, +)
    XCTAssertGreaterThan(gain, 0.25)
    XCTAssertLessThanOrEqual(gain, 1.01)
    let off = zip(played, wanted).filter { abs($0 - $1 * gain) > 4 }.count
    XCTAssertEqual(off, 0, "the device did not play what was streamed")
  }

  func testLeavingASettingCancelsItsStreamAndTheSettingCanBeTakenAgain() throws {
    let speaker = try speaker()
    defer {
      speaker.machine.stop()
      try? FileManager.default.removeItem(at: speaker.capture)
    }
    let controller = speaker.controller
    let slot = speaker.device.slot
    let address = speaker.endpoint.address
    let packet = Int(speaker.endpoint.maxPacketBytes)
    let live = speaker.machine.live.count
    for round in 0..<3 {
      try controller.setInterface(
        slot: slot, interface: speaker.interface, alternate: speaker.alternate
      ).get()
      try controller.submitIsochronous(
        slot: slot, endpoint: address, .output(samples(64 * packet, seed: UInt64(round))),
        packetBytes: [Int](repeating: packet, count: 64), tag: UInt64(round)
      ).get()
      speaker.machine.wait(microseconds: 5000)
      var seen = try controller.service().get().completions
      XCTAssertTrue(seen.isEmpty)
      try controller.setInterface(slot: slot, interface: speaker.interface, alternate: 0).get()
      seen += try controller.service().get().completions
      XCTAssertEqual(seen.map(\.tag), [UInt64(round)])
      let stream = try XCTUnwrap(seen.first)
      XCTAssertEqual(stream.status, .cancelled)
      // What had been sent before the setting was left is reported as sent;
      // the rest was cancelled, in order.
      let sentCount = stream.packets.prefix { $0.status == .completed }.count
      XCTAssertGreaterThan(sentCount, 0)
      XCTAssertLessThan(sentCount, 64)
      XCTAssertTrue(stream.packets.dropFirst(sentCount).allSatisfy { $0.status == .cancelled })
      XCTAssertEqual(stream.transferred, sentCount * packet)
      guard
        case .failure(.invalidRequest) = controller.submitIsochronous(
          slot: slot, endpoint: address, .output([]), packetBytes: [0], tag: 9)
      else { return XCTFail("the dropped endpoint still takes transfers") }
    }
    // Entering and leaving a setting leaves no ring or buffer behind.
    XCTAssertLessThanOrEqual(speaker.machine.live.count, live + 4)

    // Requests the interface cannot honour change nothing.
    guard
      case .failure(.invalidRequest) = controller.setInterface(
        slot: slot, interface: speaker.interface, alternate: 77)
    else { return XCTFail("a setting the interface lacks was selected") }
    guard case .failure(.invalidRequest) = controller.setInterface(slot: slot, interface: 99, alternate: 0)
    else { return XCTFail("an interface the device lacks was selected") }
    XCTAssertEqual(controller.alternateSetting(slot: slot, interface: speaker.interface), 0)
  }

  func testIsochronousTransfersAreRefusedBeforeTheWireWhenTheEndpointCannotCarryThem() throws {
    let speaker = try speaker()
    defer {
      speaker.machine.stop()
      try? FileManager.default.removeItem(at: speaker.capture)
    }
    let controller = speaker.controller
    let slot = speaker.device.slot
    let address = speaker.endpoint.address
    let packet = Int(speaker.endpoint.maxPacketBytes)
    try controller.setInterface(
      slot: slot, interface: speaker.interface, alternate: speaker.alternate
    ).get()
    func refused(_ data: UsbTransferData, _ packets: [Int], endpoint: UInt8? = nil) -> Bool {
      if case .failure(.invalidRequest) = controller.submitIsochronous(
        slot: slot, endpoint: endpoint ?? address, data, packetBytes: packets, tag: 5)
      {
        return true
      }
      return false
    }
    XCTAssertTrue(refused(.output([UInt8](repeating: 1, count: packet + 1)), [packet + 1]))
    XCTAssertTrue(refused(.output([UInt8](repeating: 1, count: packet)), [packet - 1]))
    XCTAssertTrue(refused(.output([]), []))
    XCTAssertTrue(refused(.input(length: packet), [packet]))
    XCTAssertTrue(refused(.output([1]), [1], endpoint: 0))
    XCTAssertTrue(
      refused(.output([]), [Int](repeating: 0, count: UsbHostLimits.isochronousPackets + 1)))
    // A bulk or interrupt transfer is not how an isochronous endpoint is driven.
    guard case .failure(.invalidRequest) = controller.submit(
      slot: slot, endpoint: address, .output([1, 2]), tag: 6)
    else { return XCTFail("a bulk transfer was queued on an isochronous endpoint") }
    XCTAssertTrue(try controller.service().get().completions.isEmpty)
  }

  /// A stream long enough to wrap the endpoint's ring many times. Prints the
  /// cost per packet and checks that late packets cost what early ones did.
  func testStreamCostStaysFlatAcrossRingWraps() throws {
    let speaker = try speaker()
    defer {
      speaker.machine.stop()
      try? FileManager.default.removeItem(at: speaker.capture)
    }
    let controller = speaker.controller
    let slot = speaker.device.slot
    let address = speaker.endpoint.address
    let packet = Int(speaker.endpoint.maxPacketBytes)
    try controller.setInterface(
      slot: slot, interface: speaker.interface, alternate: speaker.alternate
    ).get()
    let data = samples(16 * packet, seed: 3)
    let clock = ContinuousClock()
    func batch(_ transfers: Int) throws -> Duration {
      try clock.measure {
        var finished = 0
        var queued = 0
        var spins = 0
        while finished < transfers {
          while queued - finished < 4, queued < transfers {
            try controller.submitIsochronous(
              slot: slot, endpoint: address, .output(data),
              packetBytes: [Int](repeating: packet, count: 16), tag: 0
            ).get()
            queued += 1
          }
          speaker.machine.wait(microseconds: 8000)
          let done = try controller.service().get().completions
          XCTAssertTrue(done.allSatisfy { $0.transferred == data.count })
          finished += done.count
          spins += 1
          guard spins < transfers * 16 else { return XCTFail("the stream stopped") }
        }
      }
    }
    _ = try batch(8)
    let live = speaker.machine.live.count
    let early = try batch(40)
    _ = try batch(120)
    let late = try batch(40)
    XCTAssertEqual(speaker.machine.live.count, live)
    print("isochronous packet through QEMU's xHCI: \(late / 640) each (\(early / 640) early)")
    XCTAssertLessThan(late, early * 3)
  }
}
