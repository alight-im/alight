import Foundation
import XCTest

@testable import TarwinLoaderMemory
import TarwinLoader
import TarwinMM
import TarwinSecurity

// The compile-service composition of Tarwin.md sections 7.4 and 25.3: one
// memory-manager Code object and one SealedCodeObject are created, filled,
// frozen, measured, device-sealed, mapped and paged in only through the same
// production boundary. These tests use the real memory manager's object and
// address-space tables; the machine implementation supplies only backing
// reads, translation revocation and destruction evidence.

/// Memory-manager storage for the compile-service tests, pinned for the
/// lifetime of the objects it contains.
private final class CompileMemoryWorld {
  static let page = 4096
  let objects: UnsafeMutablePointer<MemoryObjectSpace>
  let space: UnsafeMutablePointer<UserAddressSpace>
  private var releases: [() -> Void] = []

  init(objectSlots: Int = 8, objectPageCapacity: Int = 80, frames: Int = 96, mappings: Int = 16) throws {
    let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: objectSlots)
    records.initialize(repeating: MemoryObjectRecord())
    let entryStorage = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: objectSlots * objectPageCapacity)
    entryStorage.initialize(repeating: MemoryObjectPage())
    let pageSlots = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: frames)
    pageSlots.initialize(repeating: MemoryPageSlot())
    let objectIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    objectIndex.initialize(to: MemoryObjectSpaceIndex())
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: frames * Self.page, alignment: Self.page)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    objects = UnsafeMutablePointer<MemoryObjectSpace>.allocate(capacity: 1)
    guard
      let madeObjects = MemoryObjectSpace(
        objects: records, entries: entryStorage, pages: pageSlots, bytes: bytes,
        index: objectIndex, pageCapacity: objectPageCapacity, pageSize: Self.page)
    else { throw CancellationError() }
    objects.initialize(to: madeObjects)
    releases.append { [objects] in
      objects.deinitialize(count: 1)
      objects.deallocate()
      bytes.deallocate()
      objectIndex.deallocate()
      pageSlots.deallocate()
      entryStorage.deallocate()
      records.deallocate()
    }

    let mappingStorage = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: mappings)
    mappingStorage.initialize(repeating: MappingRecord())
    let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: mappings)
    reservations.initialize(repeating: ReservationRecord())
    let spaceIndex = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    spaceIndex.initialize(to: UserAddressSpaceIndex())
    space = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    guard
      let madeSpace = UserAddressSpace(
        mappings: mappingStorage, reservations: reservations, index: spaceIndex,
        architecture: .x64, userBits: 47)
    else { throw CancellationError() }
    space.initialize(to: madeSpace)
    releases.append { [space] in
      space.deinitialize(count: 1)
      space.deallocate()
      spaceIndex.deallocate()
      reservations.deallocate()
      mappingStorage.deallocate()
    }
  }

  deinit {
    for release in releases.reversed() { release() }
  }
}

/// The test's memory-owner machine. Reads go through the real memory object;
/// failure injection proves that measurement publishes no digest when the
/// owner cannot present every frozen byte.
private final class CompileMachine: CompileServiceCodeMachine {
  let objects: UnsafePointer<MemoryObjectSpace>
  var failReads = false
  var failDeviceKeyCopy = false
  var trustedDevicePublicKey: [UInt8]?
  var spaceOwners: [UInt: UInt64] = [:]
  var spaceTrains: [UInt: TarwinTrainVersion] = [:]
  var signedMask: UInt64 = 0
  var jobCeiling: UInt64 = 0
  let testTrain = TarwinTrainVersion(year: 26, month: 11, week: 1)!
  var chunkLengths: [Int] = []
  var revoked: [(base: UInt64, size: UInt64)] = []
  var destroyed: [MemoryObjectHandle] = []

  init(objects: UnsafePointer<MemoryObjectSpace>) {
    self.objects = objects
  }

  func readFrozenCodeChunk(
    object: MemoryObjectHandle, chunk: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    chunkLengths.append(output.count)
    guard !failReads, chunk <= UInt64(Int.max / 1024) else { return false }
    return objects.pointee.read(object, offset: Int(chunk) * 1024, into: output)
  }

  func revokeTranslations(
    space: UnsafePointer<UserAddressSpace>, base: UInt64, size: UInt64) {
    revoked.append((base: base, size: size))
  }

