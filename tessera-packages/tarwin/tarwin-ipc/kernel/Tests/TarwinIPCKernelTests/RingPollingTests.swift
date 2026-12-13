import Foundation
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

private struct PollServices: RingPollingPolicy {
  var allowed: Set<UInt64>
  func allowsDedicatedPolling(process: UInt64, cpu: UInt32) -> Bool { allowed.contains(process) }
}

private func sum(key: UInt64, _ a: UInt64, _ b: UInt64) -> RingRecord {
  PortSubmissionFrame(
    key: key, opcode: PortCallSubmission.opcode(call: RingSumCalls.sumCall)!, object: a,
    deadline: 0, argument0: b
  ).record()
}

/// A process's side of one ring port: the ends of the two rings it maps.
private struct Rings: ~Copyable {
  var submit: RingEndpoint
  var complete: RingEndpoint
  init(_ bytes: UnsafeMutableRawBufferPointer, offset: Int = 0) {
    let ring = UnsafeMutableRawBufferPointer(
      rebasing: bytes[offset..<offset + Int(RingUser.length)])
    let shared = UnsafeBufferPointer(ring.bindMemory(to: Atomic<UInt32>.self))
    submit = RingEndpoint(fresh: shared, completion: false, producer: true)!
    complete = RingEndpoint(fresh: shared, completion: true, producer: false)!
  }
  /// The results of the completions in the ring, oldest first.
  mutating func results() -> [UInt64] {
    var record = RingRecord()
    var seen: [UInt64] = []
    while case .transferred = complete.pop(into: &record) {
      seen.append(UInt64(record.words[8]) | UInt64(record.words[9]) << 32)
    }
    return seen
  }
}

/// The dedicated CPU's kernel thread: the last thread and CPU of the host.
private func poller(_ host: Host, cpu: UInt32 = 0) -> KernelRingPoller<Host.Machine> {
  KernelRingPoller(
    polling: UnsafePointer(host.polling!), cpu: cpu,
    machine: Host.Machine(
      host: host, threadSlot: host.threadCount - 1, cpuSlot: host.threadCount - 1,
      objectWait: false))
}

private func machine(_ host: Host) -> Host.Machine {
  Host.Machine(host: host, threadSlot: 0, cpuSlot: 0, objectWait: false)
}

/// Tarwin §10.5 rule 2 in the kernel's own spaces: a system service the
/// Power policy allows gets a CPU that consumes its rings continuously.
final class KernelRingPollingTests: XCTestCase {
  func testOnlyAProcessThePolicyAllowsIsPolled() {
    let host = Host(channels: 1, pollCPUs: 2)
    let process = host.process(handles: 8)
    var user = RingUser(host, process)
    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    let port = user.create(memory: memory.name)
    XCTAssertEqual(port.status, 0)
    XCTAssertEqual(host.polling!.pointee.portCount, 1)
    var rings = Rings(memory.bytes)
    var cpu = poller(host)

    XCTAssertEqual(
      host.polling!.pointee.grant(
        process: process.pointee.header, cpu: 0, policy: PollServices(allowed: []),
        machine: machine(host)), .refused)
    guard case .transferred = rings.submit.push(sum(key: 1, 2, 3)) else {
      return XCTFail("the submission ring refused a record")
    }
    XCTAssertEqual(cpu.pass(budget: 8), .unassigned)
    XCTAssertEqual(rings.results(), [])

    let service = PollServices(allowed: [process.pointee.koid])
    XCTAssertEqual(
      host.polling!.pointee.grant(
        process: process.pointee.header, cpu: 0, policy: service, machine: machine(host)),
      .admitted(.granted))
    XCTAssertEqual(
      host.polling!.pointee.grant(
        process: process.pointee.header, cpu: 1, policy: service, machine: machine(host)),
      .admitted(.processBusy))
    XCTAssertEqual(host.polling!.pointee.pollingCPU(of: process.pointee.koid), 0)
    XCTAssertEqual(cpu.pass(budget: 8), .quiet(consumed: 1))
    XCTAssertEqual(rings.results(), [5])
    // The operation ran in the submitting process, not in the polling thread.
    XCTAssertEqual(host.ringCalls.map(\.process), [process.pointee.koid])
  }

