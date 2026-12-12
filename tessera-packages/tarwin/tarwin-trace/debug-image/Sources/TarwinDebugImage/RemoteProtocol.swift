// GDB remote serial protocol command handling for the debug-image stub. Packet
// input has already had the protocol's binary escape decoded; the X command's
// payload is therefore raw memory bytes while numeric fields remain hexadecimal
// ASCII. The machine accessors below act only on the stopped, captured CPUs and
// memory translation supplied by the debug composition.
public enum DebugPacketResult {
  case ignored, replied, resumed, stepped, detached
  /// The debugger sent the interrupt byte while the machine was running:
  /// the composition stops every processor and reports the stop.
  case interrupted
  /// The OK reply to `QStartNoAckMode` has been emitted. The transport
  /// owning the connection turns acknowledgements off only after this point.
  case startedNoAcknowledge
}

public enum DebugBreakpointType: UInt8, Equatable, Sendable {
  case software = 0
  case hardware = 1
  case writeWatchpoint = 2
  case readWatchpoint = 3
  case accessWatchpoint = 4
}

/// Why a machine the debugger resumed stopped again. The architecture
/// composition reports the exact trap evidence it has; the transport reports
/// a debugger interrupt as such instead of laundering every halt into a trap.
public enum DebugStopCause: Equatable, Sendable {
  /// The protocol interrupt byte asked for the stop (signal 2).
  case interrupt
  /// A debug halt with no more specific evidence (signal 5).
  case trap
  /// A software break instruction owned by the debugger was hit.
  case softwareBreakpoint
  /// An architecture hardware execution breakpoint fired.
  case hardwareBreakpoint
  /// A write watchpoint fired at the exact data address it reports.
  case writeWatchpoint(UInt64)
  /// A read watchpoint fired at the exact data address it reports.
  case readWatchpoint(UInt64)
  /// An access watchpoint fired at the exact data address it reports.
  case accessWatchpoint(UInt64)
}

struct HexField {
  let value: UInt64
  let next: UInt64
  let valid: Bool
}

func scanHex(_ n: UInt64, _ get: (UInt64) -> UInt8, _ start: UInt64) -> HexField {
  var value: UInt64 = 0
  var index = start
  var digits: UInt64 = 0
  var valid = true
  while index < n {
    let digit = nibble(get(index))
    if digit > 15 { break }
    if value > (0xffff_ffff_ffff_ffff - digit) / 16 { valid = false }
    if valid { value = value * 16 + digit }
    digits += 1
    index += 1
  }
  if digits == 0 || digits > 16 { valid = false }
  return HexField(value: value, next: index, valid: valid)
}

func hexByte(_ high: UInt8, _ low: UInt8) -> UInt8? {
  let h = nibble(high)
  let l = nibble(low)
  if h > 15 || l > 15 { return nil }
  return UInt8(h * 16 + l)
}

/// Scan the decimal unsigned 32-bit spelling LLDB uses for register-save
/// identifiers. Unlike most RSP numeric fields these identifiers are not
/// hexadecimal; trailing suffix punctuation is left to the caller's exact
/// packet-shape check.
func scanDecimal32(_ n: UInt64, _ get: (UInt64) -> UInt8, _ start: UInt64) -> HexField {
  var value: UInt64 = 0
  var index = start
  var digits: UInt64 = 0
  var valid = true
  while index < n {
    let byte = get(index)
    if byte < 48 || byte > 57 { break }
    let digit = UInt64(byte - 48)
    if value > (UInt64(UInt32.max) - digit) / 10 { valid = false }
    if valid { value = value * 10 + digit }
    digits += 1
    index += 1
  }
  if digits == 0 { valid = false }
  return HexField(value: value, next: index, valid: valid)
}

func finishSimpleReply(
  _ kind: UInt8, _ send: (UInt8) -> Void,
  errorDetail: StaticString? = nil, errorStrings: Bool = false
) {
  var out = Reply()
  send(36)
  switch kind {
  case 0:  // empty
    break
  case 1:  // OK
    out.byte(79, send)
    out.byte(75, send)
  case 2:  // E01, optionally followed by hex-encoded ASCII detail
    out.byte(69, send)
    out.byte(48, send)
    out.byte(49, send)
    if errorStrings, let errorDetail, errorDetail.utf8CodeUnitCount != 0 {
      out.byte(59, send)  // ;
      replyAsciiAsHex(&out, errorDetail, send)
    }
  case 3:  // S05
    out.byte(83, send)
    out.byte(48, send)
    out.byte(53, send)
  case 4:  // m1
    out.byte(109, send)
    out.byte(49, send)
  case 5:  // l
    out.byte(108, send)
  case 6:  // QC1
    out.byte(81, send)
    out.byte(67, send)
    out.byte(49, send)
  case 7:  // 1
    out.byte(49, send)
  default:
    break
  }
  out.finish(send)
}

func replyPacketSize(
  _ send: (UInt8) -> Void, targetXml: Bool, reliableTransport: Bool, memoryMap: Bool,
  memoryTagging: Bool, threadSuffix: Bool, listThreads: Bool, threads: Bool,
  threadsInfo: Bool
) {
  // "PacketSize=1000" in hexadecimal, with target-description transfer only
  // when the verified composition actually supplied XML. The input reader
  // accepts the trailing checksum after a 4,096-byte payload.
  let bytes: InlineArray<15, UInt8> = [
    80, 97, 99, 107, 101, 116, 83, 105, 122, 101, 61, 49, 48, 48, 48,
  ]
  let xfer: InlineArray<21, UInt8> = [
    59, 113, 88, 102, 101, 114, 58, 102, 101, 97, 116, 117, 114, 101, 115, 58, 114,
    101, 97, 100, 43,
  ]
  let vcont: InlineArray<16, UInt8> = [
    59, 118, 67, 111, 110, 116, 83, 117, 112, 112, 111, 114, 116, 101, 100, 43,
  ]  // ;vContSupported+
  let noAcknowledge: InlineArray<17, UInt8> = [
    59, 81, 83, 116, 97, 114, 116, 78, 111, 65, 99, 107, 77, 111, 100, 101, 43,
  ]  // ;QStartNoAckMode+
  let memoryMapXfer: InlineArray<23, UInt8> = [
    59, 113, 88, 102, 101, 114, 58, 109, 101, 109, 111, 114, 121, 45, 109, 97, 112,
    58, 114, 101, 97, 100, 43,
  ]  // ;qXfer:memory-map:read+
  let threadListXfer: InlineArray<20, UInt8> = [
    59, 113, 88, 102, 101, 114, 58, 116, 104, 114, 101, 97, 100, 115, 58, 114,
    101, 97, 100, 43,
  ]  // ;qXfer:threads:read+
  let osdataXfer: InlineArray<19, UInt8> = [
    59, 113, 88, 102, 101, 114, 58, 111, 115, 100, 97, 116, 97, 58, 114, 101,
    97, 100, 43,
  ]  // ;qXfer:osdata:read+
  var out = Reply()
  send(36)
  for i in 0..<15 { out.byte(bytes[i], send) }
  // These capabilities are unconditional rather than composition probes:
  // exact breakpoint causes are part of the stop-reply vocabulary, while
  // binary and multi-range memory reads are implemented by the generic stub
  // with the same validation and snapshot rules as hexadecimal `m`.
  replyAscii(&out, ";swbreak+;hwbreak+;binary-upload+;MultiMemRead+;jMultiBreakpoint+", send)
  if memoryTagging { replyAscii(&out, ";memory-tagging+", send) }
  if threadSuffix { replyAscii(&out, ";QThreadSuffixSupported+", send) }
  if listThreads { replyAscii(&out, ";QListThreadsInStopReply+", send) }
  if targetXml { for i in 0..<21 { out.byte(xfer[i], send) } }
  for i in 0..<16 { out.byte(vcont[i], send) }
  if reliableTransport { for i in 0..<17 { out.byte(noAcknowledge[i], send) } }
  if memoryMap { for i in 0..<23 { out.byte(memoryMapXfer[i], send) } }
  if threads {
    for i in 0..<20 { out.byte(threadListXfer[i], send) }
    // The processor inventory backing osdata is the same validated machine
    // processor relation as the thread list, so the two transfers exist on
    // exactly the same compositions.
    for i in 0..<19 { out.byte(osdataXfer[i], send) }
  }
  if threadsInfo { replyAscii(&out, ";jThreadsInfo+", send) }
  out.finish(send)
}

/// LLDB's process-discovery reply for the bare machine. The stopped machine
/// is the one debuggee rather than a hosted process, so the reply carries
/// exactly the architecture facts a debugger needs to select its plugins —
/// the same bare-machine triple spelling as `qHostInfo`, plus the invariant
/// little-endian 64-bit machine facts — and deliberately no `pid`, user or
/// name keys: those are hosted process evidence this machine does not have,
/// and inventing them would contradict the machine boundary.
func replyProcessInfo(_ architecture: DebugTargetArchitecture, _ send: (UInt8) -> Void) {
  var out = Reply()
  send(36)
  replyAscii(&out, "triple:", send)
  replyAsciiAsHex(&out, architecture.hostTriple, send)
  replyAscii(&out, ";endian:little;ptrsize:8;", send)
  out.finish(send)
}

/// Emit one decimal integer with no leading zeroes to a byte walker, for the
/// JSON inventory. Thread identifiers in `jThreadsInfo` are JSON decimal
/// numbers, not the hexadecimal spellings of the rest of the protocol.
func emitDebugJsonDecimal(_ value: UInt64, _ byte: (UInt8) -> Void) {
  var divisor: UInt64 = 10_000_000_000_000_000_000
  var started = false
  while true {
    let decimalDigit = value / divisor % 10
    if decimalDigit != 0 || started || divisor == 1 {
      byte(48 + UInt8(decimalDigit))
      started = true
    }
    if divisor == 1 { break }
    divisor /= 10
  }
}

/// Walk the canonical `jThreadsInfo` document for a validated processor
/// count. Every entry is exactly `{"tid":<decimal>}`: the stopped machine's
/// processors have no hosted thread names, no per-thread signal evidence
/// beyond the stop reply already negotiated, and no register bytes whose
/// exact per-processor form is not already carried by the expedited stop
/// fields and the thread-suffix register packets. Identity is the one fact
/// this inventory can state without contradicting those transfers. The
/// canonical document omits insignificant whitespace, so every byte is one
/// exact function of the machine-valid processor count.
func walkDebugThreadsInfo(threadCount: UInt64, _ byte: (UInt8) -> Void) {
  guard validDebugThreadList(threadCount: threadCount) else { return }
  let entryOpen: InlineArray<7, UInt8> = [123, 34, 116, 105, 100, 34, 58]  // {"tid":
  byte(91)  // [
  var thread: UInt64 = 1
  while thread <= threadCount {
    if thread != 1 { byte(44) }  // ,
    for i in 0..<7 { byte(entryOpen[i]) }
    emitDebugJsonDecimal(thread, byte)
    byte(125)  // }
    thread += 1
  }
  byte(93)  // ]
}

/// Escaped wire bytes of the canonical inventory document, or nil when the
/// document cannot cross as one untorn packet. The `}` of every entry is a
/// protocol escape pair on the wire, and the whole reply — frame, checksum
/// and all — must fit the fixed output storage: the packet has no paging
/// form, so a machine whose inventory cannot fit must never advertise or
/// answer it. The slack covers framing exactly as the stop-reply fit does.
func debugThreadsInfoWireBytes(threadCount: UInt64) -> UInt64? {
  guard validDebugThreadList(threadCount: threadCount) else { return nil }
  var bytes: UInt64 = 0
  walkDebugThreadsInfo(threadCount: threadCount) { byte in
    if byte == 36 || byte == 35 || byte == 125 || byte == 42 {  // $ # } *
      bytes &+= 2
    } else {
      bytes &+= 1
    }
  }
  return bytes + 128 <= DebugOutputBuffer.capacity ? bytes : nil
}

/// Reply to `jThreadsInfo` with the whole canonical inventory in one frame.
/// The document is regenerated deterministically inside the frame; processors
/// are stopped while it is emitted, so the count cannot change halfway.
func replyThreadsInfo(threadCount: UInt64, _ send: (UInt8) -> Void) -> Bool {
  guard debugThreadsInfoWireBytes(threadCount: threadCount) != nil else { return false }
  var out = Reply()
  send(36)
  walkDebugThreadsInfo(threadCount: threadCount) { byte in
    replyEscapedByte(&out, byte, send)
  }
  out.finish(send)
  return true
}

/// Reply to qOffsets with the load offsets the verified composition
/// explicitly supplied. No offset is invented: a composition that does not
/// know where its image was loaded receives the protocol's empty answer.
func replyOffsets(text: UInt64?, data: UInt64?, _ send: (UInt8) -> Void) -> Bool {
  if text == nil && data == nil { return false }
  let textLabel: InlineArray<5, UInt8> = [84, 101, 120, 116, 61]  // Text=
  let dataLabel: InlineArray<5, UInt8> = [68, 97, 116, 97, 61]  // Data=
  var out = Reply()
  send(36)
  var separator = false
  if let text {
    for i in 0..<5 { out.byte(textLabel[i], send) }
    replyHexNumber(&out, text, send)
    separator = true
  }
  if let data {
    if separator { out.byte(59, send) }  // ;
    for i in 0..<5 { out.byte(dataLabel[i], send) }
    replyHexNumber(&out, data, send)
  }
  out.finish(send)
  return true
}

func replyEscapedByte(_ out: inout Reply, _ byte: UInt8, _ send: (UInt8) -> Void) {
  if byte == 36 || byte == 35 || byte == 125 || byte == 42 {  // $ # } *
    out.byte(125, send)
    out.byte(byte ^ 0x20, send)
  } else {
    out.byte(byte, send)
  }
}

/// Answer `jThreadExtendedInfo` for one valid processor thread. The document
/// is deliberately small and canonical: identity (`tid` and the equal machine
/// `processor`), whether that processor is the debugger's currently selected
/// register thread, and the exact per-processor stop cause already defined by
/// the all-stopped session. Watchpoint causes also carry their data address
/// as a JSON decimal integer because that address is part of the cause; no
/// hosted pthread, TSD, dispatch-queue or QoS fields are invented for a bare
/// machine. The longest document is far below the fixed output capacity, so
/// validation of the processor number is the only admission decision.
func replyThreadExtendedInfo(
  session: borrowing RemoteStop, thread: UInt64, threadCount: UInt64,
  currentThread: UInt64, _ send: (UInt8) -> Void
) {
  var out = Reply()
  send(36)
  replyEscapedAscii(&out, "{\"tid\":", send)
  replyDecimalNumber(&out, thread, send)
  replyEscapedAscii(&out, ",\"processor\":", send)
  replyDecimalNumber(&out, thread, send)
  replyEscapedAscii(&out, ",\"selected\":", send)
  if thread == currentThread {
    replyEscapedAscii(&out, "true", send)
  } else {
    replyEscapedAscii(&out, "false", send)
  }
  replyEscapedAscii(&out, ",\"stop_cause\":\"", send)
  let cause = session.stopCause(for: thread, threadCount: threadCount)
  var watchAddress: UInt64? = nil
  switch cause {
  case .interrupt:
    replyEscapedAscii(&out, "interrupt", send)
  case .trap:
    replyEscapedAscii(&out, "trap", send)
  case .softwareBreakpoint:
    replyEscapedAscii(&out, "software_breakpoint", send)
  case .hardwareBreakpoint:
    replyEscapedAscii(&out, "hardware_breakpoint", send)
  case .writeWatchpoint(let address):
    replyEscapedAscii(&out, "write_watchpoint", send)
    watchAddress = address
  case .readWatchpoint(let address):
    replyEscapedAscii(&out, "read_watchpoint", send)
    watchAddress = address
  case .accessWatchpoint(let address):
    replyEscapedAscii(&out, "access_watchpoint", send)
    watchAddress = address
  }
  if let watchAddress {
    replyEscapedAscii(&out, "\",\"watch_address\":", send)
    replyDecimalNumber(&out, watchAddress, send)
    replyEscapedByte(&out, 125, send)  // }
  } else {
    replyEscapedAscii(&out, "\"}", send)
  }
  out.finish(send)
}

// Reply to qXfer:features:read:target.xml. XML bytes come from the verified
// debug composition for the actual target register layout; this generic stub
// neither invents an architecture description nor lets a partial accessor
// failure become a torn packet.
func replyTargetXml(
  _ offset: UInt64, _ requested: UInt64, _ xmlBytes: UInt64,
  _ xmlByte: (UInt64) -> UInt8?, _ send: (UInt8) -> Void
) -> Bool {
  if xmlBytes == 0 || requested == 0 { return false }
  if offset >= xmlBytes {
    var out = Reply()
    send(36)
    out.byte(108, send)  // l, empty final chunk
    out.finish(send)
    return true
  }
  let available = xmlBytes - offset
  // Copy the bounded chunk before emitting '$'. Every accessor failure happens
  // before the frame starts, never as a torn, unterminated packet.
  let count = min(min(requested, available), UInt64(256))
  var chunk = InlineArray<256, UInt8>(repeating: 0)
  var index: UInt64 = 0
  while index < count {
    guard let byte = xmlByte(offset + index) else { return false }
    chunk[Int(index)] = byte
    index += 1
  }
  var out = Reply()
  send(36)
  out.byte(count < available ? 109 : 108, send)  // m more, l last
  index = 0
  while index < count {
    replyEscapedByte(&out, chunk[Int(index)], send)
    index += 1
  }
  out.finish(send)
  return true
}

