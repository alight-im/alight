// §28.3 on x64: Intel's architectural performance monitoring (SDM volume
// 3, chapter 20: general counters, fixed counters and the global control
// registers) and AMD's core performance counters (APM volume 2, 13.2), with
// the global registers of PerfMonV2 where the CPU has them.

/// Model-specific registers and CPUID, read and written on the CPU itself.
public protocol X64PmuAccess {
  func readMSR(_ register: UInt32) -> UInt64
  func writeMSR(_ register: UInt32, _ value: UInt64)
  /// CPUID leaf and subleaf: EAX, EBX, ECX, EDX.
  func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> (UInt32, UInt32, UInt32, UInt32)
}

enum X64PmuMSR {
  static let pmc: UInt32 = 0xc1
  static let eventSelect: UInt32 = 0x186
  static let capabilities: UInt32 = 0x345
  static let fixedCounter: UInt32 = 0x309
  static let fixedControl: UInt32 = 0x38d
  static let globalStatus: UInt32 = 0x38e
  static let globalControl: UInt32 = 0x38f
  static let globalOverflowControl: UInt32 = 0x390
  static let fullWidthPmc: UInt32 = 0x4c1
  static let amdLegacyControl: UInt32 = 0xc001_0000
  static let amdLegacyCounter: UInt32 = 0xc001_0004
  static let amdControl: UInt32 = 0xc001_0200
  static let amdCounter: UInt32 = 0xc001_0201
  static let amdGlobalStatus: UInt32 = 0xc000_0300
  static let amdGlobalControl: UInt32 = 0xc000_0301
  static let amdGlobalStatusClear: UInt32 = 0xc000_0302
  // Statistical profiling (`X64Profiling.swift`).
  static let miscEnable: UInt32 = 0x1a0
  static let pebsEnable: UInt32 = 0x3f1
  static let pebsDataConfiguration: UInt32 = 0x3f2
  static let debugStoreArea: UInt32 = 0x600
  static let ibsOpControl: UInt32 = 0xc001_1033
  static let ibsOpAddress: UInt32 = 0xc001_1034
  static let ibsOpData: UInt32 = 0xc001_1035
  static let ibsOpData3: UInt32 = 0xc001_1037
  static let ibsDataAddress: UInt32 = 0xc001_1038
}

public struct X64Pmu<Access: X64PmuAccess>: CounterHardware {
  public enum Vendor: Sendable { case intel, amd }

  let access: Access
  public let vendor: Vendor
  /// General counters, slots 0 up.
  public let general: UInt8
  let generalWidth: UInt8
  /// Intel fixed counters, slots 32 up: instructions, core cycles,
  /// reference cycles.
  public let fixed: UInt8
  let fixedWidth: UInt8
  /// Intel: CPUID.0AH:EBX, a set bit is an architectural event the CPU
  /// does not have.
  let unavailable: UInt32
  /// Intel: general counters take full-width writes (IA32_A_PMCx).
  let fullWidthWrites: Bool
  /// AMD: PerfMonV2 global status and control.
  let globalControl: Bool
  /// AMD: six counters at the extended addresses.
  let extended: Bool
  let family: UInt32
  public let overflowInterrupt: Bool
  /// Slots owned for the life of the machine composition by another
  /// CPU-local consumer, in the same slot namespace `claim` uses. Intel
  /// fixed counters are slots 32 up and general counters slots 0 up; AMD's
  /// watchdog counter is general slot zero. Initialization preserves those
  /// counters' enable, control and pending-overflow state, no claim offers
  /// them, and overflow acknowledgment never consumes their evidence.
  public let externallyReservedSlots: UInt64
  /// Slots started with an interrupt, for a unit without a status register.
  var armed: UInt64 = 0
  /// The general counters claimed and not released.
  var claimed: UInt64 = 0
  /// Intel PEBS or AMD IBS, and the session it samples for
  /// (`X64Profiling.swift`).
  var profiling = X64ProfilingState()