  /// While its rings are polled the process is never asked to enter the
  /// kernel, and never does: every submission completes in the ring.
  func testAPolledProcessNeverEntersTheKernel() {
    let host = Host(channels: 1, pollCPUs: 1)
    let process = host.process(handles: 8)
    var user = RingUser(host, process)
    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    XCTAssertEqual(user.create(memory: memory.name).status, 0)
    var rings = Rings(memory.bytes)
    var cpu = poller(host)
    XCTAssertEqual(
      host.polling!.pointee.grant(
        process: process.pointee.header, cpu: 0,
        policy: PollServices(allowed: [process.pointee.koid]), machine: machine(host)),
      .admitted(.granted))
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))
    for round in 0..<300 {
      XCTAssertEqual(
        rings.submit.push(sum(key: UInt64(round), UInt64(round), 1)),
        .transferred(notifyPeer: false), "round \(round)")
      XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))
      XCTAssertEqual(rings.results(), [UInt64(round + 1)])
    }
  }

  /// Revoking the grant hands every ring back to notifications without
  /// losing what was written unannounced, and frees the CPU for another
  /// service.
  func testRevokingHandsTheRingsBackAndFreesTheCPU() {
    let host = Host(channels: 1, pollCPUs: 1)
    let first = host.process(handles: 8)
    let second = host.process(handles: 8)
    var user = RingUser(host, first)
    var other = RingUser(host, second, thread: 1)
    let memory = host.memory(bytes: Int(RingUser.length), in: first)
    let otherMemory = host.memory(bytes: Int(RingUser.length), in: second)
    let port = user.create(memory: memory.name).first
    XCTAssertEqual(other.create(memory: otherMemory.name).status, 0)
    var rings = Rings(memory.bytes)
    var otherRings = Rings(otherMemory.bytes)
    let policy = PollServices(allowed: [first.pointee.koid, second.pointee.koid])
    var cpu = poller(host)
    let space = host.polling!

    XCTAssertEqual(
      space.pointee.grant(process: first.pointee.header, cpu: 0, policy: policy, machine: machine(host)),
      .admitted(.granted))
    XCTAssertEqual(
      space.pointee.grant(process: second.pointee.header, cpu: 0, policy: policy, machine: machine(host)),
      .admitted(.cpuBusy))
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))
    XCTAssertEqual(rings.submit.push(sum(key: 9, 40, 2)), .transferred(notifyPeer: false))
    XCTAssertEqual(space.pointee.revoke(process: first.pointee.koid, machine: machine(host)), .retiring(cpu: 0))
    // Still handing rings back: the CPU is not another service's yet.
    XCTAssertEqual(
      space.pointee.grant(process: second.pointee.header, cpu: 0, policy: policy, machine: machine(host)),
      .admitted(.cpuBusy))
    _ = cpu.pass(budget: 4)
    XCTAssertEqual(rings.results(), [42])
    XCTAssertEqual(space.pointee.grantCount, 0)
    XCTAssertNil(space.pointee.pollingCPU(of: first.pointee.koid))
    XCTAssertEqual(cpu.pass(budget: 4), .unassigned)

    // The process announces its submissions again and enters for them.
    XCTAssertEqual(rings.submit.push(sum(key: 10, 1, 1)), .transferred(notifyPeer: true))
    XCTAssertEqual(cpu.pass(budget: 4), .unassigned)
    XCTAssertEqual(rings.results(), [])
    XCTAssertEqual(user.enter(port), 0)
    XCTAssertEqual(rings.results(), [2])

    XCTAssertEqual(
      space.pointee.grant(process: second.pointee.header, cpu: 0, policy: policy, machine: machine(host)),
      .admitted(.granted))
    guard case .transferred = otherRings.submit.push(sum(key: 11, 6, 7)) else {
      return XCTFail("the submission ring refused a record")
    }
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))
    XCTAssertEqual(otherRings.results(), [13])
    XCTAssertEqual(host.ringCalls.map(\.process).last, second.pointee.koid)
    XCTAssertEqual(space.pointee.revoke(cpu: 0, machine: machine(host)), .retiring(cpu: 0))
    _ = cpu.pass(budget: 4)
    XCTAssertEqual(space.pointee.grantCount, 0)
    // Nothing the grants referenced was destroyed while its process lives.
    XCTAssertEqual(host.counts().destroyed, [])
  }

  /// Every ring of the process gets its turn; a ring made after the grant
  /// joins the round and a closed one leaves it, returning its pinned range.
  func testRingsJoinAndLeaveTheRoundAsTheyAreMadeAndClosed() {
    let host = Host(channels: 1, pollCPUs: 1)
    let process = host.process(handles: 8)
    var user = RingUser(host, process)
    let memory = host.memory(bytes: 3 * Int(RingUser.length), in: process)
    let space = host.polling!
    XCTAssertEqual(
      space.pointee.grant(
        process: process.pointee.header, cpu: 0,
        policy: PollServices(allowed: [process.pointee.koid]), machine: machine(host)),
      .admitted(.granted))
    var cpu = poller(host)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))

    let a = user.create(memory: memory.name)
    let b = user.create(memory: memory.name, offset: RingUser.length)
    let c = user.create(memory: memory.name, offset: 2 * RingUser.length)
    XCTAssertEqual([a.status, b.status, c.status], [0, 0, 0])
    XCTAssertEqual(space.pointee.portCount, 3)
    var first = Rings(memory.bytes)
    var second = Rings(memory.bytes, offset: Int(RingUser.length))
    var third = Rings(memory.bytes, offset: 2 * Int(RingUser.length))
    // One ring has a batch of work; the others are still served in the pass.
    for index in 0..<5 {
      guard case .transferred = first.submit.push(sum(key: UInt64(index), 1, 1)) else {
        return XCTFail("the submission ring refused a record")
      }
    }
    guard case .transferred = second.submit.push(sum(key: 50, 20, 1)),
      case .transferred = third.submit.push(sum(key: 51, 30, 1))
    else { return XCTFail("the submission ring refused a record") }
    guard case .busy(let consumed) = cpu.pass(budget: 3) else {
      return XCTFail("a pass that used its budget on work reported quiet")
    }
    XCTAssertEqual(consumed, 7)
    XCTAssertEqual(first.results().count, 5)
    XCTAssertEqual(second.results(), [21])
    XCTAssertEqual(third.results(), [31])

    // A wrong range is refused and leaves nothing in the directory.
    XCTAssertNotEqual(user.create(memory: memory.name, offset: RingUser.length).status, 0)
    user.kernel.ports.settle()
    XCTAssertEqual(space.pointee.portCount, 3)

    user.kernel.close(b.first)
    user.kernel.ports.settle()
    XCTAssertEqual(space.pointee.portCount, 2)
    XCTAssertFalse(space.pointee.isPolled(port: 0))
    XCTAssertEqual(host.ringPinCount, 2)
    XCTAssertEqual(third.submit.push(sum(key: 52, 7, 1)), .transferred(notifyPeer: false))
    XCTAssertEqual(cpu.pass(budget: 8), .quiet(consumed: 1))
    XCTAssertEqual(third.results(), [8])

    // The polling CPU carries out a close it finds pending itself.
    XCTAssertEqual(user.kernel.handles.call(TarwinCall.handleClose, [a.first]).status, 0)
    _ = cpu.pass(budget: 8)
    XCTAssertEqual(space.pointee.portCount, 1)
    XCTAssertEqual(host.ringPinCount, 1)
  }

  /// A ring port whose creation fails after the directory learned of it
  /// (here the handle table has no room for its name) leaves the directory
  /// with the port, so the range and the directory's record serve the next
  /// creation and a pass has nothing to poll in between.
  func testACreationThatFailsAfterEnrollingLeavesTheDirectory() {
    let host = Host(channels: 1, ports: 16, pollCPUs: 1)
    let process = host.process(handles: 4)
    var user = RingUser(host, process)
    let memory = host.memory(bytes: Int(RingUser.length), in: process)
    let space = host.polling!
    XCTAssertEqual(
      space.pointee.grant(
        process: process.pointee.header, cpu: 0,
        policy: PollServices(allowed: [process.pointee.koid]), machine: machine(host)),
      .admitted(.granted))
    var plain: [UInt64] = []
    while true {
      let made = user.kernel.call(TarwinCall.portCreate, [0])
      guard made.status == 0 else { break }
      plain.append(made.first)
      guard plain.count < 16 else { return XCTFail("the handle table never filled") }
    }
    guard let spare = plain.last else { return XCTFail("no port could be made") }

    XCTAssertNotEqual(user.create(memory: memory.name).status, 0)
    user.kernel.ports.settle()
    XCTAssertEqual(space.pointee.portCount, 0)
    XCTAssertEqual(host.ringPinCount, 0)
    var cpu = poller(host)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))

    user.kernel.close(spare)
    user.kernel.ports.settle()
    let ring = user.create(memory: memory.name)
    XCTAssertEqual(ring.status, 0)
    XCTAssertEqual(space.pointee.portCount, 1)
    var rings = Rings(memory.bytes)
    guard case .transferred = rings.submit.push(sum(key: 1, 2, 3)) else {
      return XCTFail("the submission ring refused a record")
    }
    _ = cpu.pass(budget: 4)
    XCTAssertEqual(rings.results(), [5])
  }

  /// A revoked grant with nothing polled is released at once, and a CPU the
  /// space was not given is refused.
  func testAnIdleGrantIsReleasedAtOnce() {
    let host = Host(channels: 1, pollCPUs: 1)
    let process = host.process(handles: 8)
    let space = host.polling!
    let policy = PollServices(allowed: [process.pointee.koid])
    XCTAssertEqual(
      space.pointee.grant(process: process.pointee.header, cpu: 5, policy: policy, machine: machine(host)),
      .admitted(.invalid))
    XCTAssertEqual(
      space.pointee.grant(process: process.pointee.header, cpu: 0, policy: policy, machine: machine(host)),
      .admitted(.granted))
    XCTAssertEqual(space.pointee.revoke(process: process.pointee.koid, machine: machine(host)), .released(cpu: 0))
    XCTAssertEqual(space.pointee.revoke(process: process.pointee.koid, machine: machine(host)), .notGranted)
    var cpu = poller(host)
    XCTAssertEqual(cpu.pass(budget: 4), .unassigned)
    XCTAssertEqual(
      space.pointee.grant(process: process.pointee.header, cpu: 0, policy: policy, machine: machine(host)),
      .admitted(.granted))
    XCTAssertEqual(host.counts().destroyed, [])
  }
}

