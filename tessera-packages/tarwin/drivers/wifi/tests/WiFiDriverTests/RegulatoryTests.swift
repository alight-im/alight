import XCTest

@testable import WiFiDriver

/// Behavioral and contract-parity tests of band geometry, regulatory scan
/// admission and operational-channel tuning across the 2.4, 5 and 6 GHz
/// bands.
final class RegulatoryTests: XCTestCase {
  private let station: [UInt8] = [2, 0, 0, 0, 0, 1]
  private let accessPoint: [UInt8] = [2, 0, 0, 0, 0, 9]
  private let ssid = Array("regulatory-test".utf8)

  private func entropy() -> [UInt8]? { [UInt8](repeating: 7, count: 32) }

  func testChannelGeometryMatchesTheNumberingContract() throws {
    let cases: [(WiFiBand, UInt8, UInt32)] = [
      (.band2GHz, 1, 2412), (.band2GHz, 13, 2472), (.band2GHz, 14, 2484),
      (.band5GHz, 36, 5180), (.band5GHz, 64, 5320), (.band5GHz, 100, 5500),
      (.band5GHz, 149, 5745), (.band5GHz, 165, 5825),
      (.band6GHz, 1, 5955), (.band6GHz, 5, 5975), (.band6GHz, 21, 6055),
      (.band6GHz, 233, 7115),
    ]
    for (band, number, frequency) in cases {
      guard let channel = WiFiChannel(band: band, number: number) else {
        return XCTFail("valid \(band) channel \(number) refused")
      }
      XCTAssertEqual(frequency, channel.centerFrequencyMHz)
    }
    XCTAssertNil(WiFiChannel(band: .band2GHz, number: 15))
    XCTAssertNil(WiFiChannel(band: .band5GHz, number: 35))
    XCTAssertNil(WiFiChannel(band: .band6GHz, number: 2))
    XCTAssertNil(WiFiChannel(band: .band6GHz, number: 3))
    guard let psc = WiFiChannel(band: .band6GHz, number: 229),
      let nonPSC = WiFiChannel(band: .band6GHz, number: 233)
    else { return XCTFail("6 GHz fixture") }
    XCTAssertTrue(psc.isPreferredScanningChannel)
    XCTAssertFalse(nonPSC.isPreferredScanningChannel)
  }

  func testOverlappingOrAmbiguousDomainEvidenceIsRefused() throws {
    guard
      let active = WiFiRegulatoryRule(
        band: .band5GHz, firstChannel: 36, lastChannel: 48,
        decision: WiFiRegulatoryDecision(use: .activeScanning)),
      let overlapping = WiFiRegulatoryRule(
        band: .band5GHz, firstChannel: 48, lastChannel: 64,
        decision: WiFiRegulatoryDecision(use: .passiveScanningOnly))
    else { return XCTFail("rule fixture") }
    XCTAssertNil(WiFiRegulatoryDomain(region: "US", rules: [active, overlapping]))
    XCTAssertNil(WiFiRegulatoryDomain(region: "us", rules: []))
    XCTAssertNotNil(WiFiRegulatoryDomain(region: "US", rules: [active]))
  }

  private func scanAction(
    _ action: WiFiMLME.Action, channel: WiFiChannel
  ) -> (power: Int?, dwell: UInt64)? {
    guard case .scanChannel(let seen, let power, let dwell, _) = action, seen == channel
    else { return nil }
    return (power, dwell)
  }

  func testPassiveAndProhibitedChannelsControlScanning() throws {
    guard var mlme = WiFiMLME(
      station: station, ssid: ssid, passphrase: Array("passphrase".utf8),
      channels: [12, 14, 13], entropy: entropy)
    else { return XCTFail("construction") }

    var actions = mlme.advance(.start(atNs: 0))
    guard actions.count == 1,
      let first = scanAction(actions[0], channel: 12)
    else { return XCTFail("channel 12 did not open a passive scan: \(actions)") }
    XCTAssertNil(first.power)
    XCTAssertEqual(WiFiMLME.dwellNs, first.dwell)

    actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, scanAction(actions[0], channel: 13) != nil
    else { return XCTFail("channel 14 was not skipped or channel 13 not passive: \(actions)") }

    actions = mlme.advance(.tick(atNs: 2 * WiFiMLME.dwellNs + 2))
    guard actions.count == 1, case .failed(.scanEmpty) = actions[0]
    else { return XCTFail("passive scan without evidence did not end empty: \(actions)") }
  }

