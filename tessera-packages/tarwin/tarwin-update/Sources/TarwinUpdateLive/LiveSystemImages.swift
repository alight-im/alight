// Tarwin §29.2 on TRFS: the system snapshots the running system has mounted,
// as the platform of a live activation (UP-046). A snapshot is found on the
// slot volume that publishes it, mounted by TRFS's system mount, which
// extends PCR 11 through the kernel's measurement state before anything is
// read from it, kept mounted while a process runs from it, and unmounted
// when the last one has left. Embedded-Swift compatible: nothing allocates,
// and every operation costs the same whatever the volumes hold.

import TRFS
import TarwinBoot
import TarwinUpdate

/// The kernel's measurement of a system root (§6.4.3, PCR 11): extend with
/// `observed` only when it is `expected`, false when the extension is not
/// known to have happened exactly once.
public protocol SystemRootMeasurement {
  mutating func measureSystemRoot(expected: Digest256, observed: Digest256) -> Bool
}

@available(macOS 26, *)
extension UpdateMeasurements: SystemRootMeasurement {}

/// The roots a service restart found no process to be running from any
/// longer: what `LiveSnapshots.releaseProcess` reported as retired.
public struct RetiredSnapshots: Sendable {
  var roots: InlineArray<16, Digest256>
  public private(set) var count: Int

  public init() {
    roots = InlineArray(repeating: .zero)
    count = 0
  }

  /// Record what releasing a process's binding reported.
  public mutating func note(_ release: SnapshotRelease) {
    guard case .retired(let root) = release, count < LiveSnapshots.capacity else { return }
    roots[count] = root
    count += 1
  }

  public subscript(index: Int) -> Digest256 { roots[index] }
}

/// The service manager as a live activation uses it.
public protocol SystemServiceManager: ~Copyable {
  /// Restart every system service: each stopped service releases its
  /// binding (`LiveSnapshots.releaseProcess`, whose result is noted in
  /// `retired`) and each started one binds anew (`bindNewProcess`), so it
  /// starts from the current snapshot. False when a service did not come
  /// back.
  mutating func restartServices(
    _ snapshots: inout LiveSnapshots, retired: inout RetiredSnapshots
  ) -> Bool
}

/// The mounted system snapshots of a running system over the two slots'
/// TRFS volumes. The caller serializes access and keeps `storage` for as
/// long as this value lives.
@available(macOS 26, *)
public struct LiveSystemImages<
  M: TrfsMedia & SectorMedia, Measure: SystemRootMeasurement,
  Services: SystemServiceManager & ~Copyable
