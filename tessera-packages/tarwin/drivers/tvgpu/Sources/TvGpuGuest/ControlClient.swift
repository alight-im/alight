/// MMIO access the guest driver uses for the `tessera.tvgpu` control page.
/// The implementation owns the mapping, cache attributes and exact access
/// instructions. Offsets are within the device region, not a guest physical
/// address. A nil load or false store is a failed access in a hosted or
/// mediated implementation; on a real faulting access the machine may not
/// return at all. All calls are on the driver's serialized control path.
public protocol TvGpuControlMmio: ~Copyable {
  mutating func loadControl32(offset: UInt64) -> UInt32?
  mutating func loadControl64(offset: UInt64) -> UInt64?
  mutating func storeControl32(offset: UInt64, value: UInt32) -> Bool
  mutating func storeControl64(offset: UInt64, value: UInt64) -> Bool
}

/// The immutable identity and limits read from one live device generation.
/// The control page is device-mediated state, not guest memory; these facts
/// are trusted only with the device epoch they were read under.
public struct TvGpuControlProbe: Equatable, Sendable {
  public let deviceEpoch: UInt64
  public let features: UInt64
  public let maximumCommandCapacity: Int
  public let maximumReceiptCapacity: Int
  public let laneCount: Int

  public init?(
    deviceEpoch: UInt64,
    features: UInt64,
    maximumCommandCapacity: Int,
    maximumReceiptCapacity: Int,
    laneCount: Int
  ) {
    guard deviceEpoch != 0,
      features & ~TvGpuParavirtualFeature.validMask == 0,
      features & TvGpuParavirtualFeature.requiredProfile1
        == TvGpuParavirtualFeature.requiredProfile1,
      TvGpuTransportLayout.validCapacity(maximumCommandCapacity),
      TvGpuTransportLayout.validCapacity(maximumReceiptCapacity),
      laneCount >= 1, laneCount <= 64
    else { return nil }
    self.deviceEpoch = deviceEpoch
    self.features = features
    self.maximumCommandCapacity = maximumCommandCapacity
    self.maximumReceiptCapacity = maximumReceiptCapacity
    self.laneCount = laneCount
  }
}

/// The guest-driver control plane of the `tessera.tvgpu` device interface
/// (MosaicDisplay.md, "Device interface 1"). It probes the control page,
/// negotiates lanes through the atomic commit registers, registers images
/// and presentation surfaces, and begins lane teardown. It performs no
/// allocation and trusts no guest-written ring or image byte as negotiation
/// evidence: acceptance, lane epoch and refusal are the device interface's
/// answers. Ring memory, image backing, the doorbell mapping and the lane
/// interrupt are owned by the driver/platform composition outside this type.
public struct TvGpuControlClient<Mmio: TvGpuControlMmio & ~Copyable>: ~Copyable {
  private var mmio: Mmio
  public private(set) var probe: TvGpuControlProbe

  /// Probe version 1 exactly. A device lacking the profile-1 baseline or
  /// advertising unknown bits is not a device this client can fall back on.
  public init?(probing control: consuming Mmio) {
    var control = control
    guard let probe = Self.readProbe(&control) else { return nil }
    mmio = consume control
    self.probe = probe
  }

  private static func readProbe(_ mmio: inout Mmio) -> TvGpuControlProbe? {
    guard mmio.loadControl32(offset: TvGpuDeviceInterface.magicOffset)
        == TvGpuDeviceInterface.magic,
      mmio.loadControl32(offset: TvGpuDeviceInterface.versionOffset)
        == TvGpuDeviceInterface.interfaceVersion,
      let features = mmio.loadControl64(offset: TvGpuDeviceInterface.featuresOffset),
      let commandCapacity = mmio.loadControl32(
        offset: TvGpuDeviceInterface.maxCommandCapacityOffset),
      let receiptCapacity = mmio.loadControl32(
        offset: TvGpuDeviceInterface.maxReceiptCapacityOffset),
      let laneCount = mmio.loadControl32(offset: TvGpuDeviceInterface.laneCountOffset),
      let deviceEpoch = mmio.loadControl64(offset: TvGpuDeviceInterface.deviceEpochOffset)
    else { return nil }
    return TvGpuControlProbe(
      deviceEpoch: deviceEpoch,
      features: features,
      maximumCommandCapacity: Int(commandCapacity),
      maximumReceiptCapacity: Int(receiptCapacity),
      laneCount: Int(laneCount))
  }

