import FuzzCore
import TarwinHV

/// Malformed-input harness for the AMD host side of section 23.3: the
/// architectural #VMEXIT classification, port-I/O metadata, decode-assist
/// bytes and the quarantine state of a VMCB after VMEXIT_INVALID.
///
/// Byte 0 selects the surface. The classifier inputs are deliberately raw
/// architectural words, including values hardware is not expected to produce
/// in a correct composition: nested virtualization and a corrupted VMCB must
/// fail closed rather than become an ambiguous exit published to the VMM.
public enum SVMExitFuzz: FuzzTarget {
  public static let name = "svm-exit"
  public static let surface = "svm-exit-decoding"
  public static let maximumInputBytes = 160
  public static let failureVocabulary = [
    "port-exit-accepted-wrongly", "port-exit-refused-wrongly", "port-exit-fields-differ",
    "classification-differs", "exception-target-register-nonzero", "msr-kernel-query-wrong",
    "run-entered-after-invalid", "run-result-differs", "fetched-outside-assist-count",
    "fetched-byte-differs",
  ]

  // MARK: Independent exit-record model

  struct RecordSnapshot: Equatable {
    var reason: String
    var address: UInt64
    var width: UInt64
    var write: Bool
    var data: UInt64
    var registerIndex: UInt64
    var port: X64PortIOInfo?
    var hypercallKind: String?
    var hypercallImmediate: UInt64
    var hypercallAarch32: Bool
  }

  enum DispositionSnapshot: Equatable {
    case exit(RecordSnapshot)
    case hostEvent
    case nestedFault(qualification: UInt64, address: UInt64)
    case cpuid
    case xsetbv
    case pauseLoop
    case kernelRegister(index: UInt32, write: Bool, value: UInt64)
    case avicIncompleteIPI(icr: UInt64, index: UInt32, failure: String)
    case avicUnaccelerated(offset: UInt32, write: Bool, vector: UInt8)
    case failed
  }

  static func reasonName(_ reason: GuestExit) -> String {
    switch reason {
    case .mmio: return "mmio"
    case .portIo: return "portIo"
    case .hypercall: return "hypercall"
    case .systemRegister: return "systemRegister"
    case .wait: return "wait"
    case .exception: return "exception"
    case .debug: return "debug"
    case .shutdown: return "shutdown"
    case .reset: return "reset"
    case .canceled: return "canceled"
    }
  }

  static func hypercallName(_ kind: HypercallKind) -> String {
    switch kind {
    case .hvc: return "hvc"
    case .vmcall: return "vmcall"
    case .vmmcall: return "vmmcall"
    case .sbiEcall: return "sbiEcall"
    }
  }

  static func snapshot(_ record: ExitRecord) -> RecordSnapshot {
    RecordSnapshot(
      reason: reasonName(record.reason), address: record.address, width: record.width,
      write: record.write, data: record.data, registerIndex: record.registerIndex,
      port: record.portIO,
      hypercallKind: record.hypercall.map { hypercallName($0.kind) },
      hypercallImmediate: record.hypercall?.immediate ?? 0,
      hypercallAarch32: record.hypercall?.aarch32 ?? false)
  }

  static func avicFailureName(_ failure: SVMAvicIPIFailure) -> String {
    switch failure {
    case .invalidType: return "invalidType"
    case .targetNotRunning: return "targetNotRunning"
    case .invalidTarget: return "invalidTarget"
    case .invalidBackingPage: return "invalidBackingPage"
    }
  }

  static func snapshot(_ disposition: SVMExitDisposition) -> DispositionSnapshot {
    switch disposition {
    case .exit(let record): .exit(snapshot(record))
    case .hostEvent: .hostEvent
    case .nestedFault(let qualification, let address):
      .nestedFault(qualification: qualification, address: address)
    case .cpuid: .cpuid
    case .xsetbv: .xsetbv
    case .pauseLoop: .pauseLoop
    case .kernelRegister(let index, let write, let value):
      .kernelRegister(index: index, write: write, value: value)
    case .avicIncompleteIPI(let icr, let index, let failure):
      .avicIncompleteIPI(icr: icr, index: index, failure: avicFailureName(failure))
    case .avicUnaccelerated(let offset, let write, let vector):
      .avicUnaccelerated(offset: offset, write: write, vector: vector)
    case .failed: .failed
    }
  }

