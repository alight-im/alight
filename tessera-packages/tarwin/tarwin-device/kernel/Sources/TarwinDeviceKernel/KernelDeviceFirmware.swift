import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinObject
import TarwinSyscall

/// The firmware services of devices (Tarwin §19.2 `DeviceSlot.firmwareCall`):
/// ACPI methods and SCMI messages that trusted enumeration bound to one
/// device. Every function runs under the device lock with preemption
/// disabled, so none may sleep, allocate or reenter the device space.
public protocol DeviceFirmwareHardware {
  /// The mediated services of `node`: enumeration's immutable table, valid
  /// for as long as the node is in the registry. A driver names a service
  /// only by its index here. Power and reset methods the kernel serializes
  /// itself are never in it.
  func services(of node: RegistryNode) -> UnsafeBufferPointer<FirmwareService>
  /// Invoke service `service` of `node` with exactly its declared input
  /// words, on the firmware object enumeration bound and no other. The
  /// invocation is bounded: firmware that has not answered within the
  /// platform's bound is `uncertain`, and is never retried here.
  mutating func invoke(
    node: RegistryNode, lease: GroupLease, service: UInt32, input: UnsafeBufferPointer<UInt64>
  ) -> FirmwareInvocation
}

/// The firmware of a machine that mediates no service: every device's table
/// is empty, so every call is refused before anything is invoked.
public struct NoDeviceFirmware: DeviceFirmwareHardware {
  @_semantics("tarwin.context.any")
  public init() {}
  // Invariant: An empty buffer addresses nothing.
  @_semantics("tarwin.context.any")
  public func services(of node: RegistryNode) -> UnsafeBufferPointer<FirmwareService> {
    unsafe UnsafeBufferPointer(start: nil, count: 0)
  }
  @_semantics("tarwin.context.any")
  public mutating func invoke(
    node: RegistryNode, lease: GroupLease, service: UInt32, input: UnsafeBufferPointer<UInt64>
  ) -> FirmwareInvocation { .unsupported }
}

extension DeviceCallMachine where Firmware == NoDeviceFirmware {
  @_semantics("tarwin.context.any")
  public func firmware() -> NoDeviceFirmware { NoDeviceFirmware() }
}

extension KernelDeviceContext: FirmwareCallContext {
  /// `DeviceSlot.firmwareCall` (Tarwin §19.2). The caller's words are read
  /// and written with no lock held, so either copy may fault and be
  /// resolved like any other. The call is admitted under the device lock
  /// before its input is read, and again under the lock that then covers
  /// the invocation: a slot revoked, a device removed or a reset begun
  /// while the input was read never reaches firmware. While the kernel is
  /// moving the device between power states or resetting it, the call
  /// answers Busy and invokes nothing.
  // Invariant: `devices` and the process state are the pinned storage the
  // initializers were promised; the pinned header is referenced until its
  // grant is dropped. The input scratch is this frame's sixteen words, of
  // which a well-formed call names at most sixteen.
  public mutating func withLockedFirmwareCall(_ query: SlotFirmwareCallQuery) -> CallResult {
    let devices = unsafe self.devices
    let machine = calls.machine
    let owner = unsafe calls.process.pointee.koid
    switch pin({ _, reader in query.pin(reader) }) {
    case .invalidHandle: return failure(2)
    case .wrongType: return failure(3)
    case .accessDenied: return failure(4)
    case .found(let grant):
      let header = unsafe grant.header
      // Whether the call may reach firmware now, decided under the device
      // lock; `invoke` then runs under that same hold of the lock.
      func admitted(_ invoke: (RegistryNode, FirmwareAdmission) -> FirmwareOutcome?)
        -> FirmwareOutcome?
      {
        let answer: FirmwareOutcome?? = unsafe devices.pointee.withSlot(header) {
          lease, _, node, power, reset in
          let services = unsafe machine.firmware().services(of: node)
          let admission = unsafe query.admit(
            SlotFirmwareServices(slot: header, lease: lease, services: services), slot: header,
            owner: owner, permitted: { _ in true })
          if case .admitted = admission, reset.pending != nil || power?.pendingTarget != nil {
            return .failed(failure(22))
          }
          return invoke(node, admission)
        }
        // No answer at all: the lease was revoked or the device has gone.
        guard let answer else { return .failed(failure(70)) }
        return answer
      }
      var result: CallResult
      if !query.wellFormed {
        result = failure(1)
      } else if case .failed(let refusal) = admitted({ _, admission in
        if case .refused(let refusal) = admission { return .failed(refusal) }
        return nil
      }) {
        result = refusal
      } else {
        var input = InlineArray<16, UInt64>(repeating: 0)
        let count = query.inputWords
        let read =
          count == 0
          || withUnsafeMutableBytes(of: &input) { raw in
            let words = unsafe raw.assumingMemoryBound(to: UInt64.self)
            return unsafe calls.readWords(
              from: query.inputAddress,
              into: UnsafeMutableBufferPointer(rebasing: words[..<count]))
          }
        if !read {
          result = failure(1)
        } else {
          let outcome = withUnsafeBytes(of: &input) { raw in
            let words = unsafe raw.assumingMemoryBound(to: UInt64.self)
            return admitted { node, admission in
              switch admission {
              case .refused(let refusal): return .failed(refusal)
              case .admitted(let lease, let service, let entry):
                var firmware = machine.firmware()
                return unsafe query.settle(
                  firmware.invoke(
                    node: node, lease: lease, service: service,
                    input: UnsafeBufferPointer(rebasing: words[..<count])),
                  entry: entry)
              }
            }
          }
          switch outcome {
          case .failed(let refusal): result = refusal
          case nil: result = failure(70)
          case .completed(let output):
            let copied =
              output.count == 0
              || output.withWords { words in
                unsafe calls.writeBytes(to: query.outputAddress, from: UnsafeRawBufferPointer(words))
              }
            result = query.finish(copied: copied)
          }
        }
      }
      unsafe grant.drop { unsafe release($0) }
      return result
    }
  }
}
