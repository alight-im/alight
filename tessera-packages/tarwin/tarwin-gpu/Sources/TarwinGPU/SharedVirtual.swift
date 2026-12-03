import TarwinObject

/// The steps that follow stopping new requests when a shared-virtual GPU
/// address space retires, in the only order allowed (Ember.md sections 8.1
/// and 29.3, Tarwin.md sections 13.12 and 19.4).
public enum GpuSvaRetireStep: UInt8, Equatable {
  /// Detach the PASID from the device, so it issues no further translation
  /// or page request under it.
  case detachPasid = 0
  /// Invalidate the IOMMU's and the device's cached translations.
  case invalidateTranslations = 1
  /// Wait for device writes already in flight to land.
  case drainWrites = 2
  /// Drop the pin that kept the process's page tables alive for the device.
  case releasePageTables = 3
}

/// Retirement of one shared-virtual GPU address space, when the process or
/// context ends, the device resets or shared virtual addressing is revoked.
/// `begin` stops new requests: the space maps and resolves nothing from then
/// on. Each later step is polled until its evidence is positive and is never
/// polled again; no step is asked for before the one before it finished. The
/// space's admitted ranges, which hold their backing against reuse, leave
/// only after writes drained, and the page tables are released last.
///
/// A retired space is never turned into a driver-managed one: where shared
/// virtual addressing is absent or revoked the driver builds its own address
/// space with its own admitted mappings.
public struct GpuSvaRetirement {
  private var context: UInt64 = 0
  private var pasid: UInt32 = 0
  private var step: GpuSvaRetireStep = .detachPasid
  public private(set) var complete = false

  public init() {}

  /// The step whose evidence is awaited, once begun and until complete.
  public var pending: GpuSvaRetireStep? { pasid != 0 && !complete ? step : nil }

  /// Stop new requests on `space` and start its retirement. False for a
  /// driver-managed space or a retirement already begun.
  public mutating func begin(_ space: inout GpuAddressSpace) -> Bool {
    guard pasid == 0, case .sharedVirtual(let bound) = space.kind else { return false }
    space.disconnect()
    context = space.context
    pasid = bound
    return true
  }

  /// Poll the pending step of the space this retirement began on. `perform`
  /// receives the step and the PASID and answers whether it has finished.
  /// True once every step finished.
  public mutating func advance(
    _ space: inout GpuAddressSpace, perform: (GpuSvaRetireStep, UInt32) -> Bool
  ) -> Bool {
    guard pasid != 0, space.kind == .sharedVirtual(pasid: pasid), space.context == context,
      space.disconnected
    else { return false }
    while !complete {
      guard perform(step, pasid) else { return false }
      switch step {
      case .detachPasid: step = .invalidateTranslations
      case .invalidateTranslations: step = .drainWrites
      case .drainWrites:
        // Invalidation and write drain are both proven: the admitted ranges
        // no longer protect anything the device can reach.
        _ = space.drain { _ in true }
        step = .releasePageTables
      case .releasePageTables: complete = true
      }
    }
    return true
  }
}
