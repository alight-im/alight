import TarwinSecurity

// The kernel's judgement of images (Tarwin.md sections 7.2 steps 1 and 2 and
// 25.3): the trust store, the train's revocation list, the running train,
// developer mode and the clock, held in one place, and the one call that
// judges an image against them.
//
//   ImageTrustStore   the pinned root certificates of section 25.3's table,
//                     each with the signer class it was enrolled as. A root
//                     is found by its bytes through a hash index, so a
//                     judgement costs the same however many roots are
//                     enrolled.
//   KernelImageTrust  the store and the rest of the state. `judgeShared`
//                     and `judgeExecutable` size their own workspace, take
//                     it from the kernel in one block and give it back.
//
// Every change of the state that can change an answer advances the epoch of
// the train's `ImageCatalog` in the same call, so no caller can change one
// and forget the other. A judgement borrows the state and a change needs it
// exclusively: the kernel holds its trust lock shared for the first and
// exclusively, with the catalog's lock, for the second.

/// Pinned storage of one enrolled root. The store alone reads it.
public struct ImageTrustRoot {
  var certificate = UnsafeRawBufferPointer(start: nil, count: 0)
  var hash: UInt64 = 0
  var signerClass = LoaderSignerClass.tesseraRelease
  /// Whether `certificate` is the pinned copy made by copying enrolment and
  /// therefore returns to the same kernel allocator at withdrawal. Externally
  /// pinned roots remain their caller's memory both while enrolled and after.
  var certificateIsOwnedCopy = false
  /// The byte count of the allocation returned for an owned copy. Allocators
  /// may round a request; withdrawal returns exactly the extent they made.
  var certificateAllocationCount = 0
  /// The next root of the same bucket, or of the free list.
  var chain = -1

  public init() {}
}

public enum ImageTrustEnroll: Equatable {
  case enrolled
  /// These bytes are enrolled already, as any class.
  case duplicate
  case full
  case invalid
}

/// What copying enrolment of a boot handoff's root did.
public enum ImageTrustPinnedEnrollment: Equatable {
  case enrolled
  /// These bytes are enrolled already, as any class; nothing was copied.
  case duplicate
  /// The store has no slot for another root; nothing was copied.
  case full
  /// The root is empty, or the installation may not enroll it as this class.
  case invalid
  /// The kernel had no memory to pin the copy with; nothing was enrolled.
  case memory
}

public struct ImageTrustStore: ~Copyable {
  private let roots: UnsafeMutableBufferPointer<ImageTrustRoot>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private var free = -1
  public private(set) var count = 0
  /// The most roots the store can hold.
  public var capacity: Int { roots.count }

  /// A store over storage pinned for its lifetime. `buckets` is a power of
  /// two of elements; `roots` bounds the roots enrolled. The two extents are
  /// proved disjoint before the first write so bucket initialization cannot
  /// rewrite a root record, or the reverse.
  public init?(
    roots: UnsafeMutableBufferPointer<ImageTrustRoot>, buckets: UnsafeMutableBufferPointer<Int32>
  ) {
    guard !buckets.isEmpty, buckets.count.nonzeroBitCount == 1, roots.count <= Int(Int32.max),
      let rootsExtent = pinnedBufferExtent(roots), let bucketsExtent = pinnedBufferExtent(buckets),
      !rootsExtent.overlaps(bucketsExtent)
    else { return nil }
    self.roots = roots
    self.buckets = buckets
    for at in buckets.indices { buckets[at] = -1 }
    for at in roots.indices {
      roots[at] = ImageTrustRoot()
      roots[at].chain = at + 1 < roots.count ? at + 1 : -1
    }
    free = roots.isEmpty ? -1 : 0
  }

  private static func hash(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    return hash ^ (hash >> 29)
  }

  private func bucket(_ hash: UInt64) -> Int { Int(hash & UInt64(buckets.count - 1)) }

  private func find(_ bytes: UnsafeRawBufferPointer, _ hash: UInt64) -> Int {
    var at = Int(buckets[bucket(hash)])
    while at >= 0 {
      let held = roots[at].certificate
      if roots[at].hash == hash, held.count == bytes.count {
        // Every byte is compared whatever the first difference: the time
        // taken says nothing of an enrolled root.
        var difference: UInt8 = 0
        for index in 0..<bytes.count { difference |= held[index] ^ bytes[index] }
        if difference == 0 { return at }
      }
      at = roots[at].chain
    }
    return -1
  }

