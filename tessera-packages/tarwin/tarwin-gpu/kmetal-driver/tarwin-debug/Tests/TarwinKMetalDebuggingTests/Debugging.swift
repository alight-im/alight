@testable import TarwinGPU
import TarwinKMetal
import TarwinKMetalDebugging
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class KernelDebugHarness: KMetalShaderDebugDevice {
  var attached: [KMetalProgramDescription] = []
  var words: [UInt64: UInt64] = [:]
  var breakpoints: [UInt64] = []

  func attachShaderDebugger(program: KMetalProgramDescription) -> Bool {
    attached.append(program)
    return true
  }

  func detachShaderDebugger(program: KMetalProgramDescription) -> Bool {
    attached.removeAll { $0 == program }
    breakpoints = []
    return true
  }

  func setShaderBreakpoint(
    program: KMetalProgramDescription, offset: UInt64, enabled: Bool
  ) -> Bool {
    if enabled {
      if !breakpoints.contains(offset) { breakpoints.append(offset) }
    } else {
      breakpoints.removeAll { $0 == offset }
    }
    return true
  }

  func readShaderDebugWord(program: KMetalProgramDescription, index: UInt64) -> UInt64? {
    attached.contains(program) ? words[index] : nil
  }
}

private func kmetalBit(_ index: UInt32) -> UInt64 {
  guard let bit = TarwinEntitlement.kmetal(index) else { fatalError("bad entitlement") }
  return bit
}

