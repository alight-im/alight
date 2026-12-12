public enum PCIMMIOReadResult: Equatable, Sendable {
  case hole
  case value(UInt64)
  case failure
  case ambiguous
  case invalid
}

public enum PCIMMIOWriteResult: Equatable, Sendable {
  case hole
  case completed
  case failure
  case ambiguous
  case invalid
}

// One ECAM bus with up to 32 single-function endpoints. BAR addresses are
// decoded only within the machine's reserved guest MMIO hole, never host memory.
public final class VirtioPCIBridge {
  public let aperture: GuestAperture
  /// Where the functions' 64-bit BARs are decoded (their shared-memory
  /// windows), above 4 GiB; nil for a bridge without one.
  public let window: GuestAperture?
  private var slots: [Int: VirtioPCIFunction] = [:]
  private var removing: Set<Int> = []

  public init?(aperture: GuestAperture, window: GuestAperture? = nil) {
    let limit: UInt64 = 1 << 32
    guard aperture.base > 0, aperture.base < limit, aperture.length >= 4096,
      aperture.length <= limit - aperture.base
    else { return nil }
    if let window {
      guard window.base >= limit, window.base % 4096 == 0, window.length >= 4096,
        window.length % 4096 == 0, window.length <= UInt64.max - window.base
      else { return nil }
    }
    self.aperture = aperture
    self.window = window
  }
  /// Slots currently visible to the guest, bit `slot` of the low word.
  /// A quarantined removal is already absent even though its cleanup still
  /// owns the slot.
  public var presentSlotMask: UInt32 {
    slots.keys.reduce(0) { $0 | (removing.contains($1) ? 0 : UInt32(1) << UInt32($1)) }
  }

  public func install(_ function: VirtioPCIFunction, slot: Int) -> Bool {
    install(function, slot: slot) { _ in true }
  }

  /// Hot-plug one function. Firmware publication is definite and happens
  /// before visibility: when the publication log is full the slot remains
  /// empty, and once publication is accepted insertion cannot fail because
  /// slot and function ownership were validated first.
  public func install(
    _ function: VirtioPCIFunction, slot: Int, publish: (Int) -> Bool
  ) -> Bool {
    guard (0..<32).contains(slot), slots[slot] == nil,
      !slots.values.contains(where: { $0 === function })
    else { return false }
    guard publish(slot) else { return false }
    slots[slot] = function
    return true
  }

  /// Hot-remove or surprise-remove one function. Once removal starts the slot
  /// is invisible to ECAM and BAR decode. A cleanup failure keeps the function
  /// quarantined in that invisible state so its pins and host resources cannot
  /// be leaked or reused early; call again to retry cleanup. Only complete
  /// cleanup releases the slot for a later hot-plug.
  public func remove(slot: Int) -> Bool {
    remove(slot: slot) { _ in true }
  }

  /// Removal publication is part of the first visible-state transition. If
  /// the log is full the device remains untouched and visible; after the
  /// event is accepted cleanup retries do not publish a duplicate withdrawal.
  public func remove(slot: Int, publish: (Int) -> Bool) -> Bool {
    guard (0..<32).contains(slot), let function = slots[slot] else { return false }
    if !removing.contains(slot) {
      guard publish(slot) else { return false }
      removing.insert(slot)
    }
    guard function.prepareForRemoval() else { return false }
    slots.removeValue(forKey: slot)
    removing.remove(slot)
    return true
  }

  /// Whether a removal has started but its backend cleanup has not completed.
  /// The slot is absent to the guest in either case; this is host diagnostics
  /// and governs when a new function may occupy the slot.
  public func isQuarantined(slot: Int) -> Bool {
    removing.contains(slot)
  }

  /// The function occupying `slot`, including one whose removal is still
  /// quarantined: its backend cleanup owns host resources until it finishes,
  /// so the object remains answerable for its stopped state. Callers walking
  /// the guest-visible population use `presentSlotMask` to choose their
  /// slots; this lookup alone does not prove visibility.
  public func function(slot: Int) -> VirtioPCIFunction? {
    slots[slot]
  }

  private func ecam(_ at: UInt64, _ width: Int) -> Bool {
    [1, 2, 4].contains(width) && at < 1 << 20 && at % UInt64(width) == 0
  }
  public func configRead(offset: UInt64, width: Int) -> UInt64? {
    guard ecam(offset, width) else { return nil }
    let slot = Int(offset >> 15)
    guard offset & 0x7000 == 0, !removing.contains(slot), let device = slots[slot]
    else { return UInt64.max >> (64 - width * 8) }
    return device.configRead(Int(offset & 4095), width)
  }
  public func configWrite(offset: UInt64, width: Int, value: UInt64) -> Bool {
    guard ecam(offset, width), value >> (width * 8) == 0 else { return false }
    let slot = Int(offset >> 15)
    guard offset & 0x7000 == 0, !removing.contains(slot), let device = slots[slot]
    else { return true }
    return device.configWrite(Int(offset & 4095), width, value)
  }

