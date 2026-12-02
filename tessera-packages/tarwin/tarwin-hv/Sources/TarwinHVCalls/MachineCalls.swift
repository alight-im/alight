import TarwinABI
import TarwinHV
import TarwinObject
import TarwinSyscall

/// Creation result for one VirtualMachine or VirtualCpu object. The context
/// publishes the returned handle only after the object, its private backing
/// and every authority check are committed; every failure is handleless.
public enum VirtualObjectCreateOutcome {
  case created(UInt64)
  case invalid
  case accessDenied
  case featureUnavailable
  case limit
  case busy
  case outOfMemory
}

/// Kernel composition boundary for the typed §23.3 hypervisor calls.
///
/// The provider owns the train-private word encoding, exact handle kind and
/// generic-rights checks, user-buffer pinning and exit-record serialization.
/// The context owns the VM/vCPU object implementations. For operations that
/// name a Memory or DeviceSlot object it must resolve that second handle in
/// the same caller-table epoch, with the object-specific right, before using
/// it. All object-state operations are atomic at their serialization point:
/// a failure must not publish a partial mapping, dirty-log consumption,
/// interrupt injection, assignment or vCPU transition.
public protocol VirtualMachineCallContext {
  associatedtype Pin
  var userRange: Range<UInt64> { get }

  mutating func inCallerEpoch(_ lookup: (HandleReadView) -> PinResult) -> PinResult
  mutating func retire(_ object: UnsafePointer<ObjectHeader>)

  mutating func createVirtualMachine(
    _ configuration: VirtualMachineConfiguration
  ) -> VirtualObjectCreateOutcome

  mutating func mapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, memoryName: UInt64, offset: UInt64,
    length: UInt64, guestAddress: UInt64, permissions: UInt64
  ) -> HvError

  mutating func unmapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64
  ) -> HvError

  /// Fill `words` with the complete bitmap for the requested range. The
  /// buffer length is the exact user-supplied word count. On failure either
  /// the bitmap and the kernel dirty state are both unchanged, or the
  /// operation must be retryable without loss of dirty information.
  mutating func dirtyLogVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64,
    into words: UnsafeMutableBufferPointer<UInt64>
  ) -> HvError

  mutating func injectVirtualMachineInterrupt(
    _ vm: UnsafePointer<ObjectHeader>, kind: UInt64,
    first: UInt64, second: UInt64, third: UInt64
  ) -> HvError

  mutating func assignDeviceToVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, slotName: UInt64
  ) -> HvError

  mutating func createVirtualCpu(
    _ vm: UnsafePointer<ObjectHeader>, index: UInt64
  ) -> VirtualObjectCreateOutcome

  /// Enter the vCPU on the calling thread and return its first exit. The
  /// implementation owns the creator-thread check, cancellation and the
  /// platform entry/save boundary.
  mutating func runVirtualCpu(
    _ cpu: UnsafePointer<ObjectHeader>
  ) -> Result<ExitRecord, HvError>

  mutating func requestVirtualCpuExit(_ cpu: UnsafePointer<ObjectHeader>) -> HvError

  /// Pin a user word buffer after the provider has validated its address and
  /// byte extent. A successful pin makes the whole buffer nonfaulting for the
  /// requested direction until `unpin`.
  mutating func pinWords(
    at address: UInt64, count: Int, access: RegisterBufferAccess
  ) -> Pin?
  mutating func write(_ pin: Pin, from words: UnsafeBufferPointer<UInt64>)
  mutating func unpin(_ pin: Pin)
}

/// Bounded constants of the train-private hypervisor wire representation.
public enum VirtualMachineCallWire {
  public static let dirtyLogWordLimit = 64
  public static let exitWordCount = 12
}

