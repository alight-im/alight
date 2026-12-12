import TarwinNetIPv6
import TarwinNetWire

/// One Ethernet frame's header, read in place (decision NET-089).
/// `payload` is where its network-layer bytes begin: fourteen bytes into an
/// untagged or hardware-detagged frame, eighteen into a frame carrying its
/// single 802.1Q tag in the bytes. `vlan` is the identifier only, never the
/// priority bits; zero is both untagged and a priority tag, as 802.1Q defines.
public struct EthernetFrameView: Equatable, Sendable {
  public let destination: LinkAddress
  public let source: LinkAddress
  public let etherType: UInt16
  public let payload: Int
  public let vlan: UInt16
  /// The driver removed the tag and reported it in the completion record.
  public let hardwareTagged: Bool

  public init(
    destination: LinkAddress, source: LinkAddress, etherType: UInt16, payload: Int,
    vlan: UInt16, hardwareTagged: Bool
  ) {
    self.destination = destination
    self.source = source
    self.etherType = etherType
    self.payload = payload
    self.vlan = vlan
    self.hardwareTagged = hardwareTagged
  }

  /// The network-layer bytes and any link padding, checked inside the frame.
  public func payload(in frame: PacketBytes) -> PacketBytes? {
    frame.suffix(from: payload)
  }
}

/// Parse the Ethernet header and the implemented 802.1Q receive profile
/// without copying the frame. Nil covers a short frame, an 802.1ad tag, a
/// second tag, a tag both in the bytes and reported by hardware, and a short
/// tagged frame. A tag reported by hardware is trusted only as completion
/// metadata: the bytes are already detagged by the device contract.
func ethernetFrameView(
  _ frame: PacketBytes, offloads: UInt32 = 0, vlanTag: UInt16 = 0
) -> EthernetFrameView? {
  guard frame.count >= 14,
    let destination = LinkAddress(frame, at: 0),
    let source = LinkAddress(frame, at: 6)
  else { return nil }
  let reported = offloads & netFrameOffloadVlan != 0
  let outer = word(frame, 12)
  if outer == 0x8100 || outer == 0x88a8 {
    guard outer == 0x8100, !reported, frame.count >= 18 else { return nil }
    let inner = word(frame, 16)
    guard inner != 0x8100, inner != 0x88a8 else { return nil }
    return EthernetFrameView(
      destination: destination, source: source, etherType: UInt16(inner), payload: 18,
      vlan: UInt16(word(frame, 14) & 0xfff), hardwareTagged: false)
  }
  return EthernetFrameView(
    destination: destination, source: source, etherType: UInt16(outer), payload: 14,
    vlan: reported ? vlanTag & 0xfff : 0, hardwareTagged: reported)
}
