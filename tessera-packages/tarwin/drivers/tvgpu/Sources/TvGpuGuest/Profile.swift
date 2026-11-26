/// Exact paravirtual capability bits for the first MosaicDisplay profile.
/// The profile bit itself means single-sample linear BGRA8 clear/blit/present
/// with distinct GPU completion and compositor release, no scaling, blending,
/// compression, shader execution, protected path, video engine, SVA or sparse
/// binding. Features absent from the mask are not emulated and cannot be
/// negotiated. Unknown bits are rejected rather than reinterpreted by a later
/// version-1 implementation.
public enum TvGpuParavirtualFeature {
  public static let mosaicDisplay1: UInt64 = 1 << 0
  public static let userModeQueue: UInt64 = 1 << 1
  public static let contextCounters: UInt64 = 1 << 2
  /// The device model receives every access to a queue's doorbell page and
  /// fails loads and instruction fetches to the accessing processor
  /// (`TvGpuDoorbellPage`). A guest kernel cannot make a page store-only
  /// with its own translation, so this is what lets it grant the page as
  /// write-only (Tarwin.md section 22.3, Tarwin.md section 22).
  public static let trappedDoorbell: UInt64 = 1 << 3
  public static let validMask: UInt64 = (1 << 4) - 1
  /// The transport implemented by this package is a user-mode ring transport
  /// notified through a granted doorbell page; without all three baseline
  /// facts there is no MosaicDisplay version-1 lane to publish. Optional
  /// features remain explicit bits in the negotiation.
  public static let requiredProfile1: UInt64 = mosaicDisplay1 | userModeQueue | trappedDoorbell
}

/// Immutable trusted adapter capability snapshot for one device epoch. The
/// device registry owns the epoch transition; this value is copied into a
/// negotiation only after exact validation and is never mutated in place.
/// Capacity limits are part of the snapshot because ring geometry is fixed at
/// context setup rather than read from writable memory.
public struct TvGpuParavirtualCapabilities: Equatable, Sendable {
  public let device: UInt64
  public let slotEpoch: UInt64
  public let features: UInt64
  public let maximumCommandCapacity: Int
  public let maximumReceiptCapacity: Int

  public init?(
    device: UInt64,
    slotEpoch: UInt64,
    features: UInt64,
    maximumCommandCapacity: Int,
    maximumReceiptCapacity: Int
  ) {
    guard device != 0, slotEpoch != 0,
      features & ~TvGpuParavirtualFeature.validMask == 0,
      TvGpuTransportLayout.validCapacity(maximumCommandCapacity),
      TvGpuTransportLayout.validCapacity(maximumReceiptCapacity)
    else { return nil }
    self.device = device
    self.slotEpoch = slotEpoch
    self.features = features
    self.maximumCommandCapacity = maximumCommandCapacity
    self.maximumReceiptCapacity = maximumReceiptCapacity
  }
}

/// The immutable result of explicit context-setup negotiation. It binds the
/// authenticated client and context, device epoch, additive profile version,
/// exact negotiated feature subset and fixed ring geometry. Endpoint and lane
/// constructors consume this proof instead of accepting geometry or identity
/// from an untrusted caller at use time.
public struct TvGpuQueueNegotiation: Equatable, Sendable {
  public let client: UInt64
  public let context: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let profileVersion: UInt16
  public let features: UInt64
  public let commandCapacity: Int
  public let receiptCapacity: Int

  private init(
    client: UInt64, context: UInt64, device: UInt64, slotEpoch: UInt64,
    features: UInt64, commandCapacity: Int, receiptCapacity: Int
  ) {
    self.client = client
    self.context = context
    self.device = device
    self.slotEpoch = slotEpoch
    profileVersion = 1
    self.features = features
    self.commandCapacity = commandCapacity
    self.receiptCapacity = receiptCapacity
  }

  /// Negotiate version 1 exactly. `requestedFeatures` is the complete set of
  /// optional feature bits the client will use; requesting a valid bit the
  /// adapter does not have fails, as does requesting an unknown bit or another
  /// profile version. There is no silent fallback to a weaker or different
  /// profile. The MosaicDisplay baseline is mandatory for version 1 and is
  /// always present in a successful result.
  public static func negotiate(
    capabilities: TvGpuParavirtualCapabilities,
    client: UInt64,
    context: UInt64,
    profileVersion: UInt16,
    requestedFeatures: UInt64,
    commandCapacity: Int,
    receiptCapacity: Int
  ) -> Self? {
    guard client != 0, context != 0, profileVersion == 1,
      requestedFeatures & ~TvGpuParavirtualFeature.validMask == 0,
      capabilities.features & TvGpuParavirtualFeature.requiredProfile1
        == TvGpuParavirtualFeature.requiredProfile1,
      capabilities.features & requestedFeatures == requestedFeatures,
      TvGpuTransportLayout.validCapacity(commandCapacity),
      TvGpuTransportLayout.validCapacity(receiptCapacity),
      commandCapacity <= capabilities.maximumCommandCapacity,
      receiptCapacity <= capabilities.maximumReceiptCapacity
    else { return nil }
    return TvGpuQueueNegotiation(
      client: client, context: context, device: capabilities.device,
      slotEpoch: capabilities.slotEpoch,
      features: TvGpuParavirtualFeature.requiredProfile1 | requestedFeatures,
      commandCapacity: commandCapacity, receiptCapacity: receiptCapacity)
  }

  /// Rebuild a negotiation from facts a trusted device interface already
  /// validated atomically at acceptance time (the `tessera.tvgpu` device
  /// interface, decisions GP-074 and GP-075). Every rule of `negotiate` is
  /// applied again to the exact stored fields; a reconstruction can only
  /// fail if the stored fields were never a valid acceptance.
  public static func reconstruct(
    client: UInt64, context: UInt64, device: UInt64, slotEpoch: UInt64,
    features: UInt64, commandCapacity: Int, receiptCapacity: Int
  ) -> Self? {
    guard client != 0, context != 0, device != 0, slotEpoch != 0,
      features & ~UInt64(validMask) == 0,
      features & TvGpuParavirtualFeature.requiredProfile1
        == TvGpuParavirtualFeature.requiredProfile1,
      TvGpuTransportLayout.validCapacity(commandCapacity),
      TvGpuTransportLayout.validCapacity(receiptCapacity)
    else { return nil }
    return TvGpuQueueNegotiation(
      client: client, context: context, device: device, slotEpoch: slotEpoch,
      features: features, commandCapacity: commandCapacity,
      receiptCapacity: receiptCapacity)
  }

  private static var validMask: UInt64 { TvGpuParavirtualFeature.validMask }

  /// Exact identity and epoch binding shared by endpoint and lane setup.
  public func binds(grant: MosaicGrant) -> Bool {
    grant.client == client && grant.context == context && grant.epoch == slotEpoch
  }
}
