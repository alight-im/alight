import TarwinArchAarch64
import TarwinKernelRandom
import TarwinObject
import TarwinProcessKeys
import TarwinRandomCore
import XCTest

private func signerTestPrimitive(
  _ keys: UnsafePointer<UInt64>, _ target: UInt64, _ modifier: UInt64
) -> UInt64 {
  return (UInt64(UInt(bitPattern: keys)) ^ target ^ modifier) | 1
}

private func signerTestEpoch(
  _ state: UnsafeRawPointer, _ tag: UnsafeMutablePointer<UInt64>,
  _ low: UnsafeMutablePointer<UInt64>, _ high: UnsafeMutablePointer<UInt64>
) -> UInt8 {
  let wire = state.assumingMemoryBound(to: ArmProcessEpochWire.self).pointee
  tag.pointee = wire.tag
  low.pointee = wire.low
  high.pointee = wire.high
  return 1
}

private func armTestLaunch(_ thread: inout ThreadExecution) {
  let launch = ThreadLaunch(
    entry: 0x0000_0001_0000_1000, argument: 0,
    stackBase: 0x0000_7000_0000_0000, stackSize: 128 * 1024,
    threadControlBlock: 0x0000_7000_0020_0000)!
  precondition(thread.armLaunch(launch))
}

private func withChild(
  _ ids: borrowing KoidSource, _ tree: borrowing JobTree, _ root: UInt64,
  _ body: (inout ProcessExecution) -> Void
) {
  let h = ObjectHeader(
    source: ids, ownerJob: tree.root.id, kind: TarwinKind.process, maximumRights: 0)!
  var slots = [ThreadSlot(), ThreadSlot()]
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  defer {
    cells.deinitialize()
    cells.deallocate()
  }
  withUnsafePointer(to: h) { header in
    slots.withUnsafeMutableBufferPointer { storage in
      var child = ProcessExecution(
        header: header, job: tree.root, tree: tree, slots: storage, cells: cells, salt: 2,
        initialMap: root)!
      body(&child)
    }
  }
}

final class ProcessKeyTests: XCTestCase {
  func testRestoredVMCannotReviveAnIssuedBank() {
    let issued = RandomEpoch.virtualMachine(low: 4, high: 9)
    let invalid: [RandomEpoch?] = [
      nil, .physical, .virtualMachine(low: 0, high: 0), .fixedDebugQEMU(low: 4, high: 9),
      .virtualMachine(low: 5, high: 9), .virtualMachine(low: 4, high: 10),
    ]
    for observed in invalid {
      for retireBeforeStart in [true, false] {
        let ids = KoidSource()
        let job = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
        var nodes = [JobNode()]
        var members = [JobMember()]
        let limits = JobLimits(
          processes: 1, threadsPerProcess: 2, handlesPerProcess: 4, footprint: 4096, cpuShare: 1,
          maxQos: 1, jetsamBand: 1, ioRank: 1, entitlements: 0, denials: 0, killOnClose: false)
        nodes.withUnsafeMutableBufferPointer { jobs in
          members.withUnsafeMutableBufferPointer { slots in
            let tree = JobTree(jobs: jobs, members: slots, root: job, limits: limits)!
            let root: UInt64 = 0x4000
            withChild(ids, tree, root) { child in
              var storage = [UInt64](repeating: 0, count: 10)
              storage.withUnsafeMutableBufferPointer { bank in
                [UInt8](0..<96).withUnsafeBytes { seed in
                  let sample = UnsafeRawBufferPointer(rebasing: seed[64...])
                  var rng = KernelRandom(
                    policy: .debugQEMU, bootSeed: .init(rebasing: seed[..<64]), hardware: sample,
                    source: .emulatedTPM, generation: issued)!
                  guard
                    let keys = ArmProcessKeys(
                      child: &child, root: root, tree: tree, storage: bank, random: &rng,
                      generation: issued)
                  else { return XCTFail() }
                  var borrows = 0
                  func sign(_ epoch: RandomEpoch?) -> UInt64? {
                    keys.withImportIA(child: child, root: root, tree: tree, current: { epoch }) {
                      _ in
                      borrows += 1
                      return 1
                    }
                  }
                  XCTAssertEqual(sign(issued), 1)
                  if retireBeforeStart {
                    XCTAssertNil(sign(observed))
                    XCTAssertNil(sign(issued))
                  }
                  let header = ObjectHeader(
                    source: ids, ownerJob: job.koid, kind: TarwinKind.thread, maximumRights: 0)!
                  withUnsafePointer(to: header) { h in
                    var t = ThreadExecution(header: h, process: child.member, job: tree.root)!
                    armTestLaunch(&t)
                    withUnsafeMutablePointer(to: &t) { th in
                      XCTAssertEqual(
                        child.join(th, qos: 0, realtimeEntitled: false, tree: tree), .added)
                      XCTAssertTrue(child.start(h.pointee.koid, tree: tree))
                      func install(_ epoch: RandomEpoch?) -> Bool {
                        keys.withThreadKeys(
                          child: child, thread: th.pointee, root: root,
                          tree: tree, current: { epoch }
                        ) { _ in
                          borrows += 1
                          return true
                        }
                      }
                      XCTAssertEqual(install(issued), !retireBeforeStart)
                      XCTAssertFalse(install(observed))
                      XCTAssertTrue(
                        rng.reseed(hardware: sample, source: .emulatedTPM, generation: issued))
                      XCTAssertFalse(install(issued))
                    }
                  }
                  XCTAssertEqual(borrows, retireBeforeStart ? 1 : 2)
                }
                XCTAssertTrue(bank.allSatisfy { $0 == 0 })
              }
            }
          }
        }
      }
    }
  }

