// The xHCI debug capability (xHCI specification section 7.6) as a polled
// register file. The debug capability is independent of the host controller
// driver: the xHC presents a USB debug device on its debug port by itself,
// handles endpoint zero in hardware, and moves bulk bytes through two
// transfer rings and one event ring the target system owns. Nothing here
// takes an interrupt, allocates, or waits on anything but the port, so a
// debugger byte pump can run with every processor stopped.
//
// Register block, byte offsets from the capability base:
//   0x00 DCID     capability identification (id 0x0a, next pointer 15:8)
//   0x04 DCDB     doorbell: ring target in bits 15:8 (0 = out, 1 = in)
//   0x08 DCERSTSZ event ring segment table size
//   0x10 DCERSTBA event ring segment table base address, 64 bit
//   0x18 DCERDP   event ring dequeue pointer, 64 bit; write bit 3 clears
//                 the event handler busy condition
//   0x20 DCCTRL   control
//   0x24 DCST     status
//   0x28 DCPORTSC port status and control
//   0x30 DCCP     debug capability context pointer, 64 bit
//   0x38 DCDDI1   device descriptor info 1: vendor 31:16, protocol 15:0
//   0x3c DCDDI2   device descriptor info 2: revision 31:16, product 15:0

/// Access to the xHCI register space the capability lives in, by byte
/// offset from the base of the controller's register space. The composition
/// knows whether the space is memory-mapped or reached another way. Reads
/// and writes are one aligned 32-bit access each; the engine breaks its
/// 64-bit registers into low-then-high halves as the specification orders
/// them.
public protocol UsbDebugRegisters {
  func load32(_ offset: Int) -> UInt32
  func store32(_ offset: Int, _ value: UInt32)
}

extension UsbDebugRegisters {
  public func load64(_ offset: Int) -> UInt64 {
    UInt64(load32(offset)) | UInt64(load32(offset + 4)) << 32
  }
  public func store64(_ offset: Int, _ value: UInt64) {
    store32(offset, UInt32(truncatingIfNeeded: value))
    store32(offset + 4, UInt32(truncatingIfNeeded: value >> 32))
  }
}

public enum UsbDebugCapability {
  /// The extended capability identification of the debug capability.
  public static let capabilityID: UInt32 = 0x0a

  // Register offsets from the capability base.
  public static let identification = 0x00
  public static let doorbell = 0x04
  public static let eventRingSegmentTableSize = 0x08
  public static let eventRingSegmentTableBase = 0x10
  public static let eventRingDequeue = 0x18
  public static let control = 0x20
  public static let status = 0x24
  public static let portStatusControl = 0x28
  public static let contextPointer = 0x30
  public static let deviceInfo1 = 0x38
  public static let deviceInfo2 = 0x3c

  // DCCTRL bits.
  public static let controlRun: UInt32 = 1 << 0
  // Bit 1 enables port link status change events. It is not a port
  // enable: the debug capability's port is enabled by the enable bit.
  public static let controlLinkStatusEvent: UInt32 = 1 << 1
  public static let controlHaltOut: UInt32 = 1 << 2
  public static let controlHaltIn: UInt32 = 1 << 3
  public static let controlRunChange: UInt32 = 1 << 4
  public static let controlEnable: UInt32 = 1 << 31

  // DCPORTSC bits.
  public static let portConnect: UInt32 = 1 << 0
  public static let portEnabled: UInt32 = 1 << 1
  public static let portConnectChange: UInt32 = 1 << 17
  public static let portResetChange: UInt32 = 1 << 21
  public static let portLinkChange: UInt32 = 1 << 22
  public static let portConfigChange: UInt32 = 1 << 23

  /// Doorbell targets: the debug capability has exactly two transfer rings.
  public static let doorbellOut: UInt32 = 0
  public static let doorbellIn: UInt32 = 1

  /// Endpoint identifiers transfer events carry in control bits 20:16. In
  /// the endpoint numbering the specification keeps for the debug device
  /// the bulk-out endpoint is endpoint one out and the bulk-in endpoint
  /// endpoint one in.
  public static let endpointOut: UInt32 = 2
  public static let endpointIn: UInt32 = 3

  /// Maximum packet size of the debug device's bulk endpoints.
  public static let maxPacket: UInt32 = 1024

  /// HCCPARAMS1 in the capability register space; the extended capability
  /// list pointer is its high half in units of 32-bit words.
  static let hccParams1 = 0x10

  /// The byte offset of the debug capability's register block in the
  /// controller's register space, or nil when the controller's extended
  /// capability list has none. The list starts at the dword offset in the
  /// high half of HCCPARAMS1 and each entry's byte 1 holds the dword offset
  /// of the next; both walks are bounded against a list that loops.
  public static func offset<Registers: UsbDebugRegisters>(in registers: Registers) -> Int? {
    let params = registers.load32(hccParams1)
    var dwordOffset = Int(params >> 16)
    var steps = 0
    while dwordOffset != 0, steps < 64 {
      let byteOffset = dwordOffset << 2
      let dword = registers.load32(byteOffset)
      if dword & 0xff == capabilityID { return byteOffset }
      dwordOffset = Int(dword >> 8 & 0xff)
      steps += 1
    }
    return nil
  }
}