  func copyLocalDevicePublicKey(into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard !failDeviceKeyCopy, let trustedDevicePublicKey,
      trustedDevicePublicKey.count == output.count
    else { return false }
    return trustedDevicePublicKey.withUnsafeBytes { key in
      output.copyMemory(from: key)
      return true
    }
  }

  func own(space: UnsafeMutablePointer<UserAddressSpace>, process: UInt64) {
    spaceOwners[UInt(bitPattern: space)] = process
  }

  func spaceIsCompileServiceCreator(
    _ space: UnsafePointer<UserAddressSpace>, process: UInt64
  ) -> Bool {
    spaceOwners[UInt(bitPattern: space)] == process
  }

  func setTrain(space: UnsafeMutablePointer<UserAddressSpace>, train: TarwinTrainVersion) {
    spaceTrains[UInt(bitPattern: space)] = train
  }

  func train(in space: UnsafePointer<UserAddressSpace>) -> TarwinTrainVersion? {
    spaceTrains[UInt(bitPattern: space)]
  }

  func effectiveEntitlements(
    in space: UnsafePointer<UserAddressSpace>
  ) -> CompileServiceTargetEntitlements {
    CompileServiceTargetEntitlements(signedMask: signedMask, jobCeiling: jobCeiling)
  }

  func destroyCodeObject(_ object: MemoryObjectHandle) {
    destroyed.append(object)
  }
}

/// A real keyring-held device key, used so sealing is the production hybrid
/// signature verification rather than a test-only always-true callback.
private final class CompileDeviceKeys {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring
  let pair: DeviceSigningKeyPair

  init(seed: UInt8 = 0) throws {
    storage = .allocate(capacity: 8)
    guard var keyring = KernelKeyring(storage: storage) else { throw CancellationError() }
    var byte = seed
    guard
      let pair = keyring.generateDeviceSigningKeys(fill: { output in
        byte &+= 1
        for index in output.indices { output[index] = byte &+ UInt8(truncatingIfNeeded: index) }
        return true
      })
    else { throw CancellationError() }
    self.keyring = keyring
    self.pair = pair
  }

  deinit { storage.deallocate() }

  func sign(
    kind: SealedCodeKind, architecture: CpuArchitecture, train: TarwinTrainVersion,
    pageBytes: UInt32, pageCount: UInt64, digest: Measurement256
  ) -> (publicKey: [UInt8], signature: [UInt8])? {
    var publicKey = [UInt8](repeating: 0, count: devicePublicKeyByteCount)
    var transcript = [UInt8](repeating: 0, count: sealedCodeTranscriptByteCount)
    var signature = [UInt8](repeating: 0, count: deviceSignatureByteCount)
    var signingWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let random = [UInt8](repeating: 0x5A, count: 32)
    let copied = publicKey.withUnsafeMutableBytes { publicKey in
      signingWork.withUnsafeMutableBufferPointer { work in
        keyring.copyDevicePublicKey(
          classical: pair.classical, postQuantum: pair.postQuantum,
          into: publicKey, work: work)
      }
    }
    guard copied else { return nil }
    let signed = random.withUnsafeBytes { random in
      transcript.withUnsafeMutableBytes { transcript in
        signature.withUnsafeMutableBytes { signature in
          signingWork.withUnsafeMutableBufferPointer { work in
            keyring.writeAndSignSealedCodeTranscript(
              kind: kind, architecture: architecture, train: train,
              pageBytes: pageBytes, pageCount: pageCount, digest: digest,
              pair: pair, random: random, transcript: transcript,
              signature: signature, work: work)
          }
        }
      }
    }
    return signed ? (publicKey, signature) : nil
  }
}

private func compileRole(process: UInt64 = 19) throws -> (
  role: CompileServiceRole, proof: CompileServiceRoleProof
) {
  var role = CompileServiceRole()
  XCTAssertEqual(
    role.assign(
      process: process, launchAuthority: true, signer: .release, systemProfile: true,
      certifiedInstallation: true, signerRevoked: false), .assigned)
  return try (role, XCTUnwrap(role.proof(for: process)))
}