  private func beaconBody() -> [UInt8] {
    var body: [UInt8] = [UInt8](repeating: 0, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [1, 0])
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    guard let rates = WiFiFrames.stationRatesBody() else { fatalError("rate fixture") }
    body.append(contentsOf: rates)
    body.append(contentsOf: WiFiElements.composeRSN())
    return body
  }

  func testExplicitFiveGHzDomainScansActivelyAndRetunesForAssociation() throws {
    guard let channel36 = WiFiChannel(band: .band5GHz, number: 36),
      let channel40 = WiFiChannel(band: .band5GHz, number: 40),
      let rule = WiFiRegulatoryRule(
        band: .band5GHz, firstChannel: 36, lastChannel: 48,
        decision: WiFiRegulatoryDecision(use: .activeScanning, maximumTransmitPowerdBm: 17)),
      let domain = WiFiRegulatoryDomain(region: "US", rules: [rule]),
      let beacon = WiFiFrames.encode(
        kind: .beacon, receiver: WiFiFrames.broadcast, transmitter: accessPoint,
        bssid: accessPoint, sequence: 0, body: beaconBody()),
      var mlme = WiFiMLME(
        station: station, ssid: ssid, passphrase: Array("passphrase".utf8),
        channels: [channel36, channel40], entropy: entropy, regulatoryDomain: domain)
    else { return XCTFail("fixture") }

    var actions = mlme.advance(.start(atNs: 0))
    guard actions.count == 2, let scan = scanAction(actions[0], channel: channel36),
      scan.power == 17, case .transmit = actions[1]
    else { return XCTFail("5 GHz active scan absent or power evidence lost: \(actions)") }

    XCTAssertEqual([], mlme.advance(.frame(beacon, signal: -35, channel: channel36, atNs: 10)))
    actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 2, scanAction(actions[0], channel: channel40) != nil
    else { return XCTFail("scan did not advance to channel 40: \(actions)") }

    actions = mlme.advance(.tick(atNs: 2 * WiFiMLME.dwellNs + 2))
    guard actions.count == 2, case .tune(let tuned, let power) = actions[0],
      case .transmit = actions[1]
    else { return XCTFail("association did not begin with an operational tune: \(actions)") }
    XCTAssertEqual(channel36, tuned)
    XCTAssertEqual(17, power)
  }

  func testExplicitSixGHzPassiveScanCarriesBandAndPowerEvidence() throws {
    guard let channel = WiFiChannel(band: .band6GHz, number: 1),
      let rule = WiFiRegulatoryRule(
        band: .band6GHz, firstChannel: 1, lastChannel: 233,
        decision: WiFiRegulatoryDecision(use: .passiveScanningOnly, maximumTransmitPowerdBm: 5)),
      let domain = WiFiRegulatoryDomain(region: "GB", rules: [rule]),
      var mlme = WiFiMLME(
        station: station, ssid: ssid, passphrase: Array("passphrase".utf8),
        channels: [channel], entropy: entropy, regulatoryDomain: domain)
    else { return XCTFail("fixture") }

    let actions = mlme.advance(.start(atNs: 0))
    guard actions.count == 1, let scan = scanAction(actions[0], channel: channel)
    else { return XCTFail("6 GHz passive scan did not open exactly once: \(actions)") }
    XCTAssertEqual(5, scan.power)
    XCTAssertEqual(WiFiMLME.dwellNs, scan.dwell)
  }

