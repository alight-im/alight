/// The guest-memory evidence the register file needs from the hosting
/// machine. Everything is synchronous because the device service is one
/// serialized owner: the machine answers from its own authoritative guest
/// memory map, never from bytes a guest controls.
public protocol TvGpuInterfaceMachine {
  /// Whether the whole span `base .. base + bytes` is memory the machine
  /// gives the device: guest RAM the device may read and write. Overflow
  /// and empty spans are the caller's refusal, not this query's.
  mutating func validateInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool
  /// Zero the whole span, which a prior validation admitted. Answers false
  /// when the write cannot complete; the negotiation then fails rather
  /// than publishing a lane over nonzero ring bytes.
  mutating func zeroInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool
}

/// What the register file did with one MMIO access. Loads and stores of the
/// control page complete here; a doorbell access is routed to the lane it
/// belongs to, because the doorbell page lives inside the lane's service
/// composition. `.fault` faults the accessing processor and changes nothing.
public enum TvGpuInterfaceOutcome: Equatable, Sendable {
  case load(UInt64)
  case stored
  case fault
  /// Forward the access to this lane's doorbell page at this in-page offset.
  case doorbell(lane: Int, offset: UInt64)
}

/// Lane states on the wire (`LANE_STATUS`). Resetting is not a wire state:
/// the lane keeps reporting live or quarantined until the drain completes.
public enum TvGpuInterfaceLaneStatus: UInt8, Equatable, Sendable {
  case idle = 0
  case live = 1
  case quarantined = 2
}

/// One accepted image registration of a lane, exactly as the wire states it.
public struct TvGpuInterfaceImage: Equatable, Sendable {
  public let id: UInt64
  public let base: UInt64
  public let bytes: UInt64
  public let width: UInt32
  public let height: UInt32
}

/// Caller-owned lane storage. One slot per lane the device advertises.
public struct TvGpuInterfaceLaneSlot {
  internal var status: TvGpuInterfaceLaneStatus = .idle
  internal var resetting = false
  internal var laneEpoch: UInt64 = 0
  internal var features: UInt64 = 0
  internal var commandCapacity: UInt32 = 0
  internal var receiptCapacity: UInt32 = 0
  internal var client: UInt64 = 0
  internal var context: UInt64 = 0
  internal var commandRingBase: UInt64 = 0
  internal var receiptRingBase: UInt64 = 0
  internal var negotiateResult: UInt32 = 0
  internal var registerResult: UInt32 = 0
  internal var nextId: UInt64 = 0
  internal var nextBase: UInt64 = 0
  internal var nextBytes: UInt64 = 0
  internal var nextWidth: UInt32 = 0
  internal var nextHeight: UInt32 = 0
  /// The lane's one presentation surface registration, 0 while none lives.
  internal var surfaceId: UInt64 = 0
  public init() {}
}

/// Caller-owned image registration storage, `laneCount * imagesPerLane`
/// slots laid out lane-major. A zero id is a free slot.
public struct TvGpuInterfaceImageSlot {
  internal var lane = -1
  internal var image: TvGpuInterfaceImage?
  public init() {}
}

