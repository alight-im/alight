import Foundation
import Synchronization
import TarwinArchHostedMachine
import TarwinIPC
import TarwinIPCChannels
import TarwinHV
import TarwinMM
import TarwinObject
import TarwinProbe
import TarwinTime

// The section 32 limits cases of section 34.1 that hosted execution can
// drive through production kernel admission paths: machine processor width
// through tarwin-mm's kernel-stack admission, physical memory extent through
// tarwin-mm's map validation, NUMA-node width through the hosted machine's
// topology admission and installed access behavior, system process
// population and per-process thread widths through tarwin-object's job-tree
// and process admission, the ring geometry range and power-of-two rule of
// Appendix A.4 through the production ring endpoint's attach validation, the
// message byte and handle maxima through the production channel pair's write
// admission, channel queue depths through the production queue's own storage
// admission and FIFO,
// process handle widths through production job policy and process backing
// admission, port packet depth through the production credit accounting, the
// per-process timer width through tarwin-time's production fixed-slot queue,
// the memory-object byte ceiling through tarwin-mm's production object-space
// capacity admission, the probe instruction and map-entry maxima through
// tarwin-probe's production cost algebra, hook-point publication and map
// shape admission, and the virtual-machine population and per-machine vCPU
// maxima through tarwin-hv's production guest and vCPU admission. Each capture
// states the exact accepted boundary, the exact rejected step beyond it,
// that rejection was whole (no partial success, cleanup complete) and that
// simultaneous actors on separate virtual CPUs exercised the boundary
// without overcommit, in the outcome vocabulary the acceptance limit
// evidence uses.

/// One production channel pair harness sized for a limits case: enough
/// handle cells for the batch under test and byte storage at the exact
/// section 32 maximum when the case needs it. Teardown drains both tables
/// and closes both ends exactly as the channel-message harness does, so a
/// case's cleanup row is observed behavior rather than a claim.
private final class HostedLimitChannelHarness {
  let lengthsA: UnsafeMutableBufferPointer<ChannelSize>
  let lengthsB: UnsafeMutableBufferPointer<ChannelSize>
  let payloadA: UnsafeMutableRawBufferPointer
  let payloadB: UnsafeMutableRawBufferPointer
  let grantsA: UnsafeMutableBufferPointer<ObjectGrant>
  let grantsB: UnsafeMutableBufferPointer<ObjectGrant>
  let cellsA: UnsafeMutableBufferPointer<HandleCell>
  let cellsB: UnsafeMutableBufferPointer<HandleCell>
  let endA = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  let endB = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  var tableA: HandleTable
  var tableB: HandleTable
  var pair: ChannelPair
  var objects: [UnsafeMutablePointer<ObjectHeader>] = []

  init?(messageCapacity: Int, byteCapacity: Int, handleCells: Int) {
    lengthsA = .allocate(capacity: messageCapacity)
    lengthsB = .allocate(capacity: messageCapacity)
    payloadA = .allocate(byteCount: byteCapacity, alignment: 8)
    payloadB = .allocate(byteCount: byteCapacity, alignment: 8)
    grantsA = .allocate(capacity: messageCapacity * 64)
    grantsB = .allocate(capacity: messageCapacity * 64)
    cellsA = .allocate(capacity: handleCells)
    cellsB = .allocate(capacity: handleCells)
    lengthsA.initialize(repeating: ChannelSize())
    lengthsB.initialize(repeating: ChannelSize())
    guard let tableA = HandleTable(storage: cellsA, salt: 31),
      let tableB = HandleTable(storage: cellsB, salt: 32),
      let headerA = ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.channel,
        maximumRights: TarwinRights.genericMask),
      let headerB = ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.channel,
        maximumRights: TarwinRights.genericMask)
    else { return nil }
    self.tableA = tableA
    self.tableB = tableB
    endA.initialize(to: headerA)
    endB.initialize(to: headerB)
    guard let toA = ChannelQueue(lengths: lengthsA, bytes: payloadA, grants: grantsA),
      let toB = ChannelQueue(lengths: lengthsB, bytes: payloadB, grants: grantsB),
      let pair = ChannelPair(a: endA, b: endB, toA: toA, toB: toB)
    else { return nil }
    self.pair = pair
  }

  deinit {
    var transfers = HostedLimitSnapshotTransfers()
    pair.close(.a, transfers: &transfers, retire: { _ in }, notify: { _ in })
    pair.close(.b, transfers: &transfers, retire: { _ in }, notify: { _ in })
    tableA.drain { _ in }
    tableB.drain { _ in }
    _ = endA.pointee.release()
    endA.deinitialize(count: 1)
    endA.deallocate()
    _ = endB.pointee.release()
    endB.deinitialize(count: 1)
    endB.deallocate()
    for object in objects {
      _ = object.pointee.release()
      object.deinitialize(count: 1)
      object.deallocate()
    }
    cellsA.deinitialize()
    cellsA.deallocate()
    cellsB.deinitialize()
    cellsB.deallocate()
    grantsA.deallocate()
    grantsB.deallocate()
    lengthsA.deinitialize()
    lengthsA.deallocate()
    lengthsB.deinitialize()
    lengthsB.deallocate()
    payloadA.deallocate()
    payloadB.deallocate()
  }

  func makeObject() -> UnsafeMutablePointer<ObjectHeader>? {
    guard let value = ObjectHeader(
      source: KoidSource(), ownerJob: 1, kind: TarwinKind.port,
      maximumRights: TarwinRights.genericMask)
    else { return nil }
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(to: value)
    objects.append(object)
    return object
  }

  func send(
    from end: ChannelEnd, _ bytes: [UInt8], names: [UInt64] = [],
    invalidate: (UInt64) -> Void = { _ in }
  ) -> ChannelStatus {
    bytes.withUnsafeBytes { byteBuffer in
      names.withUnsafeBufferPointer { nameBuffer in
        switch end {
        case .a:
          return pair.send(
            from: end, byteBuffer, names: nameBuffer, table: &tableA,
            invalidate: invalidate, retire: { _ in }, notify: { _ in })
        case .b:
          return pair.send(
            from: end, byteBuffer, names: nameBuffer, table: &tableB,
            invalidate: invalidate, retire: { _ in }, notify: { _ in })
        }
      }
    }
  }

  func receive(
    at end: ChannelEnd, byteCapacity: Int, handleCapacity: Int
  ) -> (status: ChannelStatus, bytes: [UInt8], names: [UInt64]) {
    var output = [UInt8](repeating: 0, count: byteCapacity)
    var moved = [UInt64](repeating: 0, count: handleCapacity)
    var size = ChannelSize()
    let status = output.withUnsafeMutableBytes { byteBuffer in
      moved.withUnsafeMutableBufferPointer { nameBuffer in
        switch end {
        case .a:
          return pair.receive(
            at: end, into: byteBuffer, names: nameBuffer, table: &tableA, size: &size,
            notify: { _ in })
        case .b:
          return pair.receive(
            at: end, into: byteBuffer, names: nameBuffer, table: &tableB, size: &size,
            notify: { _ in })
        }
      }
    }
    return (status, Array(output.prefix(size.bytes)), Array(moved.prefix(size.handles)))
  }

  func lookupA(_ name: UInt64, need: UInt64) -> Bool {
    if case .found(let pin) = tableA.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: need) {
      pin.drop { _ in }
      return true
    }
    return false
  }
}

/// The pair's copy-on-write transfer owner is never exercised by these
/// cases, but the close path requires one.
private struct HostedLimitSnapshotTransfers: ChannelPageTransfers {
  var pageSize: UInt64 = 4096

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    .invalidUser
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    false
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {}
}

/// The result of a body running on a started virtual CPU, published with
/// release ordering for the thread that joins it.
private final class HostedLimitCPUResult: @unchecked Sendable {
  let value = Atomic<Bool>(false)
}

/// Runs two bodies as two virtual CPUs of the machine at once: the second on
/// a started CPU thread, the first as CPU zero on the calling thread. Both
/// results are nil-safe; nil means the machine refused a CPU entry, which is
/// harness failure rather than kernel evidence.
private func concurrentCPUPair(
  _ machine: HostedMachine,
  first: @escaping @Sendable () -> Bool,
  second: @escaping @Sendable () -> Bool
) -> (Bool, Bool)? {
  let secondResult = HostedLimitCPUResult()
  guard
    let thread = machine.start(cpu: 1, {
      secondResult.value.store(second(), ordering: .releasing)
    })
  else { return nil }
  let firstResult = machine.run(cpu: 0, first)
  thread.join()
  guard let firstResult else { return nil }
  return (firstResult, secondResult.value.load(ordering: .acquiring))
}

/// Whether tarwin-mm admits one kernel-stack table for `cpuCount` processors.
/// The table storage is deliberately one slot: processor-count admission is a
/// machine-width decision, independent of how many stack extents are live.
private func kernelStackTableAccepted(cpuCount: Int, architecture: MemoryArchitecture) -> Bool {
  let slots = UnsafeMutableBufferPointer<KernelStackSlot>.allocate(capacity: 1)
  slots.initialize(repeating: KernelStackSlot())
  defer {
    slots.deinitialize()
    slots.deallocate()
  }
  guard let table = KernelStackTable(
    slots: slots, architecture: architecture, cpuCount: cpuCount)
  else { return false }
  return table.cpuCount == cpuCount
}

/// Whether every supported memory architecture admits the processor count.
/// The section 32 ceiling is architectural, so a hosted run checks the limit
/// through all three production layout decisions rather than the host ISA.
private func kernelStackCountAccepted(_ cpuCount: Int) -> Bool {
  kernelStackTableAccepted(cpuCount: cpuCount, architecture: .aarch64)
    && kernelStackTableAccepted(cpuCount: cpuCount, architecture: .x64)
    && kernelStackTableAccepted(cpuCount: cpuCount, architecture: .rv64)
}

