import HostedConformance
import XCTest

// The suites' behavior against the production kernel packages: the object
// population matches the sealed vocabulary, handle lifetime holds, and the
// scheduling behaviors the machine observed are the ones section 12
// requires. A failure here is evidence against the kernel package, not the
// harness — which is exactly what the conformance exists to report.
final class SuiteExecutionTests: XCTestCase {
  private func run(_ key: String) -> HostedCaseResult {
    guard let kase = allHostedCases().first(where: { $0.key == key }) else {
      XCTFail("no case \(key) in the registry")
      fatalError()
    }
    return HostedRunner().run(kase)
  }

  func testObjectPopulationMatchesTheSealedVocabulary() {
    let result = run("objects.types-rights-signals")
    // The rows exist whatever the outcome; the outcome must be pass because
    // TarwinObject implements the object model of sections 3 and 4.
    XCTAssertEqual(
      result.outcome.status, .pass,
      "object population wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0.hasPrefix("object-type\t17\treserved-rejected") })
    XCTAssertTrue(
      result.outcome.rows.contains { $0.hasPrefix("object-right\t0\tenforced") })
    XCTAssertTrue(
      result.outcome.rows.contains { $0.hasPrefix("object-signal\t24\tobserved") })
  }

  func testHandleLifetimeHolds() {
    let result = run("objects.handle-lifetime")
    XCTAssertEqual(
      result.outcome.status, .pass, "handle lifetime wrong: \(result.outcome.summary)")
  }

  func testRingSemanticsHold() {
    let result = run("ipc.ring")
    XCTAssertEqual(
      result.outcome.status, .pass, "ring semantics wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "object-ipc-behavior\tring-semantics\tcompleted-passed"
      })
  }