  private enum BarTarget {
    case none
    case ambiguous
    case invalid
    case one(VirtioPCIFunction, Int)
    case window(VirtioPCIFunction, UInt64)
  }

  /// The function whose 64-bit BAR holds an access in the bridge's window.
  private func windowTarget(_ address: UInt64, _ width: Int) -> BarTarget {
    guard let window, [1, 2, 4, 8].contains(width), address % UInt64(width) == 0,
      containsSpan(window, address, UInt64(width))
    else { return .invalid }
    var match: (VirtioPCIFunction, UInt64)?
    for (slot, device) in slots
    where device.decodes && device.windowSize != 0 && !removing.contains(slot) {
      let base = device.windowBase
      guard containsSpan(window, base, device.windowSize), address >= base,
        address - base < device.windowSize
      else { continue }
      guard match == nil else { return .ambiguous }
      match = (device, address - base)
    }
    guard let match else { return .none }
    return .window(match.0, match.1)
  }

  private func barTarget(_ address: UInt64, _ width: Int) -> BarTarget {
    if let window, address >= window.base { return windowTarget(address, width) }
    guard [1, 2, 4, 8].contains(width), address % UInt64(width) == 0,
      containsSpan(aperture, address, UInt64(width))
    else { return .invalid }
    var match: (VirtioPCIFunction, Int)?
    for (slot, device) in slots where device.decodes && !removing.contains(slot) {
      let base = UInt64(device.base)
      let size = UInt64(device.barSize)
      guard containsSpan(aperture, base, size), address >= base, address - base < size else {
        continue
      }
      guard match == nil else { return .ambiguous }  // two live BARs decode this cycle
      match = (device, Int(address - base))
    }
    guard let match else { return .none }
    return .one(match.0, match.1)
  }

  private func target(_ address: UInt64, _ width: Int) -> (VirtioPCIFunction, Int)? {
    guard case .one(let device, let offset) = barTarget(address, width) else { return nil }
    return (device, offset)
  }

  /// Whether `address` is one the bridge decodes for its functions' BARs.
  public func decodes(address: UInt64, byteCount: UInt64) -> Bool {
    if let window, containsSpan(window, address, byteCount) { return true }
    return containsSpan(aperture, address, byteCount)
  }

  /// Decode and perform one BAR MMIO read exactly once. The result preserves
  /// the difference between an ordinary bus hole, device/backend failure and
  /// ambiguous machine composition; probing `read` cannot do so because nil is
  /// both absence and failure, and reading some registers has side effects.
  public func readDecoding(address: UInt64, width: Int) -> PCIMMIOReadResult {
    switch barTarget(address, width) {
    case .none:
      return .hole
    case .ambiguous:
      return .ambiguous
    case .invalid:
      return .invalid
    case .one(let device, let offset):
      guard let value = device.read(offset, width) else { return .failure }
      return .value(value)
    case .window(let device, let offset):
      guard let value = device.readWindow(offset, width) else { return .failure }
      return .value(value)
    }
  }

  /// Decode and perform one BAR MMIO write exactly once, with the same hole,
  /// failure and ambiguity distinctions as `readDecoding`.
  public func writeDecoding(address: UInt64, width: Int, value: UInt64) -> PCIMMIOWriteResult {
    switch barTarget(address, width) {
    case .none:
      return .hole
    case .ambiguous:
      return .ambiguous
    case .invalid:
      return .invalid
    case .one(let device, let offset):
      guard width == 8 || value >> (width * 8) == 0,
        device.write(offset, width, value)
      else { return .failure }
      return .completed
    case .window(let device, let offset):
      guard width == 8 || value >> (width * 8) == 0,
        device.writeWindow(offset, width, value)
      else { return .failure }
      return .completed
    }
  }

  public func read(address: UInt64, width: Int) -> UInt64? {
    if case .window(let device, let offset) = barTarget(address, width) {
      return device.readWindow(offset, width)
    }
    guard let (device, offset) = target(address, width) else { return nil }
    return device.read(offset, width)
  }
  public func write(address: UInt64, width: Int, value: UInt64) -> Bool {
    guard width == 8 || value >> (width * 8) == 0 else { return false }
    if case .window(let device, let offset) = barTarget(address, width) {
      return device.writeWindow(offset, width, value)
    }
    guard let (device, offset) = target(address, width) else { return false }
    return device.write(offset, width, value)
  }
}
