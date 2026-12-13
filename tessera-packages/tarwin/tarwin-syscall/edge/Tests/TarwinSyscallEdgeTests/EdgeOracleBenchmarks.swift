import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func oracleCPUNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func reportOracleBest(_ name: String, iterations: Int, _ body: () -> Void) {
  var best = UInt64.max
  for _ in 0..<5 {
    let start = oracleCPUNanoseconds()
    body()
    best = min(best, oracleCPUNanoseconds() - start)
  }
  print("TarwinSyscallEdgeBenchmarks.\(name): \(Double(best) / Double(iterations)) ns per operation")
}

/// Scale evidence for the added conformance oracles: each is fixed-size word
/// comparison or one state transition. None scans processes, threads, waiters
/// or call history.
final class EdgeOracleBenchmarks: XCTestCase {
  func testRegisterConformanceBenchmark() {
    let iterations = 200_000
    let before = [UInt64](repeating: 0x70, count: 31)
    var after = before
    after[0] = 1
    after[1] = 2
    after[2] = 3
    after[3] = 4
    let result = CallResult(status: 1, detail: 2, first: 3, second: 4)
    var clean = 0
    reportOracleBest("arm64RegisterConformance", iterations: iterations) {
      for _ in 0..<iterations {
        if arm64RegisterConformanceIssue(before: before, after: after, result: result) == nil {
          clean += 1
        }
      }
    }
    XCTAssertEqual(clean, iterations * 5)
  }

  func testRestartDecisionBenchmark() {
    let iterations = 500_000
    var parked = 0
    reportOracleBest("restartableEventDecision", iterations: iterations) {
      for index in 0..<iterations {
        let effect = restartableBlockingEventEffect(
          primitive: index & 1 == 0 ? .objectWait : .threadSleep,
          event: index & 2 == 0 ? .spuriousSchedulerWake : .deadline,
          parkEnd: .pending, conditionSatisfied: index & 4 == 0,
          deadline: 1_000, now: UInt64(index % 512))
        if effect == .remainParked { parked += 1 }
      }
    }
    XCTAssertGreaterThan(parked, 0)
  }

  func testProcessThreadEdgeBenchmark() {
    let iterations = 500_000
    var live = 0
    var oracle = ProcessTerminationOracle()
    reportOracleBest("processThreadEdges", iterations: iterations) {
      for index in 0..<iterations {
        if case .threadCount(let count) = applyProcessThreadCount(
          index & 1, event: index & 2 == 0 ? .created : .exited)
        {
          live += count
        }
        _ = oracle.claim(index & 1 == 0 ? .jetsam : .manageKill)
        if index % 1024 == 1023 { oracle = ProcessTerminationOracle() }
      }
    }
    XCTAssertGreaterThan(live, 0)
  }
}

extension EdgeOracleBenchmarks {
  func testLaunchJobEdgeBenchmark() {
    let iterations = 300_000
    var accepted = 0
    var optionsRecord = [UInt8](repeating: 0, count: 64)
    optionsRecord[1] = 0x10
    optionsRecord[8] = 1
    optionsRecord[16] = 1
    var policyRecord = [UInt8](repeating: 0, count: 64)
    policyRecord[0] = 1
    reportOracleBest("launchJobWireValidation", iterations: iterations) {
      for index in 0..<iterations {
        optionsRecord.withUnsafeBytes { raw in
          if let options = LaunchOptionsFacts(wire: raw),
            assessLaunchOptions(options, userRange: 0x1000..<0x8000) == .valid
          {
            accepted += 1
          }
        }
        policyRecord.withUnsafeBytes { raw in
          if let policy = JobPolicyFacts(wire: raw), assessJobPolicy(policy) == .valid {
            accepted += 1
          }
        }
        _ = parentMaySupplyStartupTag(UInt32(index % 8192))
      }
    }
    XCTAssertEqual(accepted, iterations * 10)
  }

