import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func exitPathNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// §23.8 scale evidence for the kernel half of an x64 MMIO round trip. The
/// hot path is fixed-cost: decode the stopped scalar MOV instruction, publish
/// its exact exit record and complete the serviced load into the same register
/// bank. Neither operation may scan memory mappings, prior exits or a growing
/// history list; after hundreds of thousands of exits the same work must cost
/// no more than it did at the start.
@Test func x64MMIOExitDecodeAndCompletionCostDoesNotGrowWithHistory() throws {
  // MOV EAX, [RBX]. The exact bytes matter because the hot path is decode,
  // not a fabricated exit record supplied by the test.
  let instruction: [UInt8] = [0x8b, 0x03]
  var registers = [UInt64](repeating: 0, count: 16)
  let batch = 20_000
  var times: [UInt64] = []
  var checksum: UInt64 = 0
  var completed: UInt64 = 0

  for round in 0..<10 {
    let start = exitPathNanoseconds()
    for iteration in 0..<batch {
      let history = UInt64(round * batch + iteration)
      let address = 0x10_0000 &+ (history & 0xfff) &* 16
      let decoded = X64MMIOAccess(
        qualification: 1 | (1 << 6), guestPhysicalAddress: address,
        instructionLength: nil, longMode: true, defaultOperand16: false,
        readGPR: { registers[Int($0)] },
        fetch: { offset in offset < UInt64(instruction.count) ? instruction[Int(offset)] : nil },
        registered: { _, _ in true })
      guard let decoded else {
        Issue.record("the scalar MOV MMIO access did not decode")
        return
      }
      let record = decoded.exit(readGPR: { registers[Int($0)] })
      guard record.reason == .mmio, !record.write, record.width == 4 else {
        Issue.record("the scalar MOV MMIO access decoded to the wrong exit shape")
        return
      }
      decoded.completeLoad(0x5a00_0000 &+ history) { index, word in
        registers[Int(index)] = word
      }
      checksum &+= record.address &+ UInt64(record.width) &+ registers[0]
      completed &+= 1
    }
    times.append(exitPathNanoseconds() - start)
  }

  print("x64 mmio decode+completion batch times (ns per \(batch)): \(times)")
  #expect(completed == 10 * UInt64(batch) && checksum != 0)
  let early = times[..<5].sorted()[2]
  let late = times[5...].sorted()[2]
  #expect(late <= max(early * 2, 2_000_000))
}

/// §23.8 scale evidence for a kernel-handled hypercall. An SVM VMMCALL is
/// classified architecturally and then answered through the paravirtual ABI
/// without leaving the kernel. The benchmark repeatedly handles kick calls
/// because they exercise the effect-producing path rather than the trivial
/// unsupported-call result; the operation remains one fixed-register decode
/// and one bounded decision regardless of how many earlier calls ran.
@Test func svmKernelHypercallCostDoesNotGrowWithHistory() throws {
  let cpuCount: UInt64 = 8
  let batch = 20_000
  var times: [UInt64] = []
  var kicks: UInt64 = 0
  var checksum: UInt64 = 0

  for round in 0..<10 {
    let start = exitPathNanoseconds()
    for iteration in 0..<batch {
      let history = UInt64(round * batch + iteration)
      guard let exit = svmHypercallExit(exitCode: 0x81), exit.hypercall?.kind == .vmmcall
      else {
        Issue.record("VMMCALL was not classified as the architectural hypercall")
        return
      }
      switch x64ParavirtualCall(
        rax: ParavirtualABI.x64Kick, rbx: 0, rcx: history % cpuCount, cpuCount: cpuCount)
      {
      case .kick(let target):
        kicks &+= 1
        checksum &+= target
      default:
        Issue.record("a valid paravirtual kick left the kernel-owned hypercall path")
        return
      }
    }
    times.append(exitPathNanoseconds() - start)
  }

  print("svm kernel hypercall batch times (ns per \(batch)): \(times)")
  #expect(kicks == 10 * UInt64(batch) && checksum != 0)
  let early = times[..<5].sorted()[2]
  let late = times[5...].sorted()[2]
  #expect(late <= max(early * 2, 2_000_000))
}
