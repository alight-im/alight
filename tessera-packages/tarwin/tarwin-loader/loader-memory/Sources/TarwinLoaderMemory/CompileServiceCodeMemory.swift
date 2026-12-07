import TarwinLoader
import TarwinMM
import TarwinSecurity

// Compile-service Code objects in the kernel's memory manager (Tarwin.md
// sections 7.4, 13.3 and 25.3). `SealedCodeObject` is the security state
// machine and `MemoryObjectKind.code` is the backing memory object. Neither
// one is sufficient alone: the memory manager knows which bytes are resident
// and which mappings exist, while the security object knows who may fill,
// freeze, seal and execute them. This file is the one production composition
// of those two authorities.
//
// The pairing is intentionally narrow. Creation makes one `.code` memory
// object and one security object or neither. Kernel writes are admitted only
// while the security state is `filling` and only for the creator's live role
// proof. Freezing closes generation before measurement starts; measurement
// reads through the memory owner, not through a caller pointer, so compressed
// or swapped backing is restored by the same machinery that owns it. The
// memory object is sealed before the device signature is admitted, so a bad
// signature fails closed with immutable backing rather than leaving a window
// in which the bytes of a security-sealed object can still change. The device
// public key is kernel provisioning evidence copied by the memory owner, not
// input supplied beside the producer's signature. Writable mappings require
// the owner's proof that their address space is the live creator's. Executable
// mappings are admitted by the security object and then instantiated by the
// memory manager in the same serialized operation.

/// What the surrounding memory owner supplies to compile-service code.
///
/// These operations are machine-dependent because the object layer itself
/// does not write page tables, wait for TLB shootdowns or know how the owner
/// restores compressed and swapped frames. Implementations run under the
/// object owner's serialization; they must have no effect beyond the exact
/// operation requested.
public protocol CompileServiceCodeMachine {
  /// Copy exactly the frozen object's bytes for measurement chunk `chunk`
  /// into `output`, restoring compressed or swapped backing as needed.
  /// `chunk` is a zero-based 1 KiB chunk number and `output.count` is that
  /// chunk's exact length (shorter only for a ragged final chunk). False
  /// means the bytes are not presently evidence and measurement fails.
  mutating func readFrozenCodeChunk(
    object: MemoryObjectHandle, chunk: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool

  /// The mappings of `[base, base + size)` in `space` lost access: drop the
  /// translations and return only when no CPU can use them.
  mutating func revokeTranslations(
    space: UnsafePointer<UserAddressSpace>, base: UInt64, size: UInt64)

  /// Copy the provisioned local device's hybrid public signing identity.
  ///
  /// `output` is exactly `devicePublicKeyByteCount` bytes. This evidence comes
  /// from the kernel's device keyring or equivalently protected provisioning
  /// state. It is never a public key supplied with the compile service's seal
  /// request: accepting that input would let the producer choose the identity
  /// its own signature is checked against. False means no local device signing
  /// identity is presently evidence.
  mutating func copyLocalDevicePublicKey(into output: UnsafeMutableRawBufferPointer) -> Bool

  /// Whether `space` is owned by the process whose compile-service proof
  /// process number is `process`. User address spaces do not carry process
  /// identity, so the memory owner answers this from the process composition
  /// that created the space. Write mappings depend on this proof: only the
  /// live compile-service process may have a mutable alias of generated code.
  func spaceIsCompileServiceCreator(
    _ space: UnsafePointer<UserAddressSpace>, process: UInt64
  ) -> Bool

  /// The exact train under which the process owning `space` executes, or nil
  /// when the memory owner cannot prove that ownership.
  ///
  /// The device-seal transcript contains the train so generated code cannot
  /// be replayed as code of another train. Sealing binds those bytes to that
  /// fact only if executable publication compares it with kernel process-table
  /// evidence here; accepting a train supplied beside the mapping request
  /// would let the caller choose the replayed identity.
  func train(in space: UnsafePointer<UserAddressSpace>) -> TarwinTrainVersion?

  /// The target process's effective entitlement evidence for `space`.
  ///
  /// Like the train, these facts come from the memory owner's process table.
  /// A caller-presented mask or job ceiling would be self-granted authority:
  /// a process without `tessera.tir.dynamic` could merely name a ceiling that
  /// includes it when asking for executable publication.
  func effectiveEntitlements(
    in space: UnsafePointer<UserAddressSpace>
  ) -> CompileServiceTargetEntitlements

  /// `object` is unmapped and unnamed: destroy it and all backing it owns.
  mutating func destroyCodeObject(_ object: MemoryObjectHandle)
}

/// Effective entitlement evidence of the process owning a target address
/// space, supplied by the memory owner rather than the mapping caller.
public struct CompileServiceTargetEntitlements: Equatable, Sendable {
  /// The target's signed-entitlement mask word.
  public var signedMask: UInt64
  /// The target's job-ceiling entitlement word.
  public var jobCeiling: UInt64

