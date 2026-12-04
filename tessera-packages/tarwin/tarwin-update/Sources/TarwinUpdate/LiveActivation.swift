// Tarwin §29.2: activating a new system image snapshot without rebooting.
// Services restart on the new snapshot, new processes start from it, running
// applications continue on the old one, and the old one is retired when no
// process uses it.

/// Names the system snapshot a process runs from. A stale binding (its
/// snapshot was retired and the entry reused) is detected by generation.
public struct SnapshotBinding: Equatable, Sendable {
  let index: UInt8
  let generation: UInt32

  /// A value that never names a live use (`LiveSnapshots` has at most 16
  /// entries), for fixed storage before a service's first binding is known.
  public static var unbound: SnapshotBinding { SnapshotBinding(index: UInt8.max, generation: 0) }
}

public enum SnapshotRelease: Equatable, Sendable {
  /// Other processes still run from the snapshot, or it is the current one.
  case retained
  /// The last process left a superseded snapshot; TRFS may drop this root.
  case retired(Digest256)
  /// The binding does not name a live use; nothing changed.
  case invalid
}

public enum SnapshotActivation: Equatable, Sendable {
  /// The root is now current. `retired` is the previous root when no process
  /// was using it.
  case activated(retired: Digest256?)
  /// The root is already the current snapshot.
  case alreadyCurrent
  /// Too many superseded snapshots are still in use; reboot instead.
  case full
}

/// The system snapshots in use: the current one, which new processes start
/// from, and superseded ones that running processes still use. Every
/// operation is constant time in the number of processes.
public struct LiveSnapshots: Sendable {
  public static var capacity: Int { 16 }

  struct Entry: Sendable {
    var root: Digest256 = .zero
    var users: UInt64 = 0
    var generation: UInt32 = 0
    var live = false
  }

  var entries: InlineArray<16, Entry>
  var current: Int

  /// The table at boot: the booted system snapshot is current.
  public init(bootRoot: Digest256) {
    entries = InlineArray(repeating: Entry())
    entries[0] = Entry(root: bootRoot, users: 0, generation: 1, live: true)
    current = 0
  }

  public var currentRoot: Digest256 { entries[current].root }

  /// How many snapshots are mounted (the current one and those retiring).
  public var liveCount: Int {
    var count = 0
    for i in 0..<LiveSnapshots.capacity where entries[i].live { count += 1 }
    return count
  }

  /// A new process starts from the current snapshot.
  public mutating func bindNewProcess() -> SnapshotBinding {
    entries[current].users += 1
    return SnapshotBinding(index: UInt8(current), generation: entries[current].generation)
  }

  /// The snapshot `binding` names, when the binding is live.
  public func root(of binding: SnapshotBinding) -> Digest256? {
    let index = Int(binding.index)
    guard index < LiveSnapshots.capacity, entries[index].live,
      entries[index].generation == binding.generation, entries[index].users != 0
    else { return nil }
    return entries[index].root
  }

  /// Whether a process bound by `binding` runs from the current snapshot.
  public func isCurrent(_ binding: SnapshotBinding) -> Bool {
    Int(binding.index) == current && entries[current].generation == binding.generation
  }

  /// A process exited (or was relaunched and rebound).
  public mutating func releaseProcess(_ binding: SnapshotBinding) -> SnapshotRelease {
    let index = Int(binding.index)
    guard root(of: binding) != nil else { return .invalid }
    entries[index].users -= 1
    guard entries[index].users == 0, index != current else { return .retained }
    let root = entries[index].root
    entries[index].live = false
    entries[index].root = .zero
    return .retired(root)
  }

  /// The entry of a live snapshot, when one is held. A root names at most
  /// one entry: a train can carry the same system image again, and the
  /// processes already running from it are uses of the same snapshot.
  func liveIndex(of root: Digest256) -> Int? {
    for i in 0..<LiveSnapshots.capacity where entries[i].live && entries[i].root == root {
      return i
    }
    return nil
  }

