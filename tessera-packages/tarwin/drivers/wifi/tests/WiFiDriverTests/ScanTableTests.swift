import XCTest

@testable import WiFiDriver

/// Behavioral tests of the scan table: observation, exact aging,
/// replacement discipline and deterministic candidate selection.
final class ScanTableTests: XCTestCase {
  private func announcement(
    ssid: String, channel: UInt8 = 6, secure: Bool = true, ratesBody: [UInt8]? = nil,
    managementProtectionCapable: Bool = false, managementProtectionRequired: Bool = false,
    keyManagement: WiFiElements.KeyManagement = .psk, includeDSParameters: Bool = true,
    saeH2ECapable: Bool = false
  ) -> WiFiFrames.NetworkAnnouncement?
  {
    var body: [UInt8] = [UInt8](repeating: 0, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [1, 0])
    let name = Array(ssid.utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(name.count))
    body.append(contentsOf: name)
    let rateBytes = ratesBody ?? WiFiFrames.stationRatesBody() ?? []
    body.append(contentsOf: rateBytes)
    if includeDSParameters {
      body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, channel])
    }
    if secure {
      body.append(contentsOf: WiFiElements.composeRSN(
        managementProtectionCapable: managementProtectionCapable,
        managementProtectionRequired: managementProtectionRequired,
        keyManagement: keyManagement))
    }
    if saeH2ECapable { body.append(contentsOf: WiFiElements.composeRSNX()) }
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
    XCTAssertEqual(WiFiChannel(band: .band2GHz, number: 6), candidate?.channel)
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
    // A DS element contradicting the hardware's channel is cross-channel
    // evidence and cannot create a record for either frequency.
    XCTAssertFalse(table.observe(bssid: bssid, announcement: one, signal: -30, observedChannel: 1, atNs: 0))
  }

  func testMandatoryRateEvidenceControlsCandidateAdmission() {
    func rateElements(_ base: [UInt8], extended: [UInt8] = []) -> [UInt8] {
      var out = [WiFiElements.ID.supportedRates, UInt8(base.count)] + base
      if !extended.isEmpty {
        out += [WiFiElements.ID.extendedSupportedRates, UInt8(extended.count)] + extended
      }
      return out
    }
    let bssid: [UInt8] = [2, 0, 0, 0, 0, 9]
    let name = Array("net".utf8)

    // Rate evidence is mandatory scan evidence: absent, duplicated or
    // reserved-zero rate bytes are malformed rather than interpretable.
    for rates in [
      [],
      rateElements([0x82, 0x82]),
      rateElements([0x80]),
    ] {
      var table = WiFiScanTable(lifetimeNs: 1000)
      guard let broken = announcement(ssid: "net", ratesBody: rates)
      else { return XCTFail("malformed rate fixture") }
      XCTAssertFalse(table.observe(
        bssid: bssid, announcement: broken, signal: -30, observedChannel: 6, atNs: 0))
    }

    // A basic rate the station does not implement excludes the BSS even
    // though the record remains exact scan evidence of a network by name.
    var unsupported = WiFiScanTable(lifetimeNs: 1000)
    guard let unsupportedAnnouncement = announcement(
      ssid: "net", ratesBody: rateElements([0x82, 0xc0]))
    else { return XCTFail("unsupported fixture") }
    XCTAssertTrue(unsupported.observe(
      bssid: bssid, announcement: unsupportedAnnouncement, signal: -20,
      observedChannel: 6, atNs: 0))
    XCTAssertTrue(unsupported.hasNetwork(ssid: name, atNs: 1))
    XCTAssertNil(unsupported.candidate(ssid: name, atNs: 1))

    // An optional network-only rate is not mandatory evidence and does
    // not exclude the BSS; an empty basic-rate set does because there is
    // no agreed BSS-wide rate.
    var optional = WiFiScanTable(lifetimeNs: 1000)
    guard let optionalAnnouncement = announcement(
      ssid: "net", ratesBody: rateElements([0x82, 0x84, 0x8b, 0x96, 0x40]))
    else { return XCTFail("optional fixture") }
    XCTAssertTrue(optional.observe(
      bssid: bssid, announcement: optionalAnnouncement, signal: -20,
      observedChannel: 6, atNs: 0))
    XCTAssertNotNil(optional.candidate(ssid: name, atNs: 1))

    var noBasic = WiFiScanTable(lifetimeNs: 1000)
    guard let noBasicAnnouncement = announcement(
      ssid: "net", ratesBody: rateElements([2, 4]))
    else { return XCTFail("no-basic fixture") }
    XCTAssertTrue(noBasic.observe(
      bssid: bssid, announcement: noBasicAnnouncement, signal: -20,
      observedChannel: 6, atNs: 0))
    XCTAssertNil(noBasic.candidate(ssid: name, atNs: 1))
  }

  func testBSSMembershipSelectorsControlAdmission() {
    func rateElements(_ base: [UInt8]) -> [UInt8] {
      [WiFiElements.ID.supportedRates, UInt8(base.count)] + base
    }
    let bssid: [UInt8] = [2, 0, 0, 0, 0, 10]
    let name = Array("net".utf8)

    // Selector numbers 120...127 are not rates. Without the membership
    // requirement bit they are malformed wire evidence rather than an
    // odd high-numbered rate.
    var malformed = WiFiScanTable(lifetimeNs: 1000)
    guard let unflagged = announcement(
      ssid: "net", ratesBody: rateElements([0x82, 0x7b]))
    else { return XCTFail("unflagged selector fixture") }
    XCTAssertFalse(malformed.observe(
      bssid: bssid, announcement: unflagged, signal: -20, observedChannel: 6, atNs: 0))

    // The SAE hash-to-element-only selector does not prevent a WPA2-PSK
    // association, which never uses SAE. A WPA3 association is admitted
    // too, because the driver implements the hash-to-element derivation
    // the selector demands.
    var pskTable = WiFiScanTable(lifetimeNs: 1000)
    guard let h2eOnly = announcement(
      ssid: "net", ratesBody: rateElements([0x82, 0xfb]))
    else { return XCTFail("H2E selector fixture") }
    XCTAssertTrue(pskTable.observe(
      bssid: bssid, announcement: h2eOnly, signal: -20, observedChannel: 6, atNs: 0))
    XCTAssertNotNil(pskTable.candidate(ssid: name, atNs: 1, policy: .wpa2PSK))

    var saeTable = WiFiScanTable(lifetimeNs: 1000)
    guard let h2eSAE = announcement(
      ssid: "net", ratesBody: rateElements([0x82, 0xfb]),
      managementProtectionCapable: true, managementProtectionRequired: true,
      keyManagement: .sae)
    else { return XCTFail("H2E SAE fixture") }
    XCTAssertTrue(saeTable.observe(
      bssid: bssid, announcement: h2eSAE, signal: -20, observedChannel: 6, atNs: 0))
    XCTAssertTrue(saeTable.hasNetwork(ssid: name, atNs: 1))
    XCTAssertNotNil(saeTable.candidate(ssid: name, atNs: 1, policy: .wpa3SAE))

    // PHY membership selectors are admission requirements too. The legacy
    // MLME does not implement HT, so a BSS that admits only HT-capable
    // stations remains scan evidence but never becomes a candidate.
    var htOnly = WiFiScanTable(lifetimeNs: 1000)
    guard let htAnnouncement = announcement(
      ssid: "net", ratesBody: rateElements([0x82, 0xff]))
    else { return XCTFail("HT selector fixture") }
    XCTAssertTrue(htOnly.observe(
      bssid: bssid, announcement: htAnnouncement, signal: -20, observedChannel: 6, atNs: 0))
    XCTAssertNil(htOnly.candidate(ssid: name, atNs: 1, policy: .wpa2PSK))
  }

  func testRSNXEvidenceControlsOptionalHashToElementTransition() {
    var table = WiFiScanTable(lifetimeNs: 1000)
    let bssid: [UInt8] = [2, 0, 0, 0, 0, 12]
    guard let unmarked = announcement(
      ssid: "net", managementProtectionCapable: true, managementProtectionRequired: true,
      keyManagement: .sae),
      let capable = announcement(
        ssid: "net", managementProtectionCapable: true, managementProtectionRequired: true,
        keyManagement: .sae, saeH2ECapable: true)
    else { return XCTFail("RSNX fixture") }
    XCTAssertTrue(table.observe(
      bssid: bssid, announcement: unmarked, signal: -30, observedChannel: 6, atNs: 0))
    XCTAssertEqual(false, table.records[0].saeHashToElementCapable)
    XCTAssertTrue(table.observe(
      bssid: bssid, announcement: capable, signal: -30, observedChannel: 6, atNs: 1))
    XCTAssertEqual(true, table.records[0].saeHashToElementCapable)

    var duplicatedElements = capable.elements
    duplicatedElements.append(WiFiElements.Element(id: WiFiElements.ID.rsnx, bytes: [0x20]))
    let duplicated = WiFiFrames.NetworkAnnouncement(
      timestamp: capable.timestamp, beaconInterval: capable.beaconInterval,
      capability: capable.capability, elements: duplicatedElements)
    XCTAssertFalse(table.observe(
      bssid: [2, 0, 0, 0, 0, 13], announcement: duplicated, signal: -30,
      observedChannel: 6, atNs: 2))
  }

  func testSixGHzSAEIsACandidateThroughHashToElement() {
    var table = WiFiScanTable(lifetimeNs: 1000)
    guard let sae = announcement(
      ssid: "net", managementProtectionCapable: true,
      managementProtectionRequired: true, keyManagement: .sae,
      includeDSParameters: false),
      let channel = WiFiChannel(band: .band6GHz, number: 1)
    else { return XCTFail("6 GHz fixture") }
    let bssid: [UInt8] = [2, 0, 0, 0, 0, 11]
    XCTAssertTrue(table.observe(
      bssid: bssid, announcement: sae, signal: -20, observedChannel: channel, atNs: 0))
    XCTAssertTrue(table.hasNetwork(ssid: Array("net".utf8), atNs: 1))
    // Six gigahertz SAE requires hash-to-element even without a separate
    // membership selector. The driver implements that derivation, so the
    // network is a candidate like any other; the exchange itself chooses
    // hash-to-element on this band's evidence.
    XCTAssertNotNil(table.candidate(ssid: Array("net".utf8), atNs: 1, policy: .wpa3SAE))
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
      guard let rates = WiFiFrames.stationRatesBody() else { fatalError("rate fixture") }
      body.append(contentsOf: rates)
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