  public var slots: UInt8 { 35 }
  static var fixedBase: UInt8 { 32 }


  /// Find this CPU's unit and stop the counters profiling may own. Nil when
  /// the CPU has neither Intel's architectural monitoring (version 2 or
  /// later) nor AMD's counters, or when `externallyReservedSlots` names a
  /// counter the discovered unit does not implement. A valid external
  /// reservation (the hard-lockup watchdog's counter, in particular) is not
  /// stopped, reconfigured or overflow-acknowledged here: taking ownership
  /// away even during unit discovery would destroy the watchdog heartbeat
  /// the reservation exists to protect. `overflowInterrupt` says whether
  /// the local APIC's performance-counter vector reaches
  /// `CpuCounters.overflow`.
  public init?(
    access: Access, overflowInterrupt: Bool, externallyReservedSlots: UInt64 = 0
  ) {
    self.access = access
    self.overflowInterrupt = overflowInterrupt
    self.externallyReservedSlots = externallyReservedSlots
    let (maximum, b, c, d) = access.cpuid(0, 0)
    let signature = access.cpuid(1, 0).0
    let baseFamily = (signature >> 8) & 0xf
    family = baseFamily == 0xf ? baseFamily + ((signature >> 20) & 0xff) : baseFamily
    if b == 0x756e_6547 && d == 0x4965_6e69 && c == 0x6c65_746e {  // GenuineIntel
      guard maximum >= 0xa else { return nil }
      let (a, events, _, counters) = access.cpuid(0xa, 0)
      let version = a & 0xff
      let count = (a >> 8) & 0xff
      let width = (a >> 16) & 0xff
      guard version >= 2, count >= 1, width >= 32, width <= 64 else { return nil }
      vendor = .intel
      general = UInt8(count > 32 ? 32 : count)
      generalWidth = UInt8(width)
      let fixedCount = counters & 0x1f
      fixed = UInt8(fixedCount > 3 ? 3 : fixedCount)
      fixedWidth = UInt8((counters >> 5) & 0xff)
      // Events past the vector's length are not enumerated, so not there.
      let length = (a >> 24) & 0xff
      unavailable = events | (length >= 32 ? 0 : ~UInt32(0) << length)
      let hasCapabilities = access.cpuid(1, 0).2 & (1 << 15) != 0  // PDCM
      fullWidthWrites = hasCapabilities && access.readMSR(X64PmuMSR.capabilities) & (1 << 13) != 0
      globalControl = true
      extended = false
      // Only the implemented counter bits: other status bits are not all
      // writable. A reservation outside them is impossible ownership
      // evidence, so the unit is refused rather than partially preserved.
      let known: UInt64 = (1 << UInt64(general)) - 1 | ((1 << UInt64(fixed)) - 1) << 32
      guard externallyReservedSlots & ~known == 0 else { return nil }
      let reserved = externallyReservedSlots
      access.writeMSR(
        X64PmuMSR.globalControl, access.readMSR(X64PmuMSR.globalControl) & reserved)
      let fixedControl = access.readMSR(X64PmuMSR.fixedControl)
      var preservedFixedControl: UInt64 = 0
      var fixedIndex: UInt64 = 0
      while fixedIndex < UInt64(fixed) {
        if reserved & (1 << (32 + fixedIndex)) != 0 {
          preservedFixedControl |= fixedControl & (0xf << (4 * fixedIndex))
        }
        fixedIndex += 1
      }
      access.writeMSR(X64PmuMSR.fixedControl, preservedFixedControl)
      var index: UInt32 = 0
      while index < UInt32(general) {
        if reserved & (1 << UInt64(index)) == 0 {
          access.writeMSR(X64PmuMSR.eventSelect + index, 0)
        }
        index += 1
      }
      access.writeMSR(
        X64PmuMSR.globalOverflowControl,
        access.readMSR(X64PmuMSR.globalStatus) & known & ~reserved)
    } else if b == 0x6874_7541 && d == 0x6974_6e65 && c == 0x444d_4163 {  // AuthenticAMD
      let top = access.cpuid(0x8000_0000, 0).0
      guard top >= 0x8000_0001 else { return nil }
      vendor = .amd
      extended = access.cpuid(0x8000_0001, 0).2 & (1 << 23) != 0  // PerfCtrExtCore
      var count: UInt32 = extended ? 6 : 4
      var global = false
      if top >= 0x8000_0022 {
        let (a, counters, _, _) = access.cpuid(0x8000_0022, 0)
        if a & 1 != 0 {
          global = true
          if counters & 0xf != 0 { count = counters & 0xf }
        }
      }
      globalControl = global
      general = UInt8(count)
      generalWidth = 48
      fixed = 0
      fixedWidth = 0
      unavailable = 0
      fullWidthWrites = true
      let known: UInt64 = (1 << UInt64(count)) - 1
      guard externallyReservedSlots & ~known == 0 else { return nil }
      let reserved = externallyReservedSlots
      if global {
        access.writeMSR(
          X64PmuMSR.amdGlobalControl, access.readMSR(X64PmuMSR.amdGlobalControl) & reserved)
      }
      var index: UInt32 = 0
      while index < count {
        if reserved & (1 << UInt64(index)) == 0 {
          access.writeMSR(X64Pmu.amdControlMSR(index, extended: extended), 0)
        }
        index += 1
      }
      if global {
        access.writeMSR(
          X64PmuMSR.amdGlobalStatusClear,
          access.readMSR(X64PmuMSR.amdGlobalStatus) & known & ~reserved)
      }
    } else {
      return nil
    }
  }

