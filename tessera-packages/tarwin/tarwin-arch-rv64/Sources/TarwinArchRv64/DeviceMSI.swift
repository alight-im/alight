/// Device MSI and MSI-X routing through a RISC-V IMSIC supervisor interrupt
/// file (Tarwin §18.2). The platform owns identity allocation and the IOMMU's
/// authorization of the write; this type owns the exact architectural message
/// shape once one contiguous identity run has been allocated: the write
/// address is the target interrupt file and the write data is the interrupt
/// identity. PCI MSI vector numbers occupy the low message-data bits, so a
/// multi-message run must start at an identity aligned to its power-of-two
/// count. MSI-X vectors are separate runs of one and need no such alignment.
public struct RvIMSICMessage: Equatable, Sendable {
  public let address: UInt64
  public let data: UInt32

  @_semantics("tarwin.context.any")
  public init(address: UInt64, data: UInt32) {
    self.address = address
    self.data = data
  }
}

/// The platform's IMSIC target-address layout, exactly as firmware describes
/// it. Widths and shifts are validated once here through the same constructor
/// used for every emitted address; per-hart indices are validated again when
/// a route is constructed or retargeted.
public struct RvIMSICInterruptFileLayout: Equatable, Sendable {
  public let base: UInt64
  public let guestIndexBits: UInt8
  public let hartIndexBits: UInt8
  public let groupIndexBits: UInt8
  public let groupIndexShift: UInt8

  @_semantics("tarwin.context.any")
  public init?(
    base: UInt64,
    guestIndexBits: UInt8,
    hartIndexBits: UInt8,
    groupIndexBits: UInt8,
    groupIndexShift: UInt8
  ) {
    guard RvIMSIC.interruptFileAddress(
      base: base,
      guestIndexBits: guestIndexBits,
      hartIndexBits: hartIndexBits,
      groupIndexBits: groupIndexBits,
      groupIndexShift: groupIndexShift,
      hartIndex: 0,
      guestIndex: 0,
      groupIndex: 0) != nil
    else { return nil }
    self.base = base
    self.guestIndexBits = guestIndexBits
    self.hartIndexBits = hartIndexBits
    self.groupIndexBits = groupIndexBits
    self.groupIndexShift = groupIndexShift
  }

  @_semantics("tarwin.context.any")
  public func address(
    hartIndex: UInt32,
    guestIndex: UInt32 = 0,
    groupIndex: UInt32 = 0
  ) -> UInt64? {
    RvIMSIC.interruptFileAddress(
      base: base,
      guestIndexBits: guestIndexBits,
      hartIndexBits: hartIndexBits,
      groupIndexBits: groupIndexBits,
      groupIndexShift: groupIndexShift,
      hartIndex: hartIndex,
      guestIndex: guestIndex,
      groupIndex: groupIndex)
  }
}

/// One contiguous device-interrupt identity run aimed at one interrupt file.
/// `firstIdentity` is never one of the kernel IPI identities. The run is
/// entirely inside the file's implemented identity range. A multi-message PCI
/// MSI run is aligned so the device's vector-number bits name exactly the
/// allocated identities; a run of one is the MSI-X form.
public struct RvIMSICDeviceMSI: Equatable, Sendable {
  public let firstIdentity: UInt32
  public let vectorCount: UInt32
  public let implementedIdentities: UInt32
  public let hartIndex: UInt32
  public let guestIndex: UInt32
  public let groupIndex: UInt32
  public let layout: RvIMSICInterruptFileLayout
  public let interruptFileAddress: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    firstIdentity: UInt32,
    vectorCount: UInt32,
    implementedIdentities: UInt32,
    layout: RvIMSICInterruptFileLayout,
    hartIndex: UInt32,
    guestIndex: UInt32 = 0,
    groupIndex: UInt32 = 0
  ) {
    guard vectorCount != 0, vectorCount <= 32,
      vectorCount & (vectorCount - 1) == 0,
      implementedIdentities >= RvIMSIC.minimumArchitecturalIdentities,
      implementedIdentities <= RvIMSIC.maximumIdentity,
      implementedIdentities & 63 == 63,
      firstIdentity >= RvKernelIPI.firstDeviceIdentity,
      firstIdentity <= implementedIdentities,
      vectorCount <= implementedIdentities - firstIdentity + 1,
      vectorCount == 1 || firstIdentity & (vectorCount - 1) == 0,
      let fileAddress = layout.address(
        hartIndex: hartIndex, guestIndex: guestIndex, groupIndex: groupIndex)
    else { return nil }
    self.firstIdentity = firstIdentity
    self.vectorCount = vectorCount
    self.implementedIdentities = implementedIdentities
    self.hartIndex = hartIndex
    self.guestIndex = guestIndex
    self.groupIndex = groupIndex
    self.layout = layout
    interruptFileAddress = fileAddress
  }

  /// The architectural interrupt identity a device writes for `vector`.
  @_semantics("tarwin.context.any")
  public func identity(vector: UInt32) -> UInt32? {
    guard vector < vectorCount else { return nil }
    return firstIdentity + vector
  }

  /// The exact MSI/MSI-X address-data pair programmed for `vector`. Every
  /// vector of one IMSIC run uses the same interrupt-file address; only the
  /// identity in the data word changes.
  @_semantics("tarwin.context.any")
  public func message(vector: UInt32) -> RvIMSICMessage? {
    guard let identity = identity(vector: vector) else { return nil }
    return RvIMSICMessage(address: interruptFileAddress, data: identity)
  }

  /// The same identity run aimed at another file index. The composition owns
  /// masking, device reprogramming and synchronization of messages already in
  /// flight; this constructs only the validated replacement route.
  @_semantics("tarwin.context.any")
  public func retargeted(
    hartIndex newHartIndex: UInt32,
    guestIndex newGuestIndex: UInt32? = nil,
    groupIndex newGroupIndex: UInt32? = nil
  ) -> RvIMSICDeviceMSI? {
    RvIMSICDeviceMSI(
      firstIdentity: firstIdentity,
      vectorCount: vectorCount,
      implementedIdentities: implementedIdentities,
      layout: layout,
      hartIndex: newHartIndex,
      guestIndex: newGuestIndex ?? guestIndex,
      groupIndex: newGroupIndex ?? groupIndex)
  }
}