  func testVectorStateEdgeBenchmark() {
    let iterations = 300_000
    let before = (0..<128).map { UInt8(truncatingIfNeeded: $0 &* 41 &+ 7) }
    var clean = 0
    reportOracleBest("vectorStateEdges", iterations: iterations) {
      for index in 0..<iterations {
        let frameClean = before.withUnsafeBytes { old in
          before.withUnsafeBytes { new in
            vectorFramePreservationIssue(before: old, after: new) == nil
          }
        }
        var state = ThreadExtendedVectorState()
        let unit = ExtendedVectorUnit.allCases[index % ExtendedVectorUnit.allCases.count]
        _ = state.use(unit)
        let plan = ThreadVectorSwitchPlan(threadState: state)
        if frameClean && vectorSwitchPlanIssue(expectedThreadState: state, produced: plan) == nil {
          clean += 1
        }
      }
    }
    XCTAssertEqual(clean, iterations * 5)
  }

  func testThreadControlBlockEdgeBenchmark() {
    let iterations = 300_000
    var bytes = [UInt8](repeating: 0, count: 64)
    bytes[0] = 0x00
    bytes[1] = 0x14
    var clean = 0
    reportOracleBest("threadControlBlockEdges", iterations: iterations) {
      for index in 0..<iterations {
        let address: UInt64 = index & 1 == 0 ? 0x1400 : 0x1480
        bytes[0] = UInt8(truncatingIfNeeded: address)
        let facts = bytes.withUnsafeBytes { ThreadControlBlockFacts(wire: $0) }
        let addressAssessment = assessThreadControlBlockAddress(
          address: address, userRange: 0x1000..<0x2000, readable: true, writable: true,
          stack: 0x1800..<0x1c00, guardRegion: 0x1000..<0x1400)
        let contentValid = facts.map {
          assessThreadControlBlockContents($0, address: address) == .valid
        } ?? false
        if addressAssessment == .valid && contentValid &&
          threadPointerSwitchIssue(
            destinationTCB: address, sourceTCB: 0x1000, publishedAfterSwitch: address) == nil
        {
          clean += 1
        }
      }
    }
    XCTAssertEqual(clean, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testSynchronizationTimerWireBenchmark() {
    let iterations = 500_000
    var accepted = 0
    let range: Range<UInt64> = 0x1000..<0x9000
    reportOracleBest("synchronizationTimerWireValidation", iterations: iterations) {
      for index in 0..<iterations {
        let word = UInt64(0x2000 + (index & 0xff) * 8)
        if case .valid = assessSyncWaitWire(
          width: index & 1 == 0 ? .bits32 : .bits64,
          address: word, expected: UInt64(index), deadline: UInt64(index &* 3),
          userRange: range)
        {
          accepted += 1
        }
        if case .valid = assessSyncRequeueWire(
          sourceAddress: word, wakeCountWord: UInt64(index & 3),
          targetAddress: word + 0x1000, moveCountWord: UInt64(index & 1),
          userRange: range)
        {
          accepted += 1
        }
        if case .validPeriodic = assessTimerSetPeriodicWire(
          period: UInt64(index + 1), optionsWord: UInt64(index & 1))
        {
          accepted += 1
        }
        if assessRandomFillWire(outputAddress: word, userRange: range) == .valid {
          accepted += 1
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 20)
  }
}


extension EdgeOracleBenchmarks {
  func testProcessJobCreationWireBenchmark() {
    let iterations = 300_000
    var accepted = 0
    let range: Range<UInt64> = 0x1000..<0x100_0000
    var control = [UInt8](repeating: 0, count: 64)
    control[0] = 0x00
    control[2] = 0x50
    var processOptions = [UInt8](repeating: 0, count: 64)
    processOptions[0] = 1
    processOptions[8] = 2
    processOptions[48] = 1
    processOptions[52] = 3
    var policy = [UInt8](repeating: 0, count: 64)
    policy[0] = 8
    policy[4] = 64
    policy[8] = 128
    policy[24] = 20
    policy[28] = 5
    policy[32] = 7
    reportOracleBest("processJobCreationWireValidation", iterations: iterations) {
      for _ in 0..<iterations {
        control.withUnsafeBytes { copied in
          if case .valid = assessThreadCreateWire(
            entry: 0x3000, argument: 0xabcd, stackBase: 0x40_0000,
            stackSize: 128 * 1024 + 1, threadControlBlock: 0x50_0000,
            controlBlockCopied: copied, userRange: range)
          {
            accepted += 1
          }
        }
        processOptions.withUnsafeBytes { copied in
          if case .valid = assessProcessCreateWire(
            optionsAddress: 0x2001, optionsCopied: copied, userRange: range,
            defaultStackSize: 128 * 1024)
          {
            accepted += 1
          }
        }
        policy.withUnsafeBytes { copied in
          if case .valid = assessJobPolicyOperandWire(
            policyAddress: 0x2008, policyCopied: copied, userRange: range)
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 15)
  }
}


extension EdgeOracleBenchmarks {
  func testLaunchServiceWireBenchmark() {
    let iterations = 400_000
    var accepted = 0
    let range: Range<UInt64> = 0x1000..<0x10000
    var request = [UInt8](
      repeating: 0,
      count: Int(LaunchServiceWireShape.headerByteCount
        + LaunchServiceWireShape.entryByteCount))
    // One entry in the packed flags/count word, with a zero-length name.
    request[0] = 1
    request[8] = 2
    request[16] = 3
    request[28] = 1
    request[128] = 14
    request[136] = 1
    reportOracleBest("launchServiceWireValidation", iterations: iterations) {
      for index in 0..<iterations {
        if case .valid = assessLaunchNextWire(
          outputAddress: 0x2001, capacity: LaunchServiceWireShape.maximumByteCount,
          userRange: range)
        {
          accepted += 1
        }
        if case .validSuccess = assessLaunchCompleteWire(
          id: UInt64(index + 1), statusWord: 0, process: 42, channel: 43)
        {
          accepted += 1
        }
        request.withUnsafeBytes { bytes in
          if case .valid = assessLaunchRequestWire(bytes) {
            accepted += 1
          }
          if case .valid = assessLaunchRequestEntrySequence(bytes) {
            accepted += 1
          }
          if case .valid = assessLaunchRequestPublicationWire(bytes) {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 25)
  }
}


extension EdgeOracleBenchmarks {
  func testStartupIdentityWireBenchmark() {
    let iterations = 400_000
    var accepted = 0
    var payload = [UInt8](repeating: 0, count: 64)
    payload[0] = 0x54
    payload[1] = 0x52
    payload[2] = 0x53
    payload[3] = 0x54
    payload[4] = 1
    payload[8] = 2
    payload[12] = 3
    payload[24] = 42
    payload[32] = 11
    payload[48] = 13
    payload[56] = 16
    payload[60] = 1
    let names: [UInt64] = [440, 660]
    let tags: [UInt32] = [13, 16]
    reportOracleBest("startupIdentityWireValidation", iterations: iterations) {
      for _ in 0..<iterations {
        payload.withUnsafeBytes { bytes in
          names.withUnsafeBufferPointer { received in
            if case .valid = assessStartupIdentityWire(bytes, received: received) {
              accepted += 1
            }
            if case .valid = assessStartupIdentityDecodeWire(
              bytes, received: received, outputCapacity: 2)
            {
              accepted += 1
            }
            if unsafe startupIdentityEntryWire(bytes, received: received, index: 1)
              == StartupIdentityEntryWireFacts(tag: 16, receivedIndex: 1, name: 660)
            {
              accepted += 1
            }
          }
        }
        tags.withUnsafeBufferPointer { table in
          if case .valid = unsafe assessStartupIdentityEncodeWire(table, outputCapacity: 64) {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 20)
  }
}


extension EdgeOracleBenchmarks {
  func testDeviceStreamWireBenchmark() {
    let iterations = 400_000
    var accepted = 0
    let range: Range<UInt64> = 0x1000..<0x10000
    let descriptor: [UInt64] = [1, 7, 4 | (UInt64(4096) << 32), 0, 0, 0, 0, 0, 0, 0, 0, 0]
    let packet: [UInt64] = [99, 128 | (UInt64(3) << 32), 77, 0]
    let names: [UInt64] = [11, 12, 13, 14]
    reportOracleBest("deviceStreamWireValidation", iterations: iterations) {
      for _ in 0..<iterations {
        descriptor.withUnsafeBytes { descriptorBytes in
          names.withUnsafeBufferPointer { buffer in
            if case .valid = assessDeviceStreamDescriptorWire(
              address: 0x2000, copied: descriptorBytes, userRange: range)
            {
              accepted += 1
            }
            if case .valid = assessDeviceStreamCreateWire(
              descriptorAddress: 0x2000, descriptorCopied: descriptorBytes,
              buffersAddress: 0x3000, bufferNamesCopied: buffer, userRange: range)
            {
              accepted += 1
            }
            if case .validAcceptance = assessDeviceStreamConfigureWire(
              statusWord: 0, descriptorAddress: 0x2000,
              descriptorCopied: descriptorBytes, buffersAddress: 0x3000,
              bufferNamesCopied: buffer, userRange: range)
            {
              accepted += 1
            }
          }
        }
        if case .validOutput = assessDeviceStreamNextWire(
          outputAddress: 0x5000, eventWillBeWritten: true, userRange: range)
        {
          accepted += 1
        }
        packet.withUnsafeBytes { packetBytes in
          if case .valid = assessDeviceStreamCompleteWire(
            packetAddress: 0x4000, packetCopied: packetBytes, status: 0,
            userRange: range)
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 25)
  }

  /// Scale evidence for the backing-commitment oracle: the cover walk is one
  /// comparison per stretch and never scans mappings, backing or processes.
  func testMemoryCommitmentWireBenchmark() {
    let iterations = 200_000
    var evidence: [MemoryCommitCoverEvidence] = []
    for _ in 0..<32 {
      evidence.append(
        .covered(writeRight: true, forbidsCommit: false, objectAlive: true, bytesToNextEdge: 4096))
    }
    let rangeLength = UInt64(32 * 4096)
    var accepted = 0
    reportOracleBest("memoryCommitmentWire", iterations: iterations) {
      for _ in 0..<iterations {
        if case .valid = assessMemoryCommitRangeWire(
          base: 4096 * 8, length: rangeLength, machinePageSize: 4096)
        {
          accepted += 1
        }
        if assessMemoryCommitPrevalidation(
          commit: true, rangeLength: rangeLength, evidence: evidence) == .admissible
        {
          accepted += 1
        }
        if assessMemoryBackingWalk(commit: false, revocationProved: true, backingFailure: false)
          == .completed
        {
          accepted += 1
        }
        if assessMemoryLockResultWire(firstWord: 1) == .survived { accepted += 1 }
      }
    }
    XCTAssertEqual(accepted, iterations * 20)
  }
}

extension EdgeOracleBenchmarks {
  func testChannelPortMutableEdgeBenchmark() {
    let iterations = 300_000
    let chain = (0..<16).map { index in
      PortCancelOperationWireEvidence(
        key: UInt64(index & 1), sourceObject: UInt64(100 + index),
        operationIndex: index, serial: UInt64(200 + index),
        attachment: UInt64(300 + index), kind: UInt32(index % 4))
    }
    var accepted = 0
    reportOracleBest("channelPortMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 3 {
        case 0:
          if assessChannelCreateWire(
            objectSupply: .available, freeSlots: 2, secondInstallFails: false).outcome == .created
          {
            accepted += 1
          }
        case 1:
          if case .message = assessChannelPeekWire(
            resolution: .present, kind: .channel, readRightHeld: true,
            queue: .message(bytes: 24, handles: 1)).outcome
          {
            accepted += 1
          }
        default:
          if case .cancellationScheduled = assessPortCancelWire(
            resolution: .present, kind: .port, portKoid: 70, key: 1, bucketChain: chain).outcome
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }

  func testChannelDataPlaneMutableEdgeBenchmark() {
    let iterations = 300_000
    let batch: [ChannelTransferHandleEvidence] = [
      .transferable, .transferable, .transferable, .transferable,
    ]
    var accepted = 0
    reportOracleBest("channelDataPlaneMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 2 {
        case 0:
          if assessChannelWriteDataWire(
            preflight: .present, capture: .captured, locked: .present,
            batch: batch, queue: .writable).outcome == .enqueued
          {
            accepted += 1
          }
        default:
          if case .dequeued = assessChannelReadDataWire(
            preflight: .present, output: .pinned, locked: .present,
            queue: .message(bytes: 128, handles: 4),
            byteCapacity: 65_536, handleCapacity: 64, freeSlots: 8).outcome
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }

  func testPortWaitPostMutableEdgeBenchmark() {
    let iterations = 300_000
    var accepted = 0
    reportOracleBest("portWaitPostMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 2 {
        case 0:
          if case .dequeued = assessPortWaitEdgeWire(
            preflight: .present, output: .pinned, locked: .present,
            pinMatch: .samePort, ring: .ringless, available: 2,
            deadline: .open, enrollment: .enrolled).outcome
          {
            accepted += 1
          }
        default:
          if assessPortPostEdgeWire(
            preflight: .present, capture: .captured, locked: .present,
            capacity: .room).outcome == .posted
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }

  func testChannelCallSubmissionEdgeBenchmark() {
    let iterations = 300_000
    var accepted = 0
    reportOracleBest("channelCallSubmissionEdges", iterations: iterations) {
      for index in 0..<iterations {
        if assessChannelCallSubmissionWire(
          channelPreflight: .present, portPreflight: .present,
          wireValid: true, portLocked: .present, channelLocked: .present,
          header: .valid(transaction: UInt64(index & 0xffff) + 1),
          storage: .reserved, deadline: .open, transaction: .fresh,
          endCapacity: .reserved, completionPair: .paired,
          write: .accepted).outcome == .taken
        {
          accepted += 1
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testFileControlMutableEdgeBenchmark() {
    let iterations = 300_000
    var evidence = FileControlMutableEvidence()
    var accepted = 0
    reportOracleBest("fileControlMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 4 {
        case 0:
          evidence = FileControlMutableEvidence()
          if case .submitted(.completion(.success)) = assessFileControlWire(
            operation: .sync, evidence: evidence).outcome
          {
            accepted += 1
          }
        case 1:
          evidence = FileControlMutableEvidence()
          if case .submitted(.completion(.success)) = assessFileControlWire(
            operation: .clone, evidence: evidence).outcome
          {
            accepted += 1
          }
        case 2:
          evidence = FileControlMutableEvidence(lockStart: .waiting)
          if assessFileControlWire(operation: .lock, evidence: evidence).outcome
            == .submitted(.pendingLock)
          {
            accepted += 1
          }
        default:
          if assessFileUnlockWire(
            preflightFile: .present, operationFile: .present, operationObject: .sameObject,
            unlock: .released(awakenedWaiters: 1)).outcome == .released(awakenedWaiters: 1)
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testFileDataMutableEdgeBenchmark() {
    let iterations = 300_000
    var evidence = FileDataMutableEvidence()
    var accepted = 0
    reportOracleBest("fileDataMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 4 {
        case 0:
          evidence = FileDataMutableEvidence(requestedBytes: 256)
          if assessFileDataWire(operation: .read, evidence: evidence).outcome
            == .submitted(.transferred(256))
          {
            accepted += 1
          }
        case 1:
          evidence = FileDataMutableEvidence(requestedBytes: 256)
          if assessFileDataWire(operation: .write, evidence: evidence).outcome
            == .submitted(.transferred(256))
          {
            accepted += 1
          }
        case 2:
          evidence = FileDataMutableEvidence(route: .serverVolume, requestedBytes: 256)
          if assessFileDataWire(operation: .appendWrite, evidence: evidence).outcome
            == .submitted(.transferred(256))
          {
            accepted += 1
          }
        default:
          evidence = FileDataMutableEvidence(
            route: .serverVolume, requestedBytes: 256,
            transfer: .failed(.init(error: 31, bytesBeforeFailure: 64)))
          if assessFileDataWire(operation: .write, evidence: evidence).outcome
            == .submitted(.transferred(64))
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testMemoryAddressSpaceMutableEdgeBenchmark() {
    let iterations = 300_000
    let fragments = [MemoryRangeFragmentEvidence(size: 4096)]
    let protect = MemoryProtectMutableEvidence(fragments: fragments)
    let queryMapping = MemoryQueryMappingEvidence(
      base: 0x4000, size: 4096, protection: .readWrite, options: 0,
      objectKoid: 11, objectOffset: 0, committedBytes: 4096)
    var accepted = 0
    reportOracleBest("memoryAddressSpaceMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 4 {
        case 0:
          if assessMemoryProtectWire(length: 4096, target: .read, evidence: protect).outcome
            == .changed(revocation: .write)
          {
            accepted += 1
          }
        case 1:
          if assessMemoryUnmapWire(
            revocation: .completed,
            transform: .transformed(removedMappings: 1, reservationSplit: false)).outcome
            == .unmapped(removedMappings: 1, reservationSplit: false)
          {
            accepted += 1
          }
        case 2:
          if assessMemoryReserveWire(
            hint: 0x4000, placement: .fit(base: 0x8000, source: .hint), insertion: .inserted)
            .outcome == .reserved(base: 0x8000, placement: .hint)
          {
            accepted += 1
          }
        default:
          if assessMemoryQueryWire(space: .mapping(queryMapping), copy: .written).outcome
            == .answered(.mapping(queryMapping))
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testMemoryObjectMutableEdgeBenchmark() {
    let iterations = 300_000
    let live = MemoryObjectResolutionEvidence.present(objectAlive: true, rights: 0xffff_ffff)
    let create = MemoryObjectCreateEvidence(mint: .minted(handle: 41))
    let resize = MemoryObjectResizeEvidence(resolution: live)
    let slice = MemoryObjectSliceEvidence(resolution: live, mint: .minted(handle: 42))
    let copy = MemoryObjectCopyEvidence(
      resolution: live,
      chunks: [MemoryObjectCopyChunkEvidence()])
    var accepted = 0
    reportOracleBest("memoryObjectMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 5 {
        case 0:
          if assessMemoryObjectCreateWire(
            contiguous: false, discardable: false, evidence: create).outcome
            == .created(handle: 41)
          {
            accepted += 1
          }
        case 1:
          if assessMemoryObjectResizeWire(shrinks: false, evidence: resize).outcome == .resized {
            accepted += 1
          }
        case 2:
          if assessMemoryObjectSliceWire(copyOnWrite: true, evidence: slice).outcome
            == .sliced(handle: 42, rights: 0x7df, inheritedOptions: 0)
          {
            accepted += 1
          }
        case 3:
          if assessMemoryObjectCopyWire(direction: .write, length: 512, evidence: copy).outcome
            == .copied(byteCount: 512)
          {
            accepted += 1
          }
        default:
          if assessMemoryObjectCopyWire(direction: .read, length: 512, evidence: copy).outcome
            == .copied(byteCount: 512)
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testMemoryMapMutableEdgeBenchmark() {
    let iterations = 300_000
    let sharedFacts = MemoryMapWireFacts(
      protection: .readWrite, fixed: false, privateCopy: false,
      guardBelow: false, guardAbove: false, hugePages: false,
      requiresReadRight: true, requiresWriteRight: true, requiresExecuteRight: false)
    let privateFacts = MemoryMapWireFacts(
      protection: .readWrite, fixed: false, privateCopy: true,
      guardBelow: false, guardAbove: false, hugePages: false,
      requiresReadRight: true, requiresWriteRight: false, requiresExecuteRight: false)
    let rights: UInt64 = 0xffff_ffff
    let memory = MemoryMapMutableEvidence.memory(
      objectAlive: true, rights: rights, behavior: MemoryMapMemoryObjectEvidence())
    let file = MemoryMapMutableEvidence.file(
      rights: rights, behavior: MemoryMapFileEvidence())
    var accepted = 0
    reportOracleBest("memoryMapMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 3 {
        case 0:
          if assessMemoryMapMutableWire(
            facts: sharedFacts, objectOffset: 0, length: 4096, hint: 0x4000,
            machinePageSize: 4096, evidence: memory).outcome
            == .mapped(base: 0x8000, readRight: true, writeRight: true, executeRight: true)
          {
            accepted += 1
          }
        case 1:
          if assessMemoryMapMutableWire(
            facts: privateFacts, objectOffset: 0, length: 4096, hint: 0x4000,
            machinePageSize: 4096, evidence: memory).outcome
            == .mapped(base: 0x8000, readRight: true, writeRight: true, executeRight: true)
          {
            accepted += 1
          }
        default:
          if assessMemoryMapMutableWire(
            facts: sharedFacts, objectOffset: 0, length: 4096, hint: 0x4000,
            machinePageSize: 4096, evidence: file).outcome
            == .mapped(base: 0x8000, readRight: true, writeRight: true, executeRight: true)
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testMemoryCachePolicyMutableEdgeBenchmark() {
    let iterations = 300_000
    let sharedViews = (0..<64).map { _ in MemoryCachePolicySharedViewEvidence() }
    let success = MemoryCachePolicyEvidence(
      currentPolicy: .writeCombining,
      sharedViews: sharedViews,
      separationScan: .completed(sharedCopiesRequired: 2),
      freeOrdinaryPages: 2)
    let unchanged = MemoryCachePolicyEvidence(
      currentPolicy: .uncached,
      ownerFileBacked: true,
      sharedViews: sharedViews)
    let partial = MemoryCachePolicyEvidence(
      currentPolicy: .writeCombining,
      sharedViews: sharedViews,
      separationScan: .completed(sharedCopiesRequired: 2),
      freeOrdinaryPages: 2,
      copyAllocation: .allocationFailed(completedCopies: 1))
    var accepted = 0
    reportOracleBest("memoryCachePolicyMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 3 {
        case 0:
          if assessMemoryCachePolicyWire(policy: .uncached, evidence: success).outcome
            == .applied(policy: .uncached)
          {
            accepted += 1
          }
        case 1:
          if assessMemoryCachePolicyWire(policy: .uncached, evidence: unchanged).outcome
            == .applied(policy: .uncached)
          {
            accepted += 1
          }
        default:
          if assessMemoryCachePolicyWire(policy: .uncached, evidence: partial).damage
            == .separatedCopyOnWriteFrames(1)
          {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testMemoryPurgeMutableEdgeBenchmark() {
    let iterations = 500_000
    let backed = MemoryPurgeEvidence(
      object: .purgeable(backingPresent: true, contentsLost: true))
    let empty = MemoryPurgeEvidence(
      object: .purgeable(backingPresent: false, contentsLost: false))
    var accepted = 0
    reportOracleBest("memoryPurgeMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        if index & 1 == 0 {
          if assessMemoryPurgeWire(direction: .lock, evidence: backed).outcome
            == .locked(contentsSurvived: false)
          {
            accepted += 1
          }
        } else {
          let plan = assessMemoryPurgeWire(direction: .unlock, evidence: empty)
          if plan.outcome == .unlocked && !plan.volatileReclaimListed {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testFileMemoryMutableEdgeBenchmark() {
    let iterations = 300_000
    let transfer = FileMemoryMutableEvidence(requestedBytes: 256)
    let serverAppend = FileMemoryMutableEvidence(
      route: .serverVolume, requestedBytes: 256)
    let info = FileInfoMutableEvidence()
    var accepted = 0
    reportOracleBest("fileMemoryMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 4 {
        case 0:
          if assessFileMemoryWire(operation: .read, evidence: transfer).outcome
            == .submitted(.transferred(256))
          {
            accepted += 1
          }
        case 1:
          if assessFileMemoryWire(operation: .write, evidence: transfer).outcome
            == .submitted(.transferred(256))
          {
            accepted += 1
          }
        case 2:
          if assessFileMemoryWire(operation: .appendWrite, evidence: serverAppend).outcome
            == .submitted(.transferred(256))
          {
            accepted += 1
          }
        default:
          if assessFileInfoMutableWire(evidence: info).outcome == .written {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testFileOpenMutableEdgeBenchmark() {
    let iterations = 200_000
    let immediate = FileOpenMutableEvidence(handleInstallation: .installed(31))
    let truncating = FileOpenMutableEvidence(
      truncate: .truncated, objectCreation: .createdAfterReclaim,
      handleInstallation: .installed(32))
    let server = FileOpenMutableEvidence(
      route: .serverVolume, objectCreation: .createdAfterReclaim,
      handleInstallation: .installed(33))
    var accepted = 0
    reportOracleBest("fileOpenMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 3 {
        case 0:
          let plan = assessFileOpenMutableWire(mode: FileOpenModeWire.read, evidence: immediate)
          if plan.outcome == .submitted(.opened(31)) && plan.constructionReferenceReleased {
            accepted += 1
          }
        case 1:
          let plan = assessFileOpenMutableWire(
            mode: FileOpenModeWire.write | FileOpenModeWire.truncate, evidence: truncating)
          if plan.outcome == .submitted(.opened(32)) && plan.truncationPublished {
            accepted += 1
          }
        default:
          let plan = assessFileOpenMutableWire(
            mode: FileOpenModeWire.write | FileOpenModeWire.sync, evidence: server)
          if plan.outcome == .submitted(.opened(33)) && plan.constructionReferenceReleased {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testNamespaceMutableEdgeBenchmark() {
    let iterations = 200_000
    let lookupPath = Array("shared/library/tessera".utf8)
    let forward = NamespacePathMutableEvidence()
    let capped = NamespacePathMutableEvidence(baseRights: 0x0fff)
    let renameEvidence = NamespacePathMutableEvidence()
    let watchEvidence = NamespaceWatchMutableEvidence(installation: .installed(21))
    var accepted = 0
    reportOracleBest("namespaceMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 4 {
        case 0:
          let plan = assessNamespacePathMutableWire(
            operation: .lookup, requestedRights: UInt64.max, sourcePath: lookupPath,
            evidence: forward)
          if plan.outcome == .forwarded && plan.forwardedRights == 0xffff_ffff {
            accepted += 1
          }
        case 1:
          let plan = assessNamespacePathMutableWire(
            operation: .create, requestedRights: 0xffff, sourcePath: Array("n".utf8),
            evidence: capped)
          if plan.outcome == .forwarded && plan.forwardedRights == 0x0fff {
            accepted += 1
          }
        case 2:
          let plan = assessNamespacePathMutableWire(
            operation: .rename, requestedRights: 0, sourcePath: Array("a".utf8),
            destinationPath: Array("b".utf8), evidence: renameEvidence)
          if plan.outcome == .forwarded {
            accepted += 1
          }
        default:
          let plan = assessNodeWatchMutableWire(evidence: watchEvidence)
          if plan.outcome == .watching(21) && plan.constructionReferenceReleased {
            accepted += 1
          }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testWorkIntervalMutableEdgeBenchmark() {
    let iterations = 200_000
    var accepted = 0
    reportOracleBest("workIntervalMutableEdges", iterations: iterations) {
      for index in 0..<iterations {
        switch index % 4 {
        case 0:
          let plan = assessWorkIntervalCreateEdge(
            creation: .objectCreated, installation: .installed(name: 44))
          if plan.outcome == .created(name: 44) { accepted += 1 }
        case 1:
          let plan = assessWorkIntervalJoinEdge(
            intervalPreflight: .present, thread: .present(koid: 77),
            intervalAdmission: .present, spaceObject: .owned,
            schedulerThread: .available, groupCapacity: .available)
          if plan.outcome == .joined(thread: 77) { accepted += 1 }
        case 2:
          let plan = assessWorkIntervalBeginEdge(
            start: 0, deadline: 250,
            resolution: .present, spaceObject: .owned,
            alreadyActive: false, schedulerNow: 100, completionFloor: 200,
            issuance: .issued(epoch: 9))
          if plan.outcome == .begun(epoch: 9, effectiveStart: 200) { accepted += 1 }
        default:
          let plan = assessWorkIntervalCompleteEdge(
            epoch: 9,
            resolution: .present, spaceObject: .owned,
            activeEpoch: 9, effectiveStart: 30, schedulerNow: 20, completionFloor: 40)
          if plan.outcome == .completed(at: 40) { accepted += 1 }
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 5)
  }
}