  /// Read the probe again, for the composition after a device reset or power
  /// transition. Old lane proofs never become valid because the new probe has
  /// the same epoch value: lane epoch matching remains the lane's own proof.
  @discardableResult
  public mutating func refreshProbe() -> Bool {
    guard let probe = Self.readProbe(&mmio) else { return false }
    self.probe = probe
    return true
  }

  private mutating func selectLane(_ lane: Int) -> Bool {
    lane >= 0 && lane < probe.laneCount
      && mmio.storeControl32(
        offset: TvGpuDeviceInterface.laneSelectOffset, value: UInt32(lane))
  }

  /// The wire status of a lane, or nil when the lane number or access is not
  /// valid. This is control evidence only; negotiation acceptance remains
  /// the atomic decision of the device interface.
  public mutating func laneStatus(_ lane: Int) -> TvGpuInterfaceLaneStatus? {
    guard selectLane(lane),
      let raw = mmio.loadControl32(offset: TvGpuDeviceInterface.laneStatusOffset),
      let status = TvGpuInterfaceLaneStatus(rawValue: UInt8(truncatingIfNeeded: raw))
    else { return nil }
    return status
  }

  /// The lane epoch currently published for a lane. It is meaningful only
  /// with the live status and exact negotiation that accepted the lane.
  public mutating func laneEpoch(_ lane: Int) -> UInt64? {
    guard selectLane(lane) else { return nil }
    return mmio.loadControl64(offset: TvGpuDeviceInterface.laneEpochOffset)
  }

  /// Negotiate one idle lane atomically through the device interface.
  /// `device` is the trusted nonzero DeviceKit/hardware identity of the
  /// device node; the control page carries the device epoch, not that local
  /// object identity. `requestedFeatures` is the complete optional feature
  /// set the client will use. A refusal publishes no endpoint proof, and the
  /// caller may rewrite the request and evaluate it again while the lane is
  /// still idle.
  public mutating func negotiate(
    lane: Int,
    device: UInt64,
    client: UInt64,
    context: UInt64,
    requestedFeatures: UInt64 = 0,
    commandCapacity: Int,
    receiptCapacity: Int,
    commandRingBase: UInt64,
    receiptRingBase: UInt64
  ) -> TvGpuQueueNegotiation? {
    guard device != 0, client != 0, context != 0,
      requestedFeatures & ~TvGpuParavirtualFeature.validMask == 0,
      probe.features & requestedFeatures == requestedFeatures,
      TvGpuTransportLayout.validCapacity(commandCapacity),
      TvGpuTransportLayout.validCapacity(receiptCapacity),
      commandCapacity <= probe.maximumCommandCapacity,
      receiptCapacity <= probe.maximumReceiptCapacity,
      commandRingBase % 128 == 0, receiptRingBase % 128 == 0,
      selectLane(lane), laneStatus(lane) == .idle
    else { return nil }

    guard mmio.storeControl64(
      offset: TvGpuDeviceInterface.reqFeaturesOffset, value: requestedFeatures),
      mmio.storeControl32(
        offset: TvGpuDeviceInterface.reqCommandCapacityOffset,
        value: UInt32(commandCapacity)),
      mmio.storeControl32(
        offset: TvGpuDeviceInterface.reqReceiptCapacityOffset,
        value: UInt32(receiptCapacity)),
      mmio.storeControl64(offset: TvGpuDeviceInterface.reqClientOffset, value: client),
      mmio.storeControl64(offset: TvGpuDeviceInterface.reqContextOffset, value: context),
      mmio.storeControl64(
        offset: TvGpuDeviceInterface.commandRingBaseOffset, value: commandRingBase),
      mmio.storeControl64(
        offset: TvGpuDeviceInterface.receiptRingBaseOffset, value: receiptRingBase),
      mmio.storeControl32(offset: TvGpuDeviceInterface.negotiateOffset, value: 1),
      mmio.loadControl32(offset: TvGpuDeviceInterface.negotiateResultOffset) == 1,
      let laneEpoch = mmio.loadControl64(offset: TvGpuDeviceInterface.laneEpochOffset),
      laneEpoch != 0,
      mmio.loadControl64(offset: TvGpuDeviceInterface.deviceEpochOffset) == probe.deviceEpoch
    else { return nil }

    return TvGpuQueueNegotiation.reconstruct(
      client: client, context: context, device: device, slotEpoch: laneEpoch,
      features: TvGpuParavirtualFeature.requiredProfile1 | requestedFeatures,
      commandCapacity: commandCapacity, receiptCapacity: receiptCapacity)
  }

