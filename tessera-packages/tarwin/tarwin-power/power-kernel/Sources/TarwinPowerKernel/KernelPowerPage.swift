import TarwinPower
import TarwinSync

// The kernel's owner of the PowerInfo page's one serialized writer (Tarwin
// §26.4 rule 2, decision PW-135). The power service's facts reach the page
// through `Power.publishInfo` and the thermal policy's through the
// revision of decision PW-129; both producers write through this one leaf
// lock, so neither can erase the other's fields or tear the sequence. The
// page memory itself is the composition's: the same 4096 bytes the kernel
// maps read-only for the trapless `Power.read` of LibTessera §18.

/// The pinned state of the power page: the writer over the composition's
/// page memory. Pinned for the kernel's life and reached only through
/// `KernelPowerPage`.
public struct KernelPowerPageState: ~Copyable {
  var writer: PowerPageWriter
  /// `page` is the writable kernel mapping of the power page: 4096 bytes,
  /// page-aligned, pinned for the kernel's life. The memory is zeroed and
  /// unpublished until the first baseline publication.
  public init?(page: UnsafeMutableRawBufferPointer) {
    guard let writer = unsafe PowerPageWriter(initializing: page) else { return nil }
    self.writer = writer
  }
}

/// The serialized publication side of the power page. One leaf lock covers
/// the writer; it is taken with nothing else held but the power or thermal
/// serialization of the caller, never sleeps and is never reentered.
@safe
public struct KernelPowerPage: ~Copyable, @unchecked Sendable {
  private let state: UnsafeMutablePointer<KernelPowerPageState>
  private let lock = KernelSpinLock()

  /// `state` is pinned for the life of the page and reached only through
  /// this value.
  // Invariant: The caller's promise above, taken once.
  public init(state: UnsafeMutablePointer<KernelPowerPageState>) {
    unsafe self.state = state
  }

  /// The power service's baseline publication (`Power.publishInfo`):
  /// the battery or supply facts the service owns, revised onto the record
  /// so the kernel's thermal band and CPU throttle survive. `thermal` is
  /// the band in force the page is stamped with before the first thermal
  /// revision, `updated` the Boot-clock instant of the publication and
  /// `notify` the composition's publication hook, called under the page's
  /// leaf lock, so it is a bounded non-sleeping signal that never reenters
  /// the power spaces. False, changing nothing and not notifying, when a
  /// field is outside the ABI's range or `updated` regresses the page.
  // Invariant: `state` is the pinned state; the lock makes the access
  // exclusive.
  public func publishService(
    percent: UInt32, state: UInt32, external: UInt32, lowPower: Bool,
    timeToEmpty: UInt64, timeToFull: UInt64, drawMilliwatts: UInt32, gpuThrottle: UInt32,
    thermal: ThermalBand, at updated: UInt64, notify: () -> Void
  ) -> Bool {
    lock.lock()
    let published = unsafe self.state.pointee.writer.publishServiceState(
      percent: percent, state: state, external: external, lowPower: lowPower,
      timeToEmpty: timeToEmpty, timeToFull: timeToFull,
      drawMilliwatts: drawMilliwatts, gpuThrottle: gpuThrottle,
      thermal: thermal, updated: updated, notify: notify)
    lock.unlock()
    return published
  }

  /// The thermal policy's revision (decision PW-129): the visible band and
  /// machine-wide CPU throttle of one enforced evaluation, preserving the
  /// service's facts. Same locking contract as `publishService`; false
  /// before the service's first valid baseline publication, exactly as the
  /// writer answers, because the thermal path never invents battery, supply
  /// or time fields to make its own update visible.
  // Invariant: As for `publishService`.
  public func reviseThermal(
    _ thermal: ThermalBand, cpuThrottle: UInt32, at updated: UInt64, notify: () -> Void
  ) -> Bool {
    lock.lock()
    let published = unsafe self.state.pointee.writer.publishThermalState(
      thermal, cpuThrottle: cpuThrottle, updated: updated, notify: notify)
    lock.unlock()
    return published
  }
}
