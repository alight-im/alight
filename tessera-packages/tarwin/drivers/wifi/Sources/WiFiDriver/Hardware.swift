/// The hardware contract between the Wi-Fi MLME and a specific radio
/// driver.
///
/// The MLME owns every decision above the MAC header it composes: which
/// network is a candidate, which frame is an answer, which proof is
/// sufficient. The hardware owns everything physical: the frame check
/// sequence, airtime access, retransmission of unacknowledged frames,
/// duplicate detection of retried frames, channel tuning, encryption and
/// decryption once keys are installed.
/// Nothing crosses this boundary in raw trusted-memory form: frames the
/// hardware delivers have their FCS validated and stripped, and frames
/// the MLME emits are complete MAC frames the hardware may not rewrite.
public protocol WiFiHardware {
  /// Tune the radio to one band-qualified primary channel.
  /// `maximumTransmitPowerdBm` is the regulatory ceiling the
  /// radio must enforce while tuned there; nil carries no ceiling tighter
  /// than the hardware's own minimum capability. `scanAddress` is present
  /// only for scan tuning: the radio must accept unicast probe responses
  /// to that randomized individual address while it remains on the scan
  /// channel. Operational tuning passes nil and must restore reception of
  /// the station address rather than retaining scan-address admission.
  func tune(channel: WiFiChannel, maximumTransmitPowerdBm: Int?, scanAddress: [UInt8]?) throws
  /// Transmit one complete MAC frame. The hardware appends the FCS,
  /// honours airtime access and performs its own retransmissions. Header
  /// evidence is never rewritten: when the caller sets the Protected Frame
  /// bit the hardware encrypts and encapsulates the body for air, but the
  /// bit, addresses, sequence control and distribution-system flags are the
  /// caller's exact frame. Frames with the bit clear go out unprotected;
  /// whether they are admissible is the caller's protocol decision.
  func transmit(_ frame: [UInt8]) throws
  /// Install or replace the pairwise temporal key and the group temporal
  /// key for the connected association. When management frame protection
  /// is negotiated the integrity key is present and the hardware must use
  /// it for BIP filtering; when absent the hardware must not invent or
  /// retain one. The hardware must not emit protected frames before this
  /// returns and must not accept protected frames for keys it does not
  /// hold. For a PMF association it must also reject unauthenticated
  /// unicast robust management frames before they reach the MLME.
  func installKeys(
    pairwise: [UInt8], group: [UInt8], groupIdentifier: UInt8,
    integrity: WiFiKeys.IntegrityKey?
  ) throws
  /// Replace group temporal key material, on a validated rotation while
  /// connected. The pairwise key is untouched. `integrity` replaces the
  /// IGTK when the rotation carried one; when it is nil the rotation did
  /// not rotate management key material and the prior IGTK, if any,
  /// remains installed.
  func installGroupKey(
    key: [UInt8], identifier: UInt8, integrity: WiFiKeys.IntegrityKey?
  ) throws
  /// Drop every key. After teardown or deauthentication no protected
  /// frame may be emitted or accepted.
  func clearKeys() throws
}

/// One frame the hardware received: complete bytes after FCS validation
/// and stripping. A frame whose Protected Frame bit was set is delivered
/// only after decryption and authentication for a key the hardware holds,
/// with the CCMP encapsulation removed and the header's protected evidence
/// preserved. The receive signal strength is in signed dBm and `channel`
/// is the channel it arrived on.
public struct WiFiIndication: Equatable {
  public let frame: [UInt8]
  public let signal: Int
  public let channel: WiFiChannel

  public init(frame: [UInt8], signal: Int, channel: WiFiChannel) {
    self.frame = frame
    self.signal = signal
    self.channel = channel
  }
}

/// The composition-facing binding: one MLME driving one hardware instance,
/// applying the machine's actions in order. Actions are total: a hardware
/// refusal of any action ends the attempt through the machine's own
/// failure path rather than leaving half-applied radio state.
public struct WiFiStationBinding<H: WiFiHardware> {
  public private(set) var mlme: WiFiMLME
  private let hardware: H

  public init(mlme: WiFiMLME, hardware: H) {
    self.mlme = mlme
    self.hardware = hardware
  }

  /// Apply the actions one input produced, oldest first, stopping at the
  /// first hardware refusal. Key installation order is the machine's
  /// contract and is never resequenced here.
  public mutating func apply(_ input: WiFiMLME.Input) throws -> [WiFiMLME.Action] {
    let actions = mlme.advance(input)
    for action in actions {
      switch action {
      case .transmit(let frame): try hardware.transmit(frame)
      case .scanChannel(let channel, let power, _, let scanAddress):
        try hardware.tune(
          channel: channel, maximumTransmitPowerdBm: power, scanAddress: scanAddress)
      case .tune(let channel, let power):
        try hardware.tune(channel: channel, maximumTransmitPowerdBm: power, scanAddress: nil)
      case .installKeys(let pairwise, let group, let identifier, let integrity):
        try hardware.installKeys(
          pairwise: pairwise, group: group, groupIdentifier: identifier, integrity: integrity)
      case .installGroupKey(let key, let identifier, let integrity):
        try hardware.installGroupKey(key: key, identifier: identifier, integrity: integrity)
      case .clearKeys: try hardware.clearKeys()
      case .powerSave(_):
        // Radio sleep scheduling is composition policy above the frame
        // contract. The binding must still transmit the exact transition
        // and PS-Poll frames; nothing physical is implied by forwarding
        // this edge here.
        break
      case .connected, .failed: break
      }
    }
    return actions
  }

  /// Feed one hardware indication at the composition's clock time.
  public mutating func receive(_ indication: WiFiIndication, atNs: UInt64) throws
    -> [WiFiMLME.Action]
  {
    try apply(.frame(indication.frame, signal: indication.signal, channel: indication.channel, atNs: atNs))
  }
}