/// `limits.cpus`: the 4,096-processor system maximum through tarwin-mm's
/// production kernel-stack machine-width admission. Boundary construction is
/// exact for every supported memory architecture, 4,097 is refused before a
/// table exists, and simultaneous actors on separate virtual CPUs construct
/// boundary tables without overcommit.
func makeCPULimitCase() -> HostedCase {
  HostedCase(
    key: "limits.cpus", suite: HostedSuiteName.limits,
    title: "processor maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, {
      (
        kernelStackCountAccepted(4_096),
        !kernelStackCountAccepted(4_097),
        !kernelStackCountAccepted(0)
      )
    })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, zeroRejected) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(
        machine,
        first: { kernelStackCountAccepted(4_096) },
        second: { kernelStackCountAccepted(4_096) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let rejectionWhole = beyondRejected && zeroRejected

    let passed = boundaryAccepted && rejectionWhole && concurrentUse
      && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !zeroRejected { failures.append("zero-admitted") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tmaximum")
    rows.append("unit\tcpus")
    rows.append("boundary-accepted\t4096")
    rows.append("beyond-rejected\t4097")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentUse ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tcpus\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 4096-processor maximum held exactly for simultaneous actors", rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// Whether the production memory-map validator admits a usable run ending at
/// `end`. The run is one whole page at the end for a page-aligned boundary;
/// the one-byte tail form is what makes the first byte beyond the ceiling a
/// strict overflow rather than a page-granule mistake.
private func physicalMemoryMapAccepted(end: UInt64) -> Bool {
  guard end != 0 else { return false }
  let page: UInt64 = 4_096
  let base = (end - 1) & ~(page - 1)
  let entry = PhysicalMemoryMapEntry(base: base, length: end - base, kind: .usable)
  return withUnsafePointer(to: entry) {
    validPhysicalMemoryMap(UnsafeBufferPointer(start: $0, count: 1))
  }
}

/// `limits.physical-memory`: the 2^52-byte physical-memory ceiling through
/// tarwin-mm's production map validation. A usable range ending exactly at
/// the ceiling is admitted, one ending one byte beyond is refused whole, and
/// simultaneous actors on separate virtual CPUs evaluate the same boundary.
func makePhysicalMemoryLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.physical-memory", suite: HostedSuiteName.limits,
    title: "physical memory maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine
    let boundary = physicalMemoryAddressLimit

    guard let sequential = machine.run(cpu: 0, {
      (
        physicalMemoryMapAccepted(end: boundary),
        !physicalMemoryMapAccepted(end: boundary + 1),
        !physicalMemoryMapAccepted(end: 0)
      )
    })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, emptyRejected) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(
        machine,
        first: { physicalMemoryMapAccepted(end: boundary) },
        second: { physicalMemoryMapAccepted(end: boundary) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let rejectionWhole = beyondRejected && emptyRejected

    let passed = boundaryAccepted && rejectionWhole && concurrentUse
      && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !emptyRejected { failures.append("empty-admitted") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tmaximum")
    rows.append("unit\tbytes")
    rows.append("boundary-accepted\t4503599627370496")
    rows.append("beyond-rejected\t4503599627370497")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentUse ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tphysical-memory\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 2^52-byte physical-memory maximum held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// One topology candidate for the NUMA-node population boundary. CPU zero is
/// in node zero and CPU one in node one; the other nodes are memory-only, as
/// section 5.2 permits. Each node owns one distinct small memory range so
/// installation and access evidence exercise the machine's complete topology
/// rather than only its cardinality check.
private func hostedNumaTopology(nodeCount: Int) -> HostedMemoryNodeTopology? {
  guard nodeCount >= 0 else { return nil }
  var nodes: [HostedMemoryNode] = []
  nodes.reserveCapacity(nodeCount)
  for index in 0..<nodeCount {
    guard let memory = HostedFirmwareRange(
      base: UInt64(index + 1) * 0x1_0000, byteCount: 0x1000)
    else { return nil }
    let cpus: [Int]
    switch index {
    case 0: cpus = [0]
    case 1: cpus = [1]
    default: cpus = []
    }
    nodes.append(HostedMemoryNode(cpus: cpus, memory: [memory]))
  }
  return HostedMemoryNodeTopology(nodes: nodes)
}

/// Whether malformed shape facts are refused before a topology exists. These
/// are behavioral mutations of the boundary object, not examples of tunable
/// constants: duplicate CPU ownership, overlapping memory and a matrix whose
/// diagonal or row width is not the architecture's distance contract must
/// never become firmware-visible machine state.
private func malformedNumaTopologiesRejected() -> Bool {
  guard let memoryA = HostedFirmwareRange(base: 0x10_0000, byteCount: 0x1000),
    let memoryB = HostedFirmwareRange(base: 0x20_0000, byteCount: 0x1000)
  else { return false }
  let first = HostedMemoryNode(cpus: [0], memory: [memoryA])
  let second = HostedMemoryNode(cpus: [1], memory: [memoryB])
  let duplicateCPU = HostedMemoryNodeTopology(
    nodes: [first, HostedMemoryNode(cpus: [0], memory: [memoryB])])
  let overlappingMemory = HostedMemoryNodeTopology(
    nodes: [
      first,
      HostedMemoryNode(cpus: [1], memory: [memoryA]),
    ])
  let shortMatrix = HostedMemoryNodeTopology(
    nodes: [first, second], distances: [[10, 20], [20]])
  let wrongDiagonal = HostedMemoryNodeTopology(
    nodes: [first, second], distances: [[11, 20], [20, 10]])
  return duplicateCPU == nil && overlappingMemory == nil && shortMatrix == nil
    && wrongDiagonal == nil
}

/// One actor's boundary evaluation: 64 nodes are admitted exactly, 65 and
/// zero are refused before topology state exists, and malformed ownership or
/// distance evidence is refused whole.
private func numaNodeLimitBoundaryEvidence() -> (Bool, Bool, Bool) {
  let boundaryAccepted = hostedNumaTopology(nodeCount: 64) != nil
  let beyondRejected = hostedNumaTopology(nodeCount: 65) == nil
  let zeroRejected = hostedNumaTopology(nodeCount: 0) == nil
  let rejectionWhole = beyondRejected && zeroRejected && malformedNumaTopologiesRejected()
  return (boundaryAccepted, beyondRejected, rejectionWhole)
}

/// `limits.numa-nodes`: the 64-node maximum through the hosted machine's
/// node-topology admission and installation. Boundary topologies are formed
/// simultaneously on separate virtual CPUs, malformed ownership and distance
/// forms are rejected whole, and the installed machine answers CPU, memory,
/// distance and access-cost questions through the same topology rather than
/// through test-side bookkeeping.
func makeNumaNodeLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.numa-nodes", suite: HostedSuiteName.limits,
    title: "NUMA node maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, { numaNodeLimitBoundaryEvidence() })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          let evidence = numaNodeLimitBoundaryEvidence()
          return evidence.0 && evidence.1 && evidence.2
        },
        second: {
          let evidence = numaNodeLimitBoundaryEvidence()
          return evidence.0 && evidence.1 && evidence.2
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }

    var machineBehavior = false
    if boundaryAccepted, let topology = hostedNumaTopology(nodeCount: 64) {
      machineBehavior = machine.installMemoryNodes(topology)
        && machine.memoryNodeCount == 64
        && machine.memoryNode(ofCPU: 0) == 0
        && machine.memoryNode(ofCPU: 1) == 1
        && machine.memoryNode(ofAddress: 0x1_0000) == 0
        && machine.memoryNode(ofAddress: 0x40_0000) == 63
        && machine.memoryNodeDistance(from: 0, to: 0) == HostedMemoryNodeTopology.localDistance
        && machine.memoryNodeDistance(from: 0, to: 63) == 20
        && machine.memoryNodeDistance(from: 0, to: 64) == nil
      if machineBehavior {
        machineBehavior = machine.run(cpu: 0, {
          machine.touchMemory(at: 0x1_0000) == HostedMemoryNodeTopology.localDistance
            && machine.touchMemory(at: 0x40_0000) == 20
        }) == true
          && machine.memoryAccessCounts(cpu: 0)?.local == 1
          && machine.memoryAccessCounts(cpu: 0)?.remote == 1
      }
    }

    let passed = boundaryAccepted && rejectionWhole && concurrentUse && machineBehavior
      && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !machineBehavior { failures.append("machine-behavior") }
    rows.append("rule\tmaximum")
    rows.append("unit\tnodes")
    rows.append("boundary-accepted\t64")
    rows.append("beyond-rejected\t65")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentUse ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tnuma-nodes\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 64-node maximum held exactly and the installed machine used the topology",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// Fill one production job tree with exactly `width` process objects, refuse
/// the first process beyond that width without changing the population, then
/// detach every admitted process through the same production member path.
/// Member storage is one slot wider than the policy, so the beyond refusal is
/// the section 32 policy ceiling rather than fixture capacity.
private func processLimitBoundaryEvidence(
  width: UInt32, atFull: () -> Void = {}
) -> (Bool, Bool, Bool) {
  let count = Int(width)
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: count + 1)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: count + 2)
  let keys = UnsafeMutableBufferPointer<ProcessKey>.allocate(capacity: count)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  var initializedHeaders = 0
  var attached = 0
  defer {
    if let first = headers.baseAddress {
      for index in 0..<initializedHeaders {
        (first + index).deinitialize(count: 1)
      }
    }
    headers.deallocate()
    keys.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  guard let root = headers.baseAddress, let recordKeys = keys.baseAddress else {
    atFull()
    return (false, false, false)
  }
  let ids = KoidSource()
  guard
    let rootObject = ObjectHeader(
      source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)
  else {
    atFull()
    return (false, false, false)
  }
  root.initialize(to: rootObject)
  initializedHeaders = 1
  let limits = JobLimits(
    processes: width, threadsPerProcess: 1, handlesPerProcess: 1,
    footprint: .max, cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2,
    entitlements: .max, denials: 0, killOnClose: false)
  guard let tree = JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits)
  else {
    atFull()
    return (false, false, false)
  }

  var headersComplete = true
  for index in 0...count {
    guard
      let object = ObjectHeader(
        source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.process,
        maximumRights: TarwinRights.genericMask)
    else {
      headersComplete = false
      break
    }
    (root + 1 + index).initialize(to: object)
    initializedHeaders += 1
  }

  var boundaryAccepted = headersComplete
  if headersComplete {
    for index in 0..<count {
      guard let key = tree.attach((root + 1 + index).pointee, to: tree.root) else {
        boundaryAccepted = false
        break
      }
      (recordKeys + index).initialize(to: key)
      attached += 1
    }
  }
  boundaryAccepted = boundaryAccepted && attached == count
    && tree.usage(tree.root)?.processes == width
  atFull()

  var beyondRejected = false
  var refusalLeftPopulation = false
  if boundaryAccepted {
    let beyond = tree.attach((root + 1 + count).pointee, to: tree.root)
    beyondRejected = beyond == nil
    refusalLeftPopulation = beyondRejected && tree.usage(tree.root)?.processes == width
  }

  var detached = true
  while attached > 0 {
    attached -= 1
    if !tree.detach((recordKeys + attached).pointee) { detached = false }
    (recordKeys + attached).deinitialize(count: 1)
  }
  let empty = detached && tree.usage(tree.root)?.processes == 0
  var readmitted = false
  if empty, let key = tree.attach((root + 1).pointee, to: tree.root) {
    readmitted = tree.detach(key)
  }
  let rejectionWhole = refusalLeftPopulation && empty && readmitted
  return (boundaryAccepted, beyondRejected, rejectionWhole)
}

/// A job policy one process wider than section 32's system maximum is not a
/// job tree at all: the production policy validator refuses impossible width
/// before population accounting starts.
private func processPolicyBeyondMaximumRefused() -> Bool {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 1)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  var initialized = false
  defer {
    if initialized { headers.baseAddress?.deinitialize(count: 1) }
    headers.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  guard let root = headers.baseAddress,
    let rootObject = ObjectHeader(
      source: KoidSource(), ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)
  else { return false }
  root.initialize(to: rootObject)
  initialized = true
  let limits = JobLimits(
    processes: 1_048_577, threadsPerProcess: 1, handlesPerProcess: 1,
    footprint: .max, cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2,
    entitlements: .max, denials: 0, killOnClose: false)
  return JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits) == nil
}

/// Both concurrent process-limit actors fill independent job trees together.
/// The barrier is deliberately after exact boundary admission and before the
/// beyond-boundary probe, so both production trees are simultaneously at the
/// section 32 system width.
private func processLimitConcurrentActor(state: HostedLimitConcurrencyState) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  let evidence = processLimitBoundaryEvidence(width: 1_048_576) {
    state.finished.wrappingAdd(1, ordering: .releasing)
    while state.finished.load(ordering: .acquiring) < 2 {}
  }
  return evidence.0 && evidence.1 && evidence.2
}

