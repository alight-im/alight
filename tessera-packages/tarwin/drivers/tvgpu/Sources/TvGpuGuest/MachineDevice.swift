import Synchronization

/// The completion-interrupt hook of one lane of a machine-hosted
/// `tessera.tvgpu` device. The hook is a copyable view over a caller-owned
/// 64-bit cell; `raise` advances the cell with release ordering, so edges
/// coalesce exactly as the contract states: the ring positions, never the
/// edge count, say how much there is. The hosting machine compares the cell
/// against the value it last injected and raises the lane's interrupt when
/// it advanced. The object is copyable so a service pass can flush through
/// a second view of the same cell without bypassing the lane composition's
/// bound interrupt: both views are the same edge.
public struct TvGpuMachineInterrupt: TvGpuCompletionInterruptHook {
  public let cell: UnsafeMutablePointer<UInt64>

  public init(cell: UnsafeMutablePointer<UInt64>) {
    self.cell = cell
  }

  public mutating func raise() {
    UnsafeMutableRawPointer(cell).assumingMemoryBound(to: Atomic<UInt64>.self)
      .pointee.wrappingAdd(1, ordering: .releasing)
  }

  /// The number of edges the lane has raised, read with acquire ordering.
  public static func edges(_ cell: UnsafeMutablePointer<UInt64>) -> UInt64 {
    UnsafeMutableRawPointer(cell).assumingMemoryBound(to: Atomic<UInt64>.self)
      .pointee.load(ordering: .acquiring)
  }
}

/// Caller-owned plain-data slot of one machine-service lane. One per lane
/// the device advertises, zero-initialized before the service is built.
public struct TvGpuMachineLaneSlot {
  /// 0 while no service object occupies the lane object storage, 1 for a
  /// surface service lane, 2 for a terminal pre-surface lane.
  internal var kind: UInt8 = 0
  /// The surface registration the bound service lane executes against.
  internal var boundSurface: UInt64 = 0
  /// Compositor copies currently holding the sampled frame.
  internal var copyHolds: UInt32 = 0
  /// The lane's surface registration retired or changed while the service
  /// lane still carries its evidence; consumption pauses until rebind.
  internal var surfaceTransition = false
  /// The lane's objects were already revoked for the teardown in progress.
  internal var revokedForReset = false
  public init() {}
}

/// What one machine-service access or service pass reports about a lane.
public enum TvGpuMachineLaneKind: UInt8, Equatable, Sendable {
  case empty = 0
  case service = 1
  case preSurface = 2
}

/// What one access of the device's region completed as. Loads and stores
/// of the control page and doorbell accesses all resolve here; `.fault`
/// faults the accessing processor and changes nothing.
public enum TvGpuMachineAccessOutcome: Equatable, Sendable {
  case load(UInt64)
  case stored
  case fault
}

/// The serialized whole-device service of one machine-hosted
/// `tessera.tvgpu` (MosaicDisplay.md, "Device interface 1" and
/// "Interrupts"). It owns the register file and, per lane, the service
/// composition the lane's negotiation and surface registration admit:
/// doorbell access routing, binding of live lanes, the first-command-
/// before-surface rule, surface retirement and rebinding, exact teardown
/// and the interrupt edges the machine injects.
///
/// Everything is caller-owned storage and no operation allocates, scans
/// transport history or blocks: lanes are fixed at construction, each
/// service object is placement-initialized once into the lane's object
/// storage and destroyed only when the lane returns to idle. The machine
/// delivers every MMIO access to `access` and runs `service` from its
/// device loop; both are one serialized owner, as the register file
/// requires.
///
/// The memory resolver is trusted machine composition exactly as
/// `TvGpuDeviceLaneBinding` states it: given a guest-physical base and byte
/// count it answers exactly that span as device-visible memory or nil.
/// Ring positions are read through it; nothing here trusts shared-memory
/// bytes for geometry, identity or ownership.
public struct TvGpuMachineDevice: ~Copyable {
  private var interface: TvGpuDeviceInterface
  private let compositor: UInt64
  private let adapter: UInt64
  private let pageBytes: UInt64
  private let slots: UnsafeMutableBufferPointer<TvGpuMachineLaneSlot>
  private let objects: UnsafeMutableRawBufferPointer
  private let scratch: UnsafeMutableRawBufferPointer
  private let cells: UnsafeMutableRawBufferPointer

