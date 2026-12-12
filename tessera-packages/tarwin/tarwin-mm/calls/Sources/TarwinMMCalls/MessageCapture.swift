import TarwinMM

/// What capturing one message's pages came to. `invalidUser` is a user-memory
/// fault on the message (§10.3); `internalFailure` is exhaustion of the
/// capture table or of memory after the user range was accepted.
public enum MessageCaptureResult: Equatable {
  case captured(UInt64)
  case invalidUser
  case internalFailure
}

/// Capture of a sender's message pages for a channel (§16.1: a message of
/// 16 KiB or more in a page-aligned buffer is transferred copy-on-write
/// rather than copied into the kernel's message buffer).
///
/// A capture is a memory object that holds the message from its page 0. Where
/// the message lies in one readable mapping of anonymous memory it is a
/// copy-on-write slice of that mapping's object: no byte moves, the sender's
/// writable translations of those pages are taken away first, and the
/// sender's next write to a page copies it. Anything else (a message across
/// mappings, memory read from a file, device or pinned memory, a pointer the
/// address space does not map as given) is read through the user copy routine
/// into a new anonymous object, so the message is the same snapshot either
/// way and a fault is reported as one.
///
/// The value is the caller's: `context` is the sending or receiving thread's
/// memory call context, and every operation runs inside the memory
/// composition's serialization like the Memory calls. `table` is pinned
/// storage shared by every value over the same composition.
public struct MemoryMessageCaptures<C: MemoryCallContext> {
  public let context: C
  public let table: UnsafeMutablePointer<MessageCaptureTable>

  public init(context: C, table: UnsafeMutablePointer<MessageCaptureTable>) {
    self.context = context
    self.table = table
  }

  public var pageSize: UInt64 { UInt64(context.memory.objects.pageSize) }

  /// Released captures whose objects could not be destroyed when they were
  /// released are destroyed first, so their memory and slots come back before
  /// more is taken. A refusal stops the pass; it is retried at the next call.
  private func destroyRetiring(limit: Int) {
    var remaining = limit
    while remaining > 0, let object = table.pointee.nextRetiring() {
      guard context.destroyMemoryObject(object) else { return }
      table.pointee.finishRetiring()
      remaining -= 1
    }
  }

  /// The copy-on-write slice of the caller's pages, when the whole message is
  /// in one mapping that can be shared that way.
  private func sliceCallerPages(address: UInt64, pages: Int) -> MemoryObjectHandle? {
    let pageSize = self.pageSize
    let span = UInt64(pages) * pageSize
    guard address % pageSize == 0,
      let mapping = context.withCallerSpace({ $0.queryMapping(address) }),
      mapping.protection != .none, mapping.readRight,
      address - mapping.base <= mapping.size, span <= mapping.size - (address - mapping.base),
      let kind = context.memory.objects.info(mapping.object)?.kind,
      kind == .anonymous || kind == .clone,
      !context.memory.objects.namesFile(mapping.object)
    else { return nil }
    let offset = mapping.objectOffset + (address - mapping.base)
    guard offset % pageSize == 0, offset / pageSize <= UInt64(Int.max),
      context.revokeWritableTranslations(of: mapping.object, offset: offset, length: span)
    else { return nil }
    return context.sliceMemoryObjectCopyOnWrite(
      mapping.object, offset: Int(offset / pageSize), count: pages)
  }

  /// A new anonymous object filled from the caller's memory by the user copy
  /// routine. The outer nil is a failure of memory, the inner a user fault.
  private func copyCallerBytes(address: UInt64, byteCount: Int, pages: Int) -> MemoryObjectHandle?? {
    guard let object = context.memory.objects.create(kind: .anonymous, pages: pages) else {
      return nil
    }
    var chunk = InlineArray<1024, UInt8>(repeating: 0)
    var copied = 0
    var faulted = false
    var failed = false
    // Copy capture is not one of the Memory calls whose provider scope already
    // carries first-touch evidence, yet the backing it materializes is first
    // touched by the sending thread exactly as a Memory.write is. Keep the
    // node scoped to this serialized population operation.
    context.withFirstTouchMemoryNode {
      withUnsafeMutableBytes(of: &chunk) { storage in
        while copied < byteCount {
          let count = min(storage.count, byteCount - copied)
          let piece = UnsafeMutableRawBufferPointer(start: storage.baseAddress, count: count)
          guard context.copyIn(address: address + UInt64(copied), into: piece) else {
            faulted = true
            return
          }
          guard context.writeMemoryObject(object, offset: copied, from: UnsafeRawBufferPointer(piece))
          else {
            failed = true
            return
          }
          copied += count
        }
      }
    }
    guard !faulted, !failed else {
      // Nothing names the object yet, so a refused destruction is a broken
      // composition invariant and is reported as the failure it is.
      let destroyed = context.destroyMemoryObject(object)
      return faulted && destroyed ? .some(nil) : nil
    }
    return .some(object)
  }

  /// Capture `byteCount` bytes of the caller's memory at `address`.
  public func capture(address: UInt64, byteCount: Int) -> MessageCaptureResult {
    let pageSize = self.pageSize
    guard byteCount > 0, pageSize != 0, address <= UInt64.max - UInt64(byteCount) else {
      return .invalidUser
    }
    destroyRetiring(limit: 2)
    guard let slot = table.pointee.reserve() else { return .internalFailure }
    let pages = Int((UInt64(byteCount) + pageSize - 1) / pageSize)
    var object = sliceCallerPages(address: address, pages: pages)
    if object == nil {
      switch copyCallerBytes(address: address, byteCount: byteCount, pages: pages) {
      case .none:
        table.pointee.cancel(slot)
        return .internalFailure
      case .some(.none):
        table.pointee.cancel(slot)
        return .invalidUser
      case .some(.some(let copy)):
        object = copy
      }
    }
    guard let object, let token = table.pointee.publish(slot, object: object, byteCount: byteCount)
    else {
      table.pointee.cancel(slot)
      return .internalFailure
    }
    return .captured(token)
  }

  /// Copy the first `byteCount` bytes of a capture into `output`. The capture
  /// is unchanged.
  public func read(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let capture = table.pointee.capture(token), byteCount >= 0,
      byteCount <= capture.byteCount, byteCount <= output.count
    else { return false }
    if byteCount == 0 { return true }
    // Reading a queued capture can restore compressed, swapped or file
    // backing. That restoration is first touch by the receiving thread, not
    // by the sender whose original pages the capture preserves, so install the
    // receiver context's current node for exactly this backing operation.
    return context.withFirstTouchMemoryNode {
      context.readMemoryObject(
        capture.object, offset: 0,
        into: UnsafeMutableRawBufferPointer(start: output.baseAddress, count: byteCount))
    }
  }

  /// End a capture and give its pages back. A token that names no capture is
  /// ignored: a capture is released once.
  public func release(_ token: UInt64) {
    guard table.pointee.release(token) else { return }
    destroyRetiring(limit: 2)
  }
}
