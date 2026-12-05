#if canImport(Metal)
import Darwin
import IOSurface
import Metal
import MosaicMetal
import TarwinGPU
import TvGpuGuest

public struct HostedOutputMode: Equatable, Sendable {
  public let output, generation: UInt64
  public let width, height: Int
  public let scale: Double
  public let refreshHz: Int

  public init?(
    output: UInt64, generation: UInt64, width: Int, height: Int, scale: Double, refreshHz: Int
  ) {
    guard output > 0, generation > 0, (1...16384).contains(width), (1...16384).contains(height),
      scale.isFinite, scale > 0, refreshHz > 0
    else { return nil }
    self.output = output
    self.generation = generation
    self.width = width
    self.height = height
    self.scale = scale
    self.refreshHz = refreshHz
  }
}

public struct HostedFrameID: Equatable, Sendable {
  public let output, generation, serial: UInt64

  public init(output: UInt64, generation: UInt64, serial: UInt64) {
    self.output = output
    self.generation = generation
    self.serial = serial
  }
}

public struct HostedOutputFrame: Sendable {
  public let id: HostedFrameID
  public let surface: IOSurface

  public init(id: HostedFrameID, surface: IOSurface) {
    self.id = id
    self.surface = surface
  }
}

public enum HostedPresentation: Equatable, Sendable {
  case presented(HostedFrameID, time: Double)
  case discarded(HostedFrameID)
}

public struct HostedPlacement {
  public let client: UInt64
  public let command: MetalSurfaceCommand
  public let x, y: Int32

  public init(client: UInt64, command: MetalSurfaceCommand, x: Int32, y: Int32) {
    self.client = client
    self.command = command
    self.x = x
    self.y = y
  }
}

public struct HostedCompositionResult {
  public let receipts: [MosaicReceipt]
  public let importedReceipts: [HostedImportReceipt]
  public let frame: HostedOutputFrame?
}

@MainActor
public final class HostedMetalGPU {
  private struct SurfaceKey: Hashable {
    let client, context, surface: UInt64
  }

  public let device: any MTLDevice
  private let queue: any MTLCommandQueue
  private let accounting: any HostedGPUAccounting
  private let executionClock: () -> UInt64
  private var allocationID: UInt64 = 0
  private var surfaces: [SurfaceKey: Surface] = [:]
  private var imports: [SurfaceKey: HostImport] = [:]
  private var usedEpochs: [SurfaceKey: UInt64] = [:]
  private var outputs: [UInt64: Output] = [:]
  private var rendering: Set<SurfaceKey> = []
  private var readSourceUses: [SurfaceKey: Int] = [:]
  private var compositionUses: [SurfaceKey: Int] = [:]
  private var importedSurfaceIDs: Set<IOSurfaceID> = []
  private var outputBackingIDs: Set<IOSurfaceID> = []

  public init?(
    device: any MTLDevice, accounting: any HostedGPUAccounting,
    executionClock: @escaping () -> UInt64 = mach_absolute_time
  ) {
    guard let queue = device.makeCommandQueue() else { return nil }
    self.device = device
    self.queue = queue
    self.accounting = accounting
    self.executionClock = executionClock
  }

  public func register(
    client: UInt64, context: UInt64, compositor: UInt64, epoch: UInt64, surface: UInt64,
    width: UInt32, height: UInt32, fence sink: any HostedFenceSink
  ) -> (MosaicGrant, HostedRenderFence)? {
    let key = SurfaceKey(client: client, context: context, surface: surface)
    guard surfaces[key] == nil, imports[key] == nil,
      epoch > usedEpochs[key, default: 0], allocationID < .max,
      client != 0, context != 0, compositor != 0, surface != 0,
      let (backing, texture) = MetalBacking.make(
        device: device, width: Int(width), height: Int(height)),
      let grant = MosaicGrant(
        client: client, context: context, compositor: compositor, epoch: epoch, surface: surface,
        width: width, height: height, chargedBytes: UInt64(backing.allocationSize)),
      let gpu = MetalSurfaceDevice(grant: grant, queue: queue, target: texture),
      let fence = HostedRenderFence(device: device, sink: sink),
      let allocation = GpuAllocation(
        id: allocationID + 1, bytes: UInt64(backing.allocationSize), backing: .system)
    else { return nil }

    allocationID += 1
    let entry = Surface(grant: grant, gpu: gpu, texture: texture, fence: fence, allocation: allocation)
    guard accounting.charge(&entry.allocation, client: client) else { return nil }
    surfaces[key] = entry
    usedEpochs[key] = epoch
    return (grant, fence)
  }

