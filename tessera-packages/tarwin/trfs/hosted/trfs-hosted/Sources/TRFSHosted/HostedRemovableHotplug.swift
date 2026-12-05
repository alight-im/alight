import TarwinBlockHosted
import TarwinExFAT
import TarwinFAT

/// One server incarnation started by removable-medium hotplug supervision.
/// `(incarnation, ordinal)` is the supervisor-local launch identity; `epoch`
/// is the nonzero A.5 server epoch that incarnation used. The identity is
/// stable for the composition's stop hook even when two media expose the
/// same partition range and format.
public struct HostedRemovableHotplugLaunch: Equatable {
  public let incarnation: UInt64
  public let ordinal: UInt64
  public let volume: HostedRemovableVolume
  public let epoch: UInt64

  public init(
    incarnation: UInt64, ordinal: UInt64,
    volume: HostedRemovableVolume, epoch: UInt64
  ) {
    self.incarnation = incarnation
    self.ordinal = ordinal
    self.volume = volume
    self.epoch = epoch
  }
}

public enum HostedRemovableHotplugStopReason: Equatable {
  /// The medium changed while its device remained present. Every old server
  /// is stopped before the new bytes are scanned, even when the partition
  /// table appears unchanged.
  case mediumChanged
  /// The medium or its device went away.
  case mediumRemoved
  /// The supervisor itself was released before an explicit detach. This is
  /// the last chance to withdraw composition ownership; it is not a normal
  /// eject path.
  case supervisorReleased
}

/// The outcome of one attach or medium-change cycle. `launch` is nil when
/// the medium had no authoritative partition map. `stopped` is empty on the
/// first attach and is the exact reverse-order stop list after a change.
public struct HostedRemovableHotplugCycle: Equatable {
  public let incarnation: UInt64
  public let stopped: [HostedRemovableHotplugLaunch]
  public let stopReason: HostedRemovableHotplugStopReason?
  public let launch: HostedRemovableLaunchReport?

  public init(
    incarnation: UInt64,
    stopped: [HostedRemovableHotplugLaunch],
    stopReason: HostedRemovableHotplugStopReason?,
    launch: HostedRemovableLaunchReport?
  ) {
    self.incarnation = incarnation
    self.stopped = stopped
    self.stopReason = stopReason
    self.launch = launch
  }
}

/// Serialized hotplug supervision for one hosted removable block-device
/// slot. The supervisor owns no server itself: `start` must move each fully
/// constructed server into the composition's worker or process and return
/// true only after that ownership transfer, while `stop` must withdraw the
/// mount and synchronously reach the point where the server cannot use the
/// medium again. Those two hooks are the launch boundary of a native or
/// in-process server; this value never assumes that keeping the same
/// partition range means the same medium.
///
/// Attach starts every authoritative FAT or exFAT range through
/// `HostedRemovableServer.mountEach`. A medium-change event first stops
/// every live launch in reverse start order and only then rescans; identical
/// bytes are therefore a new server incarnation, never silent reuse. Epochs
/// are nonzero and never reused for the supervisor's lifetime: an epoch
/// provider that repeats one makes that volume fail validation before its
/// ring endpoints are allocated. A second attach while a medium is present,
/// a change for another device object, or a detach when no medium is present
/// is refused rather than partially applied. The caller serializes the
/// supervisor.
public final class HostedRemovableHotplug {
  public typealias Epoch = (HostedRemovableVolume) -> UInt64
  public typealias Endpoints = (HostedRemovableVolume) -> HostedRemovableRingEndpoints?
  public typealias Start = (
    HostedRemovableHotplugLaunch, consuming HostedRemovableServerMount
  ) -> Bool
  public typealias Stop = (
    HostedRemovableHotplugLaunch, HostedRemovableHotplugStopReason
  ) -> Void

  private let readOnly: Bool
  private let fatClock: () -> FatStamp
  private let exFatClock: () -> ExFatStamp
  private let epoch: Epoch
  private let endpoints: Endpoints
  private let start: Start
  private let stop: Stop

  private var device: HostedBlockDevice?
  private var nextLaunch: UInt64 = 0
  private var usedEpochs: Set<UInt64> = []

  /// The medium incarnation currently represented by this supervisor. It is
  /// zero before the first attach and increments for every accepted attach
  /// or medium change, including one whose scan finds nothing mountable.
  public private(set) var incarnation: UInt64 = 0
  /// Whether the slot has a medium. This stays true after a malformed scan
  /// or after every candidate failed to launch: those media still require a
  /// change or removal event rather than a second attach.
  public private(set) var mediumPresent = false
  /// Exactly the launches the supervisor still owns, in start order. A
  /// launch leaves this list when its `stop` hook runs or when composition
  /// reports that the server already reached its own synchronous terminal
  /// withdrawal; neither path can be stopped again by a later medium event.
  public private(set) var activeLaunches: [HostedRemovableHotplugLaunch] = []

