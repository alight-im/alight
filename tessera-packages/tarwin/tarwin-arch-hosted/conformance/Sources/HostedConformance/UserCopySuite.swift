import TarwinABI
import TarwinSyscall

// The System calls suite's user-copy case (Tarwin.md section 34.1, second
// row; section 10.3 and Appendix A.3). It drives the production copy routines
// through a fault-injecting unprivileged-access primitive: byte-granular
// buffers, eight-byte argument words, exact zeroing of failed inputs, no
// speculative access outside the user range and dispatcher composition through
// UserCopyProvider.

private final class HostedUserCopyState {
  var bytes: [UInt64: UInt8] = [:]
  var faultReads: Set<UInt64> = []
  var faultWrites: Set<UInt64> = []
  var reads: [UInt64] = []
  var writes: [UInt64] = []
}

private struct HostedUserCopyPrimitive: UserCopyPrimitive {
  let state: HostedUserCopyState

  func loadUserByte(from address: UInt64) -> UInt8? {
    state.reads.append(address)
    guard !state.faultReads.contains(address) else { return nil }
    return state.bytes[address] ?? 0
  }

  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    state.writes.append(address)
    guard !state.faultWrites.contains(address) else { return false }
    state.bytes[address] = value
    return true
  }
}

private func seed(_ state: HostedUserCopyState, at address: UInt64, _ bytes: [UInt8]) {
  for (index, byte) in bytes.enumerated() {
    state.bytes[address + UInt64(index)] = byte
  }
}

private func bytes(_ state: HostedUserCopyState, at address: UInt64, count: Int) -> [UInt8] {
  (0..<count).map { state.bytes[address + UInt64($0)] ?? 0 }
}

private func seedWord(_ state: HostedUserCopyState, at address: UInt64, _ word: UInt64) {
  for index in 0..<8 {
    state.bytes[address + UInt64(index)] = UInt8(truncatingIfNeeded: word >> UInt64(index * 8))
  }
}

private func word(_ state: HostedUserCopyState, at address: UInt64) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    value |= UInt64(state.bytes[address + UInt64(index)] ?? 0) << UInt64(index * 8)
  }
  return value
}

/// Ordinary user buffers are byte granular. Misaligned copies preserve exact
/// bytes in both directions, and a zero-length copy is valid without touching
/// even an invalid address.
private func userByteCopyBehaviorHolds() -> Bool {
  let state = HostedUserCopyState()
  let primitive = HostedUserCopyPrimitive(state: state)
  let source = [UInt8](0..<19).map { UInt8($0 * 7 + 3) }
  seed(state, at: 0x4003, source)
  let destination = UnsafeMutableRawBufferPointer.allocate(byteCount: 19, alignment: 1)
  destination.initializeMemory(as: UInt8.self, repeating: 0xcc)
  defer { destination.deallocate() }
  guard copyBytesFromUser(
    from: 0x4003, into: destination, range: hostedUserRange, primitive: primitive),
    Array(UnsafeRawBufferPointer(destination)) == source
  else { return false }

  let output = source.map { $0 ^ 0xa5 }
  let written = output.withUnsafeBytes {
    copyBytesToUser(to: 0x5001, from: $0, range: hostedUserRange, primitive: primitive)
  }
  guard written, bytes(state, at: 0x5001, count: output.count) == output else { return false }

  let reads = state.reads.count
  let writes = state.writes.count
  let emptyRead = copyBytesFromUser(
    from: 0x10, into: UnsafeMutableRawBufferPointer(start: nil, count: 0),
    range: hostedUserRange, primitive: primitive)
  let emptyWrite = copyBytesToUser(
    to: 0x10, from: UnsafeRawBufferPointer(start: nil, count: 0),
    range: hostedUserRange, primitive: primitive)
  return emptyRead && emptyWrite && state.reads.count == reads && state.writes.count == writes
}

/// The range check is complete before the first unprivileged access. A failed
/// input copy zeroes the whole kernel destination, so no partial user prefix
/// can be mistaken for a valid argument structure.
private func userCopyRangeAndFailureAtomicityHold() -> Bool {
  let state = HostedUserCopyState()
  let primitive = HostedUserCopyPrimitive(state: state)
  seed(state, at: 0x4000, Array(repeating: 0x5a, count: 16))
  for address in [UInt64(0x3fff), 0x7ff1, 0x8000] {
    let destination = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 1)
    destination.initializeMemory(as: UInt8.self, repeating: 0xcc)
    let reads = state.reads.count
    let result = copyBytesFromUser(
      from: address, into: destination, range: hostedUserRange, primitive: primitive)
    let untouched = state.reads.count == reads
    destination.deallocate()
    guard !result, untouched else { return false }
  }

  state.faultReads.insert(0x4007)
  let destination = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 1)
  destination.initializeMemory(as: UInt8.self, repeating: 0xcc)
  defer { destination.deallocate() }
  let inputCopyFailed = !copyBytesFromUser(
    from: 0x4000, into: destination, range: hostedUserRange, primitive: primitive)
  let inputZeroed = Array(UnsafeRawBufferPointer(destination)).allSatisfy { $0 == 0 }
  guard inputCopyFailed, inputZeroed else { return false }

  state.faultWrites.insert(0x5004)
  let output = [UInt8](repeating: 0x31, count: 12)
  let writeResult = output.withUnsafeBytes {
    copyBytesToUser(to: 0x5000, from: $0, range: hostedUserRange, primitive: primitive)
  }
  return !writeResult
}