  /// Register host-owned, nonplanar BGRA8 storage without charging a Tarwin client.
  /// Only trusted host code may supply the identity and backing.
  public func importSurface(
    _ backing: IOSurface, client: UInt64, context: UInt64, compositor: UInt64, epoch: UInt64,
    surface: UInt64
  ) -> HostedImportedSurface? {
    let key = SurfaceKey(client: client, context: context, surface: surface)
    guard client != 0, context != 0, compositor != 0, surface != 0,
      surfaces[key] == nil, imports[key] == nil, epoch > usedEpochs[key, default: 0],
      (1...16384).contains(backing.width), (1...16384).contains(backing.height),
      backing.pixelFormat == 0x42475241, backing.planeCount == 0,
      backing.bytesPerElement == 4, backing.bytesPerRow >= backing.width * 4,
      backing.bytesPerRow <= backing.allocationSize / backing.height,
      !importedSurfaceIDs.contains(backing.surfaceID),
      !isOutputBacking(backing.surfaceID),
      let texture = MetalBacking.texture(device: device, surface: backing)
    else { return nil }
    let handle = HostedImportedSurface(client: client, context: context, surface: surface, epoch: epoch)
    imports[key] = HostImport(handle: handle, compositor: compositor, backing: backing, texture: texture)
    importedSurfaceIDs.insert(backing.surfaceID)
    usedEpochs[key] = epoch
    return handle
  }

  /// Stop admission immediately; retry retirement after collecting any outstanding copy.
  @discardableResult
  public func retireSurface(_ surface: HostedImportedSurface) -> Bool {
    let key = SurfaceKey(client: surface.client, context: surface.context, surface: surface.surface)
    guard let entry = imports[key], entry.handle === surface else { return false }
    entry.retiring = true
    guard !entry.inFlight else { return false }
    importedSurfaceIDs.remove(entry.backing.surfaceID)
    imports.removeValue(forKey: key)
    return true
  }

  public func submit(
    _ bytes: [UInt8], client: UInt64, context: UInt64, surface: UInt64, now: UInt64,
    deadline: UInt64, readable: Set<UInt64> = []
  ) -> MosaicSubmission {
    let key = SurfaceKey(client: client, context: context, surface: surface)
    guard let entry = surfaces[key], !entry.retiring, entry.pending == nil, now < deadline,
      readSourceUses[key, default: 0] == 0,
      let command = MetalSurfaceCommand(bytes: bytes, grant: entry.grant),
      command.deadline == deadline
    else { return .notSubmitted }

    guard executionClock() < deadline else { return .notSubmitted }
    var readSource: SurfaceKey?
    let result = entry.gpu?.submit(bytes: bytes, by: client, executionClock: executionClock) { id in
      let sourceKey = SurfaceKey(client: client, context: context, surface: id)
      guard sourceKey != key, readable.contains(id), let source = surfaces[sourceKey],
        !source.retiring, source.pending == nil, source.grant.epoch == entry.grant.epoch,
        source.grant.compositor == entry.grant.compositor, let texture = source.texture,
        let proof = MosaicMetalSourceGrant(
          image: id, client: client, context: context, epoch: entry.grant.epoch, texture: texture)
      else { return nil }
      readSource = sourceKey
      return proof
    } ?? .notSubmitted
    if case .accepted = result {
      entry.pending = command
      entry.readSource = readSource
      rendering.insert(key)
      if let readSource {
        readSourceUses[readSource, default: 0] += 1
      }
    }
    return result
  }

  public func pollRenders() -> [MosaicReceipt] {
    var completed: [(key: SurfaceKey, entry: Surface, command: MetalSurfaceCommand, receipt: MosaicReceipt)] = []
    for key in rendering {
      guard let entry = surfaces[key], let command = entry.pending,
        let receipt = entry.gpu?.poll()
      else { continue }
      completed.append((key, entry, command, receipt))
    }

    var receipts: [MosaicReceipt] = []
    for (key, entry, command, receipt) in completed {
      finishRenderTracking(key, entry)
      if receipt.phase == .rendered, !entry.retiring, entry.fence.finish(receipt.serial) {
        entry.rendered = true
        receipts.append(receipt)
      } else {
        lose(key, entry)
        receipts.append(MosaicReceipt(.failed, command: command))
      }
    }
    return receipts
  }