  /// Whether immutable certificate input is outside the store's mutable
  /// pinned extents. Enrolment writes a root and a bucket; bytes overlapping
  /// either cannot also be the immutable root those writes record.
  func inputDisjoint(_ input: UnsafeRawBufferPointer) -> Bool {
    guard let inputExtent = relocationExtent(input.baseAddress, input.count),
      let rootsExtent = pinnedBufferExtent(roots), let bucketsExtent = pinnedBufferExtent(buckets)
    else { return false }
    return !inputExtent.overlaps(rootsExtent) && !inputExtent.overlaps(bucketsExtent)
  }

  private mutating func enroll(
    _ certificate: UnsafeRawBufferPointer, as signerClass: LoaderSignerClass,
    ownedCopy: Bool, allocationCount: Int = 0
  ) -> ImageTrustEnroll {
    guard !certificate.isEmpty, inputDisjoint(certificate) else { return .invalid }
    let hash = Self.hash(certificate)
    guard find(certificate, hash) < 0 else { return .duplicate }
    let slot = free
    guard slot >= 0 else { return .full }
    free = roots[slot].chain
    roots[slot].certificate = certificate
    roots[slot].hash = hash
    roots[slot].signerClass = signerClass
    roots[slot].certificateIsOwnedCopy = ownedCopy
    roots[slot].certificateAllocationCount = allocationCount
    let head = bucket(hash)
    roots[slot].chain = Int(buckets[head])
    buckets[head] = Int32(slot)
    count += 1
    return .enrolled
  }

  /// Enroll the DER bytes of a root certificate as `signerClass`. The bytes
  /// stay pinned and unchanged until the root is withdrawn; they remain the
  /// caller's memory after withdrawal.
  public mutating func enroll(_ certificate: UnsafeRawBufferPointer, as signerClass: LoaderSignerClass)
    -> ImageTrustEnroll
  {
    enroll(certificate, as: signerClass, ownedCopy: false)
  }

  /// Enroll a root certificate copy whose pinned memory this store must
  /// return through `withdraw(_:memory:)`. This is the store half of copying
  /// enrolment; callers use `KernelImageTrust.enrollPinnedRoot` rather than
  /// marking memory owned by hand.
  mutating func enrollOwnedCopy(
    _ certificate: UnsafeRawBufferPointer, as signerClass: LoaderSignerClass,
    allocationCount: Int
  ) -> ImageTrustEnroll {
    enroll(certificate, as: signerClass, ownedCopy: true, allocationCount: allocationCount)
  }

  /// Withdraw the root with these bytes; false when it is not enrolled or
  /// the lookup bytes overlap the mutable store being written. When the root
  /// was enrolled as a pinned copy, its memory is returned through `memory`
  /// in the same operation. `memory` must be the pinned allocator that made
  /// the copy; externally pinned roots are never passed to it.
  public mutating func withdraw<Memory: ImageJudgementMemory>(
    _ certificate: UnsafeRawBufferPointer, memory: inout Memory
  ) -> Bool {
    guard inputDisjoint(certificate) else { return false }
    let hash = Self.hash(certificate)
    let slot = find(certificate, hash)
    guard slot >= 0 else { return false }
    let held = roots[slot].certificate
    let ownedCopy = roots[slot].certificateIsOwnedCopy
    let allocationCount = roots[slot].certificateAllocationCount
    let head = bucket(hash)
    var at = Int(buckets[head])
    if at == slot {
      buckets[head] = Int32(roots[slot].chain)
    } else {
      while at >= 0, roots[at].chain != slot { at = roots[at].chain }
      if at >= 0 { roots[at].chain = roots[slot].chain }
    }
    roots[slot] = ImageTrustRoot()
    roots[slot].chain = free
    free = slot
    count -= 1
    if ownedCopy, let base = held.baseAddress {
      memory.free(
        UnsafeMutableRawBufferPointer(
          start: UnsafeMutableRawPointer(mutating: base), count: allocationCount))
    }
    return true
  }

  /// The class the exact root `presented` was enrolled as (section 25.3
  /// rule 3); nil for bytes that are not an enrolled root.
  public func signerClass(ofRoot presented: UnsafeRawBufferPointer) -> LoaderSignerClass? {
    guard !presented.isEmpty else { return nil }
    let slot = find(presented, Self.hash(presented))
    return slot >= 0 ? roots[slot].signerClass : nil
  }
}