/// The host machine's half of the production ring-channel polling
/// composition. The structural wiring these tests exercise is the reusable
/// `KernelRingChannelComposition`, not a duplicate test adapter.
private struct HostRingPollComposition: KernelRingPollComposition {
  typealias M = Host.Machine
  typealias Memory = HostUserMemory
  typealias Transfers = ChannelWriteNoPageTransfers

  let host: Host
  var routing: KernelCallRouting? = nil
  var bufferAccounts: [UInt64: UInt64] = [:]
  var accountTable: KernelRingPollAccountTable? = nil
  var channels: UnsafePointer<KernelChannelSpace> { UnsafePointer(host.channels) }

  func transfers(for calls: KernelCallContext<Host.Machine>) -> ChannelWriteNoPageTransfers {
    ChannelWriteNoPageTransfers()
  }

  func memory(
    for process: UnsafeMutablePointer<ProcessCallState>, machine: Host.Machine
  ) -> HostUserMemory {
    HostUserMemory(host: host)
  }

  func bufferAccount(for process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 {
    if let accountTable { return accountTable.bufferAccount(for: process) }
    return bufferAccounts[process.pointee.koid] ?? 0
  }
}

/// The same host composition over the host's snapshotting transfer owner.
/// Both owner values the production adapter requests share `HostSnapshotBox`,
/// so the test observes the exact-once consumption contract the adapter must
/// preserve across the channel namespace and the ring context.
private struct HostRingPollSnapshotComposition: KernelRingPollComposition {
  typealias M = Host.Machine
  typealias Memory = HostUserMemory
  typealias Transfers = HostSnapshotTransfers