  public init(signedMask: UInt64, jobCeiling: UInt64) {
    self.signedMask = signedMask
    self.jobCeiling = jobCeiling
  }
}

/// What freezing and measuring a compile-service object came to.
public enum CompileServiceCodeMeasureResult: Equatable {
  /// The security object is frozen and this composition holds the canonical
  /// measurement tree root.
  case measured
  /// The caller's proof is not the object's live creator proof.
  case notRoleHolder
  /// The security object is not in a state that can be frozen or measured.
  case wrongState
  /// A writable mapping still exists; freezing now would leave a writable
  /// alias of bytes that may later execute.
  case writableMappingsRemain
  /// The measurement storage or chunk scratch is not exactly the canonical
  /// shape, or the two extents overlap.
  case invalidStorage
  /// The memory owner could not present every frozen byte for measurement.
  /// No digest exists; retrying after backing is available is safe because
  /// freezing has already made the bytes immutable.
  case backingReadFailed
}

/// What sealing the memory object and security object came to.
public enum CompileServiceCodeMemorySealResult: Equatable {
  /// Both backing and security authority are immutable and device-sealed.
  case sealed
  /// The caller is not the live creator role holder.
  case notRoleHolder
  /// The security object is not frozen and awaiting its seal.
  case wrongState
  /// The object was frozen but the kernel has not completed its measurement.
  case unmeasured
  /// The memory owner could not supply the local device signing identity.
  /// Nothing was sealed, so the operation may be retried when the device key
  /// is available.
  case deviceIdentityUnavailable
  /// The backing could not be made immutable (for example a pinned page is
  /// still owned by another operation). The security object remains frozen.
  case memorySealFailed
  /// The device signature did not prove this object's exact measurement.
  /// Both layers fail closed: the backing is already immutable and the
  /// security object is invalid.
  case signatureInvalid
}

/// What admitting one executable mapping came to.
public enum CompileServiceCodeMemoryMapResult: Equatable {
  /// The mapping was admitted and instantiated at this base address.
  case mapped(at: UInt64)
  /// The object has not completed both sealing steps.
  case notSealed
  /// The requested rights are not exactly user read-execute.
  case rightsRefused
  /// The device seal is valid only on another device.
  case notLocalDevice
  /// Dynamic TIR is missing from the target effective entitlement word.
  case entitlementMissing
  /// The security object cannot account another executable mapping.
  case mappingCountExhausted
  /// The security object admitted the mapping but the target address space
  /// did not. The security accounting is rolled back before this returns.
  case placementFailed
  /// The target address space is for another processor architecture.
  case architectureMismatched
  /// The target process executes under another train, or its train cannot be
  /// proved by the memory owner.
  case trainMismatched
}

private func compileServiceMemoryArchitecture(
  _ architecture: CpuArchitecture
) -> MemoryArchitecture {
  switch architecture {
  case .aarch64: return .aarch64
  case .x64: return .x64
  case .rv64: return .rv64
  }
}

/// One compile-service Code object as paired memory-manager backing and
/// security authority.
///
/// The value is non-copyable because the embedded `SealedCodeObject` is
/// authority. It does not copy or own the measurement table: `nodes` supplied
/// to `freezeAndMeasure` are pinned kernel memory whose lifetime is the
/// object's, exactly as `SealedCodeIndex` requires. The memory owner keeps
/// this value at the object's permanent location and calls every operation
/// under the same serialization as the backing memory object.
public struct CompileServiceCodeMemory<Machine: CompileServiceCodeMachine>: ~Copyable {
  /// The security state machine. It remains embedded here so there can never
  /// be a second live copy of its writable/sealed authority.
  public private(set) var security: SealedCodeObject
  /// The `.code` memory object whose bytes the security object governs.
  public let backing: MemoryObjectHandle
  /// The machine-dependent memory-owner operations.
  public private(set) var machine: Machine
  private let creator: CompileServiceRoleProof
  private var measurement: SealedCodeIndex?
  /// The train named in the successful device seal. It is retained because
  /// signature verification proves the bytes were labelled with this train;
  /// executable publication must compare that fact with process-table evidence
  /// rather than trusting a mapping-time train claim.
  private var sealedTrain: TarwinTrainVersion?