/// The register file of the `tessera.tvgpu` device interface
/// (`tarwin-gpu/MosaicDisplay.md`, "Device interface 1", decisions GP-074
/// and GP-075). One serialized device service owns it. It decodes control
/// page and doorbell slot accesses, runs the atomic negotiation and image
/// registration evaluations, and routes doorbell accesses to live lanes.
///
/// It does not execute commands: a negotiated lane's rings, doorbell page
/// and completion interrupt are the service lane composition the hosting
/// machine builds from `liveLane`. The composition tells the interface when
/// a lane is quarantined by transport corruption and when a teardown's
/// drain completes; everything the wire can observe follows from those
/// exact transitions.
public struct TvGpuDeviceInterface: ~Copyable {
  // Control page register offsets (MosaicDisplay.md, "Control page").
  public static let magicOffset: UInt64 = 0
  public static let versionOffset: UInt64 = 4
  public static let featuresOffset: UInt64 = 8
  public static let maxCommandCapacityOffset: UInt64 = 16
  public static let maxReceiptCapacityOffset: UInt64 = 20
  public static let laneCountOffset: UInt64 = 24
  public static let deviceEpochOffset: UInt64 = 32
  public static let laneSelectOffset: UInt64 = 64
  public static let laneStatusOffset: UInt64 = 68
  public static let laneEpochOffset: UInt64 = 72
  public static let reqFeaturesOffset: UInt64 = 80
  public static let reqCommandCapacityOffset: UInt64 = 88
  public static let reqReceiptCapacityOffset: UInt64 = 92
  public static let reqClientOffset: UInt64 = 96
  public static let reqContextOffset: UInt64 = 104
  public static let commandRingBaseOffset: UInt64 = 112
  public static let receiptRingBaseOffset: UInt64 = 120
  public static let negotiateOffset: UInt64 = 128
  public static let negotiateResultOffset: UInt64 = 132
  public static let laneResetOffset: UInt64 = 136
  public static let regIdOffset: UInt64 = 144
  public static let regBaseOffset: UInt64 = 152
  public static let regBytesOffset: UInt64 = 160
  public static let regWidthOffset: UInt64 = 168
  public static let regHeightOffset: UInt64 = 172
  public static let regSubmitOffset: UInt64 = 176
  public static let regResultOffset: UInt64 = 180
  /// The control page ends at 4,096; lane doorbell slots of 64 KiB follow it.
  public static let doorbellStride: UInt64 = 65_536
  public static let doorbellBase: UInt64 = 65_536
  /// ASCII `TVG1` little-endian (bytes 54 56 47 31).
  public static let magic: UInt32 = 0x3156_4754
  public static let interfaceVersion: UInt32 = 1

  public let device: UInt64
  public let deviceEpoch: UInt64
  public let features: UInt64
  public let maximumCommandCapacity: UInt32
  public let maximumReceiptCapacity: UInt32
  private let lanes: UnsafeMutableBufferPointer<TvGpuInterfaceLaneSlot>
  private let images: UnsafeMutableBufferPointer<TvGpuInterfaceImageSlot>
  private let imagesPerLane: Int
  private var selectedLane = 0
  private var epochCounter: UInt64 = 0

  /// `device` and `deviceEpoch` are the trusted nonzero identities of this
  /// device generation; `lanes.count` is the advertised lane count, 1…64.
  public init?(
    device: UInt64,
    deviceEpoch: UInt64,
    features: UInt64,
    maximumCommandCapacity: UInt32,
    maximumReceiptCapacity: UInt32,
    lanes: UnsafeMutableBufferPointer<TvGpuInterfaceLaneSlot>,
    images: UnsafeMutableBufferPointer<TvGpuInterfaceImageSlot>,
    imagesPerLane: Int
  ) {
    guard device != 0, deviceEpoch != 0,
      features & ~UInt64(TvGpuParavirtualFeature.validMask) == 0,
      features & TvGpuParavirtualFeature.requiredProfile1
        == TvGpuParavirtualFeature.requiredProfile1,
      lanes.count >= 1, lanes.count <= 64,
      TvGpuTransportLayout.validCapacity(Int(maximumCommandCapacity)),
      TvGpuTransportLayout.validCapacity(Int(maximumReceiptCapacity)),
      imagesPerLane >= 1, images.count == lanes.count * imagesPerLane
    else { return nil }
    for index in lanes.indices {
      guard lanes[index].status == .idle, lanes[index].laneEpoch == 0,
        !lanes[index].resetting
      else { return nil }
    }
    for index in images.indices {
      guard images[index].image == nil else { return nil }
      images[index].lane = -1
    }
    self.device = device
    self.deviceEpoch = deviceEpoch
    self.features = features
    self.maximumCommandCapacity = maximumCommandCapacity
    self.maximumReceiptCapacity = maximumReceiptCapacity
    self.lanes = lanes
    self.images = images
    self.imagesPerLane = imagesPerLane
  }

  public var laneCount: Int { lanes.count }

  /// The MMIO region's total byte count: control page plus one 64 KiB slot
  /// per lane.
  public var regionBytes: UInt64 {
    Self.doorbellBase + UInt64(lanes.count) * Self.doorbellStride
  }

  /// The byte range of one lane's doorbell slot in the region.
  public static func doorbellSlotBase(lane: Int) -> UInt64 {
    doorbellBase + UInt64(lane) * doorbellStride
  }

  /// The wire status of one lane. A lane being torn down still reports its
  /// pre-reset state: it is not idle until the drain completes.
  public func laneStatus(_ lane: Int) -> TvGpuInterfaceLaneStatus? {
    guard lane >= 0, lane < lanes.count else { return nil }
    return lanes[lane].status
  }

