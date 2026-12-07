/// Legacy 802.11 power-save protocol evidence: Traffic Indication Map
/// parsing, power-management null frames and PS-Poll retrieval frames.
///
/// Radio sleep scheduling is necessarily hardware and composition policy:
/// only the radio knows when its receiver can be powered and when it must
/// wake for a beacon. The protocol machine is nevertheless exact driver
/// logic, not firmware policy: which frame changes the access point's
/// power state, which TIM bits are evidence for this association, and how
/// buffered unicast traffic is retrieved without reordering or duplication.
public enum WiFiPowerSave {
  /// The largest association identifier in the non-S1G power-save bitmap
  /// contract. Association identifiers are fourteen-bit values, while the
  /// operationally assigned range stops at 2007; zero is never a station's
  /// association identifier.
  public static let maximumAssociationID: UInt16 = 2007

  /// One strictly parsed Traffic Indication Map element payload.
  ///
  /// The bitmap offset arithmetic follows the wire format exactly: the
  /// multicast bit is bit zero of Bitmap Control, while bits one through
  /// seven encode the first present bitmap octet when bit zero is masked
  /// away (`bitmapControl & 0xfe`). This is the same arithmetic as the
  /// independent Linux `__ieee80211_check_tim` helper, expressed here as a
  /// total value rather than a pointer into unparsed bytes.
  public struct TrafficIndicationMap: Equatable, Sendable {
    /// Beacon periods remaining before the next DTIM beacon.
    public let dtimCount: UInt8
    /// Number of beacon periods between DTIM beacons. Zero is malformed:
    /// it cannot define a period.
    public let dtimPeriod: UInt8
    /// Whether this DTIM beacon reports buffered group-addressed traffic.
    /// The bit is meaningful only when `dtimCount` is zero.
    public let groupTrafficBuffered: Bool
    /// The first bitmap octet represented by the partial virtual bitmap.
    public let bitmapOffset: Int
    /// The partial virtual bitmap octets in wire order.
    public let bitmap: [UInt8]

    /// Parse the payload bytes of element identifier 5. The non-S1G form
    /// requires DTIM Count, DTIM Period, Bitmap Control and at least one
    /// bitmap octet. Reserved compression forms outside that shape are not
    /// guessable evidence for this station.
    public init?(bytes: [UInt8]) {
      guard bytes.count >= 4 else { return nil }
      let period = bytes[1]
      guard period != 0, bytes[0] < period else { return nil }
      dtimCount = bytes[0]
      dtimPeriod = period
      groupTrafficBuffered = bytes[0] == 0 && bytes[2] & 1 != 0
      bitmapOffset = Int(bytes[2] & 0xfe)
      bitmap = Array(bytes[3...])
    }

    /// Whether the map reports buffered unicast traffic for `associationID`.
    /// Bits are least-significant-bit-first within each octet and represent
    /// AID zero upward at `bitmapOffset * 8`; an AID outside the partial
    /// bitmap is evidence of no buffered traffic, never a malformed frame.
    public func buffersUnicast(associationID: UInt16) -> Bool {
      guard associationID > 0, associationID <= WiFiPowerSave.maximumAssociationID else { return false }
      let index = Int(associationID / 8)
      guard index >= bitmapOffset else { return false }
      let relative = index - bitmapOffset
      guard relative < bitmap.count else { return false }
      return bitmap[relative] & (1 << (associationID & 7)) != 0
    }
  }

  /// Extract the TIM of one beacon frame body. Beacon fixed fields are the
  /// eight-byte timestamp, two-byte beacon interval and two-byte capability
  /// field, followed by an exact element walk. Absence is nil; a duplicated
  /// or malformed TIM is also nil because ambiguous power evidence can never
  /// safely wake or retrieve traffic.
  public static func trafficIndicationMap(beaconBody: [UInt8]) -> TrafficIndicationMap? {
    guard beaconBody.count >= 12,
      let elements = WiFiElements.walk(Array(beaconBody[12...]))
    else { return nil }
    let matches = elements.filter { $0.id == WiFiElements.ID.tim }
    guard matches.count == 1 else { return nil }
    return TrafficIndicationMap(bytes: matches[0].bytes)
  }

  /// Compose the exact sixteen-byte PS-Poll control frame retrieving one
  /// buffered unicast frame. Frame control is type 1 subtype 10; the
  /// Duration/ID field carries the association identifier in its low
  /// fourteen bits with the two PS-Poll marker bits set. Address one is
  /// the access point and address two the station; the control form has no
  /// address three, sequence control or payload.
  public static func composePSPoll(
    associationID: UInt16, bssid: [UInt8], station: [UInt8]
  ) -> [UInt8]? {
    guard associationID > 0, associationID <= maximumAssociationID,
      WiFiFrames.isAddress(bssid), WiFiFrames.isAddress(station)
    else { return nil }
    let control: UInt16 = (1 << 2) | (10 << 4)
    let identifier: UInt16 = 0xc000 | associationID
    var frame: [UInt8] = [
      UInt8(truncatingIfNeeded: control), UInt8(truncatingIfNeeded: control >> 8),
      UInt8(truncatingIfNeeded: identifier), UInt8(truncatingIfNeeded: identifier >> 8),
    ]
    frame.append(contentsOf: bssid)
    frame.append(contentsOf: station)
    return frame
  }

  /// Compose the empty data frame that tells the access point which power
  /// state this station enters after the frame exchange. WMM associations
  /// use QoS Null because that is their ordinary data form; legacy
  /// associations use Null function data. Null-function power-management
  /// frames are deliberately unprotected even in an RSNA: they carry no
  /// MSDU, and the independent mac80211 construction marks the same frame
  /// do-not-encrypt. Their power bit is nevertheless exact because a
  /// forged transition can deny service but cannot expose or alter payload
  /// traffic.
  public static func composePowerModeTransition(
    enteringPowerSave: Bool, usesQoS: Bool, associationID: UInt16,
    bssid: [UInt8], station: [UInt8], sequence: UInt16
  ) -> [UInt8]? {
    guard associationID > 0, associationID <= maximumAssociationID else { return nil }
    return WiFiFrames.encode(
      kind: usesQoS ? .qosNullData : .nullData,
      receiver: bssid, transmitter: station, bssid: bssid,
      sequence: sequence, toDS: true, powerManagement: enteringPowerSave,
      protected: false, body: [])
  }
}