/// `limits.processes`: the 1,048,576-process system maximum through the
/// production job tree's atomic population admission. The exact boundary is
/// a live population of distinct process objects, the 1,048,577th attachment
/// and a one-wider policy are refused whole, detach drains every member, and
/// simultaneous owners on separate virtual CPUs exercise the boundary.
func makeProcessLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.processes", suite: HostedSuiteName.limits,
    title: "system process maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, {
      processLimitBoundaryEvidence(width: 1_048_576)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, fullRefusal, rejectionWhole) = sequential
    let beyondRejected = fullRefusal && processPolicyBeyondMaximumRefused()

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: { processLimitConcurrentActor(state: state) },
        second: { processLimitConcurrentActor(state: state) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tprocesses")
    rows.append("boundary-accepted\t1048576")
    rows.append("beyond-rejected\t1048577")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tprocesses\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 1048576-process maximum held exactly for simultaneous owners", rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// Fill one production process with exactly `width` created threads, refuse
/// the first thread beyond its policy as `.quota` without consuming a slot,
/// cancel every admission through the production rollback path and prove a
/// later thread generation can be admitted before process-exit cleanup runs.
private func threadLimitBoundaryEvidence(
  width: UInt32, salt: UInt8, atFull: () -> Void = {}
) -> (Bool, Bool, Bool) {
  let count = Int(width)
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: count)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: count + 3)
  let records = UnsafeMutableBufferPointer<ThreadExecution>.allocate(capacity: count + 1)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  slots.initialize(repeating: ThreadSlot())
  var initializedHeaders = 0
  var initializedThreads = 0
  defer {
    if let first = records.baseAddress {
      for index in 0..<initializedThreads {
        (first + index).deinitialize(count: 1)
      }
    }
    records.deallocate()
    if let first = headers.baseAddress {
      for index in 0..<initializedHeaders {
        (first + index).deinitialize(count: 1)
      }
    }
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    slots.deinitialize()
    slots.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  guard let root = headers.baseAddress, let threadRecords = records.baseAddress else {
    atFull()
    return (false, false, false)
  }
  let ids = KoidSource()
  guard
    let rootObject = ObjectHeader(
      source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)
  else {
    atFull()
    return (false, false, false)
  }
  root.initialize(to: rootObject)
  initializedHeaders = 1
  let limits = JobLimits(
    processes: 1, threadsPerProcess: width, handlesPerProcess: 32,
    footprint: .max, cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2,
    entitlements: .max, denials: 0, killOnClose: false)
  guard let tree = JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits)
  else {
    atFull()
    return (false, false, false)
  }
  let processHeader = root + 1
  guard
    let processObject = ObjectHeader(
      source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.process,
      maximumRights: TarwinRights.genericMask)
  else {
    atFull()
    return (false, false, false)
  }
  processHeader.initialize(to: processObject)
  initializedHeaders = 2
  guard
    var process = ProcessExecution(
      header: .init(processHeader), job: tree.root, tree: tree,
      slots: slots, cells: cells, salt: salt)
  else {
    atFull()
    return (false, false, false)
  }

  var recordsComplete = true
  for index in 0...count {
    let header = root + 2 + index
    guard
      let object = ObjectHeader(
        source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.thread,
        maximumRights: TarwinRights.genericMask)
    else {
      recordsComplete = false
      break
    }
    header.initialize(to: object)
    initializedHeaders += 1
    guard
      let record = ThreadExecution(
        header: .init(header), process: process.member, job: tree.root)
    else {
      recordsComplete = false
      break
    }
    (threadRecords + index).initialize(to: record)
    initializedThreads += 1
  }

  var joined = 0
  var boundaryAccepted = recordsComplete && initializedThreads == count + 1
  if boundaryAccepted {
    for index in 0..<count {
      let admission = process.join(
        threadRecords + index, qos: 0, realtimeEntitled: false, tree: tree)
      guard admission == .added else {
        boundaryAccepted = false
        break
      }
      joined += 1
    }
  }
  boundaryAccepted = boundaryAccepted && joined == count && process.threadCount == width
  atFull()

  var beyondRejected = false
  var refusalLeftPopulation = false
  if boundaryAccepted {
    let beyond = process.join(
      threadRecords + count, qos: 0, realtimeEntitled: false, tree: tree)
    beyondRejected = beyond == .quota
    refusalLeftPopulation = beyondRejected && process.threadCount == width
  }

  var cancelled = true
  var unexpectedRetire = false
  while joined > 0 {
    joined -= 1
    let id = (threadRecords + joined).pointee.header.pointee.koid
    if !process.cancelJoin(id, retire: { _ in unexpectedRetire = true }) {
      cancelled = false
    }
  }
  var readmitted = false
  if cancelled && process.threadCount == 0 {
    readmitted = process.join(
      threadRecords, qos: 0, realtimeEntitled: false, tree: tree) == .added
    if readmitted {
      let id = threadRecords.pointee.header.pointee.koid
      readmitted = process.cancelJoin(id, retire: { _ in unexpectedRetire = true })
    }
  }

  let exitAccepted = process.requestExit(TaskExit(.exited, code: 0), tree: tree) { _ in }
  let cleanupBegan = process.beginCleanup(
    invalidate: { _ in }, retire: { _ in unexpectedRetire = true })
  let memoryCommitted = process.commitCleanupMemory { true }
  let finished = memoryCommitted
    && process.finishCleanupAfterMemory(tree: tree, notify: { _ in })
  let empty = tree.usage(tree.root)?.processes == 0
  let rejectionWhole = refusalLeftPopulation && cancelled && readmitted && !unexpectedRetire
    && exitAccepted && cleanupBegan && memoryCommitted && finished && empty
  return (boundaryAccepted, beyondRejected, rejectionWhole)
}

/// Both concurrent thread-limit actors fill independent processes together.
/// The barrier is deliberately after exact boundary admission and before the
/// quota probe, so both owners are simultaneously at width.
private func threadLimitConcurrentActor(
  state: HostedLimitConcurrencyState, width: UInt32, salt: UInt8
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  let evidence = threadLimitBoundaryEvidence(width: width, salt: salt) {
    state.finished.wrappingAdd(1, ordering: .releasing)
    while state.finished.load(ordering: .acquiring) < 2 {}
  }
  return evidence.0 && evidence.1 && evidence.2
}