  let host: Host
  var channels: UnsafePointer<KernelChannelSpace> { UnsafePointer(host.channels) }
  var routing: KernelCallRouting? { nil }

  func transfers(for calls: KernelCallContext<Host.Machine>) -> HostSnapshotTransfers {
    HostSnapshotTransfers(host: host)
  }

  func memory(
    for process: UnsafeMutablePointer<ProcessCallState>, machine: Host.Machine
  ) -> HostUserMemory {
    HostUserMemory(host: host)
  }

  func bufferAccount(for process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 { 0 }
}

private typealias PollChannels = KernelRingChannelComposition<HostRingPollComposition>
private typealias SnapshotPollChannels = KernelRingChannelComposition<HostRingPollSnapshotComposition>

private func snapshotChannelPoller(_ host: Host) -> KernelRingChannelPoller<SnapshotPollChannels> {
  KernelRingChannelPoller(
    polling: UnsafePointer(host.polling!), cpu: 0,
    machine: Host.Machine(
      host: host, threadSlot: host.threadCount - 1, cpuSlot: host.threadCount - 1,
      objectWait: false),
    channels: SnapshotPollChannels(composition: HostRingPollSnapshotComposition(host: host)))
}

private func channelPoller(
  _ host: Host, routing: KernelCallRouting? = nil, bufferAccounts: [UInt64: UInt64] = [:],
  accountTable: KernelRingPollAccountTable? = nil
) -> KernelRingChannelPoller<PollChannels> {
  KernelRingChannelPoller(
    polling: UnsafePointer(host.polling!), cpu: 0,
    machine: Host.Machine(
      host: host, threadSlot: host.threadCount - 1, cpuSlot: host.threadCount - 1,
      objectWait: false),
    channels: PollChannels(
      composition: HostRingPollComposition(
        host: host, routing: routing, bufferAccounts: bufferAccounts,
        accountTable: accountTable)))
}

private func grant(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
  host.polling!.pointee.grant(
    process: process.pointee.header, cpu: 0,
    policy: PollServices(allowed: [process.pointee.koid]), machine: machine(host))
    == .admitted(.granted)
}

/// Tarwin §10.5 rule 2 with §16.1 and §16.4: the channel operations of a
/// polled service are carried out by its CPU, and the service never enters.
final class KernelRingChannelPollingTests: XCTestCase {
  func testChannelOperationsOfAPolledServiceCompleteWithoutEntering() {
    let host = Host(channels: 2, messages: 4, portCapacity: 16, pollCPUs: 1)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    XCTAssertTrue(grant(host, process))
    var cpu = channelPoller(host)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))

