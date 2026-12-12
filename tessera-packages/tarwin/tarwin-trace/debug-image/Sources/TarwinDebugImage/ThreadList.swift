// §28.5 thread-list transfer for the remote stub. The GDB remote protocol's
// `qXfer:threads:read` document is an XML form of the same processor-thread
// evidence carried by `qfThreadInfo`/`qsThreadInfo`: positive hexadecimal
// thread identifiers in ascending order. Optional names, descriptions,
// handles and core attributes are absent because the stopped machine has no
// separate task or last-core object beyond the processor identity itself.
// The canonical document omits insignificant whitespace, so every byte is one
// exact function of the machine-valid processor count.

/// Whether the processor count can be represented as the machine's exact
/// thread list. This is the same bound as explicit-thread register evidence:
/// zero is no current thread and anything above 4,096 is outside the machine
/// contract rather than a merely large list.
func validDebugThreadList(threadCount: UInt64) -> Bool {
  threadCount >= 1 && threadCount <= 4096
}

/// Canonical lowercase hexadecimal without a prefix or leading zeros. Remote
/// protocol thread IDs are big-endian hex strings, not XML decimal integers.
func emitDebugXmlThreadID(_ value: UInt64, _ byte: (UInt8) -> Void) {
  var shift: UInt64 = 60
  var started = false
  while true {
    let nibble = value >> shift & 15
    if nibble != 0 || started || shift == 0 {
      byte(digit(nibble))
      started = true
    }
    if shift == 0 { break }
    shift -= 4
  }
}

/// Emit the whole canonical thread-list document for a validated processor
/// count. Every element is empty and self-closing: `id` is the only required
/// attribute, and inventing optional thread names or core relations would add
/// objects the bare machine does not have.
func walkDebugThreadListXml(threadCount: UInt64, _ byte: (UInt8) -> Void) {
  guard validDebugThreadList(threadCount: threadCount) else { return }
  emitDebugXmlAscii("<?xml version=\"1.0\"?><threads>", byte)
  var thread: UInt64 = 1
  while thread <= threadCount {
    emitDebugXmlAscii("<thread id=\"", byte)
    emitDebugXmlThreadID(thread, byte)
    emitDebugXmlAscii("\"/>", byte)
    thread += 1
  }
  emitDebugXmlAscii("</threads>", byte)
}

/// Bytes of the canonical document for a valid processor count, or nil when
/// the count is not machine thread evidence. The count is computed by the
/// same emitter that later produces transfer bytes; no separate formatting
/// rule can disagree with it.
func debugThreadListXmlBytes(threadCount: UInt64) -> UInt64? {
  guard validDebugThreadList(threadCount: threadCount) else { return nil }
  var count: UInt64 = 0
  walkDebugThreadListXml(threadCount: threadCount) { _ in count &+= 1 }
  return count
}

/// Reply to `qXfer:threads:read` with a bounded chunk of the canonical
/// document. As with target XML and memory-map XML, the whole chunk is copied
/// into fixed scratch before the frame starts. The document is regenerated
/// deterministically for each chunk request; processors are stopped while it
/// is read, so the count cannot change inside one transfer.
func replyThreadListXml(
  _ offset: UInt64, _ requested: UInt64, threadCount: UInt64,
  _ send: (UInt8) -> Void
) -> Bool {
  guard let total = debugThreadListXmlBytes(threadCount: threadCount), requested != 0
  else { return false }
  if offset >= total {
    var out = Reply()
    send(36)
    out.byte(108, send)  // l, empty final chunk
    out.finish(send)
    return true
  }
  let available = total - offset
  let count = min(min(requested, available), UInt64(256))
  var chunk = InlineArray<256, UInt8>(repeating: 0)
  var position: UInt64 = 0
  var kept: UInt64 = 0
  walkDebugThreadListXml(threadCount: threadCount) { byte in
    if position >= offset && kept < count {
      chunk[Int(kept)] = byte
      kept += 1
    }
    position &+= 1
  }
  if kept != count { return false }
  var out = Reply()
  send(36)
  out.byte(count < available ? 109 : 108, send)  // m more, l last
  var index: UInt64 = 0
  while index < count {
    replyEscapedByte(&out, chunk[Int(index)], send)
    index += 1
  }
  out.finish(send)
  return true
}