  func testCrossChannelEvidenceCannotEnterTheScanTable() throws {
    guard var mlme = WiFiMLME(
      station: station, ssid: ssid, passphrase: Array("passphrase".utf8),
      channels: [1], entropy: entropy)
    else { return XCTFail("construction") }
    var body = beaconBody()
    // In 2.4 GHz the DS element must corroborate the hardware channel.
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 1])
    guard let beacon = WiFiFrames.encode(
      kind: .beacon, receiver: WiFiFrames.broadcast, transmitter: accessPoint,
      bssid: accessPoint, sequence: 0, body: body)
    else { return XCTFail("beacon fixture") }

    _ = mlme.advance(.start(atNs: 0))
    XCTAssertEqual(
      [], mlme.advance(.frame(beacon, signal: -30, channel: 6, atNs: 10)))
    let actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, case .failed(.scanEmpty) = actions[0]
    else { return XCTFail("cross-channel evidence became a candidate: \(actions)") }
  }

  private func countryPayload(
    region: [UInt8] = Array("US ".utf8), triplets: [[UInt8]], padding: [UInt8] = []
  ) -> [UInt8] {
    region + triplets.flatMap { $0 } + padding
  }

  func testCountryElementExpandsSubbandChannelsAndSignedPower() throws {
    // Two subband triplets make the payload length odd, so the wire form
    // carries one zero padding byte. Channel counts are counts in the
    // band raster: first 36 with count 4 means 36, 40, 44 and 48.
    let payload = countryPayload(
      triplets: [[1, 11, 20], [36, 4, 23]], padding: [0])
    guard let country = WiFiCountryEvidence(bytes: payload) else {
      return XCTFail("valid Country element refused")
    }
    XCTAssertEqual("US", country.region)
    XCTAssertEqual(.all, country.environment)
    XCTAssertEqual(
      [
        .subband(firstChannel: 1, channelCount: 11, maximumTransmitPowerdBm: 20),
        .subband(firstChannel: 36, channelCount: 4, maximumTransmitPowerdBm: 23),
      ], country.triplets)
    guard let channel11 = WiFiChannel(band: .band2GHz, number: 11),
      let channel36 = WiFiChannel(band: .band5GHz, number: 36),
      let channel40 = WiFiChannel(band: .band5GHz, number: 40),
      let channel48 = WiFiChannel(band: .band5GHz, number: 48),
      let channel52 = WiFiChannel(band: .band5GHz, number: 52),
      let sixGHz1 = WiFiChannel(band: .band6GHz, number: 1)
    else { return XCTFail("channel fixture") }
    XCTAssertEqual(20, country.maximumTransmitPower(for: channel11))
    for channel in [channel36, channel40, channel48] {
      XCTAssertEqual(23, country.maximumTransmitPower(for: channel))
    }
    XCTAssertNil(country.maximumTransmitPower(for: channel52))
    XCTAssertNil(country.maximumTransmitPower(for: sixGHz1))

    // The power byte is signed two's complement, not a magnitude.
    guard let negative = WiFiCountryEvidence(
      bytes: countryPayload(triplets: [[1, 1, 0xf8]], padding: []))
    else { return XCTFail("negative power fixture") }
    guard let channel1 = WiFiChannel(band: .band2GHz, number: 1)
    else { return XCTFail("channel 1") }
    XCTAssertEqual(-8, negative.maximumTransmitPower(for: channel1))
  }

  func testMalformedCountryAndPowerConstraintEvidenceIsRefused() throws {
    let valid = countryPayload(triplets: [[1, 11, 20], [36, 4, 23]], padding: [0])
    XCTAssertNil(WiFiCountryEvidence(bytes: Array(valid.dropLast())))  // odd length
    XCTAssertNil(WiFiCountryEvidence(bytes: countryPayload(
      triplets: [[1, 11, 20], [36, 4, 23]], padding: [1])))
    XCTAssertNil(WiFiCountryEvidence(bytes: countryPayload(
      triplets: [[1, 0, 20], [36, 1, 20]], padding: [0])))
    XCTAssertNil(WiFiCountryEvidence(bytes: countryPayload(
      triplets: [[1, 11, 20], [11, 1, 20]], padding: [0])))  // overlap
    XCTAssertNil(WiFiCountryEvidence(bytes: countryPayload(
      triplets: [[36, 1, 20], [1, 1, 20]], padding: [0])))  // backwards
    XCTAssertNil(WiFiCountryEvidence(bytes: countryPayload(
      triplets: [[12, 4, 20]], padding: [])))  // expands outside raster
    XCTAssertNil(WiFiCountryEvidence(bytes: countryPayload(
      region: Array("us ".utf8), triplets: [[1, 1, 20]], padding: [])))
    XCTAssertNil(WiFiCountryEvidence(bytes: countryPayload(
      region: Array("USX".utf8), triplets: [[1, 1, 20]], padding: [])))
    XCTAssertNil(WiFiCountryEvidence(bytes: countryPayload(
      triplets: [[201, 81, 32], [202, 81, 0]], padding: [0])))

    guard let country = WiFiCountryEvidence(bytes: valid) else { return XCTFail("valid") }
    let element = WiFiElements.Element(id: WiFiElements.ID.country, bytes: valid)
    switch WiFiElements.country([element]) {
    case .some(.some(let parsed)): XCTAssertEqual(country, parsed)
    default: XCTFail("valid element did not parse")
    }
    switch WiFiElements.country([element, element]) {
    case .some(.none): break
    default: XCTFail("duplicate Country elements accepted")
    }
    let constraint = WiFiElements.Element(id: WiFiElements.ID.powerConstraint, bytes: [3])
    switch WiFiElements.powerConstraint([constraint]) {
    case .some(.some(let value)): XCTAssertEqual(3, value)
    default: XCTFail("valid Power Constraint element did not parse")
    }
    switch WiFiElements.powerConstraint([
      WiFiElements.Element(id: WiFiElements.ID.powerConstraint, bytes: [1, 2]),
    ]) {
    case .some(.none): break
    default: XCTFail("malformed Power Constraint element accepted")
    }
  }

  func testScanRecordCarriesExactRegulatoryObservation() throws {
    let payload = countryPayload(triplets: [[1, 11, 20]], padding: [])
    var body = beaconBody()
    body.append(WiFiElements.ID.country)
    body.append(UInt8(payload.count))
    body.append(contentsOf: payload)
    body.append(contentsOf: [WiFiElements.ID.powerConstraint, 1, 3])
    guard let announcement = WiFiFrames.decodeAnnouncement(body) else {
      return XCTFail("announcement fixture")
    }
    var table = WiFiScanTable()
    let bssid: [UInt8] = [2, 0, 0, 0, 0, 1]
    XCTAssertTrue(table.observe(
      bssid: bssid, announcement: announcement, signal: -30, observedChannel: 6, atNs: 0))
    guard let observation = table.records.first?.regulatory,
      let channel6 = WiFiChannel(band: .band2GHz, number: 6)
    else { return XCTFail("regulatory observation missing") }
    XCTAssertEqual("US", observation.country?.region)
    XCTAssertEqual(17, observation.maximumTransmitPower(for: channel6))

    var malformedBody = beaconBody()
    malformedBody.append(WiFiElements.ID.country)
    malformedBody.append(6)
    malformedBody.append(contentsOf: countryPayload(
      region: Array("US ".utf8), triplets: [[1, 0, 20]], padding: []))
    guard let malformed = WiFiFrames.decodeAnnouncement(malformedBody) else {
      return XCTFail("malformed announcement fixture")
    }
    XCTAssertFalse(table.observe(
      bssid: [2, 0, 0, 0, 0, 2], announcement: malformed, signal: -20,
      observedChannel: 6, atNs: 1))
  }

  func testOperationalTuneAppliesObservedPowerOnlyDownward() throws {
    enum FixtureError: Error { case invalid }
    func actions(announcedPower: UInt8) throws -> [WiFiMLME.Action] {
      guard let rule = WiFiRegulatoryRule(
        band: .band2GHz, firstChannel: 1, lastChannel: 11,
        decision: WiFiRegulatoryDecision(use: .activeScanning, maximumTransmitPowerdBm: 20)),
        let domain = WiFiRegulatoryDomain(region: "US", rules: [rule]),
        var mlme = WiFiMLME(
          station: station, ssid: ssid, passphrase: Array("passphrase".utf8),
          channels: [6], entropy: entropy, regulatoryDomain: domain)
      else { throw FixtureError.invalid }
      var body = beaconBody()
      let payload = countryPayload(triplets: [[1, 11, announcedPower]], padding: [])
      body.append(WiFiElements.ID.country)
      body.append(UInt8(payload.count))
      body.append(contentsOf: payload)
      body.append(contentsOf: [WiFiElements.ID.powerConstraint, 1, 2])
      guard let beacon = WiFiFrames.encode(
        kind: .beacon, receiver: WiFiFrames.broadcast, transmitter: accessPoint,
        bssid: accessPoint, sequence: 0, body: body)
      else { throw FixtureError.invalid }
      _ = mlme.advance(.start(atNs: 0))
      _ = mlme.advance(.frame(beacon, signal: -30, channel: 6, atNs: 10))
      return mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    }

    let lowered = try actions(announcedPower: 12)
    guard lowered.count == 2, case .tune(let tuned, let power) = lowered[0],
      case .transmit = lowered[1]
    else { return XCTFail("lower observed power did not retune same channel: \(lowered)") }
    XCTAssertEqual(.band2GHz, tuned.band)
    XCTAssertEqual(6, tuned.number)
    XCTAssertEqual(10, power)  // 12 dBm country ceiling less 2 dB constraint.

    let notRaised = try actions(announcedPower: 30)
    guard notRaised.count == 1, case .transmit = notRaised[0]
    else { return XCTFail("network evidence raised or repeated operational tune: \(notRaised)") }
  }

  func testObservedRegulatoryPowerOnlyNarrowsTheAuthoritativeDomain() throws {
    guard let baseRule = WiFiRegulatoryRule(
      band: .band2GHz, firstChannel: 1, lastChannel: 13,
      decision: WiFiRegulatoryDecision(use: .activeScanning, maximumTransmitPowerdBm: 20)),
      let fiveRule = WiFiRegulatoryRule(
        band: .band5GHz, firstChannel: 36, lastChannel: 48,
        decision: WiFiRegulatoryDecision(use: .passiveScanningOnly)),
      let domain = WiFiRegulatoryDomain(region: "US", rules: [baseRule, fiveRule]),
      let country = WiFiCountryEvidence(
        bytes: countryPayload(triplets: [[1, 11, 24], [36, 4, 18]], padding: [0]))
    else { return XCTFail("fixture") }
    let observation = WiFiRegulatoryObservation(country: country, powerConstraintDb: 2)
    guard let narrowed = domain.powerConstrained(by: observation) else {
      return XCTFail("same-region observation did not apply")
    }
    guard let channel6 = WiFiChannel(band: .band2GHz, number: 6),
      let channel12 = WiFiChannel(band: .band2GHz, number: 12),
      let channel36 = WiFiChannel(band: .band5GHz, number: 36),
      let channel52 = WiFiChannel(band: .band5GHz, number: 52)
    else { return XCTFail("channels") }

    let six = narrowed.decision(for: channel6)
    XCTAssertEqual(.activeScanning, six.use)
    XCTAssertEqual(20, six.maximumTransmitPowerdBm)  // lower authoritative ceiling wins
    let twelve = narrowed.decision(for: channel12)
    XCTAssertEqual(20, twelve.maximumTransmitPowerdBm)  // unmentioned: unchanged
    let fiveGHz = narrowed.decision(for: channel36)
    XCTAssertEqual(.passiveScanningOnly, fiveGHz.use)  // never made active
    XCTAssertEqual(16, fiveGHz.maximumTransmitPowerdBm)  // 18 - 2 constraint
    XCTAssertEqual(.prohibited, narrowed.decision(for: channel52).use)

    guard let foreign = WiFiCountryEvidence(
      bytes: countryPayload(region: Array("DE ".utf8), triplets: [[1, 11, 10]], padding: []))
    else { return XCTFail("foreign fixture") }
    XCTAssertNil(domain.powerConstrained(
      by: WiFiRegulatoryObservation(country: foreign, powerConstraintDb: 0)))
    XCTAssertNil(domain.powerConstrained(by: WiFiRegulatoryObservation(country: nil)))
  }

  func testRegulatoryParsingAndNarrowingStayBoundedAtScale() throws {
    // The longest element is still one bounded wire object. Repeating parse,
    // lookup and narrowing over scan-scale history must not enlarge the
    // stored evidence or change the resulting finite channel table.
    var triplets: [[UInt8]] = []
    var first = 1
    while triplets.count < 4 {
      triplets.append([UInt8(first), first == 1 ? 11 : 1, 20])
      first = first == 1 ? 36 : first + 4
    }
    guard let country = WiFiCountryEvidence(
      bytes: countryPayload(triplets: triplets, padding: [0]))
    else { return XCTFail("scale country fixture") }
    guard let rule = WiFiRegulatoryRule(
      band: .band2GHz, firstChannel: 1, lastChannel: 13,
      decision: WiFiRegulatoryDecision(use: .activeScanning)),
      let domain = WiFiRegulatoryDomain(region: "US", rules: [rule]),
      let channel6 = WiFiChannel(band: .band2GHz, number: 6)
    else { return XCTFail("scale domain fixture") }
    let observation = WiFiRegulatoryObservation(country: country, powerConstraintDb: 1)
    for _ in 0..<10_000 {
      XCTAssertEqual(19, observation.maximumTransmitPower(for: channel6))
      guard let narrowed = domain.powerConstrained(by: observation) else {
        return XCTFail("narrowing failed")
      }
      XCTAssertEqual(domain.decision(for: channel6).use, narrowed.decision(for: channel6).use)
    }
  }
}
