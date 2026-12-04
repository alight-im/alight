import Synchronization

/// Binding of one accepted `tessera.tvgpu` lane to the memory of its hosting
/// machine (MosaicDisplay.md, "Device interface 1"). The register file has
/// already validated the wire request atomically; this boundary resolves the
/// resulting guest-physical spans into the exact bytes the portable device
/// lane executes against. Nothing here trusts shared-memory bytes for
/// geometry, identity or ownership.
///
/// The memory resolver is trusted machine composition: given a guest-physical
/// base and byte count it either answers exactly that span as device-visible
/// memory or nil. Returning a larger allocation is not accepted silently,
/// since an exact span is part of the negotiation and registration contract.
public enum TvGpuDeviceLaneBinding {
  private static func overlaps(_ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer) -> Bool {
    TvGpuSoftwareImage.overlaps(first, second)
  }

  private static func positions(
    _ memory: UnsafeMutableRawBufferPointer
  ) -> (produced: UInt64, consumed: UInt64)? {
    guard let base = memory.baseAddress else { return nil }
    let produced = base.assumingMemoryBound(to: Atomic<UInt64>.self)
      .pointee.load(ordering: .acquiring)
    let consumed = base.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
      .pointee.load(ordering: .acquiring)
    return (produced, consumed)
  }

  private static func unusedPositions(_ memory: UnsafeMutableRawBufferPointer) -> Bool {
    guard let positions = positions(memory) else { return false }
    return positions.produced == 0 && positions.consumed == 0
  }

  private static func separate(
    _ memory: UnsafeMutableRawBufferPointer, _ scratch: UnsafeMutableRawBufferPointer
  ) -> Bool {
    !overlaps(UnsafeRawBufferPointer(memory), UnsafeRawBufferPointer(scratch))
  }

  private static func countersSeparate(
    _ counters: UnsafeMutablePointer<TvGpuAdapterCounters>?,
    _ first: UnsafeMutableRawBufferPointer,
    _ second: UnsafeMutableRawBufferPointer,
    _ third: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let counters else { return true }
    let memory = UnsafeRawBufferPointer(
      start: counters, count: MemoryLayout<TvGpuAdapterCounters>.stride)
    return !overlaps(memory, UnsafeRawBufferPointer(first))
      && !overlaps(memory, UnsafeRawBufferPointer(second))
      && !overlaps(memory, UnsafeRawBufferPointer(third))
  }

