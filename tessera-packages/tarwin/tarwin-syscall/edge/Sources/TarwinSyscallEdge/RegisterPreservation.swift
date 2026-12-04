import TarwinABI
import TarwinSyscall

/// The architecture whose user register frame is being checked. This is the
/// conformance oracle's own spelling; it deliberately includes x64 even though
/// x64's frame is not one contiguous architectural register array.
public enum SyscallRegisterBank: UInt8, Equatable, Sendable {
  case aarch64 = 0
  case x64 = 1
  case rv64 = 2
}

public enum SyscallResultWord: UInt8, Equatable, Sendable {
  case status = 0
  case detail = 1
  case firstValue = 2
  case secondValue = 3
}

/// The first way a returned frame violates section 10.2 rules 1 or 3. Shape
/// is checked first, then every non-result register, then the four result
/// placements. Reporting one violation at a time keeps a kernel hot path free
/// of conformance bookkeeping while still making a counterexample exact.
public enum RegisterConformanceIssue: Equatable, Sendable {
  case wrongRegisterCount(bank: SyscallRegisterBank, expected: Int, actual: Int)
  case nonResultRegisterMutated(
    bank: SyscallRegisterBank, register: Int, before: UInt64, after: UInt64)
  case resultRegisterMismatch(
    bank: SyscallRegisterBank, register: Int, word: SyscallResultWord,
    expected: UInt64, actual: UInt64)
}

/// Check an aarch64 x0...x30 frame after a system call. x0 through x3 are the
/// four result words. Every other captured register, including argument
/// registers x4...x7 and call-number register x16, must be bit-for-bit what
/// user code supplied. xzr/sp is not part of the trap frame's 31 GPRs; the
/// stack pointer is preserved by the entry body outside this array oracle.
public func arm64RegisterConformanceIssue(
  before: [UInt64], after: [UInt64], result: CallResult
) -> RegisterConformanceIssue? {
  guard before.count == 31 else {
    return .wrongRegisterCount(bank: .aarch64, expected: 31, actual: before.count)
  }
  guard after.count == 31 else {
    return .wrongRegisterCount(bank: .aarch64, expected: 31, actual: after.count)
  }
  for index in 4..<31 where before[index] != after[index] {
    return .nonResultRegisterMutated(
      bank: .aarch64, register: index, before: before[index], after: after[index])
  }
  let expected = [result.status, result.detail, result.first, result.second]
  for index in 0..<4 where after[index] != expected[index] {
    return .resultRegisterMismatch(
      bank: .aarch64, register: index, word: SyscallResultWord(rawValue: UInt8(index))!,
      expected: expected[index], actual: after[index])
  }
  return nil
}

/// Check an rv64 x0...x31 frame. a0 through a3 (x10 through x13) are results;
/// every other register is preserved. x0 is included in the preservation scan:
/// a nonzero write to it is observable frame corruption even though a correct
/// privileged entry forces it back to zero before user return.
public func rv64RegisterConformanceIssue(
  before: [UInt64], after: [UInt64], result: CallResult
) -> RegisterConformanceIssue? {
  guard before.count == 32 else {
    return .wrongRegisterCount(bank: .rv64, expected: 32, actual: before.count)
  }
  guard after.count == 32 else {
    return .wrongRegisterCount(bank: .rv64, expected: 32, actual: after.count)
  }
  for index in 0..<32 where index < 10 || index > 13 {
    if before[index] != after[index] {
      return .nonResultRegisterMutated(
        bank: .rv64, register: index, before: before[index], after: after[index])
    }
  }
  let expected = [result.status, result.detail, result.first, result.second]
  for offset in 0..<4 {
    let index = 10 + offset
    if after[index] != expected[offset] {
      return .resultRegisterMismatch(
        bank: .rv64, register: index, word: SyscallResultWord(rawValue: UInt8(offset))!,
        expected: expected[offset], actual: after[index])
    }
  }
  return nil
}

/// The architectural register order used in x64 conformance evidence. This is
/// the encoding order, not the order fields happen to have in the saved frame.
public enum X64ArchitecturalRegister: Int, CaseIterable, Equatable, Sendable {
  case rax = 0
  case rcx = 1
  case rdx = 2
  case rbx = 3
  case rsp = 4
  case rbp = 5
  case rsi = 6
  case rdi = 7
  case r8 = 8
  case r9 = 9
  case r10 = 10
  case r11 = 11
  case r12 = 12
  case r13 = 13
  case r14 = 14
  case r15 = 15
}

public func x64FrameRegister(
  _ frame: X64SyscallFrame, _ register: X64ArchitecturalRegister
) -> UInt64 {
  switch register {
  case .rax: frame.rax
  case .rcx: frame.rcx
  case .rdx: frame.rdx
  case .rbx: frame.rbx
  case .rsp: frame.rsp
  case .rbp: frame.rbp
  case .rsi: frame.rsi
  case .rdi: frame.rdi
  case .r8: frame.r8
  case .r9: frame.r9
  case .r10: frame.r10
  case .r11: frame.r11
  case .r12: frame.r12
  case .r13: frame.r13
  case .r14: frame.r14
  case .r15: frame.r15
  }
}

/// Check an x64 syscall frame. rax, rdx, rsi and rdi carry status, detail and
/// the two value words. rcx and r11 are not general preservation evidence in
/// the kernel frame: the instruction itself uses them for return RIP and
/// flags, which is why LibTessera's stubs already treat them as clobbered.
/// Every other register — including argument registers r10, r8 and r9 — must
/// survive exactly.
public func x64RegisterConformanceIssue(
  before: X64SyscallFrame, after: X64SyscallFrame, result: CallResult
) -> RegisterConformanceIssue? {
  let preserved: [X64ArchitecturalRegister] = [
    .rbx, .rsp, .rbp, .r8, .r9, .r10, .r12, .r13, .r14, .r15,
  ]
  for register in preserved {
    let old = x64FrameRegister(before, register)
    let new = x64FrameRegister(after, register)
    if old != new {
      return .nonResultRegisterMutated(
        bank: .x64, register: register.rawValue, before: old, after: new)
    }
  }
  let placements: [(X64ArchitecturalRegister, SyscallResultWord, UInt64)] = [
    (.rax, .status, result.status),
    (.rdx, .detail, result.detail),
    (.rsi, .firstValue, result.first),
    (.rdi, .secondValue, result.second),
  ]
  for (register, word, expected) in placements {
    let actual = x64FrameRegister(after, register)
    if actual != expected {
      return .resultRegisterMismatch(
        bank: .x64, register: register.rawValue, word: word,
        expected: expected, actual: actual)
    }
  }
  return nil
}

/// Convenience classification for a port implementation: the registers an
/// architecture entry is allowed to write for a normally resumed call. A
/// terminal successful caller-exit call writes none because the caller does
/// not resume; that stronger edge is represented by `DispatchResult.stopCaller`.
public func syscallResultRegisterIndexes(isa: CallISA) -> [Int] {
  switch isa {
  case .aarch64: [0, 1, 2, 3]
  case .x64: [0, 2, 6, 7]
  case .rv64: [10, 11, 12, 13]
  }
}
