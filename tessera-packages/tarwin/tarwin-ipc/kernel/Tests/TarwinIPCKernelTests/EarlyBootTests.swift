import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCServices
import TarwinObject
import XCTest

/// Pinned boot-chain storage for the kernel boot tests. The production types
/// are fixed-storage values; the test pins them in the same shape instead of
/// taking addresses of locals whose lifetime the compiler can move or end.
private final class EarlyBootKernelFixture {
  let objectSlots: UnsafeMutableBufferPointer<BootStartupObjectSlot>
  let objectBuckets: UnsafeMutableBufferPointer<Int32>
  let objectDirectory: UnsafeMutablePointer<BootStartupObjectDirectory>
  let stagingCells: UnsafeMutableBufferPointer<HandleCell>
  let staging: UnsafeMutablePointer<HandleTable>
  let bindings: UnsafeMutableBufferPointer<KernelEarlyBootProcessBinding>
  let processes: UnsafeMutablePointer<KernelEarlyBootProcessDirectory>
  let registrySlots: UnsafeMutableBufferPointer<BootServiceSlot>
  let nameBuckets: UnsafeMutableBufferPointer<Int32>
  let endpointBuckets: UnsafeMutableBufferPointer<Int32>
  let processBuckets: UnsafeMutableBufferPointer<Int32>
  let registry: UnsafeMutablePointer<BootServiceTable>

  init(objects: Int = 8, stagingHandles: Int = 8, processes: Int = 4, services: Int = 4) {
    objectSlots = .allocate(capacity: objects)
    objectSlots.initialize(repeating: BootStartupObjectSlot())
    objectBuckets = .allocate(capacity: objects)
    objectBuckets.initialize(repeating: -1)
    objectDirectory = .allocate(capacity: 1)
    objectDirectory.initialize(
      to: BootStartupObjectDirectory(slots: objectSlots, buckets: objectBuckets)!)

    stagingCells = .allocate(capacity: stagingHandles)
    staging = .allocate(capacity: 1)
    staging.initialize(to: HandleTable(storage: stagingCells, salt: 91)!)

    bindings = .allocate(capacity: processes)
    bindings.initialize(repeating: KernelEarlyBootProcessBinding())
    self.processes = .allocate(capacity: 1)
    self.processes.initialize(to: KernelEarlyBootProcessDirectory(entries: bindings)!)

    registrySlots = .allocate(capacity: services)
    registrySlots.initialize(repeating: BootServiceSlot())
    nameBuckets = .allocate(capacity: services)
    nameBuckets.initialize(repeating: -1)
    endpointBuckets = .allocate(capacity: services)
    endpointBuckets.initialize(repeating: -1)
    processBuckets = .allocate(capacity: services)
    processBuckets.initialize(repeating: -1)
    registry = .allocate(capacity: 1)
    registry.initialize(
      to: BootServiceTable(
        slots: registrySlots, nameBuckets: nameBuckets, endpointBuckets: endpointBuckets,
        processBuckets: processBuckets)!)
  }

  func destroy() {
    staging.pointee.drain { _ in }
    registry.deinitialize(count: 1)
    registry.deallocate()
    processBuckets.deallocate()
    endpointBuckets.deallocate()
    nameBuckets.deallocate()
    registrySlots.deallocate()
    processes.deinitialize(count: 1)
    processes.deallocate()
    bindings.deallocate()
    staging.deinitialize(count: 1)
    staging.deallocate()
    stagingCells.deallocate()
    objectDirectory.deinitialize(count: 1)
    objectDirectory.deallocate()
    objectBuckets.deallocate()
    objectSlots.deallocate()
  }


  func machine(
    for host: Host, ringPollAccounts: KernelRingPollAccountTable? = nil
  ) -> KernelEarlyBootMachine<Host.Machine> {
    KernelEarlyBootMachine(
      channels: UnsafePointer(host.channels), objects: UnsafePointer(host.space),
      startupObjects: objectDirectory, staging: staging,
      processes: processes,
      machine: Host.Machine(host: host, threadSlot: 0, cpuSlot: 0, objectWait: false),
      ringPollAccounts: ringPollAccounts)
  }
}

/// Records exactly which service-peer endpoint the production machine was
/// asked to release after publication, while delegating every semantic to it.
private struct RecordingEarlyBootMachine<M: CallMachine>: EarlyBootMachine {
  typealias End = KernelEarlyBootEnd
  typealias Write = BootStartupChannelWrite<KernelBootStartupWriteOwner<M>>

  var inner: KernelEarlyBootMachine<M>
  private(set) var released: [UInt64] = []
  private(set) var closedEndpoints: [UInt64] = []

  mutating func makePair(for process: UInt64) -> (child: End, peer: End)? {
    inner.makePair(for: process)
  }

  func koid(of end: End) -> UInt64 { inner.koid(of: end) }

  mutating func installInitial(_ child: End, of process: UInt64) -> Bool {
    inner.installInitial(child, of: process)
  }

  mutating func writer(for peer: End) -> Write { inner.writer(for: peer) }

  mutating func closeKernelEnd(_ end: End) { inner.closeKernelEnd(end) }