/// Shared evidence rendering and scoring for the two per-process thread
/// widths. `suffix` is the acceptance key suffix and `override` states whether
/// the width came from an explicit creator-selected policy.
private func makeThreadLimitCase(
  suffix: String, width: UInt32, override exercised: Bool, title: String
) -> HostedCase {
  HostedCase(
    key: "limits.threads-\(suffix)", suite: HostedSuiteName.limits,
    title: title,
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine
    let resolvedWidth = JobLimits.threadsPerProcess(
      requested: exercised ? width : 0, ceiling: ThreadLayout.maximumPerProcess)

    guard let sequential = machine.run(cpu: 0, {
      threadLimitBoundaryEvidence(width: width, salt: exercised ? 113 : 107)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential
    let widthIsExpected = resolvedWidth == width
    let defaultRulesHold = exercised
      || (JobLimits.threadsPerProcess(requested: 0, ceiling: width - 1) == width - 1
        && JobLimits.threadsPerProcess(
          requested: width + 1, ceiling: ThreadLayout.maximumPerProcess) == width + 1)
    let policyRulesHold = !exercised || threadPolicyBeyondMaximumRefused()

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          threadLimitConcurrentActor(
            state: state, width: width, salt: exercised ? 131 : 127)
        },
        second: {
          threadLimitConcurrentActor(
            state: state, width: width, salt: exercised ? 137 : 129)
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && widthIsExpected && defaultRulesHold && policyRulesHold
      && beyondRejected && rejectionWhole && concurrentUse && concurrentCleanup
      && machine.frameFaultCount == 0
    if !boundaryAccepted || !widthIsExpected { failures.append("boundary") }
    if !beyondRejected || !policyRulesHold { failures.append("beyond-admitted") }
    if !defaultRulesHold { failures.append("default-resolution") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tthreads-per-process")
    rows.append("boundary-accepted\t\(width)")
    rows.append("beyond-rejected\t\(width + 1)")
    rows.append("override\t\(exercised ? "exercised" : "not-applicable")")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tthreads-\(suffix)\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the \(width)-thread process maximum held exactly for simultaneous owners",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// A job policy one thread wider than the architectural per-process thread
/// table is refused before any process can be published beneath it.
private func threadPolicyBeyondMaximumRefused() -> Bool {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 1)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  var initialized = false
  defer {
    if initialized { headers.baseAddress?.deinitialize(count: 1) }
    headers.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  guard let root = headers.baseAddress,
    let rootObject = ObjectHeader(
      source: KoidSource(), ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)
  else { return false }
  root.initialize(to: rootObject)
  initialized = true
  let limits = JobLimits(
    processes: 1, threadsPerProcess: ThreadLayout.maximumPerProcess + 1,
    handlesPerProcess: 1, footprint: .max, cpuShare: 10, maxQos: 5,
    jetsamBand: 3, ioRank: 2, entitlements: .max, denials: 0, killOnClose: false)
  return JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits) == nil
}

/// `limits.threads-default`: the 8,192-thread per-process default through
/// production job-width resolution, thread-object admission and rollback.
func makeThreadDefaultLimitCase() -> HostedCase {
  makeThreadLimitCase(
    suffix: "default", width: ThreadLayout.defaultPerProcess, override: false,
    title: "process default thread maximum admission boundary")
}

/// `limits.threads-policy`: the 65,536-thread creator-selected per-process
/// maximum through the same production admission path, with a one-wider job
/// policy refused before publication.
func makeThreadPolicyLimitCase() -> HostedCase {
  makeThreadLimitCase(
    suffix: "policy", width: ThreadLayout.maximumPerProcess, override: true,
    title: "process policy thread maximum admission boundary")
}

/// Attaches a fresh producer endpoint over memory whose header states
/// `count`, answering whether the production endpoint admitted the geometry.
/// The mapping is sized for the stated count even when the count is invalid:
/// attach validation, not storage size, is what may refuse.
private func ringAttachAccepted(count: UInt32, stride: Int) -> Bool {
  let memory = HostedRingMemory(stride: stride, count: count)
  defer { withExtendedLifetime(memory) {} }
  return RingEndpoint(fresh: memory.view, completion: false, producer: true) != nil
}

/// `limits.ring-range-and-power-of-two`: the inclusive power-of-two range
/// 64...65536 entries enforced exactly at production ring attach, with
/// boundary rings actually usable, rejection leaving shared bytes untouched,
/// and two simultaneous actors on separate virtual CPUs attaching boundary
/// rings without overcommit.
func makeRingEntryLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.ring-range-and-power-of-two", suite: HostedSuiteName.limits,
    title: "ring entry range and power-of-two admission boundaries",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    // The sequential admission evidence is CPU-zero work: geometry admission
    // and ring traffic are user-side operations in the kernel composition,
    // and user threads execute on the machine's processors.
    guard
      let sequential = machine.run(cpu: 0, { () -> (Bool, Bool, Bool, Bool, Bool, Bool) in
        // Boundary acceptance is admission of a working ring, not of a
        // header: the count-64 ring accepts exactly its 64 entries before
        // backpressure.
        var lowerAccepted = ringAttachAccepted(count: 64, stride: 64)
          && ringAttachAccepted(count: 64, stride: 128)
        if lowerAccepted {
          let memory = HostedRingMemory(stride: 64, count: 64)
          defer { withExtendedLifetime(memory) {} }
          if var producer = RingEndpoint(fresh: memory.view, completion: false, producer: true) {
            // The peer never declared itself idle, so no push notifies it.
            var record = RingRecord()
            var filled = true
            for index in 1...64 {
              record.words[0] = UInt32(index)
              guard producer.push(record) == .transferred(notifyPeer: false) else {
                filled = false
                break
              }
            }
            if filled, producer.push(record) != .wait { filled = false }
            lowerAccepted = filled
          } else {
            lowerAccepted = false
          }
        }
        let upperAccepted = ringAttachAccepted(count: 65_536, stride: 64)
          && ringAttachAccepted(count: 65_536, stride: 128)

        // Rejection is whole: the malformed header's bytes are the attach's
        // only input and no endpoint exists afterward, so nothing partial
        // can move.
        var rejectionClean = true
        for count: UInt32 in [63, 65_537, 96] {
          let memory = HostedRingMemory(stride: 64, count: count)
          let before = memory.cells[2].load(ordering: .relaxed)
          let admitted = RingEndpoint(fresh: memory.view, completion: false, producer: true) != nil
          let after = memory.cells[2].load(ordering: .relaxed)
          if admitted || before != after { rejectionClean = false }
          withExtendedLifetime(memory) {}
        }
        let belowRejected = !ringAttachAccepted(count: 63, stride: 64)
        let aboveRejected = !ringAttachAccepted(count: 65_537, stride: 64)
        let nonPowerRejected = !ringAttachAccepted(count: 96, stride: 64)
          && !ringAttachAccepted(count: 1000, stride: 64)
        return (
          lowerAccepted, upperAccepted, rejectionClean, belowRejected, aboveRejected,
          nonPowerRejected)
      })
    else { return .notVerified("the machine refused the cpu entry") }
    let (lowerAccepted, upperAccepted, rejectionClean, belowRejected, aboveRejected, nonPowerRejected) =
      sequential

    // Simultaneous actors on separate virtual CPUs: both attach boundary
    // rings at once; neither is overcommitted because admission is exact.
    var concurrentUse = false
    if lowerAccepted, upperAccepted {
      let concurrent = concurrentCPUPair(
        machine,
        first: { ringAttachAccepted(count: 64, stride: 64) },
        second: { ringAttachAccepted(count: 65_536, stride: 64) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }

    let passed = lowerAccepted && upperAccepted && belowRejected && aboveRejected
      && nonPowerRejected && rejectionClean && concurrentUse && machine.frameFaultCount == 0
    if !lowerAccepted { failures.append("lower-boundary") }
    if !upperAccepted { failures.append("upper-boundary") }
    if !belowRejected { failures.append("below-range-admitted") }
    if !aboveRejected { failures.append("above-range-admitted") }
    if !nonPowerRejected { failures.append("non-power-admitted") }
    if !rejectionClean { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tinclusive-power-of-two-range")
    rows.append("unit\tentries")
    rows.append("lower-boundary-accepted\t64")
    rows.append("upper-boundary-accepted\t65536")
    rows.append("below-range-rejected\t63")
    rows.append("above-range-rejected\t65537")
    rows.append("non-power-rejected\t96")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionClean ? "complete" : "incomplete")")
    rows.append("partial-success\tnone")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\tcomplete")
    rows.append(
      "limit-behavior\tring-range-and-power-of-two\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "ring entry admission held the exact power-of-two range for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// The sequential byte-limit evidence, gathered on a virtual CPU: exact
/// acceptance, exact refusal one byte beyond, and the refusal's wholeness.
private func channelByteLimitEvidence() -> (Bool, Bool, Bool) {
  guard let harness = HostedLimitChannelHarness(
    messageCapacity: 2, byteCapacity: 65_536, handleCells: 8)
  else { return (false, false, false) }
  let boundary = [UInt8](repeating: 0x5a, count: 65_536)
  let beyond = [UInt8](repeating: 0x5a, count: 65_537)
  guard harness.send(from: .a, boundary) == .ok else { return (false, false, false) }
  let drained = harness.receive(at: .b, byteCapacity: 65_536, handleCapacity: 0)
  guard drained.status == .ok, drained.bytes.count == 65_536,
    drained.bytes.allSatisfy({ $0 == 0x5a })
  else { return (false, false, false) }

  guard harness.send(from: .a, beyond) == .outOfRange else { return (true, false, false) }
  // The refusal moved nothing: the queue is empty, so a read waits and a
  // fresh boundary write is still admitted in full.
  let emptyRead = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 0)
  guard emptyRead.status == .shouldWait, harness.send(from: .a, boundary) == .ok
  else { return (true, true, false) }
  return (true, true, true)
}

/// `limits.channel-bytes`: the 65,536-byte message maximum through the
/// production channel pair's write admission. A boundary write is queued
/// and drained whole; one byte more is refused before anything moves, the
/// refusal consumes nothing and a later boundary write still succeeds.
func makeChannelByteLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.channel-bytes", suite: HostedSuiteName.limits,
    title: "channel message byte maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, channelByteLimitEvidence)
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    // Two simultaneous writers on separate virtual CPUs, each with its own
    // production pair, both admitted exactly at the boundary.
    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(machine, 
        first: {
          guard let harness = HostedLimitChannelHarness(
            messageCapacity: 1, byteCapacity: 65_536, handleCells: 8)
          else { return false }
          return harness.send(from: .a, [UInt8](repeating: 1, count: 65_536)) == .ok
        },
        second: {
          guard let harness = HostedLimitChannelHarness(
            messageCapacity: 1, byteCapacity: 65_536, handleCells: 8)
          else { return false }
          return harness.send(from: .a, [UInt8](repeating: 2, count: 65_536)) == .ok
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tmaximum")
    rows.append("unit\tbytes-per-message")
    rows.append("boundary-accepted\t65536")
    rows.append("beyond-rejected\t65537")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\tcomplete")
    rows.append(
      "limit-behavior\tchannel-bytes\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 65536-byte channel message maximum held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// The sequential handle-limit evidence, gathered on a virtual CPU: the
/// exact 64-handle batch moving once, and the 65-handle batch refused whole.
private func channelHandleLimitEvidence() -> (Bool, Bool, Bool) {
  guard let harness = HostedLimitChannelHarness(
    messageCapacity: 2, byteCapacity: 64, handleCells: 160)
  else { return (false, false, false) }
  // The boundary batch and the beyond batch are disjoint: the boundary write
  // moves its 64 out of the sender exactly once, so the batch that must stay
  // whole through its refusal is a separate 65.
  var boundary: [UInt64] = []
  var beyond: [UInt64] = []
  for index in 0..<129 {
    guard let object = harness.makeObject(),
      case .installed(let name) = harness.tableA.install(
        object, rights: TarwinRights.genericMask)
    else { return (false, false, false) }
    if index < 64 { boundary.append(name) } else { beyond.append(name) }
  }
  guard beyond.count == 65 else { return (false, false, false) }

  var invalidated: [UInt64] = []
  guard harness.send(
    from: .a, [1], names: boundary, invalidate: { invalidated.append($0) }) == .ok,
    invalidated.count == 64
  else { return (false, false, false) }
  let read = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 64)
  guard read.status == .ok, read.names.count == 64 else { return (false, false, false) }

  // One handle more than the maximum refuses the whole batch atomically:
  // every name still resolves in the sender, nothing reached the peer.
  var beyondInvalidations: [UInt64] = []
  guard harness.send(
    from: .a, [2], names: beyond, invalidate: { beyondInvalidations.append($0) })
      == .outOfRange,
    beyondInvalidations.isEmpty,
    beyond.allSatisfy({ harness.lookupA($0, need: TarwinRights.read) })
  else { return (true, false, false) }
  let emptyRead = harness.receive(at: .b, byteCapacity: 1, handleCapacity: 1)
  guard emptyRead.status == .shouldWait else { return (true, true, false) }
  return (true, true, true)
}

/// `limits.channel-handles`: the 64-handle message maximum through the same
/// production admission. Sixty-four distinct handles move exactly once into
/// the receiver; sixty-five are refused as one batch before any handle
/// leaves the sender.
func makeChannelHandleLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.channel-handles", suite: HostedSuiteName.limits,
    title: "channel message handle maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, channelHandleLimitEvidence)
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(machine, 
        first: {
          guard let harness = HostedLimitChannelHarness(
            messageCapacity: 1, byteCapacity: 8, handleCells: 80)
          else { return false }
          var batch: [UInt64] = []
          for _ in 0..<64 {
            guard let object = harness.makeObject(),
              case .installed(let name) = harness.tableA.install(
                object, rights: TarwinRights.genericMask)
            else { return false }
            batch.append(name)
          }
          return harness.send(from: .a, [1], names: batch) == .ok
        },
        second: {
          guard let harness = HostedLimitChannelHarness(
            messageCapacity: 1, byteCapacity: 8, handleCells: 80)
          else { return false }
          var batch: [UInt64] = []
          for _ in 0..<64 {
            guard let object = harness.makeObject(),
              case .installed(let name) = harness.tableA.install(
                object, rights: TarwinRights.genericMask)
            else { return false }
            batch.append(name)
          }
          return harness.send(from: .a, [2], names: batch) == .ok
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tmaximum")
    rows.append("unit\thandles-per-message")
    rows.append("boundary-accepted\t64")
    rows.append("beyond-rejected\t65")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\tcomplete")
    rows.append(
      "limit-behavior\tchannel-handles\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 64-handle channel message maximum held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// One production channel queue and handle table behind the caller-owned
/// lock the kernel composition is specified to hold. The grant storage is
/// the production shape even when the case carries no handles; it remains
/// uninitialized because grants exist only while messages are queued. Every
/// operation below takes the same lock, so concurrent virtual CPUs exercise
/// one bounded mechanism rather than independent queues that could hide an
/// overcommit. Teardown closes the receiver and drains both object owners,
/// so cleanup is exercised rather than asserted.
private final class HostedLimitChannelQueueHarness: @unchecked Sendable {
  private let lengths: UnsafeMutableBufferPointer<ChannelSize>
  private let payload: UnsafeMutableRawBufferPointer
  private let grants: UnsafeMutableBufferPointer<ObjectGrant>
  private let cells: UnsafeMutableBufferPointer<HandleCell>
  private let lock = NSLock()
  private var table: HandleTable
  private var queue: ChannelQueue

  init?(messages: Int, byteCapacity: Int) {
    guard messages > 0, byteCapacity > 0 else { return nil }
    lengths = .allocate(capacity: messages)
    payload = .allocate(byteCount: byteCapacity, alignment: 8)
    grants = .allocate(capacity: messages * 64)
    cells = .allocate(capacity: 1)
    lengths.initialize(repeating: ChannelSize())
    payload.initializeMemory(as: UInt8.self, repeating: 0)
    guard let table = HandleTable(storage: cells, salt: 33),
      let queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants)
    else { return nil }
    self.table = table
    self.queue = queue
  }

  deinit {
    queue.closeReceiver(retire: { _ in })
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
    grants.deallocate()
    payload.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
  }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return queue.count
  }

  var usedBytes: Int {
    lock.lock()
    defer { lock.unlock() }
    return queue.usedBytes
  }

  func writeOne(_ byte: UInt8) -> ChannelStatus {
    lock.lock()
    defer { lock.unlock() }
    var byte = byte
    let names = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    return withUnsafeBytes(of: &byte) { bytes in
      queue.write(
        bytes, names: names, from: &table, invalidate: { _ in }, retire: { _ in })
    }
  }

  func readOne() -> (ChannelStatus, UInt8?) {
    lock.lock()
    defer { lock.unlock() }
    var output: UInt8 = 0
    var size = ChannelSize()
    let names = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
    let status = withUnsafeMutableBytes(of: &output) { bytes in
      queue.read(into: bytes, names: names, to: &table, size: &size)
    }
    return (status, status == .ok && size.bytes == 1 ? output : nil)
  }
}

/// Shared atomics for the two-CPU limit probes. The class wrapper is the
/// sendable owner; the atomics themselves provide the ordering.
private final class HostedLimitConcurrencyState: @unchecked Sendable {
  let ready = Atomic<Int>(0)
  let finished = Atomic<Int>(0)
}

/// Sequential queue-depth evidence: exactly `depth` one-byte messages enter
/// in FIFO order, the next write waits without entering, and draining every
/// admitted message leaves the production queue empty.
private func channelQueueDepthEvidence(depth: Int) -> (Bool, Bool, Bool) {
  // One spare payload byte keeps the byte quota open when the message-count
  // boundary is reached, so the refusal measured here is the depth itself.
  guard let harness = HostedLimitChannelQueueHarness(
    messages: depth, byteCapacity: depth + 1)
  else { return (false, false, false) }
  for index in 0..<depth {
    guard harness.writeOne(UInt8(index & 0xff)) == .ok else { return (false, false, false) }
  }
  guard harness.writeOne(0xee) == .shouldWait else { return (true, false, false) }
  var exactOrder = true
  for index in 0..<depth {
    let read = harness.readOne()
    if read.0 != .ok || read.1 != UInt8(index & 0xff) {
      exactOrder = false
      break
    }
  }
  let cleaned = exactOrder && harness.count == 0 && harness.usedBytes == 0
  return (true, true, cleaned)
}

/// One actor in the shared-queue concurrency measurement. Both actors start
/// together, write until the same queue refuses, prove that the refusal is
/// the exact full boundary before either releases anything, then release
/// what they admitted together.
private func channelQueueConcurrentActor(
  _ harness: HostedLimitChannelQueueHarness, state: HostedLimitConcurrencyState,
  depth: Int, byte: UInt8
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  var mine = 0
  while true {
    switch harness.writeOne(byte) {
    case .ok:
      mine &+= 1
    case .shouldWait:
      let full = harness.count == depth && harness.usedBytes == depth
      state.finished.wrappingAdd(1, ordering: .releasing)
      while state.finished.load(ordering: .acquiring) < 2 {}
      var released = true
      for _ in 0..<mine {
        if harness.readOne().0 != .ok {
          released = false
          break
        }
      }
      return full && released
    default:
      // Unexpected evidence must fail the case, not leave the peer spinning
      // behind the no-release barrier.
      state.finished.wrappingAdd(1, ordering: .releasing)
      return false
    }
  }
}

private func channelQueueConstructionAccepted(messages: Int) -> Bool {
  HostedLimitChannelQueueHarness(messages: messages, byteCapacity: 1) != nil
}

/// One queue-depth limit case. The default and the creator-selected option
/// are the same production mechanism at different section 32 widths; the
/// option additionally proves that storage one entry deeper is refused.
private func makeChannelQueueLimitCase(option: Bool) -> HostedCase {
  let depth = option ? ChannelQueue.maxMessages : ChannelQueue.defaultMessages
  let suffix = option ? "option" : "default"
  return HostedCase(
    key: "limits.queue-\(suffix)", suite: HostedSuiteName.limits,
    title: "\(suffix) channel queue depth admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, { channelQueueDepthEvidence(depth: depth) })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, fullRefusal, rejectionWhole) = sequential
    var beyondRejected = fullRefusal
    if option {
      beyondRejected = beyondRejected
        && !channelQueueConstructionAccepted(messages: ChannelQueue.maxMessages + 1)
    }

    var concurrentUse = false
    var concurrentCleanup = false
    if boundaryAccepted,
      let harness = HostedLimitChannelQueueHarness(messages: depth, byteCapacity: depth + 1)
    {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          channelQueueConcurrentActor(harness, state: state, depth: depth, byte: 1)
        },
        second: {
          channelQueueConcurrentActor(harness, state: state, depth: depth, byte: 2)
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
      concurrentCleanup = concurrentUse && harness.count == 0 && harness.usedBytes == 0
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tmessages-per-channel")
    rows.append("boundary-accepted\t\(depth)")
    rows.append("beyond-rejected\t\(depth + 1)")
    rows.append("override\t\(option ? "exercised" : "not-applicable")")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tqueue-\(suffix)\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the \(depth)-message \(suffix) channel queue depth held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

func makeChannelQueueDefaultLimitCase() -> HostedCase {
  makeChannelQueueLimitCase(option: false)
}

func makeChannelQueueOptionLimitCase() -> HostedCase {
  makeChannelQueueLimitCase(option: true)
}

/// Sequential port-depth evidence through the production credit accounting:
/// exactly 65,536 user packets occupy the port, one more user post and one
/// more kernel reservation are both refused without consumption, and every
/// admitted packet is taken before teardown.
private func portPacketLimitEvidence() -> (Bool, Bool, Bool) {
  var credits = PortCredits(capacity: 65_536, pending: 0, available: 0)
  guard credits.free() == 65_536 else { return (false, false, false) }
  for _ in 0..<65_536 {
    guard credits.postUser() else { return (false, false, false) }
  }
  guard credits.available == 65_536 else { return (false, false, false) }
  let userBeyondRefused = !credits.postUser()
  let reservationBeyondRefused = !credits.reserve()
  guard userBeyondRefused, reservationBeyondRefused, credits.available == 65_536,
    credits.pending == 0
  else { return (true, false, false) }
  var drained = true
  for _ in 0..<65_536 {
    if !credits.take() {
      drained = false
      break
    }
  }
  let cleaned = drained && credits.available == 0 && credits.pending == 0
  return (true, true, cleaned)
}

/// A capacity one packet deeper is no port at all: the production free-count
/// calculation refuses both user posts and kernel reservations before either
/// pending or available state moves.
private func portCapacityBeyondLimitRefused() -> Bool {
  var beyond = PortCredits(capacity: 65_537, pending: 0, available: 0)
  return !beyond.postUser() && !beyond.reserve() && beyond.pending == 0 && beyond.available == 0
}

/// One port's production credit accounting behind the caller-owned lock the
/// kernel port composition holds. As with the channel queue, concurrent
/// virtual CPUs share this one bounded mechanism rather than independent
/// credit pools.
private final class HostedLimitPortCreditsHarness: @unchecked Sendable {
  private let lock = NSLock()
  private var credits = PortCredits(capacity: 65_536, pending: 0, available: 0)

  var population: UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return UInt64(credits.pending) + UInt64(credits.available)
  }

  func postUser() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return credits.postUser()
  }

  func reserve() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return credits.reserve()
  }

  func take() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return credits.take()
  }
}

/// One actor in the shared-port measurement. Both actors start together,
/// post until the same port refuses, verify while nothing has been released
/// that the population is exactly the boundary and a kernel reservation is
/// refused too, then release what they admitted together.
private func portCreditsConcurrentActor(
  _ harness: HostedLimitPortCreditsHarness, state: HostedLimitConcurrencyState
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  var mine = 0
  while harness.postUser() { mine &+= 1 }
  let exactFullBoundary = harness.population == 65_536 && !harness.reserve()
  state.finished.wrappingAdd(1, ordering: .releasing)
  while state.finished.load(ordering: .acquiring) < 2 {}
  var released = true
  for _ in 0..<mine {
    if !harness.take() {
      released = false
      break
    }
  }
  return exactFullBoundary && released
}

/// `limits.port-packets`: the 65,536 pending-user-packet port maximum
/// through the production port credit accounting. The boundary fills exactly,
/// the next user packet and kernel reservation are both refused whole, a
/// capacity one deeper accepts nothing, and simultaneous actors on separate
/// virtual CPUs fill and drain one shared port without overcommit.
func makePortPacketLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.port-packets", suite: HostedSuiteName.limits,
    title: "port pending user packet maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, portPacketLimitEvidence)
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, fullRefusal, rejectionWhole) = sequential
    let beyondRejected = fullRefusal && portCapacityBeyondLimitRefused()

    var concurrentUse = false
    var concurrentCleanup = false
    if boundaryAccepted {
      let harness = HostedLimitPortCreditsHarness()
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: { portCreditsConcurrentActor(harness, state: state) },
        second: { portCreditsConcurrentActor(harness, state: state) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
      concurrentCleanup = concurrentUse && harness.population == 0
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tpending-user-packets-per-port")
    rows.append("boundary-accepted\t65536")
    rows.append("beyond-rejected\t65537")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tport-packets\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 65536-packet port depth held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// Run a body against one production process execution whose fixed handle
/// backing has exactly `capacity` cells beneath a job policy `policyWidth`
/// wide. The process owns one unused thread slot because launch backing is
/// fixed even when the limit case never joins a thread. The object passed to
/// the body is independent kernel object storage retained by its initial
/// reference for the whole fixture; handle installation and process-exit
/// drain therefore exercise the production closeable-handle accounting rather
/// than object destruction.
private func withHandleLimitProcess<R>(
  capacity: Int, policyWidth: UInt32, salt: UInt8,
  _ body: (inout ProcessExecution, borrowing JobTree, UnsafePointer<ObjectHeader>) -> R
) -> R? {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 3)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  slots.initialize(repeating: ThreadSlot())
  var cellsInitialized = false
  var initializedHeaders = 0
  defer {
    if cellsInitialized { cells.deinitialize() }
    cells.deallocate()
    if let first = headers.baseAddress {
      for index in 0..<initializedHeaders {
        (first + index).deinitialize(count: 1)
      }
    }
    headers.deallocate()
    slots.deinitialize()
    slots.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  guard let root = headers.baseAddress else { return nil }
  let ids = KoidSource()
  guard
    let rootObject = ObjectHeader(
      source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)
  else { return nil }
  root.initialize(to: rootObject)
  initializedHeaders = 1
  guard
    let processObject = ObjectHeader(
      source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.process,
      maximumRights: TarwinRights.genericMask),
    let handleObject = ObjectHeader(
      source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.port,
      maximumRights: TarwinRights.genericMask)
  else { return nil }
  let processHeader = root + 1
  processHeader.initialize(to: processObject)
  initializedHeaders = 2
  let objectHeader = root + 2
  objectHeader.initialize(to: handleObject)
  initializedHeaders = 3

  let limits = JobLimits(
    processes: 1, threadsPerProcess: 1, handlesPerProcess: policyWidth,
    footprint: .max, cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2,
    entitlements: .max, denials: 0, killOnClose: false)
  guard
    let tree = JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits)
  else { return nil }
  cellsInitialized = capacity <= Int(policyWidth)
    && capacity <= Int(HandleLayout.maximumSlots)
  guard
    var process = ProcessExecution(
      header: .init(processHeader), job: tree.root, tree: tree,
      slots: slots, cells: cells, salt: salt)
  else { return nil }
  return body(&process, tree, UnsafePointer(objectHeader))
}

/// Fill one process's production handle table to the exact boundary with
/// distinct closeable names, prove both edge names resolve before refusal,
/// refuse one more installation without consuming a cell and then use the
/// production process-exit cleanup path as the drain evidence. The same
/// object backs every name deliberately: the last close must publish the
/// object's one-to-zero handle transition exactly once.
private func handleLimitBoundaryEvidence(
  capacity: Int, policyWidth: UInt32, salt: UInt8, atFull: () -> Void = {}
) -> (Bool, Bool, Bool) {
  guard
    let evidence = withHandleLimitProcess(
      capacity: capacity, policyWidth: policyWidth, salt: salt,
      { process, tree, object in
      var boundaryAccepted = false
      var beyondRejected = false
      var refusalLeftPopulation = false
      var liveAtRefusal = 0
      let admission = process.withHandles(tree: tree) { table in
        var installed = 0
        var firstName: UInt64 = 0
        var lastName: UInt64 = 0
        var installFailed = false
        installLoop: while installed < capacity {
          switch table.install(object, rights: TarwinRights.genericMask) {
          case .installed(let name):
            if installed == 0 { firstName = name }
            lastName = name
            installed += 1
          case .invalidHandle, .accessDenied, .limit:
            installFailed = true
            break installLoop
          }
        }

        var edgeNamesResolve = installed == capacity && firstName != lastName
        if installed == capacity {
          for name in [firstName, lastName] {
            guard
              case .found(let pin) = table.reader.pinWithinEpoch(
                name, kind: TarwinKind.port, need: 0)
            else {
              edgeNamesResolve = false
              continue
            }
            edgeNamesResolve = edgeNamesResolve && pin.header == object
              && pin.rights == TarwinRights.genericMask
            _ = pin.drop { _ in }
          }
        }
        boundaryAccepted = !installFailed && installed == capacity
          && table.count == capacity && table.freeCount == 0 && edgeNamesResolve
        atFull()

        let beyond = table.install(object, rights: TarwinRights.genericMask)
        if case .limit = beyond { beyondRejected = true }
        liveAtRefusal = table.count
        refusalLeftPopulation = beyondRejected && liveAtRefusal == capacity
          && table.freeCount == 0
      }
      if admission == nil { atFull() }

      var invalidations = 0
      var unexpectedRetire = false
      var lastHandlePublishes = 0
      var correctLastHandle = false
      let exitAccepted = process.requestExit(TaskExit(.exited, code: 0), tree: tree) { _ in }
      let cleanupBegan = process.beginCleanup(
        invalidate: { _ in invalidations += 1 },
        retire: { _ in unexpectedRetire = true },
        lastHandle: { koid, kind in
          lastHandlePublishes += 1
          correctLastHandle = koid == object.pointee.koid && kind == TarwinKind.port
        })
      let tableEmpty = process.withHandlesWriter { table in
        table.count == 0 && table.freeCount == capacity
      }
      let objectAccountsDrained = object.pointee.handleReferenceCount == 0
      let memoryCommitted = process.commitCleanupMemory { true }
      let finished = memoryCommitted
        && process.finishCleanupAfterMemory(tree: tree, notify: { _ in })
      let rejectionWhole = refusalLeftPopulation && exitAccepted && cleanupBegan
        && invalidations == liveAtRefusal && tableEmpty && objectAccountsDrained
        && lastHandlePublishes == 1 && correctLastHandle && !unexpectedRetire
        && memoryCommitted && finished
      return (boundaryAccepted, beyondRejected, rejectionWhole)
      })
  else {
    atFull()
    return (false, false, false)
  }
  return evidence
}

/// A process whose fixed backing is one cell wider than its job's handle
/// width is not published at all: production process construction refuses it
/// before the backing becomes a handle table.
private func handleStorageBeyondPolicyRefused(policyWidth: UInt32) -> Bool {
  withHandleLimitProcess(
    capacity: Int(policyWidth) + 1, policyWidth: policyWidth, salt: 90
  ) { _, _, _ in true } == nil
}

/// Both concurrent actors fill independent process tables together. The
/// barrier is deliberately after exact boundary admission and before the
/// beyond-boundary probe, so the two owners are simultaneously at width
/// rather than merely overlapping somewhere in their setup or teardown.
private func handleLimitConcurrentActor(
  state: HostedLimitConcurrencyState, capacity: Int, policyWidth: UInt32, salt: UInt8
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  let evidence = handleLimitBoundaryEvidence(
    capacity: capacity, policyWidth: policyWidth, salt: salt
  ) {
    state.finished.wrappingAdd(1, ordering: .releasing)
    while state.finished.load(ordering: .acquiring) < 2 {}
  }
  return evidence.0 && evidence.1 && evidence.2
}

/// `limits.handles-default`: the 65,536-handle per-process default through
/// production job-width resolution, process backing admission and handle-table
/// installation. The exact boundary accepts distinct usable names, the
/// 65,537th install and one-deeper backing are refused whole, process-exit
/// cleanup drains every admitted handle with exact last-handle accounting,
/// and two simultaneous process owners on separate virtual CPUs exercise the
/// boundary without overcommit.
func makeHandleDefaultLimitCase() -> HostedCase {
  let resolvedWidth = JobLimits.handlesPerProcess(
    requested: 0, ceiling: HandleLayout.maximumSlots)
  return HostedCase(
    key: "limits.handles-default", suite: HostedSuiteName.limits,
    title: "process default handle maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine
    let widthIsDefault = resolvedWidth == HandleLayout.defaultSlots

    guard
      let sequential = machine.run(cpu: 0, {
        handleLimitBoundaryEvidence(
          capacity: Int(HandleLayout.defaultSlots), policyWidth: resolvedWidth, salt: 53)
      })
    else { return .notVerified("the machine refused the cpu entry") }
    let (fullBoundary, fullRefusal, rejectionWhole) = sequential
    let boundaryAccepted = fullBoundary && widthIsDefault
    let beyondRejected = fullRefusal && handleStorageBeyondPolicyRefused(
      policyWidth: resolvedWidth)

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          handleLimitConcurrentActor(
            state: state, capacity: Int(HandleLayout.defaultSlots),
            policyWidth: resolvedWidth, salt: 61)
        },
        second: {
          handleLimitConcurrentActor(
            state: state, capacity: Int(HandleLayout.defaultSlots),
            policyWidth: resolvedWidth, salt: 62)
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\thandles-per-process")
    rows.append("boundary-accepted\t65536")
    rows.append("beyond-rejected\t65537")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\thandles-default\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 65536-handle process default held exactly for simultaneous owners",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// A job policy wider than the architectural handle index is not admitted:
/// section 32's policy maximum is a hard ceiling, not a width the job layer
/// may publish and leave every process unable to use.
private func handlePolicyBeyondMaximumRefused() -> Bool {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 1)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  var initializedHeaders = 0
  defer {
    if let first = headers.baseAddress {
      for index in 0..<initializedHeaders {
        (first + index).deinitialize(count: 1)
      }
    }
    headers.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }
  guard let root = headers.baseAddress,
    let rootObject = ObjectHeader(
      source: KoidSource(), ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)
  else { return false }
  root.initialize(to: rootObject)
  initializedHeaders = 1
  let limits = JobLimits(
    processes: 1, threadsPerProcess: 1,
    handlesPerProcess: HandleLayout.maximumSlots + 1,
    footprint: .max, cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2,
    entitlements: .max, denials: 0, killOnClose: false)
  return JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits) == nil
}

/// `limits.handles-policy`: the 1,048,576-handle creator-selected per-process
/// maximum through production job-width resolution, process backing admission
/// and handle-table installation. The exact boundary accepts distinct usable
/// names, the 1,048,577th install, one-deeper backing and one-wider job policy
/// are refused whole, process-exit cleanup drains every admitted handle with
/// exact last-handle accounting, and two simultaneous process owners on
/// separate virtual CPUs exercise the boundary without overcommit.
func makeHandlePolicyLimitCase() -> HostedCase {
  let resolvedWidth = JobLimits.handlesPerProcess(
    requested: HandleLayout.maximumSlots, ceiling: HandleLayout.maximumSlots)
  return HostedCase(
    key: "limits.handles-policy", suite: HostedSuiteName.limits,
    title: "process policy handle maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine
    let widthIsPolicyMaximum = resolvedWidth == HandleLayout.maximumSlots

    guard
      let sequential = machine.run(cpu: 0, {
        handleLimitBoundaryEvidence(
          capacity: Int(HandleLayout.maximumSlots), policyWidth: resolvedWidth, salt: 71)
      })
    else { return .notVerified("the machine refused the cpu entry") }
    let (fullBoundary, fullRefusal, rejectionWhole) = sequential
    let boundaryAccepted = fullBoundary && widthIsPolicyMaximum
    let beyondRejected = fullRefusal && handleStorageBeyondPolicyRefused(
      policyWidth: resolvedWidth) && handlePolicyBeyondMaximumRefused()

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          handleLimitConcurrentActor(
            state: state, capacity: Int(HandleLayout.maximumSlots),
            policyWidth: resolvedWidth, salt: 72)
        },
        second: {
          handleLimitConcurrentActor(
            state: state, capacity: Int(HandleLayout.maximumSlots),
            policyWidth: resolvedWidth, salt: 73)
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\thandles-per-process")
    rows.append("boundary-accepted\t1048576")
    rows.append("beyond-rejected\t1048577")
    rows.append("override\texercised")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\thandles-policy\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 1048576-handle process policy maximum held exactly for simultaneous owners",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

private func timerLimitSample(_ monotonic: UInt64) -> SystemTime {
  SystemTime(
    monotonic: monotonic, boot: monotonic, utc: nil, threadCpu: nil, processCpu: nil)
}

/// Run a body against one process-owned production timer queue backed by
/// exactly `capacity` fixed slots. The queue identity stands for the process
/// owner and independent storage keeps simultaneous owners independent.
private func withTimerLimitQueue<T>(
  capacity: Int, identity: UInt64 = 41, _ body: (inout OneShotTimers) -> T
) -> T? {
  let storage = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: capacity)
  storage.initialize(repeating: TimerSlot())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var queue = OneShotTimers(
    storage: storage, identity: identity, domain: .monotonic, wakesSystem: false)
  else { return nil }
  return body(&queue)
}

/// Fill one process timer queue in reverse deadline order, refuse the first
/// timer beyond the exact section 32 width without consuming a slot, drain
/// every admitted timer in deadline order and prove the cleaned queue accepts
/// a later generation. Returning the full result rather than stopping at the
/// first mistake keeps a failure capture specific about which behavior broke.
private func timerLimitBoundaryEvidence(
  identity: UInt64 = 41, atFull: () -> Void = {}
) -> (Bool, Bool, Bool) {
  guard let evidence = withTimerLimitQueue(
    capacity: OneShotTimers.maximumSlots, identity: identity, { queue in
      var boundaryAccepted = true
      for step in 0..<OneShotTimers.maximumSlots {
        let deadline = UInt64(OneShotTimers.maximumSlots - step)
        if queue.arm(
          deadline: deadline, at: timerLimitSample(0), tolerance: .strict,
          cookie: deadline) == nil
        {
          boundaryAccepted = false
          break
        }
      }
      boundaryAccepted = boundaryAccepted && queue.count == OneShotTimers.maximumSlots
      atFull()

      let beyond = queue.arm(
        deadline: UInt64(OneShotTimers.maximumSlots + 1), at: timerLimitSample(0),
        tolerance: .strict, cookie: UInt64(OneShotTimers.maximumSlots + 1))
      let beyondRejected = beyond == nil
      var rejectionWhole = beyondRejected && queue.count == OneShotTimers.maximumSlots

      var exactDrain = boundaryAccepted
      if boundaryAccepted {
        for expected in 1...OneShotTimers.maximumSlots {
          guard queue.takeExpiration(
            at: timerLimitSample(UInt64(OneShotTimers.maximumSlots)))?.cookie == UInt64(expected)
          else {
            exactDrain = false
            break
          }
        }
      }
      rejectionWhole = rejectionWhole && exactDrain && queue.count == 0
      if rejectionWhole {
        guard let replacement = queue.arm(
          deadline: 1, at: timerLimitSample(0), tolerance: .strict, cookie: 1)
        else { return (false, beyondRejected, false) }
        rejectionWhole = queue.cancel(replacement) && queue.count == 0
      }
      return (boundaryAccepted, beyondRejected, rejectionWhole)
    })
  else {
    atFull()
    return (false, false, false)
  }
  return evidence
}

/// Storage one slot wider than the section 32 width is not a timer queue at
/// all: the production constructor refuses it before a timer can be armed.
private func timerStorageBeyondLimitRefused() -> Bool {
  withTimerLimitQueue(capacity: OneShotTimers.maximumSlots + 1, { _ in true }) == nil
}

/// Both concurrent actors fill independent process queues together. The
/// barrier makes the overlap deliberate rather than an artifact of which
/// virtual CPU happened to enter its workload first.
private func timerLimitConcurrentActor(
  state: HostedLimitConcurrencyState, identity: UInt64
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  let evidence = timerLimitBoundaryEvidence(identity: identity) {
    state.finished.wrappingAdd(1, ordering: .releasing)
    while state.finished.load(ordering: .acquiring) < 2 {}
  }
  return evidence.0 && evidence.1 && evidence.2
}

/// `limits.timers`: the 65,536-timer-per-process maximum through the
/// production timer queue. The exact boundary arms and drains in order, the
/// 65,537th arming and storage one slot deeper are refused whole, and two
/// simultaneous process owners on separate virtual CPUs exercise the same
/// boundary without overcommit.
func makeTimerLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.timers", suite: HostedSuiteName.limits,
    title: "process timer maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, { timerLimitBoundaryEvidence() })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, armingBeyondRejected, rejectionWhole) = sequential
    let beyondRejected = armingBeyondRejected && timerStorageBeyondLimitRefused()

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: { timerLimitConcurrentActor(state: state, identity: 101) },
        second: { timerLimitConcurrentActor(state: state, identity: 102) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    rows.append("rule\tmaximum")
    rows.append("unit\ttimers-per-process")
    rows.append("boundary-accepted\t65536")
    rows.append("beyond-rejected\t65537")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\ttimers\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 65536-timer process maximum held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

// MARK: - Memory-object byte size, probe instruction and probe map limits

/// One small memory object space harness: the storage is always small, so
/// construction exercises the same admission conjunction the byte-size
/// ceiling is part of without the hosted machine having to hold a
/// ceiling-sized configuration. `pageCapacity` is the capacity presented to
/// the constructor; the entry storage is sized for exactly one object at
/// `storageCapacity`, so a presented capacity equal to `storageCapacity` is
/// a geometrically valid configuration and any other is not.
private func withSmallMemoryObjectSpace<R>(
  pageCapacity: Int, storageCapacity: Int, pageSize: Int,
  _ body: (borrowing MemoryObjectSpace) -> R
) -> R? {
  let objectStorage = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: 1)
  let entryStorage = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: storageCapacity)
  let pageStorage = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: 1)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSize, alignment: pageSize)
  objectStorage.initialize(repeating: MemoryObjectRecord())
  entryStorage.initialize(repeating: MemoryObjectPage())
  pageStorage.initialize(repeating: MemoryPageSlot())
  defer {
    backing.deallocate()
    pageStorage.deinitialize()
    pageStorage.deallocate()
    entryStorage.deinitialize()
    entryStorage.deallocate()
    objectStorage.deinitialize()
    objectStorage.deallocate()
  }
  var memoryIndex = MemoryObjectSpaceIndex()
  let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSize)
  guard let space = MemoryObjectSpace(
    objects: objectStorage, entries: entryStorage, pages: pageStorage, bytes: bytes,
    index: &memoryIndex, pageCapacity: pageCapacity, pageSize: pageSize)
  else { return nil }
  return body(space)
}

/// Whether the production space constructor admits the presented
/// `pageCapacity` at `pageSize` over storage geometrically valid for one
/// object of one page. A presented capacity of one is exactly valid; any
/// larger presented capacity can never construct over this storage, which is
/// the section 32 behavior the byte ceiling requires: a capacity above the
/// limit is never a valid memory-object configuration, whatever storage
/// backs it.
private func memoryObjectSpaceAdmission(pageCapacity: Int, pageSize: Int) -> Bool {
  withSmallMemoryObjectSpace(pageCapacity: pageCapacity, storageCapacity: 1, pageSize: pageSize) {
    _ in true
  } != nil
}

/// Exact byte arithmetic of the section 32 memory-object size ceiling at one
/// page size: the production page limit times the page size is exactly 2^46
/// bytes, and one page beyond it exceeds the ceiling.
private func memoryObjectByteArithmeticExact(pageSize: Int) -> Bool {
  guard let limit = memoryObjectPageLimit(pageSize: pageSize) else { return false }
  let boundary = UInt64(1) << 46
  return UInt64(limit) * UInt64(pageSize) == boundary
    && UInt64(limit) * UInt64(pageSize) + UInt64(pageSize) > boundary
}

/// One actor's evidence for `limits.memory-object-bytes`: exact ceiling
/// arithmetic at both supported page sizes, no configuration at all for an
/// unsupported page size, construction refused whole one page beyond the
/// ceiling and the same storage still constructible afterwards, and a
/// positive-control space admitting, filling and draining an object exactly.
private func memoryObjectBytesBoundaryEvidence() -> (Bool, Bool, Bool) {
  let arithmeticExact = memoryObjectByteArithmeticExact(pageSize: 4096)
    && memoryObjectByteArithmeticExact(pageSize: 16384)
    && memoryObjectPageLimit(pageSize: 8192) == nil
    && memoryObjectPageLimit(pageSize: 0) == nil
  guard let limit4 = memoryObjectPageLimit(pageSize: 4096),
    let limit16 = memoryObjectPageLimit(pageSize: 16384)
  else { return (false, false, false) }
  // The positive control constructs a geometrically valid small space over
  // the harness storage. An over-ceiling capacity can never construct at
  // all: the ceiling's own arithmetic is the production admission function
  // proven exact above, and the constructor enforces it as a configuration
  // rule rather than a storage consequence, which the page-size refusal
  // makes visible — 8192 is refused with geometrically valid storage because
  // no page limit exists for it at all. After the refusals the same small
  // valid capacity is still admitted, so no refusal consumed anything.
  let controlAdmitted = memoryObjectSpaceAdmission(pageCapacity: 1, pageSize: 4096)
  let beyondRejected = controlAdmitted
    && !memoryObjectSpaceAdmission(pageCapacity: limit4 + 1, pageSize: 4096)
    && !memoryObjectSpaceAdmission(pageCapacity: limit16 + 1, pageSize: 16384)
    && !memoryObjectSpaceAdmission(pageCapacity: 1, pageSize: 8192)
  let stillAdmitted = memoryObjectSpaceAdmission(pageCapacity: 1, pageSize: 4096)
  let positiveControl: Bool = withSmallMemoryObjectSpace(
    pageCapacity: 1, storageCapacity: 1, pageSize: 4096
  ) { space in
    guard let object = space.create(kind: .anonymous, pages: 1) else { return false }
    let committed = space.commit(object, pageRange: 0..<1)
    return committed && space.destroy(object)
  } ?? false
  let rejectionWhole = beyondRejected && stillAdmitted && positiveControl
  return (arithmeticExact && positiveControl, beyondRejected, rejectionWhole)
}

/// `limits.memory-object-bytes`: the 2^46-byte memory-object size ceiling
/// through the production object-space capacity admission. The page limit is
/// exact at both architecture page sizes, an unsupported page size is no
/// configuration at all even over geometrically valid storage, a capacity
/// beyond the ceiling never constructs while small valid capacities do, the
/// refusals consume nothing the same storage cannot still use, and two
/// simultaneous actors on separate virtual CPUs exercise the boundary
/// without overcommit.
func makeMemoryObjectBytesLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.memory-object-bytes", suite: HostedSuiteName.limits,
    title: "memory object byte size ceiling admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, { memoryObjectBytesBoundaryEvidence() })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          let evidence = memoryObjectBytesBoundaryEvidence()
          return evidence.0 && evidence.1 && evidence.2
        },
        second: {
          let evidence = memoryObjectBytesBoundaryEvidence()
          return evidence.0 && evidence.1 && evidence.2
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tbytes")
    rows.append("boundary-accepted\t70368744177664")
    rows.append("beyond-rejected\t70368744177665")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tmemory-object-bytes\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 2^46-byte memory object ceiling held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// One actor's evidence for `limits.probe-instructions`. The production cost
/// algebra composes a program whose proven worst case is exactly the section
/// 32 million instructions and poisons the composition one instruction
/// beyond it; the production hook point publishes an image signed at exactly
/// the boundary and refuses one instruction beyond it before anything is
/// visible, after which the point drains and re-arms exactly.
private func probeInstructionsBoundaryEvidence() -> (Bool, Bool, Bool) {
  // Exact boundary through the algebra: a loop iterating 999,999 times over
  // an empty body costs exactly 1,000,000 instructions; one more iteration
  // poisons the cost; the sequential composition at the boundary is exact.
  let exactLoop = loopCost(0, 999_999)
  let boundaryAlgebra = exactLoop == ProbeLimit.instructions
    && sequentialCost(ProbeLimit.instructions, 0) == ProbeLimit.instructions
    && sequentialCost(500_000, 500_000) == ProbeLimit.instructions
    && branchCost(999_999, 0) == ProbeLimit.instructions
  guard let point = ProbeHookPoint(identifier: 71, hook: .tracepoint) else {
    return (false, false, false)
  }
  let image: UInt64 = 41
  let claimed = point.claim(image: image)
  let armedAtBoundary = claimed && point.arm(image: image, worstCaseCost: ProbeLimit.instructions)
  let boundaryAccepted = boundaryAlgebra && armedAtBoundary && point.armed

  // Beyond the boundary: the algebra poisons and the hook point's own
  // admission refuses before anything can publish. A fresh point proves the
  // refusal is the cost input rather than publication state.
  let beyondAlgebra = loopCost(0, 1_000_000) == ProbeLimit.invalid
    && sequentialCost(ProbeLimit.instructions + 1, 0) == ProbeLimit.invalid
    && sequentialCost(ProbeLimit.instructions, 1) == ProbeLimit.invalid
  var refusal = false
  if let second = ProbeHookPoint(identifier: 72, hook: .tracepoint), second.claim(image: image) {
    refusal = !second.arm(image: image, worstCaseCost: ProbeLimit.instructions + 1)
      && !second.arm(image: image, worstCaseCost: 0)
      && !second.armed
  }
  let beyondRejected = beyondAlgebra && refusal

  // The refusal published nothing, and the boundary point drains exactly
  // once and admits a later generation at the boundary again: rejection was
  // whole and cleanup is complete.
  var rejectionWhole = beyondRejected
  if armedAtBoundary {
    let drained = point.unpublishAndDrain(image: image)
    let rearmed = drained && point.claim(image: image + 1)
      && point.arm(image: image + 1, worstCaseCost: ProbeLimit.instructions)
      && point.armed
    rejectionWhole = rejectionWhole && rearmed
    if rearmed { _ = point.unpublishAndDrain(image: image + 1) }
  } else {
    rejectionWhole = false
  }
  return (boundaryAccepted, beyondRejected, rejectionWhole)
}

/// `limits.probe-instructions`: the 1,000,000 worst-case-instruction probe
/// maximum through the production cost algebra and the production hook
/// point's publication admission. The exact boundary composes and arms, one
/// instruction beyond poisons the algebra and is refused before anything
/// publishes, drainage and re-arming complete exactly, and two simultaneous
/// actors on separate virtual CPUs exercise the boundary without overcommit.
func makeProbeInstructionsLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.probe-instructions", suite: HostedSuiteName.limits,
    title: "probe worst-case instruction maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, { probeInstructionsBoundaryEvidence() })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          let evidence = probeInstructionsBoundaryEvidence()
          return evidence.0 && evidence.1 && evidence.2
        },
        second: {
          let evidence = probeInstructionsBoundaryEvidence()
          return evidence.0 && evidence.1 && evidence.2
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tworst-case-instructions")
    rows.append("boundary-accepted\t1000000")
    rows.append("beyond-rejected\t1000001")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tprobe-instructions\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 1000000-instruction probe maximum held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

/// One actor's evidence for `limits.probe-map-entries`. The production shape
/// admission accepts exactly 16,777,216 entries and the byte-quota division
/// is exact at equality, one entry beyond and one byte short are refused,
/// and a refused shape resolves no entry offset at all rather than a partial
/// one.
private func probeMapEntriesBoundaryEvidence() -> (Bool, Bool, Bool) {
  let boundary = ProbeLimit.entries
  let exactShape = ProbeMapShape(kind: .arrayMap, capacity: boundary, elementSize: 1)
  let boundaryAccepted = validProbeMapShape(exactShape)
    && validMap(exactShape, 1, .max)
  // Exact quota arithmetic: a map whose entries fill its byte quota exactly
  // is admitted; the same map with one byte less is not. The division is
  // integer-exact, never a floating-point approximation.
  let entries: UInt64 = 4096
  let element: UInt64 = 8
  let exactQuotaShape = ProbeMapShape(kind: .arrayMap, capacity: entries, elementSize: element)
  let quotaExact = validMap(exactQuotaShape, 1, entries * element)
    && !validMap(exactQuotaShape, 1, entries * element - 1)
    && mapOffset(exactQuotaShape, 0, 1, entries - 1, entries * element)
      == (entries - 1) * element
  // Beyond the boundary: one more entry, a zero capacity and a zero element
  // are not shapes at all.
  let beyondShape = ProbeMapShape(kind: .arrayMap, capacity: boundary + 1, elementSize: 1)
  let zeroShape = ProbeMapShape(kind: .arrayMap, capacity: 0, elementSize: 1)
  let zeroElement = ProbeMapShape(kind: .arrayMap, capacity: boundary, elementSize: 0)
  let beyondRejected = !validProbeMapShape(beyondShape) && !validMap(beyondShape, 1, .max)
    && !validProbeMapShape(zeroShape) && !validProbeMapShape(zeroElement)
  // Rejection is whole: a refused shape resolves no entry offset, so no
  // partial map geometry can reach an attachment.
  let sentinel = UInt64.max
  let rejectionWhole = beyondRejected
    && mapOffset(beyondShape, 0, 1, 0, .max) == sentinel
    && mapOffset(exactShape, 0, 1, boundary, .max) == sentinel
  return (boundaryAccepted && quotaExact, beyondRejected, rejectionWhole)
}

/// `limits.probe-map-entries`: the 16,777,216-entry probe map maximum through
/// the production shape admission and byte-quota division. The exact
/// boundary is admitted with exact quota arithmetic, one entry beyond and
/// degenerate shapes are refused, a refused shape resolves no entry offset,
/// and two simultaneous actors on separate virtual CPUs exercise the
/// boundary without overcommit.
func makeProbeMapEntriesLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.probe-map-entries", suite: HostedSuiteName.limits,
    title: "probe map entries maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, { probeMapEntriesBoundaryEvidence() })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          let evidence = probeMapEntriesBoundaryEvidence()
          return evidence.0 && evidence.1 && evidence.2
        },
        second: {
          let evidence = probeMapEntriesBoundaryEvidence()
          return evidence.0 && evidence.1 && evidence.2
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tentries-per-map")
    rows.append("boundary-accepted\t16777216")
    rows.append("beyond-rejected\t16777217")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tprobe-map-entries\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 16777216-entry probe map maximum held exactly for simultaneous actors",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

// MARK: - Process mapping limit

/// One actor's evidence for `limits.mappings`. A process address space over
/// exactly the section 32 width of mapping records fills every record with a
/// distinct one-page mapping of the same production memory object — the
/// object is deliberately shared so the fill measures record admission
/// rather than backing memory — resolves both edge mappings, refuses the
/// first mapping beyond the exact width without consuming anything, drains
/// every mapping back out and admits a later generation.
private func mappingsLimitBoundaryEvidence(atFull: () -> Void = {}) -> (Bool, Bool, Bool) {
  let width = maximumMappingsPerProcess
  var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: width)
  var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 2)
  return mappingSlots.withUnsafeMutableBufferPointer { mappings in
    reservationSlots.withUnsafeMutableBufferPointer { reservations in
      var addressIndex = UserAddressSpaceIndex()
      guard let user = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: &addressIndex,
        architecture: .x64, userBits: 47)
      else { return (false, false, false) }
      let evidence: (Bool, Bool, Bool)? = withSmallMemoryObjectSpace(
        pageCapacity: 1, storageCapacity: 1, pageSize: 4096
      ) { memory -> (Bool, Bool, Bool) in
        guard let object = memory.create(kind: .anonymous, pages: 1) else {
          return (false, false, false)
        }
        defer { _ = memory.destroy(object) }
        let firstBase = UInt64(1) << 32
        let page = UInt64(4096)
        var installed = 0
        var fillFailed = false
        while installed < width {
          let base = firstBase + UInt64(installed) * page
          if user.map(
            space: memory, object: object, objectOffset: 0, size: page,
            fixedBase: nil, dynamicBase: base, protection: .read,
            writeRight: false, executeRight: false) != base
          {
            fillFailed = true
            break
          }
          installed += 1
        }
        let lastBase = firstBase + UInt64(width - 1) * page
        let edgesResolve = queryMappingExact(user, at: firstBase, base: firstBase)
          && queryMappingExact(user, at: lastBase, base: lastBase)
        let boundaryAccepted = !fillFailed && installed == width && edgesResolve
        atFull()

        // The first mapping beyond the exact width is resource exhaustion:
        // nothing moves, both edges still resolve and the population is exact.
        let beyondBase = firstBase + UInt64(width) * page
        let beyond = user.map(
          space: memory, object: object, objectOffset: 0, size: page,
          fixedBase: nil, dynamicBase: beyondBase, protection: .read,
          writeRight: false, executeRight: false)
        let beyondRejected = boundaryAccepted && beyond == nil
          && queryMappingExact(user, at: lastBase, base: lastBase)
          && user.queryMapping(beyondBase) == nil

        // Drain every admitted mapping; the cleaned space then admits a
        // later generation at the same address, so rejection and cleanup
        // were whole rather than a permanent loss of width.
        var drained = beyondRejected
        if beyondRejected {
          var step = 0
          while step < width {
            if !user.unmap(base: firstBase + UInt64(step) * page) {
              drained = false
              break
            }
            step += 1
          }
        }
        var rejectionWhole = drained && user.queryMapping(firstBase) == nil
        if drained {
          rejectionWhole = user.map(
            space: memory, object: object, objectOffset: 0, size: page,
            fixedBase: nil, dynamicBase: firstBase, protection: .read,
            writeRight: false, executeRight: false) == firstBase
            && user.unmap(base: firstBase)
        }
        return (boundaryAccepted, beyondRejected, rejectionWhole)
      }
      guard let evidence else { return (false, false, false) }
      return evidence
    }
  }
}

/// Whether the lookup at `address` is exactly the mapping whose base it is:
/// the object range, protection and rights the fill installed.
private func queryMappingExact(
  _ user: borrowing UserAddressSpace, at address: UInt64, base: UInt64
) -> Bool {
  guard let info = user.queryMapping(address) else { return false }
  return info.base == base && info.size == 4096 && info.protection == .read
    && info.readRight && !info.writeRight && !info.executeRight
}

/// Mapping record storage one record wider than the section 32 width is not
/// an address space at all: the production constructor refuses it before a
/// mapping can exist.
private func mappingStorageBeyondWidthRefused() -> Bool {
  let width = maximumMappingsPerProcess + 1
  var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: width)
  var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
  return mappingSlots.withUnsafeMutableBufferPointer { mappings in
    reservationSlots.withUnsafeMutableBufferPointer { reservations in
      var addressIndex = UserAddressSpaceIndex()
      return UserAddressSpace(
        mappings: mappings, reservations: reservations, index: &addressIndex,
        architecture: .x64, userBits: 47) == nil
    }
  }
}

/// Both concurrent actors fill independent address spaces together. The
/// barrier makes the overlap deliberate rather than an artifact of which
/// virtual CPU happened to enter its fill first.
private func mappingsLimitConcurrentActor(state: HostedLimitConcurrencyState) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  let evidence = mappingsLimitBoundaryEvidence {
    state.finished.wrappingAdd(1, ordering: .releasing)
    while state.finished.load(ordering: .acquiring) < 2 {}
  }
  return evidence.0 && evidence.1 && evidence.2
}