    for index in 0..<3 {
      user.store([UInt8(index + 1), 9], at: 1024 + 2 * index)
      user.write(key: UInt64(index), a, offset: 1024 + 2 * index, count: 2)
    }
    for index in 0..<3 {
      user.read(key: UInt64(10 + index), b, offset: 1600 + 2 * index, capacity: 2)
    }
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 6))
    let done = user.completions()
    // In the order they were submitted, each with the call's counts.
    XCTAssertEqual(done.map(\.key), [0, 1, 2, 10, 11, 12])
    XCTAssertEqual(done.map(\.error), Array(repeating: 0, count: 6))
    XCTAssertEqual(done.map(\.result0), Array(repeating: 2, count: 6))
    XCTAssertEqual(user.load(6, at: 1600), [1, 9, 2, 9, 3, 9])

    // The messages are in the channel itself: the call reads what the ring
    // wrote, and a failure is a completion like any other.
    user.store([4, 5, 6])
    user.write(key: 20, a, count: 3)
    user.write(key: 21, 0xdead_0000, count: 1)
    user.read(key: 22, a, offset: 1700, capacity: 8)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 3))
    let mixed = user.completions()
    XCTAssertEqual(mixed.map(\.key), [21, 20, 22])
    XCTAssertEqual(mixed[1].error, 0)
    XCTAssertNotEqual(mixed[0].error, 0)
    XCTAssertNotEqual(mixed[2].error, 0)
    XCTAssertEqual(user.kernel.take(b).bytes, [4, 5, 6])
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))
    XCTAssertEqual(user.completions(), [])
  }

  /// The polling thread has no user footprint of its own: copied bytes a
  /// service queues through its rings are charged to that service's buffer
  /// account exactly as a `Channel.write` entered by one of its threads.
  func testPolledChannelBytesAreChargedToTheService() {
    let host = Host(channels: 2, messages: 4, portCapacity: 16, pollCPUs: 1)
    let process = host.process(handles: 16)
    let stampStorage = UnsafeMutableBufferPointer<Atomic<UInt64>>.allocate(
      capacity: host.processStates.count)
    defer {
      stampStorage.baseAddress?.deinitialize(count: stampStorage.count)
      stampStorage.deallocate()
    }
    guard
      let accountTable = KernelRingPollAccountTable(
        processStates: host.processStates, stamps: stampStorage),
      let account = accountTable.openAccount(for: process, in: host.channels.pointee.accounts!)
    else {
      XCTFail("the process-slot account table did not open the service account")
      return
    }
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    XCTAssertTrue(grant(host, process))
    var cpu = channelPoller(host, accountTable: accountTable)

    user.store([1, 2, 3, 4, 5])
    user.write(key: 1, a, count: 5)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))
    XCTAssertEqual(user.completions().map(\.error), [0])
    XCTAssertEqual(host.channels.pointee.accounts!.bytes(account), 5)

    user.read(key: 2, b, offset: 1600, capacity: 8)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))
    XCTAssertEqual(user.completions().map(\.error), [0])
    XCTAssertEqual(user.load(5, at: 1600), [1, 2, 3, 4, 5])
    XCTAssertEqual(host.channels.pointee.accounts!.bytes(account), 0)
    XCTAssertTrue(accountTable.closeAccount(for: process, in: host.channels.pointee.accounts!))
    XCTAssertEqual(accountTable.bufferAccount(for: process), 0)
  }

  /// A copy-on-write write of a polled service uses the transfer owner the
  /// production composition supplied to both halves of the ring context: the
  /// sleeping capture is prepared before the channel commit, consumed exactly
  /// once and finished after the operation, while the service never enters.
  func testPolledCopyOnWriteWriteConsumesOnePreparedCapture() {
    let host = Host(
      channels: 2, messages: 4, queueBytes: 65_536, userWords: 8192, portCapacity: 16,
      pollCPUs: 1, channelTransfers: true)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    XCTAssertTrue(grant(host, process))
    var cpu = snapshotChannelPoller(host)

    user.write(key: 1, a, offset: 4096, count: 16 * 1024)
    user.read(key: 2, b, offset: 40_960, capacity: 16 * 1024)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 2))

    XCTAssertEqual(
      user.completions(),
      [
        RingCompletion(key: 1, error: 0, result0: 16 * 1024, result1: 0, detail: 0),
        RingCompletion(key: 2, error: 0, result0: 16 * 1024, result1: 0, detail: 0),
      ])
    XCTAssertEqual(host.snapshotBox.events, ["prepare", "capture", "finish"])
    XCTAssertTrue(host.snapshotBox.snapshots.isEmpty)
  }

  /// A polled write refused after capture preparation — here by an invalid
  /// transferred-handle reference — never consumes that preparation. The
  /// production adapter still finishes it exactly once, so the operation
  /// cannot leak the snapshot it reserved before channel validation failed.
  func testPolledCopyOnWriteRefusalReleasesItsPreparedCapture() {
    let host = Host(
      channels: 2, messages: 4, queueBytes: 65_536, userWords: 8192, portCapacity: 16,
      pollCPUs: 1, channelTransfers: true)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, _) = user.kernel.createPair()
    XCTAssertTrue(grant(host, process))
    var cpu = snapshotChannelPoller(host)

    user.write(key: 1, a, offset: 4096, count: 16 * 1024, names: [0])
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))

    XCTAssertEqual(
      user.completions(), [RingCompletion(key: 1, error: 2, result0: 0, result1: 0, detail: 0)])
    XCTAssertEqual(host.snapshotBox.events, ["prepare", "finish"])
    XCTAssertTrue(host.snapshotBox.snapshots.isEmpty)
  }

  /// A message's handles move through a polled ring as through the calls.
  func testHandlesMoveThroughAPolledRing() {
    let host = Host(channels: 3, pollCPUs: 1)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    let (c, d) = user.kernel.createPair()
    XCTAssertTrue(grant(host, process))
    var cpu = channelPoller(host)
    user.store([5])
    user.write(key: 1, a, count: 1, names: [c])
    user.read(key: 2, b, offset: 1536, capacity: 8, namesAt: 3200, handles: 4)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 2))
    let done = user.completions()
    XCTAssertEqual(done.map(\.error), [0, 0])
    XCTAssertEqual(done.map(\.result1), [1, 1])
    XCTAssertNotEqual(user.kernel.send(c, [1]).status, 0)
    let moved = UnsafeMutableRawPointer(host.words).load(fromByteOffset: 3200, as: UInt64.self)
    XCTAssertEqual(user.kernel.send(moved, [42]).status, 0)
    XCTAssertEqual(user.kernel.take(d).bytes, [42])
  }

  /// §16.4 rule 2: a `Channel.call` record of a polled ring is sent by the
  /// CPU, and its reply, which arrives when the service has nothing to
  /// submit, is delivered into the service's buffers by the CPU as well.
  func testACallOfAPolledServiceCompletesWithItsReply() {
    let kernel = CallHost(channels: 2, pollCPUs: 1)
    let host = kernel.host
    let process = host.process(handles: 16)
    let user = CallUser(kernel, process)
    let (a, b) = user.ring.kernel.createPair()
    XCTAssertTrue(grant(host, process))
    var cpu = channelPoller(host, routing: kernel.routing)

    user.ringCall(a, transaction: 21, body: [9, 9], key: 5)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))
    XCTAssertEqual(user.ring.completions(), [])
    XCTAssertEqual(
      user.ring.kernel.take(b).bytes, CallUser.message(21, reply: false, body: [9, 9]))
    XCTAssertEqual(
      user.ring.kernel.send(b, CallUser.message(21, reply: true, body: [3, 4, 5])).status, 0)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))
    XCTAssertEqual(
      user.ring.completions(),
      [RingCompletion(key: 5, error: 0, result0: 27, result1: 0, detail: 0)])
    XCTAssertEqual(user.response(27), CallUser.message(21, reply: true, body: [3, 4, 5]))
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A polled service may never enter the kernel. Its dedicated CPU is
  /// therefore a deadline point as well: when a call's Monotonic deadline
  /// passes, the next quiet pass completes it as Timeout without test code
  /// invoking the timer expiration itself.
  func testAPolledCallTimesOutWithoutEntering() {
    let kernel = CallHost(channels: 2, pollCPUs: 1)
    let host = kernel.host
    host.manualClock.store(1000, ordering: .relaxed)
    let process = host.process(handles: 16)
    let user = CallUser(kernel, process)
    let (a, b) = user.ring.kernel.createPair()
    XCTAssertTrue(grant(host, process))
    var cpu = channelPoller(host, routing: kernel.routing)

    user.ringCall(a, transaction: 21, body: [9, 9], key: 5, deadline: 5000)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))
    XCTAssertEqual(user.ring.completions(), [])
    host.manualClock.store(5000, ordering: .relaxed)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))
    XCTAssertEqual(
      user.ring.completions(),
      [RingCompletion(key: 5, error: 25, result0: 0, result1: 0, detail: 0, subsystem: 1)])
    XCTAssertEqual(
      user.ring.kernel.take(b).bytes, CallUser.message(21, reply: false, body: [9, 9]))
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// §10.5 rule 2 with §16.4: a polled service that answers through its own
  /// submission ring — the realistic shape of a service whose replies are
  /// ring writes — has its response routed to the caller exactly as one
  /// written by the system call, never stranded as ordinary queued input.
  func testARingWrittenReplyOfAPolledServiceCompletesTheCall() {
    let kernel = CallHost(channels: 2, pollCPUs: 1)
    let host = kernel.host
    let process = host.process(handles: 16)
    let user = CallUser(kernel, process)
    let (a, b) = user.ring.kernel.createPair()
    XCTAssertTrue(grant(host, process))
    var cpu = channelPoller(host, routing: kernel.routing)

    user.ringCall(a, transaction: 21, body: [9, 9], key: 5)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))
    XCTAssertEqual(
      user.ring.kernel.take(b).bytes, CallUser.message(21, reply: false, body: [9, 9]))
    // The service's answer is itself a ring write record.
    let reply = CallUser.message(21, reply: true, body: [3, 4, 5])
    user.ring.store(reply)
    user.ring.write(key: 6, b, count: reply.count)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))
    // A quiet pass drains what the write's routing parked on the port.
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))
    // The write completes with its counts; the call completes with the
    // reply. Both land in the service's completion ring.
    let done = Dictionary(uniqueKeysWithValues: user.ring.completions().map { ($0.key, $0) })
    XCTAssertEqual(done[6]?.error, 0)
    XCTAssertEqual(done[6]?.result0, UInt64(reply.count))
    XCTAssertEqual(
      done[5], RingCompletion(key: 5, error: 0, result0: 27, result1: 0, detail: 0))
    XCTAssertEqual(user.response(27), reply)
    // The reply was consumed by the call: nothing is left to read at the
    // caller's end, and the call space holds nothing.
    XCTAssertNotEqual(user.ring.kernel.take(a).status, 0)
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A revoked service's rings go back to `Port.enter` with nothing lost,
  /// and the CPU serves the next service's channels.
  func testTheCPUFollowsItsGrantFromOneServiceToTheNext() {
    let host = Host(channels: 4, pollCPUs: 1)
    let first = host.process(handles: 16)
    let second = host.process(handles: 16)
    let user = ChannelRingUser(host, first)
    let other = ChannelRingUser(host, second, thread: 1)
    let (a, b) = user.kernel.createPair()
    let (c, d) = other.kernel.createPair()
    XCTAssertTrue(grant(host, first))
    var cpu = channelPoller(host)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 0))
    user.store([1, 2])
    user.write(key: 1, a, count: 2)
    XCTAssertEqual(
      host.polling!.pointee.revoke(process: first.pointee.koid, machine: machine(host)),
      .retiring(cpu: 0))
    _ = cpu.pass(budget: 4)
    XCTAssertEqual(user.completions().map(\.key), [1])
    XCTAssertEqual(user.kernel.take(b).bytes, [1, 2])
    XCTAssertEqual(cpu.pass(budget: 4), .unassigned)
    // Not polled any more: the CPU leaves the ring alone until it enters.
    user.store([3])
    user.write(key: 2, a, count: 1)
    XCTAssertEqual(cpu.pass(budget: 4), .unassigned)
    XCTAssertEqual(user.completions(), [])
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(user.completions().map(\.key), [2])

    XCTAssertTrue(grant(host, second))
    other.store([7, 7, 7], at: 2048)
    other.write(key: 3, c, offset: 2048, count: 3)
    XCTAssertEqual(cpu.pass(budget: 4), .quiet(consumed: 1))
    XCTAssertEqual(other.completions().map(\.error), [0])
    XCTAssertEqual(other.kernel.take(d).bytes, [7, 7, 7])
    XCTAssertEqual(host.counts().destroyed, [])
  }
}