  func testOwnerGatesFreshnessAndErase() {
    let ids = KoidSource()
    let j = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
    var nodes = [JobNode()]
    var members = [JobMember(), JobMember()]
    let limits = JobLimits(
      processes: 2, threadsPerProcess: 2, handlesPerProcess: 4, footprint: 4096, cpuShare: 1,
      maxQos: 1, jetsamBand: 1, ioRank: 1, entitlements: 0, denials: 0, killOnClose: false)
    let bank = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 10)
    let other = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 10)
    bank.initialize(repeating: 0)
    other.initialize(repeating: 0)
    defer {
      bank.deinitialize()
      bank.deallocate()
      other.deinitialize()
      other.deallocate()
    }
    nodes.withUnsafeMutableBufferPointer { jobs in
      members.withUnsafeMutableBufferPointer { slots in
        let tree = JobTree(jobs: jobs, members: slots, root: j, limits: limits)!
        let root: UInt64 = 0x4000
        withChild(ids, tree, root) { child in
          withChild(ids, tree, root) { sibling in
            [UInt8](0..<96).withUnsafeBytes { seed in
              let sample = UnsafeRawBufferPointer(rebasing: seed[64...])
              var rng = KernelRandom(
                policy: .certified, bootSeed: .init(rebasing: seed[..<64]), hardware: sample,
                source: .physicalHardware, generation: .physical)!
              func issue(
                _ p: inout ProcessExecution, root r: UInt64,
                _ b: UnsafeMutableBufferPointer<UInt64>,
                _ epoch: RandomEpoch? = .physical
              ) -> ArmProcessKeys? {
                ArmProcessKeys(
                  child: &p, root: r, tree: tree, storage: b, random: &rng, generation: epoch)
              }
              XCTAssertTrue(issue(&child, root: root + 1, bank) == nil)
              XCTAssertTrue(
                issue(&child, root: root, .init(start: bank.baseAddress, count: 9)) == nil)
              XCTAssertTrue(issue(&child, root: root, bank, nil) == nil)
              XCTAssertTrue(bank.allSatisfy { $0 == 0 })
              XCTAssertTrue(
                rng.reseed(hardware: sample, source: .physicalHardware, generation: .physical))
              guard let keys = issue(&child, root: root, bank) else { return XCTFail() }
              let budget = rng.remainingBlocks
              XCTAssertTrue(issue(&child, root: root, other) == nil)
              XCTAssertEqual(rng.remainingBlocks, budget)
              guard let peer = issue(&sibling, root: root, other) else { return XCTFail() }
              XCTAssertTrue(
                (0..<5).allSatisfy {
                  bank[2 * $0] != other[2 * $0] || bank[2 * $0 + 1] != other[2 * $0 + 1]
                })
              XCTAssertNil(
                keys.withImportIA(child: sibling, root: root, tree: tree, current: { .physical }) {
                  _ in
                  XCTFail()
                  return 1
                })
              XCTAssertNil(
                keys.withImportIA(child: child, root: root + 1, tree: tree, current: { .physical })
                { _ in
                  XCTFail()
                  return 1
                })
              XCTAssertEqual(
                keys.withImportIA(child: child, root: root, tree: tree, current: { .physical }) {
                  $0.count == 2 && $0.baseAddress == UnsafePointer(bank.baseAddress) ? 7 : nil
                }, 7)
              XCTAssertNil(
                keys.withImportIA(child: child, root: root, tree: tree, current: { .physical }) {
                  _ in nil
                })
              XCTAssertTrue(tree.setFrozen(true, job: tree.root))
              XCTAssertNil(
                keys.withImportIA(child: child, root: root, tree: tree, current: { .physical }) {
                  _ in
                  XCTFail()
                  return 1
                })
              XCTAssertTrue(tree.setFrozen(false, job: tree.root))
              peer.retire()
              XCTAssertNil(
                peer.withImportIA(child: sibling, root: root, tree: tree, current: { .physical }) {
                  _ in
                  XCTFail("retired bank borrowed")
                  return 1
                })
              peer.erase()
              XCTAssertTrue(other.allSatisfy { $0 == 0 })
              XCTAssertTrue(issue(&sibling, root: root, other) == nil)
              let th = ObjectHeader(
                source: ids, ownerJob: j.koid, kind: TarwinKind.thread, maximumRights: 0)!
              withUnsafePointer(to: th) { h in
                var t = ThreadExecution(header: h, process: child.member, job: tree.root)!
                armTestLaunch(&t)
                withUnsafeMutablePointer(to: &t) { thread in
                  func canInstall() -> Bool {
                    keys.withThreadKeys(
                      child: child, thread: thread.pointee, root: root, tree: tree,
                      current: { .physical }
                    ) {
                      $0.count == 10 && $0.baseAddress == UnsafePointer(bank.baseAddress)
                    }
                  }
                  XCTAssertFalse(canInstall())
                  XCTAssertEqual(
                    child.join(thread, qos: 0, realtimeEntitled: false, tree: tree), .added)
                  XCTAssertFalse(canInstall())
                  XCTAssertTrue(child.start(th.koid, tree: tree))
                  XCTAssertTrue(canInstall())
                  XCTAssertNil(
                    keys.withImportIA(child: child, root: root, tree: tree, current: { .physical })
                    { _ in
                      XCTFail()
                      return 1
                    })
                  XCTAssertTrue(child.setSuspended(true))
                  XCTAssertFalse(canInstall())
                  XCTAssertTrue(child.setSuspended(false))
                  XCTAssertTrue(child.requestExit(.init(.exited, code: 0), tree: tree) { _ in })
                  XCTAssertFalse(canInstall())
                  XCTAssertTrue(
                    child.stopped(th.koid, code: 0, tree: tree, notify: { _ in }, retire: { _ in }))
                }
              }
            }
            // Implicit destruction also scrubs the full bank.
            XCTAssertTrue(bank.allSatisfy { $0 == 0 })
          }
        }
      }
    }
  }

  func testUserFrameBindingPublishesOnlyTheLiveBankAddress() {
    let ids = KoidSource()
    let job = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
    var nodes = [JobNode()]
    var members = [JobMember()]
    let limits = JobLimits(
      processes: 1, threadsPerProcess: 2, handlesPerProcess: 4, footprint: 4096, cpuShare: 1,
      maxQos: 1, jetsamBand: 1, ioRank: 1, entitlements: 0, denials: 0, killOnClose: false)
    nodes.withUnsafeMutableBufferPointer { jobs in
      members.withUnsafeMutableBufferPointer { slots in
        let tree = JobTree(jobs: jobs, members: slots, root: job, limits: limits)!
        let root: UInt64 = 0x4000
        withChild(ids, tree, root) { child in
          var storage = [UInt64](repeating: 0, count: 10)
          storage.withUnsafeMutableBufferPointer { bank in
            [UInt8](0..<96).withUnsafeBytes { seed in
              let sample = UnsafeRawBufferPointer(rebasing: seed[64...])
              var rng = KernelRandom(
                policy: .certified, bootSeed: .init(rebasing: seed[..<64]), hardware: sample,
                source: .physicalHardware, generation: .physical)!
              guard
                let keys = ArmProcessKeys(
                  child: &child, root: root, tree: tree, storage: bank, random: &rng,
                  generation: .physical)
              else { return XCTFail() }
              let threadHeader = ObjectHeader(
                source: ids, ownerJob: job.koid, kind: TarwinKind.thread, maximumRights: 0)!
              withUnsafePointer(to: threadHeader) { header in
                var execution = ThreadExecution(
                  header: header, process: child.member, job: tree.root)!
                armTestLaunch(&execution)
                withUnsafeMutablePointer(to: &execution) { thread in
                  XCTAssertEqual(
                    child.join(thread, qos: 0, realtimeEntitled: false, tree: tree), .added)
                  XCTAssertTrue(child.start(threadHeader.koid, tree: tree))
                  let frame = UnsafeMutableRawBufferPointer.allocate(
                    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
                  defer { frame.deallocate() }
                  for index in frame.indices { frame[index] = 0 }

                  XCTAssertFalse(
                    keys.bindUserFrame(
                      child: child, thread: thread.pointee, root: root + 1, tree: tree,
                      current: { .physical }, frame: frame))
                  XCTAssertTrue(frame.allSatisfy { $0 == 0 })
                  let short = UnsafeMutableRawBufferPointer(
                    start: frame.baseAddress, count: ArmTrapLayout.size - 1)
                  XCTAssertFalse(
                    keys.bindUserFrame(
                      child: child, thread: thread.pointee, root: root, tree: tree,
                      current: { .physical }, frame: short))
                  let underaligned = UnsafeMutableRawBufferPointer(
                    start: frame.baseAddress.map { $0 + 8 }, count: ArmTrapLayout.size)
                  XCTAssertFalse(
                    keys.bindUserFrame(
                      child: child, thread: thread.pointee, root: root, tree: tree,
                      current: { .physical }, frame: underaligned))
                  XCTAssertTrue(frame.allSatisfy { $0 == 0 })

                  XCTAssertTrue(
                    keys.bindUserFrame(
                      child: child, thread: thread.pointee, root: root, tree: tree,
                      current: { .physical }, frame: frame))
                  let frameBase = frame.baseAddress!
                  XCTAssertEqual(
                    frameBase.load(fromByteOffset: ArmTrapLayout.userPACKeyBank, as: UInt64.self),
                    UInt64(UInt(bitPattern: bank.baseAddress!)))
                  for offset in 0..<ArmTrapLayout.allocationSize
                  where !(ArmTrapLayout.userPACKeyBank..<(ArmTrapLayout.userPACKeyBank + 8))
                    .contains(offset) {
                    XCTAssertEqual(frame[offset], 0)
                  }

                  for index in frame.indices { frame[index] = 0 }
                  XCTAssertFalse(
                    keys.bindUserFrame(
                      child: child, thread: thread.pointee, root: root, tree: tree,
                      current: { nil }, frame: frame))
                  XCTAssertFalse(
                    keys.bindUserFrame(
                      child: child, thread: thread.pointee, root: root, tree: tree,
                      current: { .physical }, frame: frame))
                  XCTAssertTrue(frame.allSatisfy { $0 == 0 })
                }
              }
            }
          }
        }
      }
    }
  }

  func testProcessKeySignerUsesOnlyTheOwningLiveBank() {
    let ids = KoidSource()
    let job = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
    var nodes = [JobNode()]
    var members = [JobMember()]
    let limits = JobLimits(
      processes: 1, threadsPerProcess: 2, handlesPerProcess: 4, footprint: 4096, cpuShare: 1,
      maxQos: 1, jetsamBand: 1, ioRank: 1, entitlements: 0, denials: 0, killOnClose: false)
    nodes.withUnsafeMutableBufferPointer { jobs in
      members.withUnsafeMutableBufferPointer { slots in
        let tree = JobTree(jobs: jobs, members: slots, root: job, limits: limits)!
        let root: UInt64 = 0x4000
        withUnsafePointer(to: tree) { treePointer in
          withChild(ids, tree, root) { child in
            var storage = [UInt64](repeating: 0, count: 10)
            storage.withUnsafeMutableBufferPointer { bank in
              [UInt8](0..<96).withUnsafeBytes { seed in
                let sample = UnsafeRawBufferPointer(rebasing: seed[64...])
                var rng = KernelRandom(
                  policy: .certified, bootSeed: .init(rebasing: seed[..<64]), hardware: sample,
                  source: .physicalHardware, generation: .physical)!
                guard
                  let keys = ArmProcessKeys(
                    child: &child, root: root, tree: tree, storage: bank, random: &rng,
                    generation: .physical)
                else { return XCTFail() }
                withUnsafePointer(to: child) { childPointer in
                  withUnsafePointer(to: keys) { keysPointer in
                    var wire = ArmProcessEpochWire(tag: 1)
                    withUnsafeMutablePointer(to: &wire) { wirePointer in
                      var signerContext = ArmProcessSignerContext(
                        keys: UnsafeRawPointer(keysPointer),
                        child: UnsafeRawPointer(childPointer),
                        tree: UnsafeRawPointer(treePointer), root: root,
                        epochState: UnsafeRawPointer(wirePointer),
                        epochReader: signerTestEpoch,
                        signPrimitive: signerTestPrimitive)
                      var wrongRootContext = ArmProcessSignerContext(
                        keys: UnsafeRawPointer(keysPointer),
                        child: UnsafeRawPointer(childPointer),
                        tree: UnsafeRawPointer(treePointer), root: root + 1,
                        epochState: UnsafeRawPointer(wirePointer),
                        epochReader: signerTestEpoch,
                        signPrimitive: signerTestPrimitive)
                      withUnsafePointer(to: &wrongRootContext) { wrongRootPointer in
                        var wrongRootSigner = ArmProcessKeySigner(context: wrongRootPointer)
                        XCTAssertNil(wrongRootSigner.sign(target: 0x1_0000_1000, modifier: 0x2200))
                      }
                      withUnsafePointer(to: &signerContext) { contextPointer in
                        var signer = ArmProcessKeySigner(context: contextPointer)
                        let target: UInt64 = 0x1_0000_1000
                        let modifier: UInt64 = 0x2200
                        XCTAssertEqual(
                          signer.sign(target: target, modifier: modifier),
                          (UInt64(UInt(bitPattern: bank.baseAddress!)) ^ target ^ modifier) | 1)
                        // Relocation signing is per record and must not grow
                        // superlinearly with the number of records in one
                        // image. Measure the best batch so a shared-machine
                        // interruption is not the result; the gate is far
                        // above the constant-time borrow plus primitive call
                        // and far below any scan or allocation per record.
                        var best = UInt64.max
                        var failed = 0
                        for _ in 0..<3 {
                          let start = DispatchTime.now().uptimeNanoseconds
                          for i in 0..<2048 {
                            if signer.sign(target: target + UInt64(i * 8), modifier: modifier) == nil {
                              failed += 1
                            }
                          }
                          best = min(best, DispatchTime.now().uptimeNanoseconds - start)
                        }
                        XCTAssertEqual(failed, 0)
                        XCTAssertLessThan(best, 100_000_000, "2048 process-key signatures")
                        XCTAssertNil(signer.sign(target: 0, modifier: modifier))
                        wirePointer.pointee.tag = 0
                        XCTAssertNil(signer.sign(target: target, modifier: modifier))
                        wirePointer.pointee.tag = 1
                        // A mismatched machine epoch is restore evidence: it retires
                        // the bank rather than letting a later matching answer reuse it.
                        XCTAssertNil(signer.sign(target: target, modifier: modifier))
                        keys.retire()
                        XCTAssertNil(signer.sign(target: target, modifier: modifier))
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }

}
