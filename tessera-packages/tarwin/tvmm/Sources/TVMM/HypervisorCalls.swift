import TarwinABI
import TarwinSyscall

// §24.1: tvmm is "a system program written in Swift over the hypervisor
// API". This is that seam: every §23.3 call tvmm makes, encoded in the
// train's word layout, through one gate. On Tarwin the gate is LibTessera's
// system-call entry; nothing above this file knows a call number or a word
// position, and nothing below it knows a device model.

/// One system-call entry: a call number and its register words in, the
/// kernel's status and result words out. LibTessera's native gate has this
/// shape; hosted tests pass the kernel's own call dispatch.
public protocol TvmmCallGate: Sendable {
  func enter(number: UInt64, registers: CallRegisters) -> CallResult
}

/// Why the kernel refused a hypervisor call. Nothing changed in that case.
public enum TvmmHypervisorError: Error, Equatable, Sendable {
  case invalidArgument, invalidHandle, wrongType, accessDenied, unsupported
  case busy, badState, outOfMemory, limit
  /// A status this train's hypervisor calls do not define.
  case other(UInt32)

  init(code: UInt32) {
    switch code {
    case 1: self = .invalidArgument
    case 2: self = .invalidHandle
    case 3: self = .wrongType
    case 4: self = .accessDenied
    case 10: self = .unsupported
    case 22: self = .busy
    case 23: self = .badState
    case 30: self = .outOfMemory
    case 32: self = .limit
    default: self = .other(code)
    }
  }
}

/// `VirtualMachine.create`'s configuration (§23.3). The interrupt controller
/// follows from the architecture: each has exactly one in-kernel kind.
public struct TvmmMachineConfiguration: Sendable {
  public var architecture: MachineCpuArchitecture
  public var addressBits: UInt8
  public var cpuFeatures: UInt64
  public var nested: Bool
  public var confidential: Bool

  public init(
    architecture: MachineCpuArchitecture, addressBits: UInt8, cpuFeatures: UInt64,
    nested: Bool = false, confidential: Bool = false
  ) {
    self.architecture = architecture
    self.addressBits = addressBits
    self.cpuFeatures = cpuFeatures
    self.nested = nested
    self.confidential = confidential
  }
}

/// Guest access to a mapped range.
public struct TvmmGuestPermissions: OptionSet, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }
  public static let read = TvmmGuestPermissions(rawValue: 1)
  public static let write = TvmmGuestPermissions(rawValue: 2)
  public static let execute = TvmmGuestPermissions(rawValue: 4)
}

/// An interrupt for `VirtualMachine.injectInterrupt`: a line of the
/// in-kernel controller, or a message (an MSI's address and data, with the
/// requester the controller routes by).
public enum TvmmInterrupt: Equatable, Sendable {
  case line(UInt64)
  case message(first: UInt64, second: UInt64, third: UInt64)
}

public final class TvmmNativeHypervisor<Gate: TvmmCallGate>: TvmmHypervisorPort, Sendable {
  /// Dirty-bitmap words one call may return; a longer range is read in
  /// consecutive calls.
  public static var dirtyLogChunkWords: Int { 64 }

  private let gate: Gate
  public init(gate: Gate) { self.gate = gate }

  private func call(
    _ number: UInt64, _ a: UInt64 = 0, _ b: UInt64 = 0, _ c: UInt64 = 0, _ d: UInt64 = 0,
    _ e: UInt64 = 0, _ f: UInt64 = 0
  ) -> Result<UInt64, TvmmHypervisorError> {
    let result = gate.enter(number: number, registers: CallRegisters(a, b, c, d, e, f))
    return result.status == 0 ? .success(result.first) : .failure(.init(code: result.code))
  }

  private func done(_ result: Result<UInt64, TvmmHypervisorError>)
    -> Result<Void, TvmmHypervisorError>
  {
    result.map { _ in }
  }

  /// A new virtual machine; the handle is the caller's to close.
  public func createMachine(_ configuration: TvmmMachineConfiguration)
    -> Result<UInt64, TvmmHypervisorError>
  {
    let kind: UInt64
    switch configuration.architecture {
    case .aarch64: kind = 1
    case .x64: kind = 2
    case .rv64: kind = 3
    }
    let flags: UInt64 = (configuration.nested ? 1 : 0) | (configuration.confidential ? 2 : 0)
    return call(
      TarwinCall.virtualMachineCreate, kind, kind, UInt64(configuration.addressBits),
      configuration.cpuFeatures, flags)
  }

  /// Map `length` bytes of the memory object at `offset` into the guest at
  /// `guestAddress`. The memory handle must carry every right asked for.
  public func map(
    machine: UInt64, memory: UInt64, offset: UInt64, length: UInt64, guestAddress: UInt64,
    permissions: TvmmGuestPermissions
  ) -> Result<Void, TvmmHypervisorError> {
    done(
      call(
        TarwinCall.virtualMachineMap, machine, memory, offset, length, guestAddress,
        permissions.rawValue))
  }

  public func unmap(machine: UInt64, guestAddress: UInt64, length: UInt64)
    -> Result<Void, TvmmHypervisorError>
  {
    done(call(TarwinCall.virtualMachineUnmap, machine, guestAddress, length))
  }

