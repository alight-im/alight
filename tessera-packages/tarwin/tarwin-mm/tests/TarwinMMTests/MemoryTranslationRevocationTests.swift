import TarwinSync
import Testing
@testable import TarwinMM

private final class RevocationFixture {
  let count: Int
  let states: UnsafeMutablePointer<TranslationShootdownCpuState>
  let references: UnsafeMutableBufferPointer<TranslationShootdownCpuReference>
  let coordinatorPointer = UnsafeMutablePointer<TranslationShootdown>.allocate(capacity: 1)

  init?(_ count: Int) {
    self.count = count
    states = UnsafeMutablePointer<TranslationShootdownCpuState>.allocate(capacity: count)
    references = UnsafeMutableBufferPointer<TranslationShootdownCpuReference>.allocate(capacity: count)
    for cpu in 0..<count {
      states.advanced(by: cpu).initialize(to: TranslationShootdownCpuState())
      references.baseAddress!.advanced(by: cpu).initialize(
        to: TranslationShootdownCpuReference(UnsafePointer(states.advanced(by: cpu))))
    }
    guard let coordinator = TranslationShootdown(cpus: UnsafeBufferPointer(references)) else {
      return nil
    }
    coordinatorPointer.initialize(to: consume coordinator)
  }

  var revocation: MemoryTranslationRevocation {
    MemoryTranslationRevocation(coordinator: UnsafePointer(coordinatorPointer), contextID: 9)
  }

  func acknowledge(_ cpu: Int, ticket: UInt64) -> Bool {
    states.advanced(by: cpu).pointee.acknowledge(ticket)
  }

  func deallocate() {
    coordinatorPointer.deinitialize(count: 1)
    coordinatorPointer.deallocate()
    for cpu in 0..<count {
      references.baseAddress!.advanced(by: cpu).deinitialize(count: 1)
      states.advanced(by: cpu).deinitialize(count: 1)
    }
    references.deallocate()
    states.deallocate()
  }
}

@Test func memoryRevocationTargetsOnlyResidentContextAndCompletesAfterAcknowledgments() {
  guard let fixture = RevocationFixture(4) else {
    Issue.record("fixture")
    return
  }
  defer { fixture.deallocate() }
  let revocation = fixture.revocation
  var local: [(base: UInt64, size: UInt64, ticket: UInt64)] = []
  var ipis: [(cpu: Int, base: UInt64, size: UInt64, ticket: UInt64)] = []
  var broadcasts = 0
  let result = revocation.beginPages(
    base: 0x20_0000, size: 0x4000, pageSize: 0x1000,
    initiatingCpu: 1, broadcastAvailable: false,
    residentContext: { cpu in cpu == 1 || cpu == 3 ? 9 : 4 },
    broadcastInvalidate: { _, _, _ in
      broadcasts += 1
      return true
    },
    localInvalidate: { base, size, ticket in
      local.append((base, size, ticket))
      return true
    },
    sendIpi: { cpu, base, size, ticket in
      ipis.append((cpu, base, size, ticket))
      return true
    })
  guard case .pending(let ticket) = result else {
    Issue.record("start \(result)")
    return
  }
  #expect(local.count == 1 && local[0].base == 0x20_0000 && local[0].size == 0x4000)
  #expect(ipis.count == 1 && ipis[0].cpu == 3 && ipis[0].base == 0x20_0000)
  #expect(broadcasts == 0)
  #expect(revocation.completion() == .pending(ticket))
  #expect(fixture.acknowledge(3, ticket: ticket))
  #expect(revocation.completion() == .complete(ticket))
}

@Test func memoryRevocationRejectsMisalignedExtentsBeforePublishingTargets() {
  guard let fixture = RevocationFixture(2) else {
    Issue.record("fixture")
    return
  }
  defer { fixture.deallocate() }
  var operations = 0
  let result = fixture.revocation.beginPages(
    base: 0x1001, size: 0x1000, pageSize: 0x1000,
    initiatingCpu: 0, broadcastAvailable: true,
    residentContext: { _ in 9 },
    broadcastInvalidate: { _, _, _ in operations += 1; return true },
    localInvalidate: { _, _, _ in operations += 1; return true },
    sendIpi: { _, _, _, _ in operations += 1; return true })
  #expect(result == .invalid)
  #expect(operations == 0)
}

@Test func memoryContextRevocationUsesBroadcastOnlyForRemoteResidency() {
  guard let fixture = RevocationFixture(3) else {
    Issue.record("fixture")
    return
  }
  defer { fixture.deallocate() }
  var broadcast: [(base: UInt64, size: UInt64, ticket: UInt64)] = []
  var ipis = 0
  let result = fixture.revocation.beginContext(
    initiatingCpu: 0, broadcastAvailable: true,
    residentContext: { cpu in cpu == 0 || cpu == 2 ? 9 : nil },
    broadcastInvalidate: { base, size, ticket in
      broadcast.append((base, size, ticket))
      return true
    },
    localInvalidate: { _, _, _ in false },
    sendIpi: { _, _, _, _ in ipis += 1; return true })
  guard case .complete(let ticket) = result else {
    Issue.record("start \(result)")
    return
  }
  #expect(broadcast.count == 1 && broadcast[0].ticket == ticket)
  #expect(broadcast[0].base == 0 && broadcast[0].size == 0)
  #expect(ipis == 0)
}
