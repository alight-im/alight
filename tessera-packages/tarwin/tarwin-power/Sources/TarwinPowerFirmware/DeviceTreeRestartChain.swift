// Ordered devicetree restart-handler evidence. The syscon and GPIO decoders
// preserve independent firmware rows; the restart-handler binding gives both
// kinds a common priority vocabulary. This projection joins only that shared
// vocabulary. It does not choose whether a working handler is sufficient for
// a board, does not actuate hardware and does not turn an unfinished restart
// into a power transition.

/// One executable kind of devicetree restart primitive.
///
/// The complete validated method row is copied into the chain entry so the
/// composition need not keep the two decoder output tables merely to preserve
/// ordering. Hardware ownership remains exactly where the row decoders put
/// it: machine composition maps the syscon node or GPIO controller and owns
/// the point of no return.
public enum DeviceTreeRestartPrimitive: Equatable, Sendable {
  /// A `syscon-reboot` masked register write.
  case syscon(DeviceTreeSystemPowerMethod)
  /// A `gpio-restart` pulse.
  case gpio(DeviceTreeGPIORestartMethod)
}

/// One enabled restart handler in priority order.
///
/// Higher priority values run first, matching the restart-handler binding.
/// Equal priorities have no ordering semantics in firmware. The chain uses a
/// deterministic syscon-before-GPIO tie order only so identical immutable
/// input produces identical output; machine composition must not treat that
/// tie order as firmware preference.
public struct DeviceTreeRestartChainEntry: Equatable, Sendable {
  public let priority: UInt32
  public let primitive: DeviceTreeRestartPrimitive

  public init(priority: UInt32, primitive: DeviceTreeRestartPrimitive) {
    self.priority = priority
    self.primitive = primitive
  }
}

private func restartChainBefore(
  _ left: DeviceTreeRestartChainEntry, _ right: DeviceTreeRestartChainEntry
) -> Bool {
  if left.priority != right.priority { return left.priority > right.priority }
  switch (left.primitive, right.primitive) {
  case (.syscon, .gpio): return true
  default: return false
  }
}

private func sortRestartChain(_ entries: UnsafeMutableBufferPointer<DeviceTreeRestartChainEntry>) {
  func siftDown(_ rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var worst = root
      let left = root * 2 + 1
      let right = left + 1
      // The heap root is the entry that should appear latest. Moving it out
      // one heap element at a time yields descending priority order.
      if left < heapCount, restartChainBefore(entries[worst], entries[left]) { worst = left }
      if right < heapCount, restartChainBefore(entries[worst], entries[right]) { worst = right }
      guard worst != root else { return }
      entries.swapAt(root, worst)
      root = worst
    }
  }
  let count = entries.count
  guard count > 1 else { return }
  var parent = (count - 2) / 2
  while true {
    siftDown(parent, heapCount: count)
    if parent == 0 { break }
    parent -= 1
  }
  var heapCount = count
  while heapCount > 1 {
    heapCount -= 1
    entries.swapAt(0, heapCount)
    siftDown(0, heapCount: heapCount)
  }
}

/// Join enabled `syscon-reboot` and `gpio-restart` rows into one fixed
/// priority-ordered restart chain.
///
/// `sysconMethods` may be the complete output of
/// `deviceTreeSystemPowerMethods`: power-off rows are ignored because they
/// are not restart handlers, while enabled restart rows contribute their
/// binding-resolved priority. Disabled rows of either binding are absent
/// rather than executable zero-priority handlers. Validation of priorities
/// and output capacity completes before the first output write. Nil means a
/// manually constructed row carries a priority outside 0...255 or `entries`
/// is too small; in either case output remains untouched.
///
/// Ordering is a heapsort in the caller-pinned output and therefore costs
/// O(n log n), not a scan or insertion cost per handler. The function copies
/// exact rows but performs no hardware access and allocates nothing.
public func deviceTreeRestartChain(
  sysconMethods: UnsafeBufferPointer<DeviceTreeSystemPowerMethod>,
  gpioMethods: UnsafeBufferPointer<DeviceTreeGPIORestartMethod>,
  into entries: UnsafeMutableBufferPointer<DeviceTreeRestartChainEntry>
) -> Int? {
  var required = 0
  for method in sysconMethods where method.kind == .restart && method.enabled {
    guard let priority = method.restartPriority, priority <= 255 else { return nil }
    let (next, overflow) = required.addingReportingOverflow(1)
    guard !overflow else { return nil }
    required = next
    _ = priority
  }
  for method in gpioMethods where method.enabled {
    guard method.resolvedPriority <= 255 else { return nil }
    let (next, overflow) = required.addingReportingOverflow(1)
    guard !overflow else { return nil }
    required = next
  }
  guard required <= entries.count else { return nil }

  var count = 0
  for method in sysconMethods where method.kind == .restart && method.enabled {
    entries.initializeElement(
      at: count,
      to: DeviceTreeRestartChainEntry(
        priority: method.restartPriority ?? 192, primitive: .syscon(method)))
    count += 1
  }
  for method in gpioMethods where method.enabled {
    entries.initializeElement(
      at: count,
      to: DeviceTreeRestartChainEntry(
        priority: method.resolvedPriority, primitive: .gpio(method)))
    count += 1
  }
  sortRestartChain(UnsafeMutableBufferPointer(start: entries.baseAddress, count: count))
  return count
}
