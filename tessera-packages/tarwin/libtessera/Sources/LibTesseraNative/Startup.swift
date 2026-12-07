import LibTesseraTarwin

// The bootstrap a process receives (LibTessera.md sections 11.3 to 11.5):
// one message on its bootstrap channel, the 48-byte "TSRT" header and one
// {tag, handleIndex} pair per initial handle.

public struct StartupFlags: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let isMainProcess = StartupFlags(rawValue: 1 << 0)
  public static let debugImage = StartupFlags(rawValue: 1 << 1)
  public static let certifiedDevice = StartupFlags(rawValue: 1 << 2)
}

/// A validated view of the startup message. It borrows the message bytes
/// and the handles received with it.
public struct StartupMessage {
  public static let magic: UInt32 = 0x5453_5254
  public static let version: UInt32 = 1
  public static let headerByteCount = 48

  public let flags: StartupFlags
  public let appId, processId, jobId: UInt64
  public let entryCount: Int
  private let bytes: UnsafeRawBufferPointer
  private let handles: UnsafeBufferPointer<Handle>

  /// Refuses anything but an exact, self-consistent version 1 message:
  /// right magic, a length that matches the entry count, every handle index
  /// in range and used once.
  public init(bytes: UnsafeRawBufferPointer, handles: UnsafeBufferPointer<Handle>)
    throws(TesseraError)
  {
    guard bytes.count >= Self.headerByteCount, Wire.u32(bytes, 0) == Self.magic else {
      throw TesseraError(.invalidArgument)
    }
    guard Wire.u32(bytes, 4) == Self.version else { throw TesseraError(.unsupported) }
    let count = Int(Wire.u32(bytes, 8))
    guard count <= (bytes.count - Self.headerByteCount) / 8,
      bytes.count == Self.headerByteCount + count * 8, count == handles.count,
      Wire.u64(bytes, 40) == 0
    else { throw TesseraError(.invalidArgument) }
    // Each received handle is named by exactly one entry. Handle counts
    // are at most 64 per message, so one word of marks covers them.
    guard count <= 64 else { throw TesseraError(.invalidArgument) }
    var seen: UInt64 = 0
    for i in 0..<count {
      let index = Wire.u32(bytes, Self.headerByteCount + i * 8 + 4)
      guard index < UInt32(count), seen & (1 << UInt64(index)) == 0 else {
        throw TesseraError(.invalidArgument)
      }
      seen |= 1 << UInt64(index)
    }
    flags = StartupFlags(rawValue: Wire.u32(bytes, 12))
    appId = Wire.u64(bytes, 16)
    processId = Wire.u64(bytes, 24)
    jobId = Wire.u64(bytes, 32)
    entryCount = count
    self.bytes = bytes
    self.handles = handles
  }

  public func entry(_ i: Int) -> (tag: StartupTag, handle: Handle) {
    precondition(i >= 0 && i < entryCount)
    let at = Self.headerByteCount + i * 8
    return (StartupTag(rawValue: Wire.u32(bytes, at)), handles[Int(Wire.u32(bytes, at + 4))])
  }

  /// The first handle carrying `tag`; nil when the launcher sent none.
  public func handle(_ tag: StartupTag) -> Handle? {
    for i in 0..<entryCount {
      let entry = entry(i)
      if entry.tag == tag { return entry.handle }
    }
    return nil
  }
}

/// Why and how the process was started (LibTessera.md section 11.4),
/// decoded in place from the `launch` startup Memory object's contents.
public struct LaunchInfo {
  public enum Reason: UInt32, Sendable { case cold, resume, url, intent, helper, debug }
  /// The bounded shape `launchInfoCreate` produces. The limits are the
  /// portable library's, so a launch block is accepted by every backend.
  public static let maximumArguments = 512
  public static let maximumArgumentBytes = 4096
  public static let maximumEncodedBytes: UInt64 = 65_536
  public let reason: UInt32
  public let argumentCount: Int
  public let url: UnsafeRawBufferPointer?
  public let intent: UnsafeRawBufferPointer?
  public let locale: UnsafeRawBufferPointer
  public let workingDirectoryHint: UnsafeRawBufferPointer?
  private let bytes: UnsafeRawBufferPointer
  private let argumentsOffset: Int