/// Typed provider for every §23.3 hypervisor call other than the integer
/// register transfer pair implemented by `IntegerRegisterCalls`.
///
/// Train-private word layouts:
///
/// - create(architecture, interruptController, addressBits, cpuFeatures, flags)
///   where architecture/controller are the HV-015 enumerations and flags bit
///   zero is nested and bit one confidential.
/// - map(vm, memory, offset, length, guestAddress, permissions)
/// - unmap(vm, guestAddress, length)
/// - dirtyLog(vm, guestAddress, length, userWordsAddress, userWordCount)
/// - injectInterrupt(vm, kind, first, second, third)
/// - assignDevice(vm, slot)
/// - cpuCreate(vm, index)
/// - run(cpu, userExitWordsAddress)
/// - requestExit(cpu)

public struct VirtualMachineCalls<C: VirtualMachineCallContext>: CallProvider {

  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.virtualMachineCreate: 5
    case TarwinCall.virtualMachineMap: 6
    case TarwinCall.virtualMachineUnmap: 3
    case TarwinCall.virtualMachineDirtyLog: 5
    case TarwinCall.virtualMachineInjectInterrupt: 5
    case TarwinCall.virtualMachineAssignDevice: 2
    case TarwinCall.virtualCpuCreate: 2
    case TarwinCall.virtualCpuRun: 2
    case TarwinCall.virtualCpuRequestExit: 1
    default: nil
    }
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    false  // Every operation fits in the register window on each ISA.
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func hvError(_ status: HvError) -> CallResult {
    switch status {
    case .ok: return CallResult()
    case .invalid: return Self.error(1)
    case .accessDenied: return Self.error(4)
    case .featureUnavailable: return Self.error(10)
    case .busy: return Self.error(22)
    case .wrongThread: return Self.error(23)
    case .limit: return Self.error(32)
    case .outOfMemory: return Self.error(30)
    }
  }

  private static func createError(_ outcome: VirtualObjectCreateOutcome) -> CallResult {
    switch outcome {
    case .created(let handle): return CallResult(first: handle)
    case .invalid: return Self.error(1)
    case .accessDenied: return Self.error(4)
    case .featureUnavailable: return Self.error(10)
    case .limit: return Self.error(32)
    case .busy: return Self.error(22)
    case .outOfMemory: return Self.error(30)
    }
  }

  private func architecture(_ word: UInt64) -> GuestArchitecture? {
    switch word {
    case 1: .aarch64
    case 2: .x64
    case 3: .rv64
    default: nil
    }
  }

  private func interruptController(_ word: UInt64) -> GuestInterruptControllerKind? {
    switch word {
    case 1: .vGicv3Its
    case 2: .localApic
    case 3: .aiaImsic
    default: nil
    }
  }

  private func configuration(_ words: UnsafeBufferPointer<UInt64>) -> VirtualMachineConfiguration? {
    guard let architecture = architecture(words[0]),
      let controller = interruptController(words[1]),
      words[4] & ~UInt64(3) == 0
    else { return nil }
    return VirtualMachineConfiguration(
      architecture: architecture, interruptController: controller,
      addressBits: words[2], cpuFeatures: words[3],
      nested: words[4] & 1 != 0, confidential: words[4] & 2 != 0)
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }

    switch number {
    case TarwinCall.virtualMachineCreate:
      guard let configuration = configuration(words) else { return Self.error(1) }
      return Self.createError(context.createVirtualMachine(configuration))

    case TarwinCall.virtualMachineMap:
      guard words[5] != 0, words[5] <= 7 else { return Self.error(1) }
      return Self.withVirtualMachine(context: &context, name: words[0], need: TarwinRights.manage) {
        context, vm in
        Self.hvError(
          context.mapVirtualMachine(
            vm, memoryName: words[1], offset: words[2], length: words[3],
            guestAddress: words[4], permissions: words[5]))
      }

    case TarwinCall.virtualMachineUnmap:
      return Self.withVirtualMachine(context: &context, name: words[0], need: TarwinRights.manage) {
        context, vm in
        Self.hvError(context.unmapVirtualMachine(vm, guestAddress: words[1], length: words[2]))
      }

    case TarwinCall.virtualMachineDirtyLog:
      return dirtyLog(words)

    case TarwinCall.virtualMachineInjectInterrupt:
      let kind = words[1]
      guard kind <= 1, kind == 1 || (words[3] == 0 && words[4] == 0) else {
        return Self.error(1)
      }
      return Self.withVirtualMachine(context: &context, name: words[0], need: TarwinRights.signal) {
        context, vm in
        Self.hvError(
          context.injectVirtualMachineInterrupt(
            vm, kind: kind, first: words[2], second: words[3], third: words[4]))
      }

    case TarwinCall.virtualMachineAssignDevice:
      return Self.withVirtualMachine(context: &context, name: words[0], need: TarwinRights.manage) {
        context, vm in
        Self.hvError(context.assignDeviceToVirtualMachine(vm, slotName: words[1]))
      }

    case TarwinCall.virtualCpuCreate:
      return Self.withVirtualMachine(context: &context, name: words[0], need: TarwinRights.manage) {
        context, vm in
        Self.createError(context.createVirtualCpu(vm, index: words[1]))
      }

    case TarwinCall.virtualCpuRun:
      return run(words)

    case TarwinCall.virtualCpuRequestExit:
      return Self.withVirtualCpu(context: &context, name: words[0], need: TarwinRights.signal) {
        context, cpu in
        Self.hvError(context.requestVirtualCpuExit(cpu))
      }

    default:
      return Self.error(10)
    }
  }

  /// Resolve one VM handle inside the caller epoch and keep its object pin
  /// until the object operation finishes. The context is passed explicitly so
  /// the nonescaping operation cannot overlap Swift's exclusive access to the
  /// provider value.
  private static func withVirtualMachine(
    context: inout C, name: UInt64, need: UInt64,
    _ body: (inout C, UnsafePointer<ObjectHeader>) -> CallResult
  ) -> CallResult {
    switch context.inCallerEpoch({
      $0.pinWithinEpoch(name, kind: TarwinKind.virtualMachine, need: need)
    }) {
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    case .found(let grant):
      let result = body(&context, grant.header)
      grant.drop { context.retire($0) }
      return result
    }
  }

  private static func withVirtualCpu(
    context: inout C, name: UInt64, need: UInt64,
    _ body: (inout C, UnsafePointer<ObjectHeader>) -> CallResult
  ) -> CallResult {
    switch context.inCallerEpoch({
      $0.pinWithinEpoch(name, kind: TarwinKind.virtualCpu, need: need)
    }) {
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    case .found(let grant):
      let result = body(&context, grant.header)
      grant.drop { context.retire($0) }
      return result
    }
  }

  private mutating func dirtyLog(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let wordCount64 = words[4]
    guard wordCount64 != 0, wordCount64 <= UInt64(VirtualMachineCallWire.dirtyLogWordLimit),
      syscallTailInRange(
        words[3], wordCount64 * 8, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }

    return Self.withVirtualMachine(context: &context, name: words[0], need: TarwinRights.read) {
      context, vm in
      guard let pin = context.pinWords(
        at: words[3], count: Int(wordCount64), access: .writeToCaller)
      else { return Self.error(1) }
      defer { context.unpin(pin) }

      return withUnsafeTemporaryAllocation(
        of: UInt64.self, capacity: VirtualMachineCallWire.dirtyLogWordLimit
      ) { storage in
        let scratch = UnsafeMutableBufferPointer(rebasing: storage[..<Int(wordCount64)])
        let status = context.dirtyLogVirtualMachine(
          vm, guestAddress: words[1], length: words[2], into: scratch)
        guard status == .ok else { return Self.hvError(status) }
        for index in scratch.indices { scratch[index] = scratch[index].littleEndian }
        context.write(pin, from: UnsafeBufferPointer(scratch))
        return CallResult()
      }
    }
  }

  private mutating func run(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard syscallTailInRange(
      words[1], UInt64(VirtualMachineCallWire.exitWordCount) * 8,
      context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }

    return Self.withVirtualCpu(context: &context, name: words[0], need: TarwinRights.manage) {
      context, cpu in
      guard let pin = context.pinWords(
        at: words[1], count: VirtualMachineCallWire.exitWordCount, access: .writeToCaller)
      else { return Self.error(1) }
      defer { context.unpin(pin) }

      let outcome = context.runVirtualCpu(cpu)
      switch outcome {
      case .failure(let status):
        return Self.hvError(status)
      case .success(let record):
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: VirtualMachineCallWire.exitWordCount) { wire in
          guard encodeExit(record, into: wire) else { return Self.error(23) }
          for index in wire.indices { wire[index] = wire[index].littleEndian }
          context.write(pin, from: UnsafeBufferPointer(wire))
          return CallResult()
        }
      }
    }
  }
}

