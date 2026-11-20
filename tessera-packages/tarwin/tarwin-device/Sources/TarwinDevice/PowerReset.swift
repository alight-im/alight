import TarwinABI
import TarwinObject
import TarwinSyscall

/// PCI power-state numbering is retained even for ACPI and device-tree
/// platform devices: the bus endpoint maps D0–D3cold onto the device's
/// firmware or power-domain state. Bit i in a capability mask is state i.
public enum DevicePowerState: UInt8, Equatable {
  case d0 = 0
  case d1 = 1
  case d2 = 2
  case d3hot = 3
  case d3cold = 4

  public var bit: UInt8 { 1 << rawValue }
  public init?(wire: UInt64) {
    guard wire <= UInt64(DevicePowerState.d3cold.rawValue),
      let state = DevicePowerState(rawValue: UInt8(wire))
    else { return nil }
    self = state
  }
}

/// Every hardware method is idempotent. `uncertain` means the hardware may
/// have acted and completion is unknown; the caller retries the same method.
/// `unsupported` and `fault` are definite: the platform has either made no
/// change or has already restored the previous stable state before returning.
/// `busy` means this invocation did not begin.
public enum DeviceControlCompletion: Equatable {
  case complete
  case uncertain
  case unsupported
  case fault
  case busy
}

public enum DevicePowerRead: Equatable {
  case uncertain
  case state(DevicePowerState)
}

public protocol DevicePowerHardware: ~Copyable {
  /// Establish the firmware/power-domain portion of the target. On a transition
  /// toward D0 the kernel invokes this before the bus write; on a transition
  /// toward a deeper state it invokes it only after the bus write.
  mutating func configurePowerDomain(for target: DevicePowerState) -> DeviceControlCompletion
  /// Write the PCI power-management state, or the equivalent device-tree or
  /// ACPI low-power state for a platform device.
  mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion
  /// Read back the state's completion. A definite different state is hardware
  /// evidence, not a guess, and becomes the controller's new current state.
  mutating func readBusPower() -> DevicePowerRead
}

private enum DevicePowerStep: Equatable {
  case configuringDomain
  case writingBus
  case verifying
}

/// Serialized power-transition machine for one slot. Powering up reaches the
/// power domain before the device; powering down reaches the device before its
/// domain is changed. An uncertain step is retried, never skipped or duplicated
/// optimistically, and a second target cannot supersede an incomplete one.
public struct DevicePowerController: Equatable {
  public let supported: UInt8
  public private(set) var current: DevicePowerState
  private var target: DevicePowerState?
  private var step: DevicePowerStep?

  public init?(supported: UInt8, initial: DevicePowerState = .d0) {
    guard supported & DevicePowerState.d0.bit != 0,
      supported & initial.bit == initial.bit
    else { return nil }
    self.supported = supported
    current = initial
  }

  public var pendingTarget: DevicePowerState? { target }

  @discardableResult
  public mutating func transition<H: DevicePowerHardware & ~Copyable>(
    to desired: DevicePowerState, hardware: inout H
  ) -> DeviceControlCompletion {
    guard supported & desired.bit == desired.bit else { return .unsupported }
    if let target, target != desired { return .busy }
    if target == nil {
      guard current != desired else { return .complete }
      target = desired
      step = desired.rawValue < current.rawValue ? .configuringDomain : .writingBus
    }

    while let active = step {
      let up = desired.rawValue < current.rawValue
      switch active {
      case .configuringDomain:
        switch hardware.configurePowerDomain(for: desired) {
        case .complete:
          step = up ? .writingBus : .verifying
        case .uncertain:
          return .uncertain
        case .busy:
          return .busy
        case .unsupported:
          clear()
          return .unsupported
        case .fault:
          clear()
          return .fault
        }
      case .writingBus:
        switch hardware.writeBusPower(desired) {
        case .complete:
          step = up ? .verifying : .configuringDomain
        case .uncertain:
          return .uncertain
        case .busy:
          return .busy
        case .unsupported:
          clear()
          return .unsupported
        case .fault:
          clear()
          return .fault
        }
      case .verifying:
        switch hardware.readBusPower() {
        case .uncertain:
          return .uncertain
        case .state(let observed):
          if observed == desired {
            current = desired
            clear()
            return .complete
          }
          current = observed
          clear()
          return .fault
        }
      }
    }
    clear()
    return .fault
  }

  private mutating func clear() {
    target = nil
    step = nil
  }
}

public enum DeviceResetKind: UInt8, Equatable {
  case function = 1
  case bus = 2
  case platform = 3

  public init?(wire: UInt64) {
    guard wire >= UInt64(DeviceResetKind.function.rawValue),
      wire <= UInt64(DeviceResetKind.platform.rawValue),
      let kind = DeviceResetKind(rawValue: UInt8(wire))
    else { return nil }
    self = kind
  }
}

public protocol DeviceResetHardware: ~Copyable {
  /// Start the exact requested reset kind. Returning `uncertain` after the
  /// reset may have begun is correct; completion is then proven by pollReset.
  mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion
  mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion
}

/// A driver-initiated reset never falls back to another reset kind. Kernel
/// restart teardown performs its own interrupt/DMA fencing before invoking the
/// platform reset primitive; this object only serializes the driver's request
/// and its completion evidence.
public struct DeviceResetController: Equatable {
  public private(set) var pending: DeviceResetKind?
  public init() {}