  /// Register or retire an image on a live lane. Returning true means the
  /// atomic registration evaluation accepted the whole request; it never
  /// means command execution or backing retention has drained. Registration
  /// backing remains client memory owned by the driver/platform composition.
  @discardableResult
  public mutating func registerImage(
    lane: Int,
    id: UInt64,
    base: UInt64,
    bytes: UInt64,
    width: UInt32,
    height: UInt32,
    surface: Bool = false
  ) -> Bool {
    guard id != 0, width >= 1, width <= 16_384, height >= 1, height <= 16_384,
      base % 4096 == 0, bytes > 0, base <= UInt64.max - bytes,
      UInt64(width) * UInt64(height) * 4 <= bytes,
      selectLane(lane), laneStatus(lane) == .live
    else { return false }
    guard mmio.storeControl64(offset: TvGpuDeviceInterface.regIdOffset, value: id),
      mmio.storeControl64(offset: TvGpuDeviceInterface.regBaseOffset, value: base),
      mmio.storeControl64(offset: TvGpuDeviceInterface.regBytesOffset, value: bytes),
      mmio.storeControl32(offset: TvGpuDeviceInterface.regWidthOffset, value: width),
      mmio.storeControl32(offset: TvGpuDeviceInterface.regHeightOffset, value: height),
      mmio.storeControl32(
        offset: TvGpuDeviceInterface.regSubmitOffset, value: surface ? 3 : 1)
    else { return false }
    return mmio.loadControl32(offset: TvGpuDeviceInterface.regResultOffset) == 1
  }

  /// Retire one registered image. Acceptance means the device proved no
  /// outstanding frame or compositor sampling still used it.
  @discardableResult
  public mutating func retireImage(lane: Int, id: UInt64) -> Bool {
    guard id != 0, selectLane(lane), laneStatus(lane) == .live,
      mmio.storeControl64(offset: TvGpuDeviceInterface.regIdOffset, value: id),
      mmio.storeControl32(offset: TvGpuDeviceInterface.regSubmitOffset, value: 2)
    else { return false }
    return mmio.loadControl32(offset: TvGpuDeviceInterface.regResultOffset) == 1
  }

  /// Register the lane's one presentation surface and form the trusted
  /// Mosaic grant the rest of this package uses. `compositor` is trusted
  /// compositor/DeviceKit registration state, never a wire integer supplied
  /// by the client. The returned grant is bound to the exact lane epoch of
  /// `negotiation`; if the lane epoch changed, registration still reported
  /// acceptance for its own lane but no stale grant is produced.
  public mutating func registerSurface(
    lane: Int,
    negotiation: TvGpuQueueNegotiation,
    compositor: UInt64,
    id: UInt64,
    base: UInt64,
    bytes: UInt64,
    width: UInt32,
    height: UInt32
  ) -> MosaicGrant? {
    guard negotiation.slotEpoch != 0,
      laneEpoch(lane) == negotiation.slotEpoch,
      registerImage(
        lane: lane, id: id, base: base, bytes: bytes,
        width: width, height: height, surface: true),
      laneEpoch(lane) == negotiation.slotEpoch
    else { return nil }
    return MosaicGrant(
      client: negotiation.client, context: negotiation.context,
      compositor: compositor, epoch: negotiation.slotEpoch, surface: id,
      width: width, height: height, chargedBytes: bytes)
  }

  /// Begin terminal teardown of a live or quarantined lane. The device
  /// interface closes the doorbell before drain; completion of the drain is
  /// reported by the device-service composition, not by this store.
  @discardableResult
  public mutating func resetLane(_ lane: Int) -> Bool {
    guard selectLane(lane), laneStatus(lane) != .idle else { return false }
    return mmio.storeControl32(offset: TvGpuDeviceInterface.laneResetOffset, value: 1)
  }

  /// The region-relative byte offset of a lane's doorbell slot base. The
  /// platform maps that page through the kernel's doorbell grant; this value
  /// is geometry, not permission to access the page.
  public static func doorbellOffset(lane: Int) -> UInt64 {
    TvGpuDeviceInterface.doorbellSlotBase(lane: lane)
  }

  /// Access platform state held inside the MMIO implementation.
  public mutating func withMmio<R>(_ body: (inout Mmio) -> R) -> R { body(&mmio) }
}
