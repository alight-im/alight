/// Hardware offload declarations of a network interface.
///
/// These are the same bits carried by a network ring frame record (Tarwin
/// section 21.4). On transmit they request the hardware action; on a receive
/// completion they report what the driver did. Absent bits mean software
/// fallback, never failure. No bits outside this mask exist in the current
/// wire contract.
public struct NetworkInterfaceOffloads: OptionSet, Equatable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  /// IP/TCP/UDP checksum validation and generation.
  public static let checksum = NetworkInterfaceOffloads(rawValue: 1)
  /// TCP segmentation offload: the device splits one oversized TCP write.
  public static let tcpSegmentation = NetworkInterfaceOffloads(rawValue: 2)
  /// UDP segmentation and coalesced ingress delivery.
  public static let udpSegmentation = NetworkInterfaceOffloads(rawValue: 4)
  /// TCP receive coalescing.
  public static let receiveCoalescing = NetworkInterfaceOffloads(rawValue: 8)
  /// 802.1Q tag insertion and removal.
  public static let vlan = NetworkInterfaceOffloads(rawValue: 16)

  /// Every bit the wire record defines.
  public static let wireMask: UInt32 = 0x1f

  /// Whether no unknown bits are present. The option set can represent a
  /// hostile or future word; registration and record admission use this
  /// predicate rather than silently ignoring those bits.
  public var hasOnlyWireBits: Bool { rawValue & ~Self.wireMask == 0 }

  /// Whether the word uses TCP or UDP segmentation metadata.
  public var usesSegmentation: Bool {
    intersection([.tcpSegmentation, .udpSegmentation]).isEmpty == false
  }

  /// Validates the offload/segment-size half of one frame record.
  ///
  /// A segmentation request or report is meaningless without the payload
  /// size hardware used or must use; without segmentation the field is
  /// absent rather than noise. A VLAN tag may be nonzero only when the VLAN
  /// bit moved it out of the frame bytes.
  public func validFrameMetadata(segmentSize: UInt32, vlanTag: UInt16) -> Bool {
    guard hasOnlyWireBits else { return false }
    let segmentGeometry = usesSegmentation ? segmentSize > 0 : segmentSize == 0
    return segmentGeometry && (contains(.vlan) || vlanTag == 0)
  }

  /// Validates the stronger completion-report rule: receive coalescing is
  /// not a protocol of its own and must say whether the train is TCP or UDP.
  public func validCompletionMetadata(segmentSize: UInt32, vlanTag: UInt16) -> Bool {
    guard validFrameMetadata(segmentSize: segmentSize, vlanTag: vlanTag) else { return false }
    return !contains(.receiveCoalescing) || usesSegmentation
  }
}