  private typealias Service = TvGpuDeviceServiceLane<TvGpuMachineInterrupt>
  private typealias PreSurface = TvGpuPreSurfaceServiceLane<TvGpuMachineInterrupt>

  /// The per-lane byte stride of the object storage, aligned for either
  /// lane composition.
  public static var laneObjectStride: Int {
    let stride = max(MemoryLayout<Service>.stride, MemoryLayout<PreSurface>.stride)
    let alignment = max(MemoryLayout<Service>.alignment, MemoryLayout<PreSurface>.alignment)
    return (stride + alignment - 1) / alignment * alignment
  }

  /// The byte count of scratch storage one lane needs: one command slot and
  /// one receipt slot, in that order.
  public static var laneScratchBytes: Int {
    TvGpuTransportLayout.commandSlotBytes + TvGpuTransportLayout.receiptSlotBytes
  }

  /// `interface` is the constructed register file of this device generation,
  /// moved in; `slots` one zero-initialized slot per advertised lane;
  /// `objects` `laneObjectStride` bytes per lane; `scratch`
  /// `laneScratchBytes` per lane; `cells` eight zeroed bytes per lane for
  /// the interrupt edge counters. `compositor` is the trusted compositor
  /// identity the lane grants name and `adapter` the nonzero adapter
  /// identity diagnostics scope faults and counters to; lane `i` is queue
  /// `i + 1` of it. `pageBytes` is the machine's guest page size, which the
  /// doorbell page enforcement follows.
  public init?(
    interface: consuming TvGpuDeviceInterface,
    compositor: UInt64,
    adapter: UInt64,
    pageBytes: UInt64,
    slots: UnsafeMutableBufferPointer<TvGpuMachineLaneSlot>,
    objects: UnsafeMutableRawBufferPointer,
    scratch: UnsafeMutableRawBufferPointer,
    cells: UnsafeMutableRawBufferPointer
  ) {
    guard compositor != 0, adapter != 0, pageBytes != 0,
      slots.count == interface.laneCount,
      objects.count == Self.laneObjectStride * interface.laneCount,
      scratch.count == Self.laneScratchBytes * interface.laneCount,
      cells.count == 8 * interface.laneCount,
      let objectBase = objects.baseAddress, let scratchBase = scratch.baseAddress,
      let cellsBase = cells.baseAddress
    else { return nil }
    let alignment = max(MemoryLayout<Service>.alignment, MemoryLayout<PreSurface>.alignment)
    guard UInt(UInt(bitPattern: objectBase)) % UInt(alignment) == 0 else { return nil }
    for index in slots.indices {
      guard slots[index].kind == 0, !slots[index].surfaceTransition,
        !slots[index].revokedForReset, slots[index].copyHolds == 0
      else { return nil }
    }
    for lane in 0..<interface.laneCount {
      let cell = cellsBase.advanced(by: lane * 8)
      guard UInt(UInt(bitPattern: cell)) % 8 == 0 else { return nil }
      let word = cell.assumingMemoryBound(to: UInt64.self)
      guard word.pointee == 0 else { return nil }
    }
    _ = scratchBase
    self.interface = consume interface
    self.compositor = compositor
    self.adapter = adapter
    self.pageBytes = pageBytes
    self.slots = slots
    self.objects = objects
    self.scratch = scratch
    self.cells = cells
  }

  public var laneCount: Int { interface.laneCount }

  /// The MMIO region's total byte count the machine maps: control page plus
  /// one 64 KiB slot per lane.
  public var regionBytes: UInt64 { interface.regionBytes }

  private func objectMemory(_ lane: Int) -> UnsafeMutableRawPointer {
    objects.baseAddress!.advanced(by: lane * Self.laneObjectStride)
  }