  func testPortCompletionSemanticsHold() {
    let result = run("ipc.port")
    XCTAssertEqual(
      result.outcome.status, .pass, "port semantics wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "object-ipc-behavior\tport-semantics\tcompleted-passed"
      })
  }

  func testCPULimitHolds() {
    let result = run("limits.cpus")
    XCTAssertEqual(
      result.outcome.status, .pass, "CPU limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tcpus\tcompleted-passed" })
  }

  func testPhysicalMemoryLimitHolds() {
    let result = run("limits.physical-memory")
    XCTAssertEqual(
      result.outcome.status, .pass, "physical memory limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "limit-behavior\tphysical-memory\tcompleted-passed"
      })
  }

  func testNumaNodeLimitHolds() {
    let result = run("limits.numa-nodes")
    XCTAssertEqual(
      result.outcome.status, .pass, "NUMA node limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tnuma-nodes\tcompleted-passed" })
    XCTAssertTrue(
      result.outcome.rows.contains { $0.hasPrefix("machine-processors\t") })
  }

  func testProcessLimitHolds() {
    let result = run("limits.processes")
    XCTAssertEqual(
      result.outcome.status, .pass, "process limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tprocesses\tcompleted-passed" })
  }

  func testThreadDefaultLimitHolds() {
    let result = run("limits.threads-default")
    XCTAssertEqual(
      result.outcome.status, .pass, "default thread limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "limit-behavior\tthreads-default\tcompleted-passed"
      })
  }

  func testThreadPolicyLimitHolds() {
    let result = run("limits.threads-policy")
    XCTAssertEqual(
      result.outcome.status, .pass, "policy thread limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "limit-behavior\tthreads-policy\tcompleted-passed"
      })
  }

  func testRingEntryLimitHolds() {
    let result = run("limits.ring-range-and-power-of-two")
    XCTAssertEqual(
      result.outcome.status, .pass, "ring entry limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "limit-behavior\tring-range-and-power-of-two\tcompleted-passed"
      })
  }

  func testChannelByteLimitHolds() {
    let result = run("limits.channel-bytes")
    XCTAssertEqual(
      result.outcome.status, .pass, "channel byte limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tchannel-bytes\tcompleted-passed" })
  }

  func testChannelHandleLimitHolds() {
    let result = run("limits.channel-handles")
    XCTAssertEqual(
      result.outcome.status, .pass, "channel handle limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tchannel-handles\tcompleted-passed" })
  }

  func testHandleDefaultLimitHolds() {
    let result = run("limits.handles-default")
    XCTAssertEqual(
      result.outcome.status, .pass, "default handle limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\thandles-default\tcompleted-passed" })
  }

  func testHandlePolicyLimitHolds() {
    let result = run("limits.handles-policy")
    XCTAssertEqual(
      result.outcome.status, .pass, "policy handle limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\thandles-policy\tcompleted-passed" })
  }

  func testChannelQueueDefaultLimitHolds() {
    let result = run("limits.queue-default")
    XCTAssertEqual(
      result.outcome.status, .pass, "default queue limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tqueue-default\tcompleted-passed" })
  }

  func testChannelQueueOptionLimitHolds() {
    let result = run("limits.queue-option")
    XCTAssertEqual(
      result.outcome.status, .pass, "queue option limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tqueue-option\tcompleted-passed" })
  }

  func testPortPacketLimitHolds() {
    let result = run("limits.port-packets")
    XCTAssertEqual(
      result.outcome.status, .pass, "port packet limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tport-packets\tcompleted-passed" })
  }

  func testTimerLimitHolds() {
    let result = run("limits.timers")
    XCTAssertEqual(
      result.outcome.status, .pass, "timer limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\ttimers\tcompleted-passed" })
  }

  func testMemoryObjectBytesLimitHolds() {
    let result = run("limits.memory-object-bytes")
    XCTAssertEqual(
      result.outcome.status, .pass, "memory object byte limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "limit-behavior\tmemory-object-bytes\tcompleted-passed"
      })
  }

  func testMappingsLimitHolds() {
    let result = run("limits.mappings")
    XCTAssertEqual(
      result.outcome.status, .pass, "mappings limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tmappings\tcompleted-passed" })
  }

  func testVirtualMachineLimitHolds() {
    let result = run("limits.virtual-machines")
    XCTAssertEqual(
      result.outcome.status, .pass, "virtual machine limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "limit-behavior\tvirtual-machines\tcompleted-passed"
      })
  }

  func testVirtualCPULimitHolds() {
    let result = run("limits.vcpus")
    XCTAssertEqual(
      result.outcome.status, .pass, "virtual cpu limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "limit-behavior\tvcpus\tcompleted-passed" })
  }

  func testProbeInstructionsLimitHolds() {
    let result = run("limits.probe-instructions")
    XCTAssertEqual(
      result.outcome.status, .pass, "probe instruction limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "limit-behavior\tprobe-instructions\tcompleted-passed"
      })
  }

  func testProbeMapEntriesLimitHolds() {
    let result = run("limits.probe-map-entries")
    XCTAssertEqual(
      result.outcome.status, .pass, "probe map entries limit wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "limit-behavior\tprobe-map-entries\tcompleted-passed"
      })
  }

  func testProbeVerifierPositiveHolds() {
    let result = run("probes.verifier-positive")
    XCTAssertEqual(
      result.outcome.status, .pass, "probe verifier positive wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "probe-behavior\tverifier-positive-cases\tcompleted-passed"
      })
  }

  func testProbeVerifierNegativeHolds() {
    let result = run("probes.verifier-negative")
    XCTAssertEqual(
      result.outcome.status, .pass, "probe verifier negative wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "probe-behavior\tverifier-negative-cases\tcompleted-passed"
      })
  }

  func testProbeHookSemanticsHold() {
    let result = run("probes.hooks")
    XCTAssertEqual(
      result.outcome.status, .pass, "probe hook semantics wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "probe-behavior\thook-semantics\tcompleted-passed"
      })
  }

  func testMeasuredFirmwareHolds() {
    let result = run("security.measured-firmware")
    XCTAssertEqual(
      result.outcome.status, .pass, "measured firmware wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "security-behavior\tmeasured-firmware\tcompleted-passed"
      })
  }

  func testSystemCallDispatchSemanticsHold() {
    let result = run("hosted.syscall.dispatch-origin-arguments")
    XCTAssertEqual(
      result.outcome.status, .pass, "system-call dispatch wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("system-calls\tvalid-register-call-observer-pairing\tcompleted-passed")
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("system-calls\tx64-user-argument-tail\tcompleted-passed")
      })
  }

  func testUserCopyFaultIsolationHolds() {
    let result = run("hosted.syscall.user-copy-fault-isolation")
    XCTAssertEqual(
      result.outcome.status, .pass, "user copies wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("system-calls\trange-preflight-and-input-zeroing\tcompleted-passed")
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0.hasPrefix("system-calls\tprovider-composed-tail-copy\tcompleted-passed")
      })
  }

  func testChannelMessageSemanticsHold() {
    let result = run("ipc.channel")
    XCTAssertEqual(
      result.outcome.status, .pass, "channel messages wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "object-ipc-behavior\tchannel-semantics\tcompleted-passed"
      })
  }

  func testChannelCompletionCancellationAndPeerDeathHold() {
    let result = run("ipc.cancel")
    XCTAssertEqual(
      result.outcome.status, .pass,
      "channel completion ownership wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "object-ipc-behavior\tcancellation\tcompleted-passed"
      })
  }

  func testChannelPeerDeathHolds() {
    let result = run("ipc.peer-death")
    XCTAssertEqual(
      result.outcome.status, .pass,
      "channel peer-death ownership wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "object-ipc-behavior\tpeer-death\tcompleted-passed"
      })
  }

  func testSynchronousCallSemanticsHold() {
    let result = run("ipc.call")
    XCTAssertEqual(
      result.outcome.status, .pass, "synchronous calls wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "object-ipc-behavior\tsynchronous-call-semantics\tcompleted-passed"
      })
  }

  func testSchedulingPrecedenceHolds() {
    let result = run("sched.precedence-starvation")
    XCTAssertEqual(
      result.outcome.status, .pass, "precedence wrong: \(result.outcome.summary)")
  }

  func testSchedulingKernelFloatingPointHolds() {
    let result = run("sched.kernel-floating-point")
    XCTAssertEqual(
      result.outcome.status, .pass, "kernel floating point wrong: \(result.outcome.summary)")
  }

  func testSchedulingLazyExtendedVectorHolds() {
    let result = run("sched.lazy-extended-vector")
    XCTAssertEqual(
      result.outcome.status, .pass, "lazy extended vector wrong: \(result.outcome.summary)")
  }

  func testSchedulingFairnessHolds() {
    let result = run("sched.fairness")
    XCTAssertEqual(
      result.outcome.status, .pass, "fairness wrong: \(result.outcome.summary)")
  }

  func testDeadlineAdmissionHolds() {
    let result = run("sched.deadline-admission-budget")
    XCTAssertEqual(
      result.outcome.status, .pass, "deadline admission wrong: \(result.outcome.summary)")
  }

  func testInheritanceDonationHolds() {
    let result = run("sched.inheritance-donation")
    XCTAssertEqual(
      result.outcome.status, .pass, "donation wrong: \(result.outcome.summary)")
  }

  func testWorkIntervalHolds() {
    let result = run("sched.work-interval")
    XCTAssertEqual(
      result.outcome.status, .pass, "work interval wrong: \(result.outcome.summary)")
  }

  func testHeterogeneousPlacementHolds() {
    let result = run("sched.heterogeneous-placement")
    XCTAssertEqual(
      result.outcome.status, .pass, "placement wrong: \(result.outcome.summary)")
  }

  func testPreemptionCriticalSectionHolds() {
    let result = run("sched.preemption-critical-section")
    XCTAssertEqual(
      result.outcome.status, .pass, "preemption budget wrong: \(result.outcome.summary)")
  }

  func testAllocatorTypeIsolationHolds() {
    let result = run("allocator.type-isolation")
    XCTAssertEqual(
      result.outcome.status, .pass, "type isolation wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "allocator-behavior\ttype-isolation\tcompleted-passed"
      })
  }

  func testAllocatorZeroTagQuarantineHolds() {
    let result = run("allocator.zero-tag-quarantine")
    XCTAssertEqual(
      result.outcome.status, .pass, "zero/tag/quarantine wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "allocator-behavior\tzero-tag-quarantine\tcompleted-passed"
      })
  }

  func testAllocatorFailureHolds() {
    let result = run("allocator.failure")
    XCTAssertEqual(
      result.outcome.status, .pass, "allocator failure behavior wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "allocator-behavior\tfailure\tcompleted-passed"
      })
  }

  func testLoaderRelocationsHold() {
    let result = run("loader.relocations")
    XCTAssertEqual(
      result.outcome.status, .pass, "loader relocations wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "loader-relocation\trelative\tnonempty-relr-decoded-image-base-added"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "loader-relocation\tauthenticated-relative\tnonempty-type-tag-validated-image-base-added-storage-signed"
      })
  }

  func testLoaderImageIntegrityHolds() {
    let result = run("loader.image-integrity")
    XCTAssertEqual(
      result.outcome.status, .pass, "loader image integrity wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "loader-behavior\timage-integrity\tcompleted-passed"
      })
  }

  func testLoaderPageIntegrityHolds() {
    let result = run("loader.page-integrity")
    XCTAssertEqual(
      result.outcome.status, .pass, "loader page integrity wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "loader-behavior\tpage-integrity\tcompleted-passed"
      })
  }

  func testLoaderExpiryRevocationHolds() {
    let result = run("loader.expiry-revocation")
    XCTAssertEqual(
      result.outcome.status, .pass, "loader expiry/revocation wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "loader-behavior\texpiry-revocation\tcompleted-passed"
      })
  }

  func testLoaderTrainTargetHolds() {
    let result = run("loader.train-target")
    XCTAssertEqual(
      result.outcome.status, .pass, "loader train/target wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "loader-behavior\ttrain-target\tcompleted-passed"
      })
  }

  func testLoaderTrustStateHolds() {
    let result = run("loader.trust-state")
    XCTAssertEqual(
      result.outcome.status, .pass, "loader trust state wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "loader-behavior\ttrust-state\tcompleted-passed"
      })
  }

  func testMemoryCopyOnWriteHolds() {
    let result = run("memory.cow")
    XCTAssertEqual(
      result.outcome.status, .pass, "memory copy-on-write wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "memory-behavior\tcopy-on-write\tcompleted-passed" })
  }

  func testMemoryFileMappingsHold() {
    let result = run("memory.file")
    XCTAssertEqual(
      result.outcome.status, .pass, "file mappings wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "memory-behavior\tfile-mappings\tcompleted-passed" })
  }

  func testMemoryCompressionSwapHolds() {
    let result = run("memory.compression-swap")
    XCTAssertEqual(
      result.outcome.status, .pass, "memory compression/swap wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "memory-behavior\tcompression-swap\tcompleted-passed" })
  }

  func testMemoryPurgeableJetsamHolds() {
    let result = run("memory.purge-jetsam")
    XCTAssertEqual(
      result.outcome.status, .pass, "purgeable/jetsam wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "memory-behavior\tpurge-jetsam\tcompleted-passed" })
  }

  func testMemoryLargePagesHold() {
    let result = run("memory.large-pages")
    XCTAssertEqual(
      result.outcome.status, .pass, "large pages wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "memory-behavior\tlarge-pages\tcompleted-passed" })
  }

  func testMemoryTaggingPreservationHolds() {
    let result = run("memory.tags")
    XCTAssertEqual(
      result.outcome.status, .pass, "memory tags wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "memory-behavior\ttags\tcompleted-passed"
      })
  }

  func testMemorySharedVirtualAddressingHolds() {
    let result = run("memory.sva")
    XCTAssertEqual(
      result.outcome.status, .pass, "shared virtual addressing wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "memory-behavior\tshared-virtual-addressing\tcompleted-passed"
      })
  }

  func testClockPageHolds() {
    let result = run("time.clock-page")
    XCTAssertEqual(result.outcome.status, .pass, "clock page wrong: \(result.outcome.summary)")
  }

  func testTimerDeadlinesHold() {
    let result = run("time.timer-deadlines")
    XCTAssertEqual(result.outcome.status, .pass, "timers wrong: \(result.outcome.summary)")
  }

  func testSecurityControlFlowHolds() {
    let result = run("security.control-flow")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\treturn-oriented-and-jump-oriented-attacks\tcompleted-passed"
      }, "control-flow acceptance wrong: \(result.outcome.summary)")
  }

  func testSecurityShadowStackHolds() {
    let result = run("security.shadow-stack")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tshadow-stack-violation\tcompleted-passed"
      }, "shadow-stack acceptance wrong: \(result.outcome.summary)")
  }

  func testSecurityReturnControlFlowHolds() {
    let result = run("security.return-control-flow")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\treturn-control-flow-enforcement\tcompleted-passed"
      }, "return-control-flow acceptance wrong: \(result.outcome.summary)")
  }

  func testSecurityIndirectControlFlowHolds() {
    let result = run("security.indirect-control-flow")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tindirect-control-flow-enforcement\tcompleted-passed"
      }, "indirect-control-flow acceptance wrong: \(result.outcome.summary)")
  }

  func testSecurityCodePointerIntegrityHolds() {
    let result = run("security.code-pointer-integrity")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tcode-pointer-substitution\tcompleted-passed"
      }, "code-pointer integrity acceptance wrong: \(result.outcome.summary)")
  }

  func testSecuritySpeculationAdmissionHolds() {
    let result = run("security.speculation-cpu-model")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tspeculative-execution-per-cpu-model\tcompleted-passed"
      }, "speculation admission wrong: \(result.outcome.summary)")
  }

  func testSecurityCapabilityOnlyAdmissionHolds() {
    let result = run("security.capability-only")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tcapability-only\tcompleted-passed"
      }, "capability-only admission wrong: \(result.outcome.summary)")
  }

  func testSecurityCPUAdmissionHolds() {
    let result = run("security.cpu-admission")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tcpu-admission\tcompleted-passed"
      }, "CPU admission wrong: \(result.outcome.summary)")
  }

  func testSecurityGatedWriterHolds() {
    let result = run("security.gated-writer")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tpage-table-tampering-through-gated-writer\tcompleted-passed"
      }, "gated writer wrong: \(result.outcome.summary)")
  }

  func testSecurityKeyIsolationHolds() {
    let result = run("security.key-isolation")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tkey-isolation\tcompleted-passed"
      }, "key isolation wrong: \(result.outcome.summary)")
  }

  func testSecurityAttestationChallengeHolds() {
    let result = run("security.attestation-challenge")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tattestation-challenge\tcompleted-passed"
      }, "attestation challenge wrong: \(result.outcome.summary)")
  }

  func testSecurityUserMemoryHolds() {
    let result = run("security.user-memory")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tuser-memory-access-from-kernel\tcompleted-passed"
      }, "production user-memory copy-gate behavior wrong: \(result.outcome.summary)")
  }

  func testHostedSecurityUserMemoryHolds() {
    let result = run("hosted.security.user-memory")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tuser-memory-access-from-kernel\tcompleted-passed"
      }, "user-memory mechanism wrong: \(result.outcome.summary)")
  }

  func testHostedSecurityControlFlowHolds() {
    let result = run("hosted.security.control-flow")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\treturn-oriented-and-jump-oriented-attacks\tcompleted-passed"
      }, "control-flow mechanism wrong: \(result.outcome.summary)")
  }

  func testHostedSecurityShadowStackHolds() {
    let result = run("hosted.security.shadow-stack")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tshadow-stack-violation\tcompleted-passed"
      }, "shadow-stack mechanism wrong: \(result.outcome.summary)")
  }

  func testHostedSecuritySpeculationHolds() {
    let result = run("hosted.security.speculation")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tspeculative-execution-per-cpu-model\tcompleted-passed"
      }, "speculation mechanism wrong: \(result.outcome.summary)")
  }

  func testHostedBootEntropyCompositionHolds() {
    let result = run("hosted.security.boot-entropy")
    XCTAssertTrue(
      result.outcome.status == .pass && result.outcome.rows.contains {
        $0 == "security-behavior\tboot-entropy-transfer\tcompleted-passed"
      }, "boot entropy composition wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-entropy\tpartial-fill-refused\tcompleted-passed"
      })
  }

  func testConnectedStandbyCyclesHold() {
    let result = run("power.connected-standby")
    XCTAssertEqual(
      result.outcome.status, .pass, "connected standby wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "power-behavior\tconnected-standby\tcompleted-passed"
      })
  }

  func testWakeSourcesHold() {
    let result = run("power.wake")
    XCTAssertEqual(result.outcome.status, .pass, "wake sources wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "power-behavior\twake-sources\tcompleted-passed" })
  }

  func testThermalPolicyHolds() {
    let result = run("power.thermal")
    XCTAssertEqual(result.outcome.status, .pass, "thermal policy wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "power-behavior\tthermal-policy\tcompleted-passed" })
  }

  func testDmaIsolationHolds() {
    let result = run("device.dma-isolation")
    XCTAssertEqual(result.outcome.status, .pass, "DMA isolation wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "device-behavior\tdma-isolation\tcompleted-passed"
      })
  }

  func testInterruptDeliveryHolds() {
    let result = run("device.interrupts")
    XCTAssertEqual(
      result.outcome.status, .pass, "interrupt delivery wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "device-behavior\tinterrupt-delivery\tcompleted-passed"
      })
  }

  func testGpuMemoryChargingHolds() {
    let result = run("gpu.memory-charging")
    XCTAssertEqual(
      result.outcome.status, .pass, "GPU memory charging wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "gpu-behavior\tmemory-charging-and-aliasing\tcompleted-passed"
      })
  }

  func testHypervisorAccessHolds() {
    let result = run("hv.access")
    XCTAssertEqual(
      result.outcome.status, .pass, "hypervisor access wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains { $0 == "hypervisor-behavior\taccess\tcompleted-passed" })
  }

  func testHypervisorCreatorThreadHolds() {
    let result = run("hv.creator-thread")
    XCTAssertEqual(
      result.outcome.status, .pass, "creator-thread rule wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tcreator-thread\tcompleted-passed"
      })
  }

  func testHypervisorMapProtectUnmapHolds() {
    let result = run("hv.map-protect-unmap")
    XCTAssertEqual(
      result.outcome.status, .pass, "guest mapping lifecycle wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tmap-protect-unmap\tcompleted-passed"
      })
  }

  func testHypervisorCancelRunningHolds() {
    let result = run("hv.cancel-running")
    XCTAssertEqual(
      result.outcome.status, .pass, "running-guest cancellation wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tcancel-running\tcompleted-passed"
      })
  }

  func testHypervisorDirtyLogHolds() {
    let result = run("hv.dirty-log")
    XCTAssertEqual(
      result.outcome.status, .pass, "dirty-log invalidation wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tdirty-log\tcompleted-passed"
      })
  }

  func testHypervisorIdleInterruptHolds() {
    let result = run("hv.idle-interrupt")
    XCTAssertEqual(
      result.outcome.status, .pass, "idle virtual-CPU blocking wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tidle-interrupt\tcompleted-passed"
      })
  }

  func testHypervisorInterruptInjectionHolds() {
    let result = run("hv.interrupt-injection")
    XCTAssertEqual(
      result.outcome.status, .pass, "virtual-interrupt injection wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tinterrupt-injection\tcompleted-passed"
      })
  }

  func testHypervisorGuestDetectionHolds() {
    let result = run("hv.guest.detect")
    XCTAssertEqual(
      result.outcome.status, .pass, "guest hypervisor detection wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tguest-detect\tcompleted-passed"
      })
  }

  func testHypervisorGuestPvClockHolds() {
    let result = run("hv.guest.pv-clock")
    XCTAssertEqual(
      result.outcome.status, .pass, "guest paravirtual clock wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tguest-pv-clock\tcompleted-passed"
      })
  }

  func testHypervisorGuestStealTimeHolds() {
    let result = run("hv.guest.steal-time")
    XCTAssertEqual(
      result.outcome.status, .pass, "guest steal time wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tguest-steal-time\tcompleted-passed"
      })
  }

  func testHypervisorGuestSpinYieldHolds() {
    let result = run("hv.guest.spin-yield")
    XCTAssertEqual(
      result.outcome.status, .pass, "guest spin and yield wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "hypervisor-behavior\tguest-spin-yield\tcompleted-passed"
      })
  }

  func testBootABFallbackHolds() {
    let result = run("boot.ab-fallback")
    XCTAssertEqual(
      result.outcome.status, .pass, "A/B fallback wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-ab-fallback\tfallback-countdown-and-confirmation\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-ab-fallback\texhaustion-recovery-and-refusal-charge\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-ab-fallback\tpower-loss-write-atomicity\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-ab-fallback\tdamage-rejection\tcompleted-passed"
      })
  }

  func testDeviceRestartUnderLoadHolds() {
    let result = run("device.restart-under-load")
    XCTAssertEqual(
      result.outcome.status, .pass, "driver restart under load wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "device-behavior\trestart-under-load\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "device-restart\tblock-replay-order-and-epoch\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "device-restart\tnetwork-loss-and-resume\tcompleted-passed"
      })
  }

  func testTraceLogFilterRingHolds() {
    let result = run("trace.log-filter-ring")
    XCTAssertEqual(
      result.outcome.status, .pass, "trace log filter and ring wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tdisabled-entry-evaluates-nothing\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tconcurrent-processors-complete-in-order\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tlost-count-exactly-the-refused-writes\tcompleted-passed"
      })
  }

  func testTracePerCPUEventsHold() {
    let result = run("trace.per-cpu-events")
    XCTAssertEqual(
      result.outcome.status, .pass, "trace per-cpu events wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tnine-classes-published-and-decoded\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tinterrupted-emission-counted-lost\tcompleted-passed"
      })
  }

  func testTraceUserRingHolds() {
    let result = run("trace.user-ring")
    XCTAssertEqual(
      result.outcome.status, .pass, "trace user rings wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tfive-operations-published-and-service-decoded\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tper-processor-thread-rings-complete-in-order\tcompleted-passed"
      })
  }

  func testTraceMonotonicOrderingHolds() {
    let result = run("trace.monotonic")
    XCTAssertEqual(
      result.outcome.status, .pass, "trace monotonic ordering wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tper-cpu-publication-order\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tproducer-refuses-older-record\tcompleted-passed"
      })
  }

  func testTraceCountersOwnershipHolds() {
    let result = run("trace.counters-ownership")
    XCTAssertEqual(
      result.outcome.status, .pass, "counter ownership wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tdestruction-releases-active-counter-exactly-once\tcompleted-passed"
      })
  }

  func testTraceCounterCallchainsHold() {
    let result = run("trace.counter-callchains")
    XCTAssertEqual(
      result.outcome.status, .pass, "counter call chains wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tsample-carries-exact-frame-and-shadow-chains\tcompleted-passed"
      })
  }

  func testTracePanicWarmResetHolds() {
    let result = run("trace.panic-warm-reset")
    XCTAssertEqual(
      result.outcome.status, .pass, "panic warm reset wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "panic-warm-reset\tdual-source-collection\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tpanic-warm-reset\tcompleted-passed"
      })
  }

  func testBootRollbackProtectionHolds() {
    let result = run("boot.rollback")
    XCTAssertEqual(
      result.outcome.status, .pass, "rollback protection wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-update-behavior\trollback-protection\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-rollback\tmonotonic-floor-across-reset\tcompleted-passed"
      })
  }

  func testMutexInheritanceHolds() {
    let result = run("sync.mutex-inheritance")
    XCTAssertEqual(
      result.outcome.status, .pass, "mutex inheritance wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "sync-behavior\tfifo-over-precedence\tcompleted-passed"
      })
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "sync-behavior\townership-transferred-at-handoff\tcompleted-passed"
      })
  }

  func testRwLockWriterPreferenceHolds() {
    let result = run("sync.rwlock-writer-preference")
    XCTAssertEqual(
      result.outcome.status, .pass, "reader-writer lock wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "sync-behavior\tdrain-hands-to-writer-alone\tcompleted-passed"
      })
  }

  func testWaitQueueHolds() {
    let result = run("sync.wait-queue")
    XCTAssertEqual(
      result.outcome.status, .pass, "wait queue wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "sync-behavior\tcounted-wake-fifo\tcompleted-passed"
      })
  }

  func testHostedProcessorStartupCompositionHolds() {
    let result = run("hosted.boot.cpu-startup")
    XCTAssertEqual(
      result.outcome.status, .pass, "processor startup wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-behavior\tprocessor-startup-production-chain\tcompleted-passed"
      })
  }

  func testHostedFramebufferConsoleCompositionHolds() {
    let result = run("hosted.boot.framebuffer-console")
    XCTAssertEqual(
      result.outcome.status, .pass, "framebuffer console wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-behavior\tframebuffer-console-production-chain\tcompleted-passed"
      })
  }

  func testHostedIdleEntryCompositionHolds() {
    let result = run("hosted.power.idle-entry")
    XCTAssertEqual(
      result.outcome.status, .pass, "idle entry wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "power-behavior\tidle-entry-production-chain\tcompleted-passed"
      })
  }

  func testHostedFrequencyActuationCompositionHolds() {
    let result = run("hosted.power.frequency-actuation")
    XCTAssertEqual(
      result.outcome.status, .pass, "frequency actuation wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "power-behavior\tfrequency-actuation-production-chain\tcompleted-passed"
      })
  }

  func testHostedNVMeDriverCompositionHolds() {
    let result = run("hosted.devices.nvme-driver")
    XCTAssertEqual(
      result.outcome.status, .pass, "NVMe driver wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "device-behavior\tnvme-production-driver-hosted-machine\tcompleted-passed"
      })
  }

  func testHostedTimeCalibrationCompositionHolds() {
    let result = run("hosted.time.reference-calibration")
    XCTAssertEqual(
      result.outcome.status, .pass, "time calibration wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "time-behavior\treference-calibration-production-chain\tcompleted-passed"
      })
  }

  func testHostedTranslationInvalidationCompositionHolds() {
    let result = run("hosted.memory.translation-invalidation")
    XCTAssertEqual(
      result.outcome.status, .pass, "translation invalidation wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "memory-behavior\ttranslation-invalidation-production-chain\tcompleted-passed"
      })
  }

  func testHostedProtectedMemoryCompositionHolds() {
    let result = run("hosted.security.protected-memory")
    XCTAssertEqual(
      result.outcome.status, .pass, "protected memory wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "security-behavior\tprotected-memory-production-chain\tcompleted-passed"
      })
  }

  func testHostedUserCopyGateCompositionHolds() {
    let result = run("hosted.security.user-copy-gate")
    XCTAssertEqual(
      result.outcome.status, .pass, "user-copy gate wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "security-behavior\tuser-copy-production-gate\tcompleted-passed"
      })
  }

  func testHostedSerialConsoleCompositionHolds() {
    let result = run("hosted.boot.serial-console")
    XCTAssertEqual(
      result.outcome.status, .pass, "serial console wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-behavior\tserial-console-production-chain\tcompleted-passed"
      })
  }

  func testHostedRuntimeServicesCompositionHolds() {
    let result = run("hosted.boot.runtime-services")
    XCTAssertEqual(
      result.outcome.status, .pass, "runtime services wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "boot-behavior\truntime-services-production-chain\tcompleted-passed"
      })
  }

  func testHostedSharedVirtualAddressingCompositionHolds() {
    let result = run("hosted.memory.shared-virtual-addressing")
    XCTAssertEqual(
      result.outcome.status, .pass, "shared virtual addressing wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "memory-behavior\tshared-addressing-production-chain\tcompleted-passed"
      })
  }

  func testHostedInterruptControllerCompositionHolds() {
    let result = run("hosted.devices.interrupt-controller")
    XCTAssertEqual(
      result.outcome.status, .pass, "interrupt controller wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "device-behavior\tinterrupt-controller-production-port\tcompleted-passed"
      })
  }

  func testHostedMediatedFirmwareCompositionHolds() {
    let result = run("hosted.devices.mediated-firmware")
    XCTAssertEqual(
      result.outcome.status, .pass, "mediated firmware wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "device-behavior\tmediated-firmware-validation-port\tcompleted-passed"
      })
  }

  func testHostedDoorbellGrantCompositionHolds() {
    let result = run("hosted.devices.doorbell-grants")
    XCTAssertEqual(
      result.outcome.status, .pass, "doorbell grants wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "device-behavior\tdoorbell-grant-validation-port\tcompleted-passed"
      })
  }

  func testHostedPanicPlatformCompositionHolds() {
    let result = run("hosted.trace.panic-platform")
    XCTAssertEqual(
      result.outcome.status, .pass, "panic platform wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tpanic-platform-production-chain\tcompleted-passed"
      })
  }

  func testHostedDebugImageCompositionHolds() {
    let result = run("hosted.trace.debug-image")
    XCTAssertEqual(
      result.outcome.status, .pass, "debug image wrong: \(result.outcome.summary)")
    XCTAssertTrue(
      result.outcome.rows.contains {
        $0 == "trace-behavior\tdebug-image-production-chain\tcompleted-passed"
      })
  }
}