/// Emit a decimal integer with no leading zeroes. LLDB's register metadata
/// specifies decimal rather than the hexadecimal spelling used by most RSP
/// numeric fields.
func replyDecimalNumber(_ out: inout Reply, _ value: UInt64, _ send: (UInt8) -> Void) {
  var divisor: UInt64 = 10_000_000_000_000_000_000
  var started = false
  while true {
    let decimalDigit = value / divisor % 10
    if decimalDigit != 0 || started || divisor == 1 {
      out.byte(48 + UInt8(decimalDigit), send)
      started = true
    }
    if divisor == 1 { break }
    divisor /= 10
  }
}

func replyHexNumber(_ out: inout Reply, _ value: UInt64, _ send: (UInt8) -> Void) {
  var shift: UInt64 = 60
  var started = false
  while true {
    let nibble = value >> shift & 15
    if nibble != 0 || started || shift == 0 {
      out.byte(digit(nibble), send)
      started = true
    }
    if shift == 0 { break }
    shift -= 4
  }
}

func replyAscii(_ out: inout Reply, _ text: StaticString, _ send: (UInt8) -> Void) {
  var index = 0
  while index < text.utf8CodeUnitCount {
    out.byte(text.utf8Start[index], send)
    index += 1
  }
}

/// Emit ASCII text as the lowercase hexadecimal byte spelling LLDB expects
/// in key/value replies such as `triple:`.
func replyAsciiAsHex(_ out: inout Reply, _ text: StaticString, _ send: (UInt8) -> Void) {
  var index = 0
  while index < text.utf8CodeUnitCount {
    out.hex(text.utf8Start[index], send)
    index += 1
  }
}

/// LLDB's host discovery reply for the bare machine. `triple` carries the
/// architecture facts as ASCII hex, while endianness and pointer size are
/// invariant over every Tarwin target architecture this stub describes.
/// Hosted details such as a system hostname, build or version are deliberately
/// absent: the stopped machine is the kernel itself, not a process running on
/// a host operating system that owns those facts.
func replyHostInfo(_ architecture: DebugTargetArchitecture, _ send: (UInt8) -> Void) {
  var out = Reply()
  send(36)
  replyAscii(&out, "triple:", send)
  replyAsciiAsHex(&out, architecture.hostTriple, send)
  replyAscii(&out, ";endian:little;ptrsize:8;", send)
  out.finish(send)
}

/// Identify this server implementation closely enough for a debugger to
/// retain workarounds across releases. The version is Tarwin's train version:
/// it is the one deployed identity shared by the kernel and its debug stub,
/// rather than a second protocol number that could drift from the image.
func replyGDBServerVersion(_ send: (UInt8) -> Void) {
  var out = Reply()
  send(36)
  replyAscii(&out, "name:tarwin-debug-image;version:26.11.1;", send)
  out.finish(send)
}

/// One register-discovery answer. Width and byte offset come only from the
/// architecture layout used by the `g` packet, so discovery cannot disagree
/// with register transfer even though the metadata names and ABI roles are
/// architecture facts rather than XML text. There are no pseudo-registers in
/// the captured machine state, hence no container or invalidation relations.
func replyRegisterInfo(
  _ architecture: DebugTargetArchitecture, _ number: UInt64, _ send: (UInt8) -> Void
) -> Bool {
  guard number < architecture.registerCount,
    let span = architecture.registerSpan(number),
    let name = architecture.registerInfoName(number)
  else { return false }
  var out = Reply()
  send(36)
  replyAscii(&out, "name:", send)
  replyAscii(&out, name, send)
  if let alternate = architecture.registerInfoAlternateName(number) {
    replyAscii(&out, ";alt-name:", send)
    replyAscii(&out, alternate, send)
  }
  replyAscii(&out, ";bitsize:", send)
  replyDecimalNumber(&out, span.bytes * 8, send)
  replyAscii(&out, ";offset:", send)
  replyDecimalNumber(&out, span.offset, send)
  replyAscii(&out, ";encoding:uint;format:hex;set:General Purpose Registers;", send)
  if let dwarf = architecture.registerInfoDwarfNumber(number) {
    // The three target ABIs use the same machine-register numbering for
    // compiler unwind frames and DWARF. Emit both keys because debugger
    // register matching treats them as independent spellings.
    replyAscii(&out, "gcc:", send)
    replyDecimalNumber(&out, dwarf, send)
    replyAscii(&out, ";dwarf:", send)
    replyDecimalNumber(&out, dwarf, send)
    out.byte(59, send)  // ;
  }
  if let generic = architecture.registerInfoGeneric(number) {
    replyAscii(&out, "generic:", send)
    replyAscii(&out, generic, send)
    out.byte(59, send)  // ;
  }
  out.finish(send)
  return true
}

/// The protocol's end-of-register-list answer for LLDB register discovery.
func replyRegisterInfoEnd(_ send: (UInt8) -> Void) {
  var out = Reply()
  send(36)
  out.byte(69, send)  // E
  out.byte(52, send)  // 4
  out.byte(53, send)  // 5
  out.finish(send)
}

/// Write the program counter named by the composed target description for a
/// legacy continue-at or step-at packet. Register bytes use the same target
/// byte order as the `g` and `p` packets. Addresses that do not fit the
/// described program counter are refused before the first byte changes.
func writeDebugProgramCounter(
  _ address: UInt64,
  registerBytes: UInt64,
  setRegisterByte: (UInt64, UInt8) -> Bool,
  registerSpan: (UInt64) -> (offset: UInt64, bytes: UInt64)?,
  targetArchitecture: DebugTargetArchitecture?
) -> Bool {
  guard let targetArchitecture,
    let span = registerSpan(targetArchitecture.programCounter),
    span.bytes != 0, span.bytes <= 8, span.offset <= registerBytes,
    span.bytes <= registerBytes - span.offset
  else { return false }
  var index = span.bytes
  while index < 8 {
    if UInt8(truncatingIfNeeded: address >> (index * 8)) != 0 { return false }
    index += 1
  }
  index = 0
  while index < span.bytes {
    if !setRegisterByte(
      span.offset + index, UInt8(truncatingIfNeeded: address >> (index * 8)))
    {
      return false
    }
    index += 1
  }
  return true
}

/// Whether the packet begins with exactly `text` at position zero and either
/// ends there or continues after it. The comparison is bounded by the fixed
/// packet length and stores nothing.
func packetStartsWith(_ n: UInt64, _ get: (UInt64) -> UInt8, _ text: StaticString) -> Bool {
  guard n >= UInt64(text.utf8CodeUnitCount) else { return false }
  var index = 0
  while index < text.utf8CodeUnitCount {
    if get(UInt64(index)) != text.utf8Start[index] { return false }
    index += 1
  }
  return true
}

/// Whether one hexadecimal digit inside a JSON `\u` escape is valid. Every
/// JSON packet parser must prove the string boundary exactly before using the
/// string: an escaped quote cannot end a request early, and a short Unicode
/// escape cannot hide later packet bytes inside the wrong request.
func debugJSONUnicodeEscapeValid(_ n: UInt64, _ get: (UInt64) -> UInt8, _ start: UInt64) -> Bool {
  guard start + 4 <= n else { return false }
  var index: UInt64 = 0
  while index < 4 {
    if nibble(get(start + index)) > 15 { return false }
    index += 1
  }
  return true
}

/// Length of the valid UTF-8 sequence beginning at `cursor`, or nil for the
/// malformed byte forms JSON rejects: overlong encodings, surrogate range
/// scalars, values above U+10FFFF, truncated sequences and bad continuations.
/// ASCII is length one; quote and reverse solidus are still interpreted by
/// the string scanner before this helper is consulted.
func debugJSONUTF8SequenceLength(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: UInt64
) -> UInt64? {
  guard cursor < n else { return nil }
  let first = get(cursor)
  if first < 0x80 { return 1 }
  var count: UInt64 = 0
  var secondLow: UInt8 = 0x80
  var secondHigh: UInt8 = 0xbf
  if first >= 0xc2 && first <= 0xdf {
    count = 2
  } else if first == 0xe0 {
    count = 3
    secondLow = 0xa0
  } else if first >= 0xe1 && first <= 0xec || first >= 0xee && first <= 0xef {
    count = 3
  } else if first == 0xed {
    count = 3
    secondHigh = 0x9f
  } else if first == 0xf0 {
    count = 4
    secondLow = 0x90
  } else if first >= 0xf1 && first <= 0xf3 {
    count = 4
  } else if first == 0xf4 {
    count = 4
    secondHigh = 0x8f
  } else {
    return nil
  }
  guard cursor + count <= n else { return nil }
  let second = get(cursor + 1)
  guard second >= secondLow && second <= secondHigh else { return nil }
  var index: UInt64 = 2
  while index < count {
    let continuation = get(cursor + index)
    guard continuation >= 0x80 && continuation <= 0xbf else { return nil }
    index += 1
  }
  return count
}

/// Scan one JSON string beginning at `start`, whose byte is the opening
/// quote. The result is the closing quote's index and whether the string
/// used any escape. Escape contents are validated enough here to prove the
/// JSON boundary exactly: control characters, short escapes and malformed raw
/// UTF-8 are not strings, while an unpaired UTF-16 surrogate escape remains
/// one valid JSON string spelling whose non-interoperable contents are the
/// decoding caller's concern. Callers that decode string contents afterwards
/// interpret this encoding as JSON string encoding rather than as
/// packet-specific grammar or authority.
func debugJSONStringEnd(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ start: UInt64
) -> (end: UInt64, escaped: Bool)? {
  guard start < n, get(start) == 34 else { return nil }  // "
  var cursor = start + 1
  var escaped = false
  while cursor < n {
    let byte = get(cursor)
    if byte == 34 { return (cursor, escaped) }  // "
    if byte < 0x20 { return nil }
    if byte == 92 {  // backslash
      escaped = true
      let escape = cursor + 1
      guard escape < n else { return nil }
      let kind = get(escape)
      if kind == 117 {  // uXXXX
        guard debugJSONUnicodeEscapeValid(n, get, escape + 1) else { return nil }
        // RFC 8259's string grammar admits one unpaired UTF-16 surrogate
        // escape even though such a string is not interoperable Unicode. The
        // packet parser's duty at this layer is the exact string boundary;
        // callers that decode contents decide whether the resulting non-ASCII
        // scalar evidence can name their operation. LLDB's parser likewise
        // accepts the sequence rather than rejecting the whole JSON object.
        cursor = escape + 5
      } else {
        // JSON's one-character escapes: quote, reverse solidus, solidus,
        // backspace, formfeed, linefeed, carriage return and tab.
        guard kind == 34 || kind == 92 || kind == 47 || kind == 98 || kind == 102
          || kind == 110 || kind == 114 || kind == 116
        else { return nil }
        cursor = escape + 1
      }
    } else if byte >= 0x80 {
      guard let length = debugJSONUTF8SequenceLength(n, get, cursor) else { return nil }
      cursor += length
    } else {
      cursor += 1
    }
  }
  return nil
}

func debugJSONSkipWhitespace(_ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64) {
  while cursor < n {
    let byte = get(cursor)
    if byte != 32 && byte != 9 && byte != 10 && byte != 13 { return }
    cursor += 1
  }
}

/// Skip one JSON number beginning at `cursor`. This is the complete JSON
/// numeric grammar rather than a decimal-prefix scan: a fraction or exponent
/// is consumed when skipping an ignored extension key, while malformed digits
/// cannot be reinterpreted as object punctuation.
func debugJSONSkipNumber(_ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64) -> Bool {
  guard cursor < n else { return false }
  if get(cursor) == 45 {  // -
    cursor += 1
    guard cursor < n else { return false }
  }
  let first = get(cursor)
  guard first >= 48 && first <= 57 else { return false }
  if first == 48 {
    cursor += 1
  } else {
    while cursor < n {
      let digit = get(cursor)
      guard digit >= 48 && digit <= 57 else { break }
      cursor += 1
    }
  }
  if cursor < n, get(cursor) == 46 {  // .
    cursor += 1
    guard cursor < n else { return false }
    let digit = get(cursor)
    guard digit >= 48 && digit <= 57 else { return false }
    while cursor < n {
      let next = get(cursor)
      guard next >= 48 && next <= 57 else { break }
      cursor += 1
    }
  }
  if cursor < n && (get(cursor) == 101 || get(cursor) == 69) {  // e/E
    cursor += 1
    if cursor < n && (get(cursor) == 43 || get(cursor) == 45) { cursor += 1 }  // +/-
    guard cursor < n else { return false }
    let digit = get(cursor)
    guard digit >= 48 && digit <= 57 else { return false }
    while cursor < n {
      let next = get(cursor)
      guard next >= 48 && next <= 57 else { break }
      cursor += 1
    }
  }
  return true
}

/// Consume one exact lowercase JSON literal. Only `true`, `false` and `null`
/// are passed here; partial input is never accepted as a skipped value.
func debugJSONConsumeLiteral(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64, _ text: StaticString
) -> Bool {
  let count = UInt64(text.utf8CodeUnitCount)
  guard cursor <= n, count <= n - cursor else { return false }
  var index: UInt64 = 0
  while index < count {
    if get(cursor + index) != text.utf8Start[Int(index)] { return false }
    index += 1
  }
  cursor += count
  return true
}

/// Skip one scalar JSON leaf value. `debugJSONSkipValue` uses this after
/// proving value position; strings, numbers and literals remain exact leaves
/// even when they occur inside nested ignored extension input.
func debugJSONSkipScalarValue(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64
) -> Bool {
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n else { return false }
  let byte = get(cursor)
  if byte == 34 {  // "
    guard let string = debugJSONStringEnd(n, get, cursor) else { return false }
    cursor = string.end + 1
    return true
  }
  if byte == 45 || (byte >= 48 && byte <= 57) {
    return debugJSONSkipNumber(n, get, &cursor)
  }
  if byte == 116 { return debugJSONConsumeLiteral(n, get, &cursor, "true") }  // t
  if byte == 102 { return debugJSONConsumeLiteral(n, get, &cursor, "false") }  // f
  if byte == 110 { return debugJSONConsumeLiteral(n, get, &cursor, "null") }  // n
  return false
}

/// Fixed typed container state for the nonrecursive JSON value parser. The
/// deepest value this packet can spell is 2,030 nested empty arrays: the
/// twenty-byte command prefix, the shortest outer object containing thread one
/// and an empty-name extension member, and the final object close cost
/// thirty-six bytes, while every additional array level needs one opening and
/// one closing byte in the 4,096-byte input packet. Four bits of state per
/// possible level are therefore exact rather than an artificial depth limit:
/// bit three records object rather than array and the low three bits record
/// the container grammar state. The stack is fixed storage because a stopped
/// kernel debugger cannot grow recursion or heap memory in response to
/// debugger-controlled nesting.
struct DebugJSONContainerStack {
  var bytes = InlineArray<1_015, UInt8>(repeating: 0)

  mutating func set(_ depth: UInt64, _ value: UInt8) {
    let byteIndex = Int(depth / 2)
    if depth & 1 == 0 {
      bytes[byteIndex] = (bytes[byteIndex] & 0xf0) | (value & 0x0f)
    } else {
      bytes[byteIndex] = (bytes[byteIndex] & 0x0f) | (value << 4)
    }
  }

  func get(_ depth: UInt64) -> UInt8 {
    let byte = bytes[Int(depth / 2)]
    return depth & 1 == 0 ? byte & 0x0f : byte >> 4
  }
}

/// Skip one complete JSON value of any shape. The iterative states are:
/// 0 expecting the first element/member or a close, 1 after a complete
/// element/member value, 2 expecting the next element/member after a comma,
/// 3 expecting an object colon and 4 expecting an object member value. Only
/// bit three of the stored nibble distinguishes array from object. Scalars use
/// the exact grammar above; container boundaries, strings, commas and colons
/// are all proved here, so ignored extension values cannot smuggle malformed
/// punctuation into the outer object.
func debugJSONSkipValue(_ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64) -> Bool {
  // Most extension values documented for this packet are scalar library
  // offsets. Prove those leaves without paying the fixed container-stack
  // initialization cost; nested input still uses the complete iterative
  // grammar below.
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n else { return false }
  if get(cursor) != 123 && get(cursor) != 91 {  // neither { nor [
    return debugJSONSkipScalarValue(n, get, &cursor)
  }
  var stack = DebugJSONContainerStack()
  var depth: UInt64 = 0
  var needValue = true
  var completedValue = false

  while true {
    if needValue {
      debugJSONSkipWhitespace(n, get, &cursor)
      guard cursor < n else { return false }
      let byte = get(cursor)
      if byte == 123 || byte == 91 {  // { or [
        // 2,030 levels exactly fill the shortest representable request at the
        // protocol input bound. This guard therefore cannot refuse a valid
        // packet; it only prevents unsigned depth arithmetic from ever running
        // outside the fixed state storage for impossible oversized input.
        guard depth < 2_030 else { return false }
        stack.set(depth, byte == 123 ? 8 : 0)  // object bit plus state 0
        depth += 1
        cursor += 1
        needValue = false
        completedValue = false
        continue
      }
      guard debugJSONSkipScalarValue(n, get, &cursor) else { return false }
      needValue = false
      completedValue = true
    }

    if completedValue {
      if depth == 0 { return true }
      let parent = stack.get(depth - 1)
      let object = parent & 8 != 0
      let state = parent & 7
      if object {
        // A value inside an object is complete only in member-value state.
        guard state == 4 else { return false }
      } else {
        // A value inside an array is complete as either the first element or
        // the element after a comma.
        guard state == 0 || state == 2 else { return false }
      }
      stack.set(depth - 1, (object ? 8 : 0) | 1)
      completedValue = false
    }

    guard depth != 0 else { return false }
    let container = stack.get(depth - 1)
    let object = container & 8 != 0
    let state = container & 7
    debugJSONSkipWhitespace(n, get, &cursor)
    guard cursor < n else { return false }

    if object {
      switch state {
      case 0, 2:
        // State zero also permits the empty object. State two is after a
        // comma, where a close would be a trailing comma and is malformed.
        if state == 0, get(cursor) == 125 {  // }
          cursor += 1
          depth -= 1
          completedValue = true
          continue
        }
        guard let key = debugJSONStringEnd(n, get, cursor) else { return false }
        cursor = key.end + 1
        stack.set(depth - 1, 8 | 3)
      case 3:
        guard get(cursor) == 58 else { return false }  // :
        cursor += 1
        stack.set(depth - 1, 8 | 4)
      case 4:
        needValue = true
      case 1:
        if get(cursor) == 44 {  // ,
          cursor += 1
          stack.set(depth - 1, 8 | 2)
        } else {
          guard get(cursor) == 125 else { return false }  // }
          cursor += 1
          depth -= 1
          completedValue = true
        }
      default:
        return false
      }
    } else {
      switch state {
      case 0:
        if get(cursor) == 93 {  // ]
          cursor += 1
          depth -= 1
          completedValue = true
        } else {
          needValue = true
        }
      case 2:
        // A close here would be a trailing comma after the previous element.
        needValue = true
      case 1:
        if get(cursor) == 44 {  // ,
          cursor += 1
          stack.set(depth - 1, 2)
        } else {
          guard get(cursor) == 93 else { return false }  // ]
          cursor += 1
          depth -= 1
          completedValue = true
        }
      default:
        return false
      }
    }
  }
}