  /// Whether the lane is being torn down and the composition still owes
  /// drain evidence before `completeTeardown` can idle it.
  public func laneNeedsTeardown(_ lane: Int) -> Bool {
    guard lane >= 0, lane < lanes.count else { return false }
    return lanes[lane].resetting
  }

  /// The accepted lane facts the service composition builds the lane from.
  /// Present exactly while the lane is live, including while it is being
  /// torn down: the drain still names the lane's rings.
  public func liveLane(_ lane: Int)
    -> (
      negotiation: TvGpuQueueNegotiation, commandRingBase: UInt64,
      receiptRingBase: UInt64
    )?
  {
    guard lane >= 0, lane < lanes.count, lanes[lane].status == .live,
      lanes[lane].laneEpoch != 0
    else { return nil }
    let slot = lanes[lane]
    guard let negotiation = TvGpuQueueNegotiation.reconstruct(
      client: slot.client, context: slot.context, device: device,
      slotEpoch: slot.laneEpoch, features: slot.features,
      commandCapacity: Int(slot.commandCapacity),
      receiptCapacity: Int(slot.receiptCapacity)
    ) else { return nil }
    return (negotiation, slot.commandRingBase, slot.receiptRingBase)
  }

  /// The image registrations of one live lane, resolved by the wire
  /// identity a command names. Registered identities belong to the lane's
  /// own context; nothing of another lane resolves here.
  public func resolveImage(lane: Int, id: UInt64) -> TvGpuInterfaceImage? {
    guard lane >= 0, lane < lanes.count, id != 0 else { return nil }
    let base = lane * imagesPerLane
    for index in base..<(base + imagesPerLane) {
      if let image = images[index].image, image.id == id { return image }
    }
    return nil
  }

  /// Mark the lane quarantined. The composition calls this when transport
  /// corruption convicts the lane; a quarantined lane accepts no new
  /// negotiation and only `LANE_RESET` returns it to idle.
  public mutating func quarantineLane(_ lane: Int) {
    guard lane >= 0, lane < lanes.count, lanes[lane].status == .live else { return }
    lanes[lane].status = .quarantined
  }

  /// Complete a teardown the drain has finished. The lane returns to idle,
  /// every registration of its context is dropped, and no state of the old
  /// epoch survives.
  public mutating func completeTeardown(_ lane: Int) {
    guard lane >= 0, lane < lanes.count, lanes[lane].resetting else { return }
    retireImages(ofLane: lane)
    lanes[lane].surfaceId = 0
    lanes[lane].status = .idle
    lanes[lane].resetting = false
    lanes[lane].laneEpoch = 0
    lanes[lane].negotiateResult = 0
    lanes[lane].registerResult = 0
  }

  private mutating func retireImages(ofLane lane: Int) {
    let base = lane * imagesPerLane
    for index in base..<(base + imagesPerLane) {
      images[index].image = nil
      images[index].lane = -1
    }
  }

  /// Handle one MMIO access the hosting machine delivers. `offset` is the
  /// byte offset inside the device's region, `bytes` the access width and
  /// `value` the store's value. Exact width and natural alignment are
  /// required of every access; anything else faults and changes nothing.
  /// `imageInUse` is the composition's exact answer to whether a frame or
  /// compositor sampling still names the image, which retire validation
  /// requires; it is never consulted for anything else.
  public mutating func access<Machine: TvGpuInterfaceMachine>(
    _ kind: TvGpuDoorbellAccess,
    offset: UInt64,
    bytes: Int,
    value: UInt64,
    machine: inout Machine,
    imageInUse: (Int, UInt64) -> Bool
  ) -> TvGpuInterfaceOutcome {
    guard bytes > 0, offset < regionBytes else { return .fault }
    if offset >= Self.doorbellBase {
      // A doorbell slot access follows the doorbell rules, not the control
      // page's width rules: any width and alignment routes to the lane,
      // whose doorbell page decides edge, fault or violation. An idle or
      // tearing-down lane's slot is not present.
      let slot = (offset - Self.doorbellBase) / Self.doorbellStride
      guard slot < UInt64(lanes.count) else { return .fault }
      let lane = Int(slot)
      let inPage = (offset - Self.doorbellBase) % Self.doorbellStride
      guard lanes[lane].status == .live, !lanes[lane].resetting else { return .fault }
      return .doorbell(lane: lane, offset: inPage)
    }
    guard bytes == 4 || bytes == 8,
      offset % UInt64(bytes) == 0,
      offset + UInt64(bytes) <= 4096
    else { return .fault }
    switch kind {
    case .load, .fetch:
      guard kind == .load else { return .fault }
      return load(offset: offset, bytes: bytes)
    case .store:
      return store(
        offset: offset, bytes: bytes, value: value,
        machine: &machine, imageInUse: imageInUse)
    }
  }

