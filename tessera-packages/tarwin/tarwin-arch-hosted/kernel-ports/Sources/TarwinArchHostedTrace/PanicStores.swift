import TarwinArchHostedMachine
import TarwinTrace

// Section 28.4 rule 2 on the hosted machine: the panic record goes to the
// reserved RAM region and "to the firmware's persistent error store where
// one exists", and the next boot collects it from whichever kept it.

/// The hosted error store is reached in the member shapes tarwin-trace
/// asks a composition for, so its interpreter runs the published table.
extension HostedErrorStoreAccess: @retroactive ErstPlatform {}

/// tarwin-trace's store over the hosted platform's firmware error store.
public typealias HostedFirmwarePanicStore = ErstStore<HostedErrorStoreAccess>

/// Where a boot found the last panic.
public struct HostedPanicCollection: Equatable, Sendable {
  /// The reserved region held a record and the archive took it.
  public var reservedRegion: Bool
  /// The firmware store held a record and the archive took it.
  public var firmwareStore: Bool

  public init(reservedRegion: Bool = false, firmwareStore: Bool = false) {
    self.reservedRegion = reservedRegion
    self.firmwareStore = firmwareStore
  }

  public var collected: Bool { reservedRegion || firmwareStore }
}

/// The two places one machine keeps a panic record: its reset domain's
/// reserved region, and the platform's firmware error store when firmware
/// published a usable one.
///
/// Capture is the panic path's, with every other CPU stopped: it takes no
/// lock and allocates nothing. The firmware's operations take the machine's
/// time, which a manual counter is moved by and the host's is waited for.
public struct HostedPanicStores {
  public let machine: HostedMachine
  /// Nil when the platform has no store, the machine has no mapping left
  /// for its registers, or the table is not one tarwin-trace accepts.
  public let firmware: HostedFirmwarePanicStore?

  public init(machine: HostedMachine, limits: ErstLimits = ErstLimits()) {
    self.machine = machine
    guard let access = HostedErrorStoreAccess(machine: machine) else {
      firmware = nil
      return
    }
    guard let store = ErstStore(access, limits: limits) else {
      access.unmap()
      firmware = nil
      return
    }
    firmware = store
  }

  /// Ends the mapping of the store's registers. The stores are of no use
  /// afterwards.
  @discardableResult
  public func close() -> Bool { firmware?.platform.unmap() ?? true }

  /// Bytes of the reserved region a record may take.
  public var reservedCapacity: UInt64 { UInt64(machine.resetDomain.reservedRegion.count) }

  /// Byte `offset` of the reserved region; zero outside it.
  public func reservedByte(_ offset: UInt64) -> UInt8 {
    let region = machine.resetDomain.reservedRegion
    guard offset < UInt64(region.count) else { return 0 }
    // Invariant: the offset is inside the domain's own region.
    return region[Int(offset)]
  }

  private func putReserved(_ offset: UInt64, _ value: UInt8) {
    let region = machine.resetDomain.reservedRegion
    guard offset < UInt64(region.count) else { return }
    // Invariant: the offset is inside the domain's own region, which the
    // panic path alone writes.
    region[Int(offset)] = value
  }

  /// Writes the panic record for `cause` to the reserved region, then
  /// mirrors the committed record to the firmware store. `.ramOnly` when
  /// there is no store or it did not take the record; `.unavailable` when
  /// the region cannot hold a record, with the store untouched.
  public func capture(_ cause: TarwinDiagnostic, _ snapshots: some PanicSnapshots) -> PanicCaptureResult {
    capturePanic(
      cause, snapshots, capacity: reservedCapacity,
      put: { putReserved($0, $1) },
      // The region is memory a warm reset keeps: there is nothing to flush.
      persist: {},
      mirrorCommitted: { length in
        guard let firmware else { return false }
        return firmware.mirrorPanic(length: length, byte: { reservedByte($0) })
      })
  }

  /// At the next boot: hands the record of the last panic to the archive
  /// from the reserved region and from the firmware store, and removes it
  /// from each place the archive took it from. The same panic may be handed
  /// over twice, once from each, so the archive's key must be idempotent.
  public func collect(
    beginArchive: (UInt64) -> Bool,
    archiveByte: (UInt64, UInt8) -> Bool,
    finishArchive: () -> Bool
  ) -> HostedPanicCollection {
    var collection = HostedPanicCollection()
    collection.reservedRegion = collectPanic(
      reservedCapacity, { reservedByte($0) },
      beginArchive: beginArchive, archiveByte: archiveByte, finishArchive: finishArchive,
      { putReserved($0, $1) }, {})
    if let firmware {
      collection.firmwareStore = collectFirmwarePanic(
        firmware, beginArchive: beginArchive, archiveByte: archiveByte,
        finishArchive: finishArchive)
    }
    return collection
  }
}