private func withKernelDebugFixture(
  capacity: Int = 4, fill: Int = 0,
  _ body: (
    inout ProcessExecution, inout JobTree, GpuContextProof, GpuProgramProof,
    inout KMetalShaderDebugTable<KernelDebugHarness>, inout KMetalProgramTable,
    inout KMetalBufferTable, borrowing KMetalContext, KMetalProgram
  ) -> Void
) {
  let operations = kmetalBit(1)
  let policy = JobLimits(
    processes: 2, threadsPerProcess: 1, handlesPerProcess: 4,
    footprint: 1 << 30, cpuShare: 50, maxQos: 3, jetsamBand: 3, ioRank: 2,
    entitlements: operations, denials: 0, killOnClose: false)
  let ids = KoidSource()
  let root = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 2)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let threadSlots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  threadSlots.initialize(repeating: ThreadSlot())
  var tree = JobTree(jobs: jobs, members: members, root: root, limits: policy)!
  let job = tree.create(
    ObjectHeader(source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0)!,
    under: tree.root, policy: policy)!
  let processHeader = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  processHeader.initialize(
    to: ObjectHeader(
      source: ids, ownerJob: job.id, kind: TarwinKind.process, maximumRights: 0x300)!)
  var client = ProcessExecution(
    header: UnsafePointer(processHeader), job: job, tree: tree, slots: threadSlots,
    cells: cells, salt: 3, executableEntitlements: operations)!

  var sessionStorage = [KMetalShaderDebugSessionSlot](
    repeating: KMetalShaderDebugSessionSlot(), count: capacity)
  var breakpointStorage = [KMetalShaderBreakpointSlot](
    repeating: KMetalShaderBreakpointSlot(), count: capacity * 4)
  var programStorage = [KMetalProgramSlot](repeating: KMetalProgramSlot(), count: capacity)
  var bufferStorage = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: capacity)
  var addressStorage = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: capacity * 2)
  let programSessionStorage = UnsafeMutableBufferPointer<Int32>.allocate(capacity: capacity)
  programSessionStorage.initialize(repeating: -1)
  defer {
    programSessionStorage.deinitialize()
    programSessionStorage.deallocate()
  }

  sessionStorage.withUnsafeMutableBufferPointer { sessionSlots in
    breakpointStorage.withUnsafeMutableBufferPointer { breakpointSlots in
      programStorage.withUnsafeMutableBufferPointer { programSlots in
        bufferStorage.withUnsafeMutableBufferPointer { bufferSlots in
          addressStorage.withUnsafeMutableBufferPointer { addressSlots in
            guard
              let facts = KMetalShaderDebugFacts(
                adapter: 31, stateWords: 8, breakpointsPerProgram: 4,
                instructionAlignment: 4),
              var debug = KMetalShaderDebugTable(
                facts: facts, sessions: sessionSlots, breakpoints: breakpointSlots,
                programSessions: programSessionStorage, device: KernelDebugHarness()),
              var programs = KMetalProgramTable(slots: programSlots),
              var buffers = KMetalBufferTable(slots: bufferSlots),
              var space = KMetalAddressAllocator(
                base: 0x6000_0000_0000, bytes: UInt64(capacity) * 0x2000, granuleBytes: 0x1000,
                slots: addressSlots),
              let context = KMetalContext(
                process: client.member.id, adapter: 31, id: 44, epoch: 7,
                operations: KMetalOperation.compute),
              let adapter = KMetalProgramAdapter(
                adapter: 31, family: 9, revision: 3, engines: 4),
              let binary = buffers.create(
                context: context, space: &space, binding: 71, bytes: 0x1000,
                access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceExecute),
              let program = programs.create(
                context: context, buffers: &buffers, buffer: binary, offset: 0,
                adapter: adapter,
                evidence: KMetalProgramEvidence(
                  form: .verifiedBinary, verifier: 17, family: 9, revision: 3,
                  engine: 4, digest: KMetalProgramDigest(1, 2, 3, 4), bytes: 0x1000,
                  debugInformation: true),
                operation: KMetalOperation.compute)
            else { return XCTFail("kernel debug fixture refused") }
            let kernelContext = GpuContextProof(
              process: client.member, context: 44, adapter: 31, device: 55,
              slotEpoch: 7, operations: GpuOperationClass.compute,
              effectiveEntitlements: operations)
            let kernelProgram = GpuProgramProof(
              process: client.member, context: 44, program: 0x777, device: 55,
              slotEpoch: 7, allocation: 90, operation: GpuOperationClass.compute,
              engine: 4, digest: GpuProgramDigest(1, 2, 3, 4), bytes: 0x1000,
              debugInformation: true)
            for index in 0..<fill {
              guard
                let fillerBinary = buffers.create(
                  context: context, space: &space, binding: UInt64(1000 + index),
                  bytes: 0x1000,
                  access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceExecute),
                let fillerProgram = programs.create(
                  context: context, buffers: &buffers, buffer: fillerBinary, offset: 0,
                  adapter: adapter,
                  evidence: KMetalProgramEvidence(
                    form: .verifiedBinary, verifier: 17, family: 9, revision: 3,
                    engine: 4,
                    digest: KMetalProgramDigest(UInt64(index + 100), 2, 3, 4),
                    bytes: 0x1000, debugInformation: true),
                  operation: KMetalOperation.compute)
              else { return XCTFail("scale filler program refused") }
              let fillerProof = GpuProgramProof(
                process: client.member, context: 44, program: UInt64(0x1000 + index), device: 55,
                slotEpoch: 7, allocation: 90, operation: GpuOperationClass.compute,
                engine: 4,
                digest: GpuProgramDigest(UInt64(index + 100), 2, 3, 4),
                bytes: 0x1000, debugInformation: true)
              guard
                KMetalKernelShaderDebugging.open(
                  program: fillerProgram, kernelProgram: fillerProof,
                  kernelContext: kernelContext, context: context, programs: &programs,
                  debug: &debug, inspector: .owner(client.member), inspectorTicket: 42) != nil
              else { return XCTFail("scale filler session refused") }
            }
            body(&client, &tree, kernelContext, kernelProgram, &debug, &programs, &buffers, context, program)
          }
        }
      }
    }
  }

  _ = tree.detach(client.member)
  XCTAssertEqual(processHeader.pointee.release(), .destroy)
  processHeader.deinitialize(count: 1)
  processHeader.deallocate()
  cells.deinitialize()
  cells.deallocate()
  threadSlots.deinitialize()
  threadSlots.deallocate()
  jobs.deinitialize()
  jobs.deallocate()
  members.deinitialize()
  members.deallocate()
}

private func foreign(
  _ proof: GpuProgramProof, process: ProcessKey? = nil, debugInformation: Bool? = nil,
  digest: GpuProgramDigest? = nil, operation: UInt64? = nil, engine: UInt64? = nil
) -> GpuProgramProof {
  GpuProgramProof(
    process: process ?? proof.process, context: proof.context, program: proof.program,
    device: proof.device, slotEpoch: proof.slotEpoch, allocation: proof.allocation,
    operation: operation ?? proof.operation, engine: engine ?? proof.engine,
    digest: digest ?? proof.digest, bytes: proof.bytes,
    debugInformation: debugInformation ?? proof.debugInformation)
}