/// A polled channel message is a write and a read submitted by the service
/// and one pass of its CPU. It may not cost more when thousands of other
/// ring ports are enrolled (Tarwin §10.5, §16.1).
final class KernelRingChannelPollingBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int) -> Double {
    let host = Host(
      channels: 2, processes: 16, ports: population + 8, portCapacity: 4, pollCPUs: 1)
    let crowd = host.process(handles: population + 16)
    var filler = RingUser(host, crowd, thread: 1)
    let length = Int(RingUser.length)
    let pool = host.memory(bytes: population * length, in: crowd)
    for index in 0..<population {
      guard filler.create(memory: pool.name, offset: UInt64(index * length)).status == 0 else {
        XCTFail("the population could not be made")
        return .infinity
      }
    }
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    guard grant(host, process) else {
      XCTFail("the grant was refused")
      return .infinity
    }
    var cpu = channelPoller(host)
    user.store([1, 2, 3, 4, 5, 6, 7, 8])
    var record = RingRecord()
    let rounds = 2_000
    var best = UInt64.max
    for _ in 0..<20 {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        user.write(key: UInt64(round), a, count: 8)
        user.read(key: UInt64(round), b, offset: 1536, capacity: 8)
        guard cpu.pass(budget: 2) == .quiet(consumed: 2),
          case .transferred = user.complete.pop(into: &record), record.words[2] == 0,
          case .transferred = user.complete.pop(into: &record), record.words[2] == 0
        else {
          XCTFail("the polled message was lost")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testAPolledMessageCostsTheSameHoweverManyRingsAreEnrolled() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_096)
    print(
      "KernelRingChannelPoller write+read+pass: \(small) ns at 16 enrolled, \(large) ns at 4096")
    XCTAssertLessThan(large, small * 4)
  }
}