private func exitReasonWord(_ reason: GuestExit) -> UInt64 {
  switch reason {
  case .mmio: 1
  case .portIo: 2
  case .hypercall: 3
  case .systemRegister: 4
  case .wait: 5
  case .exception: 6
  case .debug: 7
  case .shutdown: 8
  case .reset: 9
  case .canceled: 10
  }
}

private func hypercallKindWord(_ kind: HypercallKind) -> UInt64 {
  switch kind {
  case .hvc: 1
  case .vmcall: 2
  case .vmmcall: 3
  case .sbiEcall: 4
  }
}

/// Serialize the fixed twelve-word private exit record:
///
/// 0 reason, 1 address, 2 width, 3 flags (bit zero means write), 4 data,
/// 5 target register, 6 port, 7 port flags, 8 port count, 9 port memory
/// address, 10 scalar OUT port data, 11 hypercall kind/immediate/AArch32.
///
/// Metadata is accepted only with its matching exit reason. This validation
/// keeps a malformed kernel composition from publishing ambiguous exit facts;
/// it is not a trust boundary against the kernel object implementation.
public func encodeExit(_ record: ExitRecord, into words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
  guard words.count == VirtualMachineCallWire.exitWordCount
  else { return false }
  for index in words.indices { words[index] = 0 }

  if record.portIO != nil && record.reason != .portIo { return false }
  if record.hypercall != nil && record.reason != .hypercall { return false }

  words[0] = exitReasonWord(record.reason)
  words[1] = record.address
  words[2] = record.width
  words[3] = record.write ? 1 : 0
  words[4] = record.data
  words[5] = record.registerIndex

  if let port = record.portIO {
    guard UInt64(port.port) == record.address, UInt64(port.width) == record.width,
      port.input != record.write, port.width == 1 || port.width == 2 || port.width == 4, port.count != 0,
      port.string || port.memoryAddress == 0,
      port.immediatePort == false || port.port <= 0xff,
      port.input || port.string || port.data == record.data,
      !port.input || port.data == 0,
      port.string || port.count == 1,
      !(port.string && port.immediatePort)
    else { return false }
    words[6] = UInt64(port.port)
    words[7] = UInt64(port.width)
      | (port.input ? UInt64(1) << 8 : 0)
      | (port.string ? UInt64(1) << 9 : 0)
      | (port.repeated ? UInt64(1) << 10 : 0)
      | (port.immediatePort ? UInt64(1) << 11 : 0)
    words[8] = port.count
    words[9] = port.memoryAddress
    words[10] = port.data
  }

  if let hypercall = record.hypercall {
    guard hypercall.immediate <= 0xffff else { return false }
    if hypercall.kind != .hvc {
      guard hypercall.immediate == 0, !hypercall.aarch32 else { return false }
    }
    words[11] = hypercallKindWord(hypercall.kind)
      | (hypercall.immediate << 8)
      | (hypercall.aarch32 ? UInt64(1) << 63 : 0)
  }
  return true
}

