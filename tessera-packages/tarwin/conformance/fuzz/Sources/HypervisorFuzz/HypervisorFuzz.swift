import FuzzCore
import TarwinABI
import TarwinHV
import TarwinHVCalls
import TarwinObject
import TarwinSyscall

/// Malformed-input harness for the hypervisor (Tarwin section 23): the
/// machine calls of section 23.3 as a VMM issues them, and the decoders that
/// turn a guest's trap state into the exit a VMM sees.
///
/// Input layout: byte 0 selects the path.
///
/// - 0: a machine call. Bytes pick the call, the handle named, the rights on
///   the machine and CPU handles and how the object layer answers; then come
///   six argument words and four words describing the exit `run` reports.
/// - 1: x64 port I/O exit state. 2: hypercall syndromes. 3: AArch64 data
///   abort. 4: RISC-V guest page fault. 5: x64 nested page fault. 6: guest
///   ranges, mappings and machine configurations.
///
/// The oracle follows a call through a recording object layer: an operation
/// may only run on the object the handle names, with the right the operation
/// needs, after its arguments passed; the caller's memory changes only by
/// exactly the result of a successful call.
public enum HypervisorFuzz: FuzzTarget {
  public static let name = "hypervisor"
  public static let surface = "hypervisor-machine-calls"
  public static let maximumInputBytes = 160
  public static let failureVocabulary = [
    "fixture-refused", "operation-on-wrong-object", "operation-without-right",
    "operation-through-bad-handle", "operation-with-bad-arguments", "operation-arguments-changed",
    "valid-call-refused", "status-hides-outcome", "failure-published-handle",
    "pinned-outside-user-range", "pin-leaked", "wrote-without-pin", "operation-before-pin",
    "caller-memory-changed-on-failure", "result-outside-buffer", "dirty-log-differs",
    "exit-record-differs", "ambiguous-exit-published", "port-exit-inconsistent",
    "hypercall-exit-inconsistent", "mmio-accepted-unregistered", "mmio-fields-differ",
    "mmio-misaligned", "mmio-data-exceeds-width", "load-wrote-wrong-register",
    "fetched-outside-instruction", "range-accepted-wrongly", "range-refused-wrongly",
    "configuration-accepted-wrongly",
  ]

  static let calls: [UInt64] = [
    TarwinCall.virtualMachineCreate, TarwinCall.virtualMachineMap, TarwinCall.virtualMachineUnmap,
    TarwinCall.virtualMachineDirtyLog, TarwinCall.virtualMachineInjectInterrupt,
    TarwinCall.virtualMachineAssignDevice, TarwinCall.virtualCpuCreate, TarwinCall.virtualCpuRun,
    TarwinCall.virtualCpuRequestExit,
  ]

  // MARK: seeds