/// A polled operation is a record written by the service, one pass of the
/// dedicated CPU and a record read back. It may not cost more when thousands
/// of other ring ports, of other processes, are enrolled (Tarwin §10.5).
final class KernelRingPollingBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one submit + pass + completion, and for one grant +
  /// revoke, with `population` other ring ports enrolled.
  private func measure(population: Int) -> (operation: Double, grant: Double) {
    let host = Host(
      channels: 1, processes: 16, ports: population + 8, portCapacity: 4, pollCPUs: 4)
    let crowd = host.process(handles: population + 16)
    var filler = RingUser(host, crowd, thread: 1)
    let length = Int(RingUser.length)
    let pool = host.memory(bytes: population * length, in: crowd)
    for index in 0..<population {
      guard filler.create(memory: pool.name, offset: UInt64(index * length)).status == 0 else {
        XCTFail("the population could not be made")
        return (.infinity, .infinity)
      }
    }
    let process = host.process(handles: 8)
    let idle = host.process(handles: 8)
    var user = RingUser(host, process)
    let memory = host.memory(bytes: length, in: process)
    guard user.create(memory: memory.name).status == 0 else {
      XCTFail("the polled port could not be made")
      return (.infinity, .infinity)
    }
    var rings = Rings(memory.bytes)
    let space = host.polling!
    let policy = PollServices(allowed: [process.pointee.koid, idle.pointee.koid])
    let kernel = machine(host)
    guard
      space.pointee.grant(process: process.pointee.header, cpu: 0, policy: policy, machine: kernel)
        == .admitted(.granted)
    else {
      XCTFail("the grant was refused")
      return (.infinity, .infinity)
    }
    var cpu = poller(host)
    var record = RingRecord()
    let rounds = 2_000
    var operation = UInt64.max
    var grant = UInt64.max
    for _ in 0..<20 {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        guard case .transferred = rings.submit.push(sum(key: UInt64(round), UInt64(round), 1)),
          cpu.pass(budget: 2) == .quiet(consumed: 1),
          case .transferred = rings.complete.pop(into: &record),
          record.words[8] == UInt32(round + 1)
        else {
          XCTFail("the polled operation was lost")
          return (.infinity, .infinity)
        }
      }
      operation = min(operation, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard
          space.pointee.grant(process: idle.pointee.header, cpu: 1, policy: policy, machine: kernel)
            == .admitted(.granted),
          space.pointee.revoke(process: idle.pointee.koid, machine: kernel) == .released(cpu: 1)
        else {
          XCTFail("an idle grant was not released")
          return (.infinity, .infinity)
        }
      }
      grant = min(grant, Self.nanoseconds() - start)
    }
    return (Double(operation) / Double(rounds), Double(grant) / Double(rounds))
  }

  func testAPolledOperationCostsTheSameHoweverManyRingsAreEnrolled() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_096)
    print(
      "KernelRingPoller submit+pass+completion: \(small.operation) ns at 16 enrolled, \(large.operation) ns at 4096"
    )
    print("KernelPollSpace grant+revoke: \(small.grant) ns at 16 enrolled, \(large.grant) ns at 4096")
    XCTAssertLessThan(large.operation, small.operation * 4)
    XCTAssertLessThan(large.grant, small.grant * 4)
  }
}