  static func amdControlMSR(_ index: UInt32, extended: Bool) -> UInt32 {
    extended ? X64PmuMSR.amdControl + 2 * index : X64PmuMSR.amdLegacyControl + index
  }
  static func amdCounterMSR(_ index: UInt32, extended: Bool) -> UInt32 {
    extended ? X64PmuMSR.amdCounter + 2 * index : X64PmuMSR.amdLegacyCounter + index
  }

  func controlMSR(_ slot: UInt8) -> UInt32 {
    vendor == .intel
      ? X64PmuMSR.eventSelect + UInt32(slot) : X64Pmu.amdControlMSR(UInt32(slot), extended: extended)
  }
  func counterMSR(_ slot: UInt8) -> UInt32 {
    if slot >= X64Pmu.fixedBase { return X64PmuMSR.fixedCounter + UInt32(slot - X64Pmu.fixedBase) }
    return vendor == .intel
      ? X64PmuMSR.pmc + UInt32(slot) : X64Pmu.amdCounterMSR(UInt32(slot), extended: extended)
  }

  public func width(_ slot: UInt8) -> UInt8 {
    slot >= X64Pmu.fixedBase ? fixedWidth : generalWidth
  }

  /// Event select and unit mask for a general counter, without its enable
  /// and privilege bits.
  func eventSelect(_ selection: CounterSelection) -> UInt64? {
    if vendor == .intel {
      // The architectural events, with their bit in CPUID.0AH:EBX.
      let (bit, code): (UInt32, UInt64)
      switch selection.event {
      case .cycles: (bit, code) = (0, 0x003c)
      case .instructions: (bit, code) = (1, 0x00c0)
      case .cacheReferences: (bit, code) = (3, 0x4f2e)
      case .cacheMisses: (bit, code) = (4, 0x412e)
      case .branches: (bit, code) = (5, 0x00c4)
      case .branchMisses: (bit, code) = (6, 0x00c5)
      // Event select, unit mask, and the edge, invert and counter-mask
      // fields; never the enable, privilege or interrupt bits.
      case .raw:
        let allowed: UInt64 = 0xff | 0xff << 8 | 1 << 18 | 1 << 23 | 0xff << 24
        return selection.raw & ~allowed == 0 ? selection.raw : nil
      }
      return unavailable & (1 << bit) == 0 ? code : nil
    }
    switch selection.event {
    case .cycles: return 0x76
    case .instructions: return 0xc0
    case .branches: return 0xc2
    case .branchMisses: return 0xc3
    // Family 17h and later count level-2 accesses and misses; earlier
    // cores have the data-cache events.
    case .cacheReferences: return family >= 0x17 ? 0xff60 : 0x077d
    case .cacheMisses: return family >= 0x17 ? 0x0964 : 0x077e
    case .raw:
      let allowed: UInt64 = 0xff | 0xff << 8 | 1 << 18 | 1 << 23 | 0xff << 24 | 0xf << 32
      return selection.raw & ~allowed == 0 ? selection.raw : nil
    }
  }

