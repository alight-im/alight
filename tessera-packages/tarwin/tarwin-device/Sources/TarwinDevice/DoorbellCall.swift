import TarwinABI
import TarwinObject
import TarwinSyscall

func doorbellError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 5))
}

/// The three arguments of a grant: the caller's names of the register range
/// and of the client process, and the page's byte offset in the range.
public struct DoorbellGrantQuery {
  public let range: UInt64, target: UInt64, offset: UInt64

  /// Pin the range the call names, in the caller's read epoch. The grant
  /// needs Manage and Map.
  public func pinRange(_ reader: HandleReadView) -> PinResult {
    reader.pinWithinEpoch(
      range, kind: TarwinKind.mmioRange, need: TarwinRights.map | TarwinRights.manage)
  }
  /// Pin the client's process. The handle names the client and carries no
  /// authority over it (Tarwin.md sections 22.1 rule 2 and 22.3, TW-037):
  /// no right is asked.
  public func pinClient(_ reader: HandleReadView) -> PinResult {
    reader.pinWithinEpoch(target, kind: TarwinKind.process, need: 0)
  }
  /// The byte offset of the page in the range.
  public var pageOffset: UInt64 { offset }
}

public protocol DoorbellCallContext {
  mutating func withLockedCaller(_ query: DoorbellGrantQuery) -> CallResult
}

/// MmioRange.grantDoorbell(range handle, process handle, byte offset).
public struct DoorbellGrantCall<C: DoorbellCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.mmioRangeGrantDoorbell ? 3 : nil
  }
  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.mmioRangeGrantDoorbell else { return doorbellError(10) }
    guard words.count == 3 else { return doorbellError(1) }
    return context.withLockedCaller(
      DoorbellGrantQuery(range: words[0], target: words[1], offset: words[2]))
  }
}