  private func commandScratch(_ lane: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: scratch.baseAddress!.advanced(by: lane * Self.laneScratchBytes),
      count: TvGpuTransportLayout.commandSlotBytes)
  }

  private func completionScratch(_ lane: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: scratch.baseAddress!.advanced(
        by: lane * Self.laneScratchBytes + TvGpuTransportLayout.commandSlotBytes),
      count: TvGpuTransportLayout.receiptSlotBytes)
  }

  private func interruptCell(_ lane: Int) -> UnsafeMutablePointer<UInt64> {
    cells.baseAddress!.advanced(by: lane * 8).assumingMemoryBound(to: UInt64.self)
  }

  private func serviceLane(_ lane: Int) -> UnsafeMutablePointer<Service> {
    objectMemory(lane).assumingMemoryBound(to: Service.self)
  }

  private func preSurfaceLane(_ lane: Int) -> UnsafeMutablePointer<PreSurface> {
    objectMemory(lane).assumingMemoryBound(to: PreSurface.self)
  }

  /// The kind of service object the lane currently carries.
  public func laneKind(_ lane: Int) -> TvGpuMachineLaneKind? {
    guard lane >= 0, lane < slots.count else { return nil }
    return TvGpuMachineLaneKind(rawValue: slots[lane].kind)
  }

  /// The lane's raised completion-interrupt edge count. The machine raises
  /// the lane's interrupt when this advances past the value it last
  /// injected; edges coalesce and ring positions remain authoritative.
  public func interruptEdges(_ lane: Int) -> UInt64 {
    guard lane >= 0, lane < slots.count else { return 0 }
    return TvGpuMachineInterrupt.edges(interruptCell(lane))
  }

  /// Whether a frame or compositor sampling of the lane still names the
  /// image: the register file's `imageInUse` answer. Copy holds and the
  /// outstanding frame name the lane's bound surface; a blit command also
  /// names its source image. Static and over the caller-owned buffers so
  /// the register file's retire evaluation captures no piece of the
  /// service beyond them.
  private static func imageInUse(
    slots: UnsafeMutableBufferPointer<TvGpuMachineLaneSlot>,
    objects: UnsafeMutableRawBufferPointer,
    lane: Int, id: UInt64
  ) -> Bool {
    guard lane >= 0, lane < slots.count, slots[lane].kind == 1, id != 0,
      let base = objects.baseAddress
    else { return false }
    if slots[lane].copyHolds > 0, slots[lane].boundSurface == id { return true }
    let serviceLane = base.advanced(by: lane * laneObjectStride)
      .assumingMemoryBound(to: Service.self)
    guard let command = serviceLane.pointee.outstanding else { return false }
    if command.surface == id { return true }
    if case .blit(let source) = command.operation, source == id { return true }
    return false
  }

  /// Read the command ring's positions through the machine memory resolver.
  private func ringPositions(
    base: UInt64, capacity: Int,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> (produced: UInt64, consumed: UInt64, memory: UnsafeMutableRawBufferPointer)? {
    guard let bytes = TvGpuTransportLayout.commandBytes(capacity: capacity),
      let ring = memory(base, UInt64(bytes)), ring.count == bytes,
      let ringBase = ring.baseAddress
    else { return nil }
    let produced = ringBase.assumingMemoryBound(to: Atomic<UInt64>.self)
      .pointee.load(ordering: .acquiring)
    let consumed = ringBase.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
      .pointee.load(ordering: .acquiring)
    return (produced, consumed, ring)
  }

  /// Evaluate binding for one live unbound lane. A lane whose command ring
  /// is still untouched binds to its surface registration when one exists
  /// and stays unbound otherwise. A lane whose ring already carries work
  /// binds the terminal pre-surface lane: the work was published before the
  /// machine could bind it to a surface, which is exactly the
  /// first-command-before-surface case whatever a later registration says.
  /// Positions that are neither fresh nor canonical pre-surface evidence
  /// convict the lane as transport corruption.
  private mutating func bind(
    lane: Int,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) {
    guard lane >= 0, lane < slots.count, slots[lane].kind == 0,
      !interface.laneNeedsTeardown(lane),
      let live = interface.liveLane(lane)
    else { return }
    guard let positions = ringPositions(
      base: live.commandRingBase, capacity: live.negotiation.commandCapacity,
      memory: memory)
    else { return }
    let fresh = positions.produced == 0 && positions.consumed == 0
    let preSurfaceEvidence = positions.consumed == 0 && positions.produced != 0
      && positions.produced <= UInt64(live.negotiation.commandCapacity)
    guard fresh || preSurfaceEvidence else {
      interface.quarantineLane(lane)
      return
    }
    if preSurfaceEvidence {
      guard
        let laneObject = TvGpuDeviceLaneBinding.openPreSurfaceServiceLane(
          negotiation: live.negotiation,
          commandRingBase: live.commandRingBase,
          receiptRingBase: live.receiptRingBase,
          pageBytes: pageBytes,
          commandScratch: commandScratch(lane),
          completionScratch: completionScratch(lane),
          interrupt: TvGpuMachineInterrupt(cell: interruptCell(lane)),
          memory: memory)
      else {
        // Non-canonical receipt evidence or aliasing memory is corruption of
        // the lane's fresh state, not a reason to wait.
        interface.quarantineLane(lane)
        return
      }
      objectMemory(lane).assumingMemoryBound(to: PreSurface.self)
        .initialize(to: consume laneObject)
      slots[lane].kind = 2
      return
    }
    guard let surface = interface.surfaceImage(lane: lane),
      let identity = TvGpuLaneIdentity(adapter: adapter, queue: UInt64(lane) &+ 1),
      let laneObject = TvGpuDeviceLaneBinding.openServiceLane(
        negotiation: live.negotiation,
        commandRingBase: live.commandRingBase,
        receiptRingBase: live.receiptRingBase,
        surface: surface,
        compositor: compositor,
        identity: identity,
        pageBytes: pageBytes,
        commandScratch: commandScratch(lane),
        completionScratch: completionScratch(lane),
        interrupt: TvGpuMachineInterrupt(cell: interruptCell(lane)),
        memory: memory)
    else { return }
    objectMemory(lane).assumingMemoryBound(to: Service.self)
      .initialize(to: consume laneObject)
    slots[lane].kind = 1
    slots[lane].boundSurface = surface.id
  }

  /// The doorbell rule of an access that reaches a lane with no service
  /// object yet. The page exists from negotiation acceptance and is never
  /// backed by memory: loads and fetches fault, one aligned 32-bit store at
  /// offset zero is the edge — only a hint, since ring positions are
  /// authoritative — and any other store convicts the lane.
  private mutating func unboundDoorbell(
    lane: Int, kind: TvGpuDoorbellAccess, offset: UInt64, bytes: Int
  ) -> TvGpuDoorbellOutcome {
    switch kind {
    case .load, .fetch:
      return .fault
    case .store:
      guard offset == 0, bytes == 4 else {
        interface.quarantineLane(lane)
        return .violation
      }
      return .edge
    }
  }

  /// Whether the lane's bound surface registration no longer resolves as
  /// the lane's current surface, and rebind or pause accordingly.
  private mutating func refreshSurface(
    lane: Int,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) {
    guard slots[lane].kind == 1 else { return }
    let current = interface.surfaceImage(lane: lane)
    if current?.id == slots[lane].boundSurface {
      if !slots[lane].surfaceTransition { return }
    }
    slots[lane].surfaceTransition = true
    guard let registration = current, registration.id != slots[lane].boundSurface else {
      return
    }
    let rebound = TvGpuDeviceLaneBinding.rebindServiceLane(
      &serviceLane(lane).pointee,
      surface: registration,
      compositor: compositor,
      commandScratch: commandScratch(lane),
      completionScratch: completionScratch(lane),
      memory: memory)
    if rebound {
      slots[lane].boundSurface = registration.id
      slots[lane].surfaceTransition = false
    }
  }

  /// Flush retained completions of a transition-paused lane through a
  /// second view of the same interrupt cell. Consumption stays paused: the
  /// lane's bound surface is no longer live registration evidence, so a new
  /// command must never execute into it.
  private mutating func flushWhilePaused(lane: Int) {
    guard slots[lane].kind == 1 else { return }
    var interrupt = TvGpuMachineInterrupt(cell: interruptCell(lane))
    serviceLane(lane).pointee.withLane { inner in
      _ = inner.flushPending(interrupt: &interrupt)
    }
  }

  /// Revoke the lane's service object for the teardown the wire began.
  /// The doorbell closes first inside the lane composition, then every
  /// uncompleted frame receives exact failure ownership.
  private mutating func revokeForReset(lane: Int) {
    guard !slots[lane].revokedForReset else { return }
    slots[lane].revokedForReset = true
    switch slots[lane].kind {
    case 1:
      _ = serviceLane(lane).pointee.revoke(kind: .reset, recoveryPossible: false)
    case 2:
      _ = preSurfaceLane(lane).pointee.revoke()
    default:
      break
    }
  }

  /// Deliver one MMIO access of the device's region. `offset` is the byte
  /// offset inside the region, `bytes` the access width and `value` the
  /// store's value. The machine answers the register file's guest-memory
  /// queries through its own authoritative memory map; the resolver
  /// resolves the exact spans binding needs. The outcome is what the access
  /// completes as; `.fault` faults the accessing processor and changes
  /// nothing of the device. A doorbell edge completes as `.stored`.
  @discardableResult
  public mutating func access<Machine: TvGpuInterfaceMachine>(
    _ kind: TvGpuDoorbellAccess,
    offset: UInt64,
    bytes: Int,
    value: UInt64,
    machine: inout Machine,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> TvGpuMachineAccessOutcome {
    let slotsBuffer = slots
    let objectsBuffer = objects
    let outcome = interface.access(
      kind, offset: offset, bytes: bytes, value: value, machine: &machine,
      imageInUse: { lane, id in
        Self.imageInUse(slots: slotsBuffer, objects: objectsBuffer, lane: lane, id: id)
      })
    if case .doorbell(let lane, let inPage) = outcome {
      if slots[lane].kind == 0 {
        bind(lane: lane, memory: memory)
      }
      let result: TvGpuDoorbellOutcome
      switch slots[lane].kind {
      case 1:
        result = serviceLane(lane).pointee.accessDoorbell(kind, offset: inPage, bytes: bytes)
        if result == .violation || serviceLane(lane).pointee.isQuarantined {
          interface.quarantineLane(lane)
        }
      case 2:
        result = preSurfaceLane(lane).pointee.accessDoorbell(kind, offset: inPage, bytes: bytes)
        if result == .violation || preSurfaceLane(lane).pointee.isQuarantined {
          interface.quarantineLane(lane)
        }
      default:
        result = unboundDoorbell(lane: lane, kind: kind, offset: inPage, bytes: bytes)
      }
      // A doorbell edge completes the access normally; faults and violations
      // both fault the accessing processor.
      return result == .edge ? .stored : .fault
    }
    // Control-page side effects, all serialized inside this service: a
    // registration may make a lane bindable, a surface retirement pauses
    // its consumption and a reset store begins exact terminal ownership.
    if kind == .store, outcome == .stored {
      for lane in slots.indices {
        if slots[lane].kind == 0, interface.laneStatus(lane) == .live,
          !interface.laneNeedsTeardown(lane), interface.surfaceImage(lane: lane) != nil
        {
          bind(lane: lane, memory: memory)
        }
        if slots[lane].kind == 1 {
          refreshSurface(lane: lane, memory: memory)
        }
        if interface.laneNeedsTeardown(lane) {
          revokeForReset(lane: lane)
        }
      }
    }
    switch outcome {
    case .load(let value): return .load(value)
    case .stored: return .stored
    case .fault, .doorbell: return .fault
    }
  }

  /// Run one serialized device-service pass over every lane. Unbound live
  /// lanes evaluate binding; bound lanes flush retained completions first,
  /// then consume at most one command each unless a surface transition
  /// pauses consumption. Lanes convicted by transport corruption are
  /// reported to the register file, which is what the wire observes as
  /// quarantined. `now` is the trusted monotonic timestamp of the deadline
  /// domain the device pump revalidates frame deadlines against.
  public mutating func service(
    now: UInt64,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) {
    for lane in slots.indices {
      let status = interface.laneStatus(lane)
      if status == .live, slots[lane].kind == 0, !interface.laneNeedsTeardown(lane) {
        bind(lane: lane, memory: memory)
      }
      switch slots[lane].kind {
      case 1:
        if !interface.laneNeedsTeardown(lane) {
          refreshSurface(lane: lane, memory: memory)
        }
        if slots[lane].surfaceTransition {
          flushWhilePaused(lane: lane)
        } else {
          _ = serviceLane(lane).pointee.service(now: now) { image in
            resolveSource(lane: lane, image: image, memory: memory)
          }
        }
        // A lane the teardown already revoked reads quarantined without
        // being transport corruption; only corruption of a lane not being
        // torn down convicts it on the wire.
        if serviceLane(lane).pointee.isQuarantined, status == .live,
          !interface.laneNeedsTeardown(lane)
        {
          interface.quarantineLane(lane)
        }
      case 2:
        _ = preSurfaceLane(lane).pointee.service()
        if preSurfaceLane(lane).pointee.isQuarantined, status == .live,
          !interface.laneNeedsTeardown(lane)
        {
          interface.quarantineLane(lane)
        }
      default:
        break
      }
      if interface.laneNeedsTeardown(lane) {
        revokeForReset(lane: lane)
      }
    }
  }

  /// Resolve a blit source the lane's command names: the exact registration
  /// of the lane's own context, resolved into device-visible memory, with
  /// the grant carrying the lane's client, context and live epoch.
  private func resolveSource(
    lane: Int, image: UInt64,
    memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> TvGpuSoftwareSourceGrant? {
    guard let registration = interface.resolveImage(lane: lane, id: image),
      let live = interface.liveLane(lane),
      let backing = memory(registration.base, registration.bytes),
      backing.count == Int(registration.bytes),
      let pixelBytes = TvGpuSoftwareImage.byteCount(
        width: registration.width, height: registration.height),
      UInt64(pixelBytes) <= registration.bytes,
      let backingBase = backing.baseAddress,
      let pixels = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: backingBase, count: pixelBytes),
        width: registration.width, height: registration.height)
    else { return nil }
    return TvGpuSoftwareSourceGrant(
      image: image, client: live.negotiation.client, context: live.negotiation.context,
      epoch: live.negotiation.slotEpoch, pixels: pixels)
  }

  /// The lane's outstanding frame, for the compositor path.
  public func outstandingCommand(_ lane: Int) -> MetalSurfaceCommand? {
    guard lane >= 0, lane < slots.count, slots[lane].kind == 1 else { return nil }
    return serviceLane(lane).pointee.outstanding
  }

  /// Sample the lane's completed frame for the trusted compositor path.
  public func sample(
    lane: Int, by compositor: UInt64, command: MetalSurfaceCommand
  ) -> (grant: MosaicGrant, image: TvGpuSoftwareImage)? {
    guard lane >= 0, lane < slots.count, slots[lane].kind == 1 else { return nil }
    return serviceLane(lane).pointee.sample(by: compositor, command: command)
  }

  /// Hold the sampled frame while the compositor copy executes. The copy
  /// hold is what keeps the surface registration in use until `endCopy`.
  public mutating func holdForCopy(lane: Int) {
    guard lane >= 0, lane < slots.count, slots[lane].kind == 1 else { return }
    serviceLane(lane).pointee.holdForCopy()
    slots[lane].copyHolds &+= 1
  }

  public mutating func endCopy(lane: Int) {
    guard lane >= 0, lane < slots.count, slots[lane].kind == 1,
      slots[lane].copyHolds > 0
    else { return }
    serviceLane(lane).pointee.endCopy()
    slots[lane].copyHolds &-= 1
  }

  /// Publish the compositor's completed release through the lane's bound
  /// interrupt edge.
  @discardableResult
  public mutating func publishRelease(
    lane: Int, by compositor: UInt64, epoch: UInt64, serial: UInt64
  ) -> TvGpuDeviceCompletionPoll {
    guard lane >= 0, lane < slots.count, slots[lane].kind == 1 else { return .empty }
    return serviceLane(lane).pointee.publishRelease(
      by: compositor, epoch: epoch, serial: serial)
  }

  /// The machine's positive drain evidence for a lane teardown: GPU, CPU
  /// and scanout access to the lane's memory has drained. The lane's
  /// service object is destroyed, its interrupt cell is the machine's
  /// again, and the register file returns the lane to idle with every
  /// registration of its context dropped. Ring memory is the client's from
  /// this point; nothing of the old epoch survives.
  public mutating func teardownDrained(lane: Int) {
    guard lane >= 0, lane < slots.count, interface.laneNeedsTeardown(lane) else { return }
    revokeForReset(lane: lane)
    switch slots[lane].kind {
    case 1:
      serviceLane(lane).deinitialize(count: 1)
    case 2:
      preSurfaceLane(lane).deinitialize(count: 1)
    default:
      break
    }
    slots[lane].kind = 0
    slots[lane].boundSurface = 0
    slots[lane].copyHolds = 0
    slots[lane].surfaceTransition = false
    slots[lane].revokedForReset = false
    interface.completeTeardown(lane)
  }

  /// Adapter power loss. Every live lane's notification closes first and
  /// its uncompleted work receives exact power-loss failure ownership; a
  /// lane already tearing down keeps its reset ownership. Recovery is never
  /// reuse of the old ring positions: the machine drops this device
  /// generation and composes a fresh one with a new device epoch.
  public mutating func powerDown() {
    for lane in slots.indices {
      switch slots[lane].kind {
      case 1:
        if !slots[lane].revokedForReset {
          slots[lane].revokedForReset = true
          _ = serviceLane(lane).pointee.powerDown(recoveryPossible: false)
        }
      case 2:
        if !slots[lane].revokedForReset {
          slots[lane].revokedForReset = true
          _ = preSurfaceLane(lane).pointee.powerDown()
        }
      default:
        break
      }
    }
  }
}