  /// Stop admission and refund only after submissions, copies and retained hit maps drain.
  @discardableResult
  public func retireSurface(client: UInt64, context: UInt64, surface: UInt64, epoch: UInt64) -> Bool {
    let key = SurfaceKey(client: client, context: context, surface: surface)
    guard let entry = surfaces[key], entry.grant.epoch == epoch else { return false }
    entry.retiring = true
    guard (entry.pending == nil || entry.rendered),
      readSourceUses[key, default: 0] == 0,
      compositionUses[key, default: 0] == 0
    else { return false }
    lose(key, entry)
    entry.gpu = nil
    entry.texture = nil
    guard accounting.release(&entry.allocation, client: client) else { return false }
    surfaces.removeValue(forKey: key)
    return true
  }

  /// The generation at which a replacement host output object must start.
  /// Output generation state intentionally survives removal so a reattached
  /// output identity cannot replay an older generation or stale frame.
  public func requiredInitialGeneration(output id: UInt64) -> UInt64 {
    outputs[id]?.generation ?? 0
  }

  public func configure(_ mode: HostedOutputMode, compositor: UInt64) -> Bool {
    guard compositor != 0, mode.generation > (outputs[mode.output]?.generation ?? 0),
      let outputMode = TvGpuOutputMode(
        identity: mode.output, width: UInt32(mode.width), height: UInt32(mode.height))
    else { return false }
    let output = outputs[mode.output] ?? Output()
    if let owner = output.owner {
      guard owner.compositor == compositor,
        owner.retireGeneration(for: outputMode, to: mode.generation) != nil
      else { return false }
    } else {
      guard let owner = MosaicMetalOutput(
        compositor: compositor, mode: outputMode, generation: mode.generation, poolSize: 2)
      else { return false }
      output.owner = owner
    }
    invalidate(output, generation: mode.generation)
    output.mode = mode
    output.compositor = compositor
    outputs[mode.output] = output
    return true
  }

  @discardableResult
  public func removeOutput(_ id: UInt64, generation: UInt64) -> Bool {
    guard let output = outputs[id], output.generation == generation, output.mode != nil else {
      return false
    }
    invalidate(output, generation: generation)
    return true
  }

  private func invalidate(_ output: Output, generation: UInt64) {
    // Reaching a new trusted mode generation is the host scanout detach
    // evidence for the old latched frame. Pending unlatched copies still
    // drain through their own completion or presentation acknowledgement.
    if let owner = output.owner { owner.releaseScanout() }
    if let latched = output.latched { retireComposition(latched) }
    output.latched = nil
    output.mode = nil
    output.generation = generation
    unregisterDrainedBackingRegistrations(output)
  }

  private func unregisterDrainedBackingRegistrations(_ output: Output) {
    guard let owner = output.owner else { return }
    for slot in 0..<2 {
      guard let registered = owner.registeredBacking(slot: slot),
        let backing = output.backings[slot],
        registered == UInt64(backing.surface.surfaceID),
        owner.unregister(slot: slot, backing: registered, referencesDrained: true)
      else { continue }
      backing.pooled = false
      unregisterOutputBackingIfDrained(backing)
    }
  }