  private func load(offset: UInt64, bytes: Int) -> TvGpuInterfaceOutcome {
    func wide(_ value: UInt64) -> TvGpuInterfaceOutcome { .load(value) }
    guard bytes == 4 || bytes == 8 else { return .fault }
    let lane = selectedLane
    switch (offset, bytes) {
    case (Self.magicOffset, 4): return wide(UInt64(Self.magic))
    case (Self.versionOffset, 4): return wide(UInt64(Self.interfaceVersion))
    case (Self.featuresOffset, 8): return wide(features)
    case (Self.maxCommandCapacityOffset, 4): return wide(UInt64(maximumCommandCapacity))
    case (Self.maxReceiptCapacityOffset, 4): return wide(UInt64(maximumReceiptCapacity))
    case (Self.laneCountOffset, 4): return wide(UInt64(lanes.count))
    case (Self.deviceEpochOffset, 8): return wide(deviceEpoch)
    case (Self.laneSelectOffset, 4): return wide(UInt64(lane))
    case (Self.laneStatusOffset, 4):
      return wide(UInt64(lanes[lane].status.rawValue))
    case (Self.laneEpochOffset, 8): return wide(lanes[lane].laneEpoch)
    case (Self.negotiateResultOffset, 4): return wide(UInt64(lanes[lane].negotiateResult))
    case (Self.regResultOffset, 4): return wide(UInt64(lanes[lane].registerResult))
    default: return .fault
    }
  }

  private mutating func store<Machine: TvGpuInterfaceMachine>(
    offset: UInt64, bytes: Int, value: UInt64,
    machine: inout Machine,
    imageInUse: (Int, UInt64) -> Bool
  ) -> TvGpuInterfaceOutcome {
    let lane = selectedLane
    if offset == Self.laneSelectOffset, bytes == 4 {
      guard value < UInt64(lanes.count) else { return .fault }
      selectedLane = Int(value)
      return .stored
    }
    if offset == Self.negotiateOffset, bytes == 4 {
      guard value == 1 else { return .fault }
      return negotiate(lane: lane, machine: &machine)
    }
    if offset == Self.laneResetOffset, bytes == 4 {
      guard value == 1 else { return .fault }
      return resetLane(lane)
    }
    if offset == Self.regSubmitOffset, bytes == 4 {
      guard value == 1 || value == 2 || value == 3 else { return .fault }
      return submitImage(
        lane: lane, retire: value == 2, surface: value == 3,
        machine: &machine, imageInUse: imageInUse)
    }
    switch (offset, bytes) {
    case (Self.regIdOffset, 8), (Self.regBaseOffset, 8), (Self.regBytesOffset, 8),
      (Self.regWidthOffset, 4), (Self.regHeightOffset, 4):
      // Registration request fields belong to the lane's live context:
      // writable only while the lane is live and not being torn down.
      guard lanes[lane].status == .live, !lanes[lane].resetting else { return .fault }
      switch (offset, bytes) {
      case (Self.regIdOffset, 8): lanes[lane].nextId = value
      case (Self.regBaseOffset, 8): lanes[lane].nextBase = value
      case (Self.regBytesOffset, 8): lanes[lane].nextBytes = value
      case (Self.regWidthOffset, 4): lanes[lane].nextWidth = UInt32(truncatingIfNeeded: value)
      default: lanes[lane].nextHeight = UInt32(truncatingIfNeeded: value)
      }
      return .stored
    case (Self.reqFeaturesOffset, 8), (Self.reqCommandCapacityOffset, 4),
      (Self.reqReceiptCapacityOffset, 4), (Self.reqClientOffset, 8),
      (Self.reqContextOffset, 8), (Self.commandRingBaseOffset, 8),
      (Self.receiptRingBaseOffset, 8):
      // Negotiation request fields are writable only while the lane is idle.
      guard lanes[lane].status == .idle, !lanes[lane].resetting else { return .fault }
      switch (offset, bytes) {
      case (Self.reqFeaturesOffset, 8): lanes[lane].features = value
      case (Self.reqCommandCapacityOffset, 4):
        lanes[lane].commandCapacity = UInt32(truncatingIfNeeded: value)
      case (Self.reqReceiptCapacityOffset, 4):
        lanes[lane].receiptCapacity = UInt32(truncatingIfNeeded: value)
      case (Self.reqClientOffset, 8): lanes[lane].client = value
      case (Self.reqContextOffset, 8): lanes[lane].context = value
      case (Self.commandRingBaseOffset, 8): lanes[lane].commandRingBase = value
      default: lanes[lane].receiptRingBase = value
      }
      return .stored
    default:
      return .fault
    }
  }