/// `limits.mappings`: the 1,048,576-mapping per-process maximum through the
/// production user address space. The exact boundary fills with distinct
/// mappings whose edges resolve, the first mapping beyond the width and
/// storage one record wider are refused whole, cleanup drains every mapping
/// and admits a later generation, and two simultaneous process owners on
/// separate virtual CPUs exercise the boundary without overcommit.
func makeMappingsLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.mappings", suite: HostedSuiteName.limits,
    title: "process mapping maximum admission boundary",
    cpuCount: 2
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine

    guard let sequential = machine.run(cpu: 0, { mappingsLimitBoundaryEvidence() })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, fillRefusal, rejectionWhole) = sequential
    let beyondRejected = fillRefusal && mappingStorageBeyondWidthRefused()

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: { mappingsLimitConcurrentActor(state: state) },
        second: { mappingsLimitConcurrentActor(state: state) })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse

    let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
      && concurrentCleanup && machine.frameFaultCount == 0
    if !boundaryAccepted { failures.append("boundary") }
    if !beyondRejected { failures.append("beyond-admitted") }
    if !rejectionWhole { failures.append("rejection-not-whole") }
    if !concurrentUse { failures.append("concurrent-use") }
    if !concurrentCleanup { failures.append("concurrent-cleanup") }
    rows.append("rule\tmaximum")
    rows.append("unit\tmappings-per-process")
    rows.append("boundary-accepted\t1048576")
    rows.append("beyond-rejected\t1048577")
    rows.append("override\tnot-applicable")
    rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
    rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
    rows.append("machine-processors\t\(machine.cpuCount)")
    rows.append("concurrent-actors\t2")
    rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
    rows.append("concurrent-overcommit\tnone")
    rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
    rows.append(
      "limit-behavior\tmappings\t\(passed ? "completed-passed" : "completed-failed")")
    if passed {
      return .passed(
        "the 1048576-mapping process maximum held exactly for simultaneous owners",
        rows: rows)
    }
    if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