/// Read the positive decimal integer value of the required `thread` member.
/// Thread identity is an integer, not an approximate JSON number: fractions,
/// exponents, signs and overflow are malformed rather than truncated.
func debugJSONThreadNumber(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64
) -> UInt64? {
  guard cursor < n else { return nil }
  let first = get(cursor)
  guard first >= 48 && first <= 57 else { return nil }
  if first == 48 {
    cursor += 1
    return 0
  }
  var value: UInt64 = 0
  while cursor < n {
    let digit = get(cursor)
    guard digit >= 48 && digit <= 57 else { break }
    let decimal = UInt64(digit - 48)
    guard value <= (UInt64.max - decimal) / 10 else { return nil }
    value = value * 10 + decimal
    cursor += 1
  }
  return value
}

enum DebugThreadExtendedInfoScan {
  case malformed
  case thread(UInt64)
}

/// Scan LLDB's `jThreadExtendedInfo` object. The required `thread` member is
/// one positive decimal integer. Additional members are the extension space
/// documented for LLDB's thread-specific-library offsets and are ignored
/// after their complete JSON values are proved; duplicate `thread` members,
/// missing members and trailing input are malformed rather than interpreted
/// by prefix. The scan allocates nothing and never decodes unknown key text.
func scanDebugThreadExtendedInfoRequest(
  _ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64
) -> DebugThreadExtendedInfoScan {
  var cursor = start
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n, get(cursor) == 123 else { return .malformed }  // {
  cursor += 1
  var seenThread = false
  var thread: UInt64 = 0
  while true {
    debugJSONSkipWhitespace(n, get, &cursor)
    guard let key = debugJSONStringEnd(n, get, cursor) else { return .malformed }
    let isThread = debugJSONStringEquals(get, cursor + 1, key.end, "thread")
    cursor = key.end + 1
    debugJSONSkipWhitespace(n, get, &cursor)
    guard cursor < n, get(cursor) == 58 else { return .malformed }  // :
    cursor += 1
    debugJSONSkipWhitespace(n, get, &cursor)
    if isThread {
      guard !seenThread, let value = debugJSONThreadNumber(n, get, &cursor)
      else { return .malformed }
      seenThread = true
      thread = value
    } else {
      guard debugJSONSkipValue(n, get, &cursor) else { return .malformed }
    }
    debugJSONSkipWhitespace(n, get, &cursor)
    guard cursor < n else { return .malformed }
    if get(cursor) == 44 {  // ,
      cursor += 1
      continue
    }
    guard get(cursor) == 125 else { return .malformed }  // }
    cursor += 1
    break
  }
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor == n, seenThread, thread != 0 else { return .malformed }
  return .thread(thread)
}

/// Consume one exact lowercase JSON literal. Only `true`, `false` and `null`
/// are passed here; partial input is never accepted as a skipped value.
func debugJSONConsumeLiteral(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64, _ text: StaticString
) -> Bool {
  let count = UInt64(text.utf8CodeUnitCount)
  guard cursor <= n, count <= n - cursor else { return false }
  var index: UInt64 = 0
  while index < count {
    if get(cursor + index) != text.utf8Start[Int(index)] { return false }
    index += 1
  }
  cursor += count
  return true
}

/// Skip one scalar JSON leaf value. `debugJSONSkipValue` uses this after
/// proving value position; strings, numbers and literals remain exact leaves
/// even when they occur inside nested ignored extension input.
func debugJSONSkipScalarValue(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64
) -> Bool {
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n else { return false }
  let byte = get(cursor)
  if byte == 34 {  // "
    guard let string = debugJSONStringEnd(n, get, cursor) else { return false }
    cursor = string.end + 1
    return true
  }
  if byte == 45 || (byte >= 48 && byte <= 57) {
    return debugJSONSkipNumber(n, get, &cursor)
  }
  if byte == 116 { return debugJSONConsumeLiteral(n, get, &cursor, "true") }  // t
  if byte == 102 { return debugJSONConsumeLiteral(n, get, &cursor, "false") }  // f
  if byte == 110 { return debugJSONConsumeLiteral(n, get, &cursor, "null") }  // n
  return false
}

/// Fixed typed container state for the nonrecursive JSON value parser. The
/// deepest value this packet can spell is 2,030 nested empty arrays: the
/// twenty-byte command prefix, the shortest outer object containing thread one
/// and an empty-name extension member, and the final object close cost
/// thirty-six bytes, while every additional array level needs one opening and
/// one closing byte in the 4,096-byte input packet. Four bits of state per
/// possible level are therefore exact rather than an artificial depth limit:
/// bit three records object rather than array and the low three bits record
/// the container grammar state. The stack is fixed storage because a stopped
/// kernel debugger cannot grow recursion or heap memory in response to
/// debugger-controlled nesting.
struct DebugJSONContainerStack {
  var bytes = InlineArray<1_015, UInt8>(repeating: 0)

  mutating func set(_ depth: UInt64, _ value: UInt8) {
    let byteIndex = Int(depth / 2)
    if depth & 1 == 0 {
      bytes[byteIndex] = (bytes[byteIndex] & 0xf0) | (value & 0x0f)
    } else {
      bytes[byteIndex] = (bytes[byteIndex] & 0x0f) | (value << 4)
    }
  }

  func get(_ depth: UInt64) -> UInt8 {
    let byte = bytes[Int(depth / 2)]
    return depth & 1 == 0 ? byte & 0x0f : byte >> 4
  }
}

/// Skip one complete JSON value of any shape. The iterative states are:
/// 0 expecting the first element/member or a close, 1 after a complete
/// element/member value, 2 expecting the next element/member after a comma,
/// 3 expecting an object colon and 4 expecting an object member value. Only
/// bit three of the stored nibble distinguishes array from object. Scalars use
/// the exact grammar above; container boundaries, strings, commas and colons
/// are all proved here, so ignored extension values cannot smuggle malformed
/// punctuation into the outer object.
func debugJSONSkipValue(_ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64) -> Bool {
  // Most extension values documented for this packet are scalar library
  // offsets. Prove those leaves without paying the fixed container-stack
  // initialization cost; nested input still uses the complete iterative
  // grammar below.
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n else { return false }
  if get(cursor) != 123 && get(cursor) != 91 {  // neither { nor [
    return debugJSONSkipScalarValue(n, get, &cursor)
  }
  var stack = DebugJSONContainerStack()
  var depth: UInt64 = 0
  var needValue = true
  var completedValue = false

  while true {
    if needValue {
      debugJSONSkipWhitespace(n, get, &cursor)
      guard cursor < n else { return false }
      let byte = get(cursor)
      if byte == 123 || byte == 91 {  // { or [
        // 2,030 levels exactly fill the shortest representable request at the
        // protocol input bound. This guard therefore cannot refuse a valid
        // packet; it only prevents unsigned depth arithmetic from ever running
        // outside the fixed state storage for impossible oversized input.
        guard depth < 2_030 else { return false }
        stack.set(depth, byte == 123 ? 8 : 0)  // object bit plus state 0
        depth += 1
        cursor += 1
        needValue = false
        completedValue = false
        continue
      }
      guard debugJSONSkipScalarValue(n, get, &cursor) else { return false }
      needValue = false
      completedValue = true
    }

    if completedValue {
      if depth == 0 { return true }
      let parent = stack.get(depth - 1)
      let object = parent & 8 != 0
      let state = parent & 7
      if object {
        // A value inside an object is complete only in member-value state.
        guard state == 4 else { return false }
      } else {
        // A value inside an array is complete as either the first element or
        // the element after a comma.
        guard state == 0 || state == 2 else { return false }
      }
      stack.set(depth - 1, (object ? 8 : 0) | 1)
      completedValue = false
    }

    guard depth != 0 else { return false }
    let container = stack.get(depth - 1)
    let object = container & 8 != 0
    let state = container & 7
    debugJSONSkipWhitespace(n, get, &cursor)
    guard cursor < n else { return false }

    if object {
      switch state {
      case 0, 2:
        // State zero also permits the empty object. State two is after a
        // comma, where a close would be a trailing comma and is malformed.
        if state == 0, get(cursor) == 125 {  // }
          cursor += 1
          depth -= 1
          completedValue = true
          continue
        }
        guard let key = debugJSONStringEnd(n, get, cursor) else { return false }
        cursor = key.end + 1
        stack.set(depth - 1, 8 | 3)
      case 3:
        guard get(cursor) == 58 else { return false }  // :
        cursor += 1
        stack.set(depth - 1, 8 | 4)
      case 4:
        needValue = true
      case 1:
        if get(cursor) == 44 {  // ,
          cursor += 1
          stack.set(depth - 1, 8 | 2)
        } else {
          guard get(cursor) == 125 else { return false }  // }
          cursor += 1
          depth -= 1
          completedValue = true
        }
      default:
        return false
      }
    } else {
      switch state {
      case 0:
        if get(cursor) == 93 {  // ]
          cursor += 1
          depth -= 1
          completedValue = true
        } else {
          needValue = true
        }
      case 2:
        // A close here would be a trailing comma after the previous element.
        needValue = true
      case 1:
        if get(cursor) == 44 {  // ,
          cursor += 1
          stack.set(depth - 1, 2)
        } else {
          guard get(cursor) == 93 else { return false }  // ]
          cursor += 1
          depth -= 1
          completedValue = true
        }
      default:
        return false
      }
    }
  }
}

/// Read the positive decimal integer value of the required `thread` member.
/// Thread identity is an integer, not an approximate JSON number: fractions,
/// exponents, signs and overflow are malformed rather than truncated.
func debugJSONThreadNumber(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64
) -> UInt64? {
  guard cursor < n else { return nil }
  let first = get(cursor)
  guard first >= 48 && first <= 57 else { return nil }
  if first == 48 {
    cursor += 1
    return 0
  }
  var value: UInt64 = 0
  while cursor < n {
    let digit = get(cursor)
    guard digit >= 48 && digit <= 57 else { break }
    let decimal = UInt64(digit - 48)
    guard value <= (UInt64.max - decimal) / 10 else { return nil }
    value = value * 10 + decimal
    cursor += 1
  }
  return value
}

enum DebugThreadExtendedInfoScan {
  case malformed
  case thread(UInt64)
}

/// Scan LLDB's `jThreadExtendedInfo` object. The required `thread` member is
/// one positive decimal integer. Additional members are the extension space
/// documented for LLDB's thread-specific-library offsets and are ignored
/// after their complete JSON values are proved; duplicate `thread` members,
/// missing members and trailing input are malformed rather than interpreted
/// by prefix. The scan allocates nothing and never decodes unknown key text.
func scanDebugThreadExtendedInfoRequest(
  _ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64
) -> DebugThreadExtendedInfoScan {
  var cursor = start
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n, get(cursor) == 123 else { return .malformed }  // {
  cursor += 1
  var seenThread = false
  var thread: UInt64 = 0
  while true {
    debugJSONSkipWhitespace(n, get, &cursor)
    guard let key = debugJSONStringEnd(n, get, cursor) else { return .malformed }
    let isThread = debugJSONStringEquals(get, cursor + 1, key.end, "thread")
    cursor = key.end + 1
    debugJSONSkipWhitespace(n, get, &cursor)
    guard cursor < n, get(cursor) == 58 else { return .malformed }  // :
    cursor += 1
    debugJSONSkipWhitespace(n, get, &cursor)
    if isThread {
      guard !seenThread, let value = debugJSONThreadNumber(n, get, &cursor)
      else { return .malformed }
      seenThread = true
      thread = value
    } else {
      guard debugJSONSkipValue(n, get, &cursor) else { return .malformed }
    }
    debugJSONSkipWhitespace(n, get, &cursor)
    guard cursor < n else { return .malformed }
    if get(cursor) == 44 {  // ,
      cursor += 1
      continue
    }
    guard get(cursor) == 125 else { return .malformed }  // }
    cursor += 1
    break
  }
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor == n, seenThread, thread != 0 else { return .malformed }
  return .thread(thread)
}

/// Skip one scalar JSON leaf value. `debugJSONSkipValue` uses this after
/// proving value position; strings, numbers and literals remain exact leaves
/// even when they occur inside nested ignored extension input.
func debugJSONSkipScalarValue(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64
) -> Bool {
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n else { return false }
  let byte = get(cursor)
  if byte == 34 {  // "
    guard let string = debugJSONStringEnd(n, get, cursor) else { return false }
    cursor = string.end + 1
    return true
  }
  if byte == 45 || (byte >= 48 && byte <= 57) {
    return debugJSONSkipNumber(n, get, &cursor)
  }
  if byte == 116 { return debugJSONConsumeLiteral(n, get, &cursor, "true") }  // t
  if byte == 102 { return debugJSONConsumeLiteral(n, get, &cursor, "false") }  // f
  if byte == 110 { return debugJSONConsumeLiteral(n, get, &cursor, "null") }  // n
  return false
}

/// Fixed typed container state for the nonrecursive JSON value parser. The
/// deepest value this packet can spell is 2,030 nested empty arrays: the
/// twenty-byte command prefix, the shortest outer object containing thread one
/// and an empty-name extension member, and the final object close cost
/// thirty-six bytes, while every additional array level needs one opening and
/// one closing byte in the 4,096-byte input packet. Four bits of state per
/// possible level are therefore exact rather than an artificial depth limit:
/// bit three records object rather than array and the low three bits record
/// the container grammar state. The stack is fixed storage because a stopped
/// kernel debugger cannot grow recursion or heap memory in response to
/// debugger-controlled nesting.
struct DebugJSONContainerStack {
  var bytes = InlineArray<1_015, UInt8>(repeating: 0)

  mutating func set(_ depth: UInt64, _ value: UInt8) {
    let byteIndex = Int(depth / 2)
    if depth & 1 == 0 {
      bytes[byteIndex] = (bytes[byteIndex] & 0xf0) | (value & 0x0f)
    } else {
      bytes[byteIndex] = (bytes[byteIndex] & 0x0f) | (value << 4)
    }
  }

  func get(_ depth: UInt64) -> UInt8 {
    let byte = bytes[Int(depth / 2)]
    return depth & 1 == 0 ? byte & 0x0f : byte >> 4
  }
}

