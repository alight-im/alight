import TarwinABI
import TarwinSyscall

/// The kernel context behind the DeviceRoot resource calls (Tarwin §9.4,
/// §19.1–2). The context resolves the resource, registry node and driver
/// process handles and owns every authority decision; this provider only
/// carries the fixed register shape.
public protocol DeviceRootCallContext {
  /// DeviceRoot.createSlot(root, node, driver): create the node's DeviceSlot
  /// for the driver process and install its handle in the caller's table.
  mutating func createSlot(root: UInt64, node: UInt64, driver: UInt64) -> CallResult
}

@inline(__always)
private func deviceRootError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 5))
}

/// Provider for the calls a DeviceKit manager makes on its DeviceRoot
/// resource. No call has tail arguments on any supported ISA.
public struct DeviceRootCalls<C: DeviceRootCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.deviceRootCreateSlot ? 3 : nil
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.deviceRootCreateSlot:
      guard words.count == 3 else { return deviceRootError(1) }
      return context.createSlot(root: words[0], node: words[1], driver: words[2])
    default:
      return deviceRootError(10)
    }
  }
}