final class TarwinKMetalDebuggingTests: XCTestCase {
  func testKernelInspectionAuthorityIsRecheckedForEveryDebugOperation() {
    withKernelDebugFixture { client, _, kernelContext, kernelProgram, debug, programs, buffers, context, program in
      var rights = TarwinRights.inspect
      func inspector() -> GpuInspector { .tool(target: client.member, rights: rights) }
      guard let session = KMetalKernelShaderDebugging.open(
        program: program, kernelProgram: kernelProgram, kernelContext: kernelContext,
        context: context, programs: &programs, debug: &debug,
        inspector: inspector(), inspectorTicket: 91)
      else { return XCTFail("inspect-entitled shader debug session refused") }
      debug.withDevice { $0.words[2] = 0xfeed }
      XCTAssertEqual(
        KMetalKernelShaderDebugging.readState(
          session, index: 2, kernelProgram: kernelProgram,
          kernelContext: kernelContext, context: context,
          debug: &debug, inspector: inspector(), inspectorTicket: 91),
        0xfeed)
      XCTAssertTrue(
        KMetalKernelShaderDebugging.setBreakpoint(
          session, offset: 8, kernelProgram: kernelProgram,
          kernelContext: kernelContext, context: context,
          debug: &debug, inspector: inspector(), inspectorTicket: 91))
      XCTAssertEqual(
        programs.close(program, buffers: &buffers, translationDrained: { true }), .draining)
      XCTAssertEqual(
        KMetalKernelShaderDebugging.readState(
          session, index: 2, kernelProgram: kernelProgram,
          kernelContext: kernelContext, context: context,
          debug: &debug, inspector: inspector(), inspectorTicket: 91),
        0xfeed,
        "closing the client's program reference ended the debugger's held program")

      rights = TarwinRights.read
      XCTAssertNil(
        KMetalKernelShaderDebugging.readState(
          session, index: 2, kernelProgram: kernelProgram,
          kernelContext: kernelContext, context: context,
          debug: &debug, inspector: inspector(), inspectorTicket: 91),
        "a narrowed handle continued reading debug state")
      XCTAssertFalse(
        KMetalKernelShaderDebugging.clearBreakpoint(
          session, offset: 8, kernelProgram: kernelProgram,
          kernelContext: kernelContext, context: context,
          debug: &debug, inspector: inspector(), inspectorTicket: 91),
        "a narrowed handle mutated a breakpoint")
      XCTAssertTrue(
        KMetalKernelShaderDebugging.close(session, programs: &programs, debug: &debug),
        "revoked authority must not strand device debug state")
    }
  }

  func testKernelProgramAndContextEvidenceMustMatchTheFrozenDriverProgram() {
    withKernelDebugFixture { client, _, kernelContext, kernelProgram, debug, programs, _, context, program in
      let owner = GpuInspector.owner(client.member)
      XCTAssertNil(
        KMetalKernelShaderDebugging.open(
          program: program,
          kernelProgram: foreign(kernelProgram, debugInformation: false),
          kernelContext: kernelContext, context: context, programs: &programs,
          debug: &debug, inspector: owner, inspectorTicket: 91),
        "a stripped binary became debuggable")
      XCTAssertNil(
        KMetalKernelShaderDebugging.open(
          program: program,
          kernelProgram: foreign(kernelProgram, digest: GpuProgramDigest(9, 9, 9, 9)),
          kernelContext: kernelContext, context: context, programs: &programs,
          debug: &debug, inspector: owner, inspectorTicket: 91),
        "proof of another binary admitted debugging")
      XCTAssertNil(
        KMetalKernelShaderDebugging.open(
          program: program,
          kernelProgram: foreign(kernelProgram, operation: GpuOperationClass.render),
          kernelContext: kernelContext, context: context, programs: &programs,
          debug: &debug, inspector: owner, inspectorTicket: 91),
        "proof of another operation class admitted debugging")
      XCTAssertNil(
        KMetalKernelShaderDebugging.open(
          program: program,
          kernelProgram: foreign(kernelProgram, engine: 1),
          kernelContext: kernelContext, context: context, programs: &programs,
          debug: &debug, inspector: owner, inspectorTicket: 91),
        "proof of another engine admitted debugging")
      let wrongEpoch = GpuContextProof(
        process: kernelContext.process, context: kernelContext.context,
        adapter: kernelContext.adapter, device: kernelContext.device,
        slotEpoch: kernelContext.slotEpoch + 1, operations: kernelContext.operations,
        effectiveEntitlements: kernelContext.effectiveEntitlements)
      XCTAssertNil(
        KMetalKernelShaderDebugging.open(
          program: program, kernelProgram: kernelProgram, kernelContext: wrongEpoch,
          context: context, programs: &programs, debug: &debug, inspector: owner,
          inspectorTicket: 91),
        "a stale device epoch admitted debugging")
      guard let session = KMetalKernelShaderDebugging.open(
        program: program, kernelProgram: kernelProgram, kernelContext: kernelContext,
        context: context, programs: &programs, debug: &debug,
        inspector: owner, inspectorTicket: 91)
      else { return XCTFail("exact owner admission refused") }
      XCTAssertEqual(debug.count, 1)
      XCTAssertNotNil(session)
    }
  }

