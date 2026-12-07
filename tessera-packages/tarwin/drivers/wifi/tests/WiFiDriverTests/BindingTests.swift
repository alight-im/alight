import XCTest

@testable import WiFiDriver

/// Behavioral tests of the composition binding and scale evidence for
/// the scan table: action ordering reaches hardware exactly as the
/// machine emits it, and bounded tables stay bounded in cost.
final class BindingTests: XCTestCase {
  /// A recording hardware double: every contract operation lands in one
  /// ordered log. Refusal injection proves the binding stops at the first
  /// hardware failure rather than applying later actions over half-set
  /// radio state.
  final class RecordingHardware: WiFiHardware {
    enum Event: Equatable {
      case tune(WiFiChannel)
      case transmit
      case installKeys
      case installGroupKey
      case clearKeys
    }

    var log: [Event] = []
    var scanAddressEvidence: [[UInt8]?] = []
    var refuseTransmit = false

    struct Refusal: Error {}

    func tune(channel: WiFiChannel, maximumTransmitPowerdBm: Int?, scanAddress: [UInt8]?) throws {
      log.append(.tune(channel))
      scanAddressEvidence.append(scanAddress)
    }
    func transmit(_ frame: [UInt8]) throws {
      if refuseTransmit { throw Refusal() }
      log.append(.transmit)
    }
    func installKeys(
      pairwise: [UInt8], group: [UInt8], groupIdentifier: UInt8,
      integrity: WiFiKeys.IntegrityKey?
    ) throws {
      log.append(.installKeys)
    }
    func installGroupKey(
      key: [UInt8], identifier: UInt8, integrity: WiFiKeys.IntegrityKey?
    ) throws {
      log.append(.installGroupKey)
    }
    func clearKeys() throws { log.append(.clearKeys) }
  }

  private func makeMLME() -> WiFiMLME? {
    var counter: UInt8 = 0
    return WiFiMLME(
      station: [2, 0, 0, 0, 0, 1], ssid: Array("tessera-test".utf8),
      passphrase: Array("tessera-test-passphrase".utf8), channels: [1, 6, 11],
      entropy: {
        counter &+= 1
        return [UInt8](repeating: counter, count: 32)
      })
  }

  func testScanTunesChannelsInConfiguredOrder() throws {
    guard let mlme = makeMLME() else { return XCTFail("construction failed") }
    let hardware = RecordingHardware()
    var binding = WiFiStationBinding(mlme: mlme, hardware: hardware)
    _ = try binding.apply(.start(atNs: 0))
    XCTAssertEqual([.tune(1), .transmit], hardware.log)
    _ = try binding.apply(.tick(atNs: WiFiMLME.dwellNs + 1))
    _ = try binding.apply(.tick(atNs: 2 * WiFiMLME.dwellNs + 2))
    XCTAssertEqual(
      [.tune(1), .transmit, .tune(6), .transmit, .tune(11), .transmit], hardware.log)
  }

  func testHardwareRefusalStopsApplication() throws {
    guard var mlme = makeMLME() else { return XCTFail("construction failed") }
    let hardware = RecordingHardware()
    // Observe the configured network on the first channel through the
    // machine, so the scan's end produces an authentication transmit.
    var body: [UInt8] = [UInt8](repeating: 1, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [1, 0])
    let ssid = Array("tessera-test".utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    guard let rates = WiFiFrames.stationRatesBody() else { return XCTFail("rate fixture") }
    body.append(contentsOf: rates)
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 1])
    body.append(contentsOf: WiFiElements.composeRSN())
    guard
      let beacon = WiFiFrames.encode(
        kind: .beacon, receiver: WiFiFrames.broadcast, transmitter: [2, 0, 0, 0, 0, 9],
        bssid: [2, 0, 0, 0, 0, 9], sequence: 0, body: body)
    else { return XCTFail("fixture failed") }
    _ = mlme.advance(.start(atNs: 0))
    var binding = WiFiStationBinding(mlme: mlme, hardware: hardware)
    hardware.log = []
    _ = try binding.receive(WiFiIndication(frame: beacon, signal: -40, channel: 1), atNs: 100)
    // Move through the remaining channels one dwell at a time; the
    // final dwell's end selects the candidate and emits the
    // authentication transmit, which the hardware refuses.
    _ = try binding.apply(.tick(atNs: WiFiMLME.dwellNs + 1))
    _ = try binding.apply(.tick(atNs: 2 * WiFiMLME.dwellNs + 2))
    hardware.refuseTransmit = true
    XCTAssertThrowsError(try binding.apply(.tick(atNs: 3 * WiFiMLME.dwellNs + 3)))
    // The transmit was attempted and refused; nothing after it exists,
    // and no key state was ever touched.
    // Scanning moved through 6 and 11, but selection heard the network
    // on 1: the binding must tune back to the operational channel before
    // the authentication transmit it then refuses.
    XCTAssertEqual([.tune(6), .tune(11), .tune(1)], hardware.log.filter {
      if case .tune = $0 { return true }
      return false
    })
    // Scan tuning supplied randomized-address admission; the operational
    // retune explicitly withdrew it before authentication traffic.
    guard case .some(.none) = hardware.scanAddressEvidence.last
    else { return XCTFail("operational tune retained scan-address admission") }
    XCTAssertEqual(0, hardware.log.filter { $0 == .installKeys || $0 == .clearKeys }.count)
  }

  func testScanTableOperationCostBoundedAtCapacity() {
    // Scale evidence: observe and candidate selection over a full table.
    // The table is capacity-bounded, so neither operation may grow with
    // the number of networks ever seen, only with capacity itself.
    var table = WiFiScanTable(lifetimeNs: 1_000_000_000_000, capacity: 128)
    var body: [UInt8] = [UInt8](repeating: 0, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [1, 0])
    let ssid = Array("net".utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    guard let rates = WiFiFrames.stationRatesBody() else { return XCTFail("rate fixture") }
    body.append(contentsOf: rates)
    body.append(contentsOf: WiFiElements.composeRSN())
    guard let announcement = WiFiFrames.decodeAnnouncement(body)
    else { return XCTFail("fixture failed") }
    measure {
      for round: UInt64 in 0..<20 {
        for index in 0..<128 {
          _ = table.observe(
            bssid: [2, 0, UInt8(index), 0, 0, UInt8(truncatingIfNeeded: round)],
            announcement: announcement, signal: -index, observedChannel: 6,
            atNs: round * 1000 + UInt64(index))
        }
        _ = table.candidate(ssid: ssid, atNs: round * 1000 + 200)
      }
    }
    XCTAssertLessThanOrEqual(table.records.count, 128)
  }
}
