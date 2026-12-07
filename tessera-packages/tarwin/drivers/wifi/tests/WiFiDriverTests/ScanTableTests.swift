import XCTest

@testable import WiFiDriver

/// Behavioral tests of the scan table: observation, exact aging,
/// replacement discipline and deterministic candidate selection.
final class ScanTableTests: XCTestCase {
  private func announcement(ssid: String, channel: UInt8 = 6, secure: Bool = true)
    -> WiFiFrames.NetworkAnnouncement?
  {
    var body: [UInt8] = [UInt8](repeating: 0, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [1, 0])
    let name = Array(ssid.utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(name.count))
    body.append(contentsOf: name)
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, channel])
    if secure { body.append(contentsOf: WiFiElements.composeRSN()) }
    return WiFiFrames.decodeAnnouncement(body)
  }

  func testObserveSelectsStrongest() {
    var table = WiFiScanTable(lifetimeNs: 1000)
    guard let one = announcement(ssid: "net") else { return XCTFail("fixture") }
    let weak: [UInt8] = [2, 0, 0, 0, 0, 1]
    let strong: [UInt8] = [2, 0, 0, 0, 0, 2]
    XCTAssertTrue(table.observe(bssid: weak, announcement: one, signal: -70, observedChannel: 6, atNs: 0))
    XCTAssertTrue(table.observe(bssid: strong, announcement: one, signal: -40, observedChannel: 6, atNs: 0))
    let candidate = table.candidate(ssid: Array("net".utf8), atNs: 10)
    XCTAssertEqual(strong, candidate?.bssid)
    XCTAssertEqual(6, candidate?.channel)
  }

  func testTieBreaksDeterministicallyByBSSID() {
    var table = WiFiScanTable(lifetimeNs: 1000)
    guard let one = announcement(ssid: "net") else { return XCTFail("fixture") }
    let low: [UInt8] = [2, 0, 0, 0, 0, 1]
    let high: [UInt8] = [2, 0, 0, 0, 0, 2]
    XCTAssertTrue(table.observe(bssid: high, announcement: one, signal: -50, observedChannel: 6, atNs: 0))
    XCTAssertTrue(table.observe(bssid: low, announcement: one, signal: -50, observedChannel: 6, atNs: 0))
    // Equal signal: byte order decides, so identical evidence always
    // produces the identical choice.
    XCTAssertEqual(low, table.candidate(ssid: Array("net".utf8), atNs: 10)?.bssid)
  }

  func testAgingExpiresCandidates() {
    var table = WiFiScanTable(lifetimeNs: 1000)
    guard let one = announcement(ssid: "net") else { return XCTFail("fixture") }
    let bssid: [UInt8] = [2, 0, 0, 0, 0, 1]
    XCTAssertTrue(table.observe(bssid: bssid, announcement: one, signal: -40, observedChannel: 6, atNs: 0))
    XCTAssertNotNil(table.candidate(ssid: Array("net".utf8), atNs: 999))
    XCTAssertNil(table.candidate(ssid: Array("net".utf8), atNs: 1001))
    table.expire(atNs: 2000)
    XCTAssertEqual(0, table.records.count)
    XCTAssertEqual(0, table.nextExpiryNs())
  }

  func testRefreshReplacesEvidence() {
    var table = WiFiScanTable(lifetimeNs: 1000)
    guard let one = announcement(ssid: "net") else { return XCTFail("fixture") }
    let bssid: [UInt8] = [2, 0, 0, 0, 0, 1]
    XCTAssertTrue(table.observe(bssid: bssid, announcement: one, signal: -70, observedChannel: 6, atNs: 0))
    XCTAssertTrue(table.observe(bssid: bssid, announcement: one, signal: -30, observedChannel: 6, atNs: 500))
    XCTAssertEqual(1, table.records.count)
    XCTAssertEqual(-30, table.records[0].signal)
    XCTAssertEqual(500, table.records[0].observedAtNs)
  }

  func testCapacityNeverExhaustedByWeakNoise() {
    var table = WiFiScanTable(lifetimeNs: 1_000_000, capacity: 2)
    guard let one = announcement(ssid: "net") else { return XCTFail("fixture") }
    XCTAssertTrue(table.observe(bssid: [2, 0, 0, 0, 0, 1], announcement: one, signal: -30, observedChannel: 6, atNs: 0))
    XCTAssertTrue(table.observe(bssid: [2, 0, 0, 0, 0, 2], announcement: one, signal: -40, observedChannel: 6, atNs: 1))
    // A weaker third network does not displace either.
    XCTAssertFalse(table.observe(bssid: [2, 0, 0, 0, 0, 3], announcement: one, signal: -90, observedChannel: 6, atNs: 2))
    XCTAssertEqual(2, table.records.count)
    // A strictly stronger one displaces the oldest.
    XCTAssertTrue(table.observe(bssid: [2, 0, 0, 0, 0, 4], announcement: one, signal: -20, observedChannel: 6, atNs: 3))
    XCTAssertEqual(2, table.records.count)
    XCTAssertTrue(table.records.contains { $0.bssid == [2, 0, 0, 0, 0, 4] })
  }

  func testMalformedEvidenceRefused() {
    var table = WiFiScanTable()
    // A network with no RSN element at all is observable but never a
    // WPA2 candidate.
    guard let open = announcement(ssid: "net", secure: false) else { return XCTFail("fixture") }
    let bssid: [UInt8] = [2, 0, 0, 0, 0, 1]
    XCTAssertTrue(table.observe(bssid: bssid, announcement: open, signal: -30, observedChannel: 6, atNs: 0))
    XCTAssertNil(table.candidate(ssid: Array("net".utf8), atNs: 1))
    // A truncated BSSID is never evidence.
    guard let one = announcement(ssid: "net") else { return XCTFail("fixture") }
    XCTAssertFalse(table.observe(bssid: [1, 2, 3], announcement: one, signal: -30, observedChannel: 6, atNs: 0))
  }

  func testCostIsBoundedAtCapacity() {
    // Scale evidence: filling and probing a full table stays bounded.
    var table = WiFiScanTable(lifetimeNs: 1_000_000_000, capacity: 128)
    guard let one = announcement(ssid: "net") else { return XCTFail("fixture") }
    for index in 0..<128 {
      XCTAssertTrue(
        table.observe(
          bssid: [2, 0, 0, UInt8(index >> 8), 0, UInt8(index)], announcement: one,
          signal: -index, observedChannel: 6, atNs: UInt64(index)))
    }
    XCTAssertEqual(128, table.records.count)
    // A strong new network still enters in bounded time and the table
    // never grows past capacity.
    for index in 128..<512 {
      _ = table.observe(
        bssid: [2, 0, 1, UInt8(truncatingIfNeeded: index >> 8), 0, UInt8(truncatingIfNeeded: index)], announcement: one,
        signal: 0, observedChannel: 6, atNs: UInt64(index))
      XCTAssertLessThanOrEqual(table.records.count, 128)
    }
  }
  func testPMFRequiredAdmissionDependsOnImplementedManagementCipher() {
    func announcementWithManagementCipher(_ selectorType: UInt8?) -> WiFiFrames.NetworkAnnouncement? {
      var body: [UInt8] = [UInt8](repeating: 0, count: 8)
      body.append(contentsOf: [100, 0])
      body.append(contentsOf: [1, 0])
      let name = Array("net".utf8)
      body.append(WiFiElements.ID.ssid)
      body.append(UInt8(name.count))
      body.append(contentsOf: name)
      var rsn = WiFiElements.composeRSN(
        managementProtectionCapable: true, managementProtectionRequired: true)
      if let selectorType {
        // Zero PMKID count followed by the explicit management cipher
        // selector in transmitted OUI-order bytes.
        rsn[1] += 6
        rsn.append(contentsOf: [0, 0, 0x00, 0x0f, 0xac, selectorType])
      }
      body.append(contentsOf: rsn)
      return WiFiFrames.decodeAnnouncement(body)
    }
    let bssid: [UInt8] = [2, 0, 0, 0, 0, 1]
    var cmacTable = WiFiScanTable(lifetimeNs: 1000)
    guard let cmac = announcementWithManagementCipher(6) else { return XCTFail("cmac fixture") }
    XCTAssertTrue(cmacTable.observe(
      bssid: bssid, announcement: cmac, signal: -30, observedChannel: 6, atNs: 0))
    XCTAssertNotNil(cmacTable.candidate(ssid: Array("net".utf8), atNs: 1))
    var gmacTable = WiFiScanTable(lifetimeNs: 1000)
    guard let gmac = announcementWithManagementCipher(11) else { return XCTFail("gmac fixture") }
    XCTAssertTrue(gmacTable.observe(
      bssid: bssid, announcement: gmac, signal: -30, observedChannel: 6, atNs: 0))
    XCTAssertNil(gmacTable.candidate(ssid: Array("net".utf8), atNs: 1))
  }

}
