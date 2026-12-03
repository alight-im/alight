// x64 local-APIC timer state. The model is deliberately value-only and
// explicit-time: callers advance it on the serialized vCPU/timer lane after
// converting the host clock to exact bus cycles. No host frequency, thread or
// allocation is hidden in the object.

public enum X64ApicTimerMode: UInt32, Sendable {
  case oneShot = 0
  case periodic = 1
  case tscDeadline = 2
}

public struct X64ApicTimer: Sendable {
  public private(set) var vector: UInt8 = 0
  public private(set) var masked = true
  public private(set) var mode: X64ApicTimerMode = .oneShot
  public private(set) var encodedDivide: UInt32 = 0
  public private(set) var divisor: UInt64 = 2
  public private(set) var initialCount: UInt32 = 0
  public private(set) var currentCount: UInt32 = 0  // also set by `restore`
  public private(set) var tscDeadline: UInt64 = 0
  public private(set) var deadlineArmed = false
  private var cycleRemainder: UInt64 = 0

  public init() {}

  /// Architectural LVT timer bits: vector 0...7, mask 16 and mode 17...18.
  /// Delivery-status and read-only bits are ignored by the APIC. A masked
  /// zero vector is admitted because real operating systems use it while
  /// initializing; it simply cannot be delivered while still invalid.
  public mutating func writeLvt(_ value: UInt32) -> Bool {
    guard (value >> 17) & 3 != 3 else { return false }
    vector = UInt8(value & 0xff)
    masked = value & (1 << 16) != 0
    mode = X64ApicTimerMode(rawValue: (value >> 17) & 3) ?? .oneShot
    return true
  }

  public func readLvt() -> UInt32 {
    UInt32(vector) | (masked ? 1 << 16 : 0) | mode.rawValue << 17
  }

  /// Divide-configuration bits 0, 1 and 3 select 1/2/4/.../128 exactly. Bit 2
  /// and higher bits are not part of the encoding. Changing the divisor drops
  /// only the sub-tick remainder; the architected current count is retained.
  public mutating func writeDivide(_ value: UInt32) {
    encodedDivide = value & 0xb
    switch encodedDivide {
    case 0: divisor = 2
    case 1: divisor = 4
    case 2: divisor = 8
    case 3: divisor = 16
    case 8: divisor = 32
    case 9: divisor = 64
    case 10: divisor = 128
    default: divisor = 1
    }
    cycleRemainder = 0
  }

  /// Writing the initial count reloads the current count. Zero stops the
  /// countdown. In TSC-deadline mode the count is retained but does not run.
  public mutating func writeInitialCount(_ value: UInt32) {
    initialCount = value
    currentCount = value
    cycleRemainder = 0
  }

  /// Zero disarms the deadline. Rewriting a nonzero deadline arms a fresh
  /// one-shot deadline even when the value is already in the past.
  public mutating func writeDeadline(_ value: UInt64) {
    tscDeadline = value
    deadlineArmed = value != 0
  }

  /// Advance both timer mechanisms to the supplied observation. `elapsedBusCycles`
  /// is exact APIC-bus time since the preceding accepted update; `tsc` is the
  /// guest TSC at the end of that interval. If signal returns false no timer
  /// state is committed and the caller must retry the same elapsed interval.
  /// Periodic expirations while one vector is already pending coalesce in the
  /// local APIC, so at most one signal is required for an update interval.
  @discardableResult
  public mutating func update(
    elapsedBusCycles: UInt64, tsc: UInt64, signal: (UInt8) -> Bool
  ) -> Bool {
    var next = self
    var fire = false

    if mode != .tscDeadline && currentCount != 0 {
      var ticks = elapsedBusCycles / divisor
      let extra = elapsedBusCycles % divisor
      if extra + cycleRemainder >= divisor {
        ticks += 1
        next.cycleRemainder = extra + cycleRemainder - divisor
      } else {
        next.cycleRemainder = extra + cycleRemainder
      }

      let current = UInt64(currentCount)
      if mode == .oneShot {
        if ticks >= current {
          next.currentCount = 0
          fire = true
        } else {
          next.currentCount = UInt32(current - ticks)
        }
      } else {
        let period = UInt64(initialCount)
        if ticks < current {
          next.currentCount = UInt32(current - ticks)
        } else {
          fire = true
          let afterFirst = ticks - current
          let intoCycle = afterFirst % period
          next.currentCount = UInt32(intoCycle == 0 ? period : period - intoCycle)
        }
      }
    }

    if mode == .tscDeadline && deadlineArmed && tsc >= tscDeadline {
      next.deadlineArmed = false
      fire = true
    }

    // A timer expiration is edge-like. If the LVT is masked, or contains an
    // architecturally invalid low vector, the countdown still advances but no
    // deliverable interrupt is generated. Valid delivery is definite: a false
    // signal means the copied transition is abandoned intact.
    if fire && !masked && vector >= 16 && !signal(vector) { return false }
    self = next
    return true
  }

  /// The timer as register set 5 carries it (HV-028). The fraction of a
  /// count that had elapsed is not state a guest can observe and restarts
  /// at zero. False, with nothing changed, for values no guest could have
  /// left: an undefined mode, a divide bit outside the encoding, or a
  /// count above its reload value.
  public mutating func restore(
    lvt: UInt32, divide: UInt32, initial: UInt32, current: UInt32, deadline: UInt64
  ) -> Bool {
    var next = X64ApicTimer()
    guard lvt & ~0x0007_00ff == 0, next.writeLvt(lvt), divide & ~0xb == 0, current <= initial
    else { return false }
    next.writeDivide(divide)
    next.writeInitialCount(initial)
    next.currentCount = current
    next.writeDeadline(deadline)
    self = next
    return true
  }
}