  /// `bytes` is the encoded body, with no message header. The view is
  /// strict because the Memory is untrusted input: it stays inside the
  /// cross-backend 64 KiB bound, its vector is at most 512 arguments of at
  /// most 4,096 bytes each, and every String field is well-formed UTF-8.
  /// A present URL also has the nonempty, control-free shape the typed URL
  /// reader of every backend accepts. Trailing bytes are ignored because the
  /// object is page-sized rather than exactly the encoded length.
  public init(bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    guard UInt64(bytes.count) <= Self.maximumEncodedBytes else {
      throw TesseraError(.invalidArgument)
    }
    var d = BodyDecoder(bytes)
    let decodedReason = try d.u32()
    let decodedCount = try d.count(minimumElementSize: 8)
    guard decodedCount <= Self.maximumArguments else { throw TesseraError(.invalidArgument) }
    let decodedArgumentsOffset = d.offset
    for _ in 0..<decodedCount {
      let argument = try d.blob()
      guard argument.count <= Self.maximumArgumentBytes, wireValidUTF8(argument) else {
        throw TesseraError(.invalidArgument)
      }
    }
    let decodedURL: UnsafeRawBufferPointer?
    if try d.presence() {
      let value = try d.blob()
      guard isValidLaunchURL(value) else { throw TesseraError(.invalidArgument) }
      decodedURL = value
    } else {
      decodedURL = nil
    }
    let decodedIntent = try d.presence() ? try d.blob() : nil
    let decodedLocale = try d.blob()
    guard wireValidUTF8(decodedLocale) else { throw TesseraError(.invalidArgument) }
    let decodedWorkingDirectoryHint: UnsafeRawBufferPointer?
    if try d.presence() {
      let value = try d.blob()
      guard wireValidUTF8(value) else { throw TesseraError(.invalidArgument) }
      decodedWorkingDirectoryHint = value
    } else {
      decodedWorkingDirectoryHint = nil
    }
    reason = decodedReason
    argumentCount = decodedCount
    url = decodedURL
    intent = decodedIntent
    locale = decodedLocale
    workingDirectoryHint = decodedWorkingDirectoryHint
    self.bytes = bytes
    argumentsOffset = decodedArgumentsOffset
  }

  /// Calls `body` with each argument in order.
  public func forEachArgument(_ body: (UnsafeRawBufferPointer) -> Void) {
    var d = BodyDecoder(bytes)
    d.offset = argumentsOffset
    for _ in 0..<argumentCount {
      guard let argument = try? d.blob() else { return }
      body(argument)
    }
  }
}

/// The arguments a process was started with (LibTessera.md section 11.4),
/// as a strict borrowing view of the launch Memory copied into caller-owned
/// storage. The view carries the rest of the launch record with it because
/// the record is one encoding; the arguments are what `forEachArgument`
/// walks, the process's own name first.
public struct ProcessArguments {
  public let launch: LaunchInfo
  public var count: Int { launch.argumentCount }

  public init(launch: LaunchInfo) { self.launch = launch }

  /// Calls `body` with each argument in order.
  public func forEachArgument(_ body: (UnsafeRawBufferPointer) -> Void) {
    launch.forEachArgument(body)
  }
}

extension LibTessera {
  /// Reads and validates the one Startup message of a new process from its
  /// bootstrap channel. The buffers are the caller's: when either is short
  /// the message stays queued for a retry with more room, exactly as
  /// `channelRead` provides.
  public mutating func startupMessage(
    _ bootstrap: Handle, bytes: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle>
  ) throws(TesseraError) -> StartupMessage {
    let got = try channelRead(bootstrap, bytes: bytes, handles: handles)
    return try StartupMessage(
      bytes: UnsafeRawBufferPointer(rebasing: bytes[..<got.bytes]),
      handles: UnsafeBufferPointer(rebasing: handles[..<got.handles]))
  }

  /// The object size a Memory handle names, through the kernel's generic
  /// `Object.info` record rather than a second size call.
  private mutating func memoryByteCount(_ memory: Handle) throws(TesseraError) -> UInt64 {
    try objectRecord(memory, topic: MemoryInfo.topic, byteCount: MemoryInfo.byteCount) {
      Wire.u64($0, 0)
    }
  }