  /// Acquire a scanout backing through the output-generation owner. The
  /// first pass uses registrations already live for this generation. The
  /// second retires free old-generation registrations, reuses their backing
  /// when its shape still matches, or creates one fixed slot replacement.
  /// Busy scanout, copy or uncertain-failure slots are never reinterpreted.
  private func backing(
    for output: Output, mode: HostedOutputMode
  ) -> (backing: OutputBacking, proof: MosaicMetalOutputProof)? {
    guard let owner = output.owner else { return nil }
    for slot in 0..<2 {
      guard let registered = owner.registeredBacking(slot: slot),
        let backing = output.backings[slot],
        registered == UInt64(backing.surface.surfaceID),
        let proof = owner.acquire(slot: slot, backing: registered)
      else { continue }
      return (backing, proof)
    }

    for slot in 0..<2 {
      if let registered = owner.registeredBacking(slot: slot) {
        guard owner.unregister(slot: slot, backing: registered, referencesDrained: true)
        else { continue }
        if let backing = output.backings[slot], registered == UInt64(backing.surface.surfaceID) {
          backing.pooled = false
          unregisterOutputBackingIfDrained(backing)
        }
      }

      if let existing = output.backings[slot], existing.compositionRetained { continue }
      if let existing = output.backings[slot],
        existing.texture.width != mode.width || existing.texture.height != mode.height
      {
        output.backings.removeValue(forKey: slot)
      }
      if output.backings[slot] == nil {
        guard let (surface, texture) = MetalBacking.make(
          device: device, width: mode.width, height: mode.height)
        else { continue }
        output.backings[slot] = OutputBacking(surface: surface, texture: texture)
      }
      guard let backing = output.backings[slot] else { continue }
      let backingID = UInt64(backing.surface.surfaceID)
      guard owner.register(slot: slot, backing: backingID, texture: backing.texture),
        let proof = owner.acquire(slot: slot, backing: backingID)
      else { continue }
      backing.pooled = true
      rememberOutputBacking(backing)
      return (backing, proof)
    }
    return nil
  }

  /// Host imports are trusted, but the disjoint-backing rule is not: a
  /// scanout backing handed to the display transport must never come back as
  /// a copy source that can alias a later output target. Registration follows
  /// the backing's exact logical lifetime: its output pool membership plus a
  /// composition whose copy, presentation or latch has not drained. Draining
  /// unregisters the one backing directly rather than scanning backing history.
  private func rememberOutputBacking(_ backing: OutputBacking) {
    outputBackingIDs.insert(backing.surface.surfaceID)
  }

  private func unregisterOutputBackingIfDrained(_ backing: OutputBacking) {
    guard !backing.pooled, !backing.compositionRetained else { return }
    outputBackingIDs.remove(backing.surface.surfaceID)
  }

  private func isOutputBacking(_ id: IOSurfaceID) -> Bool {
    outputBackingIDs.contains(id)
  }

  public func compose(
    output id: UInt64, generation: UInt64, compositor: UInt64, placements: [HostedPlacement]
  ) -> Bool {
    guard let (output, mode) = compositionOutput(id, generation: generation, compositor: compositor),
      placements.count <= 256
    else { return false }
    var layers: [MosaicLayer] = []
    var keys: [SurfaceKey] = []
    for p in placements {
      let key = SurfaceKey(client: p.client, context: p.command.context, surface: p.command.surface)
      guard p.client == p.command.client, p.command.context != 0,
        let surface = surfaces[key], !surface.retiring, surface.rendered,
        surface.pending == p.command, let gpu = surface.gpu
      else { return false }
      keys.append(key)
      layers.append(MosaicLayer(device: gpu, frame: p.command, x: p.x, y: p.y))
    }
    guard let owner = output.owner, let acquired = backing(for: output, mode: mode)
    else { return false }
    guard let copy = owner.beginComposition(acquired.proof, queue: queue, layers: layers)
    else {
      owner.releaseUnlatched(acquired.proof, referencesDrained: true)
      return false
    }
    enqueue(
      output, mode: mode, backing: acquired.backing, proof: acquired.proof,
      copy: .guest(copy, keys))
    return true
  }

  /// On success the host must not modify any source until its receipt is collected.
  public func compose(
    output id: UInt64, generation: UInt64, compositor: UInt64,
    importedPlacements: [HostedImportedPlacement]
  ) -> Bool {
    guard let (output, mode) = compositionOutput(id, generation: generation, compositor: compositor),
      importedPlacements.count <= 256
    else { return false }
    var sources: [HostImport] = []
    var keys: Set<SurfaceKey> = []
    for placement in importedPlacements {
      let handle = placement.surface
      let key = SurfaceKey(client: handle.client, context: handle.context, surface: handle.surface)
      guard keys.insert(key).inserted, let source = imports[key], source.handle === handle,
        source.compositor == compositor, !source.inFlight, !source.retiring
      else { return false }
      sources.append(source)
    }
    guard let owner = output.owner, let acquired = backing(for: output, mode: mode)
    else { return false }
    guard owner.beginExternalCopy(acquired.proof) else {
      owner.releaseUnlatched(acquired.proof, referencesDrained: true)
      return false
    }
    guard let copy = HostImportCopy.begin(
      sources: sources, placements: importedPlacements, target: acquired.backing.texture,
      queue: queue)
    else {
      owner.releaseUnlatched(acquired.proof, referencesDrained: true)
      return false
    }
    enqueue(
      output, mode: mode, backing: acquired.backing, proof: acquired.proof,
      copy: .hostPending(copy))
    return true
  }