  /// Create the pair, or neither half.
  ///
  /// `objects` must use the architecture's exact page size. The memory object
  /// is always `.code`; this composition never makes anonymous memory
  /// executable. If security-object creation refuses the role proof or
  /// geometry, the backing is destroyed before nil is returned.
  public init?(
    id: UInt64, kind: SealedCodeKind, architecture: CpuArchitecture,
    pageCount: UInt64, creator: CompileServiceRoleProof, role: CompileServiceRole,
    objects: UnsafePointer<MemoryObjectSpace>, machine: Machine
  ) {
    let bytes: UInt32 = architecture == .aarch64 ? 16_384 : 4_096
    guard objects.pointee.pageSize == Int(bytes), pageCount <= UInt64(Int.max),
      pageCount != 0
    else { return nil }
    var machine = machine
    guard let backing = objects.pointee.create(kind: .code, pages: Int(pageCount))
    else { return nil }
    guard
      let security = SealedCodeObject(
        id: id, kind: kind, architecture: architecture, pageCount: pageCount,
        creator: creator, role: role)
    else {
      machine.destroyCodeObject(backing)
      return nil
    }
    self.security = security
    self.backing = backing
    self.machine = machine
    self.creator = creator
    measurement = nil
    sealedTrain = nil
  }

  /// The exact byte count of the object. This never overflows because object
  /// creation proved the multiplication.
  public var byteCount: UInt64 { security.pageCount * UInt64(security.pageBytes) }

  /// The canonical measurement root once `freezeAndMeasure` completes.
  public var measuredDigest: Measurement256? { measurement?.digest }

  /// Whether `proof` may fill the backing now. This is evidence for admission
  /// policy only; the actual write operation revalidates it.
  public func writePermitted(
    by proof: CompileServiceRoleProof, role: CompileServiceRole
  ) -> Bool {
    security.writePermitted(by: proof, role: role)
  }

  /// Copy generated bytes into the backing while the object is filling.
  ///
  /// This is the kernel copy form used by the compile-service object owner,
  /// not a user mapping. Both authorities must accept: the security object
  /// says the live creator may write and the memory object says its backing
  /// is still writable. A partial range is accepted only when every byte is
  /// inside the object's fixed extent; no resize or sparse tail exists.
  public mutating func write(
    at offset: UInt64, from input: UnsafeRawBufferPointer,
    by proof: CompileServiceRoleProof, role: CompileServiceRole,
    objects: UnsafePointer<MemoryObjectSpace>
  ) -> Bool {
    guard security.writePermitted(by: proof, role: role), offset <= byteCount,
      UInt64(input.count) <= byteCount - offset, offset <= UInt64(Int.max)
    else { return false }
    return objects.pointee.write(
      backing, offset: Int(offset), from: input)
  }