/// Syscall argument blocks are arrays of aligned little-endian words. A
/// misaligned or out-of-range block is refused before access; an input fault
/// zeroes every output word, while successful output writes use the same
/// little-endian contract.
private func userWordCopyBehaviorHolds() -> Bool {
  let state = HostedUserCopyState()
  let primitive = HostedUserCopyPrimitive(state: state)
  seedWord(state, at: 0x5000, 0x0123_4567_89ab_cdef)
  seedWord(state, at: 0x5008, 0xfedc_ba98_7654_3210)
  let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  words.initialize(repeating: 0xcccc)
  defer {
    words.deinitialize()
    words.deallocate()
  }
  guard copyWordsFromUser(
    from: 0x5000, into: words, range: hostedUserRange, primitive: primitive),
    words[0] == 0x0123_4567_89ab_cdef, words[1] == 0xfedc_ba98_7654_3210
  else { return false }

  let reads = state.reads.count
  guard !copyWordsFromUser(
    from: 0x5004, into: words, range: hostedUserRange, primitive: primitive),
    state.reads.count == reads
  else { return false }

  state.faultReads.insert(0x5008)
  words[0] = 0xcccc
  words[1] = 0xdddd
  guard !copyWordsFromUser(
    from: 0x5000, into: words, range: hostedUserRange, primitive: primitive),
    words[0] == 0, words[1] == 0
  else { return false }

  let sourceWords = [UInt64(0x1122_3344_5566_7788), 0x8877_6655_4433_2211]
  let copied = sourceWords.withUnsafeBufferPointer {
    copyWordsToUser(to: 0x6000, from: $0, range: hostedUserRange, primitive: primitive)
  }
  return copied && word(state, at: 0x6000) == sourceWords[0]
    && word(state, at: 0x6008) == sourceWords[1]
}

/// The composition adapter is the dispatcher's primitive-backed tail copy: a
/// domain provider receives exactly the register words followed by words read
/// through UserCopyProvider, never a user pointer or a copied raw byte span.
private func userCopyProviderCompositionHolds() -> Bool {
  let tail = UInt64(0x5000)
  var domain = HostedCallProvider(counts: [TarwinCall.memoryMap: 8], memory: [:])
  let state = HostedUserCopyState()
  seedWord(state, at: tail, 101)
  seedWord(state, at: tail + 8, 102)
  seedWord(state, at: tail + 16, 103)
  var provider = UserCopyProvider(
    domain: domain, primitive: HostedUserCopyPrimitive(state: state), userRange: hostedUserRange)
  let storage = syscallScratch()
  defer { releaseSyscallScratch(storage) }
  let outcome = dispatchCall(
    isa: .x64, savedPC: 0x1102, libraryCode: hostedLibraryCode,
    userRange: hostedUserRange, number: TarwinCall.memoryMap,
    registers: CallRegisters(1, 2, 3, 4, 5, tail), scratch: storage,
    provider: &provider)
  guard case .returned(let result) = outcome, result.status == 0 else { return false }
  domain = provider.domain
  return domain.copies.isEmpty && domain.invocations.count == 1
    && domain.invocations[0].words == [1, 2, 3, 4, 5, 101, 102, 103]
}

private func userCopyEvidence(
  _ rows: inout [String], _ failures: inout [String], behavior: String, passed: Bool
) {
  rows.append("system-calls\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if !passed { failures.append(behavior) }
}

/// Supplemental `hosted.syscall.user-copy-fault-isolation`: byte and word
/// copies, user-range preflight, input-fault zeroing and production dispatcher composition.
func makeUserCopyCase() -> HostedCase {
  HostedCase(
    key: "hosted.syscall.user-copy-fault-isolation", suite: HostedSuiteName.systemCalls,
    title: "fault-recoverable user copies and dispatcher composition"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      userCopyEvidence(
        &rows, &failures, behavior: "byte-granular-copy-and-zero-length",
        passed: userByteCopyBehaviorHolds())
      userCopyEvidence(
        &rows, &failures, behavior: "range-preflight-and-input-zeroing",
        passed: userCopyRangeAndFailureAtomicityHold())
      userCopyEvidence(
        &rows, &failures, behavior: "argument-word-alignment-and-endianness",
        passed: userWordCopyBehaviorHolds())
      userCopyEvidence(
        &rows, &failures, behavior: "provider-composed-tail-copy",
        passed: userCopyProviderCompositionHolds())
      if failures.isEmpty {
        return .passed(
          "user copies prefaulted ranges, zeroed failed inputs and composed the dispatcher tail copy",
          rows: rows)
      }
      return .failed(failures.joined(separator: ","), rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