  private func compositionOutput(
    _ id: UInt64, generation: UInt64, compositor: UInt64
  ) -> (Output, HostedOutputMode)? {
    guard let output = outputs[id], let mode = output.mode, mode.generation == generation,
      output.compositor == compositor, output.pending == nil, output.serial < .max
    else { return nil }
    return (output, mode)
  }

  private func enqueue(
    _ output: Output, mode: HostedOutputMode, backing: OutputBacking,
    proof: MosaicMetalOutputProof, copy: Composition.Copy
  ) {
    output.serial += 1
    let frame = HostedOutputFrame(
      id: HostedFrameID(output: mode.output, generation: mode.generation, serial: output.serial),
      surface: backing.surface)
    if case .guest(_, let keys) = copy {
      for key in keys { compositionUses[key, default: 0] += 1 }
    }
    backing.compositionRetained = true
    output.pending = Composition(frame: frame, copy: copy, backing: backing, proof: proof)
  }

  /// Retire an unlatched frame after its terminal acknowledgement. A failed
  /// or discarded frame in the live generation leaves its backing registered
  /// for immediate reuse. Once the mode is gone or the generation advanced,
  /// that same acknowledgement is also positive drain evidence for retiring
  /// the old generation's pool registration before import protection drops.
  private func retirePending(_ output: Output, _ composition: Composition) {
    if let owner = output.owner {
      _ = owner.releaseUnlatched(composition.proof, referencesDrained: true)
      let staleRegistration = output.mode == nil
        || composition.proof.outputGeneration != output.generation
      if staleRegistration,
        owner.registeredBacking(slot: composition.proof.slot)
          == UInt64(composition.backing.surface.surfaceID),
        owner.unregister(
          slot: composition.proof.slot,
          backing: UInt64(composition.backing.surface.surfaceID), referencesDrained: true)
      {
        composition.backing.pooled = false
      }
    }
    retireComposition(composition)
  }

  private func retireComposition(_ composition: Composition) {
    composition.retire()
    composition.backing.compositionRetained = false
    unregisterOutputBackingIfDrained(composition.backing)
    guard case .guest(_, let keys) = composition.copy else { return }
    for key in keys {
      guard let uses = compositionUses[key] else { continue }
      if uses == 1 {
        compositionUses.removeValue(forKey: key)
      } else {
        compositionUses[key] = uses - 1
      }
    }
  }

  /// A successful collect returns producer receipts even if the output was resized.
  /// It never changes the latched hit map.
  public func collect(output id: UInt64) -> HostedCompositionResult? {
    guard let output = outputs[id], let pending = output.pending, !pending.offered else { return nil }
    let receipts: [MosaicReceipt]
    let importedReceipts: [HostedImportReceipt]
    let failed: Bool
    switch pending.copy {
    case .guest(_, let keys):
      guard let owner = output.owner, let finished = owner.poll(pending.proof) else { return nil }
      receipts = finished
      importedReceipts = []
      var guestFailed = false
      for (key, receipt) in zip(keys, receipts) {
        guard let surface = surfaces[key] else { continue }
        if receipt.phase == .released {
          surface.pending = nil
          surface.rendered = false
        } else {
          guestFailed = true
          lose(key, surface)
        }
      }
      failed = guestFailed
    case .hostPending(let copy):
      guard let finished = copy.collect(), let owner = output.owner else { return nil }
      let copyFailed = finished.contains { $0.phase != .released }
      guard owner.completeExternalCopy(pending.proof, failed: copyFailed) else { return nil }
      pending.copy = .hostCollected
      receipts = []
      importedReceipts = finished
      failed = copyFailed
    case .hostCollected:
      return nil
    }
    guard !failed, output.mode?.generation == pending.frame.id.generation else {
      retirePending(output, pending)
      output.pending = nil
      return HostedCompositionResult(receipts: receipts, importedReceipts: importedReceipts, frame: nil)
    }
    pending.offered = true
    return HostedCompositionResult(
      receipts: receipts, importedReceipts: importedReceipts, frame: pending.frame)
  }