  /// Freeze generation and measure the immutable bytes through the memory
  /// owner.
  ///
  /// `nodes` must have exactly `SealedCodeIndex.capacity(byteCount:)`
  /// elements and remain pinned and immutable for the object's life. The
  /// security freeze happens before the first backing read. If backing cannot
  /// be presented afterwards the object remains frozen and no measurement is
  /// published; repeating this operation with working backing is the correct
  /// retry and cannot observe different bytes.
  public mutating func freezeAndMeasure(
    by proof: CompileServiceRoleProof, role: CompileServiceRole,
    nodes: UnsafeMutableBufferPointer<BlakeCv>,
    scratch: UnsafeMutableRawBufferPointer
  ) -> CompileServiceCodeMeasureResult {
    if security.state == .filling {
      switch security.freeze(by: proof, role: role) {
      case .frozen: break
      case .notRoleHolder: return .notRoleHolder
      case .wrongState: return .wrongState
      case .writableMappingsRemain: return .writableMappingsRemain
      case .sealed, .signatureInvalid: return .wrongState
      }
    }
    guard security.state == .frozen else { return .wrongState }
    if measurement != nil { return .measured }
    guard let needed = SealedCodeIndex.capacity(byteCount: byteCount),
      nodes.count == needed, scratch.count >= 1024
    else { return .invalidStorage }

    var machine = self.machine
    var readFailed = false
    let handle = backing
    let measured = SealedCodeIndex(
      byteCount: byteCount, storage: nodes, scratch: scratch
    ) { chunk, output in
      let read = machine.readFrozenCodeChunk(object: handle, chunk: chunk, into: output)
      if !read { readFailed = true }
      return read
    }
    self.machine = machine
    guard let measured else { return readFailed ? .backingReadFailed : .invalidStorage }
    measurement = measured
    return .measured
  }

  /// Seal both layers with the canonical device-signature evidence.
  ///
  /// `signature` is the producer's evidence, but the public key is not: the
  /// trusted memory owner copies the provisioned local device identity into
  /// fixed kernel stack storage here. Accepting a key beside the request
  /// would let the producer choose the verifier's trust anchor. The memory
  /// object is sealed first, but only after this composition has itself
  /// checked the exact creator proof, live role, frozen state, completed
  /// measurement and device identity. Those prechecks mean the security
  /// transition cannot then fail for caller authority or state. If the device
  /// signature is wrong the security object invalidates while the backing
  /// remains immutable: a failed seal destroys utility, never mutability.
  public mutating func sealWithDeviceSignature(
    by proof: CompileServiceRoleProof, role: CompileServiceRole,
    train: TarwinTrainVersion,
    signature: UnsafeRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>,
    objects: UnsafePointer<MemoryObjectSpace>
  ) -> CompileServiceCodeMemorySealResult {
    guard proof == creator, role.holds(proof) else { return .notRoleHolder }
    guard security.state == .frozen else { return .wrongState }
    guard let measurement else { return .unmeasured }

    var machine = self.machine
    var devicePublicKey = InlineArray<1984, UInt8>(repeating: 0)
    let identityCopied = withUnsafeMutableBytes(of: &devicePublicKey) { keyBytes in
      keyBytes.count == devicePublicKeyByteCount
        && machine.copyLocalDevicePublicKey(into: keyBytes)
    }
    self.machine = machine
    guard identityCopied else { return .deviceIdentityUnavailable }
    guard objects.pointee.seal(backing) else { return .memorySealFailed }
    let result = withUnsafeBytes(of: &devicePublicKey) { publicKey in
      security.sealWithDeviceSignature(
        by: proof, role: role, train: train, digest: measurement.digest,
        publicKey: publicKey, signature: signature, work: work)
    }
    switch result {
    case .sealed:
      sealedTrain = train
      return .sealed
    case .signatureInvalid: return .signatureInvalid
    case .notRoleHolder: return .notRoleHolder
    case .wrongState: return .wrongState
    case .frozen, .writableMappingsRemain: return .wrongState
    }
  }

