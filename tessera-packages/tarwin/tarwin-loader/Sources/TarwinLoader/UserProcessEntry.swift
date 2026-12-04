/// The type tag of `_tarwin_process_start`, fixed by Tarwin's startup ABI
/// (Tarwin.md section 11.2). The value is independently part of the native
/// image contract: an image cannot choose it after signing.
public enum TarwinProcessEntry {
  public static var typeTag: UInt32 { 0x4d3e_7643 }
}

/// Why the loader will not hand a process's initial user thread to an image.
public enum UserProcessEntryRefusal: Equatable, Sendable {
  /// The index does not name the process's loaded executable; it is absent
  /// or names a framework.
  case unknownExecutableImage
  /// At least one process-main-thread initializer of the loaded closure has
  /// not been emitted through `nextInitializer`; the caller's initializer
  /// contract is to run each emitted step before asking for another.
  case initializersIncomplete
  /// The loaded closure has not registered LibTessera's exact system-call
  /// interval, which section 10.1 requires every process to have.
  case systemCallRangeMissing
  /// The executable entry is not the startup ABI's valid aligned, tagged
  /// local landing pad in the authenticated image bytes.
  case invalidEntry
  /// The entry does not land in a present readable executable page of the
  /// final protection plan, or the final virtual address cannot be represented.
  case entryNotExecutable
}

/// What the kernel puts into the initial user thread. `argument` is the
/// child-local bootstrap-channel handle of section 11.2; the per-architecture
/// register assignment and the actual return to user mode belong to the
/// thread machine, never to this loader decision.
public struct UserProcessEntry: Equatable, Sendable {
  public let pc: UInt64
  public let argument: UInt64
  public let typeTag: UInt32
  public let systemCallRange: Range<UInt64>

  public init(
    pc: UInt64, argument: UInt64, typeTag: UInt32, systemCallRange: Range<UInt64>
  ) {
    self.pc = pc
    self.argument = argument
    self.typeTag = typeTag
    self.systemCallRange = systemCallRange
  }
}

public enum UserProcessEntryAdmission: Equatable {
  case admitted(UserProcessEntry)
  case refused(UserProcessEntryRefusal)
}

/// Whether `image.entry` is the exact `_tarwin_process_start` entry of the
/// authenticated immutable ELF `file` for `machine`: aligned, inside a
/// file-backed executable PT_LOAD, carrying the fixed process type tag and
/// the architecture's landing pad. This is structural validation over the
/// signed image only; it neither publishes a page nor authorizes a thread.
/// Process installation can use it before accepting an entry; the initial
/// user-thread gate proves it again against the same immutable bytes.
public func validUserProcessEntry(
  image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16
) -> Bool {
  guard imagePage(machine) != 0,
    relocationExtent(file.baseAddress, file.count) != nil,
    WireCursor.functionTag(TarwinProcessEntry.typeTag)
  else { return false }
  var hint: Int?
  return ELFReader(bytes: file).validLocalEntry(
    image.entry, tag: TarwinProcessEntry.typeTag, machine: machine,
    programs: image.programHeaders, hint: &hint)
}

extension ProcessImageSet {
  /// Admit the loaded executable `index` for the process main thread's
  /// handoff to the executable entry. This is the loader's edge after
  /// section 7.2: every image of the initial closure is installed and
  /// registered, every main-thread initializer has been emitted, LibTessera's
  /// system-call interval exists, the startup entry is the fixed-tag local
  /// landing pad in the same authenticated immutable ELF, and the final
  /// protection plan makes that page present, readable and executable.
  ///
  /// `finalProtections` is the one-byte-per-image-page plan installed for
  /// this executable, indexed by image RVA page, not a plan of another image
  /// or a speculative pre-seal plan. The function does not run initializers,
  /// create a thread, install the bootstrap handle in a register, or transfer
  /// control; it only refuses or emits the exact entry facts those steps use.
  public func admitInitialProcessEntry(
    executable index: Int,
    image: InspectedImage,
    file: UnsafeRawBufferPointer,
    machine: UInt16,
    finalProtections: UnsafeBufferPointer<UInt8>,
    bootstrapChannel: UInt64
  ) -> UserProcessEntryAdmission {
    guard isExecutableImage(at: index), let base = base(of: index) else {
      return .refused(.unknownExecutableImage)
    }
    guard initializersComplete(on: .processMainThread) else {
      return .refused(.initializersIncomplete)
    }
    guard let systemCallRange = tables.systemCallRange, !systemCallRange.isEmpty else {
      return .refused(.systemCallRangeMissing)
    }
    let page = imagePage(machine)
    guard page != 0,
      relocationExtent(UnsafeRawPointer(finalProtections.baseAddress), finalProtections.count)
        != nil,
      validUserProcessEntry(image: image, file: file, machine: machine)
    else { return .refused(.invalidEntry) }

    let pageIndex = image.entry / page
    guard pageIndex < UInt64(finalProtections.count) else {
      return .refused(.entryNotExecutable)
    }
    let protection = ImagePageProtection(rawValue: finalProtections[Int(pageIndex)])
    guard protection.contains(.present), protection.contains(.read), protection.contains(.execute)
    else {
      return .refused(.entryNotExecutable)
    }
    let (pc, overflow) = base.addingReportingOverflow(image.entry)
    guard !overflow else { return .refused(.entryNotExecutable) }
    return .admitted(
      UserProcessEntry(
        pc: pc, argument: bootstrapChannel, typeTag: TarwinProcessEntry.typeTag,
        systemCallRange: systemCallRange))
  }
}