private func makeCode(
  in world: CompileMemoryWorld, kind: SealedCodeKind = .shippedTIR,
  pages: UInt64 = 2, role: CompileServiceRole, proof: CompileServiceRoleProof,
  machine: CompileMachine
) throws -> CompileServiceCodeMemory<CompileMachine> {
  machine.own(space: world.space, process: proof.process)
  machine.setTrain(space: world.space, train: machine.testTrain)
  guard
    let code = CompileServiceCodeMemory(
      id: 91, kind: kind, architecture: .x64, pageCount: pages,
      creator: proof, role: role,
      objects: UnsafePointer(world.objects), machine: machine)
  else {
    XCTFail("compile-service code creation refused valid geometry and authority")
    throw CancellationError()
  }
  return code
}

private func fillCode(
  _ code: inout CompileServiceCodeMemory<CompileMachine>,
  world: CompileMemoryWorld, role: CompileServiceRole,
  proof: CompileServiceRoleProof
) throws -> [UInt8] {
  let content = (0..<Int(code.byteCount)).map { UInt8(($0 * 37 + 11) % 251) }
  let written = content.withUnsafeBytes { bytes in
    code.write(
      at: 0, from: bytes, by: proof, role: role,
      objects: UnsafePointer(world.objects))
  }
  XCTAssertTrue(written)
  return content
}

private func measureCode(
  _ code: inout CompileServiceCodeMemory<CompileMachine>,
  role: CompileServiceRole, proof: CompileServiceRoleProof
) throws -> [BlakeCv] {
  var nodes = [BlakeCv](
    repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
    count: try XCTUnwrap(SealedCodeIndex.capacity(byteCount: code.byteCount)))
  var scratch = [UInt8](repeating: 0, count: 1024)
  let result = nodes.withUnsafeMutableBufferPointer { nodes in
    scratch.withUnsafeMutableBytes { scratch in
      code.freezeAndMeasure(by: proof, role: role, nodes: nodes, scratch: scratch)
    }
  }
  XCTAssertEqual(result, .measured)
  XCTAssertNotNil(code.measuredDigest)
  return nodes
}

private func sealCode(
  _ code: inout CompileServiceCodeMemory<CompileMachine>,
  world: CompileMemoryWorld, role: CompileServiceRole,
  proof: CompileServiceRoleProof, keys: CompileDeviceKeys,
  machine: CompileMachine, corruptSignature: Bool = false
) throws -> CompileServiceCodeMemorySealResult {
  let digest = try XCTUnwrap(code.measuredDigest)
  var signed = try XCTUnwrap(
    keys.sign(
      kind: code.security.kind, architecture: code.security.architecture,
      train: machine.testTrain,
      pageBytes: code.security.pageBytes, pageCount: code.security.pageCount,
      digest: digest))
  if corruptSignature { signed.signature[17] ^= 1 }
  machine.trustedDevicePublicKey = signed.publicKey
  var work = [Int32](repeating: 0, count: 2048)
  return signed.signature.withUnsafeBytes { signature in
    work.withUnsafeMutableBufferPointer { work in
      code.sealWithDeviceSignature(
        by: proof, role: role,
        train: machine.testTrain,
        signature: signature, work: work,
        objects: UnsafePointer(world.objects))
    }
  }
}

final class CompileServiceCodeMemoryTests: XCTestCase {
  func testCreationPairsBackingAndAStaleCreatorCannotFillAfterRoleExit() throws {
    let world = try CompileMemoryWorld()
    var (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(
      in: world, role: role, proof: proof, machine: machine)
    XCTAssertEqual(world.objects.pointee.info(code.backing)?.kind, .code)
    XCTAssertEqual(world.objects.pointee.info(code.backing)?.pages, 2)
    XCTAssertEqual(world.objects.pointee.info(code.backing)?.sealed, false)
    let byte: [UInt8] = [0xA5]
    XCTAssertTrue(
      byte.withUnsafeBytes {
        code.write(
          at: 19, from: $0, by: proof, role: role,
          objects: UnsafePointer(world.objects))
      })
    XCTAssertTrue(role.processExited(proof.process))
    XCTAssertFalse(
      byte.withUnsafeBytes {
        code.write(
          at: 20, from: $0, by: proof, role: role,
          objects: UnsafePointer(world.objects))
      })

    let failedMachine = CompileMachine(objects: UnsafePointer(world.objects))
    _ = CompileServiceCodeMemory(
      id: 92, kind: .shippedTIR, architecture: .x64, pageCount: 1,
      creator: proof, role: role,
      objects: UnsafePointer(world.objects), machine: failedMachine)
    XCTAssertEqual(failedMachine.destroyed.count, 1)
  }

  func testWritableMappingIsAccountedBeforeFreezeAndRevokedBeforeItDrops() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, role: role, proof: proof, machine: machine)
    let base: UInt64 = 1 << 40
    let mapped = code.mapWritable(
      in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
      fixedBase: nil, dynamicBase: base, by: proof, role: role)
    XCTAssertEqual(mapped, base)
    XCTAssertNotNil(world.space.pointee.lookup(base, write: true, execute: false))
    XCTAssertEqual(code.security.writableMappings, 1)