  mutating func closeKernelEndpoint(_ endpoint: UInt64) {
    closedEndpoints.append(endpoint)
    inner.closeKernelEndpoint(endpoint)
  }

  mutating func releaseConsumedEndpoint(_ endpoint: UInt64) {
    released.append(endpoint)
    inner.releaseConsumedEndpoint(endpoint)
  }
}

final class KernelEarlyBootTests: XCTestCase {
  func testProcessDirectoryBindsEachEarlyProcessExactlyOnce() {
    let fixture = EarlyBootKernelFixture()
    defer { fixture.destroy() }
    let host = Host(channels: 1)
    let process = host.process(handles: 4)

    XCTAssertTrue(fixture.processes.pointee.bind(process: process.pointee.koid, state: process))
    XCTAssertTrue(fixture.processes.pointee.process(process.pointee.koid) == process)
    XCTAssertFalse(fixture.processes.pointee.bind(process: process.pointee.koid, state: process))
    XCTAssertFalse(
      fixture.processes.pointee.bind(process: process.pointee.koid + 1, state: process))
    XCTAssertFalse(fixture.processes.pointee.bind(process: 0, state: process))
    let other = host.process(handles: 4)
    XCTAssertFalse(
      fixture.processes.pointee.bind(process: process.pointee.koid, state: other),
      "a koid/state mismatch must not become boot process evidence")
    XCTAssertEqual(fixture.processes.pointee.count, 1)
    XCTAssertNil(fixture.processes.pointee.process(0))
    XCTAssertNil(fixture.processes.pointee.process(process.pointee.koid + 1))
  }

  /// Preinstalled evidence is boot authority input, so malformed evidence is
  /// rejected before the process binding appears: zero fields, duplicate
  /// names or object identities, and more than the fixed resource population
  /// all leave the directory unchanged.
  func testProcessDirectoryRejectsMalformedPreinstalledEvidenceAtomically() {
    let fixture = EarlyBootKernelFixture()
    defer { fixture.destroy() }
    let host = Host(channels: 1)
    let process = host.process(handles: 4)
    func evidence(name: UInt64, koid: UInt64, kind: UInt32 = TarwinKind.resource, rights: UInt64 = 1)
      -> KernelEarlyBootHandleEvidence
    {
      KernelEarlyBootHandleEvidence(name: name, koid: koid, kind: kind, rights: rights)
    }
    func bind(_ values: [KernelEarlyBootHandleEvidence]) -> Bool {
      values.withUnsafeBufferPointer {
        fixture.processes.pointee.bind(
          process: process.pointee.koid, state: process, preinstalled: $0)
      }
    }

    XCTAssertFalse(bind([evidence(name: 0, koid: 10)]))
    XCTAssertFalse(bind([evidence(name: 7, koid: 10), evidence(name: 7, koid: 11)]))
    XCTAssertFalse(bind([evidence(name: 7, koid: 10), evidence(name: 8, koid: 10)]))
    XCTAssertFalse(
      bind((0...UInt64(TarwinResourceKind.kindCount)).map { evidence(name: $0 + 1, koid: $0 + 20) }))
    XCTAssertEqual(fixture.processes.pointee.count, 0)
    XCTAssertTrue(bind([evidence(name: 7, koid: 10)]))
    XCTAssertEqual(fixture.processes.pointee.count, 1)
  }

  /// tessera.init is the exceptional early process whose initial table is not
  /// empty: section 9.4 installs the ten Resource authorities before boot. The
  /// bootstrap machine accepts that shape only when the process binding carries
  /// every exact handle/object/right pair, and its first-frame proof then
  /// requires the resource population plus the bootstrap channel and nothing
  /// else.
  func testInitBootstrapInstallsBesideTheExactBootResourcePopulation() {
    let fixture = EarlyBootKernelFixture()
    defer { fixture.destroy() }
    let host = Host(channels: 1, messages: 2, queueBytes: 256)
    let process = host.process(handles: 16)
    let population = host.bootResources(in: process)
    XCTAssertFalse(population.names.contains(0))
    let resourceSlots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
      capacity: TarwinResourceKind.kindCount)
    resourceSlots.initialize(repeating: ResourceSlot())
    let resourceDirectory = UnsafeMutablePointer<ResourceDirectory>.allocate(capacity: 1)
    resourceDirectory.initialize(to: ResourceDirectory(slots: resourceSlots)!)
    defer {
      resourceDirectory.deinitialize(count: 1)
      resourceDirectory.deallocate()
      resourceSlots.deallocate()
    }
    for index in 0..<TarwinResourceKind.kindCount {
      let kind = TarwinResourceKind(rawValue: UInt32(index))!
      let header = UnsafePointer(population.objects.baseAddress!.advanced(by: index))
      XCTAssertEqual(resourceDirectory.pointee.register(header.pointee, kind: kind), .created)
    }
    var evidenceValues = [KernelEarlyBootHandleEvidence](
      repeating: KernelEarlyBootHandleEvidence(name: 1, koid: 1, kind: 1, rights: 1),
      count: TarwinResourceKind.kindCount)
    let unsealed = population.names.withUnsafeBufferPointer { names in
      evidenceValues.withUnsafeMutableBufferPointer { output in
        KernelEarlyBootResourceEvidence.write(
          objects: UnsafeBufferPointer(population.objects), names: names,
          directory: resourceDirectory.pointee, into: output)
      }
    }
    XCTAssertFalse(unsealed, "resource evidence exists only after the fixed population is sealed")
    resourceDirectory.pointee.seal()
    var refusedNames = population.names
    refusedNames[3] = 0
    let refused = refusedNames.withUnsafeBufferPointer { names in
      evidenceValues.withUnsafeMutableBufferPointer { output in
        KernelEarlyBootResourceEvidence.write(
          objects: UnsafeBufferPointer(population.objects), names: names,
          directory: resourceDirectory.pointee, into: output)
      }
    }
    XCTAssertFalse(refused)
    XCTAssertTrue(
      evidenceValues.allSatisfy {
        $0.name == 1 && $0.koid == 1 && $0.kind == 1 && $0.rights == 1
      },
      "a malformed resource handoff must not publish partial bootstrap evidence")
    let bound = population.names.withUnsafeBufferPointer { names in
      evidenceValues.withUnsafeMutableBufferPointer { evidence in
        fixture.processes.pointee.bindInit(
          process: process.pointee.koid, state: process,
          objects: UnsafeBufferPointer(population.objects), names: names,
          directory: resourceDirectory.pointee, evidence: evidence)
      }
    }
    XCTAssertTrue(bound)
    var machine = fixture.machine(for: host)