  static func plain(_ reason: GuestExit, address: UInt64 = 0, data: UInt64 = 0) -> RecordSnapshot {
    RecordSnapshot(
      reason: reasonName(reason), address: address, width: 0, write: false, data: data,
      registerIndex: 0, port: nil, hypercallKind: nil, hypercallImmediate: 0,
      hypercallAarch32: false)
  }

  /// IOIO intercept shape from AMD64 APM volume 2 appendix B. Bit 1 and the
  /// high half are reserved; the width and address-size fields are one-hot.
  static func expectedPort(info1: UInt64, rax: UInt64, rcx: UInt64, memoryAddress: UInt64)
    -> RecordSnapshot?
  {
    guard info1 >> 32 == 0, info1 & 2 == 0 else { return nil }
    let widthCode = (info1 >> 4) & 7
    guard widthCode == 1 || widthCode == 2 || widthCode == 4 else { return nil }
    let width = UInt8(widthCode)
    let addressCode = (info1 >> 7) & 7
    guard addressCode == 1 || addressCode == 2 || addressCode == 4 else { return nil }
    let input = info1 & 1 != 0
    let string = info1 & 4 != 0
    let repeated = info1 & 8 != 0
    var count: UInt64 = 1
    if string && repeated {
      count = addressCode == 4 ? rcx : (addressCode == 2 ? rcx & 0xffff_ffff : rcx & 0xffff)
      guard count != 0 else { return nil }
    }
    let mask = (UInt64(1) << (UInt64(width) * 8)) - 1
    let data = !input && !string ? rax & mask : 0
    let port = UInt16(truncatingIfNeeded: info1 >> 16)
    let info = X64PortIOInfo(
      port: port, width: width, input: input, string: string, repeated: repeated,
      immediatePort: false, count: count, memoryAddress: string ? memoryAddress : 0, data: data)
    return RecordSnapshot(
      reason: "portIo", address: UInt64(port), width: UInt64(width), write: !input, data: data,
      registerIndex: 0, port: info, hypercallKind: nil, hypercallImmediate: 0,
      hypercallAarch32: false)
  }

  static func hypercallRecord() -> RecordSnapshot {
    RecordSnapshot(
      reason: "hypercall", address: 0, width: 0, write: false, data: 0, registerIndex: 0,
      port: nil, hypercallKind: "vmmcall", hypercallImmediate: 0, hypercallAarch32: false)
  }