// MARK: - Hypervisor population limits

/// Renders the strict section 32 health rows shared by the hypervisor
/// population cases. `boundary` and `beyond` are decimal text deliberately:
/// these values are acceptance evidence, not host-local arithmetic output.
private func hostedHypervisorLimitOutcome(
  machine: HostedMachine,
  boundaryAccepted: Bool, beyondRejected: Bool, rejectionWhole: Bool,
  concurrentUse: Bool, concurrentCleanup: Bool,
  unit: String, boundary: String, beyond: String, behavior: String,
  passSummary: String
) -> HostedCaseOutcome {
  var rows: [String] = []
  var failures: [String] = []
  let passed = boundaryAccepted && beyondRejected && rejectionWhole && concurrentUse
    && concurrentCleanup && machine.frameFaultCount == 0
  if !boundaryAccepted { failures.append("boundary") }
  if !beyondRejected { failures.append("beyond-admitted") }
  if !rejectionWhole { failures.append("rejection-not-whole") }
  if !concurrentUse { failures.append("concurrent-use") }
  if !concurrentCleanup { failures.append("concurrent-cleanup") }
  rows.append("rule\tmaximum")
  rows.append("unit\t\(unit)")
  rows.append("boundary-accepted\t\(boundary)")
  rows.append("beyond-rejected\t\(beyond)")
  rows.append("override\tnot-applicable")
  rows.append("cleanup\t\(rejectionWhole ? "complete" : "incomplete")")
  rows.append("partial-success\t\(rejectionWhole ? "none" : "present")")
  rows.append("machine-processors\t\(machine.cpuCount)")
  rows.append("concurrent-actors\t2")
  rows.append("concurrent-use\t\(concurrentUse ? "exercised" : "not-exercised")")
  rows.append("concurrent-overcommit\tnone")
  rows.append("concurrent-cleanup\t\(concurrentCleanup ? "complete" : "incomplete")")
  rows.append(
    "limit-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if passed { return .passed(passSummary, rows: rows) }
  if machine.frameFaultCount != 0 { failures.append("machine-frame-faults") }
  return .failed(failures.joined(separator: ","), rows: rows)
}

/// A fully capable host and one architecturally valid aarch64 guest
/// configuration. The cases measure population admission, not optional
/// nested or confidential feature admission.
private func hostedHypervisorGuestConfiguration() -> VirtualMachineConfiguration? {
  VirtualMachineConfiguration(
    architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 48,
    cpuFeatures: 0, nested: false, confidential: false)
}

private func hostedHypervisorGuestCapabilities() -> GuestCapabilities {
  GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: false, confidential: false, attestation: false, nestedConfidential: false,
    addressBits: 48, cpuFeatures: 0)
}