/// Skip one complete JSON value of any shape. The iterative states are:
/// 0 expecting the first element/member or a close, 1 after a complete
/// element/member value, 2 expecting the next element/member after a comma,
/// 3 expecting an object colon and 4 expecting an object member value. Only
/// bit three of the stored nibble distinguishes array from object. Scalars use
/// the exact grammar above; container boundaries, strings, commas and colons
/// are all proved here, so ignored extension values cannot smuggle malformed
/// punctuation into the outer object.
func debugJSONSkipValue(_ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64) -> Bool {
  // Most extension values documented for this packet are scalar library
  // offsets. Prove those leaves without paying the fixed container-stack
  // initialization cost; nested input still uses the complete iterative
  // grammar below.
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n else { return false }
  if get(cursor) != 123 && get(cursor) != 91 {  // neither { nor [
    return debugJSONSkipScalarValue(n, get, &cursor)
  }
  var stack = DebugJSONContainerStack()
  var depth: UInt64 = 0
  var needValue = true
  var completedValue = false

  while true {
    if needValue {
      debugJSONSkipWhitespace(n, get, &cursor)
      guard cursor < n else { return false }
      let byte = get(cursor)
      if byte == 123 || byte == 91 {  // { or [
        // 2,030 levels exactly fill the shortest representable request at the
        // protocol input bound. This guard therefore cannot refuse a valid
        // packet; it only prevents unsigned depth arithmetic from ever running
        // outside the fixed state storage for impossible oversized input.
        guard depth < 2_030 else { return false }
        stack.set(depth, byte == 123 ? 8 : 0)  // object bit plus state 0
        depth += 1
        cursor += 1
        needValue = false
        completedValue = false
        continue
      }
      guard debugJSONSkipScalarValue(n, get, &cursor) else { return false }
      needValue = false
      completedValue = true
    }

    if completedValue {
      if depth == 0 { return true }
      let parent = stack.get(depth - 1)
      let object = parent & 8 != 0
      let state = parent & 7
      if object {
        // A value inside an object is complete only in member-value state.
        guard state == 4 else { return false }
      } else {
        // A value inside an array is complete as either the first element or
        // the element after a comma.
        guard state == 0 || state == 2 else { return false }
      }
      stack.set(depth - 1, (object ? 8 : 0) | 1)
      completedValue = false
    }

    guard depth != 0 else { return false }
    let container = stack.get(depth - 1)
    let object = container & 8 != 0
    let state = container & 7
    debugJSONSkipWhitespace(n, get, &cursor)
    guard cursor < n else { return false }

    if object {
      switch state {
      case 0, 2:
        // State zero also permits the empty object. State two is after a
        // comma, where a close would be a trailing comma and is malformed.
        if state == 0, get(cursor) == 125 {  // }
          cursor += 1
          depth -= 1
          completedValue = true
          continue
        }
        guard let key = debugJSONStringEnd(n, get, cursor) else { return false }
        cursor = key.end + 1
        stack.set(depth - 1, 8 | 3)
      case 3:
        guard get(cursor) == 58 else { return false }  // :
        cursor += 1
        stack.set(depth - 1, 8 | 4)
      case 4:
        needValue = true
      case 1:
        if get(cursor) == 44 {  // ,
          cursor += 1
          stack.set(depth - 1, 8 | 2)
        } else {
          guard get(cursor) == 125 else { return false }  // }
          cursor += 1
          depth -= 1
          completedValue = true
        }
      default:
        return false
      }
    } else {
      switch state {
      case 0:
        if get(cursor) == 93 {  // ]
          cursor += 1
          depth -= 1
          completedValue = true
        } else {
          needValue = true
        }
      case 2:
        // A close here would be a trailing comma after the previous element.
        needValue = true
      case 1:
        if get(cursor) == 44 {  // ,
          cursor += 1
          stack.set(depth - 1, 2)
        } else {
          guard get(cursor) == 93 else { return false }  // ]
          cursor += 1
          depth -= 1
          completedValue = true
        }
      default:
        return false
      }
    }
  }
}

/// Read the positive decimal integer value of the required `thread` member.
/// Thread identity is an integer, not an approximate JSON number: fractions,
/// exponents, signs and overflow are malformed rather than truncated.
func debugJSONThreadNumber(
  _ n: UInt64, _ get: (UInt64) -> UInt8, _ cursor: inout UInt64
) -> UInt64? {
  guard cursor < n else { return nil }
  let first = get(cursor)
  guard first >= 48 && first <= 57 else { return nil }
  if first == 48 {
    cursor += 1
    return 0
  }
  var value: UInt64 = 0
  while cursor < n {
    let digit = get(cursor)
    guard digit >= 48 && digit <= 57 else { break }
    let decimal = UInt64(digit - 48)
    guard value <= (UInt64.max - decimal) / 10 else { return nil }
    value = value * 10 + decimal
    cursor += 1
  }
  return value
}

enum DebugThreadExtendedInfoScan {
  case malformed
  case thread(UInt64)
}

/// Scan LLDB's `jThreadExtendedInfo` object. The required `thread` member is
/// one positive decimal integer. Additional members are the extension space
/// documented for LLDB's thread-specific-library offsets and are ignored
/// after their complete JSON values are proved; duplicate `thread` members,
/// missing members and trailing input are malformed rather than interpreted
/// by prefix. The scan allocates nothing and never decodes unknown key text.
func scanDebugThreadExtendedInfoRequest(
  _ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64
) -> DebugThreadExtendedInfoScan {
  var cursor = start
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n, get(cursor) == 123 else { return .malformed }  // {
  cursor += 1
  var seenThread = false
  var thread: UInt64 = 0
  while true {
    debugJSONSkipWhitespace(n, get, &cursor)
    guard let key = debugJSONStringEnd(n, get, cursor) else { return .malformed }
    let isThread = debugJSONStringEquals(get, cursor + 1, key.end, "thread")
    cursor = key.end + 1
    debugJSONSkipWhitespace(n, get, &cursor)
    guard cursor < n, get(cursor) == 58 else { return .malformed }  // :
    cursor += 1
    debugJSONSkipWhitespace(n, get, &cursor)
    if isThread {
      guard !seenThread, let value = debugJSONThreadNumber(n, get, &cursor)
      else { return .malformed }
      seenThread = true
      thread = value
    } else {
      guard debugJSONSkipValue(n, get, &cursor) else { return .malformed }
    }
    debugJSONSkipWhitespace(n, get, &cursor)
    guard cursor < n else { return .malformed }
    if get(cursor) == 44 {  // ,
      cursor += 1
      continue
    }
    guard get(cursor) == 125 else { return .malformed }  // }
    cursor += 1
    break
  }
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor == n, seenThread, thread != 0 else { return .malformed }
  return .thread(thread)
}

/// Compare one already boundary-validated JSON string with an ASCII key.
/// Escapes are decoded before comparison because JSON string equality is
/// semantic rather than a property of one spelling: `\u0065` is ASCII `e`.
func debugJSONStringEquals(
  _ get: (UInt64) -> UInt8, _ start: UInt64, _ end: UInt64, _ text: StaticString
) -> Bool {
  let decoded = decodeDebugMultiBreakpointRequest(get, start, end)
  guard decoded.exact, decoded.count == UInt64(text.utf8CodeUnitCount) else { return false }
  var index = 0
  while index < text.utf8CodeUnitCount {
    if decoded.bytes[index] != text.utf8Start[index] { return false }
    index += 1
  }
  return true
}

/// Walk the exact object/array shape of `jMultiBreakpoint`. JSON whitespace
/// is insignificant and accepted at the grammar positions; duplicate keys,
/// additional members, non-string elements and trailing input are malformed
/// rather than silently ignored. The callback runs as each request string's
/// exact content range is proved. Callers first walk with an inert callback
/// so a malformed suffix cannot appear after machine mutation, then walk the
/// same bytes again to execute the now-proven sequence in order.
func walkDebugMultiBreakpointRequests(
  _ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64,
  request: (UInt64, UInt64, Bool) -> Void
) -> Bool {
  var cursor = start
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n, get(cursor) == 123 else { return false }  // {
  cursor += 1
  debugJSONSkipWhitespace(n, get, &cursor)
  guard let key = debugJSONStringEnd(n, get, cursor),
    debugJSONStringEquals(get, cursor + 1, key.end, "breakpoint_requests")
  else { return false }
  cursor = key.end + 1
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n, get(cursor) == 58 else { return false }  // :
  cursor += 1
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n, get(cursor) == 91 else { return false }  // [
  cursor += 1
  debugJSONSkipWhitespace(n, get, &cursor)
  if cursor < n, get(cursor) == 93 {  // ]
    cursor += 1
  } else {
    while true {
      debugJSONSkipWhitespace(n, get, &cursor)
      guard let string = debugJSONStringEnd(n, get, cursor) else { return false }
      request(cursor + 1, string.end, string.escaped)
      cursor = string.end + 1
      debugJSONSkipWhitespace(n, get, &cursor)
      guard cursor < n else { return false }
      if get(cursor) == 44 {  // ,
        cursor += 1
        continue
      }
      guard get(cursor) == 93 else { return false }  // ]
      cursor += 1
      break
    }
  }
  debugJSONSkipWhitespace(n, get, &cursor)
  guard cursor < n, get(cursor) == 125 else { return false }  // }
  cursor += 1
  debugJSONSkipWhitespace(n, get, &cursor)
  return cursor == n
}

/// One decoded JSON request string, capped above the longest z/Z operation
/// this stub can ever accept. The cap is not a wire limit: longer strings
/// still occupy their one result element, but are operation failures because
/// the exact unconditional grammar is at most 36 characters and conditional
/// or command suffixes are outside the stopped-machine breakpoint contract.
struct DebugMultiBreakpointRequestText {
  var bytes = InlineArray<64, UInt8>(repeating: 0)
  var count: UInt64 = 0
  var exact = true
}

func debugJSONSimpleEscape(_ byte: UInt8) -> UInt8? {
  switch byte {
  case 34: return 34  // "
  case 92: return 92  // backslash
  case 47: return 47  // /
  case 98: return 8   // backspace
  case 102: return 12 // formfeed
  case 110: return 10 // linefeed
  case 114: return 13 // carriage return
  case 116: return 9  // tab
  default: return nil
  }
}

/// Decode one already validated JSON string into fixed ASCII operation
/// storage. JSON escaping is string encoding, not separate breakpoint
/// authority: `\u002c` is the comma the operation grammar sees. Every
/// operation character is ASCII, so a Unicode scalar outside that range (or
/// raw non-ASCII UTF-8 input) makes the request text inexact and therefore
/// an operation failure without inventing a byte approximation.
func decodeDebugMultiBreakpointRequest(
  _ get: (UInt64) -> UInt8, _ start: UInt64, _ end: UInt64
) -> DebugMultiBreakpointRequestText {
  var text = DebugMultiBreakpointRequestText()
  var cursor = start
  while cursor < end {
    var byte = get(cursor)
    if byte == 92 {  // backslash; string validation has proven the escape
      let kind = get(cursor + 1)
      if kind == 117 {  // uXXXX
        var scalar: UInt64 = 0
        var index: UInt64 = 0
        while index < 4 {
          scalar = scalar * 16 + nibble(get(cursor + 2 + index))
          index += 1
        }
        if scalar > 0x7f {
          text.exact = false
          byte = 0
        } else {
          byte = UInt8(scalar)
        }
        cursor += 6
      } else {
        byte = debugJSONSimpleEscape(kind) ?? 0
        cursor += 2
      }
    } else {
      if byte > 0x7f { text.exact = false }
      cursor += 1
    }
    if text.count < 64 {
      text.bytes[Int(text.count)] = byte
    } else {
      text.exact = false
    }
    text.count += 1
  }
  return text
}

/// Parse one decoded z/Z request string in the exact grammar of the
/// corresponding individual packet. Conditional and command suffixes are
/// not implemented by the stopped-machine breakpoint contract, so they are
/// operation failures here rather than authority silently discarded.
func scanDebugMultiBreakpointRequest(
  _ text: DebugMultiBreakpointRequestText
) -> (insert: Bool, type: DebugBreakpointType, address: UInt64, kind: UInt64)? {
  guard text.exact, text.count >= 6 else { return nil }
  let byte = { (index: UInt64) -> UInt8 in
    text.bytes[Int(index)]
  }
  let end = text.count
  let command = byte(0)
  guard command == 90 || command == 122 else { return nil }  // Z/z
  let digit = byte(1)
  guard digit >= 48 && digit <= 52, byte(2) == 44,  // 0...4, comma
    let type = DebugBreakpointType(rawValue: digit - 48)
  else { return nil }
  let address = scanHex(end, byte, 3)
  guard address.valid, address.next < end, byte(address.next) == 44 else { return nil }
  let kind = scanHex(end, byte, address.next + 1)
  guard kind.valid, kind.next == end, kind.value != 0 else { return nil }
  return (command == 90, type, address.value, kind.value)
}

/// Apply one breakpoint insertion or removal through the same machine and
/// memory-map authority as the individual z/Z packets. The composition is
/// already all-stopped; batching changes only wire round trips, never the
/// atomicity or ownership of one machine operation.
func performDebugBreakpointOperation(
  insert: Bool, type: DebugBreakpointType, address: UInt64, kind: UInt64,
  targetArchitecture: DebugTargetArchitecture?,
  memoryMapRegionCount: UInt64,
  memoryMapRegion: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)?,
  setBreakpoint: (DebugBreakpointType, UInt64, UInt64) -> Bool,
  clearBreakpoint: (DebugBreakpointType, UInt64, UInt64) -> Bool
) -> Bool {
  if insert, type == .software, let targetArchitecture,
    let instruction = targetArchitecture.breakInstruction(kind: kind, address: address),
    debugMemoryMapForbidsPatch(
      regionCount: memoryMapRegionCount, region: memoryMapRegion,
      address: address, length: instruction.length)
  {
    return false
  }
  return insert
    ? setBreakpoint(type, address, kind)
    : clearBreakpoint(type, address, kind)
}

func replyEscapedAscii(_ out: inout Reply, _ text: StaticString, _ send: (UInt8) -> Void) {
  var index = 0
  while index < text.utf8CodeUnitCount {
    replyEscapedByte(&out, text.utf8Start[index], send)
    index += 1
  }
}

/// Execute and answer LLDB's batched breakpoint mutation. The JSON shape is
/// proved completely before the first machine access; then the requests run
/// in wire order and each contributes one independent `OK` or `E01` string,
/// exactly as the extension's non-atomic sequence semantics require. The
/// compact response's metacharacters are RSP-escaped like every JSON reply.
func replyMultiBreakpoint(
  _ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64,
  targetArchitecture: DebugTargetArchitecture?,
  memoryMapRegionCount: UInt64,
  memoryMapRegion: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)?,
  setBreakpoint: (DebugBreakpointType, UInt64, UInt64) -> Bool,
  clearBreakpoint: (DebugBreakpointType, UInt64, UInt64) -> Bool,
  send: (UInt8) -> Void
) {
  guard walkDebugMultiBreakpointRequests(n, get, start: start, request: { _, _, _ in })
  else {
    finishSimpleReply(2, send)
    return
  }
  var out = Reply()
  send(36)
  replyEscapedAscii(&out, "{\"results\":[", send)
  var first = true
  _ = walkDebugMultiBreakpointRequests(n, get, start: start) { start, end, _ in
    if !first { replyEscapedByte(&out, 44, send) }  // ,
    first = false
    var succeeded = false
    if let operation = scanDebugMultiBreakpointRequest(
      decodeDebugMultiBreakpointRequest(get, start, end))
    {
      succeeded = performDebugBreakpointOperation(
        insert: operation.insert, type: operation.type,
        address: operation.address, kind: operation.kind,
        targetArchitecture: targetArchitecture,
        memoryMapRegionCount: memoryMapRegionCount,
        memoryMapRegion: memoryMapRegion,
        setBreakpoint: setBreakpoint, clearBreakpoint: clearBreakpoint)
    }
    replyEscapedAscii(&out, succeeded ? "\"OK\"" : "\"E01\"", send)
  }
  replyEscapedAscii(&out, "]}", send)
  out.finish(send)
}

enum DebugMemorySearchResult: Equatable, Sendable {
  case notFound
  case found(UInt64)
  case inaccessible
}

/// Search one exact memory range in ascending address order. A read failure
/// is not absence evidence: the debugger asked for proof over the whole range,
/// and an unreadable byte may be the first occurrence of the pattern. The
/// packet itself bounds the pattern; the stopped-machine memory accessor owns
/// the cost and meaning of every byte read.
func debugMemorySearch(
  address: UInt64, length: UInt64, patternBytes: UInt64,
  patternByte: (UInt64) -> UInt8, readMemory: (UInt64) -> UInt8?
) -> DebugMemorySearchResult {
  if patternBytes == 0 || length < patternBytes { return .notFound }
  var position: UInt64 = 0
  while position <= length - patternBytes {
    guard let first = readMemory(address + position) else { return .inaccessible }
    if first == patternByte(0) {
      var index: UInt64 = 1
      var matched = true
      while index < patternBytes {
        guard let byte = readMemory(address + position + index) else { return .inaccessible }
        if byte != patternByte(index) {
          matched = false
          break
        }
        index += 1
      }
      if matched { return .found(address + position) }
    }
    position += 1
  }
  return .notFound
}

/// One parsed `MultiMemRead` range. `next` is the index after the length
/// field, where either the range-list comma or its terminating semicolon
/// stands. Numeric overflow has already been rejected by `scanHex`.
struct DebugMultiMemReadRange {
  let address: UInt64
  let length: UInt64
  let next: UInt64
  let valid: Bool
}

/// Parse one `address,length` pair beginning at `start`. The list terminator
/// and separator are the caller's because either one may legally follow the
/// length field.
func scanMultiMemReadRange(
  _ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64
) -> DebugMultiMemReadRange {
  let address = scanHex(n, get, start)
  guard address.valid, address.next < n, get(address.next) == 44 else {  // ,
    return DebugMultiMemReadRange(address: 0, length: 0, next: start, valid: false)
  }
  let length = scanHex(n, get, address.next + 1)
  guard length.valid else {
    return DebugMultiMemReadRange(address: 0, length: 0, next: start, valid: false)
  }
  return DebugMultiMemReadRange(
    address: address.value, length: length.value, next: length.next, valid: true)
}

/// Validate the complete range list before any memory access. At minimum
/// width 1,019 pairs exactly fill the 4,096-byte input packet, so the fixed
/// 1,024-range vector covers every wire-visible list rather than imposing an
/// artificial refusal. The bound is nevertheless explicit so reply construction
/// remains fixed-cost even if that input bound changes. Wrapping nonzero
/// ranges are malformed even if memory would fail before the wrap; zero-length
/// ranges touch no memory and impose no address constraint beyond being
/// well-formed hexadecimal.
func scanMultiMemReadRangeCount(
  _ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64
) -> UInt64? {
  var index = start
  var count: UInt64 = 0
  while true {
    let range = scanMultiMemReadRange(n, get, start: index)
    guard range.valid else { return nil }
    count += 1
    guard count <= 1024 else { return nil }
    if range.length != 0 && range.length - 1 > UInt64.max - range.address { return nil }
    guard range.next < n else { return nil }
    let delimiter = get(range.next)
    if delimiter == 59 {  // ;
      guard range.next + 1 == n else { return nil }
      return count
    }
    guard delimiter == 44 else { return nil }  // ,
    index = range.next + 1
  }
}

