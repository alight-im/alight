import TarwinLoader
import TarwinMM

// The loader-memory half of section 11.2's first user-thread handoff. The
// thread machine owns the machine-specific act of invoking an initializer or
// returning to user mode; this edge owns the order in which loader evidence
// may be consumed. No entry facts exist here until the main-thread area is
// present and every process-main-thread initializer has completed.

/// The exact loader facts a thread machine needs to construct the initial
/// user thread. `threadPointer` is the control block of the already mapped
/// main-thread TLS area; `entry` is the admitted startup PC, bootstrap
/// argument, fixed type tag and system-call interval. The register placement
/// and user-mode transfer remain machine evidence outside this value.
public struct ProcessInitialThread: Equatable, Sendable {
  public let threadPointer: UInt64
  public let entry: UserProcessEntry

  public init(threadPointer: UInt64, entry: UserProcessEntry) {
    self.threadPointer = threadPointer
    self.entry = entry
  }
}

/// Why startup preparation stopped, or the initial-thread facts it made.
/// Failure cases keep the failing subsystem's exact outcome rather than
/// reducing distinct ownership failures to one boolean.
public enum ProcessInitialThreadPreparation: Equatable {
  /// TLS exists, every main-thread initializer completed and the signed entry
  /// was admitted. This is the only case in which a thread machine may use
  /// the facts for user-mode entry.
  case prepared(ProcessInitialThread)
  /// The main-thread area could not be made or validated. The associated
  /// value is never `.made`; `.alreadyMade` is accepted as retry evidence.
  case areaNotMade(ProcessMainThreadAreaPreparation)
  /// Initializer driving stopped before completion. The process cursor still
  /// names the first initializer not consumed, so a resource refusal can be
  /// retried without skipping or repeating a successful call.
  case initializersNotRun(ProcessImageInitializerRun)
  /// The executable index does not name an image still open in this installer.
  case executableUnavailable
  /// The image is open but is not a launched executable of this process, or
  /// installation did not record the binder machine that launched it.
  case executableNotLaunched
  /// The loader's independent startup-entry admission refused the exact
  /// installed file, protection plan and process registration.
  case entryRefused(UserProcessEntryRefusal)
}

extension ProcessImageMemoryInstaller {
  /// Prepare the loader evidence of the process's initial user thread, in the
  /// only order startup may use it:
  ///
  ///   1. make (or, on a retry, recognize) the main-thread TLS area from the
  ///      frozen initial image set;
  ///   2. invoke every process-main-thread initializer in loader order;
  ///   3. admit `_tarwin_process_start` using the executable's installed
  ///      immutable file, final protection plan and binder machine.
  ///
  /// The executable's file, `InspectedImage`, machine and protection plan are
  /// read from this installer's open-image slot for the process entry, not
  /// accepted as parallel caller input. That closes the substitution edge in
  /// which otherwise valid admission evidence describes a different file or a
  /// speculative protection plan than the image actually launched.
  ///
  /// `invoke` is the thread machine's checked indirect-call edge. It must
  /// either arrange and complete the initializer invocation and answer true,
  /// or answer false before any part of that initializer runs. A fault after
  /// user code begins is process termination evidence, not a retryable loader
  /// result. This function consumes an initializer only after `invoke` answers
  /// true. If it refuses, a later call recognizes `.alreadyMade`, resumes the
  /// same cursor and never repeats an initializer whose invocation completed.
  ///
  /// The returned value does not create the thread, choose a stack, place
  /// registers or enter user mode. It proves that those machine steps are now
  /// acting on exact TLS, initializer and entry facts rather than reconstructing
  /// them independently. Preparation performs no allocation; its cost is the
  /// one-time TLS template copy plus one constant-time step per initializer.
  public func prepareInitialThread(
    process: inout ProcessImageSet<Self>,
    executable index: Int,
    imageScratch: UnsafeMutableBufferPointer<ProcessTLSImage>,
    base: UInt64,
    area: UnsafeMutablePointer<ProcessThreadArea>,
    scratch: UnsafeMutableRawBufferPointer,
    bootstrapChannel: UInt64,
    invoke: (ProcessImageInitializer) -> Bool
  ) -> ProcessInitialThreadPreparation {
    let areaPreparation = makeMainThreadArea(
      process: process, imageScratch: imageScratch, space: space, base: base,
      objects: objects, area: area, scratch: scratch)
    let threadPointer: UInt64
    switch areaPreparation {
    case .made(let pointer):
      threadPointer = pointer
    case .alreadyMade:
      // `ProcessMainThreadArea.make` is the only production writer of a made
      // area record. Retry is therefore exact evidence of the same immutable
      // object, not permission to construct a second one over later images.
      guard area.pointee.isMade else { return .areaNotMade(areaPreparation) }
      threadPointer = area.pointee.threadPointer
    default:
      return .areaNotMade(areaPreparation)
    }

    let initializerRun = process.runInitializers(on: .processMainThread, invoke: invoke)
    guard case .completed = initializerRun else {
      return .initializersNotRun(initializerRun)
    }

    guard let installed = process.image(at: index), installed >= 0, installed < slots.count,
      let open = slots[installed].open
    else { return .executableUnavailable }
    guard open.launched != nil, let machine = open.machine else {
      return .executableNotLaunched
    }

    switch process.admitInitialProcessEntry(
      executable: index, image: open.image, file: open.resources.file,
      machine: machine, finalProtections: UnsafeBufferPointer(open.resources.plan),
      bootstrapChannel: bootstrapChannel)
    {
    case .admitted(let entry):
      return .prepared(ProcessInitialThread(threadPointer: threadPointer, entry: entry))
    case .refused(let refusal):
      return .entryRefused(refusal)
    }
  }
}