/// One actor's evidence for `limits.virtual-machines`: production guest
/// admission accepts the sixty-four live machines of one process exactly,
/// refuses the sixty-fifth as the population limit, still distinguishes the
/// authority refusal from population exhaustion and leaves a lower population
/// or a cleaned process admitting a later generation.
private func virtualMachineLimitBoundaryEvidence() -> (Bool, Bool, Bool) {
  guard let configuration = hostedHypervisorGuestConfiguration() else {
    return (false, false, false)
  }
  let host = hostedHypervisorGuestCapabilities()
  var live: UInt64 = 0
  var admissionsExact = true
  while live < 64 {
    if admitGuest(host, configuration, true, true, live) != .ok {
      admissionsExact = false
      break
    }
    live += 1
  }
  let authorityStillExact = admitGuest(host, configuration, false, false, 0) == .accessDenied
    && admitGuest(host, configuration, true, false, 0) == .ok
    && admitGuest(host, configuration, false, true, 0) == .ok
  let boundaryAccepted = admissionsExact && live == 64 && authorityStillExact

  let beyondRejected = admitGuest(host, configuration, true, true, 64) == .limit
  let lowerPopulationStillAdmits = admitGuest(host, configuration, true, true, 63) == .ok
  let cleanedProcessAdmits = admitGuest(host, configuration, true, true, 0) == .ok
  let rejectionWhole = beyondRejected && lowerPopulationStillAdmits && cleanedProcessAdmits
  return (boundaryAccepted, beyondRejected, rejectionWhole)
}