  /// The independent section 23.3 classification. In particular, a guest
  /// exception has no target register: word five of the wire record is the
  /// target register only for MMIO and system-register accesses (HV-015).
  static func expectedClassification(
    _ state: SVMExitState, kernelHandles: (UInt32, Bool) -> Bool
  ) -> DispositionSnapshot {
    switch state.code {
    case SVMExitCode.intr, SVMExitCode.nmi, SVMExitCode.smi, SVMExitCode.initSignal,
      SVMExitCode.vintr:
      return .hostEvent
    case SVMExitCode.cpuid: return .cpuid
    case SVMExitCode.xsetbv: return .xsetbv
    case SVMExitCode.pause: return .pauseLoop
    case SVMExitCode.hlt:
      return state.interruptPending ? .hostEvent : .exit(plain(.wait))
    case SVMExitCode.ioio:
      guard let record = expectedPort(
        info1: state.info1, rax: state.rax, rcx: state.rcx, memoryAddress: state.stringAddress)
      else { return .failed }
      return .exit(record)
    case SVMExitCode.msr:
      guard state.info1 <= 1 else { return .failed }
      let write = state.info1 == 1
      let index = UInt32(truncatingIfNeeded: state.rcx)
      let value = write ? (state.rdx & 0xffff_ffff) << 32 | (state.rax & 0xffff_ffff) : 0
      if kernelHandles(index, write) {
        return .kernelRegister(index: index, write: write, value: value)
      }
      return .exit(
        RecordSnapshot(
          reason: "systemRegister", address: UInt64(index), width: 8, write: write, data: value,
          registerIndex: 0, port: nil, hypercallKind: nil, hypercallImmediate: 0,
          hypercallAarch32: false))
    case SVMExitCode.shutdown: return .exit(plain(.shutdown))
    case SVMExitCode.vmmcall: return .exit(hypercallRecord())
    case SVMExitCode.nestedPageFault:
      let error = state.info1
      guard error & 8 == 0, error >> 34 == 0 else { return .failed }
      let fetch = error & 16 != 0
      let write = error & 2 != 0
      guard !(fetch && write) else { return .failed }
      var qualification: UInt64 = fetch ? 4 : (write ? 2 : 1)
      if error >> 32 == 0 { qualification |= 1 << 6 }
      return .nestedFault(qualification: qualification, address: state.info2)
    case SVMExitCode.avicIncompleteIPI:
      let failure: String
      switch state.info2 >> 32 {
      case 0: failure = "invalidType"
      case 1: failure = "targetNotRunning"
      case 2: failure = "invalidTarget"
      case 3: failure = "invalidBackingPage"
      default: return .failed
      }
      return .avicIncompleteIPI(
        icr: state.info1, index: UInt32(truncatingIfNeeded: state.info2), failure: failure)
    case SVMExitCode.avicUnaccelerated:
      return .avicUnaccelerated(
        offset: UInt32(state.info1 & 0xff0), write: state.info1 >> 32 & 1 != 0,
        vector: UInt8(truncatingIfNeeded: state.info2))
    default:
      if state.code >= SVMExitCode.exceptionBase && state.code < SVMExitCode.exceptionBase + 32 {
        let vector = state.code - SVMExitCode.exceptionBase
        if vector == 18 { return .hostEvent }
        if vector == 1 || vector == 3 { return .exit(plain(.debug, address: vector)) }
        return .exit(
          RecordSnapshot(
            reason: "exception", address: vector, width: 0, write: false,
            data: vector == 14 ? state.info2 : state.info1, registerIndex: 0, port: nil,
            hypercallKind: nil, hypercallImmediate: 0, hypercallAarch32: false))
      }
      return .failed
    }
  }

  /// Behavior-class name for coverage. Raw hardware words never enter an
  /// edge key: the corpus must stay bounded when a run mutates them for days.
  static func classBucket(_ code: UInt64) -> String {
    switch code {
    case SVMExitCode.intr, SVMExitCode.nmi, SVMExitCode.smi, SVMExitCode.initSignal,
      SVMExitCode.vintr:
      return "host-event"
    case SVMExitCode.cpuid: return "cpuid"
    case SVMExitCode.pause: return "pause"
    case SVMExitCode.hlt: return "hlt"
    case SVMExitCode.ioio: return "ioio"
    case SVMExitCode.msr: return "msr"
    case SVMExitCode.shutdown: return "shutdown"
    case SVMExitCode.vmmcall: return "vmmcall"
    case SVMExitCode.xsetbv: return "xsetbv"
    case SVMExitCode.nestedPageFault: return "nested-page-fault"
    case SVMExitCode.avicIncompleteIPI: return "avic-incomplete-ipi"
    case SVMExitCode.avicUnaccelerated: return "avic-unaccelerated"
    case SVMExitCode.invalid: return "invalid"
    default:
      if code >= SVMExitCode.exceptionBase && code < SVMExitCode.exceptionBase + 32 {
        return "exception:\(code - SVMExitCode.exceptionBase)"
      }
      return code < 0x1000 ? "unknown-low" : "unknown-high"
    }
  }

  // MARK: Input encoding and seeds