struct DebugThreadSuffix {
  let present: Bool
  let valid: Bool
  let thread: UInt64
}

/// Parse the exact LLDB suffix `;thread:<hex-id>;` beginning at `start`.
/// The suffix must end the packet. Thread zero and the all-thread spelling
/// are not register evidence: unlike `Hg`, a suffix names the one processor
/// whose frame the packet reads or writes.
func scanThreadSuffix(
  _ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64, threadCount: UInt64
) -> DebugThreadSuffix {
  if start == n { return DebugThreadSuffix(present: false, valid: true, thread: 0) }
  guard start + 10 <= n, get(start) == 59,  // ;
    get(start + 1) == 116, get(start + 2) == 104, get(start + 3) == 114,
    get(start + 4) == 101, get(start + 5) == 97, get(start + 6) == 100,
    get(start + 7) == 58  // thread:
  else { return DebugThreadSuffix(present: true, valid: false, thread: 0) }
  let thread = scanHex(n, get, start + 8)
  guard thread.valid, thread.next + 1 == n, get(thread.next) == 59,
    thread.value >= 1, thread.value <= threadCount
  else { return DebugThreadSuffix(present: true, valid: false, thread: 0) }
  return DebugThreadSuffix(present: true, valid: true, thread: thread.value)
}

/// Whether the worst-case negotiated thread-list stop reply still fits the
/// package's fixed output storage. Program counters occupy at most sixteen
/// hex digits each; the remaining 128 bytes cover signal, cause, thread and
/// all three expedited-register fields plus packet framing. A target with too
/// many processors must not negotiate a reply that would overflow halfway and
/// tear down the debug session.
func debugStopThreadListFits(_ threadCount: UInt64) -> Bool {
  guard threadCount >= 1, threadCount <= 4096 else { return false }
  var threadDigits: UInt64 = 0
  var thread: UInt64 = 1
  while thread <= threadCount {
    var digits: UInt64 = 1
    var value = thread
    while value >= 16 {
      value >>= 4
      digits += 1
    }
    threadDigits += digits
    thread += 1
  }
  let threadsBytes = 8 + threadDigits + (threadCount - 1) + 1
  let programCounterBytes = 11 + 16 * threadCount + (threadCount - 1) + 1
  return threadsBytes + programCounterBytes + 128 <= DebugOutputBuffer.capacity
}

/// The stop reply. A causeless single-processor stop keeps the compact `Sxx`
/// form unless it carries expedited registers; a thread, exact cause or
/// register field uses `Txx`. Cause fields come first, then the target's
/// frame-pointer, stack-pointer and program-counter expedited registers as
/// protocol `number:value;` fields, then the thread field. Register bytes are
/// emitted in the same target byte order as the `g` and `p` replies. A
/// register whose span the composition cannot describe is omitted rather than
/// invented; stop evidence remains available through the whole-set packets.
func replyStop(
  thread: UInt64,
  cause: DebugStopCause = .trap,
  targetArchitecture: DebugTargetArchitecture? = nil,
  registerBytes: UInt64 = 0,
  getRegisterByte: (UInt64) -> UInt8 = { _ in 0 },
  registerSpan: (UInt64) -> (offset: UInt64, bytes: UInt64)? = { _ in nil },
  listThreads: Bool = false,
  threadCount: UInt64 = 1,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  _ send: (UInt8) -> Void
) {
  let signal: UInt8 = cause == .interrupt ? 2 : 5
  let exact: Bool
  switch cause {
  case .interrupt, .trap:
    exact = false
  default:
    exact = true
  }

  var expeditedNumbers = InlineArray<3, UInt64>(repeating: 0)
  var expeditedOffsets = InlineArray<3, UInt64>(repeating: 0)
  var expeditedBytes = InlineArray<3, UInt64>(repeating: 0)
  var expeditedCount: UInt64 = 0
  if let targetArchitecture, registerBytes == targetArchitecture.registerBytes {
    var ordinal: UInt64 = 0
    while ordinal < targetArchitecture.expeditedRegisterCount {
      if let number = targetArchitecture.expeditedRegister(ordinal),
        let span = registerSpan(number),
        span.bytes != 0, span.bytes <= 64, span.offset <= registerBytes,
        span.bytes <= registerBytes - span.offset
      {
        expeditedNumbers[Int(expeditedCount)] = number
        expeditedOffsets[Int(expeditedCount)] = span.offset
        expeditedBytes[Int(expeditedCount)] = span.bytes
        expeditedCount += 1
      }
      ordinal += 1
    }
  }

  // Program-counter evidence is validated before the frame starts. If any
  // processor's PC is unavailable the whole `thread-pcs` relation is absent:
  // the protocol defines it as positional with `threads`, so a shortened or
  // reordered list would attribute one processor's execution point to another.
  let emitThreadList = listThreads && debugStopThreadListFits(threadCount)
  var everyProgramCounter = false
  if emitThreadList, let threadProgramCounter {
    everyProgramCounter = true
    var scan: UInt64 = 1
    while scan <= threadCount {
      if threadProgramCounter(scan) == nil {
        everyProgramCounter = false
        break
      }
      scan += 1
    }
  }

  let reportedThread = thread == 0 && emitThreadList && threadCount == 1 ? 1 : thread
  var out = Reply()
  send(36)
  out.byte(
    reportedThread == 0 && !exact && expeditedCount == 0 && !emitThreadList ? 83 : 84,
    send)  // S or T
  out.byte(48 + signal / 10, send)
  out.byte(48 + signal % 10, send)
  switch cause {
  case .interrupt, .trap:
    break
  case .softwareBreakpoint:
    replyAscii(&out, "swbreak:", send)
    out.byte(59, send)
  case .hardwareBreakpoint:
    replyAscii(&out, "hwbreak:", send)
    out.byte(59, send)
  case .writeWatchpoint(let address):
    replyAscii(&out, "watch:", send)
    replyHexNumber(&out, address, send)
    out.byte(59, send)
  case .readWatchpoint(let address):
    replyAscii(&out, "rwatch:", send)
    replyHexNumber(&out, address, send)
    out.byte(59, send)
  case .accessWatchpoint(let address):
    replyAscii(&out, "awatch:", send)
    replyHexNumber(&out, address, send)
    out.byte(59, send)
  }
  if emitThreadList {
    replyAscii(&out, "threads:", send)
    var listed: UInt64 = 1
    while listed <= threadCount {
      if listed != 1 { out.byte(44, send) }  // ,
      replyHexNumber(&out, listed, send)
      listed += 1
    }
    out.byte(59, send)  // ;
    if everyProgramCounter, let threadProgramCounter {
      replyAscii(&out, "thread-pcs:", send)
      listed = 1
      while listed <= threadCount {
        if listed != 1 { out.byte(44, send) }  // ,
        // Validation above proved the accessor answers for every thread.
        // The machine is stopped throughout the reply, so rereading the same
        // captured register evidence cannot observe a newer execution point.
        if let programCounter = threadProgramCounter(listed) {
          replyHexNumber(&out, programCounter, send)
        }
        listed += 1
      }
      out.byte(59, send)  // ;
    }
  }
  var ordinal: UInt64 = 0
  while ordinal < expeditedCount {
    let number = expeditedNumbers[Int(ordinal)]
    let offset = expeditedOffsets[Int(ordinal)]
    let bytes = expeditedBytes[Int(ordinal)]
    replyHexNumber(&out, number, send)
    out.byte(58, send)  // :
    var index: UInt64 = 0
    while index < bytes {
      out.hex(getRegisterByte(offset + index), send)
      index += 1
    }
    out.byte(59, send)  // ;
    ordinal += 1
  }
  if reportedThread != 0 {
    replyAscii(&out, "thread:", send)
    replyHexNumber(&out, reportedThread, send)
    out.byte(59, send)
  }
  out.finish(send)
}

/// One bounded page of the thread list: at most 256 identifiers, then `l`
/// on the request after the last. A thread is a processor, numbered from 1.
func replyThreads(_ session: inout RemoteStop, _ threadCount: UInt64, _ send: (UInt8) -> Void) {
  var out = Reply()
  send(36)
  if session.threadCursor == 0 || session.threadCursor > threadCount {
    session.threadCursor = 0
    out.byte(108, send)
    out.finish(send)
    return
  }
  out.byte(109, send)
  var listed: UInt64 = 0
  while listed < 256 && session.threadCursor <= threadCount {
    if listed != 0 { out.byte(44, send) }
    replyHexNumber(&out, session.threadCursor, send)
    session.threadCursor += 1
    listed += 1
  }
  out.finish(send)
}

