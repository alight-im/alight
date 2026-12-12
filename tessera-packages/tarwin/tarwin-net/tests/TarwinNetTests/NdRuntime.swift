import TarwinNetIPv6
import XCTest
@testable import TarwinNet

final class NdRuntimeTests: XCTestCase {
  private let ourMac: [UInt8] = [2, 0, 0, 0, 0, 1]
  private let peerMac: [UInt8] = [2, 0, 0, 0, 0, 2]
  private func v4Runtime() -> NdRuntime {
    NdRuntime(interface: NeighborInterface(mac: ourMac, address: [10, 0, 0, 1])!)!
  }
  private func v6Runtime() -> NdRuntime {
    let link = NeighborInterface(
      mac: ourMac, address: [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])!
    return NdRuntime(interface: link, identifier: [1, 2, 3, 4, 5, 6, 7, 8])!
  }

  func testResolveEmitsProbeThenWaits() {
    let rt = v4Runtime()
    var frames: [[UInt8]] = []
    let step = rt.resolve([10, 0, 0, 2], at: 0) { frames.append($0); return true }
    guard case .send = step else { return XCTFail("expected probe, got \(step)") }
    XCTAssertEqual(frames.count, 1)
    XCTAssertEqual(Array(frames[0][12..<14]), [8, 6])
    XCTAssertEqual(rt.resolve([10, 0, 0, 2], at: 1) { _ in false }, .waiting)
  }

  func testArpReplyConfirmsResolution() {
    let rt = v4Runtime()
    var emitted: [[UInt8]] = []
    _ = rt.resolve([10, 0, 0, 2], at: 0) { emitted.append($0); return true }
    let peer = NeighborInterface(mac: peerMac, address: [10, 0, 0, 2])!
    guard let reply = peer.reply(emitted[0]) else { return XCTFail("peer did not answer") }
    XCTAssertTrue(rt.inputFrame(reply, at: 1) { _ in true })
    XCTAssertEqual(rt.resolve([10, 0, 0, 2], at: 2) { _ in false }, .resolved(peerMac))
  }

  func testRequestForOurAddressIsAnswered() {
    let rt = v4Runtime()
    let peer = NeighborInterface(mac: peerMac, address: [10, 0, 0, 2])!
    guard let request = peer.probe([10, 0, 0, 1]) else { return XCTFail() }
    var answers: [[UInt8]] = []
    XCTAssertTrue(rt.inputFrame(request, at: 0) { answers.append($0); return true })
    XCTAssertEqual(answers.count, 1)
    XCTAssertEqual(answers[0][21], 2)
    XCTAssertEqual(Array(answers[0][6..<12]), ourMac)
  }

  func testRequestForOtherAddressIgnored() {
    let rt = v4Runtime()
    let peer = NeighborInterface(mac: peerMac, address: [10, 0, 0, 2])!
    guard let request = peer.probe([10, 0, 0, 9]) else { return XCTFail() }
    XCTAssertFalse(rt.inputFrame(request, at: 0) { _ in true })
  }

  func testServiceRedrivesPendingResolution() {
    let rt = v4Runtime()
    var emitted = 0
    _ = rt.resolve([10, 0, 0, 2], at: 0) { _ in true }
    _ = rt.service(at: 500_000_000) { _ in emitted += 1; return true }
    XCTAssertEqual(emitted, 0)
    let next = rt.service(at: 1_000_000_000) { _ in emitted += 1; return true }
    XCTAssertEqual(emitted, 1)
    XCTAssertNotNil(next)
  }

  func testRouterSolicitationAvailableOnV6() {
    XCTAssertNil(v4Runtime().routerSolicitation())
    XCTAssertNotNil(v6Runtime().routerSolicitation())
  }


  func testRouterSolicitationsFollowActivationSchedule() {
    let rt = v6Runtime()
    var frames: [[UInt8]] = []
    XCTAssertEqual(rt.startRouterSolicitations(at: 1_000_000_000), 1_000_000_000)
    _ = rt.service(at: 1_000_000_000) { frames.append($0); return true }
    XCTAssertEqual(frames.count, 1)
    XCTAssertEqual(frames[0][54], 133)
    XCTAssertEqual(Array(frames[0][38..<54]), [255, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2])

    let beforeDeadline = rt.service(at: 4_999_999_999) { frames.append($0); return true }
    XCTAssertEqual(beforeDeadline, 5_000_000_000)
    XCTAssertEqual(frames.count, 1)

    let secondDeadline = rt.service(at: 5_000_000_000) { frames.append($0); return true }
    XCTAssertEqual(frames.count, 2)
    XCTAssertEqual(secondDeadline, 9_000_000_000)

    XCTAssertNil(rt.service(at: 9_000_000_000) { frames.append($0); return true })
    XCTAssertEqual(frames.count, 3)
    XCTAssertNil(rt.service(at: 13_000_000_000) { frames.append($0); return true })
    XCTAssertEqual(frames.count, 3)
  }