  private static func surfaceProof(
    negotiation: TvGpuQueueNegotiation,
    registration: TvGpuInterfaceImage,
    compositor: UInt64,
    commandScratch: UnsafeMutableRawBufferPointer,
    completionScratch: UnsafeMutableRawBufferPointer,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> (grant: MosaicGrant, image: TvGpuSoftwareImage, backing: UnsafeMutableRawBufferPointer)? {
    guard registration.id != 0,
      registration.width >= 1, registration.width <= 16_384,
      registration.height >= 1, registration.height <= 16_384,
      registration.base % 4096 == 0,
      registration.bytes != 0,
      registration.bytes <= UInt64(Int.max),
      let pixelBytes = TvGpuSoftwareImage.byteCount(
        width: registration.width, height: registration.height),
      UInt64(pixelBytes) <= registration.bytes,
      let backing = memory(registration.base, registration.bytes),
      backing.count == Int(registration.bytes),
      let backingBase = backing.baseAddress,
      separate(backing, commandScratch),
      separate(backing, completionScratch),
      let image = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: backingBase, count: pixelBytes),
        width: registration.width, height: registration.height),
      let grant = MosaicGrant(
        client: negotiation.client, context: negotiation.context,
        compositor: compositor, epoch: negotiation.slotEpoch,
        surface: registration.id, width: registration.width,
        height: registration.height, chargedBytes: registration.bytes)
    else { return nil }
    return (grant, image, backing)
  }

  /// Open the device half of one negotiated lane whose surface registration
  /// is live. `commandRingBase`, `receiptRingBase` and `surface` are the
  /// accepted facts of the register file, never re-read request registers.
  /// The returned service lane binds the same client, context, device and
  /// lane epoch to its trapped doorbell page, ring endpoint, execution
  /// surface, completion interrupt and fixed scratch storage.
  ///
  /// `memory` is evaluated only for the exact spans the lane needs. The
  /// surface registration's backing may extend beyond the tightly packed
  /// linear BGRA8 image; only its first `width * height * 4` bytes are the
  /// image, while the whole registered span remains owned transport memory.
  public static func openServiceLane<Interrupt: TvGpuCompletionInterruptHook & ~Copyable>(
    negotiation: TvGpuQueueNegotiation,
    commandRingBase: UInt64,
    receiptRingBase: UInt64,
    surface registration: TvGpuInterfaceImage,
    compositor: UInt64,
    identity: TvGpuLaneIdentity,
    pageBytes: UInt64,
    commandScratch: UnsafeMutableRawBufferPointer,
    completionScratch: UnsafeMutableRawBufferPointer,
    adapterCounters: UnsafeMutablePointer<TvGpuAdapterCounters>? = nil,
    interrupt: consuming Interrupt,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> TvGpuDeviceServiceLane<Interrupt>? {
    guard registration.id != 0,
      registration.width >= 1, registration.width <= 16_384,
      registration.height >= 1, registration.height <= 16_384,
      registration.base % 4096 == 0,
      registration.bytes != 0,
      registration.bytes <= UInt64(Int.max),
      let commandBytes = TvGpuTransportLayout.commandBytes(capacity: negotiation.commandCapacity),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: negotiation.receiptCapacity),
      commandRingBase % 128 == 0, receiptRingBase % 128 == 0,
      let commandMemory = memory(commandRingBase, UInt64(commandBytes)),
      commandMemory.count == commandBytes,
      unusedPositions(commandMemory),
      let receiptMemory = memory(receiptRingBase, UInt64(receiptBytes)),
      receiptMemory.count == receiptBytes,
      unusedPositions(receiptMemory),
      separate(commandMemory, completionScratch),
      separate(receiptMemory, completionScratch),
      separate(commandMemory, commandScratch),
      separate(receiptMemory, commandScratch),
      !overlaps(
        UnsafeRawBufferPointer(commandMemory), UnsafeRawBufferPointer(receiptMemory)),
      let endpoint = TvGpuDeviceEndpoint(
        openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
        negotiation: negotiation),
      let pixelBytes = TvGpuSoftwareImage.byteCount(
        width: registration.width, height: registration.height),
      UInt64(pixelBytes) <= registration.bytes,
      let backing = memory(registration.base, registration.bytes),
      backing.count == Int(registration.bytes),
      let backingBase = backing.baseAddress,
      separate(backing, commandScratch),
      separate(backing, completionScratch),
      !overlaps(UnsafeRawBufferPointer(backing), UnsafeRawBufferPointer(commandMemory)),
      !overlaps(UnsafeRawBufferPointer(backing), UnsafeRawBufferPointer(receiptMemory)),
      countersSeparate(adapterCounters, commandMemory, receiptMemory, backing),
      let image = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: backingBase, count: pixelBytes),
        width: registration.width, height: registration.height),
      let grant = MosaicGrant(
        client: negotiation.client, context: negotiation.context,
        compositor: compositor, epoch: negotiation.slotEpoch,
        surface: registration.id, width: registration.width,
        height: registration.height, chargedBytes: registration.bytes),
      let target = TvGpuSoftwareSurface(grant: grant, target: image),
      let lane = TvGpuSoftwareDeviceLane(
        surface: target, endpoint: endpoint, identity: identity,
        commandScratch: commandScratch, completionScratch: completionScratch,
        adapterCounters: adapterCounters),
      let doorbell = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: pageBytes),
      let service = TvGpuDeviceServiceLane(
        doorbell: doorbell, lane: lane, interrupt: interrupt)
    else { return nil }
    return service
  }

  /// Open the terminal failure composition for a lane whose command ring
  /// already contains unconsumed work while no surface registration exists.
  /// Unlike `openServiceLane`, this resolver intentionally accepts nonzero
  /// command positions: they are the evidence being drained. They must still
  /// be canonical for a fresh device composition (`consumed == 0`, at least
  /// one unpublished-to-device command, and no receipt history); anything
  /// else is transport corruption the host convicts at lane scope rather than
  /// an execution state. The returned lane consumes at most one wire-valid
  /// command, publishes or retains its exact failure and never executes it.
  public static func openPreSurfaceServiceLane<Interrupt: TvGpuCompletionInterruptHook & ~Copyable>(
    negotiation: TvGpuQueueNegotiation,
    commandRingBase: UInt64,
    receiptRingBase: UInt64,
    pageBytes: UInt64,
    commandScratch: UnsafeMutableRawBufferPointer,
    completionScratch: UnsafeMutableRawBufferPointer,
    interrupt: consuming Interrupt,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> TvGpuPreSurfaceServiceLane<Interrupt>? {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: negotiation.commandCapacity),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: negotiation.receiptCapacity),
      commandRingBase % 128 == 0, receiptRingBase % 128 == 0,
      let commandMemory = memory(commandRingBase, UInt64(commandBytes)),
      commandMemory.count == commandBytes,
      let commandPositions = positions(commandMemory),
      commandPositions.consumed == 0,
      commandPositions.produced > commandPositions.consumed,
      commandPositions.produced - commandPositions.consumed <= UInt64(negotiation.commandCapacity),
      let receiptMemory = memory(receiptRingBase, UInt64(receiptBytes)),
      receiptMemory.count == receiptBytes,
      unusedPositions(receiptMemory),
      separate(commandMemory, completionScratch),
      separate(receiptMemory, completionScratch),
      separate(commandMemory, commandScratch),
      separate(receiptMemory, commandScratch),
      !overlaps(
        UnsafeRawBufferPointer(commandMemory), UnsafeRawBufferPointer(receiptMemory)),
      let endpoint = TvGpuDeviceEndpoint(
        openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
        negotiation: negotiation),
      let doorbell = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: pageBytes),
      let service = TvGpuPreSurfaceServiceLane(
        doorbell: doorbell, endpoint: endpoint,
        commandScratch: commandScratch, completionScratch: completionScratch,
        interrupt: interrupt)
    else { return nil }
    return service
  }

  /// Rebind an open service lane to a fresh live surface registration after
  /// the old registration retired cleanly. The register file's exact-span
  /// ownership evaluation has already kept the backing disjoint from the
  /// lane's rings; this resolver check still proves the whole backing is
  /// device-visible memory and disjoint from driver scratch. Rebinding is
  /// refused while the lane retains any completion or frame evidence of the
  /// old registration, because the wire receipt has no registration
  /// generation. The lane's rings, doorbell, interrupt and monotonic serial
  /// ordering survive.
  @discardableResult
  public static func rebindServiceLane<Interrupt: TvGpuCompletionInterruptHook & ~Copyable>(
    _ service: inout TvGpuDeviceServiceLane<Interrupt>,
    surface registration: TvGpuInterfaceImage,
    compositor: UInt64,
    commandScratch: UnsafeMutableRawBufferPointer,
    completionScratch: UnsafeMutableRawBufferPointer,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> Bool {
    guard let proof = surfaceProof(
      negotiation: service.negotiation, registration: registration,
      compositor: compositor, commandScratch: commandScratch,
      completionScratch: completionScratch, memory: memory)
    else { return false }
    return service.rebindSurface(grant: proof.grant, target: proof.image)
  }
}