  private static func spansOverlap(
    baseA: UInt64, bytesA: UInt64, baseB: UInt64, bytesB: UInt64
  ) -> Bool {
    baseA < baseB + bytesB && baseB < baseA + bytesA
  }

  /// Whether a span overlaps memory already owned by the transport. Every
  /// non-idle lane's rings are owned memory, including the rings of the lane
  /// registering an image. Registered backing is owned by its own lane; an
  /// overlap there refuses only across lanes, because same-context aliases
  /// are admitted once and exact source/destination disjointness is enforced
  /// when a command uses them. The lane and image bounds make this a fixed
  /// cost of the device geometry, never a scan of transport history.
  private func overlapsOwnedMemory(
    base: UInt64, bytes: UInt64, sameLane: Int?
  ) -> Bool {
    for lane in lanes.indices where lanes[lane].status != .idle {
      guard let commandBytes = TvGpuTransportLayout.commandBytes(
        capacity: Int(lanes[lane].commandCapacity)),
        let receiptBytes = TvGpuTransportLayout.receiptBytes(
          capacity: Int(lanes[lane].receiptCapacity))
      else { continue }
      if Self.spansOverlap(
        baseA: base, bytesA: bytes,
        baseB: lanes[lane].commandRingBase, bytesB: UInt64(commandBytes))
        || Self.spansOverlap(
          baseA: base, bytesA: bytes,
          baseB: lanes[lane].receiptRingBase, bytesB: UInt64(receiptBytes))
      {
        return true
      }
    }
    for index in images.indices {
      if let sameLane, images[index].lane == sameLane { continue }
      guard let image = images[index].image else { continue }
      if Self.spansOverlap(
        baseA: base, bytesA: bytes, baseB: image.base, bytesB: image.bytes)
      {
        return true
      }
    }
    return false
  }