  static func fields(
    mode: UInt8, selector: UInt8 = 0, code: UInt64 = 0, info1: UInt64 = 0, info2: UInt64 = 0,
    rax: UInt64 = 0, rcx: UInt64 = 0, rdx: UInt64 = 0, stringAddress: UInt64 = 0,
    handled: UInt32 = 0, tail: [UInt8] = []
  ) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u8(mode)
    writer.u8(selector)
    writer.u64(code)
    writer.u64(info1)
    writer.u64(info2)
    writer.u64(rax)
    writer.u64(rcx)
    writer.u64(rdx)
    writer.u64(stringAddress)
    writer.u32(handled)
    writer.append(tail)
    return writer.bytes
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    func port(_ info1: UInt64, rax: UInt64 = 0, rcx: UInt64 = 0, memory: UInt64 = 0) -> [UInt8] {
      fields(mode: 0, info1: info1, rax: rax, rcx: rcx, stringAddress: memory)
    }
    // Scalar input and output at every width, a repeated string access whose
    // count truncates, and every malformed class of the one-hot fields.
    for (width, address) in [(1, 1), (2, 2), (4, 4)] as [(UInt64, UInt64)] {
      let base = UInt64(0x3f8) << 16 | width << 4 | address << 7
      out.append(port(base))
      out.append(port(base | 1, rcx: 7))
      out.append(port(base | 4 | 8, rcx: 3, memory: 0x9000))
    }
    out.append(port((UInt64(0x60) << 16) | 1 | 4 | 8 | 1 << 4 | 1 << 8, rcx: 0xffff_ffff_0000_0003, memory: 0x9000))
    for bad in [
      UInt64(1) << 32, 2, 1 << 9, (1 << 4) | (1 << 5) | (1 << 9), 1 << 4,
      4 | 8 | (1 << 4) | (1 << 9),
    ] as [UInt64] {
      out.append(port(bad))
    }

    func exit(_ code: UInt64, info1: UInt64 = 0, info2: UInt64 = 0, rax: UInt64 = 0,
      rcx: UInt64 = 0, rdx: UInt64 = 0, pending: Bool = false, handled: UInt32 = 0
    ) -> [UInt8] {
      fields(
        mode: 1, selector: pending ? 1 : 0, code: code, info1: info1, info2: info2, rax: rax,
        rcx: rcx, rdx: rdx, handled: handled)
    }
    for code in [
      SVMExitCode.intr, SVMExitCode.nmi, SVMExitCode.smi, SVMExitCode.initSignal,
      SVMExitCode.vintr, SVMExitCode.cpuid, SVMExitCode.xsetbv, SVMExitCode.pause,
      SVMExitCode.shutdown, SVMExitCode.vmmcall, 0x80, 0x403, UInt64.max,
    ] as [UInt64] { out.append(exit(code)) }
    out.append(exit(SVMExitCode.hlt))
    out.append(exit(SVMExitCode.hlt, pending: true))
    out.append(exit(SVMExitCode.ioio, info1: 0x03f8_0000 | 1 << 5 | 1 << 9, rax: 0x1234_5678))
    out.append(exit(SVMExitCode.msr, info1: 1, rax: 2, rcx: 0x1b, rdx: 7, handled: 0x1b))
    out.append(exit(SVMExitCode.msr, info1: 2, rcx: 0x1b))
    out.append(exit(SVMExitCode.nestedPageFault, info1: 2 | 4, info2: 0xfee0_1000))
    out.append(exit(SVMExitCode.nestedPageFault, info1: 2 | 1 << 32, info2: 0x1000))
    out.append(exit(SVMExitCode.nestedPageFault, info1: 8, info2: 0x1000))
    out.append(exit(SVMExitCode.nestedPageFault, info1: 2 | 16, info2: 0x1000))
    out.append(exit(SVMExitCode.avicIncompleteIPI, info1: 0x2_0000_4031, info2: 1 << 32 | 2))
    out.append(exit(SVMExitCode.avicIncompleteIPI, info2: 4 << 32))
    out.append(exit(SVMExitCode.avicUnaccelerated, info1: 1 << 32 | 0x380, info2: 0x41))
    for vector in [1, 3, 6, 14, 18] as [UInt64] {
      out.append(exit(SVMExitCode.exceptionBase + vector, info1: 2, info2: 0xdead0000))
    }