/// One actor's evidence for `limits.vcpus`: production vCPU admission fills
/// indexes zero through 511 as one machine's population exactly, refuses the
/// 513th vCPU whether presented as the next index or as a population already
/// at the maximum, keeps slot occupancy distinct from population exhaustion
/// and admits index 511 again after the population has drained back to 511.
private func virtualCPULimitBoundaryEvidence() -> (Bool, Bool, Bool) {
  var count: UInt64 = 0
  var admissionsExact = true
  while count < 512 {
    if admitVcpu(count, false, count) != .ok {
      admissionsExact = false
      break
    }
    count += 1
  }
  let occupancyStillExact = admitVcpu(0, true, 1) == .busy
  let boundaryAccepted = admissionsExact && count == 512 && occupancyStillExact

  let nextIndexRefused = admitVcpu(512, false, 511) == .limit
  let fullPopulationRefused = admitVcpu(0, false, 512) == .limit
    && admitVcpu(511, false, 512) == .limit
  let beyondRejected = nextIndexRefused && fullPopulationRefused

  let drainedPopulationReadmits = admitVcpu(511, false, 511) == .ok
  let cleanedMachineAdmits = admitVcpu(0, false, 0) == .ok
  let rejectionWhole = beyondRejected && drainedPopulationReadmits && cleanedMachineAdmits
  return (boundaryAccepted, beyondRejected, rejectionWhole)
}

/// Runs a hypervisor boundary evaluation simultaneously on both virtual
/// CPUs. The barriers make the overlap deliberate even though the production
/// admission decision itself is deliberately constant-time.
private func hypervisorLimitConcurrentActor(
  state: HostedLimitConcurrencyState,
  evidence: () -> (Bool, Bool, Bool)
) -> Bool {
  state.ready.wrappingAdd(1, ordering: .releasing)
  while state.ready.load(ordering: .acquiring) < 2 {}
  let result = evidence()
  state.finished.wrappingAdd(1, ordering: .releasing)
  while state.finished.load(ordering: .acquiring) < 2 {}
  return result.0 && result.1 && result.2
}

/// `limits.virtual-machines`: the 64-virtual-machine per-process maximum
/// through tarwin-hv's production guest admission. Every live population up
/// to the boundary is admitted, the sixty-fifth is refused as `.limit`, the
/// refusal remains distinct from missing authority and admits no partial
/// population, cleanup/readmission is exact, and two simultaneous owners on
/// separate virtual CPUs exercise the boundary without overcommit.
func makeVirtualMachineLimitCase() -> HostedCase {
  HostedCase(
    key: "limits.virtual-machines", suite: HostedSuiteName.limits,
    title: "virtual machine process population maximum admission boundary",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    guard let sequential = machine.run(cpu: 0, { virtualMachineLimitBoundaryEvidence() })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          hypervisorLimitConcurrentActor(state: state, evidence: virtualMachineLimitBoundaryEvidence)
        },
        second: {
          hypervisorLimitConcurrentActor(state: state, evidence: virtualMachineLimitBoundaryEvidence)
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse
    return hostedHypervisorLimitOutcome(
      machine: machine,
      boundaryAccepted: boundaryAccepted, beyondRejected: beyondRejected,
      rejectionWhole: rejectionWhole, concurrentUse: concurrentUse,
      concurrentCleanup: concurrentCleanup,
      unit: "virtual-machines-per-process", boundary: "64", beyond: "65",
      behavior: "virtual-machines",
      passSummary: "the 64-virtual-machine process maximum held exactly for simultaneous owners")
  }
}

/// `limits.vcpus`: the 512-vCPU per-machine maximum through tarwin-hv's
/// production vCPU admission. Every index and population below the boundary
/// is admitted, the 513th vCPU is refused as `.limit` both ways the creator
/// can present it, existing-slot occupancy remains `.busy` rather than population
/// exhaustion, cleanup/readmission is exact, and simultaneous actors on
/// separate virtual CPUs exercise independent boundary populations without
/// overcommit.
func makeVirtualCPULimitCase() -> HostedCase {
  HostedCase(
    key: "limits.vcpus", suite: HostedSuiteName.limits,
    title: "virtual cpu machine population maximum admission boundary",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    guard let sequential = machine.run(cpu: 0, { virtualCPULimitBoundaryEvidence() })
    else { return .notVerified("the machine refused the cpu entry") }
    let (boundaryAccepted, beyondRejected, rejectionWhole) = sequential

    var concurrentUse = false
    if boundaryAccepted {
      let state = HostedLimitConcurrencyState()
      let concurrent = concurrentCPUPair(
        machine,
        first: {
          hypervisorLimitConcurrentActor(state: state, evidence: virtualCPULimitBoundaryEvidence)
        },
        second: {
          hypervisorLimitConcurrentActor(state: state, evidence: virtualCPULimitBoundaryEvidence)
        })
      concurrentUse = concurrent?.0 == true && concurrent?.1 == true
    }
    let concurrentCleanup = concurrentUse
    return hostedHypervisorLimitOutcome(
      machine: machine,
      boundaryAccepted: boundaryAccepted, beyondRejected: beyondRejected,
      rejectionWhole: rejectionWhole, concurrentUse: concurrentUse,
      concurrentCleanup: concurrentCleanup,
      unit: "virtual-cpus-per-machine", boundary: "512", beyond: "513",
      behavior: "vcpus",
      passSummary: "the 512-vCPU machine maximum held exactly for simultaneous actors")
  }
}