  public mutating func claim(_ selection: CounterSelection, busy: UInt64) -> UInt8? {
    let excluded = busy | externallyReservedSlots
    if vendor == .intel {
      // Instructions and cycles have a fixed counter each.
      let index: UInt8? =
        selection.event == .instructions ? 0 : selection.event == .cycles ? 1 : nil
      if let index, index < fixed, excluded & (1 << UInt64(X64Pmu.fixedBase + index)) == 0 {
        // OS (0) and USR (1) of the counter's field in IA32_FIXED_CTR_CTRL.
        pending[Int(X64Pmu.fixedBase + index)] =
          (selection.kernel ? 1 : 0) | (selection.user ? 2 : 0)
        return X64Pmu.fixedBase + index
      }
    }
    guard let event = eventSelect(selection) else { return nil }
    var slot: UInt8 = 0
    while slot < general {
      // Not the counter that samples precisely for another session.
      if excluded & (1 << UInt64(slot)) == 0 && slot != profiling.counter {
        // USR (16) and OS (17); the enable bit is set by `start`.
        let bits = event | (selection.user ? 1 << 16 : 0) | (selection.kernel ? 1 << 17 : 0)
        access.writeMSR(controlMSR(slot), bits)
        pending[Int(slot)] = bits
        claimed |= 1 << UInt64(slot)
        return slot
      }
      slot += 1
    }
    return nil
  }

  /// The control word each general counter was claimed with, and the
  /// privilege bits of each fixed one.
  var pending: InlineArray<35, UInt64> = InlineArray(repeating: 0)

