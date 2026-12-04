/// Reservation namespaces are distinct even when their numeric identifiers
/// happen to be equal. Domain teardown passes this typed token rather than
/// letting a memory pin and a peer consent be confused.
public enum DmaReservation: Equatable {
  case memoryPin(UInt64)
  case peerConsent(UInt64)
}

/// DeviceKit's authenticated agreement that two live slot owners permit one
/// peer-to-peer transfer path. The manager mints this only after both drivers
/// agree to the exact source aperture and access; it is then consumed by the
/// kernel composition under the registry and domain locks. A value of this
/// type is not user-minted authority: `validateConsent` in `createPeer` is the
/// trusted authentication step.
public struct PeerDmaConsent: Equatable, Sendable {
  public let id: UInt64
  public let source: GroupLease
  public let target: GroupLease
  public let aperture: DeviceRange
  public let access: DmaAccess

  public init?(
    id: UInt64, source: GroupLease, target: GroupLease, aperture: DeviceRange,
    access: DmaAccess
  ) {
    guard id != 0, source.node != 0, target.node != 0,
      source.group != 0, target.group != 0, source.group != target.group,
      source.process != 0, target.process != 0,
      source.epoch != 0, target.epoch != 0, aperture.valid()
    else { return nil }
    self.id = id
    self.source = source
    self.target = target
    self.aperture = aperture
    self.access = access
  }
}

/// The peer half of a domain entry. `DmaRetirement.pin` for such an entry is
/// the consent/reservation identifier, not a memory-object pin.
public struct PeerDmaReference: Equatable {
  public let consent: UInt64
  public let sourceGroup: UInt64
  public let sourceEpoch: UInt64
  public let aperture: DeviceRange
  public let access: DmaAccess

  public init(
    consent: UInt64, sourceGroup: UInt64, sourceEpoch: UInt64,
    aperture: DeviceRange, access: DmaAccess
  ) {
    self.consent = consent
    self.sourceGroup = sourceGroup
    self.sourceEpoch = sourceEpoch
    self.aperture = aperture
    self.access = access
  }
}