  func testContextEpochEndDetachesKernelDebuggerSessions() {
    withKernelDebugFixture { client, _, kernelContext, kernelProgram, debug, programs, _, context, program in
      guard let session = KMetalKernelShaderDebugging.open(
        program: program, kernelProgram: kernelProgram, kernelContext: kernelContext,
        context: context, programs: &programs, debug: &debug,
        inspector: .owner(client.member), inspectorTicket: 91)
      else { return XCTFail("session refused") }
      XCTAssertTrue(
        KMetalKernelShaderDebugging.setBreakpoint(
          session, offset: 4, kernelProgram: kernelProgram,
          kernelContext: kernelContext, context: context,
          debug: &debug, inspector: .owner(client.member), inspectorTicket: 91))
      let wrongAdapter = GpuContextProof(
        process: kernelContext.process, context: kernelContext.context,
        adapter: kernelContext.adapter + 1, device: kernelContext.device,
        slotEpoch: kernelContext.slotEpoch, operations: kernelContext.operations,
        effectiveEntitlements: kernelContext.effectiveEntitlements)
      XCTAssertFalse(
        KMetalKernelShaderDebugging.contextEnded(
          kernel: wrongAdapter, programs: &programs, debug: &debug))
      XCTAssertEqual(debug.count, 1, "another adapter's proof ended this table's session")
      XCTAssertTrue(
        KMetalKernelShaderDebugging.contextEnded(
          kernel: kernelContext, programs: &programs, debug: &debug))
      XCTAssertEqual(debug.count, 0)
      debug.withDevice { harness in
        XCTAssertTrue(harness.attached.isEmpty)
        XCTAssertTrue(harness.breakpoints.isEmpty)
      }
    }
  }
}

private func nanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private func flat(_ label: String, iterations: Int, batch: Int, _ step: (Int) -> Bool) {
  var times: [UInt64] = []
  var failures = 0
  var start = nanoseconds()
  for iteration in 0..<iterations {
    if !step(iteration) { failures &+= 1 }
    if (iteration + 1) % batch == 0 {
      let end = nanoseconds()
      times.append(end - start)
      start = end
    }
  }
  XCTAssertEqual(failures, 0, label)
  let half = times.count / 2
  guard times.count > 2, let first = times[1..<half].min(), let second = times[half...].min()
  else { return XCTFail(label) }
  print("\(label): \(Double(second) / Double(batch)) ns per operation; batches \(times)")
  XCTAssertLessThanOrEqual(second, first * 3, "\(label) grew from \(first) to \(second)")
}

/// Kernel-authoritative debug operations sit on the inspection path; their
/// proof comparisons must stay flat beside a nearly full session table.
final class TarwinKMetalDebuggingScaleBenchmarkTests: XCTestCase {
  func testKernelProofRecheckAndLifecycleCostStaysFlat() {
    withKernelDebugFixture(capacity: 128, fill: 127) {
      client, _, kernelContext, kernelProgram, debug, programs, _, context, program in
      debug.withDevice { $0.words[0] = 1 }
      flat("kernel shader-debug open+proof+breakpoint+read+close", iterations: 6000, batch: 1000) {
        iteration in
        guard
          let session = KMetalKernelShaderDebugging.open(
            program: program, kernelProgram: kernelProgram, kernelContext: kernelContext,
            context: context, programs: &programs, debug: &debug,
            inspector: .owner(client.member), inspectorTicket: 91),
          KMetalKernelShaderDebugging.setBreakpoint(
            session, offset: UInt64((iteration & 3) * 4), kernelProgram: kernelProgram,
            kernelContext: kernelContext, context: context, debug: &debug,
            inspector: .owner(client.member), inspectorTicket: 91),
          KMetalKernelShaderDebugging.readState(
            session, index: 0, kernelProgram: kernelProgram, kernelContext: kernelContext,
            context: context, debug: &debug, inspector: .owner(client.member),
            inspectorTicket: 91) != nil,
          KMetalKernelShaderDebugging.close(session, programs: &programs, debug: &debug)
        else { return false }
        return true
      }
      XCTAssertEqual(debug.count, 127)
    }
  }
}