  /// Make `root` the snapshot new processes start from.
  public mutating func activate(_ root: Digest256) -> SnapshotActivation {
    guard !root.isZero else { return .full }
    if entries[current].root == root { return .alreadyCurrent }
    let old = current
    if let existing = liveIndex(of: root) {
      // A roll-forward train can carry an image already in use. The
      // processes running from it are current again through their existing
      // bindings; no second entry (and later no second retirement) is made
      // for the same snapshot.
      current = existing
      guard entries[old].users == 0 else { return .activated(retired: nil) }
      let retired = entries[old].root
      entries[old].live = false
      entries[old].root = .zero
      return .activated(retired: retired)
    }
    if entries[old].users == 0 {
      // Nothing runs from the old snapshot: its entry is reused in place.
      let retired = entries[old].root
      entries[old] = Entry(
        root: root, users: 0, generation: entries[old].generation &+ 1, live: true)
      return .activated(retired: retired)
    }
    var free = -1
    for i in 0..<LiveSnapshots.capacity where !entries[i].live {
      free = i
      break
    }
    guard free >= 0 else { return .full }
    entries[free] = Entry(
      root: root, users: 0, generation: entries[free].generation &+ 1, live: true)
    current = free
    return .activated(retired: nil)
  }
}

public enum SnapshotMount: Equatable, Sendable {
  case mounted
  /// No volume publishes the snapshot; nothing was measured.
  case absent
  /// The extension of PCR 11 is not known to have happened exactly once, or
  /// the mount failed after it.
  case failed
}

/// The kernel and service manager as live activation uses them.
/// A platform may own its mounted volumes, which cannot be copied.
public protocol LiveActivationPlatform: ~Copyable {
  /// Mount the published snapshot `root` beside the current one by TRFS's
  /// system mount: find the snapshot, extend PCR 11 with its root so the
  /// measurement log keeps describing the running software, then mount it.
  mutating func mountMeasured(_ root: Digest256) -> SnapshotMount
  /// Unmount a snapshot that was mounted but never activated.
  mutating func unmountSnapshot(_ root: Digest256)
  /// Restart every system service. Each stopped service releases its binding
  /// and each started one binds anew, so it starts from the new snapshot. The
  /// platform retires any snapshot a release reports as retired.
  mutating func restartServices(_ snapshots: inout LiveSnapshots) -> Bool
  /// Drop a snapshot no process uses any longer.
  mutating func retireSnapshot(_ root: Digest256)
}

public enum LiveActivationResult: Equatable, Sendable {
  /// New processes and all system services run from the new snapshot.
  case activated
  /// The train needs a reboot; nothing was changed.
  case notEligible
  /// Nothing was changed; the armed slot still boots the train next.
  case refused
  /// The system is in a state only a reboot into the armed slot resolves:
  /// the measurement or the service restart did not complete.
  case rebootRequired
}

/// Activate an installed train's system snapshot on the running kernel.
///
/// `path` is the decision `installTrain` returned for this train. The new
/// boot set stays in the armed slot and is used at the next boot.
public func activateSystemSnapshot<P: LiveActivationPlatform & ~Copyable>(
  manifest: TrainManifest, path: UpdatePath, snapshots: inout LiveSnapshots,
  platform: inout P
) -> LiveActivationResult {
  guard path == .liveActivation else { return .notEligible }
  let root = manifest.targetRoot
  if snapshots.currentRoot == root { return .activated }
  // A full table is found before anything is measured or mounted. Reactivating
  // a root the table already holds needs no new entry even when it is full.
  let reusesLiveEntry = snapshots.liveIndex(of: root) != nil
  guard reusesLiveEntry || snapshots.liveCount < LiveSnapshots.capacity || !snapshotInUse(snapshots)
  else {
    return .refused
  }
  // TRFS measures a system root before mounting it. Once PCR 11 may have been
  // extended the log names a snapshot, so any later failure needs a reboot.
  switch platform.mountMeasured(root) {
  case .mounted: break
  case .absent: return .refused
  case .failed: return .rebootRequired
  }
  switch snapshots.activate(root) {
  case .activated(let retired):
    if let retired { platform.retireSnapshot(retired) }
  case .alreadyCurrent:
    break
  case .full:
    platform.unmountSnapshot(root)
    return .rebootRequired
  }
  guard platform.restartServices(&snapshots) else { return .rebootRequired }
  return .activated
}

private func snapshotInUse(_ snapshots: borrowing LiveSnapshots) -> Bool {
  snapshots.entries[snapshots.current].users != 0
}
