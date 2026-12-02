// PCIe tunnel approval for USB4 and Thunderbolt routers (DeviceKit.md
// section 10.2.3). Pure decision logic: the router driver owns tunnel
// establishment, the security service owns the lock state, the user owns the
// approval, and the shell owns the persistent seen-device record. DMA from
// tunneled devices is confined by the IOMMU in every case — approval or not,
// that confinement is the kernel's slot mechanism (Tarwin.md section 19.4),
// never a decision of this policy.

/// The identity of a tunneled device as the router reports it: the router's
// own stable identity and the device's identity string within it (its vendor
/// and device IDs plus serial number where one exists). Opaque bytes here;
/// the shell's persistent record keys on their exact value.
public struct TunneledDeviceIdentity: Equatable, Sendable {
  public let bytes: [UInt8]

  public init?(bytes: [UInt8]) {
    // An empty identity can never be a key: it would make every unidentified
    // device "seen" after the first approval of any of them.
    guard !bytes.isEmpty, bytes.count <= 256 else { return nil }
    self.bytes = bytes
  }
}

public enum TunnelDecision: Equatable, Sendable {
  /// Establish the tunnel. The device was seen before, or the user approved
  /// it now while the system was unlocked.
  case establish
  /// Do not establish; present the approval prompt. This is exactly the
  /// DK-0060 condition: a tunnel to a device the system has not seen is
  /// awaiting the user's decision. The tunnel stays unestablished until a
  /// later evaluation returns `.establish`.
  case awaitUserApproval
  /// The device has no usable identity, so it can never become "seen";
  /// approving it once would approve every such device forever.
  case refuseUnidentifiableDevice
}

/// Evaluate one PCIe-tunnel request. `previouslySeen` is the shell's
/// persistent record for this exact device identity; `systemUnlocked` is the
/// security service's current fact; `userApproved` is the answer to the
/// prompt of this evaluation. The spec's ordering is strict: approval counts
/// only while the system is unlocked, so a prompt answered while locked
/// establishes nothing, and a locked system never even reaches the prompt
/// state — the tunnel waits, it is never silently established (DV-029).
public func evaluateTunnelRequest(
  identity: TunneledDeviceIdentity?,
  previouslySeen: Bool,
  systemUnlocked: Bool,
  userApproved: Bool
) -> TunnelDecision {
  guard identity != nil else { return .refuseUnidentifiableDevice }
  if previouslySeen { return .establish }
  if systemUnlocked, userApproved { return .establish }
  return .awaitUserApproval
}

/// Whether a granted approval joins the persistent seen-device record. Only
/// an approval given while the system was unlocked is recorded: the spec
/// ties the approval's meaning to the unlocked session, and recording a
/// locked-session answer would let a later boot treat the device as
/// pre-approved on evidence the user never meaningfully gave.
public func recordTunnelApproval(systemUnlocked: Bool, userApproved: Bool) -> Bool {
  systemUnlocked && userApproved
}
