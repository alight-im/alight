// Read-only monitor and thread-attribute discovery for the GDB remote
// protocol. The monitor is not a general command interpreter: every command
// is one exact fixed spelling over evidence the stopped-machine composition
// already supplies to the protocol.

/// Emit a decimal digit stream as the hexadecimal byte spelling required by
/// `qRcmd` and `qThreadExtraInfo` replies. The value itself is decimal human
/// evidence; the wire encoding is hex.
func replyHexEncodedDecimal(_ out: inout Reply, _ value: UInt64, _ send: (UInt8) -> Void) {
  var divisor: UInt64 = 10_000_000_000_000_000_000
  var started = false
  while true {
    let decimalDigit = value / divisor % 10
    if decimalDigit != 0 || started || divisor == 1 {
      out.hex(48 + UInt8(decimalDigit), send)
      started = true
    }
    if divisor == 1 { break }
    divisor /= 10
  }
}

/// Emit a lowercase hexadecimal digit stream as hex-encoded ASCII bytes.
func replyHexEncodedHex(_ out: inout Reply, _ value: UInt64, _ send: (UInt8) -> Void) {
  var shift: UInt64 = 60
  var started = false
  while true {
    let nibble = value >> shift & 15
    if nibble != 0 || started || shift == 0 {
      out.hex(digit(nibble), send)
      started = true
    }
    if shift == 0 { break }
    shift -= 4
  }
}

/// Whether the decoded monitor command is exactly `text`. The packet carries
/// the command hex-encoded; validation of every digit happens before this
/// comparison, so a nil pair here is only defensive evidence damage.
func debugMonitorCommandIs(
  _ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64, text: StaticString
) -> Bool {
  guard n >= start, (n - start) % 2 == 0,
    (n - start) / 2 == UInt64(text.utf8CodeUnitCount)
  else { return false }
  var index = 0
  while index < text.utf8CodeUnitCount {
    guard let byte = hexByte(get(start + UInt64(index * 2)), get(start + UInt64(index * 2 + 1))),
      byte == text.utf8Start[index]
    else { return false }
    index += 1
  }
  return true
}

/// Validate the whole hex-encoded monitor command before interpreting any of
/// it. A damaged encoding is packet damage (`E01`), not an unknown command.
func debugMonitorCommandHexValid(_ n: UInt64, _ get: (UInt64) -> UInt8, start: UInt64) -> Bool {
  guard n > start, (n - start) % 2 == 0 else { return false }
  var index = start
  while index < n {
    if hexByte(get(index), get(index + 1)) == nil { return false }
    index += 2
  }
  return true
}

enum DebugMonitorCommand: UInt8 {
  case help, version, threads, stopcause, unknown
}

/// Emit one monitor reply line as the protocol's hex-encoded ASCII output.
/// Every line ends in `\n`, making the output unambiguous when pasted beside
/// other monitor invocations while remaining small enough for one packet.
func replyMonitorLine(
  cause: DebugStopCause,
  thread: UInt64,
  command: DebugMonitorCommand,
  threadCount: UInt64,
  selectedThread: UInt64,
  _ send: (UInt8) -> Void
) {
  var out = Reply()
  send(36)
  switch command {
  case .help:
    replyAsciiAsHex(&out, "commands:help,version,threads,stopcause\n", send)
  case .version:
    replyAsciiAsHex(&out, "tarwin-debug-image 26.11.1\n", send)
  case .threads:
    replyAsciiAsHex(&out, "processors:", send)
    replyHexEncodedDecimal(&out, threadCount, send)
    replyAsciiAsHex(&out, ";selected:", send)
    replyHexEncodedHex(&out, selectedThread, send)
    replyAsciiAsHex(&out, ";state:stopped\n", send)
  case .stopcause:
    replyAsciiAsHex(&out, "cause:", send)
    switch cause {
    case .interrupt:
      replyAsciiAsHex(&out, "interrupt", send)
    case .trap:
      replyAsciiAsHex(&out, "trap", send)
    case .softwareBreakpoint:
      replyAsciiAsHex(&out, "swbreak", send)
    case .hardwareBreakpoint:
      replyAsciiAsHex(&out, "hwbreak", send)
    case .writeWatchpoint:
      replyAsciiAsHex(&out, "watch", send)
    case .readWatchpoint:
      replyAsciiAsHex(&out, "rwatch", send)
    case .accessWatchpoint:
      replyAsciiAsHex(&out, "awatch", send)
    }
    if thread != 0 {
      replyAsciiAsHex(&out, ";thread:", send)
      replyHexEncodedHex(&out, thread, send)
    }
    switch cause {
    case .writeWatchpoint(let address), .readWatchpoint(let address),
      .accessWatchpoint(let address):
      replyAsciiAsHex(&out, ";address:", send)
      replyHexEncodedHex(&out, address, send)
    default:
      break
    }
    replyAsciiAsHex(&out, ";\n", send)
  case .unknown:
    replyAsciiAsHex(&out, "unknown command\n", send)
  }
  out.finish(send)
}

/// Answer the target's printable per-thread attribute string. Tarwin's debug
/// threads are processors, so the exact interesting attributes are processor
/// identity and the stop-cause evidence attributable to that processor. A
/// watchpoint address is exact machine evidence and therefore appears in the
/// printable form; absent cause ownership is never replaced by a guess.
func replyThreadExtraInfo(
  thread: UInt64,
  cause: DebugStopCause,
  _ send: (UInt8) -> Void
) {
  var out = Reply()
  send(36)
  replyAsciiAsHex(&out, "processor ", send)
  replyHexEncodedDecimal(&out, thread, send)
  replyAsciiAsHex(&out, " stopped: ", send)
  switch cause {
  case .interrupt:
    replyAsciiAsHex(&out, "interrupt", send)
  case .trap:
    replyAsciiAsHex(&out, "debug halt", send)
  case .softwareBreakpoint:
    replyAsciiAsHex(&out, "software breakpoint", send)
  case .hardwareBreakpoint:
    replyAsciiAsHex(&out, "hardware breakpoint", send)
  case .writeWatchpoint(let address):
    replyAsciiAsHex(&out, "write watchpoint at 0x", send)
    replyHexEncodedHex(&out, address, send)
  case .readWatchpoint(let address):
    replyAsciiAsHex(&out, "read watchpoint at 0x", send)
    replyHexEncodedHex(&out, address, send)
  case .accessWatchpoint(let address):
    replyAsciiAsHex(&out, "access watchpoint at 0x", send)
    replyHexEncodedHex(&out, address, send)
  }
  out.finish(send)
}