    guard let pair = machine.makePair(for: process.pointee.koid) else {
      return XCTFail("init bootstrap channel pair was not created")
    }
    XCTAssertTrue(machine.installInitial(pair.child, of: process.pointee.koid))
    var calls = host.context(process, thread: 1)
    XCTAssertEqual(calls.withWriter { table, _ in table.count }, TarwinResourceKind.kindCount + 1)
    guard let bootstrap = fixture.processes.pointee.bootstrap(of: process.pointee.koid) else {
      return XCTFail("init bootstrap evidence was not recorded")
    }
    XCTAssertTrue(
      bootstrap.validateInitial(
        of: process, space: UnsafePointer(host.space),
        machine: Host.Machine(host: host, threadSlot: 1, cpuSlot: 1, objectWait: false)))
  }

  /// A wrong object identity, narrowed rights or an unrecorded preexisting
  /// handle is not a boot-resource population. The machine must refuse the
  /// bootstrap installation atomically rather than treating a matching count
  /// as evidence.
  func testBootstrapInstallationRefusesInexactPreinstalledEvidence() {
    let fixture = EarlyBootKernelFixture()
    defer { fixture.destroy() }
    let host = Host(channels: 1, messages: 2, queueBytes: 256)
    let process = host.process(handles: 4)
    let resource = host.object(
      kind: TarwinKind.resource, in: process, rights: ResourceDirectory.maximumRights,
      maximumRights: ResourceDirectory.maximumRights)
    let wrongIdentity = [
      KernelEarlyBootHandleEvidence(
        name: resource.name, koid: resource.koid + 1, kind: TarwinKind.resource,
        rights: ResourceDirectory.maximumRights)
    ]
    let bound = wrongIdentity.withUnsafeBufferPointer { evidence in
      fixture.processes.pointee.bind(
        process: process.pointee.koid, state: process, preinstalled: evidence)
    }
    XCTAssertTrue(bound, "syntactically nonzero evidence binds; the live table proof is exact")
    var machine = fixture.machine(for: host)
    guard let pair = machine.makePair(for: process.pointee.koid) else {
      return XCTFail("bootstrap channel pair was not created")
    }
    XCTAssertFalse(machine.installInitial(pair.child, of: process.pointee.koid))
    var calls = host.context(process, thread: 1)
    XCTAssertEqual(calls.withWriter { table, _ in table.count }, 1)
    machine.closeKernelEnd(pair.child)
    machine.closeKernelEnd(pair.peer)
  }

  /// Bootstrap pair creation is the fail-closed account admission edge for a
  /// suspended early service: a service process whose creation did not
  /// publish an account receives the exact slot use before its first channel
  /// exists, while a publication the central process lifecycle already made
  /// is preserved rather than opened twice.
  func testMakePairOpensOrPreservesProcessBufferAccount() {
    let fixture = EarlyBootKernelFixture()
    defer { fixture.destroy() }
    let host = Host(channels: 2, messages: 2, queueBytes: 256, processes: 4)
    let stamps = UnsafeMutableBufferPointer<Atomic<UInt64>>.allocate(
      capacity: host.processStates.count)
    defer {
      stamps.baseAddress?.deinitialize(count: stamps.count)
      stamps.deallocate()
    }
    guard
      let table = KernelRingPollAccountTable(
        processStates: host.processStates, stamps: stamps),
      let accounts = host.channels.pointee.accounts
    else {
      return XCTFail("valid ring-polling account geometry was refused")
    }
    let first = host.process(handles: 4)
    let second = host.process(handles: 4)
    XCTAssertTrue(fixture.processes.pointee.bind(process: first.pointee.koid, state: first))
    XCTAssertTrue(fixture.processes.pointee.bind(process: second.pointee.koid, state: second))
    var machine = fixture.machine(for: host, ringPollAccounts: table)

    XCTAssertEqual(table.bufferAccount(for: first), 0)
    guard let firstPair = machine.makePair(for: first.pointee.koid) else {
      return XCTFail("the first bootstrap channel pair was not created")
    }
    let opened = table.bufferAccount(for: first)
    XCTAssertNotEqual(opened, 0)

    guard let existing = table.openAccount(for: second, in: accounts) else {
      return XCTFail("the second process account did not open")
    }
    guard let secondPair = machine.makePair(for: second.pointee.koid) else {
      return XCTFail("the second bootstrap channel pair was not created")
    }
    XCTAssertEqual(table.bufferAccount(for: second), existing)
    XCTAssertNotEqual(existing, opened)

    machine.closeKernelEnd(firstPair.child)
    machine.closeKernelEnd(firstPair.peer)
    machine.closeKernelEnd(secondPair.child)
    machine.closeKernelEnd(secondPair.peer)
  }

  /// Closing an unpublished pair is the boot-failure inverse of publication:
  /// the peer leaves the object directory before its reference goes, both
  /// creator references enter the production channel lifecycle, and settlement
  /// unlinks and retires the whole channel. No half-created endpoint remains
  /// discoverable by object identifier.
  func testCloseUnpublishedPairWithdrawsPeerAndSettlesBothEnds() {
    let fixture = EarlyBootKernelFixture()
    defer { fixture.destroy() }
    let host = Host(channels: 1, messages: 2, queueBytes: 256)
    let process = host.process(handles: 4)
    XCTAssertTrue(fixture.processes.pointee.bind(process: process.pointee.koid, state: process))
    var machine = fixture.machine(for: host)

    guard let pair = machine.makePair(for: process.pointee.koid) else {
      return XCTFail("boot channel pair was not created")
    }
    let childKoid = machine.koid(of: pair.child)
    let peerKoid = machine.koid(of: pair.peer)
    XCTAssertNotNil(fixture.objectDirectory.pointee.lookup(peerKoid))

    machine.closeKernelEnd(pair.child)
    machine.closeKernelEnd(pair.peer)
    XCTAssertNil(fixture.objectDirectory.pointee.lookup(peerKoid))
    XCTAssertEqual(fixture.objectDirectory.pointee.count, 0)

    var transfers = ChannelWriteNoPageTransfers()
    var settled = 0
    var rounds = 0
    while host.channels.pointee.pendingCount != 0, rounds < 4 {
      rounds += 1
      let done = host.channels.pointee.settle(
        limit: 8, cpu: 0, transfers: &transfers,
        retire: { _ in XCTFail("an empty boot channel unexpectedly retired a message object") },
        notify: { _ in })
      XCTAssertGreaterThan(done, 0)
      settled += done
      XCTAssertLessThanOrEqual(settled, 2)
    }
    XCTAssertEqual(settled, 2)
    XCTAssertEqual(host.channels.pointee.channelCount, 0)
    XCTAssertNil(host.channels.pointee.end(koid: childKoid))
    XCTAssertNil(host.channels.pointee.end(koid: peerKoid))
  }

  /// Initial-handle installation is atomic in the production machine. When
  /// the process already holds a handle, boot closes both unpublished channel
  /// ends without touching the pre-existing process capability or leaving the
  /// peer in boot-service discovery.
  func testInstallFailureClosesUnpublishedPairWithoutTouchingProcessHandles() {
    let fixture = EarlyBootKernelFixture()
    defer { fixture.destroy() }
    let host = Host(channels: 1, messages: 2, queueBytes: 256)
    let process = host.process(handles: 4)
    let existing = host.memory(bytes: 4096, in: process)
    XCTAssertNotEqual(existing.name, 0)
    XCTAssertTrue(fixture.processes.pointee.bind(process: process.pointee.koid, state: process))
    var machine = fixture.machine(for: host)

    let serviceName = Array("tessera.blocked".utf8)
    var scratchBytes = [UInt8](repeating: 0, count: 128)
    var tagWords = [UInt32](repeating: 0, count: 1)
    var handleWords = [UInt64](repeating: 0, count: 1)
    let outcome = serviceName.withUnsafeBytes { name in
      let emptyEntries = UnsafeBufferPointer<BootWiringEntry>(start: nil, count: 0)
      let wiringValues = [BootWiringService(name: name, entries: emptyEntries)]
      return wiringValues.withUnsafeBufferPointer { wiring in
        scratchBytes.withUnsafeMutableBytes { scratch in
          tagWords.withUnsafeMutableBufferPointer { tags in
            handleWords.withUnsafeMutableBufferPointer { handles in
              EarlyServiceBoot.start(
                service: 0, wiring: wiring, registry: &fixture.registry.pointee,
                machine: &machine, process: process.pointee.koid,
                identity: StartupIdentity(
                  flags: 1, app: 100, process: process.pointee.koid, job: process.pointee.job)!,
                objects: { _ in nil }, scratch: scratch, tags: tags, handles: handles)
            }
          }
        }
      }
    }
    XCTAssertEqual(outcome, .installFailed)
    XCTAssertEqual(fixture.objectDirectory.pointee.count, 0)
    XCTAssertNil(serviceName.withUnsafeBytes { fixture.registry.pointee.lookup(name: $0) })

    var calls = host.context(process, thread: 1)
    let existingStillLive = calls.withWriter { table, retirement in
      switch table.reader.pinWithinEpoch(
        existing.name, kind: TarwinKind.memory, need: TarwinRights.read)
      {
      case .found(let grant):
        grant.drop { retirement.retire($0) }
        return true
      default:
        return false
      }
    }
    XCTAssertTrue(existingStillLive)

    var transfers = ChannelWriteNoPageTransfers()
    var settled = 0
    var rounds = 0
    while host.channels.pointee.pendingCount != 0, rounds < 4 {
      rounds += 1
      settled += host.channels.pointee.settle(
        limit: 8, cpu: 0, transfers: &transfers,
        retire: { _ in XCTFail("an unpublished boot channel retired a message object") },
        notify: { _ in })
    }
    XCTAssertEqual(settled, 2)
    XCTAssertEqual(host.channels.pointee.channelCount, 0)
  }

  /// The startup object directory is a fixed boot pool. When its one slot is
  /// already the provider endpoint, creating the consumer pair fails before a
  /// token escapes; both new creator references settle away while the already
  /// booted provider remains registered and untouched.
  func testStartupObjectDirectoryExhaustionFailsAtExactServiceAndClosesNewPair() {
    let fixture = EarlyBootKernelFixture(objects: 1)
    defer { fixture.destroy() }
    let host = Host(channels: 4, messages: 2, queueBytes: 256)
    let provider = host.process(handles: 4)
    let consumer = host.process(handles: 4)
    XCTAssertTrue(fixture.processes.pointee.bind(process: provider.pointee.koid, state: provider))
    XCTAssertTrue(fixture.processes.pointee.bind(process: consumer.pointee.koid, state: consumer))
    var machine = fixture.machine(for: host)

    let providerName = Array("tessera.provider".utf8)
    let consumerName = Array("tessera.consumer".utf8)
    let processKoids = [provider.pointee.koid, consumer.pointee.koid]
    let jobs = [provider.pointee.job, consumer.pointee.job]
    var order = [0, 0]
    var scratchBytes = [UInt8](repeating: 0, count: 128)
    var tagWords = [UInt32](repeating: 0, count: 1)
    var handleWords = [UInt64](repeating: 0, count: 1)
    let outcome = providerName.withUnsafeBytes { providerNameBytes in
      consumerName.withUnsafeBytes { consumerNameBytes in
        let emptyEntries = UnsafeBufferPointer<BootWiringEntry>(start: nil, count: 0)
        let wiringValues = [
          BootWiringService(name: providerNameBytes, entries: emptyEntries),
          BootWiringService(name: consumerNameBytes, entries: emptyEntries),
        ]
        return wiringValues.withUnsafeBufferPointer { wiring in
          order.withUnsafeMutableBufferPointer { orderBuffer in
            scratchBytes.withUnsafeMutableBytes { scratch in
              tagWords.withUnsafeMutableBufferPointer { tags in
                handleWords.withUnsafeMutableBufferPointer { handles in
                  BootChain.run(
                    wiring: wiring, registry: &fixture.registry.pointee, machine: &machine,
                    process: { processKoids[$0] },
                    identity: {
                      StartupIdentity(
                        flags: 1, app: UInt64(100 + $0), process: processKoids[$0], job: jobs[$0])!
                    },
                    objects: { _ in nil }, order: orderBuffer, scratch: scratch,
                    tags: tags, handles: handles)
                }
              }
            }
          }
        }
      }
    }
    XCTAssertEqual(outcome, .failed(.service(1, .noSpace)))
    XCTAssertEqual(fixture.objectDirectory.pointee.count, 1)
    XCTAssertEqual(fixture.registry.pointee.count, 1)
    XCTAssertNotNil(fixture.processes.pointee.bootstrap(of: provider.pointee.koid))
    XCTAssertNil(fixture.processes.pointee.bootstrap(of: consumer.pointee.koid))

    var transfers = ChannelWriteNoPageTransfers()
    var settled = 0
    var rounds = 0
    while host.channels.pointee.pendingCount != 0, rounds < 4 {
      rounds += 1
      settled += host.channels.pointee.settle(
        limit: 8, cpu: 0, transfers: &transfers,
        retire: { _ in XCTFail("an unwritten boot channel retired a message object") },
        notify: { _ in })
    }
    XCTAssertEqual(settled, 2)
    XCTAssertEqual(host.channels.pointee.channelCount, 1)
  }

  /// Run two fixed-wiring services through the production machine: a provider
  /// with no entries and a consumer whose one startup entry consumes the
  /// provider's bootstrap peer end. Then read both messages back through the
  /// child process handle tables, proving that the production composition
  /// creates the channel, installs its child end, resolves object identity
  /// into a moved handle, writes the exact startup wire message and releases
  /// the kernel endpoint reference exactly once.
  func testBootChainRunsOverProductionChannelSpaceAndMovesProviderPeerExactlyOnce() {
    let fixture = EarlyBootKernelFixture()
    defer { fixture.destroy() }
    let host = Host(channels: 4, messages: 2, queueBytes: 256)
    let provider = host.process(handles: 8)
    let consumer = host.process(handles: 8)
    XCTAssertTrue(fixture.processes.pointee.bind(process: provider.pointee.koid, state: provider))
    XCTAssertTrue(fixture.processes.pointee.bind(process: consumer.pointee.koid, state: consumer))

    // A kernel-object wiring entry resolves by object identity in the same
    // object directory as a service peer. The donor process holds the object
    // reference for the test machine; production boot composition holds the
    // resource directly. Registration narrows it to Read before the write.
    let donor = host.process(handles: 4)
    let donorMemory = host.memory(bytes: 4096, in: donor)
    var bootMemoryKoid = UInt64(0)
    var bootMemoryHeader: UnsafePointer<ObjectHeader>?
    var donorCalls = host.context(donor, thread: 1)
    donorCalls.withWriter { table, retirement in
      switch table.reader.pinWithinEpoch(
        donorMemory.name, kind: TarwinKind.memory, need: TarwinRights.read)
      {
      case .found(let grant):
        bootMemoryKoid = grant.header.pointee.koid
        bootMemoryHeader = grant.header
        grant.drop { retirement.retire($0) }
      default:
        XCTFail("donor memory object was not installed")
      }
    }
    guard let memoryHeader = bootMemoryHeader, bootMemoryKoid != 0,
      fixture.objectDirectory.pointee.register(memoryHeader, rights: TarwinRights.read)
    else { return XCTFail("boot memory object was not registered") }

    var recording = RecordingEarlyBootMachine(inner: fixture.machine(for: host))
    let providerName = Array("tessera.provider".utf8)
    let consumerName = Array("tessera.consumer".utf8)
    let consumerEntries = [
      BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 0),
      BootWiringEntry(tag: 4097, kind: .kernelObject, operand: 7),
    ]
    let processKoids = [provider.pointee.koid, consumer.pointee.koid]
    let jobs = [provider.pointee.job, consumer.pointee.job]
    var order = [0, 0]
    var scratchBytes = [UInt8](repeating: 0, count: 256)
    var tagWords = [UInt32](repeating: 0, count: 4)
    var handleWords = [UInt64](repeating: 0, count: 4)

    let outcome = consumerEntries.withUnsafeBufferPointer { consumerEntryBuffer in
      providerName.withUnsafeBytes { providerNameBytes in
        consumerName.withUnsafeBytes { consumerNameBytes in
          let emptyEntries = UnsafeBufferPointer<BootWiringEntry>(start: nil, count: 0)
          let wiringValues = [
            BootWiringService(name: providerNameBytes, entries: emptyEntries),
            BootWiringService(name: consumerNameBytes, entries: consumerEntryBuffer),
          ]
          return wiringValues.withUnsafeBufferPointer { wiring in
            order.withUnsafeMutableBufferPointer { orderBuffer in
              scratchBytes.withUnsafeMutableBytes { scratch in
                tagWords.withUnsafeMutableBufferPointer { tags in
                  handleWords.withUnsafeMutableBufferPointer { handles in
                    BootChain.run(
                      wiring: wiring, registry: &fixture.registry.pointee, machine: &recording,
                      process: { processKoids[$0] },
                      identity: {
                        StartupIdentity(
                          flags: 1, app: UInt64(100 + $0), process: processKoids[$0], job: jobs[$0])!
                      },
                      objects: { $0 == 7 ? bootMemoryKoid : nil }, order: orderBuffer,
                      scratch: scratch, tags: tags, handles: handles)
                  }
                }
              }
            }
          }
        }
      }
    }

    XCTAssertEqual(outcome, .ready(2))
    XCTAssertEqual(recording.released.count, 1)
    XCTAssertEqual(fixture.staging.pointee.count, 0)
    XCTAssertEqual(host.channels.pointee.channelCount, 2)
    guard let providerPeer = recording.released.first else { return XCTFail("no endpoint released") }

    func handleCount(of process: UnsafeMutablePointer<ProcessCallState>) -> Int {
      var calls = host.context(process, thread: 1)
      return calls.withWriter { table, _ in table.count }
    }
    XCTAssertEqual(handleCount(of: provider), 1)
    XCTAssertEqual(handleCount(of: consumer), 1)
    guard let providerBootstrap = fixture.processes.pointee.bootstrap(of: provider.pointee.koid),
      let consumerBootstrap = fixture.processes.pointee.bootstrap(of: consumer.pointee.koid)
    else { return XCTFail("bootstrap first-frame evidence was not recorded") }
    XCTAssertNotEqual(providerBootstrap.endpoint, consumerBootstrap.endpoint)
    XCTAssertNotEqual(providerBootstrap.endpoint, providerPeer)
    XCTAssertEqual(host.channels.pointee.end(koid: providerBootstrap.endpoint)! & 1, 1)
    XCTAssertEqual(host.channels.pointee.end(koid: consumerBootstrap.endpoint)! & 1, 1)
    XCTAssertEqual(host.channels.pointee.end(koid: providerPeer)! & 1, 0)

    let machineForValidation = Host.Machine(host: host, threadSlot: 1, cpuSlot: 1, objectWait: false)
    XCTAssertTrue(
      providerBootstrap.validateInitial(
        of: provider, space: UnsafePointer(host.space), machine: machineForValidation))
    XCTAssertTrue(
      consumerBootstrap.validateInitial(
        of: consumer, space: UnsafePointer(host.space), machine: machineForValidation))
    XCTAssertTrue(
      fixture.processes.pointee.validateInitials(
        space: UnsafePointer(host.space), machine: machineForValidation))

    let consumerRegistration = consumerName.withUnsafeBytes {
      fixture.registry.pointee.lookup(name: $0)
    }
    let providerRegistration = providerName.withUnsafeBytes {
      fixture.registry.pointee.lookup(name: $0)
    }
    XCTAssertEqual(providerRegistration?.process, provider.pointee.koid)
    XCTAssertEqual(providerRegistration?.endpoint, 0)
    XCTAssertEqual(consumerRegistration?.process, consumer.pointee.koid)
    XCTAssertEqual(consumerRegistration?.endpoint, 0)
    XCTAssertEqual(fixture.registry.pointee.closedEndpointCount, 1)
    XCTAssertEqual(recording.closedEndpoints.count, 1)
    guard let consumerPeer = recording.closedEndpoints.first else {
      return XCTFail("consumer endpoint was not terminally closed")
    }
    XCTAssertNotEqual(consumerPeer, providerPeer)
    XCTAssertNotEqual(consumerBootstrap.endpoint, consumerPeer)
    XCTAssertEqual(host.channels.pointee.end(koid: consumerPeer)! & 1, 0)

    func receiveStartup(
      process: UnsafeMutablePointer<ProcessCallState>, endpoint: UInt64
    ) -> (status: ChannelStatus, size: ChannelSize, bytes: [UInt8], names: [UInt64]) {
      guard let endEntry = host.channels.pointee.end(koid: endpoint)
      else { return (.invalidHandle, ChannelSize(), [], []) }
      let child = host.channels.pointee.ends(of: endEntry >> 1).b
      var byteStorage = [UInt8](repeating: 0, count: 256)
      var nameStorage = [UInt64](repeating: 0, count: 4)
      var size = ChannelSize()
      let machine = Host.Machine(host: host, threadSlot: 1, cpuSlot: 1, objectWait: false)
      let status: ChannelStatus = byteStorage.withUnsafeMutableBytes { bytes in
        nameStorage.withUnsafeMutableBufferPointer { names in
          process.pointee.withTable(space: UnsafePointer(host.space), machine: machine) { table, _ in
            guard let answer = host.channels.pointee.withPair(child, { pair in
              pair.receive(
                at: .b, into: bytes, names: names, table: &table, size: &size, notify: { _ in })
            }) else { return ChannelStatus.invalidHandle }
            return answer
          }
        }
      }
      return (
        status, size, Array(byteStorage.prefix(size.bytes)), Array(nameStorage.prefix(size.handles))
      )
    }

    // Settle the deliberate peer-end destruction before reading. The startup
    // message is already queued for the child end and must drain exactly like
    // any other message whose sender closed after writing it.
    var terminalTransfers = ChannelWriteNoPageTransfers()
    let terminalSettled = host.channels.pointee.settle(
      limit: 1, cpu: 0, transfers: &terminalTransfers,
      retire: { _ in XCTFail("closing an empty incoming boot direction retired an object") },
      notify: { _ in })
    XCTAssertEqual(terminalSettled, 1)

    let consumerMessage = receiveStartup(process: consumer, endpoint: consumerBootstrap.endpoint)
    XCTAssertEqual(consumerMessage.status, .ok)
    XCTAssertEqual(consumerMessage.size.bytes, 64)
    XCTAssertEqual(consumerMessage.size.handles, 2)
    var consumerStartupEntries = [StartupEntry](repeating: StartupEntry(), count: 2)
    let consumerIdentity = consumerMessage.bytes.withUnsafeBytes { bytes in
      consumerMessage.names.withUnsafeBufferPointer { names in
        consumerStartupEntries.withUnsafeMutableBufferPointer { output in
          StartupIdentity.decode(bytes, received: names, into: output)
        }
      }
    }
    XCTAssertEqual(consumerIdentity?.process, consumer.pointee.koid)
    XCTAssertEqual(consumerIdentity?.job, consumer.pointee.job)
    XCTAssertEqual(consumerStartupEntries[0].tag, 4096)
    XCTAssertEqual(consumerStartupEntries[0].name, consumerMessage.names[0])
    XCTAssertEqual(consumerStartupEntries[1].tag, 4097)
    XCTAssertEqual(consumerStartupEntries[1].name, consumerMessage.names[1])

    var moved = (koid: UInt64(0), rights: UInt64(0))
    var movedMemory = (koid: UInt64(0), rights: UInt64(0))
    var calls = host.context(consumer, thread: 1)
    calls.withWriter { table, retirement in
      switch table.reader.pinWithinEpoch(
        consumerStartupEntries[0].name, kind: TarwinKind.channel,
        need: KernelChannelSpace.initialRights)
      {
      case .found(let grant):
        moved = (grant.header.pointee.koid, grant.rights)
        grant.drop { retirement.retire($0) }
      default:
        XCTFail("consumer startup handle does not name a full-rights channel end")
      }
      switch table.reader.pinWithinEpoch(
        consumerStartupEntries[1].name, kind: TarwinKind.memory, need: TarwinRights.read)
      {
      case .found(let grant):
        movedMemory = (grant.header.pointee.koid, grant.rights)
        grant.drop { retirement.retire($0) }
      default:
        XCTFail("consumer startup handle does not name the read-only memory object")
      }
    }
    XCTAssertEqual(moved.koid, providerPeer)
    XCTAssertEqual(moved.rights, KernelChannelSpace.initialRights)
    XCTAssertEqual(movedMemory.koid, bootMemoryKoid)
    XCTAssertEqual(movedMemory.rights, TarwinRights.read)
    XCTAssertEqual(handleCount(of: consumer), 3)
    XCTAssertFalse(
      consumerBootstrap.validateInitial(
        of: consumer, space: UnsafePointer(host.space), machine: machineForValidation),
      "first-frame proof must end before startup handles enter the live table")
    XCTAssertFalse(
      fixture.processes.pointee.validateInitials(
        space: UnsafePointer(host.space), machine: machineForValidation),
      "the all-process first-frame proof must fail when any service has consumed startup handles")

    let providerMessage = receiveStartup(process: provider, endpoint: providerPeer)
    XCTAssertEqual(providerMessage.status, .ok)
    XCTAssertEqual(providerMessage.size.bytes, 48)
    XCTAssertEqual(providerMessage.size.handles, 0)
    var providerStartupEntries = [StartupEntry]()
    let providerIdentity = providerMessage.bytes.withUnsafeBytes { bytes in
      providerMessage.names.withUnsafeBufferPointer { names in
        providerStartupEntries.withUnsafeMutableBufferPointer { output in
          StartupIdentity.decode(bytes, received: names, into: output)
        }
      }
    }
    XCTAssertEqual(providerIdentity?.process, provider.pointee.koid)
    XCTAssertEqual(providerIdentity?.job, provider.pointee.job)
    XCTAssertEqual(handleCount(of: provider), 1)
    XCTAssertEqual(fixture.objectDirectory.pointee.count, 1)
    XCTAssertNil(fixture.objectDirectory.pointee.lookup(consumerPeer))
    XCTAssertNotNil(fixture.objectDirectory.pointee.lookup(bootMemoryKoid))
    XCTAssertNil(fixture.objectDirectory.pointee.lookup(providerPeer))
  }

  /// A channel-pool exhaustion is exact per service: the provider of this
  /// wiring can start in the one available channel slot, the consumer cannot,
  /// and the driver stops at the consumer rather than reporting a boot-wide
  /// capacity error after partially writing it.
  func testBootChainReportsChannelExhaustionAtTheExactService() {
    let fixture = EarlyBootKernelFixture()
    defer { fixture.destroy() }
    let host = Host(channels: 1, messages: 2, queueBytes: 256)
    let provider = host.process(handles: 4)
    let consumer = host.process(handles: 4)
    XCTAssertTrue(fixture.processes.pointee.bind(process: provider.pointee.koid, state: provider))
    XCTAssertTrue(fixture.processes.pointee.bind(process: consumer.pointee.koid, state: consumer))
    var machine = fixture.machine(for: host)

    let providerName = Array("tessera.provider".utf8)
    let consumerName = Array("tessera.consumer".utf8)
    let consumerEntries = [BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 0)]
    let processKoids = [provider.pointee.koid, consumer.pointee.koid]
    let jobs = [provider.pointee.job, consumer.pointee.job]
    var order = [0, 0]
    var scratchBytes = [UInt8](repeating: 0, count: 256)
    var tagWords = [UInt32](repeating: 0, count: 4)
    var handleWords = [UInt64](repeating: 0, count: 4)

    let outcome = consumerEntries.withUnsafeBufferPointer { entries in
      providerName.withUnsafeBytes { providerBytes in
        consumerName.withUnsafeBytes { consumerBytes in
          let empty = UnsafeBufferPointer<BootWiringEntry>(start: nil, count: 0)
          let services = [
            BootWiringService(name: providerBytes, entries: empty),
            BootWiringService(name: consumerBytes, entries: entries),
          ]
          return services.withUnsafeBufferPointer { wiring in
            order.withUnsafeMutableBufferPointer { orderBuffer in
              scratchBytes.withUnsafeMutableBytes { scratch in
                tagWords.withUnsafeMutableBufferPointer { tags in
                  handleWords.withUnsafeMutableBufferPointer { handles in
                    BootChain.run(
                      wiring: wiring, registry: &fixture.registry.pointee, machine: &machine,
                      process: { processKoids[$0] },
                      identity: {
                        StartupIdentity(
                          flags: 1, app: 0, process: processKoids[$0], job: jobs[$0])!
                      },
                      objects: { _ in nil }, order: orderBuffer, scratch: scratch,
                      tags: tags, handles: handles)
                  }
                }
              }
            }
          }
        }
      }
    }

    XCTAssertEqual(outcome, .failed(.service(1, .noSpace)))
    XCTAssertEqual(fixture.registry.pointee.count, 1)
  }
}