    // VMRUN scripts: valid exits, an invalid exit in the middle, invalid first.
    func script(_ codes: [UInt64]) -> [UInt8] {
      var tail: [UInt8] = []
      var writer = FuzzWriter()
      for code in codes { writer.u64(code) }
      tail = writer.bytes
      return fields(mode: 2, selector: UInt8(codes.count), tail: tail)
    }
    out.append(script([0x81, 0x78, 0x7f]))
    out.append(script([0x81, UInt64.max, 0x81, 0x78]))
    out.append(script([UInt64.max, 0x81]))
    out.append(script([]))

    // Decode-assist bytes: exact count, count truncated to its architectural
    // nibble, and probes beyond the fetched instruction.
    out.append(fields(mode: 3, tail: [2, 0x89, 0x03, 0, 1, 2, 15, 0xff]))
    out.append(fields(mode: 3, tail: [0x12, 0xaa, 0xbb, 0, 1, 1, 2, 3]))
    out.append(fields(mode: 3, tail: [0, 1, 2, 3]))
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 4 {
    case 0: return portCase(&bytes)
    case 1: return classificationCase(&bytes)
    case 2: return runCase(&bytes)
    default: return fetchCase(&bytes)
    }
  }

  struct Fields {
    var selector: UInt8
    var code: UInt64
    var info1: UInt64
    var info2: UInt64
    var rax: UInt64
    var rcx: UInt64
    var rdx: UInt64
    var stringAddress: UInt64
    var handled: UInt32
  }

  static func readFields(_ bytes: inout FuzzBytes) -> Fields {
    Fields(
      selector: bytes.u8(), code: bytes.u64(), info1: bytes.u64(), info2: bytes.u64(),
      rax: bytes.u64(), rcx: bytes.u64(), rdx: bytes.u64(), stringAddress: bytes.u64(),
      handled: bytes.u32())
  }

  static func portCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let f = readFields(&bytes)
    let actual = svmPortIOExit(
      info1: f.info1, rax: f.rax, rcx: f.rcx, memoryAddress: f.stringAddress)
    let expected = expectedPort(
      info1: f.info1, rax: f.rax, rcx: f.rcx, memoryAddress: f.stringAddress)
    var result = FuzzEvaluation(outcome: actual == nil ? "port-refused" : "port-accepted")
    result.edge("port:direction:\(f.info1 & 1):string:\(f.info1 & 4 != 0):rep:\(f.info1 & 8 != 0)")
    if actual == nil, expected != nil { result.fail("port-exit-refused-wrongly") }
    if actual != nil, expected == nil { result.fail("port-exit-accepted-wrongly") }
    if let actual, let expected {
      result.require(snapshot(actual) == expected, "port-exit-fields-differ")
      result.edge("port:width:\(expected.width):count:\(min(expected.port?.count ?? 0, 4))")
    }
    return result
  }

  static func kernelPredicate(mode: UInt8, handled: UInt32) -> (UInt32, Bool) -> Bool {
    switch mode % 4 {
    case 0: return { _, _ in false }
    case 1: return { _, _ in true }
    case 2: return { index, _ in index == handled }
    default: return { _, write in write }
    }
  }

  static func classificationCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let f = readFields(&bytes)
    let state = SVMExitState(
      code: f.code, info1: f.info1, info2: f.info2, rax: f.rax, rcx: f.rcx, rdx: f.rdx,
      stringAddress: f.stringAddress, interruptPending: f.selector & 1 != 0)
    let predicate = kernelPredicate(mode: f.selector >> 1, handled: f.handled)
    var queries: [(UInt32, Bool)] = []
    let actual = svmExit(state) { index, write in
      queries.append((index, write))
      return predicate(index, write)
    }
    // The oracle deliberately uses the same input-selected policy but an
    // independent decision tree. A wrong query policy cannot make the two
    // sides agree unless the implementation queried the same facts.
    let expected = expectedClassification(state, kernelHandles: predicate)
    let bucket = classBucket(f.code)
    var result = FuzzEvaluation(outcome: "classification:\(bucket)")
    result.edge("class:\(bucket):pending:\(state.interruptPending)")
    let got = snapshot(actual)
    if got != expected {
      // The exception target-register defect is named separately so the open
      // finding remains precise; every other difference is the classifier's.
      if case .exit(let gotRecord) = got, case .exit(let expectedRecord) = expected,
        gotRecord.reason == "exception", expectedRecord.reason == "exception",
        gotRecord.registerIndex != 0,
        RecordSnapshot(
          reason: gotRecord.reason, address: gotRecord.address, width: gotRecord.width,
          write: gotRecord.write, data: gotRecord.data, registerIndex: 0, port: gotRecord.port,
          hypercallKind: gotRecord.hypercallKind, hypercallImmediate: gotRecord.hypercallImmediate,
          hypercallAarch32: gotRecord.hypercallAarch32) == expectedRecord
      {
        result.fail("exception-target-register-nonzero")
      } else {
        result.fail("classification-differs")
      }
    }
    let shouldQuery = f.code == SVMExitCode.msr && f.info1 <= 1
    if !shouldQuery {
      result.require(queries.isEmpty, "msr-kernel-query-wrong")
    } else {
      let expectedIndex = UInt32(truncatingIfNeeded: f.rcx)
      result.require(
        queries.count == 1 && queries[0].0 == expectedIndex && queries[0].1 == (f.info1 == 1),
        "msr-kernel-query-wrong")
    }
    return result
  }

  static func runCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let fields = readFields(&bytes)
    let count = Int(fields.selector % 13)
    var codes: [UInt64] = []
    for _ in 0..<count { codes.append(bytes.u64()) }
    var state = SVMRunState()
    var entries = 0
    var outputs: [UInt64?] = []
    for code in codes {
      outputs.append(state.run(enter: { entries += 1 }, readCode: { code }))
    }
    var result = FuzzEvaluation(outcome: "run:\(codes.count)")
    result.edge("run:invalid:\(codes.contains(SVMExitCode.invalid))")
    var expectedEntries = 0
    var quarantined = false
    for (index, code) in codes.enumerated() {
      let expectedOutput: UInt64? = quarantined ? nil : (code == SVMExitCode.invalid ? nil : code)
      if !quarantined { expectedEntries += 1 }
      result.require(outputs[index] == expectedOutput, "run-result-differs")
      if code == SVMExitCode.invalid { quarantined = true }
    }
    result.require(entries == expectedEntries, "run-entered-after-invalid")
    return result
  }

  static func fetchCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    _ = readFields(&bytes)
    let tail = bytes.rest()
    let storedCount = tail.first ?? 0
    let page = UnsafeMutableRawPointer.allocate(byteCount: VMCB.size, alignment: 4096)
    page.initializeMemory(as: UInt8.self, repeating: 0, count: VMCB.size)
    defer { page.deallocate() }
    page.storeBytes(of: storedCount, toByteOffset: VMCB.fetchedCount, as: UInt8.self)
    for index in 0..<15 {
      let value = index + 1 < tail.count ? tail[index + 1] : 0
      page.storeBytes(of: value, toByteOffset: VMCB.fetchedBytes + index, as: UInt8.self)
    }
    let count = UInt64(storedCount & 0x0f)
    var result = FuzzEvaluation(outcome: "fetch:\(count)")
    let probes = tail.count > 16 ? Array(tail.dropFirst(16).prefix(8)) : [0, 1, 2, 14, 15, 0xff]
    for probe in probes {
      let offset = probe == 0xff ? UInt64.max : UInt64(probe % 32)
      let actual = svmFetchedByte(UnsafeRawPointer(page), offset)
      if offset >= count {
        result.require(actual == nil, "fetched-outside-assist-count")
      } else {
        let expected = tail.count > Int(offset) + 1 ? tail[Int(offset) + 1] : 0
        result.require(actual == expected, "fetched-byte-differs")
      }
    }
    result.edge("fetch:count:\(count):stored-high:\(storedCount >> 4)")
    return result
  }
}