// Returns .replied whenever a complete RSP reply was emitted. continue/step
// resume the stopped machine and therefore have no immediate response packet;
// their stop reply is generated by the later synchronous stop event.
public func handleDebugPacket(
  _ session: inout RemoteStop, _ n: UInt64, _ get: (UInt64) -> UInt8,
  registerBytes: UInt64,
  getRegisterByte: (UInt64) -> UInt8,
  setRegisterByte: (UInt64, UInt8) -> Bool,
  threadRegisterByte: ((UInt64, UInt64) -> UInt8?)? = nil,
  setThreadRegisterByte: ((UInt64, UInt64, UInt8) -> Bool)? = nil,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  readMemory: (UInt64) -> UInt8?,
  writeMemory: (UInt64, UInt8) -> Bool,
  memoryTagGranuleBytes: UInt64 = 0,
  memoryTagMaximum: UInt8 = 0,
  isMemoryTagged: ((UInt64) -> Bool)? = nil,
  readMemoryTag: ((UInt64) -> UInt8?)? = nil,
  writeMemoryTag: ((UInt64, UInt8) -> Bool)? = nil,
  continueAll: () -> Bool,
  stepAll: () -> Bool,
  setBreakpoint: (DebugBreakpointType, UInt64, UInt64) -> Bool = { _, _, _ in false },
  clearBreakpoint: (DebugBreakpointType, UInt64, UInt64) -> Bool = { _, _, _ in false },
  hardwareWatchpointCount: UInt64? = nil,
  targetXmlBytes: UInt64 = 0,
  targetXmlByte: (UInt64) -> UInt8? = { _ in nil },
  targetArchitecture: DebugTargetArchitecture? = nil,
  threadCount: UInt64 = 1,
  currentThread: UInt64 = 1,
  selectThread: (UInt64) -> Bool = { $0 == 1 },
  registerSpan: (UInt64) -> (offset: UInt64, bytes: UInt64)? = { _ in nil },
  selectRunThread: (UInt64) -> Bool = { _ in true },
  textOffset: UInt64? = nil,
  dataOffset: UInt64? = nil,
  reliableTransport: Bool = false,
  memoryMapRegionCount: UInt64 = 0,
  memoryMapRegion: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)? = {
    _ in nil
  },
  eraseFlash: ((UInt64, UInt64) -> Bool)? = nil,
  writeFlashByte: ((UInt64, UInt8) -> Bool)? = nil,
  send: (UInt8) -> Void
) -> DebugPacketResult {
  if n == 0 || n > 4096 { return .ignored }
  let command = get(0)
  if session.running {
    // Detach remains valid while the machine is running: it is a connection
    // operation, not machine evidence or mutation. The framed vCtrlC request
    // is the packet form of the same protocol interrupt as the bare control-C
    // byte: the transport returns the exact interruption event to the
    // composition, whose later synchronous all-CPU stop publishes the stop
    // reply. Every other racing packet is acknowledged but receives an empty
    // reply without touching a CPU.
    if command == 68 && n == 1 {  // D
      finishSimpleReply(1, send)
      return .detached
    }
    if n == 6 && packetStartsWith(n, get, "vCtrlC") {
      finishSimpleReply(1, send)
      return .interrupted
    }
    finishSimpleReply(0, send)
    return .replied
  }
  if !session.stopped { return .ignored }
  // Thread suffixes never change the debugger's selected thread. At each use
  // below, an explicit thread uses only the composition's per-thread register
  // evidence; a packet without a suffix keeps the already-selected accessors.
  if command == 63 && n == 1 {  // ?
    let reportThread = session.stopReportThread(
      currentThread: currentThread, threadCount: threadCount)
    replyStop(
      thread: threadCount > 1 ? reportThread : 0,
      cause: session.stopCause,
      targetArchitecture: reportThread == currentThread ? targetArchitecture : nil,
      registerBytes: registerBytes,
      getRegisterByte: getRegisterByte, registerSpan: registerSpan,
      listThreads: session.listThreadsInStopReply,
      threadCount: threadCount,
      threadProgramCounter: threadProgramCounter, send)
    return .replied
  }
  if n >= 10 && command == 113 && get(1) == 83 && get(2) == 117 && get(3) == 112
    && get(4) == 112 && get(5) == 111 && get(6) == 114 && get(7) == 116
    && get(8) == 101 && get(9) == 100 && (n == 10 || get(10) == 58)
  {  // qSupported, with any client capability list after ':'
    replyPacketSize(
      send, targetXml: targetXmlBytes != 0, reliableTransport: reliableTransport,
      memoryMap: debugMemoryMapXmlBytes(
        regionCount: memoryMapRegionCount, region: memoryMapRegion) != nil,
      memoryTagging: debugMemoryTaggingAvailable(
        granuleBytes: memoryTagGranuleBytes, maximumTag: memoryTagMaximum, isTagged: isMemoryTagged,
        readTag: readMemoryTag, writeTag: writeMemoryTag),
      threadSuffix: threadRegisterByte != nil && setThreadRegisterByte != nil
        && threadCount >= 1 && threadCount <= 4096,
      listThreads: debugStopThreadListFits(threadCount),
      threads: debugThreadListXmlBytes(threadCount: threadCount) != nil,
      threadsInfo: debugThreadsInfoWireBytes(threadCount: threadCount) != nil)
    return .replied
  }
  if n == 22 && packetStartsWith(n, get, "QThreadSuffixSupported") {
    // Explicit-thread register access is composition evidence. Without both
    // directions the packet remains unsupported rather than negotiating a
    // form whose write half would silently fall back to the selected thread.
    if threadRegisterByte != nil && setThreadRegisterByte != nil
      && threadCount >= 1 && threadCount <= 4096
    {
      session.threadSuffixEnabled = true
      finishSimpleReply(1, send)
    } else {
      finishSimpleReply(0, send)
    }
    return .replied
  }
  if n == 23 && packetStartsWith(n, get, "QListThreadsInStopReply") {
    // Processor numbering is fixed and bounded by the machine contract, and
    // the negotiated reply must fit fixed output storage even when every PC
    // needs sixteen hex digits. Otherwise the probe remains unsupported.
    guard debugStopThreadListFits(threadCount) else {
      finishSimpleReply(0, send)
      return .replied
    }
    session.listThreadsInStopReply = true
    finishSimpleReply(1, send)
    return .replied
  }
  if n == 26 && packetStartsWith(n, get, "qMemoryRegionInfoSupported") {
    finishSimpleReply(
      debugMemoryMapXmlBytes(regionCount: memoryMapRegionCount, region: memoryMapRegion) != nil
        ? 1 : 0,
      send)
    return .replied
  }
  if n == 9 && packetStartsWith(n, get, "qHostInfo") {
    // LLDB uses these facts to select architecture plugins before target XML
    // transfer. A composition that cannot name its target architecture has no
    // host facts worth reporting, so the probe remains unsupported.
    if let targetArchitecture {
      replyHostInfo(targetArchitecture, send)
    } else {
      finishSimpleReply(0, send)
    }
    return .replied
  }
  if n == 17 && packetStartsWith(n, get, "qGDBServerVersion") {
    replyGDBServerVersion(send)
    return .replied
  }
  if n == 12 && packetStartsWith(n, get, "qProcessInfo") {
    // LLDB asks for the debuggee's process facts on every attach. The
    // machine is the debuggee, so the answer is the same exact architecture
    // evidence as qHostInfo; a composition that cannot name its target has
    // no process facts either, and the probe remains unsupported.
    if let targetArchitecture {
      replyProcessInfo(targetArchitecture, send)
    } else {
      finishSimpleReply(0, send)
    }
    return .replied
  }
  if n == 9 && packetStartsWith(n, get, "qAttached") {
    // LLDB asks whether it attached to an existent debuggee or created one.
    // The stopped machine is never launched by the debugger: the stub's one
    // debuggee already runs wherever the machine booted it, so the answer is
    // invariantly the protocol's attached form `1`. The `qAttached:<pid>`
    // query form has no meaning on a machine with no process inventory and
    // remains unsupported rather than inventing a hosted process identifier.
    finishSimpleReply(7, send)
    return .replied
  }
  if n == 12 && packetStartsWith(n, get, "jThreadsInfo") {
    // LLDB's one-packet thread inventory. The reply is emitted only when
    // the exact escaped document for this machine's processor count fits
    // the fixed output storage; otherwise the packet is unsupported and the
    // debugger's qfThreadInfo walk remains the exact inventory path.
    if replyThreadsInfo(threadCount: threadCount, send) {
      return .replied
    }
    finishSimpleReply(0, send)
    return .replied
  }
  if n >= 20 && packetStartsWith(n, get, "jThreadExtendedInfo:") {
    // LLDB first sends the bare colon form as a capability probe and accepts
    // only OK as support evidence. The probe is connection vocabulary rather
    // than thread evidence, so it does not depend on the processor inventory.
    if n == 20 {
      finishSimpleReply(1, send)
      return .replied
    }
    // LLDB's JSON form of per-thread evidence. Additional keys are ignored
    // as documented extension input after full JSON validation; malformed JSON, a missing or
    // duplicate thread member and a number outside the machine's processor
    // thread range are exact input errors, never prefix interpretations.
    switch scanDebugThreadExtendedInfoRequest(n, get, start: 20) {
    case .malformed:
      finishSimpleReply(2, send)
    case .thread(let thread):
      guard validDebugThreadList(threadCount: threadCount), thread <= threadCount else {
        finishSimpleReply(2, send)
        return .replied
      }
      replyThreadExtendedInfo(
        session: session, thread: thread, threadCount: threadCount,
        currentThread: currentThread, send)
    }
    return .replied
  }
  if n == 15 && packetStartsWith(n, get, "vMustReplyEmpty") {
    // LLDB's empty-reply probe. The correct answer is exactly the empty
    // reply, which confirms that unsupported packets are answered rather
    // than left to time out the connection. The probe mutates nothing.
    finishSimpleReply(0, send)
    return .replied
  }
  if n >= 17 && packetStartsWith(n, get, "qIsAddressTagged:") {
    // qIsAddressTagged:<hex address>. This probe is meaningful only with
    // composition evidence that can classify the exact address; without it
    // the packet is unsupported. The reply is exactly one hexadecimal byte,
    // 00 or 01, never a word or a decimal boolean.
    guard let isMemoryTagged else {
      finishSimpleReply(0, send)
      return .replied
    }
    let address = scanHex(n, get, 17)
    guard address.valid, address.next == n else {
      finishSimpleReply(2, send)
      return .replied
    }
    var out = Reply()
    send(36)
    out.byte(48, send)
    out.byte(isMemoryTagged(address.value) ? 49 : 48, send)
    out.finish(send)
    return .replied
  }
  if n >= 9 && packetStartsWith(n, get, "qMemTags:") {
    // qMemTags:<address>,<length>:<type>. Type one is allocation-tag memory.
    // The answer is assembled before '$' so an inaccessible granule can never
    // become a torn reply or a mixed snapshot.
    guard debugMemoryTaggingAvailable(
      granuleBytes: memoryTagGranuleBytes, maximumTag: memoryTagMaximum, isTagged: isMemoryTagged,
      readTag: readMemoryTag, writeTag: writeMemoryTag)
    else {
      finishSimpleReply(0, send)
      return .replied
    }
    let address = scanHex(n, get, 9)
    guard address.valid, address.next < n, get(address.next) == 44 else {  // ,
      finishSimpleReply(2, send)
      return .replied
    }
    let length = scanHex(n, get, address.next + 1)
    guard length.valid, length.next < n, get(length.next) == 58 else {  // :
      finishSimpleReply(2, send)
      return .replied
    }
    let type = scanHex(n, get, length.next + 1)
    guard type.valid, type.next == n, type.value == debugMemoryTagTypeAllocation,
      let span = debugMemoryTagSpan(
        address: address.value, length: length.value,
        granuleBytes: memoryTagGranuleBytes),
      span.granules <= debugMemoryTagFetchLimit,
      let isMemoryTagged, let readMemoryTag
    else {
      finishSimpleReply(2, send)
      return .replied
    }
    guard debugMemoryTagSpanTagged(
      span, granuleBytes: memoryTagGranuleBytes, isTagged: isMemoryTagged)
    else {
      finishSimpleReply(2, send)
      return .replied
    }
    var tags = InlineArray<1024, UInt8>(repeating: 0)
    var index: UInt64 = 0
    while index < span.granules {
      guard let tag = readMemoryTag(span.firstGranule + index * memoryTagGranuleBytes),
        tag <= memoryTagMaximum
      else {
        finishSimpleReply(2, send)
        return .replied
      }
      tags[Int(index)] = tag
      index += 1
    }
    var out = Reply()
    send(36)
    out.byte(109, send)  // m
    index = 0
    while index < span.granules {
      out.hex(tags[Int(index)], send)
      index += 1
    }
    out.finish(send)
    return .replied
  }
  if n >= 18 && packetStartsWith(n, get, "QSaveRegisterState") {
    // LLDB's register-save extension. The reply is the nonzero save id in
    // decimal, not an OK acknowledgement. In thread-suffix mode the suffix
    // is mandatory exactly as it is for g/G/p/P; without negotiation the
    // already selected frame is the target. Saving is atomic at session
    // granularity: either every frame byte was captured into one of the
    // four fixed slots and the id is born, or no active save appears.
    var explicitThread: UInt64? = nil
    if session.threadSuffixEnabled {
      let suffix = scanThreadSuffix(n, get, start: 18, threadCount: threadCount)
      guard suffix.present, suffix.valid else {
        finishSimpleReply(2, send)
        return .replied
      }
      explicitThread = suffix.thread
    } else if n != 18 {
      finishSimpleReply(2, send)
      return .replied
    }
    guard registerBytes != 0, registerBytes <= 1024,
      explicitThread == nil || (threadRegisterByte != nil && setThreadRegisterByte != nil),
      explicitThread != nil || (currentThread >= 1 && currentThread <= threadCount)
    else {
      finishSimpleReply(2, send)
      return .replied
    }
    let thread = explicitThread ?? currentThread
    let readSaveByte: (UInt64) -> UInt8? = { offset in
      if explicitThread != nil, let threadRegisterByte {
        return threadRegisterByte(thread, offset)
      }
      return getRegisterByte(offset)
    }
    guard let id = session.saveRegisters(
      thread: thread, byteCount: registerBytes, readByte: readSaveByte)
    else {
      finishSimpleReply(
        2, send, errorDetail: "register save failed",
        errorStrings: session.errorStringsEnabled)
      return .replied
    }
    var out = Reply()
    send(36)
    replyDecimalNumber(&out, UInt64(id), send)
    out.finish(send)
    return .replied
  }
  if n >= 22 && packetStartsWith(n, get, "QRestoreRegisterState:") {
    // QRestoreRegisterState:<decimal-id>. A save is processor-owned because
    // its bytes are exact evidence of one captured frame. Restoring through
    // another processor is refused without consuming the save; consuming
    // happens only after the target accepts every byte, so an integration
    // failure cannot both partially mutate the machine and destroy the
    // evidence that would complete the restore.
    let saveID = scanDecimal32(n, get, 22)
    var explicitThread: UInt64? = nil
    if session.threadSuffixEnabled {
      guard saveID.valid else {
        finishSimpleReply(2, send)
        return .replied
      }
      let suffix = scanThreadSuffix(n, get, start: saveID.next, threadCount: threadCount)
      guard suffix.present, suffix.valid else {
        finishSimpleReply(2, send)
        return .replied
      }
      explicitThread = suffix.thread
    } else {
      guard saveID.valid, saveID.next == n else {
        finishSimpleReply(2, send)
        return .replied
      }
    }
    guard saveID.value != 0, saveID.value <= UInt64(UInt32.max),
      explicitThread == nil || (threadRegisterByte != nil && setThreadRegisterByte != nil),
      explicitThread != nil || (currentThread >= 1 && currentThread <= threadCount)
    else {
      finishSimpleReply(2, send)
      return .replied
    }
    let thread = explicitThread ?? currentThread
    let writeSaveByte: (UInt64, UInt8) -> Bool = { offset, byte in
      if explicitThread != nil, let setThreadRegisterByte {
        return setThreadRegisterByte(thread, offset, byte)
      }
      return setRegisterByte(offset, byte)
    }
    let restored = session.restoreRegisters(
      id: UInt32(saveID.value), thread: thread, writeByte: writeSaveByte)
    finishSimpleReply(
      restored ? 1 : 2, send, errorDetail: "register restore failed",
      errorStrings: session.errorStringsEnabled)
    return .replied
  }
  if n >= 17 && packetStartsWith(n, get, "qThreadExtraInfo,") {
    // qThreadExtraInfo,<thread-id>. The information is inherently about one
    // processor, so the protocol's any-thread zero and all-thread negative
    // forms are not evidence here. Positive out-of-range and malformed forms
    // are input errors rather than unknown packets.
    let thread = scanHex(n, get, 17)
    guard thread.valid, thread.next == n, thread.value >= 1, thread.value <= threadCount else {
      finishSimpleReply(2, send)
      return .replied
    }
    replyThreadExtraInfo(
      thread: thread.value,
      cause: session.stopCause(for: thread.value, threadCount: threadCount), send)
    return .replied
  }
  if n >= 6 && packetStartsWith(n, get, "qRcmd,") {
    // qRcmd,<hex-command>. This is deliberately a fixed read-only console,
    // not a shell into the stopped kernel: the four verbs below expose the
    // same composition evidence already available in packet form. Unknown
    // well-formed input is reported in output as the protocol requires;
    // malformed hexadecimal command encoding is packet damage instead.
    guard debugMonitorCommandHexValid(n, get, start: 6) else {
      finishSimpleReply(2, send)
      return .replied
    }
    var command = DebugMonitorCommand.unknown
    if debugMonitorCommandIs(n, get, start: 6, text: "help") {
      command = .help
    } else if debugMonitorCommandIs(n, get, start: 6, text: "version") {
      command = .version
    } else if debugMonitorCommandIs(n, get, start: 6, text: "threads") {
      command = .threads
    } else if debugMonitorCommandIs(n, get, start: 6, text: "stopcause") {
      command = .stopcause
    }
    replyMonitorLine(
      cause: session.stopCause,
      thread: session.stopReportThread(currentThread: currentThread, threadCount: threadCount),
      command: command, threadCount: threadCount, selectedThread: currentThread, send)
    return .replied
  }
  if n >= 22 && packetStartsWith(n, get, "qWatchpointSupportInfo") {
    // LLDB first probes the packet without its colon and then asks the exact
    // capability as `qWatchpointSupportInfo:`. The number is decimal and is
    // composition evidence: the breakpoint closures can report only whether
    // one insertion succeeded, never how many simultaneous watchpoint
    // registrations the machine owns. Without positive count evidence the
    // capability query is unsupported rather than zero being invented.
    if n == 22 {
      finishSimpleReply(1, send)
      return .replied
    }
    guard n == 23, get(22) == 58 else {  // exactly the trailing ':'
      finishSimpleReply(2, send)
      return .replied
    }
    guard let hardwareWatchpointCount else {
      finishSimpleReply(0, send)
      return .replied
    }
    var out = Reply()
    send(36)
    out.byte(110, send)  // n
    out.byte(117, send)  // u
    out.byte(109, send)  // m
    out.byte(58, send)   // :
    replyDecimalNumber(&out, hardwareWatchpointCount, send)
    out.byte(59, send)   // ;
    out.finish(send)
    return .replied
  }
  if n > 13 && packetStartsWith(n, get, "qRegisterInfo") {
    // qRegisterInfo<hex register number>. LLDB walks the zero-based numbers
    // until E45. Without positive architecture evidence there is no register
    // layout to describe, so even a well-formed probe is unsupported rather
    // than answered against a guessed architecture.
    let number = scanHex(n, get, 13)
    guard number.valid, number.next == n else {
      finishSimpleReply(2, send)
      return .replied
    }
    guard let targetArchitecture else {
      finishSimpleReply(0, send)
      return .replied
    }
    if number.value >= targetArchitecture.registerCount {
      replyRegisterInfoEnd(send)
    } else if !replyRegisterInfo(targetArchitecture, number.value, send) {
      // Every architecture case describes every register in its layout. This
      // branch is defensive consistency evidence, not a second layout.
      finishSimpleReply(0, send)
    }
    return .replied
  }
  if n >= 18 && packetStartsWith(n, get, "qMemoryRegionInfo") && get(17) == 58 {
    // qMemoryRegionInfo:<hex address>. Region evidence comes from the same
    // composition map as qXfer:memory-map:read; without one valid whole map
    // the answer is unsupported rather than a partial or contradictory guess.
    let address = scanHex(n, get, 18)
    guard address.valid, address.next == n else {
      finishSimpleReply(2, send)
      return .replied
    }
    if replyMemoryRegionInfo(
      address.value, regionCount: memoryMapRegionCount, region: memoryMapRegion, send)
    {
      return .replied
    }
    finishSimpleReply(0, send)
    return .replied
  }
  if n >= 9 && packetStartsWith(n, get, "QMemTags:") {
    // QMemTags:<address>,<length>:<type>:<hex tags>. The tag bytes are a
    // fill pattern: if there are fewer pattern bytes than touched granules
    // the pattern repeats, and excess pattern bytes after the touched
    // granules are ignored. An empty pattern is the wire operation's
    // successful no-access operation. For a nonempty pattern every digit,
    // range endpoint, tag value and tagged-memory admission check is
    // validated before the first write.
    guard debugMemoryTaggingAvailable(
      granuleBytes: memoryTagGranuleBytes, maximumTag: memoryTagMaximum, isTagged: isMemoryTagged,
      readTag: readMemoryTag, writeTag: writeMemoryTag)
    else {
      finishSimpleReply(0, send)
      return .replied
    }
    let address = scanHex(n, get, 9)
    guard address.valid, address.next < n, get(address.next) == 44 else {  // ,
      finishSimpleReply(2, send)
      return .replied
    }
    let length = scanHex(n, get, address.next + 1)
    guard length.valid, length.next < n, get(length.next) == 58 else {  // :
      finishSimpleReply(2, send)
      return .replied
    }
    let type = scanHex(n, get, length.next + 1)
    guard type.valid, type.next < n, get(type.next) == 58,
      type.value == debugMemoryTagTypeAllocation
    else {
      finishSimpleReply(2, send)
      return .replied
    }
    let data = type.next + 1
    let dataNibbles = n - data
    let patternBytes = dataNibbles / 2
    guard dataNibbles % 2 == 0 else {
      finishSimpleReply(2, send)
      return .replied
    }
    if patternBytes == 0 {
      finishSimpleReply(1, send)
      return .replied
    }
    guard let span = debugMemoryTagSpan(
      address: address.value, length: length.value,
      granuleBytes: memoryTagGranuleBytes),
      span.granules <= debugMemoryTagFetchLimit,
      let isMemoryTagged, let writeMemoryTag
    else {
      finishSimpleReply(2, send)
      return .replied
    }
    let usedPatternBytes = min(patternBytes, span.granules)
    var validate: UInt64 = 0
    var validTags = true
    while validate < patternBytes {
      guard let tag = hexByte(get(data + validate * 2), get(data + validate * 2 + 1))
      else {
        validTags = false
        break
      }
      if validate < usedPatternBytes && tag > memoryTagMaximum {
        validTags = false
        break
      }
      validate += 1
    }
    guard validTags,
      debugMemoryTagSpanTagged(
        span, granuleBytes: memoryTagGranuleBytes, isTagged: isMemoryTagged)
    else {
      finishSimpleReply(2, send)
      return .replied
    }
    var index: UInt64 = 0
    var wrote = true
    while index < span.granules {
      let patternIndex = patternBytes >= span.granules ? index : index % patternBytes
      guard let tag = hexByte(
        get(data + patternIndex * 2), get(data + patternIndex * 2 + 1))
      else { return .ignored }
      if !writeMemoryTag(span.firstGranule + index * memoryTagGranuleBytes, tag) {
        wrote = false
      }
      index += 1
    }
    finishSimpleReply(wrote ? 1 : 2, send)
    return .replied
  }
  if n == 15 && command == 81 && get(1) == 83 && get(2) == 116 && get(3) == 97
    && get(4) == 114 && get(5) == 116 && get(6) == 78 && get(7) == 111
    && get(8) == 65 && get(9) == 99 && get(10) == 107 && get(11) == 77
    && get(12) == 111 && get(13) == 100 && get(14) == 101
  {  // QStartNoAckMode
    guard reliableTransport else {
      finishSimpleReply(0, send)
      return .replied
    }
    finishSimpleReply(1, send)
    return .startedNoAcknowledge
  }
  if n > 31 && command == 113 && get(1) == 88 && get(2) == 102 && get(3) == 101
    && get(4) == 114 && get(5) == 58 && get(6) == 102 && get(7) == 101
    && get(8) == 97 && get(9) == 116 && get(10) == 117 && get(11) == 114
    && get(12) == 101 && get(13) == 115 && get(14) == 58 && get(15) == 114
    && get(16) == 101 && get(17) == 97 && get(18) == 100 && get(19) == 58
    && get(20) == 116 && get(21) == 97 && get(22) == 114 && get(23) == 103
    && get(24) == 101 && get(25) == 116 && get(26) == 46 && get(27) == 120
    && get(28) == 109 && get(29) == 108 && get(30) == 58
  {  // qXfer:features:read:target.xml:offset,length
    let offset = scanHex(n, get, 31)
    if !offset.valid || offset.next >= n || get(offset.next) != 44 {
      finishSimpleReply(0, send)
      return .replied
    }
    let length = scanHex(n, get, offset.next + 1)
    if !length.valid || length.next != n || length.value == 0 {
      finishSimpleReply(0, send)
      return .replied
    }
    if replyTargetXml(offset.value, length.value, targetXmlBytes, targetXmlByte, send) {
      return .replied
    }
    finishSimpleReply(0, send)
    return .replied
  }
  if n > 24 && command == 113 && get(1) == 88 && get(2) == 102 && get(3) == 101
    && get(4) == 114 && get(5) == 58 && get(6) == 109 && get(7) == 101
    && get(8) == 109 && get(9) == 111 && get(10) == 114 && get(11) == 121
    && get(12) == 45 && get(13) == 109 && get(14) == 97 && get(15) == 112
    && get(16) == 58 && get(17) == 114 && get(18) == 101 && get(19) == 97
    && get(20) == 100 && get(21) == 58 && get(22) == 58
  {  // qXfer:memory-map:read::offset,length, with the empty annex
    let offset = scanHex(n, get, 23)
    if !offset.valid || offset.next >= n || get(offset.next) != 44 {
      finishSimpleReply(0, send)
      return .replied
    }
    let length = scanHex(n, get, offset.next + 1)
    if !length.valid || length.next != n || length.value == 0 {
      finishSimpleReply(0, send)
      return .replied
    }
    if replyMemoryMapXml(
      offset.value, length.value,
      regionCount: memoryMapRegionCount, region: memoryMapRegion, send)
    {
      return .replied
    }
    finishSimpleReply(0, send)
    return .replied
  }
  if n > 20 && command == 113 && get(1) == 88 && get(2) == 102 && get(3) == 101
    && get(4) == 114 && get(5) == 58 && get(6) == 116 && get(7) == 104
    && get(8) == 114 && get(9) == 101 && get(10) == 97 && get(11) == 100
    && get(12) == 115 && get(13) == 58 && get(14) == 114 && get(15) == 101
    && get(16) == 97 && get(17) == 100 && get(18) == 58 && get(19) == 58
  {  // qXfer:threads:read::offset,length, with the empty annex
    let offset = scanHex(n, get, 20)
    if !offset.valid || offset.next >= n || get(offset.next) != 44 {
      finishSimpleReply(0, send)
      return .replied
    }
    let length = scanHex(n, get, offset.next + 1)
    if !length.valid || length.next != n || length.value == 0 {
      finishSimpleReply(0, send)
      return .replied
    }
    if replyThreadListXml(offset.value, length.value, threadCount: threadCount, send) {
      return .replied
    }
    finishSimpleReply(0, send)
    return .replied
  }
  if n > 18 && packetStartsWith(n, get, "qXfer:osdata:read:") {
    // qXfer:osdata:read:annex:offset,length. The empty annex is the
    // operating-system discovery inventory; unknown annex names and malformed
    // transfer fields are the qXfer unsupported empty reply, not machine
    // errors, because they say nothing about the stopped machine.
    var annexEnd: UInt64 = 18
    while annexEnd < n && get(annexEnd) != 58 { annexEnd += 1 }  // :
    guard annexEnd < n, let kind = debugOsdataKind(get, 18, annexEnd) else {
      finishSimpleReply(0, send)
      return .replied
    }
    let offset = scanHex(n, get, annexEnd + 1)
    if !offset.valid || offset.next >= n || get(offset.next) != 44 {
      finishSimpleReply(0, send)
      return .replied
    }
    let length = scanHex(n, get, offset.next + 1)
    if !length.valid || length.next != n || length.value == 0 {
      finishSimpleReply(0, send)
      return .replied
    }
    if replyOsdataXml(kind, offset.value, length.value, threadCount: threadCount, send) {
      return .replied
    }
    finishSimpleReply(0, send)
    return .replied
  }
  if n == 12 && command == 113 && (get(1) == 102 || get(1) == 115) && get(2) == 84
    && get(3) == 104 && get(4) == 114 && get(5) == 101 && get(6) == 97 && get(7) == 100
    && get(8) == 73 && get(9) == 110 && get(10) == 102 && get(11) == 111
  {  // qfThreadInfo starts the list of threads, qsThreadInfo continues it
    if get(1) == 102 { session.threadCursor = 1 }
    replyThreads(&session, threadCount, send)
    return .replied
  }
  if n == 8 && command == 113 && get(1) == 79 && get(2) == 102 && get(3) == 102
    && get(4) == 115 && get(5) == 101 && get(6) == 116 && get(7) == 115
  {  // qOffsets
    if !replyOffsets(text: textOffset, data: dataOffset, send) {
      finishSimpleReply(0, send)
    }
    return .replied
  }
  if n == 2 && command == 113 && get(1) == 67 {  // qC
    var out = Reply()
    send(36)
    out.byte(81, send)
    out.byte(67, send)
    replyHexNumber(&out, currentThread, send)
    out.finish(send)
    return .replied
  }
  if n > 15 && command == 113 && get(1) == 84 && get(2) == 104 && get(3) == 114
    && get(4) == 101 && get(5) == 97 && get(6) == 100 && get(7) == 83
    && get(8) == 116 && get(9) == 111 && get(10) == 112 && get(11) == 73
    && get(12) == 110 && get(13) == 102 && get(14) == 111
  {  // qThreadStopInfo<thread>
    let thread = scanHex(n, get, 15)
    guard thread.valid, thread.next == n, thread.value >= 1, thread.value <= threadCount else {
      finishSimpleReply(2, send)
      return .replied
    }
    // The selected-thread accessors prove expedited fields only for that
    // thread. Explicit per-thread evidence is stronger: it names the queried
    // processor directly, so stop-info answers can carry expedited registers
    // for every processor without changing the debugger's selection.
    var exactThreadRegisters = false
    if let targetArchitecture, let threadRegisterByte {
      exactThreadRegisters = true
      var ordinal: UInt64 = 0
      while ordinal < targetArchitecture.expeditedRegisterCount {
        guard let number = targetArchitecture.expeditedRegister(ordinal),
          let span = registerSpan(number), span.bytes != 0, span.bytes <= 64,
          span.offset <= registerBytes, span.bytes <= registerBytes - span.offset
        else {
          exactThreadRegisters = false
          break
        }
        var byteIndex: UInt64 = 0
        while byteIndex < span.bytes {
          if threadRegisterByte(thread.value, span.offset + byteIndex) == nil {
            exactThreadRegisters = false
            break
          }
          byteIndex += 1
        }
        if !exactThreadRegisters { break }
        ordinal += 1
      }
    }
    replyStop(
      thread: threadCount > 1 ? thread.value : 0,
      cause: session.stopCause(for: thread.value, threadCount: threadCount),
      targetArchitecture: exactThreadRegisters || thread.value == currentThread
        ? targetArchitecture : nil,
      registerBytes: registerBytes,
      getRegisterByte: { offset in
        if exactThreadRegisters, let threadRegisterByte {
          return threadRegisterByte(thread.value, offset) ?? 0
        }
        return thread.value == currentThread ? getRegisterByte(offset) : 0
      },
      registerSpan: registerSpan,
      listThreads: session.listThreadsInStopReply,
      threadCount: threadCount,
      threadProgramCounter: threadProgramCounter, send)
    return .replied
  }
  if n == 19 && packetStartsWith(n, get, "QEnableErrorStrings") {
    // LLDB explicitly permits later errors to remain plain numeric replies.
    // The flag therefore only licenses detail where a handler knows an exact
    // stable cause; it never makes a different operation succeed.
    session.errorStringsEnabled = true
    finishSimpleReply(1, send)
    return .replied
  }
  if n == 9 && command == 113 && get(1) == 65 && get(2) == 116 && get(3) == 116
    && get(4) == 97 && get(5) == 99 && get(6) == 104 && get(7) == 101
    && get(8) == 100
  {
    finishSimpleReply(7, send)
    return .replied
  }
  if command == 72 && n >= 3 && (get(1) == 103 || get(1) == 99) {  // Hg/Hc
    // A thread is a processor. Zero (any) and -1 (all) leave the register
    // selection as it is. Hc names the processor the next step runs; zero
    // or -1 leaves that to the composition (the processor that stopped the
    // machine). Continue runs the whole machine whatever Hc names.
    let run = get(1) == 99
    if get(2) == 45 {
      // The all-thread spelling is exactly -1. A minus followed by no digit,
      // another digit or trailing bytes is malformed input, not a creative
      // spelling of the same selection.
      guard n == 4 && get(3) == 49 else {
        finishSimpleReply(2, send)
        return .replied
      }
      finishSimpleReply(!run || selectRunThread(0) ? 1 : 2, send)
      return .replied
    }
    let thread = scanHex(n, get, 2)
    if !thread.valid || thread.next != n || thread.value > threadCount {
      finishSimpleReply(2, send)
      return .replied
    }
    if run {
      finishSimpleReply(selectRunThread(thread.value) ? 1 : 2, send)
      return .replied
    }
    finishSimpleReply(thread.value == 0 || selectThread(thread.value) ? 1 : 2, send)
    return .replied
  }
  if command == 84 && n >= 2 {  // T: is the thread alive
    let thread = scanHex(n, get, 1)
    let alive = thread.valid && thread.next == n && thread.value >= 1 && thread.value <= threadCount
    finishSimpleReply(alive ? 1 : 2, send)
    return .replied
  }
  if command == 112 && n >= 2 {  // p: one register of one stopped thread
    let number = scanHex(n, get, 1)
    var explicitThread: UInt64? = nil
    if session.threadSuffixEnabled {
      guard number.valid else {
        finishSimpleReply(0, send)
        return .replied
      }
      let suffix = scanThreadSuffix(n, get, start: number.next, threadCount: threadCount)
      guard suffix.present, suffix.valid else {
        finishSimpleReply(2, send)
        return .replied
      }
      explicitThread = suffix.thread
    } else {
      guard number.valid, number.next == n else {
        finishSimpleReply(0, send)
        return .replied
      }
    }
    guard let span = registerSpan(number.value),
      span.bytes != 0, span.bytes <= 64, span.offset <= registerBytes,
      span.bytes <= registerBytes - span.offset
    else {
      // No register description: the debugger reads the whole set with g.
      finishSimpleReply(0, send)
      return .replied
    }
    if explicitThread != nil && threadRegisterByte == nil {
      finishSimpleReply(2, send)
      return .replied
    }
    if let explicitThread, let threadRegisterByte {
      var validate: UInt64 = 0
      while validate < span.bytes {
        guard threadRegisterByte(explicitThread, span.offset + validate) != nil else {
          finishSimpleReply(2, send)
          return .replied
        }
        validate += 1
      }
    }
    var out = Reply()
    send(36)
    var index: UInt64 = 0
    while index < span.bytes {
      if let explicitThread, let threadRegisterByte {
        out.hex(threadRegisterByte(explicitThread, span.offset + index) ?? 0, send)
      } else {
        out.hex(getRegisterByte(span.offset + index), send)
      }
      index += 1
    }
    out.finish(send)
    return .replied
  }
  if command == 80 && n >= 4 {  // P: write one register of one stopped thread
    let number = scanHex(n, get, 1)
    guard number.valid, number.next < n, get(number.next) == 61,
      let span = registerSpan(number.value),
      span.bytes != 0, span.bytes <= 64, span.offset <= registerBytes,
      span.bytes <= registerBytes - span.offset
    else {
      finishSimpleReply(0, send)
      return .replied
    }
    let data = number.next + 1
    let dataEnd = data + span.bytes * 2
    var explicitThread: UInt64? = nil
    if session.threadSuffixEnabled {
      guard dataEnd <= n else {
        finishSimpleReply(2, send)
        return .replied
      }
      let suffix = scanThreadSuffix(n, get, start: dataEnd, threadCount: threadCount)
      guard suffix.present, suffix.valid else {
        finishSimpleReply(2, send)
        return .replied
      }
      explicitThread = suffix.thread
    } else if n != dataEnd {
      finishSimpleReply(2, send)
      return .replied
    }
    if explicitThread != nil && setThreadRegisterByte == nil {
      finishSimpleReply(2, send)
      return .replied
    }
    // Every digit is checked before the first byte is written.
    var index: UInt64 = 0
    var valid = true
    while index < span.bytes {
      if hexByte(get(data + index * 2), get(data + index * 2 + 1)) == nil { valid = false }
      index += 1
    }
    if !valid {
      finishSimpleReply(2, send)
      return .replied
    }
    index = 0
    var wrote = true
    while index < span.bytes {
      guard let byte = hexByte(get(data + index * 2), get(data + index * 2 + 1)) else {
        return .ignored
      }
      if let explicitThread, let setThreadRegisterByte {
        if !setThreadRegisterByte(explicitThread, span.offset + index, byte) { wrote = false }
      } else if !setRegisterByte(span.offset + index, byte) {
        wrote = false
      }
      index += 1
    }
    finishSimpleReply(wrote ? 1 : 2, send)
    return .replied
  }
  if command == 103 && (n == 1 || session.threadSuffixEnabled) {  // g
    var explicitThread: UInt64? = nil
    if session.threadSuffixEnabled {
      let suffix = scanThreadSuffix(n, get, start: 1, threadCount: threadCount)
      guard suffix.present, suffix.valid else {
        finishSimpleReply(2, send)
        return .replied
      }
      explicitThread = suffix.thread
    }
    if registerBytes == 0 || registerBytes > 1024 {
      finishSimpleReply(2, send)
      return .replied
    }
    if explicitThread != nil && threadRegisterByte == nil {
      finishSimpleReply(2, send)
      return .replied
    }
    if let explicitThread, let threadRegisterByte {
      var validate: UInt64 = 0
      while validate < registerBytes {
        guard threadRegisterByte(explicitThread, validate) != nil else {
          finishSimpleReply(2, send)
          return .replied
        }
        validate += 1
      }
    }
    var out = Reply()
    send(36)
    var index: UInt64 = 0
    while index < registerBytes {
      if let explicitThread, let threadRegisterByte {
        out.hex(threadRegisterByte(explicitThread, index) ?? 0, send)
      } else {
        out.hex(getRegisterByte(index), send)
      }
      index += 1
    }
    out.finish(send)
    return .replied
  }
  if command == 71 {  // G
    if registerBytes == 0 || registerBytes > 1024 {
      finishSimpleReply(2, send)
      return .replied
    }
    let dataEnd = 1 + registerBytes * 2
    var explicitThread: UInt64? = nil
    if session.threadSuffixEnabled {
      guard dataEnd <= n else {
        finishSimpleReply(2, send)
        return .replied
      }
      let suffix = scanThreadSuffix(n, get, start: dataEnd, threadCount: threadCount)
      guard suffix.present, suffix.valid else {
        finishSimpleReply(2, send)
        return .replied
      }
      explicitThread = suffix.thread
    } else if n != dataEnd {
      finishSimpleReply(2, send)
      return .replied
    }
    if explicitThread != nil && setThreadRegisterByte == nil {
      finishSimpleReply(2, send)
      return .replied
    }
    var index: UInt64 = 0
    var valid = true
    while index < registerBytes {
      if hexByte(get(1 + index * 2), get(2 + index * 2)) == nil { valid = false }
      index += 1
    }
    if !valid {
      finishSimpleReply(2, send)
      return .replied
    }
    index = 0
    var wrote = true
    while index < registerBytes {
      guard let byte = hexByte(get(1 + index * 2), get(2 + index * 2)) else { return .ignored }
      if let explicitThread, let setThreadRegisterByte {
        if !setThreadRegisterByte(explicitThread, index, byte) { wrote = false }
      } else if !setRegisterByte(index, byte) {
        wrote = false
      }
      index += 1
    }
    finishSimpleReply(wrote ? 1 : 2, send)
    return .replied
  }
  if n >= 17 && packetStartsWith(n, get, "qSearch:memory:") {
    // qSearch:memory:address;length;pattern. The pattern is binary data after
    // PacketReader's unescaping, so bytes such as zero, '#' and '}' compare as
    // themselves rather than as hexadecimal text or wire punctuation.
    let address = scanHex(n, get, 15)
    guard address.valid, address.next < n, get(address.next) == 59 else {  // ;
      finishSimpleReply(
        2, send, errorDetail: "malformed memory search packet",
        errorStrings: session.errorStringsEnabled)
      return .replied
    }
    let length = scanHex(n, get, address.next + 1)
    guard length.valid, length.next < n, get(length.next) == 59,  // ;
      length.next + 1 < n,
      length.value == 0
        || length.value - 1 <= 0xffff_ffff_ffff_ffff - address.value
    else {
      finishSimpleReply(
        2, send, errorDetail: "malformed memory search packet",
        errorStrings: session.errorStringsEnabled)
      return .replied
    }
    let patternStart = length.next + 1
    switch debugMemorySearch(
      address: address.value, length: length.value, patternBytes: n - patternStart,
      patternByte: { get(patternStart + $0) }, readMemory: readMemory)
    {
    case .notFound:
      var out = Reply()
      send(36)
      out.byte(48, send)  // 0
      out.finish(send)
    case .found(let found):
      var out = Reply()
      send(36)
      out.byte(49, send)  // 1
      out.byte(44, send)  // ,
      replyHexNumber(&out, found, send)
      out.finish(send)
    case .inaccessible:
      finishSimpleReply(
        2, send, errorDetail: "memory read failed",
        errorStrings: session.errorStringsEnabled)
    }
    return .replied
  }
  if n >= 5 && packetStartsWith(n, get, "qCRC:") {  // qCRC:address,length
    let address = scanHex(n, get, 5)
    if !address.valid || address.next >= n || get(address.next) != 44 {
      finishSimpleReply(2, send)
      return .replied
    }
    let length = scanHex(n, get, address.next + 1)
    if !length.valid || length.next != n {
      finishSimpleReply(2, send)
      return .replied
    }
    guard let crc = debugMemoryCRC32(
      address: address.value, length: length.value, readMemory: readMemory)
    else {
      finishSimpleReply(
        2, send, errorDetail: "memory read failed",
        errorStrings: session.errorStringsEnabled)
      return .replied
    }
    var out = Reply()
    send(36)
    out.byte(67, send)  // C
    replyHexNumber(&out, UInt64(crc), send)
    out.finish(send)
    return .replied
  }
  if command == 88 {  // X: binary memory write, already unescaped by PacketReader
    let address = scanHex(n, get, 1)
    if !address.valid || address.next >= n || get(address.next) != 44 {  // ,
      finishSimpleReply(2, send)
      return .replied
    }
    let length = scanHex(n, get, address.next + 1)
    if !length.valid || length.value == 0 || length.value > 1024
      || length.value - 1 > 0xffff_ffff_ffff_ffff - address.value
      || length.next >= n || get(length.next) != 58  // :
      || n != length.next + 1 + length.value
    {
      finishSimpleReply(
        2, send, errorDetail: "malformed memory write packet",
        errorStrings: session.errorStringsEnabled)
      return .replied
    }
    let data = length.next + 1
    if debugMemoryMapForbidsPatch(
      regionCount: memoryMapRegionCount, region: memoryMapRegion,
      address: address.value, length: length.value)
    {
      // The composition's own memory-map evidence already proves some byte
      // of this range cannot be patched; refusing here changes no byte of
      // the machine, where writing until the first failure would leave a
      // mutated prefix behind an error reply.
      finishSimpleReply(
        2, send, errorDetail: "memory is not writable",
        errorStrings: session.errorStringsEnabled)
      return .replied
    }
    var offset: UInt64 = 0
    var wrote = true
    while offset < length.value {
      if !writeMemory(address.value + offset, get(data + offset)) { wrote = false }
      offset += 1
    }
    finishSimpleReply(
      wrote ? 1 : 2, send, errorDetail: "memory write failed",
      errorStrings: session.errorStringsEnabled)
    return .replied
  }
  if n >= 20 && packetStartsWith(n, get, "MultiMemRead:ranges:") {
    // MultiMemRead:ranges:address,length,...; — LLDB's batched memory-read
    // form. Unlike `m`, an inaccessible byte truncates only its own range at
    // a prefix and later ranges remain independent evidence. The complete
    // wire list is validated before the first access, then every byte is
    // snapshotted before `$`: the emitted length vector and binary payload
    // describe one stopped-machine state, never memory reread after framing.
    // The 1,024-byte total is the same fixed response snapshot discipline as
    // `m` and `x`; a longer request is the partial prefix the extension
    // explicitly permits, while ranges after the exhausted byte budget receive
    // length zero without speculative memory access.
    guard let rangeCount = scanMultiMemReadRangeCount(n, get, start: 20) else {
      finishSimpleReply(2, send)
      return .replied
    }
    var lengths = InlineArray<1024, UInt16>(repeating: 0)
    var snapshot = InlineArray<1024, UInt8>(repeating: 0)
    var index: UInt64 = 20
    var rangeIndex: UInt64 = 0
    var snapshotBytes: UInt64 = 0
    while rangeIndex < rangeCount {
      let range = scanMultiMemReadRange(n, get, start: index)
      // Validation above has already proved the whole list's shape. A range
      // that no longer parses is unreachable while packet storage is exact;
      // failing closed here keeps that invariant explicit without emitting a
      // partial response.
      guard range.valid else {
        finishSimpleReply(2, send)
        return .replied
      }
      let remaining = 1024 - snapshotBytes
      let offered = range.length < remaining ? range.length : remaining
      var read: UInt64 = 0
      while read < offered {
        guard let byte = readMemory(range.address + read) else { break }
        snapshot[Int(snapshotBytes + read)] = byte
        read += 1
      }
      lengths[Int(rangeIndex)] = UInt16(read)
      snapshotBytes += read
      index = range.next + 1
      rangeIndex += 1
    }

    var out = Reply()
    send(36)
    rangeIndex = 0
    while rangeIndex < rangeCount {
      if rangeIndex != 0 { out.byte(44, send) }  // ,
      replyHexNumber(&out, UInt64(lengths[Int(rangeIndex)]), send)
      rangeIndex += 1
    }
    out.byte(59, send)  // ;
    index = 0
    while index < snapshotBytes {
      replyEscapedByte(&out, snapshot[Int(index)], send)
      index += 1
    }
    out.finish(send)
    return .replied
  }
  if command == 109 || command == 77 || command == 120 {  // m, M or x
    let address = scanHex(n, get, 1)
    if !address.valid || address.next >= n || get(address.next) != 44 {  // ,
      finishSimpleReply(2, send)
      return .replied
    }
    let length = scanHex(n, get, address.next + 1)
    if !length.valid || length.value == 0 || length.value > 1024
      || length.value - 1 > 0xffff_ffff_ffff_ffff - address.value
    {
      finishSimpleReply(2, send)
      return .replied
    }
    if command == 109 || command == 120 {
      if length.next != n {
        finishSimpleReply(2, send)
        return .replied
      }
      // Snapshot the complete range before emitting '$'. A translation-backed
      // memory accessor may fail or change between reads; rereading after the
      // frame starts would otherwise make a torn packet or mixed snapshot.
      var chunk = InlineArray<1024, UInt8>(repeating: 0)
      var offset: UInt64 = 0
      while offset < length.value {
        guard let byte = readMemory(address.value + offset) else {
          finishSimpleReply(
            2, send, errorDetail: "memory read failed",
            errorStrings: session.errorStringsEnabled)
          return .replied
        }
        chunk[Int(offset)] = byte
        offset += 1
      }
      var out = Reply()
      send(36)
      offset = 0
      if command == 120 {
        // The binary read carries each memory byte once, with the protocol's
        // own output escape in place of the hexadecimal doubling of 'm'. The
        // wire content is otherwise exactly the read the hex form performs.
        while offset < length.value {
          replyEscapedByte(&out, chunk[Int(offset)], send)
          offset += 1
        }
      } else {
        while offset < length.value {
          out.hex(chunk[Int(offset)], send)
          offset += 1
        }
      }
      out.finish(send)
      return .replied
    }
    if length.next >= n || get(length.next) != 58 || n != length.next + 1 + length.value * 2 {  // :
      finishSimpleReply(2, send)
      return .replied
    }
    let data = length.next + 1
    if debugMemoryMapForbidsPatch(
      regionCount: memoryMapRegionCount, region: memoryMapRegion,
      address: address.value, length: length.value)
    {
      finishSimpleReply(
        2, send, errorDetail: "memory is not writable",
        errorStrings: session.errorStringsEnabled)
      return .replied
    }
    var offset: UInt64 = 0
    var valid = true
    while offset < length.value {
      if hexByte(get(data + offset * 2), get(data + offset * 2 + 1)) == nil { valid = false }
      offset += 1
    }
    if !valid {
      finishSimpleReply(2, send)
      return .replied
    }
    offset = 0
    var wrote = true
    while offset < length.value {
      guard let byte = hexByte(get(data + offset * 2), get(data + offset * 2 + 1)) else {
        return .ignored
      }
      if !writeMemory(address.value + offset, byte) { wrote = false }
      offset += 1
    }
    finishSimpleReply(
      wrote ? 1 : 2, send, errorDetail: "memory write failed",
      errorStrings: session.errorStringsEnabled)
    return .replied
  }
  if n > 17 && packetStartsWith(n, get, "jMultiBreakpoint:") {
    // LLDB's batched breakpoint mutation. The whole JSON envelope is proved
    // before the first register or memory operation; after that proof each
    // request remains independent, so one failed request neither stops nor
    // rolls back the sequence the debugger asked for.
    replyMultiBreakpoint(
      n, get, start: 17,
      targetArchitecture: targetArchitecture,
      memoryMapRegionCount: memoryMapRegionCount,
      memoryMapRegion: memoryMapRegion,
      setBreakpoint: setBreakpoint, clearBreakpoint: clearBreakpoint,
      send: send)
    return .replied
  }
  if command == 90 || command == 122 {  // Z or z
    // z<type>,<address>,<kind>. The type digit is decimal by protocol, while
    // address and kind follow the RSP hexadecimal-number convention. The
    // architecture composition owns the meaning and support of kind (the
    // software-breakpoint encoding or watchpoint length) and applies one
    // operation atomically while every CPU is stopped.
    if n < 6 || get(1) < 48 || get(1) > 52 || get(2) != 44 {  // 0...4, comma
      finishSimpleReply(0, send)
      return .replied
    }
    guard let type = DebugBreakpointType(rawValue: get(1) - 48) else {
      finishSimpleReply(0, send)
      return .replied
    }
    let address = scanHex(n, get, 3)
    if !address.valid || address.next >= n || get(address.next) != 44 {
      finishSimpleReply(2, send)
      return .replied
    }
    let kind = scanHex(n, get, address.next + 1)
    if !kind.valid || kind.next != n || kind.value == 0 {
      finishSimpleReply(2, send)
      return .replied
    }
    let changed = performDebugBreakpointOperation(
      insert: command == 90, type: type, address: address.value, kind: kind.value,
      targetArchitecture: targetArchitecture,
      memoryMapRegionCount: memoryMapRegionCount,
      memoryMapRegion: memoryMapRegion,
      setBreakpoint: setBreakpoint, clearBreakpoint: clearBreakpoint)
    finishSimpleReply(
      changed ? 1 : 2, send, errorDetail: "breakpoint operation failed",
      errorStrings: session.errorStringsEnabled)
    return .replied
  }
  if command == 118 && n >= 7 && packetStartsWith(n, get, "vFlash") {
    // The flash commands are one feature: erase and write are meaningless
    // without each other, because flash memory can be programmed only in
    // erased blocks. The feature exists exactly when the composition
    // supplies both accessors; a partial composition is no flash evidence,
    // and the packets remain the protocol's unsupported empty reply.
    // Range evidence is the composition memory map's: erasing or
    // reprogramming blocks a byte write cannot undo runs only where the
    // map itself proves every byte of the range is flash.
    let flashAvailable = eraseFlash != nil && writeFlashByte != nil
    if n == 10 && packetStartsWith(n, get, "vFlashDone") {
      // Every write this stub accepts completes synchronously before its
      // reply, so the batch terminator has no deferred work to flush. Its
      // answer is exact whenever the feature exists.
      finishSimpleReply(flashAvailable ? 1 : 0, send)
      return .replied
    }
    if n > 12 && packetStartsWith(n, get, "vFlashErase:") {
      guard flashAvailable, let eraseFlash else {
        finishSimpleReply(0, send)
        return .replied
      }
      let address = scanHex(n, get, 12)
      guard address.valid, address.next < n, get(address.next) == 44 else {  // ,
        finishSimpleReply(2, send)
        return .replied
      }
      let length = scanHex(n, get, address.next + 1)
      guard length.valid, length.next == n else {
        finishSimpleReply(2, send)
        return .replied
      }
      guard debugMemoryMapContainsOnlyFlash(
        regionCount: memoryMapRegionCount, region: memoryMapRegion,
        address: address.value, length: length.value)
      else {
        // A wrapping, empty or non-flash range changes no byte of the
        // machine: block erasure where the map names ram, rom or a hole is
        // not the operation the debugger's memory-map reading negotiated.
        finishSimpleReply(
          2, send, errorDetail: "memory is not writable",
          errorStrings: session.errorStringsEnabled)
        return .replied
      }
      let erased = eraseFlash(address.value, length.value)
      finishSimpleReply(
        erased ? 1 : 2, send, errorDetail: "flash erase failed",
        errorStrings: session.errorStringsEnabled)
      return .replied
    }
    if n > 11 && packetStartsWith(n, get, "vFlashWrite:") {
      guard flashAvailable, let writeFlashByte else {
        finishSimpleReply(0, send)
        return .replied
      }
      let address = scanHex(n, get, 12)
      guard address.valid, address.next < n, get(address.next) == 58 else {  // :
        finishSimpleReply(2, send)
        return .replied
      }
      let data = address.next + 1
      let dataBytes = n - data
      if dataBytes == 0 {
        // Programming zero bytes is the wire operation's successful
        // no-access form, exactly as the empty fill pattern of QMemTags.
        finishSimpleReply(1, send)
        return .replied
      }
      guard debugMemoryMapContainsOnlyFlash(
        regionCount: memoryMapRegionCount, region: memoryMapRegion,
        address: address.value, length: dataBytes)
      else {
        finishSimpleReply(
          2, send, errorDetail: "memory is not writable",
          errorStrings: session.errorStringsEnabled)
        return .replied
      }
      // Every byte programs ascending while the machine is stopped. A byte
      // the machine refuses cannot be rolled back — flash has no
      // transactionality — so a failure answer after a written prefix is
      // exact machine evidence rather than damage to hide.
      var offset: UInt64 = 0
      var wrote = true
      while offset < dataBytes {
        if !writeFlashByte(address.value + offset, get(data + offset)) { wrote = false }
        offset += 1
      }
      finishSimpleReply(
        wrote ? 1 : 2, send, errorDetail: "flash write failed",
        errorStrings: session.errorStringsEnabled)
      return .replied
    }
    finishSimpleReply(0, send)
    return .replied
  }
  if command == 118 && n >= 5 && get(1) == 67 && get(2) == 111 && get(3) == 110
    && get(4) == 116
  {  // vCont
    if n == 6 && get(5) == 63 {  // vCont?
      let reply: InlineArray<11, UInt8> = [
        118, 67, 111, 110, 116, 59, 99, 59, 115, 59, 114,
      ]
      var out = Reply()
      send(36)
      for i in 0..<11 { out.byte(reply[i], send) }
      out.finish(send)
      return .replied
    }
    // The stub is an all-stop kernel debugger. A continue action with no
    // thread or the all-thread designator is the whole machine's
    // transition, which this transport can perform exactly.
    // A step can name one positive processor, or zero to let the composition
    // choose. Stepping every processor, continuing only one processor while
    // the rest remain stopped, and action lists would promise independent
    // processor control this transport does not have, so those forms are
    // unsupported rather than approximated.
    guard n >= 7, get(5) == 59 else {
      finishSimpleReply(0, send)
      return .replied
    }
    let action = get(6)
    var cursor: UInt64 = 7
    if action == 114 {  // r start,end
      // The protocol explicitly permits a degenerate range-step
      // implementation that performs one instruction step and reports the
      // stop even when the program counter remains inside the range. That is
      // exactly the architecture step operation this transport already owns,
      // so the range bounds are validated as packet evidence and the operation
      // then takes the single-step path.
      let rangeStart = scanHex(n, get, 7)
      guard rangeStart.valid, rangeStart.next < n, get(rangeStart.next) == 44 else {  // ,
        finishSimpleReply(2, send)
        return .replied
      }
      let rangeEnd = scanHex(n, get, rangeStart.next + 1)
      guard rangeEnd.valid, rangeEnd.value >= rangeStart.value else {
        finishSimpleReply(2, send)
        return .replied
      }
      cursor = rangeEnd.next
    }
    var thread: UInt64 = 0
    var threadSpecified = false
    var allThreads = false
    if cursor < n {
      // A second action begins with ';'. Independent per-thread action lists
      // are outside the exact all-stop machine transition rather than input
      // damage, so they remain unsupported. Any other non-colon trailing
      // punctuation is likewise not one exact action form.
      guard get(cursor) == 58 else {  // :
        finishSimpleReply(0, send)
        return .replied
      }
      threadSpecified = true
      let threadStart = cursor + 1
      guard threadStart < n else {
        finishSimpleReply(2, send)
        return .replied
      }
      if get(threadStart) == 45 {
        if threadStart + 2 < n, get(threadStart + 1) == 49, get(threadStart + 2) == 59 {
          finishSimpleReply(0, send)
          return .replied
        }
        guard threadStart + 2 == n, get(threadStart + 1) == 49 else {
          finishSimpleReply(2, send)
          return .replied
        }
        allThreads = true
      } else {
        let scanned = scanHex(n, get, threadStart)
        if scanned.valid, scanned.next < n, get(scanned.next) == 59 {
          finishSimpleReply(0, send)
          return .replied
        }
        guard scanned.valid, scanned.next == n, scanned.value <= threadCount else {
          finishSimpleReply(2, send)
          return .replied
        }
        thread = scanned.value
      }
    }
    if action == 99 {
      // Continuing one positive or any one thread while others remain
      // stopped is not a transition an all-stop kernel composition can make.
      // The only exact continue forms necessarily run the whole machine.
      // Zero is any one thread, not every thread, so it cannot be the
      // whole-machine continue this transport performs.
      guard !threadSpecified || allThreads else {
        finishSimpleReply(0, send)
        return .replied
      }
      if continueAll() {
        session.noteResumed()
        return .resumed
      }
      finishSimpleReply(2, send)
      return .replied
    }
    if action == 115 || action == 114 {
      // The all-thread form would require simultaneous single stepping of
      // independent processors; the board's exact evidence is one stepped
      // processor at a time. A bare step or range step is that same
      // all-thread action under vCont, not the composition-chosen legacy `s`
      // shorthand.
      guard threadSpecified, !allThreads else {
        finishSimpleReply(0, send)
        return .replied
      }
      guard selectRunThread(thread) else {
        finishSimpleReply(2, send)
        return .replied
      }
      if stepAll() {
        session.noteResumed()
        return .stepped
      }
      finishSimpleReply(2, send)
      return .replied
    }
    finishSimpleReply(0, send)
    return .replied
  }
  if command == 99 || command == 115 {  // c [addr] or s [addr]
    // The legacy forms may carry the exact hexadecimal address at which the
    // machine resumes or steps. Writing that address is part of the command,
    // not a separate debugger guess: malformed input, an undescribed program
    // counter or a refused frame write receives an error and does not run.
    if n != 1 {
      let address = scanHex(n, get, 1)
      guard address.valid, address.next == n,
        writeDebugProgramCounter(
          address.value, registerBytes: registerBytes, setRegisterByte: setRegisterByte,
          registerSpan: registerSpan, targetArchitecture: targetArchitecture)
      else {
        finishSimpleReply(2, send)
        return .replied
      }
    }
    if command == 99 {
      if continueAll() {
        session.noteResumed()
        return .resumed
      }
    } else {
      if stepAll() {
        session.noteResumed()
        return .stepped
      }
    }
    finishSimpleReply(2, send)
    return .replied
  }
  if command == 68 && n == 1 {  // D
    finishSimpleReply(1, send)
    return .detached
  }
  finishSimpleReply(0, send)
  return .replied
}