  /// Read and clear the dirty bitmap of a page-aligned range, one bit per
  /// page of `pageSize`, lowest page in bit 0 of the first word. The range
  /// is read in bounded calls; `consume` receives each call's first guest
  /// address and words as soon as the kernel has handed them over, so a
  /// later failure never loses pages an earlier call already cleared.
  public func dirtyLog(
    machine: UInt64, guestAddress: UInt64, length: UInt64, pageSize: UInt64,
    _ consume: (UInt64, UnsafeBufferPointer<UInt64>) -> Void
  ) -> Result<Void, TvmmHypervisorError> {
    guard pageSize != 0, pageSize & (pageSize - 1) == 0, length != 0,
      guestAddress % pageSize == 0, length % pageSize == 0, length <= UInt64.max - guestAddress
    else { return .failure(.invalidArgument) }
    let chunkPages = UInt64(Self.dirtyLogChunkWords) * 64
    var failure: TvmmHypervisorError?
    withUnsafeTemporaryAllocation(of: UInt64.self, capacity: Self.dirtyLogChunkWords) { words in
      var address = guestAddress
      var pages = length / pageSize
      while pages != 0 {
        let take = min(pages, chunkPages)
        let count = Int((take + 63) / 64)
        for i in 0..<count { words[i] = 0 }
        if case .failure(let error) = call(
          TarwinCall.virtualMachineDirtyLog, machine, address, take * pageSize,
          UInt64(UInt(bitPattern: words.baseAddress)), UInt64(count))
        {
          failure = error
          return
        }
        consume(address, UnsafeBufferPointer(rebasing: words[0..<count]))
        address += take * pageSize
        pages -= take
      }
    }
    if let failure { return .failure(failure) }
    return .success(())
  }

  public func inject(machine: UInt64, _ interrupt: TvmmInterrupt)
    -> Result<Void, TvmmHypervisorError>
  {
    switch interrupt {
    case .line(let line):
      return done(call(TarwinCall.virtualMachineInjectInterrupt, machine, 0, line))
    case .message(let first, let second, let third):
      return done(
        call(TarwinCall.virtualMachineInjectInterrupt, machine, 1, first, second, third))
    }
  }

  /// Give the machine a device slot the caller holds a manage right on.
  public func assignDevice(machine: UInt64, slot: UInt64) -> Result<Void, TvmmHypervisorError> {
    done(call(TarwinCall.virtualMachineAssignDevice, machine, slot))
  }

  /// A new vCPU, to be run only by the calling thread.
  public func createCpu(machine: UInt64, index: UInt64) -> Result<UInt64, TvmmHypervisorError> {
    call(TarwinCall.virtualCpuCreate, machine, index)
  }

  // MARK: TvmmHypervisorPort

  public func registers(cpu: UInt64, set: UInt64, into words: UnsafeMutableBufferPointer<UInt64>)
    -> Bool
  {
    guard let base = words.baseAddress else { return false }
    let result = call(
      TarwinCall.virtualCpuGetRegisters, cpu, set, UInt64(UInt(bitPattern: base)),
      UInt64(words.count))
    if case .success = result { return true }
    return false
  }

  public func setRegisters(cpu: UInt64, set: UInt64, from words: UnsafeBufferPointer<UInt64>)
    -> Bool
  {
    guard let base = words.baseAddress else { return false }
    let result = call(
      TarwinCall.virtualCpuSetRegisters, cpu, set, UInt64(UInt(bitPattern: base)),
      UInt64(words.count))
    if case .success = result { return true }
    return false
  }

  /// Discover the exact count of the machine-sized selector-7 surface by
  /// bounded read probes. The kernel validates that the surface is offered
  /// before it validates the count: `.unsupported` is therefore definite,
  /// while `.invalidArgument` only rules out that candidate. A stopped-vCPU
  /// read changes no architectural state, and only the one exact candidate
  /// copies bytes. Exhausting every architectural count is evidence of a
  /// newer machine shape this tvmm does not know, not of an absent surface.
  public func vectorRegisterSetWordCount(
    cpu: UInt64, architecture: MachineCpuArchitecture
  ) -> TvmmVectorRegisterSetProbe {
    guard let counts = TvmmNativeContextLayout.architecture(architecture)?.vectorWordCounts,
      let maximum = counts.last
    else { return .unsupported }
    var storage = [UInt64](repeating: 0, count: maximum)
    return storage.withUnsafeMutableBufferPointer { words in
      guard let base = words.baseAddress else { return .unavailable }
      for count in counts {
        let result = call(
          TarwinCall.virtualCpuGetRegisters, cpu, TvmmRegisterSet.vectorUnit,
          UInt64(UInt(bitPattern: base)), UInt64(count))
        switch result {
        case .success(_):
          return .count(count)
        case .failure(.invalidArgument):
          continue
        case .failure(.unsupported):
          return .unsupported
        case .failure(_):
          return .unavailable
        }
      }
      return .unavailable
    }
  }

  public func run(cpu: UInt64, exit words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard words.count == TvmmExitWire.wordCount, let base = words.baseAddress else {
      return false
    }
    if case .success = call(TarwinCall.virtualCpuRun, cpu, UInt64(UInt(bitPattern: base))) {
      return true
    }
    return false
  }

  public func requestExit(cpu: UInt64) -> Bool {
    if case .success = call(TarwinCall.virtualCpuRequestExit, cpu) { return true }
    return false
  }
}