  static func call(
    _ index: UInt8, handle: UInt8 = 0, machineRights: UInt8 = 7, cpuRights: UInt8 = 7,
    answer: UInt8 = 0, exit: UInt8 = 0, _ words: [UInt64], exitWords: [UInt64] = []
  ) -> [UInt8] {
    var writer = FuzzWriter()
    for byte in [0, index, handle, machineRights, cpuRights, answer, exit] as [UInt8] { writer.u8(byte) }
    for index in 0..<6 { writer.u64(index < words.count ? words[index] : 0) }
    for word in exitWords { writer.u64(word) }
    return writer.bytes
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    out.append(call(0, [1, 1, 40, 0, 0]))
    out.append(call(0, [2, 2, 48, 3, 1]))
    out.append(call(0, [3, 3, 39, 0, 2]))
    out.append(call(0, [1, 2, 40, 0, 0]))
    out.append(call(0, answer: 3, [1, 1, 40, 0, 0]))
    out.append(call(1, [0, 0x55, 0, 0x4000, 0x8000_0000, 3]))
    out.append(call(1, machineRights: 1, [0, 0x55, 0, 0x4000, 0x8000_0000, 3]))
    out.append(call(1, handle: 1, [0, 0x55, 0, 0x4000, 0x8000_0000, 3]))
    out.append(call(1, handle: 2, [0x0d00_0000_0010_0001, 0x55, 0, 0x4000, 0x8000_0000, 3]))
    out.append(call(1, [0, 0x55, 0, 0x4000, 0x8000_0000, 8]))
    out.append(call(2, [0, 0x8000_0000, 0x4000]))
    out.append(call(2, answer: 2, [0, 0x8000_0000, 0x4000]))
    out.append(call(3, [0, 0x8000_0000, 0x10_0000, 0x2000, 4]))
    out.append(call(3, [0, 0x8000_0000, 0x10_0000, 0x2100, 32]))
    out.append(call(3, [0, 0x8000_0000, 0x10_0000, 0x2100, 33]))
    out.append(call(3, [0, 0x8000_0000, 0x10_0000, 0x3ff8, 2]))
    out.append(call(3, [0, 0x8000_0000, 0x10_0000, 0x2000, 65]))
    out.append(call(3, answer: 1, [0, 0x8000_0000, 0x10_0000, 0x2000, 4]))
    out.append(call(3, answer: 16, [0, 0x8000_0000, 0x10_0000, 0x2000, 4]))
    out.append(call(3, machineRights: 6, [0, 0x8000_0000, 0x10_0000, 0x2000, 4]))
    out.append(call(4, [0, 0, 33, 0, 0]))
    out.append(call(4, [0, 1, 0xfee0_0000, 0x41, 9]))
    out.append(call(4, [0, 0, 33, 1, 0]))
    out.append(call(4, [0, 2, 33, 0, 0]))
    out.append(call(5, [0, 0x0d00_0000_0010_0003]))
    out.append(call(6, [0, 3]))
    out.append(call(6, answer: 4, [0, 3]))
    out.append(call(8, [0]))
    out.append(call(8, cpuRights: 4, [0]))
    out.append(call(8, handle: 1, [0]))
    out.append(call(9, [0x1234]))
    for exit in 0..<8 as Range<UInt8> {
      out.append(
        call(7, exit: exit, [0, 0x2040],
          exitWords: [0x9000_0000, UInt64(exit == 2 ? 0x03f8_0000 : 0x5a00_0002), 0xabcd, 3]))
    }
    out.append(call(7, [0, 0x21a8]))
    out.append(call(7, [0, 0x2001]))
    out.append(call(7, cpuRights: 3, [0, 0x2040]))
    func words(_ mode: UInt8, _ values: [UInt64], tail: [UInt8] = []) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(mode)
      for value in values { writer.u64(value) }
      writer.append(tail)
      return writer.bytes
    }
    out.append(words(1, [0x03f8_0000, 0x41, 0, 0]))
    out.append(words(1, [0x03f8_0008 | 1, 0, 0, 0]))
    out.append(words(1, [0x0060_0040, 0x1234, 0, 0]))
    out.append(words(1, [0x03f8_0030 | 8, 0, 16, 0x7000]))
    out.append(words(1, [0x03f8_0002, 0, 0, 0]))
    out.append(words(2, [0x5a00_1234, 18, 0x81, 10]))
    out.append(words(2, [0x4a00_0001, 17, 0x80, 9]))
    out.append(words(2, [0x5a01_0000, 0, 0, 0]))
    // Data abort, ISV set: 32-bit store from x3, then a 64-bit load into x7.
    out.append(words(3, [0x9300_0000 | 0x0080_0000 | 0x0003_0000 | 0x40 | 7, 0x1008, 0x0900_0000 >> 8, 0xfeed_f00d, 1]))
    out.append(words(3, [0x9300_0000 | 0x00c0_0000 | 0x0007_0000 | 0x8000 | 6, 0x1010, 0x0900_0000 >> 8, 0xfeed_f00d, 1]))
    out.append(words(3, [0x9300_0000 | 0x0080_0000 | 0x0003_0000 | 0x40 | 7, 0x1008, 0x0900_0000 >> 8, 0, 0]))
    // sw x5, 0(x0) reported as a transformed instruction; then a fetched lw.
    out.append(words(4, [23, 0xc0, 0x1000_0000, 0x1000_0000 >> 2, 0x0050_2023, 0x8000_0000, 0, 0x77, 1]))
    out.append(words(4, [21, 0xc0, 0x1000_0000, 0x1000_0000 >> 2, 0, 0x8000_0000, 0, 0x1000_0000, 1], tail: [0x83, 0xa2, 0x02, 0x00]))
    // mov [rax], ecx and mov ecx, [rax] at a registered address.
    out.append(words(5, [0x42, 0xfee0_00b0, 2, 0x1234_5678, 3], tail: [0x89, 0x08]))
    out.append(words(5, [0x41, 0xfee0_00b0, 2, 0x1234_5678, 3], tail: [0x8b, 0x08]))
    out.append(words(5, [0x41, 0xfee0_00b0, 3, 0x1234_5678, 3], tail: [0x48, 0x8b, 0x08]))
    out.append(words(6, [0x8000_0000, 0x4000, 0x1_0000_0000, 4096, 0, 0x4000, 3, 7]))
    out.append(words(6, [0x8000_0000, 0x4000, 0x1_0000_0000, 16384, 0x4000, 0x8000, 4, 7]))
    out.append(words(6, [0x8000_0100, 0x4000, 0x1_0000_0000, 4096, 0, 0x4000, 3, 7]))
    out.append(words(6, [0xffff_ffff_ffff_f000, 0x2000, .max, 4096, 0, 0x4000, 3, 3]))
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    switch reader.u8() % 7 {
    case 0: return machineCall(&reader)
    case 1: return portExit(&reader)
    case 2: return hypercalls(&reader)
    case 3: return armAbort(&reader)
    case 4: return riscvFault(&reader)
    case 5: return x64Fault(&reader)
    default: return ranges(&reader)
    }
  }

  // MARK: machine calls

  static func rights(_ selector: UInt8) -> UInt64 {
    var out: UInt64 = 0
    if selector & 1 != 0 { out |= TarwinRights.read }
    if selector & 2 != 0 { out |= TarwinRights.signal }
    if selector & 4 != 0 { out |= TarwinRights.manage }
    return out == 0 ? TarwinRights.read : out
  }

  static let statuses: [HvError] = [
    .ok, .invalid, .accessDenied, .featureUnavailable, .busy, .wrongThread, .limit, .outOfMemory,
  ]

  /// The exit `run` reports, and whether it is one a VMM can interpret.
  static func exitRecord(_ selector: UInt8, _ w: [UInt64]) -> (Result<ExitRecord, HvError>, wellFormed: Bool) {
    func plain(_ reason: GuestExit) -> ExitRecord {
      ExitRecord(reason: reason, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
    }
    let port = X64PortIOInfo(
      port: 0x3f8, width: 1, input: false, string: false, repeated: false, immediatePort: false,
      count: 1, memoryAddress: 0, data: 0x41)
    switch selector % 8 {
    case 0: return (.success(plain(.shutdown)), true)
    case 1:
      let width = UInt64(1) << (w[3] & 3)
      let write = w[3] & 4 != 0
      let mask = UInt64.max >> ((8 - width) * 8)
      return (
        .success(
          ExitRecord(
            reason: .mmio, address: w[0], width: width, write: write, data: write ? w[2] & mask : 0,
            registerIndex: (w[3] >> 4) & 31)), true
      )
    case 2:
      if let record = x64PortIOExit(qualification: w[1], rax: w[2], rcx: w[3], memoryAddress: w[0]) {
        return (.success(record), true)
      }
      return (.success(plain(.wait)), true)
    case 3:
      if let record = armHypercallExit(esr: w[1]) { return (.success(record), true) }
      return (.success(plain(.canceled)), true)
    case 4:
      return (
        .success(
          ExitRecord(
            reason: .mmio, address: 0x3f8, width: 1, write: true, data: 0x41, registerIndex: 0,
            portIO: port)), false
      )
    case 5:
      return (
        .success(
          ExitRecord(
            reason: .wait, address: 0, width: 0, write: false, data: 0, registerIndex: 0,
            hypercall: HypercallInfo(kind: .vmcall, immediate: 0))), false
      )
    case 6: return (.failure(statuses[Int(w[3] % 7) + 1]), true)
    default:
      let reasons: [GuestExit] = [.systemRegister, .wait, .exception, .debug, .reset, .canceled]
      return (.success(plain(reasons[Int(w[3] % 6)])), true)
    }
  }

  static func machineCall(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    let selector = Int(reader.u8() % 10)
    let handleChoice = reader.u8() % 4
    let machineRights = rights(reader.u8())
    let cpuRights = rights(reader.u8())
    let answer = reader.u8()
    let exitChoice = reader.u8()
    var w = (0..<6).map { _ in reader.u64() }
    let exitWords = (0..<4).map { _ in reader.u64() }
    let (runOutcome, exitWellFormed) = exitRecord(exitChoice, exitWords)

    var result = FuzzEvaluation(outcome: "call")
    let evaluated: Void? = withMachines(machineRights: machineRights, cpuRights: cpuRights) {
      provider, machineName, cpuName, memory in
      let number = selector < 9 ? calls[selector] : w[0]
      let onCpu = selector == 7 || selector == 8
      let named = selector != 0 && selector < 9
      // Which handle the call names.
      var handleIsRight = true
      if named {
        switch handleChoice {
        case 0: w[0] = onCpu ? cpuName : machineName
        case 1:
          w[0] = onCpu ? machineName : cpuName
          handleIsRight = false
        case 2: handleIsRight = w[0] == (onCpu ? cpuName : machineName)
        default:
          w[0] = (onCpu ? cpuName : machineName) ^ (UInt64(1) << (w[0] % 64))
          handleIsRight = false
        }
      }
      provider.context.status = statuses[Int(answer & 7)]
      provider.context.failPin = answer & 16 != 0
      provider.context.runOutcome = runOutcome
      let handle: UInt64 = 0x4d00_0000_0000_0077
      let createOutcomes: [VirtualObjectCreateOutcome] = [
        .created(handle), .invalid, .accessDenied, .featureUnavailable, .limit, .busy, .outOfMemory,
        .created(handle),
      ]
      provider.context.createOutcome = createOutcomes[Int(answer & 7)]
      let objectSucceeds = answer & 7 == 0 || (answer & 7 == 7 && (selector == 0 || selector == 6))

      // The section 23.3 call as this harness reads it: what must run, with
      // which arguments, needing which right on which object.
      var expected: MachineOperation?
      var need: UInt64 = 0
      var argumentsValid = true
      var buffer: (address: UInt64, words: UInt64)?
      switch selector {
      case 0:
        let pairs = (w[0] == 1 && w[1] == 1) || (w[0] == 2 && w[1] == 2) || (w[0] == 3 && w[1] == 3)
        argumentsValid = pairs && w[2] >= 1 && w[2] <= 63 && w[4] <= 3
        expected = .createMachine(bits: w[2], features: w[3], nested: w[4] & 1 != 0, confidential: w[4] & 2 != 0)
      case 1:
        argumentsValid = w[5] >= 1 && w[5] <= 7
        need = TarwinRights.manage
        expected = .map(memory: w[1], offset: w[2], length: w[3], guest: w[4], permissions: w[5])
      case 2:
        need = TarwinRights.manage
        expected = .unmap(guest: w[1], length: w[2])
      case 3:
        argumentsValid = w[4] >= 1 && w[4] <= 64
        need = TarwinRights.read
        buffer = (w[3], w[4])
        expected = .dirtyLog(guest: w[1], length: w[2], words: Int(truncatingIfNeeded: w[4]))
      case 4:
        argumentsValid = w[1] == 1 || (w[1] == 0 && w[3] == 0 && w[4] == 0)
        need = TarwinRights.signal
        expected = .inject(kind: w[1], first: w[2], second: w[3], third: w[4])
      case 5:
        need = TarwinRights.manage
        expected = .assign(slot: w[1])
      case 6:
        need = TarwinRights.manage
        expected = .createCpu(index: w[1])
      case 7:
        need = TarwinRights.manage
        buffer = (w[1], 12)
        expected = .run
      case 8:
        need = TarwinRights.signal
        expected = .requestExit
      default:
        expected = nil
      }
      let held = onCpu ? cpuRights : machineRights
      let rightHeld = need == 0 || held & need == need
      var bufferInUserRange = true
      var bufferMapped = true
      if let buffer, argumentsValid {
        let bytes = buffer.words * 8
        let low = provider.context.userRange.lowerBound
        let high = provider.context.userRange.upperBound
        bufferInUserRange =
          buffer.address % 8 == 0 && buffer.address >= low && buffer.address < high
          && bytes <= high - buffer.address
        bufferMapped =
          bufferInUserRange && !provider.context.failPin && buffer.address >= MachineRecorder.bufferBase
          && (buffer.address - MachineRecorder.bufferBase) / 8 + buffer.words <= 64
      }
      let mustRun =
        expected != nil && argumentsValid && (!named || (handleIsRight && rightHeld))
        && bufferInUserRange && bufferMapped

      var registers = CallRegisters()
      for index in 0..<6 { registers[index] = w[index] }
      let dispatched = withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 8) { scratch in
        dispatchCall(
          isa: .aarch64, savedPC: 0x8004, libraryCode: 0x8000..<0x9000,
          userRange: provider.context.userRange, number: number, registers: registers,
          scratch: scratch, provider: &provider)
      }
      guard case .returned(let outcome) = dispatched else {
        result.fail("status-hides-outcome")
        return
      }
      let context = provider.context
      let ran = context.operations

      result.require(!context.wrongObject, "operation-on-wrong-object")
      result.require(!context.pinOutsideUserRange, "pinned-outside-user-range")
      result.require(context.pinsHeld == 0, "pin-leaked")
      result.require(!context.wroteWithoutPin, "wrote-without-pin")
      result.require(!context.operationWithoutPin, "operation-before-pin")
      result.require(ran.count <= 1, "operation-arguments-changed")
      if !ran.isEmpty {
        result.require(argumentsValid && expected != nil, "operation-with-bad-arguments")
        result.require(!named || handleIsRight, "operation-through-bad-handle")
        result.require(!named || !handleIsRight || rightHeld, "operation-without-right")
        if let expected, argumentsValid { result.require(ran[0] == expected, "operation-arguments-changed") }
      }
      result.require(!mustRun || !ran.isEmpty, "valid-call-refused")

      // The status tells the caller what happened.
      var succeeded = !ran.isEmpty && objectSucceeds
      if selector == 7 {
        if case .success = runOutcome { succeeded = !ran.isEmpty && exitWellFormed } else { succeeded = false }
        if !exitWellFormed { result.require(outcome.status != 0, "ambiguous-exit-published") }
      }
      result.require((outcome.status == 0) == succeeded, "status-hides-outcome")
      if selector == 0 || selector == 6 {
        result.require(outcome.first == (succeeded ? handle : 0), "failure-published-handle")
      }

      // The caller's memory holds exactly the result, or is untouched.
      var image = [UInt64](repeating: 0xeeee_eeee_eeee_eeee, count: 64)
      if succeeded, let buffer, selector == 3 || selector == 7 {
        let first = Int((buffer.address - MachineRecorder.bufferBase) / 8)
        if selector == 3 {
          for index in 0..<Int(buffer.words) { image[first + index] = dirtyPattern(index) }
          result.require(Array(memory) == image, "dirty-log-differs")
        } else if case .success(let record) = runOutcome {
          let seen = Array(memory[first..<first + 12])
          for index in 0..<12 { image[first + index] = seen[index] }
          result.require(Array(memory) == image, "result-outside-buffer")
          checkExitWords(seen, record, &result)
        }
      } else {
        result.require(Array(memory) == image, "caller-memory-changed-on-failure")
      }

      result.outcome = ran.isEmpty ? "call-refused" : succeeded ? "call-completed" : "call-failed"
      result.edge("outcome:" + result.outcome)
      result.edge("call:\(selector):\(result.outcome):status:\(outcome.status & 0xff)")
      result.edge("call:\(selector):handle:\(named ? Int(handleChoice) : -1):right:\(rightHeld):valid:\(argumentsValid)")
      if selector == 7 { result.edge("run:exit:\(exitChoice % 8):\(result.outcome)") }
      if buffer != nil { result.edge("buffer:\(selector):in-range:\(bufferInUserRange):mapped:\(bufferMapped)") }
    }
    if evaluated == nil { result.fail("fixture-refused") }
    return result
  }

  /// The exit record as the VMM reads it from its buffer.
  static func checkExitWords(_ words: [UInt64], _ record: ExitRecord, _ result: inout FuzzEvaluation) {
    var same =
      words[0] != 0 && words[1] == record.address && words[2] == record.width
      && (words[3] & 1 != 0) == record.write && words[4] == record.data
      && words[5] == record.registerIndex
    if let port = record.portIO {
      same =
        same && words[6] == UInt64(port.port) && words[7] & 0xff == UInt64(port.width)
        && words[8] == port.count && words[9] == port.memoryAddress && words[10] == port.data
    } else {
      same = same && words[6...10].allSatisfy { $0 == 0 }
    }
    same = same && (words[11] != 0) == (record.hypercall != nil)
    // Different reasons must not look alike.
    var other = [UInt64](repeating: 0, count: 12)
    let reference = ExitRecord(
      reason: record.reason == .shutdown ? .reset : .shutdown, address: 0, width: 0, write: false,
      data: 0, registerIndex: 0)
    let encoded = other.withUnsafeMutableBufferPointer { encodeExit(reference, into: $0) }
    same = same && encoded && other[0] != words[0]
    result.require(same, "exit-record-differs")
  }

  // MARK: exit decoders

  static func portExit(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    let qualification = reader.u64()
    let rax = reader.u64()
    let rcx = reader.u64()
    let memory = reader.u64()
    // Exit qualification for I/O instructions: size in bits 2:0, direction
    // in 3, string in 4, REP in 5, immediate operand in 6, port in 31:16.
    let size = qualification & 7
    let input = qualification & 8 != 0
    let string = qualification & 16 != 0
    let reservedClear = qualification >> 32 == 0 && qualification & 0xff80 == 0
    guard let record = x64PortIOExit(qualification: qualification, rax: rax, rcx: rcx, memoryAddress: memory)
    else {
      var result = FuzzEvaluation(outcome: "port-refused")
      let plainScalar = reservedClear && [0, 1, 3].contains(size) && qualification & 0x70 == 0
      result.require(!plainScalar, "port-exit-inconsistent")
      return result
    }
    var result = FuzzEvaluation(outcome: "port-accepted")
    let width = size + 1
    let mask = UInt64.max >> ((8 - min(width, 8)) * 8)
    var same = reservedClear && [1, 2, 4].contains(width) && record.reason == .portIo
    same = same && record.address == (qualification >> 16) & 0xffff && record.width == width
    same = same && record.write == !input
    same = same && record.data == (!input && !string ? rax & mask : 0)
    if let port = record.portIO {
      same = same && UInt64(port.port) == record.address && port.input == input && port.string == string
      same = same && port.count >= 1 && (string || port.count == 1) && (string || port.memoryAddress == 0)
      same = same && (!string || port.memoryAddress == memory)
    } else {
      same = false
    }
    result.require(same, "port-exit-inconsistent")
    // What the decoder produced is something `run` can report.
    var wire = [UInt64](repeating: 0, count: 12)
    result.require(wire.withUnsafeMutableBufferPointer { encodeExit(record, into: $0) }, "port-exit-inconsistent")
    result.edge("port:in:\(input):string:\(string):rep:\(qualification & 32 != 0):width:\(width)")
    return result
  }

  static func hypercalls(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    let esr = reader.u64()
    let vmx = reader.u64()
    let svm = reader.u64()
    let cause = reader.u64()
    var result = FuzzEvaluation(outcome: "hypercall")
    func check(_ record: ExitRecord?, _ expected: Bool, _ kind: HypercallKind, _ immediate: UInt64, _ narrow: Bool) {
      guard let record else {
        result.require(!expected, "hypercall-exit-inconsistent")
        return
      }
      result.edge("hypercall:\(kind)")
      let info = record.hypercall
      result.require(
        expected && record.reason == .hypercall && info?.kind == kind && info?.immediate == immediate
          && info?.aarch32 == narrow, "hypercall-exit-inconsistent")
      var wire = [UInt64](repeating: 0, count: 12)
      result.require(wire.withUnsafeMutableBufferPointer { encodeExit(record, into: $0) }, "hypercall-exit-inconsistent")
    }
    // ESR_EL2: class in bits 31:26 (0x16 HVC from AArch64, 0x12 from
    // AArch32), 32-bit instruction length bit, immediate in bits 15:0.
    let exceptionClass = (esr >> 26) & 63
    let canonical = esr >> 32 == 0 && esr & (1 << 25) != 0 && esr & 0x01ff_0000 == 0
    let arm = armHypercallExit(esr: esr)
    if exceptionClass == 0x16 || exceptionClass == 0x12 {
      if canonical || arm != nil { check(arm, canonical || arm != nil, .hvc, esr & 0xffff, exceptionClass == 0x12) }
      result.require(!canonical || arm != nil, "hypercall-exit-inconsistent")
    } else {
      result.require(arm == nil, "hypercall-exit-inconsistent")
    }
    check(vmxHypercallExit(basicReason: vmx), vmx == 18, .vmcall, 0, false)
    check(svmHypercallExit(exitCode: svm), svm == 0x81, .vmmcall, 0, false)
    check(rvHypercallExit(cause: cause), cause == 10, .sbiEcall, 0, false)
    return result
  }

  /// Checks shared by the three MMIO decoders once one accepted a fault.
  static func checkAccess(
    _ record: ExitRecord, address: UInt64, width: UInt64, write: Bool, register: UInt64,
    consulted: [(UInt64, UInt64)], registered: Bool, _ result: inout FuzzEvaluation
  ) {
    result.require(registered && consulted.contains { $0 == (address, width) }, "mmio-accepted-unregistered")
    result.require([1, 2, 4, 8].contains(width), "mmio-fields-differ")
    result.require(width != 0 && address % max(width, 1) == 0 || width > 8, "mmio-misaligned")
    result.require(
      record.reason == .mmio && record.address == address && record.width == width
        && record.write == write && record.registerIndex == register && record.portIO == nil
        && record.hypercall == nil, "mmio-fields-differ")
    let mask = width >= 8 ? UInt64.max : (UInt64(1) << (width * 8)) - 1
    result.require(record.data & ~mask == 0 && (write || record.data == 0), "mmio-data-exceeds-width")
    result.edge("mmio:write:\(write):width:\(width)")
  }

  static func armAbort(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    let esr = reader.u64()
    let far = reader.u64()
    let hpfar = reader.u64()
    let value = reader.u64()
    let registered = reader.u64() & 1 != 0
    var consulted: [(UInt64, UInt64)] = []
    guard
      let access = ArmMMIOAccess(
        esr: esr, far: far, hpfar: hpfar,
        registered: {
          consulted.append(($0, $1))
          return registered
        })
    else { return FuzzEvaluation(outcome: "arm-mmio-refused") }
    var result = FuzzEvaluation(outcome: "arm-mmio-accepted")
    // Data abort from a lower level with a valid syndrome: access size in
    // bits 23:22, register in 20:16, write in bit 6; the page of the fault
    // comes from HPFAR_EL2 and the offset from FAR_EL2. Page-number bits
    // above the guest's address space are the hardware's to report, so only
    // the bits inside it are compared.
    result.require(
      (esr >> 26) & 63 == 0x24 && esr & (1 << 24) != 0 && access.width == 1 << ((esr >> 22) & 3)
        && access.register == (esr >> 16) & 31 && access.write == (esr & 0x40 != 0)
        && access.address & 0xfff == far & 0xfff && access.address >> 12 == (hpfar >> 4) & 0xff_ffff,
      "mmio-fields-differ")
    let record = access.exit(readGPR: { $0 == 31 ? 0xdead_dead_dead_dead : value })
    checkAccess(
      record, address: access.address, width: access.width, write: access.write,
      register: access.register, consulted: consulted, registered: registered, &result)
    if access.write && access.register == 31 { result.require(record.data == 0, "mmio-fields-differ") }
    checkLoad(write: access.write, register: access.register, discard: 31, width: access.width, value: value, &result) {
      access.completeLoad(value, writeGPR: $0)
    }
    return result
  }

  /// A completed load writes the one target register, once, with the device
  /// value in its low bytes; a store writes none.
  static func checkLoad(
    write: Bool, register: UInt64, discard: UInt64, width: UInt64, value: UInt64,
    _ result: inout FuzzEvaluation, _ complete: ((UInt64, UInt64) -> Void) -> Void
  ) {
    var written: [(UInt64, UInt64)] = []
    complete { written.append(($0, $1)) }
    let mask = width >= 8 ? UInt64.max : (UInt64(1) << (width * 8)) - 1
    if write || register == discard {
      result.require(written.isEmpty, "load-wrote-wrong-register")
    } else {
      result.require(
        written.count == 1 && written[0].0 == register && written[0].1 & mask == value & mask,
        "load-wrote-wrong-register")
    }
  }

  static func riscvFault(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    let cause = reader.u64()
    let hstatus = reader.u64()
    let stval = reader.u64()
    let htval = reader.u64()
    let htinst = reader.u64()
    let pc = reader.u64()
    let vsatp = reader.u64()
    let value = reader.u64()
    let registered = reader.u64() & 1 != 0
    let code = reader.rest()
    var consulted: [(UInt64, UInt64)] = []
    var strayFetch = false
    guard
      let access = RVMMIOAccess(
        cause: cause, hstatus: hstatus, stval: stval, htval: htval, htinst: htinst, pc: pc,
        vsatp: vsatp, readGPR: { $0 == 0 ? 0 : value },
        fetch: { at in
          guard at >= pc, at - pc < 4, at & 1 == 0 else {
            strayFetch = true
            return nil
          }
          let offset = Int(at - pc)
          guard offset + 1 < code.count else { return nil }
          return UInt16(code[offset]) | UInt16(code[offset + 1]) << 8
        },
        registered: {
          consulted.append(($0, $1))
          return registered
        })
    else {
      var result = FuzzEvaluation(outcome: "rv-mmio-refused")
      result.require(!strayFetch, "fetched-outside-instruction")
      return result
    }
    var result = FuzzEvaluation(outcome: "rv-mmio-accepted")
    result.require(!strayFetch, "fetched-outside-instruction")
    // Guest-page faults only: 21 on a load, 23 on a store; the guest
    // physical address is htval shifted with the low bits of stval.
    result.require(
      (cause == 21 || cause == 23) && access.write == (cause == 23)
        && access.address == (htval << 2) | (stval & 3)
        && (access.nextPC == pc &+ 2 || access.nextPC == pc &+ 4) && access.nextPC > pc,
      "mmio-fields-differ")
    let record = access.exit(readGPR: { $0 == 0 ? 0 : value })
    checkAccess(
      record, address: access.address, width: access.width, write: access.write,
      register: access.register, consulted: consulted, registered: registered, &result)
    checkLoad(write: access.write, register: access.register, discard: 0, width: access.width, value: value, &result) {
      access.completeLoad(value, writeGPR: $0)
    }
    result.edge("rv:transformed:\(htinst != 0):length:\(access.nextPC &- pc)")
    return result
  }

  static func x64Fault(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    let qualification = reader.u64()
    let address = reader.u64()
    let length = reader.u64()
    let value = reader.u64()
    let flags = reader.u64()
    let code = reader.rest()
    var consulted: [(UInt64, UInt64)] = []
    var strayFetch = false
    guard
      let access = X64MMIOAccess(
        qualification: qualification, guestPhysicalAddress: address, instructionLength: length,
        longMode: flags & 2 != 0, defaultOperand16: flags & 4 != 0, readGPR: { _ in value },
        fetch: { offset in
          // No x64 instruction is longer than fifteen bytes.
          guard offset < 15 else {
            strayFetch = true
            return nil
          }
          return offset < UInt64(code.count) ? code[Int(offset)] : nil
        },
        registered: {
          consulted.append(($0, $1))
          return flags & 1 != 0
        })
    else {
      var result = FuzzEvaluation(outcome: "x64-mmio-refused")
      result.require(!strayFetch, "fetched-outside-instruction")
      return result
    }
    var result = FuzzEvaluation(outcome: "x64-mmio-accepted")
    result.require(!strayFetch, "fetched-outside-instruction")
    // A data violation is a read or a write, never both and never a fetch.
    let read = qualification & 1 != 0
    let wrote = qualification & 2 != 0
    result.require(
      read != wrote && qualification & 4 == 0 && access.write == wrote
        && access.instructionLength == length && length >= 1 && length <= 15
        && length <= UInt64(code.count),
      "mmio-fields-differ")
    let record = access.exit(readGPR: { _ in value })
    result.require([1, 2, 4, 8].contains(access.width), "mmio-fields-differ")
    result.require(
      flags & 1 != 0 && consulted.contains { $0.1 == access.width && $0.0 == access.address },
      "mmio-accepted-unregistered")
    result.require(
      record.reason == .mmio && record.address == access.address && record.width == access.width
        && record.write == access.write && record.registerIndex == access.register,
      "mmio-fields-differ")
    let mask = access.width >= 8 ? UInt64.max : (UInt64(1) << (access.width * 8)) - 1
    result.require(record.data & ~mask == 0 && (access.write || record.data == 0), "mmio-data-exceeds-width")
    var written: [(UInt64, UInt64)] = []
    access.completeLoad(value, writeGPR: { written.append(($0, $1)) })
    if access.write || access.register == x64MMIONoTargetRegister {
      result.require(written.isEmpty, "load-wrote-wrong-register")
    } else {
      result.require(written.count == 1 && written[0].0 == access.register && access.register < 16, "load-wrote-wrong-register")
    }
    result.edge("x64:write:\(access.write):width:\(access.width):length:\(length):opcode:\(code.first ?? 0)")
    return result
  }

  // MARK: ranges and configurations

  static func ranges(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    let guest = reader.u64()
    let length = reader.u64()
    let limit = reader.u64()
    let page = reader.u64()
    let offset = reader.u64()
    let size = reader.u64()
    let requested = reader.u64()
    let allowed = reader.u64()
    var result = FuzzEvaluation(outcome: "ranges")
    // Wide arithmetic, so the model cannot wrap where the code might.
    func inside(_ base: UInt64, _ limit: UInt64) -> Bool {
      guard page == 4096 || page == 16384, length != 0 else { return false }
      let (end, overflow) = base.addingReportingOverflow(length)
      return base % page == 0 && length % page == 0 && !overflow && end <= limit
    }
    let guestValid = inside(guest, limit)
    let seen = validGuestRange(guest, length, limit, page)
    result.require(!seen || guestValid, "range-accepted-wrongly")
    result.require(seen || !guestValid, "range-refused-wrongly")
    let mappingValid =
      guestValid && inside(offset, size) && requested >= 1 && requested <= 7
      && requested & ~allowed == 0
    let mapped = validMapping(guest, offset, length, limit, size, page, requested, allowed)
    result.require(!mapped || mappingValid, "range-accepted-wrongly")
    result.require(mapped || !mappingValid, "range-refused-wrongly")
    result.edge("ranges:guest:\(seen):mapping:\(mapped)")

    let architectures: [GuestArchitecture] = [.aarch64, .x64, .rv64]
    let controllers: [GuestInterruptControllerKind] = [.vGicv3Its, .localApic, .aiaImsic]
    let architecture = Int(requested % 3)
    let controller = Int(allowed % 3)
    let bits = size & 0xff
    let configuration = VirtualMachineConfiguration(
      architecture: architectures[architecture], interruptController: controllers[controller],
      addressBits: bits, cpuFeatures: offset, nested: page & 1 != 0, confidential: page & 2 != 0)
    // Each architecture has one interrupt controller (section 23.4).
    let sound = architecture == controller && bits >= 1 && bits <= 63
    result.require(configuration == nil || sound, "configuration-accepted-wrongly")
    result.require(configuration != nil || !sound, "range-refused-wrongly")
    result.edge("configuration:\(configuration != nil)")
    return result
  }
}