  /// Only the trusted display transport may acknowledge a frame.
  @discardableResult
  public func finishPresentation(_ result: HostedPresentation) -> Bool {
    let id: HostedFrameID
    switch result {
    case .presented(let frame, _), .discarded(let frame): id = frame
    }
    guard let output = outputs[id.output], let pending = output.pending,
      pending.offered, pending.frame.id == id
    else { return false }
    output.pending = nil
    if case .presented(_, let time) = result, time.isFinite, time > 0,
      output.mode?.generation == id.generation,
      output.owner?.latch(pending.proof) == true
    {
      if let latched = output.latched { retireComposition(latched) }
      output.latched = pending
      return true
    }
    retirePending(output, pending)
    if case .discarded = result { return true }
    return false
  }

  public func hit(output id: UInt64, generation: UInt64, x: UInt32, y: UInt32) -> MosaicHit? {
    guard let output = outputs[id], output.mode?.generation == generation,
      let hit = output.owner?.hit(x: x, y: y),
      let surface = surfaces[SurfaceKey(client: hit.client, context: hit.context, surface: hit.surface)],
      !surface.retired, !surface.retiring, surface.grant.epoch == hit.epoch
    else { return nil }
    return hit
  }

  private func finishRenderTracking(_ key: SurfaceKey, _ entry: Surface) {
    rendering.remove(key)
    guard let source = entry.readSource else { return }
    entry.readSource = nil
    guard let uses = readSourceUses[source] else { return }
    if uses == 1 {
      readSourceUses.removeValue(forKey: source)
    } else {
      readSourceUses[source] = uses - 1
    }
  }

  private func lose(_ key: SurfaceKey, _ entry: Surface) {
    finishRenderTracking(key, entry)
    entry.retiring = true
    entry.retired = true
    entry.gpu?.revoke()
    entry.fence.disconnect()
    entry.pending = nil
    entry.rendered = false
  }

  private final class Surface {
    let grant: MosaicGrant
    var gpu: MetalSurfaceDevice?
    var texture: (any MTLTexture)?
    let fence: HostedRenderFence
    var allocation: GpuAllocation
    var pending: MetalSurfaceCommand?
    var readSource: SurfaceKey?
    var rendered = false
    var retiring = false
    var retired = false

    init(
      grant: MosaicGrant, gpu: MetalSurfaceDevice, texture: any MTLTexture,
      fence: HostedRenderFence, allocation: consuming GpuAllocation
    ) {
      self.grant = grant
      self.gpu = gpu
      self.texture = texture
      self.fence = fence
      self.allocation = allocation
    }
  }

  private final class OutputBacking {
    let surface: IOSurface
    let texture: any MTLTexture
    var pooled = false
    var compositionRetained = false

    init(surface: IOSurface, texture: any MTLTexture) {
      self.surface = surface
      self.texture = texture
    }
  }

  private final class Output {
    var mode: HostedOutputMode?
    var compositor: UInt64 = 0
    var generation: UInt64 = 0
    var serial: UInt64 = 0
    var owner: MosaicMetalOutput?
    var pending: Composition?
    var latched: Composition?
    var backings: [Int: OutputBacking] = [:]
  }

  private final class Composition {
    enum Copy {
      case guest(MosaicComposition, [SurfaceKey])
      case hostPending(HostImportCopy)
      case hostCollected
    }

    let frame: HostedOutputFrame
    var copy: Copy
    let backing: OutputBacking
    let proof: MosaicMetalOutputProof
    var offered = false

    init(frame: HostedOutputFrame, copy: Copy, backing: OutputBacking, proof: MosaicMetalOutputProof) {
      self.frame = frame
      self.copy = copy
      self.backing = backing
      self.proof = proof
    }

    func retire() {
      if case .guest(let composition, _) = copy { composition.retire() }
    }
  }
}
#endif
