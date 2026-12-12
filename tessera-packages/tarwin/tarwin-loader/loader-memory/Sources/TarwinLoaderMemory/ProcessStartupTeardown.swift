import TarwinLoader
import TarwinMM

// The teardown half of the first user-thread handoff (Tarwin.md section
// 11.2). Stopping the thread and proving no user frame can remain alive are
// process/thread-machine evidence. Once that evidence exists, loader memory
// must withdraw exactly the memory it published for startup: the initial
// stack and thread-pointer area first, then every image mapping and hold.
// This composition keeps that order in one allocation-free edge instead of
// letting each caller reconstruct it with a different subset.

/// What withdrawing a process's initial-thread loader memory accomplished.
/// Partial results are explicit because address-space teardown is ownership
/// evidence, not a boolean convenience: a caller that receives `isComplete ==
/// false` still has the corresponding pinned record and may retry exactly
/// that discard after the memory machine's conflicting ownership is resolved.
public struct ProcessInitialThreadTeardown: Equatable, Sendable {
  /// No initial-stack object remains in the process record.
  public let stackDiscarded: Bool
  /// No main-thread TLS/control-block object remains in the process record.
  public let areaDiscarded: Bool
  /// `ProcessImageSet.unloadAll` left no image entries in the process.
  public let imagesUnloaded: Bool

  public init(stackDiscarded: Bool, areaDiscarded: Bool, imagesUnloaded: Bool) {
    self.stackDiscarded = stackDiscarded
    self.areaDiscarded = areaDiscarded
    self.imagesUnloaded = imagesUnloaded
  }

  /// Every loader-memory publication of process startup was withdrawn.
  public var isComplete: Bool { stackDiscarded && areaDiscarded && imagesUnloaded }
}

extension ProcessImageMemoryInstaller {
  /// Withdraw the loader-memory evidence made for the process's initial
  /// thread, in the reverse order startup published memory:
  ///
  ///   1. the descending initial stack;
  ///   2. the main-thread TLS/control-block area;
  ///   3. every process image, newest first, through `unloadAll`.
  ///
  /// The caller must already own terminal thread evidence: the initial thread
  /// has exited or been terminated, no other thread can still execute through
  /// these addresses, and the process cannot be re-entered while this call
  /// runs. This function deliberately does not stop a thread; treating memory
  /// teardown as thread termination would hide the machine ownership edge.
  ///
  /// All three steps are attempted even when one discard refuses. That is the
  /// safest partial-teardown rule: image holds are not kept merely because a
  /// stack unmap failed, and the returned structure names exactly which pinned
  /// memory remains. The operation allocates nothing. Image unloading is
  /// linear in the images the process still has open, as process teardown
  /// must be, while the two initial-thread discards are constant-time.
  /// Malformed record storage is fail-closed ownership input: if the area
  /// or stack record overlaps installer memory, a process table or the other
  /// record, no teardown write is safe and every field of the result is
  /// false.
  public mutating func discardInitialThread(
    process: inout ProcessImageSet<Self>,
    area: UnsafeMutablePointer<ProcessThreadArea>,
    stack: UnsafeMutablePointer<ProcessThreadStack>,
    machine: inout Machine
  ) -> ProcessInitialThreadTeardown {
    guard pinnedMemoryIsOwned,
      let areaExtent = loaderMemoryExtent(
        UnsafeRawPointer(area), MemoryLayout<ProcessThreadArea>.stride),
      let stackExtent = loaderMemoryExtent(
        UnsafeRawPointer(stack), MemoryLayout<ProcessThreadStack>.stride),
      separateFromPinnedMemory(areaExtent), separateFromPinnedMemory(stackExtent),
      process.extentIsOutsideProcessStorage(areaExtent),
      process.extentIsOutsideProcessStorage(stackExtent),
      loaderMemorySeparate(areaExtent, stackExtent)
    else {
      return ProcessInitialThreadTeardown(
        stackDiscarded: false, areaDiscarded: false, imagesUnloaded: false)
    }
    let stackDone = ProcessMainThreadStack.discard(space: space, stack: stack, machine: &machine)
    let areaDone = ProcessMainThreadArea.discard(space: space, area: area, machine: &machine)
    process.unloadAll(installer: &self)
    // The executable and startup memory this evidence described are being
    // withdrawn. Even a partial discard is terminal process evidence, so a
    // later caller cannot reuse a stale bootstrap argument for a fresh image
    // that happens to occupy the same installer slot.
    initialThreadBootstrap = nil
    return ProcessInitialThreadTeardown(
      stackDiscarded: stackDone, areaDiscarded: areaDone, imagesUnloaded: process.count == 0)
  }
}