  public init(
    readOnly: Bool = false,
    fatClock: @escaping () -> FatStamp = { .epoch },
    exFatClock: @escaping () -> ExFatStamp = { .epoch },
    epoch: @escaping Epoch,
    endpoints: @escaping Endpoints,
    start: @escaping Start,
    stop: @escaping Stop
  ) {
    self.readOnly = readOnly
    self.fatClock = fatClock
    self.exFatClock = exFatClock
    self.epoch = epoch
    self.endpoints = endpoints
    self.start = start
    self.stop = stop
  }

  deinit {
    _ = stopActive(reason: .supervisorReleased)
  }

  /// Attach a medium to an empty slot. Nil means the slot already has one;
  /// removal or a medium-change event must come first.
  @discardableResult
  public func attach(device: HostedBlockDevice) -> HostedRemovableHotplugCycle? {
    guard !mediumPresent, incarnation < UInt64.max else { return nil }
    self.device = device
    mediumPresent = true
    incarnation += 1
    return launch(device: device, stopped: [], stopReason: nil)
  }

  /// Replace the medium's bytes while the same device object remains in the
  /// slot. Every old server is stopped before the first read of the new scan.
  /// Nil means there is no medium to change or the object is not the one that
  /// attached; a physically different device object must go through removal
  /// and a fresh attach rather than being substituted underneath old mounts.
  @discardableResult
  public func change(device: HostedBlockDevice) -> HostedRemovableHotplugCycle? {
    guard mediumPresent, self.device === device, incarnation < UInt64.max
    else { return nil }
    let stopped = stopActive(reason: .mediumChanged)
    incarnation += 1
    return launch(device: device, stopped: stopped, stopReason: .mediumChanged)
  }

  /// Remove the medium. The stop list is reverse start order and nil means
  /// the slot was already empty, so a repeated removal cannot stop a server
  /// twice or stop a later incarnation by mistake.
  @discardableResult
  public func detach() -> [HostedRemovableHotplugLaunch]? {
    guard mediumPresent else { return nil }
    let stopped = stopActive(reason: .mediumRemoved)
    mediumPresent = false
    self.device = nil
    return stopped
  }

  /// Remove one launch after composition has already proved the server's
  /// synchronous terminal withdrawal. This is module-internal because it
  /// must never substitute for the public stop hook: a live worker or server
  /// process still has to be stopped through that hook before the supervisor
  /// may drop its ownership. The exact two-part launch identity prevents a
  /// stale ordinal report from withdrawing a later incarnation.
  @discardableResult
  func withdrawAfterSynchronousStop(
    incarnation: UInt64, ordinal: UInt64
  ) -> HostedRemovableHotplugLaunch? {
    guard let index = activeLaunches.firstIndex(where: {
      $0.incarnation == incarnation && $0.ordinal == ordinal
    }) else { return nil }
    return activeLaunches.remove(at: index)
  }

  private func stopActive(
    reason: HostedRemovableHotplugStopReason
  ) -> [HostedRemovableHotplugLaunch] {
    let stopped = activeLaunches.reversed()
    activeLaunches.removeAll()
    for launch in stopped { stop(launch, reason) }
    return Array(stopped)
  }

  private func launch(
    device: HostedBlockDevice,
    stopped: [HostedRemovableHotplugLaunch],
    stopReason: HostedRemovableHotplugStopReason?
  ) -> HostedRemovableHotplugCycle {
    let currentIncarnation = incarnation
    var generated: [(volume: HostedRemovableVolume, epoch: UInt64)] = []
    var accepted: [HostedRemovableHotplugLaunch] = []
    var launchOrdinal = nextLaunch
    let report = HostedRemovableServer.mountEach(
      device: device,
      readOnly: readOnly,
      fatClock: fatClock,
      exFatClock: exFatClock,
      epoch: { volume in
        let candidate = epoch(volume)
        guard candidate != 0, !usedEpochs.contains(candidate) else { return 0 }
        usedEpochs.insert(candidate)
        generated.append((volume, candidate))
        return candidate
      },
      endpoints: endpoints,
      start: { volume, mounted in
        guard launchOrdinal < UInt64.max,
          let serverEpoch = generated.last(where: { $0.volume == volume })?.epoch
        else { return false }
        launchOrdinal += 1
        let launch = HostedRemovableHotplugLaunch(
          incarnation: currentIncarnation, ordinal: launchOrdinal,
          volume: volume, epoch: serverEpoch)
        guard start(launch, mounted) else { return false }
        accepted.append(launch)
        return true
      })
    nextLaunch = launchOrdinal
    activeLaunches.append(contentsOf: accepted)
    return HostedRemovableHotplugCycle(
      incarnation: currentIncarnation,
      stopped: stopped,
      stopReason: stopReason,
      launch: report)
  }
}
