import TarwinLoader

// The exact edge at which process creation ends and later image loading
// begins (Tarwin.md section 11.2 step 1 and section 7.2's initializer
// rule). Startup preparation produces facts; the thread machine consumes
// those facts to construct the first user thread. Only after that checked
// handoff may an image loaded for the process be treated as a late image:
// its TLS block is initialized in threads that already exist and its
// initializers belong to the loading thread. This operation is the loader's
// proof of that transition. Production process composition uses it instead of
// treating the initializer context as an unstructured flag.

/// The result of moving an installer from process-main-thread image loading
/// to loading-thread image loading.
public enum ProcessLoadingThreadStart: Equatable {
  /// The exact initial-thread evidence was reproved and the context changed.
  case started
  /// The exact evidence was reproved again; the context was already the
  /// loading thread and nothing changed. This makes a retried handoff safe.
  case alreadyStarted
  /// Installer memory or the pinned initial-thread records are not exactly
  /// separate owned memory. Nothing changed.
  case invalid
  /// `executable` does not name an image still open in this installer.
  case executableUnavailable
  /// The image is open but is not a launched executable of this process, or
  /// installation did not record the binder machine that launched it.
  case executableNotLaunched
  /// The area, stack or entry value does not exactly reproduce the memory
  /// records and independently admitted entry evidence of this process.
  case initialThreadFactsMismatch
  /// The executable cannot currently be admitted for initial user entry.
  /// In particular `.initializersIncomplete` means process creation is not
  /// finished, so no later image may use loading-thread semantics yet.
  case entryRefused(UserProcessEntryRefusal)
}

extension ProcessImageMemoryInstaller {
  /// Prove the initial-thread handoff and change the installer's initializer
  /// context to `.loadingThread` for every image installed afterwards.
  ///
  /// The caller invokes this once the thread machine has accepted the
  /// `ProcessInitialThread` returned by `prepareInitialThread`, before the
  /// first return to user mode and before opening or installing any later
  /// framework. It is deliberately more than
  /// a boolean flag: the operation rereads the executable's installer-owned
  /// immutable file, final protection plan and binder machine, independently
  /// admits the same `_tarwin_process_start` entry again, and compares the
  /// result and the pinned TLS-area and stack records with the handoff facts
  /// being relied on. A substituted entry, a different bootstrap argument,
  /// an unmade or mismatched stack or area, an unfinished initializer cursor,
  /// or an executable other than the launched process image refuses the
  /// transition. The two pinned records must also be outside installer memory
  /// and every process table: they are evidence input to a transition that
  /// changes which process state later image loads may mutate.
  ///
  /// Success is idempotent: repeating the same exact handoff after the
  /// transition answers `.alreadyStarted`. Failure never changes the context.
  /// The operation performs no allocation. Its cost is one bounded startup
  /// entry validation, constant-size memory-record comparisons and one
  /// initializer-cursor inspection for each image of this process; it never
  /// scans another process or compares images pairwise.
  public mutating func startLoadingThreadImages(
    process: borrowing ProcessImageSet<Self>,
    executable index: Int,
    initial: ProcessInitialThread,
    area: UnsafePointer<ProcessThreadArea>,
    stack: UnsafePointer<ProcessThreadStack>
  ) -> ProcessLoadingThreadStart {
    guard let areaExtent = loaderMemoryPointerExtent(area),
      let stackExtent = loaderMemoryPointerExtent(stack), pinnedMemoryIsOwned,
      separateFromPinnedMemory(areaExtent), separateFromPinnedMemory(stackExtent),
      process.extentIsOutsideProcessStorage(areaExtent),
      process.extentIsOutsideProcessStorage(stackExtent),
      loaderMemorySeparate(areaExtent, stackExtent)
    else { return .invalid }

    guard area.pointee.isMade, stack.pointee.isMade,
      area.pointee.threadPointer == initial.threadPointer,
      initial.threadPointer >= area.pointee.range.lowerBound,
      initial.threadPointer < area.pointee.range.upperBound,
      stack.pointee.range == initial.stack,
      stack.pointee.guardRange == initial.guardRange,
      !initial.stack.isEmpty,
      initial.guardRange.upperBound == initial.stack.lowerBound
    else { return .initialThreadFactsMismatch }

    guard let installed = process.image(at: index), installed >= 0, installed < slots.count,
      let open = slots[installed].open
    else { return .executableUnavailable }
    guard open.launched != nil, let machine = open.machine else {
      return .executableNotLaunched
    }
    // The handoff value being checked is untrusted input, so it cannot also
    // be the source of the bootstrap argument whose successful admission is
    // recognized. When preparation never reached a complete entry admission,
    // though, admission must still be run so process creation reports its
    // real unfinished state (not a fabricated facts mismatch); an admission
    // that unexpectedly succeeds without installer-owned bootstrap evidence
    // is not recognized as a handoff.
    let bootstrap = initialThreadBootstrap ?? initial.entry.argument

    switch process.admitInitialProcessEntry(
      executable: index, image: open.image, file: open.resources.file,
      machine: machine, finalProtections: UnsafeBufferPointer(open.resources.plan),
      bootstrapChannel: bootstrap)
    {
    case .refused(let refusal):
      return .entryRefused(refusal)
    case .admitted(let entry):
      guard initialThreadBootstrap != nil, entry == initial.entry else {
        return .initialThreadFactsMismatch
      }
      guard context == .processMainThread else { return .alreadyStarted }
      context = .loadingThread
      return .started
    }
  }
}