  /// `processArguments()`: copies this process's launch Memory into
  /// caller-owned storage and answers the strict argument view of it. A
  /// launch without the optional Launch entry has the empty argument vector
  /// the helper encoding defines. `bytes` must have room for the whole
  /// object; `bufferTooSmall` carries its size in the detail word.
  public mutating func processArguments(
    startup: StartupMessage, bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> ProcessArguments {
    guard let launch = startup.handle(.launch) else {
      // Reason Cold, no arguments, no URL or intent, an empty locale and no
      // working-directory hint are one zeroed fixed prefix of the encoding.
      guard bytes.count >= 48 else {
        throw TesseraError(.bufferTooSmall, detail: 48)
      }
      Wire.zero(bytes, 0..<48)
      return try ProcessArguments(
        launch: LaunchInfo(bytes: UnsafeRawBufferPointer(rebasing: bytes[..<48])))
    }
    let size = try memoryByteCount(launch)
    guard size <= LaunchInfo.maximumEncodedBytes, size <= UInt64(Int.max) else {
      throw TesseraError(.invalidArgument)
    }
    guard bytes.count >= Int(size) else {
      throw TesseraError(.bufferTooSmall, detail: size)
    }
    let exact = UnsafeMutableRawBufferPointer(rebasing: bytes[..<Int(size)])
    try memoryRead(launch, offset: 0, out: exact)
    return try ProcessArguments(launch: LaunchInfo(bytes: UnsafeRawBufferPointer(exact)))
  }

  /// Reads the process's Entitlements startup Memory and decodes the set
  /// section 11.6 gives it. `bytes` receives the whole object and `offsets`
  /// is the lookup storage `EntitlementSet` requires; a short byte buffer is
  /// `bufferTooSmall` with the object's size in detail.
  public mutating func entitlementSet(
    startup: StartupMessage, bytes: UnsafeMutableRawBufferPointer,
    offsets: UnsafeMutableBufferPointer<UInt32>
  ) throws(TesseraError) -> EntitlementSet {
    guard let memory = startup.handle(.entitlements) else { throw TesseraError(.notFound) }
    return try entitlementSet(memory: memory, bytes: bytes, offsets: offsets)
  }

  /// Copies one entitlement Memory into caller storage and decodes the sorted
  /// set of section 11.6. This is the replacement-page half of runtime
  /// revocation as well as the startup reader's primitive: when a System
  /// `entitlementChanged` event delivers a new Memory, the process reads it
  /// through this method into separate storage and atomically adopts the new
  /// `EntitlementSet` in its own runtime state. The old borrowing set is never
  /// mutated in place, so readers already holding it continue to see one
  /// complete snapshot.
  ///
  /// The returned set borrows `bytes` and `offsets`; both must remain stable
  /// for as long as the set is used. `bufferTooSmall` carries the Memory's
  /// byte count when `bytes` is short, or the entry count when `offsets` is
  /// short, and no partially decoded set is produced.
  public mutating func entitlementSet(
    memory: Handle, bytes: UnsafeMutableRawBufferPointer,
    offsets: UnsafeMutableBufferPointer<UInt32>
  ) throws(TesseraError) -> EntitlementSet {
    let size = try memoryByteCount(memory)
    guard size <= UInt64(Int.max) else { throw TesseraError(.invalidArgument) }
    guard bytes.count >= Int(size) else {
      throw TesseraError(.bufferTooSmall, detail: size)
    }
    let exact = UnsafeMutableRawBufferPointer(rebasing: bytes[..<Int(size)])
    try memoryRead(memory, offset: 0, out: exact)
    return try EntitlementSet(bytes: UnsafeRawBufferPointer(exact), offsets: offsets)
  }

  /// Makes the Memory object a launch takes as its `LaunchInfo` (LibTessera.md
  /// section 11.4). The block has no URL, intent or working-directory hint and
  /// an empty locale, as the cross-backend helper writes it. Encoding is done
  /// through `Memory.write`: no heap copy and no mapping is left behind.
  public mutating func launchInfoCreate(
    reason: LaunchInfo.Reason, arguments: UnsafeBufferPointer<UnsafeRawBufferPointer>
  ) throws(TesseraError) -> Handle {
    try launchInfoCreate(reason: reason, arguments: arguments, url: nil)
  }

  /// Makes the `LaunchInfo` Memory of a typed URL launch: reason `url`, with
  /// the address in the record's URL field rather than added to the argument
  /// vector. The address is UTF-8, nonempty, at most 4,096 bytes and carries
  /// no ASCII control or space byte, the shape every backend's reader accepts.
  public mutating func launchInfoCreateURL(
    address: UnsafeRawBufferPointer,
    arguments: UnsafeBufferPointer<UnsafeRawBufferPointer>
  ) throws(TesseraError) -> Handle {
    guard isValidLaunchURL(address) else { throw TesseraError(.invalidArgument) }
    return try launchInfoCreate(reason: .url, arguments: arguments, url: address)
  }

  private mutating func launchInfoCreate(
    reason: LaunchInfo.Reason, arguments: UnsafeBufferPointer<UnsafeRawBufferPointer>,
    url: UnsafeRawBufferPointer?
  ) throws(TesseraError) -> Handle {
    guard arguments.count <= LaunchInfo.maximumArguments,
      arguments.isEmpty || arguments.baseAddress != nil
    else { throw TesseraError(.invalidArgument) }
    // Reason and padding plus the argument count are 16 bytes; the absent
    // optionals and empty locale of the helper form are another 32 zero bytes.
    var size: UInt64 = 48
    for argument in arguments {
      guard argument.count <= LaunchInfo.maximumArgumentBytes,
        argument.isEmpty || argument.baseAddress != nil, wireValidUTF8(argument)
      else { throw TesseraError(.invalidArgument) }
      let padded = (UInt64(argument.count) + 7) & ~UInt64(7)
      let (next, overflow) = size.addingReportingOverflow(8 + padded)
      guard !overflow, next <= LaunchInfo.maximumEncodedBytes else {
        throw TesseraError(.invalidArgument)
      }
      size = next
    }
    if let url {
      let padded = (UInt64(url.count) + 7) & ~UInt64(7)
      let (next, overflow) = size.addingReportingOverflow(8 + padded)
      guard !overflow, next <= LaunchInfo.maximumEncodedBytes else {
        throw TesseraError(.invalidArgument)
      }
      size = next
    }

    // 64 KiB is whole pages on every Tarwin architecture. The object is
    // zero-filled, so only nonzero words and payloads are written.
    let memory = try memoryCreate(size: LaunchInfo.maximumEncodedBytes)
    do throws(TesseraError) {
      try withRecord(16) { (record) throws(TesseraError) in
        Wire.put(reason.rawValue, record, 0)
        Wire.put(UInt64(arguments.count), record, 8)
        try memoryWrite(memory, offset: 0, in: UnsafeRawBufferPointer(record))
      }
      var offset: UInt64 = 16
      for argument in arguments {
        try withRecord(8) { (record) throws(TesseraError) in
          Wire.put(UInt64(argument.count), record, 0)
          try memoryWrite(memory, offset: offset, in: UnsafeRawBufferPointer(record))
        }
        if !argument.isEmpty {
          try memoryWrite(memory, offset: offset + 8, in: argument)
        }
        offset += 8 + ((UInt64(argument.count) + 7) & ~UInt64(7))
      }
      if let url {
        try withRecord(16) { (record) throws(TesseraError) in
          Wire.put(UInt64(1), record, 0)
          Wire.put(UInt64(url.count), record, 8)
          try memoryWrite(memory, offset: offset, in: UnsafeRawBufferPointer(record))
        }
        try memoryWrite(memory, offset: offset + 16, in: url)
      }
      return memory
    } catch {
      try? handleClose(memory)
      throw error
    }
  }
}

/// The transport shape of a typed launch URL: nonempty, at most 4,096 bytes
/// of well-formed UTF-8, with no ASCII control, space or delete byte. This is
/// the shape the cross-backend URL-launch writer accepts and its reader
/// demands back.
private func isValidLaunchURL(_ bytes: UnsafeRawBufferPointer) -> Bool {
  guard !bytes.isEmpty, bytes.count <= LaunchInfo.maximumArgumentBytes, wireValidUTF8(bytes)
  else { return false }
  for byte in bytes where byte <= 32 || byte == 127 { return false }
  return true
}

/// The process's entitlements (LibTessera.md section 11.5): name/value
/// pairs sorted by name, so a lookup is a binary search over the offsets
/// found once at decode time.
public struct EntitlementSet {
  private let bytes: UnsafeRawBufferPointer
  private let offsets: UnsafeMutableBufferPointer<UInt32>
  public let count: Int