  /// Admit and instantiate one writable mapping of the filling object in its
  /// creator, or return nil. The memory mapping is made only after security
  /// prevalidation and security accounting only after memory placement, so a
  /// placement failure publishes neither a mapping nor a count.
  public mutating func mapWritable(
    in space: UnsafePointer<UserAddressSpace>, objects: UnsafePointer<MemoryObjectSpace>,
    fixedBase: UInt64?, dynamicBase: UInt64,
    by proof: CompileServiceRoleProof, role: CompileServiceRole
  ) -> UInt64? {
    guard space.pointee.architecture == compileServiceMemoryArchitecture(security.architecture),
      machine.spaceIsCompileServiceCreator(space, process: proof.process),
      security.writePermitted(by: proof, role: role),
      security.writableMappings != UInt32.max
    else { return nil }
    guard
      let base = space.pointee.map(
        space: objects.pointee, object: backing, objectOffset: 0, size: byteCount,
        fixedBase: fixedBase, dynamicBase: dynamicBase, protection: .readWrite,
        writeRight: true, executeRight: false)
    else { return nil }
    guard
      security.mapWritable(
        wanted: MappingRights(writable: true, executable: false, user: true),
        by: proof, role: role)
    else {
      _ = space.pointee.unmapRange(base: base, size: byteCount)
      machine.revokeTranslations(space: space, base: base, size: byteCount)
      return nil
    }
    return base
  }

  /// Remove one whole-object writable mapping previously admitted by
  /// `mapWritable`. False means the exact mapping was not present; nothing is
  /// changed. Translations are revoked before the security count drops.
  public mutating func unmapWritable(
    in space: UnsafePointer<UserAddressSpace>, base: UInt64
  ) -> Bool {
    guard
      let found = space.pointee.lookup(base, write: true, execute: false),
      found.base == base, found.size == byteCount, found.objectOffset == 0,
      found.object == backing, found.protection == .readWrite,
      space.pointee.unmapRange(base: base, size: byteCount)
    else { return false }
    machine.revokeTranslations(space: space, base: base, size: byteCount)
    return security.unmapWritable()
  }

  /// Admit and instantiate one whole-object user read-only mapping.
  ///
  /// This is the code-cache form: it is never writable or executable and is
  /// admitted only after the security object reaches `frozen`, so a reader
  /// can never observe bytes that generation may still change. Read-only
  /// mappings are not executable authority and therefore have no security
  /// mapping count; their memory-object backing remains immutable because
  /// freeze has closed writes before admission.
  public func mapReadOnly(
    in space: UnsafePointer<UserAddressSpace>, objects: UnsafePointer<MemoryObjectSpace>,
    fixedBase: UInt64?, dynamicBase: UInt64
  ) -> UInt64? {
    guard space.pointee.architecture == compileServiceMemoryArchitecture(security.architecture),
      security.mapReadOnlyPermitted(
        wanted: MappingRights(writable: false, executable: false, user: true))
    else { return nil }
    return space.pointee.map(
      space: objects.pointee, object: backing, objectOffset: 0, size: byteCount,
      fixedBase: fixedBase, dynamicBase: dynamicBase, protection: .read,
      writeRight: false, executeRight: false)
  }

  /// Remove one whole-object read-only mapping previously admitted by
  /// `mapReadOnly`. False means the exact mapping was not present; nothing is
  /// changed. There is no security count to drop because read-only access is
  /// not execution authority, but translations are still revoked before the
  /// unmap is reported.
  public mutating func unmapReadOnly(
    in space: UnsafePointer<UserAddressSpace>, base: UInt64
  ) -> Bool {
    guard
      let found = space.pointee.lookup(base, write: false, execute: false),
      found.base == base, found.size == byteCount, found.objectOffset == 0,
      found.object == backing, found.protection == .read,
      space.pointee.unmapRange(base: base, size: byteCount)
    else { return false }
    machine.revokeTranslations(space: space, base: base, size: byteCount)
    return true
  }

