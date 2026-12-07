// Ordered devicetree power-off-handler evidence. `gpio-poweroff` carries the
// restart-handler priority vocabulary even though its effect is power-off,
// while `syscon-poweroff` has no priority property and registers as a normal
// handler. This projection joins only executable rows into one deterministic
// handler order. It does not choose whether a working handler is sufficient
// for a board, does not actuate hardware and does not turn an unfinished
// power-off into a power transition.

/// One executable kind of devicetree power-off primitive.
///
/// The complete validated method row is copied into the chain entry so the
/// composition need not keep the decoder output tables merely to preserve
/// ordering. Hardware ownership remains exactly where the row decoders put
/// it: machine composition maps the syscon node or GPIO controller and owns
/// the point of no return.
public enum DeviceTreePowerOffPrimitive: Equatable, Sendable {
  /// A `syscon-poweroff` masked register write.
  case syscon(DeviceTreeSystemPowerMethod)
  /// A `gpio-poweroff` pulse.
  case gpio(DeviceTreeGPIOPowerOffMethod)
}

/// One enabled power-off handler in priority order.
///
/// Higher priority values run first. A `gpio-poweroff` row carries its
/// binding-resolved priority. A `syscon-poweroff` row has no firmware
/// priority property and therefore uses the power-off handler family's
/// normal-handler priority of zero. Equal priorities have no ordering
/// semantics in firmware. The chain uses a deterministic syscon-before-GPIO
/// tie order only so identical immutable input produces identical output;
/// machine composition must not treat that tie order as firmware preference.
public struct DeviceTreePowerOffChainEntry: Equatable, Sendable {
  public let priority: UInt32
  public let primitive: DeviceTreePowerOffPrimitive

  public init(priority: UInt32, primitive: DeviceTreePowerOffPrimitive) {
    self.priority = priority
    self.primitive = primitive
  }
}

private func powerOffChainBefore(
  _ left: DeviceTreePowerOffChainEntry, _ right: DeviceTreePowerOffChainEntry
) -> Bool {
  if left.priority != right.priority { return left.priority > right.priority }
  switch (left.primitive, right.primitive) {
  case (.syscon, .gpio): return true
  default: return false
  }
}

private func sortPowerOffChain(_ entries: UnsafeMutableBufferPointer<DeviceTreePowerOffChainEntry>) {
  func siftDown(_ rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var worst = root
      let left = root * 2 + 1
      let right = left + 1
      // The heap root is the entry that should appear latest. Moving it out
      // one heap element at a time yields descending priority order.
      if left < heapCount, powerOffChainBefore(entries[worst], entries[left]) { worst = left }
      if right < heapCount, powerOffChainBefore(entries[worst], entries[right]) { worst = right }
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

/// Join enabled `syscon-poweroff` and `gpio-poweroff` rows into one fixed
/// priority-ordered power-off chain.
///
/// `sysconMethods` may be the complete output of
/// `deviceTreeSystemPowerMethods`: restart rows are ignored because they are
/// not power-off handlers, while enabled power-off rows contribute the
/// handler family's normal priority of zero. GPIO rows contribute their
/// binding-resolved priority. Disabled rows of either binding are absent
/// rather than executable zero-priority handlers. Validation of priorities
/// and output capacity completes before the first output write. Nil means a
/// manually constructed GPIO row carries a priority outside 0...255 or
/// `entries` is too small; in either case output remains untouched.
///
/// Ordering is a heapsort in the caller-pinned output and therefore costs
/// O(n log n), not a scan or insertion cost per handler. The function copies
/// exact rows but performs no hardware access and allocates nothing.
public func deviceTreePowerOffChain(
  sysconMethods: UnsafeBufferPointer<DeviceTreeSystemPowerMethod>,
  gpioMethods: UnsafeBufferPointer<DeviceTreeGPIOPowerOffMethod>,
  into entries: UnsafeMutableBufferPointer<DeviceTreePowerOffChainEntry>
) -> Int? {
  var required = 0
  for method in sysconMethods where method.kind == .powerOff && method.enabled {
    let (next, overflow) = required.addingReportingOverflow(1)
    guard !overflow else { return nil }
    required = next
  }
  for method in gpioMethods where method.enabled {
    guard method.resolvedPriority <= 255 else { return nil }
    let (next, overflow) = required.addingReportingOverflow(1)
    guard !overflow else { return nil }
    required = next
  }
  guard required <= entries.count else { return nil }

  var count = 0
  for method in sysconMethods where method.kind == .powerOff && method.enabled {
    entries.initializeElement(
      at: count,
      to: DeviceTreePowerOffChainEntry(priority: 0, primitive: .syscon(method)))
    count += 1
  }
  for method in gpioMethods where method.enabled {
    entries.initializeElement(
      at: count,
      to: DeviceTreePowerOffChainEntry(
        priority: method.resolvedPriority, primitive: .gpio(method)))
    count += 1
  }
  sortPowerOffChain(UnsafeMutableBufferPointer(start: entries.baseAddress, count: count))
  return count
}