  /// `offsets` is caller storage for one entry per entitlement; decoding
  /// throws `bufferTooSmall` (detail = entries needed) when it is short.
  public init(bytes: UnsafeRawBufferPointer, offsets: UnsafeMutableBufferPointer<UInt32>)
    throws(TesseraError)
  {
    var d = BodyDecoder(bytes)
    // An entry is at least a name count and a presence word.
    count = try d.count(minimumElementSize: 16)
    guard count <= offsets.count else {
      throw TesseraError(.bufferTooSmall, detail: UInt64(count))
    }
    var previous = UnsafeRawBufferPointer(start: nil, count: 0)
    for i in 0..<count {
      offsets[i] = UInt32(d.offset)
      let name = try d.blob()
      // Names are the wire format's String type; opaque bytes belong only
      // in the optional value.
      guard wireValidUTF8(name) else { throw TesseraError(.invalidArgument) }
      if try d.presence() { _ = try d.blob() }
      // Strictly ascending names: the order lookups rely on, and no
      // duplicate may shadow another.
      guard i == 0 || Self.compare(previous, name) < 0 else {
        throw TesseraError(.invalidArgument)
      }
      previous = name
    }
    self.bytes = bytes
    self.offsets = offsets
  }

  private static func compare(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Int {
    let n = min(a.count, b.count)
    for i in 0..<n where a[i] != b[i] { return Int(a[i]) - Int(b[i]) }
    return a.count - b.count
  }

  private func entry(_ i: Int) -> (name: UnsafeRawBufferPointer, value: UnsafeRawBufferPointer?) {
    var d = BodyDecoder(bytes)
    d.offset = Int(offsets[i])
    // Validated at init: these reads cannot fail.
    let name = (try? d.blob()) ?? UnsafeRawBufferPointer(start: nil, count: 0)
    let present = (try? d.presence()) ?? false
    return (name, present ? try? d.blob() : nil)
  }

  public func contains(_ name: UnsafeRawBufferPointer) -> Bool { index(of: name) != nil }

  /// The entitlement's value; nil when absent or when it carries none.
  public func value(_ name: UnsafeRawBufferPointer) -> UnsafeRawBufferPointer? {
    index(of: name).flatMap { entry($0).value }
  }

  private func index(of name: UnsafeRawBufferPointer) -> Int? {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      let order = Self.compare(entry(middle).name, name)
      if order == 0 { return middle }
      if order < 0 { low = middle + 1 } else { high = middle }
    }
    return nil
  }
}

/// Wire format v1 body reader for values that travel outside a message.
struct BodyDecoder {
  let bytes: UnsafeRawBufferPointer
  var offset = 0
  init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