    var nodes = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
      count: try XCTUnwrap(SealedCodeIndex.capacity(byteCount: code.byteCount)))
    var scratch = [UInt8](repeating: 0, count: 1024)
    let refused = nodes.withUnsafeMutableBufferPointer { nodes in
      scratch.withUnsafeMutableBytes { scratch in
        code.freezeAndMeasure(by: proof, role: role, nodes: nodes, scratch: scratch)
      }
    }
    XCTAssertEqual(refused, .writableMappingsRemain)
    XCTAssertEqual(code.security.state, .filling)
    XCTAssertNil(
      code.mapReadOnly(
        in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: base + 0x10000))

    XCTAssertTrue(code.unmapWritable(in: UnsafePointer(world.space), base: base))
    XCTAssertEqual(machine.revoked.last?.base, base)
    XCTAssertEqual(machine.revoked.last?.size, code.byteCount)
    XCTAssertEqual(code.security.writableMappings, 0)
    XCTAssertNil(world.space.pointee.lookup(base, write: true, execute: false))
    XCTAssertFalse(code.unmapWritable(in: UnsafePointer(world.space), base: base))

    let measured = nodes.withUnsafeMutableBufferPointer { nodes in
      scratch.withUnsafeMutableBytes { scratch in
        code.freezeAndMeasure(by: proof, role: role, nodes: nodes, scratch: scratch)
      }
    }
    XCTAssertEqual(measured, .measured)
  }

  func testFrozenBytesAreMeasuredThroughMemoryAndDeviceSealAdmitsExactExecution() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, role: role, proof: proof, machine: machine)
    _ = try fillCode(&code, world: world, role: role, proof: proof)
    let nodes = try measureCode(&code, role: role, proof: proof)
    XCTAssertEqual(machine.chunkLengths, [Int](repeating: 1024, count: 8))
    XCTAssertFalse(nodes.isEmpty)

    let readBase: UInt64 = (1 << 40) + 0x10000
    XCTAssertEqual(
      code.mapReadOnly(
        in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: readBase), readBase)
    XCTAssertEqual(
      world.space.pointee.lookup(readBase, write: false, execute: false)?.protection,
      .read)
    XCTAssertNil(world.space.pointee.lookup(readBase, write: true, execute: false))
    XCTAssertTrue(code.unmapReadOnly(in: UnsafePointer(world.space), base: readBase))
    XCTAssertEqual(machine.revoked.last?.base, readBase)

    let keys = try CompileDeviceKeys()
    XCTAssertEqual(
      try sealCode(
        &code, world: world, role: role, proof: proof, keys: keys, machine: machine), .sealed)
    XCTAssertEqual(world.objects.pointee.info(code.backing)?.sealed, true)
    XCTAssertEqual(code.security.state, .sealed)
    let byte: [UInt8] = [1]
    XCTAssertFalse(
      byte.withUnsafeBytes {
        code.write(
          at: 0, from: $0, by: proof, role: role,
          objects: UnsafePointer(world.objects))
      })

    XCTAssertEqual(
      code.mapExecutable(
        in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: (1 << 40) + 17,
        wanted: MappingRights(writable: false, executable: true, user: true)),
      .placementFailed)
    XCTAssertEqual(code.security.executableMappings, 0)

    let base: UInt64 = 1 << 40
    let result = code.mapExecutable(
      in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
      fixedBase: nil, dynamicBase: base,
      wanted: MappingRights(writable: false, executable: true, user: true))
    XCTAssertEqual(result, .mapped(at: base))
    XCTAssertNotNil(world.space.pointee.lookup(base, write: false, execute: true))
    XCTAssertNil(world.space.pointee.lookup(base, write: true, execute: false))
    XCTAssertTrue(code.unmapExecutable(in: UnsafePointer(world.space), base: base))
    XCTAssertEqual(machine.revoked.last?.base, base)
    XCTAssertEqual(code.security.executableMappings, 0)
  }

  func testDynamicTIRMappingUsesTheTargetsEffectiveEntitlement() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(
      in: world, kind: .dynamicTIR, pages: 1, role: role, proof: proof,
      machine: machine)
    _ = try fillCode(&code, world: world, role: role, proof: proof)
    _ = try measureCode(&code, role: role, proof: proof)
    let keys = try CompileDeviceKeys()
    XCTAssertEqual(
      try sealCode(
        &code, world: world, role: role, proof: proof, keys: keys, machine: machine), .sealed)

    let rights = MappingRights(writable: false, executable: true, user: true)
    let base: UInt64 = 1 << 40
    machine.signedMask = 1
    XCTAssertEqual(
      code.mapExecutable(
        in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: base,
        wanted: rights),
      .entitlementMissing)
    XCTAssertNil(world.space.pointee.lookup(base, write: false, execute: true))
    XCTAssertEqual(code.security.executableMappings, 0)
    machine.jobCeiling = 1
    XCTAssertEqual(
      code.mapExecutable(
        in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: base,
        wanted: rights),
      .mapped(at: base))
  }

  func testAnExecutableMappingCannotReplaySealedBytesAsAnotherTrain() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, pages: 1, role: role, proof: proof, machine: machine)
    _ = try fillCode(&code, world: world, role: role, proof: proof)
    _ = try measureCode(&code, role: role, proof: proof)
    let keys = try CompileDeviceKeys()
    XCTAssertEqual(
      try sealCode(
        &code, world: world, role: role, proof: proof, keys: keys, machine: machine), .sealed)

    let base: UInt64 = 1 << 40
    let rights = MappingRights(writable: false, executable: true, user: true)
    machine.setTrain(
      space: world.space,
      train: try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 2)))
    XCTAssertEqual(
      code.mapExecutable(
        in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: base,
        wanted: rights),
      .trainMismatched)
    XCTAssertNil(world.space.pointee.lookup(base, write: false, execute: true))
    XCTAssertEqual(code.security.executableMappings, 0)

    machine.setTrain(space: world.space, train: machine.testTrain)
    XCTAssertEqual(
      code.mapExecutable(
        in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: base,
        wanted: rights),
      .mapped(at: base))
  }

  func testAWritableMappingInAnotherProcessSpaceIsNotCreatorEvidence() throws {
    let world = try CompileMemoryWorld()
    let foreignWorld = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, role: role, proof: proof, machine: machine)
    machine.own(space: foreignWorld.space, process: proof.process + 1)

    let base: UInt64 = 1 << 40
    XCTAssertNil(
      code.mapWritable(
        in: UnsafePointer(foreignWorld.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: base, by: proof, role: role))
    XCTAssertNil(foreignWorld.space.pointee.lookup(base, write: true, execute: false))
    XCTAssertEqual(code.security.writableMappings, 0)

    XCTAssertEqual(
      code.mapWritable(
        in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: base, by: proof, role: role), base)
    XCTAssertEqual(code.security.writableMappings, 1)
  }

  func testUnavailableDeviceIdentitySealsNothingAndTheSealCanBeRetried() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, pages: 1, role: role, proof: proof, machine: machine)
    _ = try fillCode(&code, world: world, role: role, proof: proof)
    _ = try measureCode(&code, role: role, proof: proof)
    let keys = try CompileDeviceKeys()
    machine.failDeviceKeyCopy = true

    XCTAssertEqual(
      try sealCode(&code, world: world, role: role, proof: proof, keys: keys, machine: machine),
      .deviceIdentityUnavailable)
    XCTAssertEqual(world.objects.pointee.info(code.backing)?.sealed, false)
    XCTAssertEqual(code.security.state, .frozen)

    machine.failDeviceKeyCopy = false
    XCTAssertEqual(
      try sealCode(&code, world: world, role: role, proof: proof, keys: keys, machine: machine),
      .sealed)
    XCTAssertEqual(world.objects.pointee.info(code.backing)?.sealed, true)
    XCTAssertEqual(code.security.state, .sealed)
  }

  func testAValidSignatureUnderAProducerChosenKeyIsNotDeviceEvidence() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, pages: 1, role: role, proof: proof, machine: machine)
    _ = try fillCode(&code, world: world, role: role, proof: proof)
    _ = try measureCode(&code, role: role, proof: proof)
    let deviceKeys = try CompileDeviceKeys()
    let attackerKeys = try CompileDeviceKeys(seed: 91)
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let digest = try XCTUnwrap(code.measuredDigest)
    let deviceSigned = try XCTUnwrap(
      deviceKeys.sign(
        kind: code.security.kind, architecture: code.security.architecture,
        train: train, pageBytes: code.security.pageBytes,
        pageCount: code.security.pageCount, digest: digest))
    let attackerSigned = try XCTUnwrap(
      attackerKeys.sign(
        kind: code.security.kind, architecture: code.security.architecture,
        train: train, pageBytes: code.security.pageBytes,
        pageCount: code.security.pageCount, digest: digest))
    machine.trustedDevicePublicKey = deviceSigned.publicKey

    var work = [Int32](repeating: 0, count: 2048)
    let result = attackerSigned.signature.withUnsafeBytes { signature in
      work.withUnsafeMutableBufferPointer { work in
        code.sealWithDeviceSignature(
          by: proof, role: role, train: train, signature: signature, work: work,
          objects: UnsafePointer(world.objects))
      }
    }
    XCTAssertEqual(result, .signatureInvalid)
    XCTAssertEqual(code.security.state, .invalid)
    XCTAssertEqual(world.objects.pointee.info(code.backing)?.sealed, true)
  }

  func testABadDeviceSignatureInvalidatesSecurityWhileBackingFailsClosed() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, pages: 1, role: role, proof: proof, machine: machine)
    _ = try fillCode(&code, world: world, role: role, proof: proof)
    _ = try measureCode(&code, role: role, proof: proof)
    let keys = try CompileDeviceKeys()
    XCTAssertEqual(
      try sealCode(
        &code, world: world, role: role, proof: proof, keys: keys,
        machine: machine, corruptSignature: true), .signatureInvalid)
    XCTAssertEqual(code.security.state, .invalid)
    XCTAssertEqual(world.objects.pointee.info(code.backing)?.sealed, true)
    let byte: [UInt8] = [1]
    XCTAssertFalse(
      byte.withUnsafeBytes {
        code.write(
          at: 0, from: $0, by: proof, role: role,
          objects: UnsafePointer(world.objects))
      })
    XCTAssertEqual(
      code.mapExecutable(
        in: UnsafePointer(world.space), objects: UnsafePointer(world.objects),
        fixedBase: nil, dynamicBase: 1 << 40,
        wanted: MappingRights(writable: false, executable: true, user: true)),
      .notSealed)
  }

  func testFrozenObjectReadFailurePublishesNoMeasurementAndCanBeRetried() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, pages: 1, role: role, proof: proof, machine: machine)
    _ = try fillCode(&code, world: world, role: role, proof: proof)
    machine.failReads = true
    var nodes = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
      count: try XCTUnwrap(SealedCodeIndex.capacity(byteCount: code.byteCount)))
    var scratch = [UInt8](repeating: 0, count: 1024)
    let failed = nodes.withUnsafeMutableBufferPointer { nodes in
      scratch.withUnsafeMutableBytes { scratch in
        code.freezeAndMeasure(by: proof, role: role, nodes: nodes, scratch: scratch)
      }
    }
    XCTAssertEqual(failed, .backingReadFailed)
    XCTAssertNil(code.measuredDigest)
    XCTAssertEqual(code.security.state, .frozen)

    machine.failReads = false
    let retried = nodes.withUnsafeMutableBufferPointer { nodes in
      scratch.withUnsafeMutableBytes { scratch in
        code.freezeAndMeasure(by: proof, role: role, nodes: nodes, scratch: scratch)
      }
    }
    XCTAssertEqual(retried, .measured)
    XCTAssertNotNil(code.measuredDigest)
  }

  func testRestoredFramePagesInAndATamperedFrameInvalidatesTheObject() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, pages: 2, role: role, proof: proof, machine: machine)
    let content = try fillCode(&code, world: world, role: role, proof: proof)
    let nodes = try measureCode(&code, role: role, proof: proof)
    let keys = try CompileDeviceKeys()
    XCTAssertEqual(
      try sealCode(
        &code, world: world, role: role, proof: proof, keys: keys, machine: machine), .sealed)

    let page = CompileMemoryWorld.page
    var frame = Array(content[0..<page])
    var witnesses = [UInt8](repeating: 0, count: 4096)
    let prepared = nodes.withUnsafeBufferPointer { nodes in
      frame.withUnsafeMutableBufferPointer { frame in
        witnesses.withUnsafeMutableBytes { witnesses in
          code.verifyFrameForPageIn(
            page: 0, frame: frame, nodes: nodes, witnessScratch: witnesses)
        }
      }
    }
    XCTAssertEqual(prepared, .prepared)
    XCTAssertEqual(code.security.state, .sealed)

    var tampered = Array(content[page..<(2 * page)])
    tampered[41] ^= 1
    let invalidated = nodes.withUnsafeBufferPointer { nodes in
      tampered.withUnsafeMutableBufferPointer { frame in
        witnesses.withUnsafeMutableBytes { witnesses in
          code.verifyFrameForPageIn(
            page: 1, frame: frame, nodes: nodes, witnessScratch: witnesses)
        }
      }
    }
    XCTAssertEqual(invalidated, .invalidated(.codeSignatureInvalid))
    XCTAssertEqual(code.security.state, .invalid)
  }

  func testOverlappingFrameAndWitnessStorageIsNotPageInEvidence() throws {
    let world = try CompileMemoryWorld()
    let (role, proof) = try compileRole()
    let machine = CompileMachine(objects: UnsafePointer(world.objects))
    var code = try makeCode(in: world, pages: 1, role: role, proof: proof, machine: machine)
    _ = try fillCode(&code, world: world, role: role, proof: proof)
    let nodes = try measureCode(&code, role: role, proof: proof)
    let keys = try CompileDeviceKeys()
    XCTAssertEqual(
      try sealCode(
        &code, world: world, role: role, proof: proof, keys: keys, machine: machine), .sealed)

    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: CompileMemoryWorld.page + 128, alignment: CompileMemoryWorld.page)
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    defer { storage.deallocate() }
    let frame = UnsafeMutableBufferPointer<UInt8>(
      start: storage.baseAddress?.assumingMemoryBound(to: UInt8.self),
      count: CompileMemoryWorld.page)
    let witnesses = UnsafeMutableRawBufferPointer(
      start: storage.baseAddress, count: 1024)
    let result = nodes.withUnsafeBufferPointer { nodes in
      code.verifyFrameForPageIn(
        page: 0, frame: frame, nodes: nodes, witnessScratch: witnesses)
    }
    XCTAssertNil(result)
    XCTAssertEqual(code.security.state, .sealed)
  }

  /// Restored-page verification costs the page being proved, not a scan of
  /// the object. The large object has more tree levels, but its per-page cost
  /// remains a small logarithmic witness difference, never linear growth.
  func testRestoredPageVerificationCostDoesNotGrowWithObjectPages() throws {
    func cost(pages: UInt64, operations: Int) throws -> UInt64 {
      let world = try CompileMemoryWorld(frames: 96)
      let (role, proof) = try compileRole(process: 30 + pages)
      let machine = CompileMachine(objects: UnsafePointer(world.objects))
      var code = try makeCode(
        in: world, pages: pages, role: role, proof: proof, machine: machine)
      let content = try fillCode(&code, world: world, role: role, proof: proof)
      let nodes = try measureCode(&code, role: role, proof: proof)
      let keys = try CompileDeviceKeys()
      XCTAssertEqual(
        try sealCode(
          &code, world: world, role: role, proof: proof, keys: keys, machine: machine), .sealed)
      let page = CompileMemoryWorld.page
      var frame = Array(content[0..<page])
      var witnesses = [UInt8](repeating: 0, count: 4096)
      var best = UInt64.max
      for _ in 0..<4 {
        let start = DispatchTime.now().uptimeNanoseconds
        var prepared = 0
        for _ in 0..<operations {
          let result = nodes.withUnsafeBufferPointer { nodes in
            frame.withUnsafeMutableBufferPointer { frame in
              witnesses.withUnsafeMutableBytes { witnesses in
                code.verifyFrameForPageIn(
                  page: 0, frame: frame, nodes: nodes, witnessScratch: witnesses)
              }
            }
          }
          if result == .prepared { prepared += 1 }
        }
        XCTAssertEqual(prepared, operations)
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
      return best
    }

    let operations = 80
    _ = try cost(pages: 2, operations: operations)
    let small = try cost(pages: 2, operations: operations)
    let large = try cost(pages: 64, operations: operations)
    print(
      "compile-code page verification: \(small / UInt64(operations)) ns at 2 pages, "
        + "\(large / UInt64(operations)) ns at 64")
    XCTAssertLessThan(large, small * 4, "the cost grew with unrelated object pages")
  }
}