/// Where a judgement's workspace comes from: zeroed or not, aligned to 16
/// bytes, pinned until `free`; nil when there is none. An allocation may be
/// larger than requested, but ownership is exact: `free` receives the same
/// extent `allocate` returned, never a shortened slice of it.
public protocol ImageJudgementMemory {
  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer?
  mutating func free(_ memory: UnsafeMutableRawBufferPointer)
}

/// What a change of the trust state did.
public enum ImageTrustChange: Equatable {
  /// The state is what it was; no answer can differ.
  case unchanged
  /// The state changed and the catalog's epoch advanced.
  case changed
  /// The change was refused and nothing changed.
  case refused
}

private let secondsPerDay: Int64 = 86_400

public struct KernelImageTrust: ~Copyable {
  /// The ELF machine of the images this kernel runs.
  public let machine: UInt16
  /// The bytes an image may span (the image window of section 13.9).
  public let addressLimit: UInt64
  /// The CPU features every CPU of the machine has, in the target note's
  /// form; pinned.
  public let trustedFeatures: UnsafeRawBufferPointer
  /// The architecture layer's evidence that every CPU has the baseline of
  /// the machine's ISA (TVISA.md).
  public let architectureBaselineSupported: Bool
  /// The entitlements the installation lets a signed note grant, canonical;
  /// pinned.
  public let authorizedEntitlements: UnsafeRawBufferPointer
  public let installationKind: LoaderInstallationKind
  /// The running train; it changes with the kernel, at a soft reboot.
  public let train: LoaderTrainVersion
  public private(set) var store: ImageTrustStore
  public private(set) var revocations: RevocationWireList
  public private(set) var developerMode: Bool
  /// The kernel's UTC clock, in seconds, as last told.
  public private(set) var now: Int64

  /// Nil when `revocations` is not a canonical revocation member, or when
  /// the immutable feature, entitlement or revocation bytes overlap the
  /// store's mutable root/bucket backing. The buffers stay pinned and
  /// unchanged while the state holds them.
  public init?(
    machine: UInt16, addressLimit: UInt64, trustedFeatures: UnsafeRawBufferPointer,
    architectureBaselineSupported: Bool,
    authorizedEntitlements: UnsafeRawBufferPointer, installationKind: LoaderInstallationKind,
    train: LoaderTrainVersion, revocations: UnsafeRawBufferPointer, developerMode: Bool,
    now: Int64, store: consuming ImageTrustStore
  ) {
    guard let list = RevocationWireList(revocations),
      store.inputDisjoint(trustedFeatures), store.inputDisjoint(authorizedEntitlements),
      store.inputDisjoint(revocations)
    else { return nil }
    self.machine = machine
    self.addressLimit = addressLimit
    self.trustedFeatures = trustedFeatures
    self.architectureBaselineSupported = architectureBaselineSupported
    self.authorizedEntitlements = authorizedEntitlements
    self.installationKind = installationKind
    self.train = train
    self.revocations = list
    self.developerMode = developerMode
    self.now = now
    self.store = store
  }

  /// The trust state the boot chain establishes. Developer-signed images are
  /// admitted exactly when the measured state says developer mode is on, and
  /// a user-enrolled platform key exactly when it says the installation is
  /// standard (sections 25.3 and 25.5). Taking the whole byte's decoded state
  /// keeps a composition from combining bits read at different times or from
  /// different boots.
  public init?(
    machine: UInt16, addressLimit: UInt64, trustedFeatures: UnsafeRawBufferPointer,
    architectureBaselineSupported: Bool,
    authorizedEntitlements: UnsafeRawBufferPointer, bootSecurity: LoaderBootSecurityState,
    train: LoaderTrainVersion, revocations: UnsafeRawBufferPointer,
    now: Int64, store: consuming ImageTrustStore
  ) {
    self.init(
      machine: machine, addressLimit: addressLimit, trustedFeatures: trustedFeatures,
      architectureBaselineSupported: architectureBaselineSupported,
      authorizedEntitlements: authorizedEntitlements,
      installationKind: bootSecurity.installationKind,
      train: train, revocations: revocations, developerMode: bootSecurity.developerMode,
      now: now, store: store)
  }

  // MARK: Changes

  /// Install a later revocation member (section 25.3 rule 4). It is refused
  /// unless it is canonical, of the same or a later train, and revokes
  /// everything the current one does: a list never forgets. The member's
  /// bytes become immutable trust input, so they must be outside both the
  /// trust store's mutable records and the catalog records whose epoch the
  /// installation advances.
  public mutating func install(
    revocations bytes: UnsafeRawBufferPointer, advancing catalog: inout ImageCatalog
  ) -> ImageTrustChange {
    guard store.inputDisjoint(bytes), catalog.inputDisjoint(bytes),
      let update = RevocationWireList(bytes),
      revocationWireUpdatePermitted(current: revocations, update: update)
    else { return .refused }
    revocations = update
    catalog.advanceEpoch()
    return .changed
  }

