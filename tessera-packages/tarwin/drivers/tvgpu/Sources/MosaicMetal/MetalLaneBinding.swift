#if canImport(Metal)
  import Metal
  import Synchronization
  import TvGpuGuest

  /// Binding of one accepted `tessera.tvgpu` lane to hosted Metal execution
  /// over the memory of its hosting machine. This is the Metal counterpart of
  /// `TvGpuDeviceLaneBinding`: the register file has already validated the
  /// wire request atomically, and this boundary resolves only the exact
  /// guest-physical spans the lane needs. Nothing here trusts shared-memory
  /// bytes for geometry, identity or ownership.
  ///
  /// The memory resolver is trusted machine composition: given a
  /// guest-physical base and byte count it either answers exactly that span
  /// as device-visible memory or nil. Registered surface memory remains owned
  /// by the machine for the lane epoch. `MosaicMetalMemoryImage` decides
  /// whether Metal can share it directly or must synchronize a private shared
  /// texture; that choice does not change the registered-memory contract.
  public enum MosaicMetalDeviceLaneBinding {
    private static func overlaps(
      _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
    ) -> Bool {
      guard let a = first.baseAddress, let b = second.baseAddress else { return true }
      let ab = UInt(bitPattern: a)
      let bb = UInt(bitPattern: b)
      if ab <= bb { return bb - ab < UInt(first.count) }
      return ab - bb < UInt(second.count)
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

    private static func validRegistration(
      _ registration: TvGpuInterfaceImage
    ) -> Bool {
      guard registration.id != 0,
        registration.width >= 1, registration.width <= 16_384,
        registration.height >= 1, registration.height <= 16_384,
        registration.base % 4096 == 0,
        registration.bytes != 0,
        registration.bytes <= UInt64(Int.max),
        let pixelBytes = TvGpuSoftwareImage.byteCount(
          width: registration.width, height: registration.height)
      else { return false }
      return UInt64(pixelBytes) <= registration.bytes
    }

    private static func memoryImage(
      device: any MTLDevice,
      negotiation: TvGpuQueueNegotiation,
      registration: TvGpuInterfaceImage,
      compositor: UInt64,
      commandScratch: UnsafeMutableRawBufferPointer,
      completionScratch: UnsafeMutableRawBufferPointer,
      memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
    ) -> (grant: MosaicGrant, image: MosaicMetalMemoryImage, backing: UnsafeMutableRawBufferPointer)? {
      guard validRegistration(registration),
        let backing = memory(registration.base, registration.bytes),
        backing.count == Int(registration.bytes),
        separate(backing, commandScratch),
        separate(backing, completionScratch),
        let image = MosaicMetalMemoryImage(
          device: device, image: registration.id,
          client: negotiation.client, context: negotiation.context,
          epoch: negotiation.slotEpoch, backing: backing,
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
    /// lane epoch to its trapped doorbell page, ring endpoint, hosted Metal
    /// execution surface, completion interrupt and fixed scratch storage.
    ///
    /// A fresh lane's ring positions must both be zero. The whole registered
    /// surface span, not merely its tightly packed pixel extent, is proven
    /// disjoint from the rings and driver scratch. When the lane's frame
    /// completes, the exact pixels are visible in that registered span before
    /// the rendered receipt can be published.
    public static func openServiceLane<Interrupt: TvGpuCompletionInterruptHook & ~Copyable>(
      device: any MTLDevice,
      queue: any MTLCommandQueue,
      negotiation: TvGpuQueueNegotiation,
      commandRingBase: UInt64,
      receiptRingBase: UInt64,
      surface registration: TvGpuInterfaceImage,
      compositor: UInt64,
      identity: TvGpuLaneIdentity,
      pageBytes: UInt64,
      commandScratch: UnsafeMutableRawBufferPointer,
      completionScratch: UnsafeMutableRawBufferPointer,
      executionClock: @escaping () -> UInt64,
      adapterCounters: UnsafeMutablePointer<TvGpuAdapterCounters>? = nil,
      interrupt: consuming Interrupt,
      memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
    ) -> MosaicMetalDeviceServiceLane<Interrupt>? {
      guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: negotiation.commandCapacity),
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
        let proof = memoryImage(
          device: device, negotiation: negotiation, registration: registration,
          compositor: compositor, commandScratch: commandScratch,
          completionScratch: completionScratch, memory: memory),
        !overlaps(UnsafeRawBufferPointer(proof.backing), UnsafeRawBufferPointer(commandMemory)),
        !overlaps(UnsafeRawBufferPointer(proof.backing), UnsafeRawBufferPointer(receiptMemory)),
        countersSeparate(adapterCounters, commandMemory, receiptMemory, proof.backing),
        let target = MetalSurfaceDevice(
          grant: proof.grant, queue: queue, target: proof.image.texture,
          memoryImage: proof.image),
        let lane = MosaicMetalDeviceLane(
          device: target, endpoint: endpoint, identity: identity,
          commandScratch: commandScratch, completionScratch: completionScratch,
          executionClock: executionClock, adapterCounters: adapterCounters),
        let doorbell = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: pageBytes),
        let service = MosaicMetalDeviceServiceLane(
          doorbell: doorbell, lane: lane, interrupt: interrupt)
      else { return nil }
      return service
    }

    /// Rebind an open hosted Metal service lane to a fresh live surface
    /// registration after the old registration retired cleanly. The lane's
    /// rings, doorbell, interrupt and monotonic serial ordering survive.
    /// Rebinding is refused until every old-registration frame, compositor
    /// copy and retained completion has drained, because the wire receipt has
    /// no registration generation.
    @discardableResult
    public static func rebindServiceLane<Interrupt: TvGpuCompletionInterruptHook & ~Copyable>(
      _ service: inout MosaicMetalDeviceServiceLane<Interrupt>,
      device: any MTLDevice,
      surface registration: TvGpuInterfaceImage,
      compositor: UInt64,
      commandScratch: UnsafeMutableRawBufferPointer,
      completionScratch: UnsafeMutableRawBufferPointer,
      memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
    ) -> Bool {
      guard let proof = memoryImage(
        device: device, negotiation: service.negotiation, registration: registration,
        compositor: compositor, commandScratch: commandScratch,
        completionScratch: completionScratch, memory: memory)
      else { return false }
      return service.rebindSurface(
        grant: proof.grant, target: proof.image.texture, memoryImage: proof.image)
    }

    /// Resolve one registered image as a blit source for a frame whose target
    /// is `destination`. The whole registered backing spans, including padding,
    /// must be disjoint: separate Metal texture objects are not proof that two
    /// registrations do not alias machine memory. The backing's current tightly
    /// packed pixels are published to the source texture before the retained
    /// proof is returned.
    ///
    /// This convenience constructs the temporary image binding for one source
    /// resolution. A machine that resolves sources often may keep its own
    /// registration-indexed `MosaicMetalMemoryImage` objects and use their
    /// `sourceGrant(destination:)` instead; the ownership and overlap rules
    /// are identical.
    public static func sourceGrant(
      device: any MTLDevice,
      negotiation: TvGpuQueueNegotiation,
      source registration: TvGpuInterfaceImage,
      destination target: TvGpuInterfaceImage,
      memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
    ) -> MosaicMetalSourceGrant? {
      guard validRegistration(registration), validRegistration(target),
        let backing = memory(registration.base, registration.bytes),
        backing.count == Int(registration.bytes),
        let targetBacking = memory(target.base, target.bytes),
        targetBacking.count == Int(target.bytes),
        !overlaps(UnsafeRawBufferPointer(backing), UnsafeRawBufferPointer(targetBacking)),
        let image = MosaicMetalMemoryImage(
          device: device, image: registration.id,
          client: negotiation.client, context: negotiation.context,
          epoch: negotiation.slotEpoch, backing: backing,
          width: registration.width, height: registration.height)
      else { return nil }
      return image.sourceGrant()
    }
  }
#endif