  private mutating func take(_ size: Int, alignment: Int) throws(TesseraError) -> Int {
    let start = (offset + alignment - 1) & ~(alignment - 1)
    guard start <= bytes.count, size <= bytes.count - start else {
      throw TesseraError(.invalidArgument)
    }
    // Alignment padding is part of the wire format, not spare bytes: wire
    // format v1 writes zeros there, and a strict reader accepts nothing else.
    for index in offset..<start where bytes[index] != 0 {
      throw TesseraError(.invalidArgument)
    }
    offset = start + size
    return start
  }
  mutating func u32() throws(TesseraError) -> UInt32 { Wire.u32(bytes, try take(4, alignment: 4)) }
  mutating func u64() throws(TesseraError) -> UInt64 { Wire.u64(bytes, try take(8, alignment: 8)) }
  mutating func presence() throws(TesseraError) -> Bool {
    let raw = try u64()
    guard raw <= 1 else { throw TesseraError(.invalidArgument) }
    return raw == 1
  }
  mutating func count(minimumElementSize: Int) throws(TesseraError) -> Int {
    let raw = try u64()
    guard raw <= UInt64((bytes.count - offset) / minimumElementSize) else {
      throw TesseraError(.invalidArgument)
    }
    return Int(raw)
  }
  mutating func blob() throws(TesseraError) -> UnsafeRawBufferPointer {
    let raw = try u64()
    guard raw <= UInt64(bytes.count - offset) else { throw TesseraError(.invalidArgument) }
    let count = Int(raw)
    guard count <= Int.max - 7 else { throw TesseraError(.invalidArgument) }
    let at = try take((count + 7) & ~7, alignment: 8)
    // Payload padding is zero-filled by wire format v1. Rejecting nonzero
    // bytes keeps two encodings of one logical record from existing.
    for index in (at + count)..<(at + ((count + 7) & ~7)) where bytes[index] != 0 {
      throw TesseraError(.invalidArgument)
    }
    return UnsafeRawBufferPointer(rebasing: bytes[at..<at + count])
  }
}