  func testRouterSolicitationInitialDelayAndPublicationBackpressure() {
    let rt = v6Runtime()
    var accepted = 0
    XCTAssertNil(rt.startRouterSolicitations(at: 10, delayNs: 1_000_000_001))
    XCTAssertEqual(rt.startRouterSolicitations(at: 10, delayNs: 900_000_000), 900_000_010)
    XCTAssertEqual(accepted, 0)
    XCTAssertEqual(rt.service(at: 900_000_009) { _ in accepted += 1; return false }, 900_000_010)
    XCTAssertEqual(accepted, 0)
    XCTAssertEqual(rt.service(at: 900_000_010) { _ in accepted += 1; return false }, 4_900_000_010)
    XCTAssertEqual(accepted, 1)
    // Interface backpressure is not a transmission: the three-send budget is
    // not consumed, but the retry waits instead of spinning the network task.
    XCTAssertEqual(rt.service(at: 900_000_011) { _ in accepted += 1; return false }, 4_900_000_010)
    XCTAssertEqual(accepted, 1)
    XCTAssertEqual(rt.service(at: 4_900_000_010) { _ in accepted += 1; return true }, 8_900_000_010)
    XCTAssertEqual(accepted, 2)
  }

  func testValidRouterAdvertisementStopsSolicitationExchange() {
    let rt = v6Runtime()
    var solicitations = 0
    XCTAssertEqual(rt.startRouterSolicitations(at: 0), 0)
    _ = rt.service(at: 0) { frame in
      if frame[54] == 133 { solicitations += 1 }
      return true
    }
    XCTAssertEqual(solicitations, 1)
    let routerIp: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9]
    XCTAssertTrue(rt.inputFrame(raFrame(routerMac: [2, 0, 0, 0, 0, 9], routerIp: routerIp), at: 1) {
      _ in true
    })
    _ = rt.service(at: 4_000_000_000) { frame in
      if frame[54] == 133 { solicitations += 1 }
      return true
    }
    XCTAssertEqual(solicitations, 1)
    XCTAssertNil(rt.startRouterSolicitations(at: 4_000_000_000))
  }

  private func raFrame(routerMac: [UInt8], routerIp: [UInt8]) -> [UInt8] {
    var body: [UInt8] = [134, 0, 0, 0, 64, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0]
    body += [1, 1] + routerMac
    var prefix: [UInt8] = [3, 4, 64, 0xc0]
    prefix += [0, 0, 0x70, 0x80]
    prefix += [0, 0, 0x38, 0x40]
    prefix += [0, 0, 0, 0]
    prefix += [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    body += prefix
    let allNodes: [UInt8] = [255, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    var frame: [UInt8] = [0x33, 0x33, 0, 0, 0, 1] + routerMac
    frame += [0x86, 0xdd, 0x60, 0, 0, 0, 0, UInt8(body.count), 58, 255]
    frame += routerIp
    frame += allNodes
    frame += body
    var sum: UInt32 = 0
    var i = 22
    while i + 1 < 54 { sum += UInt32(frame[i]) << 8 | UInt32(frame[i + 1]); i += 2 }
    sum += UInt32(body.count) + 58
    var j = 54
    while j + 1 < frame.count { sum += UInt32(frame[j]) << 8 | UInt32(frame[j + 1]); j += 2 }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    frame[56] = UInt8(check >> 8)
    frame[57] = UInt8(check & 0xff)
    return frame
  }

  func testRouterAdvertisementConfiguresAddressAndRouter() {
    let rt = v6Runtime()
    let routerIp: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9]
    let frame = raFrame(routerMac: [2, 0, 0, 0, 0, 9], routerIp: routerIp)
    XCTAssertTrue(rt.inputFrame(frame, at: 0) { _ in true })
    XCTAssertEqual(rt.defaultRouters(at: 0), [routerIp])
    let addrs = rt.addresses(at: 0)
    XCTAssertEqual(addrs.count, 1)
    XCTAssertEqual(Array(addrs[0].0.prefix(4)), [0x20, 0x01, 0x0d, 0xb8])
    XCTAssertEqual(addrs[0].1, .tentative)
  }

  func testServiceSchedulesDadProbesForTentativeAddresses() {
    let rt = v6Runtime()
    let routerIp: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9]
    _ = rt.inputFrame(raFrame(routerMac: [2, 0, 0, 0, 0, 9], routerIp: routerIp), at: 0) { _ in true }
    var probes: [[UInt8]] = []
    let next = rt.service(at: 1_000_000_000) { probes.append($0); return true }
    // tentative address exists: a DAD probe must have gone out (NS type 135)
    XCTAssertFalse(probes.isEmpty)
    XCTAssertEqual(probes[0][54], 135)
    XCTAssertNotNil(next)
  }
}