  @discardableResult
  public mutating func reset<H: DeviceResetHardware & ~Copyable>(
    _ kind: DeviceResetKind, hardware: inout H
  ) -> DeviceControlCompletion {
    if let pending {
      guard pending == kind else { return .busy }
      switch hardware.pollReset(kind) {
      case .complete:
        self.pending = nil
        return .complete
      case .uncertain:
        return .uncertain
      case .busy:
        return .busy
      case .unsupported:
        self.pending = nil
        return .unsupported
      case .fault:
        self.pending = nil
        return .fault
      }
    }
    switch hardware.startReset(kind) {
    case .complete:
      return .complete
    case .uncertain:
      pending = kind
      return .uncertain
    case .unsupported:
      return .unsupported
    case .fault:
      return .fault
    case .busy:
      return .busy
    }
  }
}

public enum DeviceControlReply: Equatable {
  case completion(DeviceControlCompletion)
  case denied
  case invalid
  case fault
}

private func validateControl(
  _ operation: DeviceOperation, _ process: UInt64, _ epoch: UInt64,
  _ koid: UInt64, _ grant: borrowing PinnedIoHandle, _ slot: DeviceSlotState
) -> Bool {
  grant.permits(operation, koid) && slot.owns(process, epoch)
}

private func controlResult(_ reply: DeviceControlReply) -> CallResult {
  func error(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 5)) }
  switch reply {
  case .completion(.complete): return CallResult()
  case .completion(.uncertain): return error(24)
  case .completion(.unsupported): return error(10)
  case .completion(.fault), .fault: return error(70)
  case .completion(.busy): return error(22)
  case .denied: return error(4)
  case .invalid: return error(1)
  }
}

public protocol SlotPowerContext {
  associatedtype Hardware: DevicePowerHardware & ~Copyable
  func pinCaller(_ visit: (UInt64, HandleReadView) -> PinResult) -> PinResult
  mutating func retire(_ header: UnsafePointer<ObjectHeader>)
  /// The hotplug/config lock spans this visit. The controller, hardware endpoint,
  /// support mask and slot record all belong to the same retained object.
  mutating func withPower(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (UInt64, DeviceSlotState, UInt8, inout DevicePowerController, inout Hardware)
      -> DeviceControlReply
  ) -> DeviceControlReply
}

/// `DeviceSlot.setPowerState`: slot handle, state (0 = D0 through 4 = D3cold).
public struct DevicePowerCall<C: SlotPowerContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.deviceSlotSetPowerState ? 2 : nil
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.deviceSlotSetPowerState else {
      return CallResult(status: syscallStatus(10, 5))
    }
    guard words.count == 2, let target = DevicePowerState(wire: words[1]) else {
      return CallResult(status: syscallStatus(1, 5))
    }
    var process: UInt64 = 0
    let pin = context.pinCaller { koid, table in
      process = koid
      return table.pinWithinEpoch(words[0], kind: TarwinKind.deviceSlot, need: 512)
    }
    switch consume pin {
    case .invalidHandle: return CallResult(status: syscallStatus(2, 5))
    case .wrongType: return CallResult(status: syscallStatus(3, 5))
    case .accessDenied: return CallResult(status: syscallStatus(4, 5))
    case .found(let grant):
      let header = grant.header
      let h = PinnedIoHandle(koid: header.pointee.koid, kind: .deviceSlot, rights: grant.rights)
      let reply = context.withPower(header) { epoch, slot, supported, controller, hardware in
        guard validateControl(.setPowerState, process, epoch, header.pointee.koid, h, slot) else {
          return .denied
        }
        guard controller.supported == supported else { return .fault }
        return .completion(controller.transition(to: target, hardware: &hardware))
      }
      grant.drop { context.retire($0) }
      return controlResult(reply)
    }
  }
}

public protocol SlotResetContext {
  associatedtype Hardware: DeviceResetHardware & ~Copyable
  func pinCaller(_ visit: (UInt64, HandleReadView) -> PinResult) -> PinResult
  mutating func retire(_ header: UnsafePointer<ObjectHeader>)
  /// The hotplug/config lock spans this visit. A stale object or an already
  /// reassigned group is DeviceLost, never a reset of its replacement.
  mutating func withReset(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (UInt64, DeviceSlotState, inout DeviceResetController, inout Hardware)
      -> DeviceControlReply
  ) -> DeviceControlReply
}

/// `DeviceSlot.reset`: slot handle, kind (1 = function, 2 = bus, 3 = platform).
public struct DeviceResetCall<C: SlotResetContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.deviceSlotReset ? 2 : nil
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.deviceSlotReset else {
      return CallResult(status: syscallStatus(10, 5))
    }
    guard words.count == 2, let kind = DeviceResetKind(wire: words[1]) else {
      return CallResult(status: syscallStatus(1, 5))
    }
    var process: UInt64 = 0
    let pin = context.pinCaller { koid, table in
      process = koid
      return table.pinWithinEpoch(words[0], kind: TarwinKind.deviceSlot, need: 512)
    }
    switch consume pin {
    case .invalidHandle: return CallResult(status: syscallStatus(2, 5))
    case .wrongType: return CallResult(status: syscallStatus(3, 5))
    case .accessDenied: return CallResult(status: syscallStatus(4, 5))
    case .found(let grant):
      let header = grant.header
      let h = PinnedIoHandle(koid: header.pointee.koid, kind: .deviceSlot, rights: grant.rights)
      let reply = context.withReset(header) { epoch, slot, controller, hardware in
        guard validateControl(.reset, process, epoch, header.pointee.koid, h, slot) else {
          return .denied
        }
        return .completion(controller.reset(kind, hardware: &hardware))
      }
      grant.drop { context.retire($0) }
      return controlResult(reply)
    }
  }
}