  public mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool) {
    let bit: UInt64 = 1 << UInt64(slot)
    let masked = width(slot) >= 64 ? value : value & ((1 << UInt64(width(slot))) - 1)
    if interrupt { armed |= bit } else { armed &= ~bit }
    if slot >= X64Pmu.fixedBase {
      let index = UInt64(slot - X64Pmu.fixedBase)
      access.writeMSR(X64PmuMSR.globalControl, access.readMSR(X64PmuMSR.globalControl) & ~(1 << (32 + index)))
      access.writeMSR(counterMSR(slot), masked)
      access.writeMSR(X64PmuMSR.globalOverflowControl, 1 << (32 + index))
      // Four bits a counter: OS, USR, any-thread (never), PMI.
      let field = pending[Int(slot)] | (interrupt ? 8 : 0)
      let control = access.readMSR(X64PmuMSR.fixedControl) & ~(0xf << (4 * index))
      access.writeMSR(X64PmuMSR.fixedControl, control | field << (4 * index))
      access.writeMSR(X64PmuMSR.globalControl, access.readMSR(X64PmuMSR.globalControl) | 1 << (32 + index))
      return
    }
    let control = pending[Int(slot)]
    access.writeMSR(controlMSR(slot), control)
    if vendor == .intel {
      if fullWidthWrites {
        access.writeMSR(X64PmuMSR.fullWidthPmc + UInt32(slot), masked)
      } else {
        // A write to IA32_PMCx is sign-extended from bit 31. A start value
        // is zero or at most 2^31 below the wrap, so its bits from 31 up
        // are all set and its low 32 bits name it.
        access.writeMSR(counterMSR(slot), masked & 0xffff_ffff)
      }
      access.writeMSR(X64PmuMSR.globalOverflowControl, bit)
    } else {
      access.writeMSR(counterMSR(slot), masked)
      if globalControl { access.writeMSR(X64PmuMSR.amdGlobalStatusClear, bit) }
    }
    // INT (20) and EN (22).
    access.writeMSR(controlMSR(slot), control | (interrupt ? 1 << 20 : 0) | 1 << 22)
    if vendor == .intel {
      access.writeMSR(X64PmuMSR.globalControl, access.readMSR(X64PmuMSR.globalControl) | bit)
    } else if globalControl {
      access.writeMSR(X64PmuMSR.amdGlobalControl, access.readMSR(X64PmuMSR.amdGlobalControl) | bit)
    }
  }

  public mutating func stop(_ slot: UInt8) {
    if slot >= X64Pmu.fixedBase {
      let index = UInt64(slot - X64Pmu.fixedBase)
      access.writeMSR(X64PmuMSR.globalControl, access.readMSR(X64PmuMSR.globalControl) & ~(1 << (32 + index)))
      access.writeMSR(
        X64PmuMSR.fixedControl, access.readMSR(X64PmuMSR.fixedControl) & ~(0xf << (4 * index)))
      return
    }
    if vendor == .intel {
      access.writeMSR(
        X64PmuMSR.globalControl, access.readMSR(X64PmuMSR.globalControl) & ~(1 << UInt64(slot)))
    } else if globalControl {
      access.writeMSR(
        X64PmuMSR.amdGlobalControl, access.readMSR(X64PmuMSR.amdGlobalControl) & ~(1 << UInt64(slot)))
    }
    access.writeMSR(controlMSR(slot), pending[Int(slot)])
  }

  public func read(_ slot: UInt8) -> UInt64 {
    let value = access.readMSR(counterMSR(slot))
    return width(slot) >= 64 ? value : value & ((1 << UInt64(width(slot))) - 1)
  }

  public mutating func overflowed() -> UInt64 {
    if vendor == .intel {
      let status = access.readMSR(X64PmuMSR.globalStatus)
      let fixedBits: UInt64 = (status >> 32) & 0x7 & ~((externallyReservedSlots >> 32) & 0x7)
      // The counter PEBS records for does not interrupt by itself. An
      // externally owned counter is not acknowledged at all: its pending
      // bit remains for that owner's interrupt attribution.
      let generalBits =
        status & 0xffff_ffff & ~externallyReservedSlots
        & ~(profiling.counter < 32 ? 1 << UInt64(profiling.counter) : 0)
      let acknowledge = generalBits | fixedBits << 32
      if acknowledge != 0 { access.writeMSR(X64PmuMSR.globalOverflowControl, acknowledge) }
      return generalBits | fixedBits << UInt64(X64Pmu.fixedBase)
    }
    if globalControl {
      let status = access.readMSR(X64PmuMSR.amdGlobalStatus) & 0xffff & ~externallyReservedSlots
      if status != 0 { access.writeMSR(X64PmuMSR.amdGlobalStatusClear, status) }
      return status
    }
    // No status register: an armed counter starts in the upper half of its
    // range, so one whose top bit is clear has wrapped.
    var result: UInt64 = 0
    var remaining = armed
    while remaining != 0 {
      let slot = UInt8(remaining.trailingZeroBitCount)
      remaining &= remaining - 1
      if read(slot) & (1 << 47) == 0 { result |= 1 << UInt64(slot) }
    }
    return result
  }

  public mutating func release(_ slot: UInt8) {
    armed &= ~(1 << UInt64(slot))
    claimed &= ~(1 << UInt64(slot))
    pending[Int(slot)] = 0
    if slot < X64Pmu.fixedBase { access.writeMSR(controlMSR(slot), 0) }
  }
}