>: ~Copyable, LiveActivationPlatform {
  /// Bytes of storage a value needs: a page for each mounted snapshot, one
  /// for the snapshot being activated while a full table's unused current
  /// snapshot still occupies its own, and one to read a volume's anchors with.
  public static var storageBytes: Int { (LiveSnapshots.capacity + 2) * 4096 }

  /// The logical table can be full of pinned snapshots while its current,
  /// unused one is replaced. The replacement must be measured and mounted
  /// before that replacement, so there is one transient mount slot beyond
  /// the snapshots the table can hold.
  static var mountSlots: Int { LiveSnapshots.capacity + 1 }

  let a: M
  let b: M
  let storage: UnsafeMutableRawBufferPointer
  var volumes: InlineArray<17, TrfsVolume<M>?>
  var roots: InlineArray<17, Digest256>
  /// One ownership count for each mount. Activating a root already mounted
  /// makes the one mount current again; it is not another mount to retire.
  var holds: InlineArray<17, UInt32>
  public var measurements: Measure
  public var services: Services

  /// Nil when `storage` is not `storageBytes` of memory aligned to 8 bytes.
  public init?(
    a: M, b: M, storage: UnsafeMutableRawBufferPointer, measurements: consuming Measure,
    services: consuming Services
  ) {
    guard storage.count == Self.storageBytes, let base = storage.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    self.a = a
    self.b = b
    self.storage = storage
    volumes = InlineArray { _ in nil }
    roots = InlineArray(repeating: .zero)
    holds = InlineArray(repeating: 0)
    self.measurements = measurements
    self.services = services
  }

  private var probe: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(rebasing: storage[0..<4096])
  }

  private func page(_ index: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(rebasing: storage[((index + 1) * 4096)..<((index + 2) * 4096)])
  }

  private func index(of root: Digest256) -> Int? {
    for i in 0..<Self.mountSlots where roots[i] == root { return i }
    return nil
  }

  /// How many snapshots are mounted.
  public var mountedCount: Int {
    var count = 0
    for i in 0..<Self.mountSlots where !roots[i].isZero { count += 1 }
    return count
  }

  public func isMounted(_ root: Digest256) -> Bool { !root.isZero && index(of: root) != nil }

  /// Take over the snapshot the kernel mounted at boot, measured by that
  /// mount. False when `volume` is not mounted on `root`'s snapshot or the
  /// root is already held.
  public mutating func adoptBootSnapshot(_ volume: consuming TrfsVolume<M>, root: Digest256) -> Bool {
    guard !root.isZero, index(of: root) == nil, let free = index(of: .zero),
      let mounted = volume.snapshot, digest(mounted.digest) == root
    else { return false }
    volumes[free] = consume volume
    roots[free] = root
    holds[free] = 1
    return true
  }

  /// The mounted snapshot `root`, for the file service of the processes
  /// that run from it; nil when it is not mounted.
  public func withSnapshot<R>(_ root: Digest256, _ body: (borrowing TrfsVolume<M>) -> R) -> R? {
    guard !root.isZero, let i = index(of: root) else { return nil }
    switch volumes[i] {
    case .some(let volume): return body(volume)
    case .none: return nil
    }
  }

  /// A process exited or was relaunched: release its binding and unmount
  /// the snapshot it ran from when it was the last.
  public mutating func releaseProcess(
    _ binding: SnapshotBinding, in snapshots: inout LiveSnapshots
  ) -> SnapshotRelease {
    let release = snapshots.releaseProcess(binding)
    if case .retired(let root) = release { retireSnapshot(root) }
    return release
  }

  private func digest(_ found: TrfsDigest) -> Digest256? {
    let bytes = UnsafeMutableRawBufferPointer(rebasing: probe[32..<64])
    guard found.encode(into: bytes) else { return nil }
    return Digest256(UnsafeRawBufferPointer(bytes), at: 0)
  }

  private func publishes(_ media: M, _ root: Digest256) -> Bool {
    systemVolumeState(media, scratch: probe)?.root == root
  }

  public mutating func mountMeasured(_ root: Digest256) -> SnapshotMount {
    guard !root.isZero else { return .absent }
    if index(of: root) != nil {
      // Mounted and pinned to this root already. It becomes the running
      // image again, so the log records it again. The mount itself is one:
      // retiring it once its last process has left unmounts it however many
      // trains activated it while it was held.
      guard measurements.measureSystemRoot(expected: root, observed: root) else { return .failed }
      return .mounted
    }
    guard let free = index(of: .zero) else { return .absent }
    // The inactive slot's volume is where a train was installed; a
    // snapshot activated before may be on either.
    let media: M
    if publishes(b, root) {
      media = b
    } else if publishes(a, root) {
      media = a
    } else {
      return .absent
    }
    let probe = probe
    root.write(into: probe, at: 0)
    guard let expected = TrfsDigest(UnsafeRawBufferPointer(rebasing: probe[0..<32])),
      var volume = TrfsVolume(media: media, scratch: page(free))
    else { return .absent }
    var asked = false
    let done = volume.mountSystem(expected: expected) { found in
      asked = true
      let bytes = UnsafeMutableRawBufferPointer(rebasing: probe[32..<64])
      guard found.encode(into: bytes) else { return false }
      return measurements.measureSystemRoot(
        expected: root, observed: Digest256(UnsafeRawBufferPointer(bytes), at: 0))
    }
    guard done else { return asked ? .failed : .absent }
    volumes[free] = consume volume
    roots[free] = root
    holds[free] = 1
    return .mounted
  }

  public mutating func unmountSnapshot(_ root: Digest256) { retireSnapshot(root) }

  public mutating func restartServices(_ snapshots: inout LiveSnapshots) -> Bool {
    var retired = RetiredSnapshots()
    let restarted = services.restartServices(&snapshots, retired: &retired)
    // What the services left is unmounted whether or not all came back.
    for i in 0..<retired.count { retireSnapshot(retired[i]) }
    return restarted
  }

  public mutating func retireSnapshot(_ root: Digest256) {
    guard !root.isZero, let i = index(of: root) else { return }
    holds[i] -= 1
    guard holds[i] == 0 else { return }
    volumes[i] = nil
    roots[i] = .zero
  }
}
