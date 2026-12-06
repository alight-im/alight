// Process runtime startup composition (LibTessera.md sections 11.4 to
// 11.6). The architecture entry stub supplies the bootstrap-channel handle;
// this file is the allocation-free Swift half that turns the one bootstrap
// message into the startup table, launch arguments and entitlement set a
// runtime may consume.

extension StartupMessage {
  /// The largest version-1 startup message: the fixed header and one entry
  /// for every handle a channel message can carry. Runtime startup storage
  /// of this size never learns the message length by losing it first.
  public static let maximumByteCount = Self.headerByteCount + 64 * 8
}

/// The decoded form section 11.5 calls the startup table: a direct tag to
/// handle map over the validated startup message. Construction is strict
/// because the table is authority, not a display convenience: duplicate tags
/// and zero handle values are malformed launcher input rather than input the
/// process may shadow or invent meaning for.
///
/// Tags zero through 31 have direct fixed slots. A newer tag outside that
/// range does not make the message malformed; it remains available by a scan
/// of the original `StartupMessage`, while every duplicate tag is still
/// rejected because duplicates have no table meaning at any value.
public struct StartupTable {
  public static let slotCount = 32
  private var handles: InlineArray<32, UInt64>
  private var present: UInt32

  /// Builds the direct map. The cost is bounded by the startup message's
  /// fixed maximum of 64 entries and is paid once at process initialization.
  public init(message: StartupMessage) throws(TesseraError) {
    handles = InlineArray<32, UInt64>(repeating: 0)
    present = 0
    for index in 0..<message.entryCount {
      let entry = message.entry(index)
      guard entry.handle.isValid else { throw TesseraError(.invalidArgument) }
      for later in (index + 1)..<message.entryCount
      where message.entry(later).tag == entry.tag {
        throw TesseraError(.invalidArgument)
      }
      if entry.tag.rawValue < UInt32(Self.slotCount) {
        let slot = Int(entry.tag.rawValue)
        handles[slot] = entry.handle.raw
        present |= UInt32(1) << UInt32(slot)
      }
    }
  }

  /// The handle for a tag in the direct map, or nil when the launcher did
  /// not supply it. Tags outside the direct map always answer nil here;
  /// scan `RuntimeStartup.message` when deliberately consuming a newer tag.
  public func handle(_ tag: StartupTag) -> Handle? {
    guard tag.rawValue < UInt32(Self.slotCount) else { return nil }
    let slot = Int(tag.rawValue)
    guard present & (UInt32(1) << UInt32(slot)) != 0 else { return nil }
    return Handle(raw: handles[slot])
  }

  /// The process's System channel when the launcher supplied one.
  public var system: Handle? { handle(.system) }
  /// The main process's Presence authority. This is nil in a child process.
  public var presence: Handle? { handle(.presence) }
  public var entitlements: Handle? { handle(.entitlements) }
  public var launch: Handle? { handle(.launch) }
  public var stdIn: Handle? { handle(.stdIn) }
  public var stdOut: Handle? { handle(.stdOut) }
  public var stdErr: Handle? { handle(.stdErr) }
  public var parentChannel: Handle? { handle(.parentChannel) }
}

/// The complete borrowing result of runtime startup. Every byte view inside
/// it borrows the caller-owned startup, launch and entitlement buffers used
/// to construct it; replacing those buffers invalidates the value. No copy
/// of this type allocates, because it contains only fixed storage and
/// borrowing pointers.
public struct RuntimeStartup {
  /// The exact bootstrap message as received.
  public let message: StartupMessage
  /// The direct decoded table of its entries.
  public let table: StartupTable
  /// The strict launch record; a launch without LaunchInfo is the canonical
  /// empty record.
  public let arguments: ProcessArguments
  /// The binary-search entitlement view of the process's entitlement page.
  public let entitlements: EntitlementSet

  /// Whether this startup carries the authority shape of a main process.
  /// Presence is deliberately not required for every main process because a
  /// non-interactive service can be a main process without an app session;
  /// what is impossible is Presence in a process the launcher marked as not
  /// main.
  public var isMainProcess: Bool { message.flags.contains(.isMainProcess) }

  /// The System channel when the launcher supplied the normal tag-1 line to
  /// the operating system. Early boot and test processes can validly be
  /// launched before that service exists, so decoding does not invent a
  /// local policy refusal for its absence.
  public var system: Handle? { table.system }

  /// Presence authority when this is the interactive main process.
  public var presence: Handle? { table.presence }
}

extension LibTessera {
  /// Performs the process startup composition after the architecture entry
  /// stub has captured the bootstrap-channel handle.
  ///
  /// The composition reads the sole bootstrap message, validates it as the
  /// exact TSRT record, builds the startup table, copies the optional launch
  /// Memory into `launchBytes`, copies the required entitlement Memory into
  /// `entitlementBytes` and indexes that set in `entitlementOffsets`. Every
  /// input buffer remains caller-owned. `startupBytes` should normally be
  /// `StartupMessage.maximumByteCount` bytes and `startupHandles` 64 entries;
  /// smaller storage produces the underlying channel `bufferTooSmall` while
  /// leaving the startup message queued, so the caller can retry with enough
  /// room rather than losing process authority.
  ///
  /// Presence in a process not marked as main is rejected: section 14 gives
  /// Presence no duplicate or transfer rights, so a child cannot legitimately
  /// receive one at startup. The System channel is exposed but not required
  /// by this decoder: it is normal process authority, while early boot and
  /// kernel-test processes can exist before the OS service behind it. All object memory
  /// is copied before being interpreted, so later mutation of the original
  /// Memory objects cannot alter decoded authority after validation.
  public mutating func runtimeStartup(
    bootstrap: Handle,
    startupBytes: UnsafeMutableRawBufferPointer,
    startupHandles: UnsafeMutableBufferPointer<Handle>,
    launchBytes: UnsafeMutableRawBufferPointer,
    entitlementBytes: UnsafeMutableRawBufferPointer,
    entitlementOffsets: UnsafeMutableBufferPointer<UInt32>
  ) throws(TesseraError) -> RuntimeStartup {
    let message = try startupMessage(
      bootstrap, bytes: startupBytes, handles: startupHandles)
    let table = try StartupTable(message: message)
    if !message.flags.contains(.isMainProcess), table.presence != nil {
      throw TesseraError(.invalidArgument)
    }
    let arguments = try processArguments(startup: message, bytes: launchBytes)
    let entitlements = try entitlementSet(
      startup: message, bytes: entitlementBytes, offsets: entitlementOffsets)
    return RuntimeStartup(
      message: message, table: table, arguments: arguments, entitlements: entitlements)
  }
}