  public mutating func setDeveloperMode(_ on: Bool, advancing catalog: inout ImageCatalog)
    -> ImageTrustChange
  {
    guard on != developerMode else { return .unchanged }
    developerMode = on
    catalog.advanceEpoch()
    return .changed
  }

  /// Tell the state the time. Answers stand for the day they were made in:
  /// the epoch advances when `seconds` is in another day than the last
  /// time told, in either direction.
  public mutating func setTime(_ seconds: Int64, advancing catalog: inout ImageCatalog)
    -> ImageTrustChange
  {
    let before = Self.day(now)
    now = seconds
    guard Self.day(seconds) != before else { return .unchanged }
    catalog.advanceEpoch()
    return .changed
  }

  private static func day(_ seconds: Int64) -> Int64 {
    // Floored, so the days before 1970 are whole days too.
    let quotient = seconds / secondsPerDay
    return seconds % secondsPerDay < 0 ? quotient - 1 : quotient
  }

  /// Enroll a root (section 25.3 rule 3). A certified installation takes
  /// no user-enrolled platform key (section 25.5 rule 1). The borrowed root
  /// bytes must be outside both mutable index owners whose state the epoch
  /// edge covers: the trust store and the catalog advanced with it.
  public mutating func enroll(
    root certificate: UnsafeRawBufferPointer, as signerClass: LoaderSignerClass,
    advancing catalog: inout ImageCatalog
  ) -> ImageTrustEnroll {
    guard signerClass != .userPlatform || installationKind == .standard,
      catalog.inputDisjoint(certificate)
    else { return .invalid }
    let enrolled = store.enroll(certificate, as: signerClass)
    if enrolled == .enrolled { catalog.advanceEpoch() }
    return enrolled
  }

  /// Withdraw the exact enrolled root bytes. A change invalidates catalog
  /// judgements; an unknown root is exactly `.unchanged`. Lookup input
  /// overlapping either mutable index is refused because the withdrawal
  /// writes both the store and the catalog epoch. If the root was enrolled
  /// from boot transport, the pinned copy made at enrolment returns through
  /// `memory` in the same state edge, so rotation cannot accumulate copies
  /// of roots that no longer decide trust. `memory` must be the pinned
  /// allocator whose `allocate` made that copy.
  public mutating func withdraw<Memory: ImageJudgementMemory>(
    root certificate: UnsafeRawBufferPointer, advancing catalog: inout ImageCatalog,
    memory: inout Memory
  ) -> ImageTrustChange {
    guard store.inputDisjoint(certificate), catalog.inputDisjoint(certificate)
    else { return .refused }
    guard store.withdraw(certificate, memory: &memory) else { return .unchanged }
    catalog.advanceEpoch()
    return .changed
  }

  /// Enroll a root whose bytes came from the boot handoff. The handoff's
  /// memory is transport, not trust storage: the bytes are copied into one
  /// pinned kernel block before enrolment, so later reuse or corruption of
  /// the handoff cannot change the root the store means. The copy block is
  /// proved disjoint from both the handoff and the store's root/bucket
  /// storage before its first write. Because successful enrolment advances
  /// the catalog whose opens borrow the same immutable root later, that copy
  /// must also be outside the catalog's record/bucket storage. On success
  /// the copy is trust memory exactly until withdrawal, which returns it
  /// through the same allocator; every failure leaves no copy and does not
  /// advance the catalog's epoch.
  public mutating func enrollPinnedRoot<Memory: ImageJudgementMemory>(
    root certificate: UnsafeRawBufferPointer, as signerClass: LoaderSignerClass,
    copyingWith memory: inout Memory, advancing catalog: inout ImageCatalog
  ) -> ImageTrustPinnedEnrollment {
    guard !certificate.isEmpty, certificate.baseAddress != nil else { return .invalid }
    guard signerClass != .userPlatform || installationKind == .standard else { return .invalid }
    guard store.signerClass(ofRoot: certificate) == nil else { return .duplicate }
    guard store.count < store.capacity else { return .full }
    guard let block = memory.allocate(byteCount: certificate.count) else { return .memory }
    guard block.count >= certificate.count, let start = block.baseAddress,
      UInt(bitPattern: start) & 15 == 0
    else {
      memory.free(block)
      return .memory
    }
    let pinnedBlock = UnsafeMutableRawBufferPointer(start: start, count: certificate.count)
    let pinned = UnsafeRawBufferPointer(pinnedBlock)
    // The copy itself is the first write of enrolment. The entire allocated
    // extent is owned until withdrawal, including allocator padding after the
    // certificate bytes, so all of it must be disjoint from the handoff it
    // reads and the root/bucket/catalog state enrolment later writes.
    let allocation = UnsafeRawBufferPointer(block)
    guard disjointRelocationInput(certificate, memory: block), store.inputDisjoint(allocation),
      catalog.inputDisjoint(allocation)
    else {
      memory.free(block)
      return .memory
    }
    pinnedBlock.copyMemory(from: certificate)
    // Enrollment is direct store insertion so the ownership bit is exact:
    // externally pinned roots are never returned to this allocator, while
    // this copy is returned exactly once if the root is later withdrawn.
    switch store.enrollOwnedCopy(pinned, as: signerClass, allocationCount: block.count) {
    case .enrolled:
      catalog.advanceEpoch()
      return .enrolled
    case .duplicate:
      memory.free(block)
      return .duplicate
    case .full:
      memory.free(block)
      return .full
    case .invalid:
      memory.free(block)
      return .invalid
    }
  }