  /// Admit and instantiate one whole-object user read-execute mapping.
  ///
  /// The target process's effective entitlement evidence is obtained from
  /// the memory owner and interpreted only by `SealedCodeObject`. Dynamic TIR
  /// is refused there without `tessera.tir.dynamic`; this layer never
  /// substitutes process identity or a caller-presented mask for that decision.
  /// The target's train comes from the memory owner, not the caller, and must
  /// be exactly the train bound into the device seal before security mapping
  /// accounting is touched. No `localDevice` claim exists at this boundary:
  /// sealing succeeded only under the memory owner's provisioned local device
  /// key, so a valid seal is itself the local-device evidence.
  public mutating func mapExecutable(
    in space: UnsafePointer<UserAddressSpace>, objects: UnsafePointer<MemoryObjectSpace>,
    fixedBase: UInt64?, dynamicBase: UInt64,
    wanted: MappingRights
  ) -> CompileServiceCodeMemoryMapResult {
    guard space.pointee.architecture == compileServiceMemoryArchitecture(security.architecture)
    else { return .architectureMismatched }
    guard security.state == .sealed else { return .notSealed }
    guard let sealedTrain, machine.train(in: space) == sealedTrain
    else { return .trainMismatched }
    let entitlements = machine.effectiveEntitlements(in: space)
    let admitted = security.mapExecutable(
      wanted: wanted, localDevice: true,
      targetSignedMask: entitlements.signedMask, targetJobCeiling: entitlements.jobCeiling)
    switch admitted {
    case .mapped: break
    case .notSealed: return .notSealed
    case .rightsRefused: return .rightsRefused
    case .notLocalDevice: return .notLocalDevice
    case .entitlementMissing: return .entitlementMissing
    case .mappingCountExhausted: return .mappingCountExhausted
    }
    guard
      let base = space.pointee.map(
        space: objects.pointee, object: backing, objectOffset: 0, size: byteCount,
        fixedBase: fixedBase, dynamicBase: dynamicBase, protection: .readExecute,
        writeRight: false, executeRight: true)
    else {
      _ = security.unmapExecutable()
      return .placementFailed
    }
    return .mapped(at: base)
  }

  /// Remove one whole-object executable mapping previously admitted by
  /// `mapExecutable`. False means the exact mapping was not present; nothing
  /// is changed. Translations are revoked before the security count drops.
  public mutating func unmapExecutable(
    in space: UnsafePointer<UserAddressSpace>, base: UInt64
  ) -> Bool {
    guard
      let found = space.pointee.lookup(base, write: false, execute: true),
      found.base == base, found.size == byteCount, found.objectOffset == 0,
      found.object == backing, found.protection == .readExecute,
      space.pointee.unmapRange(base: base, size: byteCount)
    else { return false }
    machine.revokeTranslations(space: space, base: base, size: byteCount)
    return security.unmapExecutable()
  }

  /// Verify one pinned restored frame before publishing it for an executable
  /// mapping fault.
  ///
  /// The memory owner calls this after restoring exactly one backing page and
  /// before writing any translation that can use it. `nodes` must be the same
  /// pinned table passed to `freezeAndMeasure`. The frame is hashed every
  /// time, even when the page was prepared before; a mismatch invalidates the
  /// security object and the owner terminates every process mapping it. Nil
  /// means the object is not sealed, has no measurement or the memory
  /// ownership/geometry evidence is malformed.
  public mutating func verifyFrameForPageIn(
    page: UInt64, frame: UnsafeMutableBufferPointer<UInt8>,
    nodes: UnsafeBufferPointer<BlakeCv>,
    witnessScratch: UnsafeMutableRawBufferPointer
  ) -> NativeCodePageResult? {
    guard let measurement,
      loaderMemorySeparate(
        loaderMemoryTypedExtent(frame),
        loaderMemoryExtent(UnsafeRawPointer(witnessScratch.baseAddress), witnessScratch.count)),
      loaderMemorySeparate(
        loaderMemoryTypedExtent(nodes), loaderMemoryTypedExtent(frame))
    else { return nil }
    return sealedCodeFramePageIn(
      &security, index: measurement, nodes: nodes, page: page,
      frame: frame, witnessScratch: witnessScratch)
  }
}