  /// The atomic negotiation evaluation of GP-075: every rule of the
  /// transport profile 1 negotiation plus the wire's ring-memory rules,
  /// either accepted whole or refused with nothing changed.
  private mutating func negotiate<Machine: TvGpuInterfaceMachine>(
    lane: Int, machine: inout Machine
  ) -> TvGpuInterfaceOutcome {
    guard lanes[lane].status == .idle, !lanes[lane].resetting else { return .fault }
    lanes[lane].negotiateResult = 2
    let slot = lanes[lane]
    guard slot.client != 0, slot.context != 0,
      slot.features & ~UInt64(TvGpuParavirtualFeature.validMask) == 0,
      features & slot.features == slot.features,
      TvGpuTransportLayout.validCapacity(Int(slot.commandCapacity)),
      TvGpuTransportLayout.validCapacity(Int(slot.receiptCapacity)),
      slot.commandCapacity <= maximumCommandCapacity,
      slot.receiptCapacity <= maximumReceiptCapacity,
      let commandBytes = TvGpuTransportLayout.commandBytes(capacity: Int(slot.commandCapacity)),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: Int(slot.receiptCapacity))
    else { return .stored }
    let commandByteCount = UInt64(commandBytes)
    let receiptByteCount = UInt64(receiptBytes)
    guard slot.commandRingBase % 128 == 0, slot.receiptRingBase % 128 == 0,
      slot.commandRingBase <= UInt64.max - commandByteCount,
      slot.receiptRingBase <= UInt64.max - receiptByteCount
    else { return .stored }
    let commandEnd = slot.commandRingBase + commandByteCount
    let receiptEnd = slot.receiptRingBase + receiptByteCount
    // The rings are disjoint exact byte spans of memory the machine gives
    // the device.
    guard commandEnd <= slot.receiptRingBase || receiptEnd <= slot.commandRingBase,
      machine.validateInterfaceGuestMemory(
        base: slot.commandRingBase, bytes: commandByteCount),
      machine.validateInterfaceGuestMemory(
        base: slot.receiptRingBase, bytes: receiptByteCount)
    else { return .stored }
    // Ownership is exact before either byte is written: no ring may overlap
    // another lane's rings or registered backing. This test must precede
    // zeroing, since zeroing the memory first would already corrupt the
    // owner the negotiation is required to refuse.
    guard !overlapsOwnedMemory(
      base: slot.commandRingBase, bytes: commandByteCount, sameLane: nil),
      !overlapsOwnedMemory(
        base: slot.receiptRingBase, bytes: receiptByteCount, sameLane: nil),
      machine.zeroInterfaceGuestMemory(base: slot.commandRingBase, bytes: commandByteCount),
      machine.zeroInterfaceGuestMemory(base: slot.receiptRingBase, bytes: receiptByteCount)
    else { return .stored }
    // Fresh nonzero lane epoch, never repeating on this device generation.
    epochCounter &+= 1
    guard epochCounter != 0 else { return .stored }
    // The lane's feature set is the mandatory baseline plus what the client
    // requested, exactly as transport profile 1 negotiation defines it.
    lanes[lane].features = TvGpuParavirtualFeature.requiredProfile1 | slot.features
    lanes[lane].laneEpoch = epochCounter
    lanes[lane].status = .live
    lanes[lane].negotiateResult = 1
    lanes[lane].registerResult = 0
    return .stored
  }

  private mutating func resetLane(_ lane: Int) -> TvGpuInterfaceOutcome {
    guard lanes[lane].status != .idle, !lanes[lane].resetting else { return .fault }
    // Teardown begins now: the composition stops the doorbell first, gives
    // uncompleted work exact failure ownership and calls completeTeardown
    // when the GPU and scanout drain has finished.
    lanes[lane].resetting = true
    return .stored
  }

  /// The atomic image registration or retirement evaluation. Registration
  /// is exact: linear BGRA8 of the stated dimensions, inside memory the
  /// machine gives the device, with no duplicate live identity on the lane.
  /// The lane's presentation surface registration, exactly while one lives.
  public func surfaceImage(lane: Int) -> TvGpuInterfaceImage? {
    guard lane >= 0, lane < lanes.count, lanes[lane].surfaceId != 0 else { return nil }
    return resolveImage(lane: lane, id: lanes[lane].surfaceId)
  }

  private mutating func submitImage<Machine: TvGpuInterfaceMachine>(
    lane: Int, retire: Bool, surface: Bool,
    machine: inout Machine,
    imageInUse: (Int, UInt64) -> Bool
  ) -> TvGpuInterfaceOutcome {
    guard lanes[lane].status == .live, !lanes[lane].resetting else { return .fault }
    lanes[lane].registerResult = 2
    let id = lanes[lane].nextId
    guard id != 0 else { return .stored }
    let base = lane * imagesPerLane
    if retire {
      guard resolveImage(lane: lane, id: id) != nil, !imageInUse(lane, id) else {
        return .stored
      }
      for index in base..<(base + imagesPerLane) {
        if images[index].image?.id == id {
          images[index].image = nil
          images[index].lane = -1
        }
      }
      if lanes[lane].surfaceId == id { lanes[lane].surfaceId = 0 }
      lanes[lane].registerResult = 1
      return .stored
    }
    let width = lanes[lane].nextWidth
    let height = lanes[lane].nextHeight
    let imageBase = lanes[lane].nextBase
    let byteCount = lanes[lane].nextBytes
    guard width >= 1, width <= 16_384, height >= 1, height <= 16_384,
      imageBase % 4096 == 0, byteCount > 0,
      imageBase <= UInt64.max - byteCount,
      UInt64(width) * UInt64(height) * 4 <= byteCount,
      resolveImage(lane: lane, id: id) == nil,
      machine.validateInterfaceGuestMemory(base: imageBase, bytes: byteCount),
      !overlapsOwnedMemory(base: imageBase, bytes: byteCount, sameLane: lane)
    else { return .stored }
    // One lane presents exactly one surface (decision GP-076).
    guard !surface || lanes[lane].surfaceId == 0 else { return .stored }
    for index in base..<(base + imagesPerLane) {
      if images[index].image == nil {
        images[index].lane = lane
        images[index].image = TvGpuInterfaceImage(
          id: id, base: imageBase, bytes: byteCount, width: width, height: height)
        if surface { lanes[lane].surfaceId = id }
        lanes[lane].registerResult = 1
        return .stored
      }
    }
    return .stored
  }
}