  // MARK: Judgement

  /// Section 7.2 steps 1 and 2 of a framework for every process
  /// (`nativeImageSharedAdmission`). Nil when the kernel had no memory to
  /// judge with: nothing is known of the image.
  public func judgeShared<Memory: ImageJudgementMemory>(
    _ file: UnsafeRawBufferPointer, finalization: LoaderFinalizationEvidence?,
    memory: inout Memory
  ) -> LoaderExecutionAdmission? {
    judge(file, executable: false, processVScale: nil, finalization: finalization, memory: &memory)
  }

  /// Section 7.2 steps 1 and 2 of a process's executable, whose `svec`
  /// scale is `processVScale` (`nativeImageExecutionAdmission`). Nil when
  /// the kernel had no memory to judge with.
  public func judgeExecutable<Memory: ImageJudgementMemory>(
    _ file: UnsafeRawBufferPointer, processVScale: UInt8?,
    finalization: LoaderFinalizationEvidence?, memory: inout Memory
  ) -> LoaderExecutionAdmission? {
    judge(
      file, executable: true, processVScale: processVScale, finalization: finalization,
      memory: &memory)
  }

  private func judge<Memory: ImageJudgementMemory>(
    _ file: UnsafeRawBufferPointer, executable: Bool, processVScale: UInt8?,
    finalization: LoaderFinalizationEvidence?, memory: inout Memory
  ) -> LoaderExecutionAdmission? {
    // An image says itself whether it was finalized, by carrying note 6;
    // the signature covers the note either way.
    var finalized = false
    var structure = signingInspectionScratchCount(
      file, machine: machine, addressLimit: addressLimit, finalized: false,
      requiresEntry: executable)
    if structure == nil {
      finalized = true
      structure = signingInspectionScratchCount(
        file, machine: machine, addressLimit: addressLimit, finalized: true,
        requiresEntry: executable)
    }
    guard let structure, structure >= 0 else { return .refused(.invalid) }
    // An image whose envelope cannot be sized gets empty buffers, and the
    // admission's own answer for an envelope it cannot read.
    let sizes =
      inspectELF(
        file, target: machine, addressLimit: addressLimit, finalized: finalized,
        requiresEntry: executable, requiresLoaderRecords: true
      ).flatMap { nativeImageAuthenticationBufferSizes(file, image: $0) }
      ?? NativeImageAuthenticationBufferSizes(
        signingMessageBytes: 0, ed25519LeafCertificateBytes: 0, mldsa65LeafCertificateBytes: 0,
        rootCertificateBytes: 0, ed25519LeafSubjectBytes: 0, mldsa65LeafSubjectBytes: 0,
        chainWorkBytes: 0)

    var layout = JudgementLayout()
    let scratchAt = layout.take(BlakeCv.self, structure)
    let identityAt = layout.take(BlakeCv.self, 54)
    let mldsaAt = layout.take(Int32.self, 2048)
    let messageAt = layout.take(sizes.signingMessageBytes)
    let edLeafAt = layout.take(sizes.ed25519LeafCertificateBytes)
    let mlLeafAt = layout.take(sizes.mldsa65LeafCertificateBytes)
    let rootAt = layout.take(sizes.rootCertificateBytes)
    let edSubjectAt = layout.take(sizes.ed25519LeafSubjectBytes)
    let mlSubjectAt = layout.take(sizes.mldsa65LeafSubjectBytes)
    let workAAt = layout.take(sizes.chainWorkBytes)
    let workBAt = layout.take(sizes.chainWorkBytes)
    guard !layout.overflow else { return .refused(.invalid) }
    guard let block = memory.allocate(byteCount: layout.offset), block.count >= layout.offset,
      let start = block.baseAddress, UInt(bitPattern: start) & 15 == 0
    else { return nil }
    defer { memory.free(block) }

    func cvs(_ at: Int, _ count: Int) -> UnsafeMutableBufferPointer<BlakeCv> {
      let made = UnsafeMutableBufferPointer(
        start: (start + at).bindMemory(to: BlakeCv.self, capacity: count), count: count)
      made.initialize(repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))
      return made
    }
    func bytes(_ at: Int, _ count: Int) -> UnsafeMutableRawBufferPointer {
      let made = UnsafeMutableRawBufferPointer(start: start + at, count: count)
      made.initializeMemory(as: UInt8.self, repeating: 0)
      return made
    }
    let mldsa = UnsafeMutableBufferPointer(
      start: (start + mldsaAt).bindMemory(to: Int32.self, capacity: 2048), count: 2048)
    mldsa.initialize(repeating: 0)
    let scratch = cvs(scratchAt, structure)
    let workspace = NativeImageAuthenticationWorkspace(
      signingMessage: bytes(messageAt, sizes.signingMessageBytes),
      identityScratch: cvs(identityAt, 54),
      ed25519LeafCertificate: bytes(edLeafAt, sizes.ed25519LeafCertificateBytes),
      mldsa65LeafCertificate: bytes(mlLeafAt, sizes.mldsa65LeafCertificateBytes),
      rootCertificate: bytes(rootAt, sizes.rootCertificateBytes),
      ed25519LeafSubject: bytes(edSubjectAt, sizes.ed25519LeafSubjectBytes),
      mldsa65LeafSubject: bytes(mlSubjectAt, sizes.mldsa65LeafSubjectBytes),
      chainWorkA: bytes(workAAt, sizes.chainWorkBytes),
      chainWorkB: bytes(workBAt, sizes.chainWorkBytes), mldsaWork: mldsa)
    // Only this device's key is ever enrolled as `device`: the enroller
    // reads it from the device's own secure element.
    let context = LoaderSignerContext(
      installationKind: installationKind, deviceKeyIsThisDevice: true,
      developerMode: developerMode)
    if executable {
      return nativeImageExecutionAdmission(
        file, machine: machine, addressLimit: addressLimit, finalized: finalized,
        requiresEntry: true, architectureBaselineSupported: architectureBaselineSupported,
        trustedFeatures: trustedFeatures, processVScale: processVScale,
        authorizedEntitlements: authorizedEntitlements, currentTrain: train,
        revocations: revocations, at: now, signerContext: context,
        finalizationEvidence: finalization, scratch: scratch, authenticationWorkspace: workspace
      ) { store.signerClass(ofRoot: $0) }
    }
    return nativeImageSharedAdmission(
      file, machine: machine, addressLimit: addressLimit, finalized: finalized,
      requiresEntry: false, architectureBaselineSupported: architectureBaselineSupported,
      trustedFeatures: trustedFeatures, authorizedEntitlements: authorizedEntitlements,
      currentTrain: train, revocations: revocations, at: now, signerContext: context,
      finalizationEvidence: finalization, scratch: scratch, authenticationWorkspace: workspace
    ) { store.signerClass(ofRoot: $0) }
  }
}

/// Adds up the parts of a judgement's block, each aligned to 16 bytes.
private struct JudgementLayout {
  var offset = 0
  var overflow = false

  mutating func take(_ bytes: Int) -> Int {
    let at = offset
    let (rounded, carry) = bytes.addingReportingOverflow(15)
    let (end, over) = at.addingReportingOverflow(rounded & ~15)
    guard bytes >= 0, !carry, !over, !overflow else {
      overflow = true
      return 0
    }
    offset = end
    return at
  }

  mutating func take<T>(_ type: T.Type, _ count: Int) -> Int {
    let (bytes, over) = count.multipliedReportingOverflow(by: MemoryLayout<T>.stride)
    guard !over else {
      overflow = true
      return 0
    }
    return take(bytes)
  }
}
