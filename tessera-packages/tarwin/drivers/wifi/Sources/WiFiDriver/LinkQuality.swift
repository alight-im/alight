/// Link-quality evidence of one connected Wi-Fi association.
///
/// The value is deliberately evidence, not a prediction or a roaming
/// decision. `latestSignalDbm` is the receive signal strength hardware
/// reported with the newest frame carrying the associated BSSID as its
/// transmitter address on the association channel. That is link evidence,
/// never cryptographic proof of origin. Beacon evidence is kept separately
/// because beacons are the periodic measurement a wireless service can
/// compare across time; data and management traffic may be intermittent.
/// Timestamps use the composition clock supplied with radio indications.
/// The initial sample is the scan observation whose candidate evidence the
/// association consumed, so a newly-connected station never reports that
/// it knows nothing about the link it just chose.
public struct WiFiLinkQuality: Equatable, Sendable {
  /// Signal in signed dBm of the newest attributed frame.
  public private(set) var latestSignalDbm: Int
  /// Composition-clock time of that newest frame.
  public private(set) var latestAtNs: UInt64
  /// Signal in signed dBm of the newest attributed beacon, when one has
  /// been observed. The scan seed is beacon or probe-response evidence and
  /// therefore initializes this field as the association's baseline.
  public private(set) var latestBeaconSignalDbm: Int?
  /// Composition-clock time of the newest beacon evidence.
  public private(set) var latestBeaconAtNs: UInt64?
  /// Attributed samples composing this evidence, including the initial
  /// scan observation. The count saturates rather than wrapping: after
  /// `UInt64.max` samples its exact value is no longer representable, but
  /// additional evidence remains correctly reflected in the signal and
  /// time fields.
  public private(set) var sampleCount: UInt64

  /// Seed quality evidence from the scan record selected for association.
  public init(scanSignalDbm: Int, observedAtNs: UInt64) {
    latestSignalDbm = scanSignalDbm
    latestAtNs = observedAtNs
    latestBeaconSignalDbm = scanSignalDbm
    latestBeaconAtNs = observedAtNs
    sampleCount = 1
  }

  /// Record one frame carrying the associated BSSID as its transmitter
  /// address on the association channel. Beacon evidence updates the beacon
  /// baseline as well as the latest sample.
  public mutating func record(signalDbm: Int, beacon: Bool, atNs: UInt64) {
    latestSignalDbm = signalDbm
    latestAtNs = atNs
    if beacon {
      latestBeaconSignalDbm = signalDbm
      latestBeaconAtNs = atNs
    }
    if sampleCount < UInt64.max { sampleCount += 1 }
  }
}
