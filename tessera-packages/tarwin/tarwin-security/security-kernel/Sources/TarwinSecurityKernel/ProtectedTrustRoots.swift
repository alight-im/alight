import KCore
import TarwinSecurity

// Image trust roots in protected pages (Tarwin.md sections 25.2 and 25.3
// rule 3). A root enrollment is authority, so the exact certificate bytes,
// its signer class and the hash index that finds it all live in the same
// read-only protected run as the other security records. Ordinary kernel
// memory holds no free chain or bucket whose corruption could create a
// second view of a root.
//
// The hash index is an acceleration structure only: every positive answer
// still compares the presented certificate byte for byte with the protected
// bytes. Enrollment writes a complete record in descending word order, so
// the header that makes it live is last, then links it at the head of its
// bucket. Withdrawal unlinks it first and clears the header before the rest
// of the record, preserving only the slot generation. Those visibility
// edges are explicit memory-ordering edges: release fences publish complete
// records and bucket links, acquire fences order dependent record reads,
// and sequential-consistency fences keep withdrawal and validation rereads
// on opposite sides of the operations they authenticate. Every chain node a
// lookup uses is decoded as one coherent incarnation; a node that vanishes
// or changes underneath the walk is mutation evidence and the walk restarts
// a bounded number of times from the bucket head. A positive reader then
// revalidates that exact generation and metadata after the byte comparison,
// so it sees the root before or after one of those transitions, never a
// partial certificate, a stale chain end or a later same-slot root mistaken
// for the first.

/// One boot-carried image trust root: immutable DER bytes and the signer
/// class they enroll. The buffer is evidence read by the boot boundary; it
/// is not copied by this value itself.
public struct ProtectedBootTrustRoot {
  public let certificate: UnsafeRawBufferPointer
  public let role: SigningRole

  public init(certificate: UnsafeRawBufferPointer, role: SigningRole) {
    self.certificate = certificate
    self.role = role
  }
}

/// Whether every boot-carried root is individually well formed and no two
/// inputs carry the same exact certificate bytes. This pure proof runs before
/// machine construction so duplicate input cannot become a partial post-write
/// failure inside the boundary.
func protectedBootTrustRootInputValid(
  _ roots: UnsafeBufferPointer<ProtectedBootTrustRoot>
) -> Bool {
  var index = 0
  while index < roots.count {
    let certificate = roots[index].certificate
    guard !certificate.isEmpty, certificate.baseAddress != nil,
      certificate.count <= ProtectedTrustRootLayout.maximumCertificateByteCount
    else { return false }
    var earlier = 0
    while earlier < index {
      let before = roots[earlier].certificate
      if before.count == certificate.count {
        var difference: UInt8 = 0
        for byte in 0..<certificate.count {
          difference |= before[byte] ^ certificate[byte]
        }
        if difference == 0 { return false }
      }
      earlier += 1
    }
    index += 1
  }
  return true
}

/// Layout of the protected image trust-root region.
///
/// Every root slot is fixed size: eight metadata words followed by enough
/// words for the canonical maximum certificate byte count. Word two of the
/// metadata is the slot generation, preserved across withdrawal; words three,
/// four, five and seven are zero in a live record. Certificate bytes are
/// packed little-endian into words, with zero padding after the stored
/// count. Buckets occupy the first words of the region and contain zero or
/// one plus a slot number. The bucket count is the least power of two not
/// smaller than the root capacity, matching the fixed-power-of-two index of
/// the loader's trust store without making capacity a second boot policy.
public struct ProtectedTrustRootLayout: Equatable, Sendable {
  /// Largest root certificate one slot can hold. This is the same root-DER
  /// bound as the platform-key enrollment record; larger certificate input
  /// is malformed for kernel trust enrollment rather than truncated.
  public static let maximumCertificateByteCount = 8192

  /// Eight metadata words plus the 1,024 words of the maximum certificate.
  public static let recordWordCount = 8 + maximumCertificateByteCount / 8

  public let rootCapacity: Int
  public let bucketCount: Int
  /// Words occupied by buckets and all root slots, before rounding the
  /// containing region to whole pages.
  public let wordCount: Int

  public init?(rootCapacity: Int) {
    guard rootCapacity > 0 else { return nil }
    var buckets = 1
    while buckets < rootCapacity {
      let next = buckets.multipliedReportingOverflow(by: 2)
      guard !next.overflow else { return nil }
      buckets = next.partialValue
    }
    let records = rootCapacity.multipliedReportingOverflow(by: Self.recordWordCount)
    let total = records.partialValue.addingReportingOverflow(buckets)
    guard !records.overflow, !total.overflow else { return nil }
    self.rootCapacity = rootCapacity
    bucketCount = buckets
    wordCount = total.partialValue
  }

  public func bucketWord(forHash hash: UInt64) -> Int {
    Int(hash & UInt64(bucketCount - 1))
  }

  public func firstWord(ofSlot slot: Int) -> Int? {
    guard slot >= 0, slot < rootCapacity else { return nil }
    return bucketCount + slot * Self.recordWordCount
  }
}

/// The exact result of enrolling one root certificate in protected storage.
/// Policy failures are write-nothing. `.storeFailed` after mutation begins
/// is fatal gate evidence, as it is for every protected record; the gate's
/// ordering keeps the incomplete record from being live authority.
public enum ProtectedTrustRootEnrollment: Equatable, Sendable {
  case enrolled(slot: Int)
  case duplicate
  case noStorage
  case malformedCertificate
  case certificateTooLarge
  case protectedRunUnprovable
  case inputOverlapsProtectedRun
  case inputOverlapsControlMemory
  case corruptStore
  case full
  case storeFailed(GatedWriteOutcome)
}

extension ProtectedTrustRootEnrollment: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .storeFailed(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    guard case .storeFailed(.aliasOpenFailed) = self else { return self }
    return .storeFailed(.aliasCloseFailed)
  }
}

/// The exact result of withdrawing one root certificate.
public enum ProtectedTrustRootWithdrawal: Equatable, Sendable {
  case withdrawn
  case notEnrolled
  case malformedCertificate
  case certificateTooLarge
  case protectedRunUnprovable
  case inputOverlapsProtectedRun
  case inputOverlapsControlMemory
  case corruptStore
  case storeFailed(GatedWriteOutcome)
}

extension ProtectedTrustRootWithdrawal: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .storeFailed(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    guard case .storeFailed(.aliasOpenFailed) = self else { return self }
    return .storeFailed(.aliasCloseFailed)
  }
}

private enum ProtectedTrustSlotState: Equatable {
  case empty
  case enrolled(ProtectedTrustSlotRecord)
  case corrupt
}

/// One initial decode plus three bounded retries. A live writer clears or
/// replaces only one small fixed record; persistent instability is corruption
/// or continuous mutation evidence and fails closed rather than spinning in a
/// lock-free reader.
private let protectedTrustSlotReadAttempts = 4

/// One initial chain walk plus three bounded restarts after mutation evidence.
private let protectedTrustRootLookupAttempts = 4

private enum ProtectedTrustRootLookupPass {
  case enrolled(SigningRole)
  case notEnrolled
  case retry
  case corrupt
}

private struct ProtectedTrustSlotRecord: Equatable {
  let role: SigningRole
  let byteCount: Int
  let hash: UInt64
  /// One more than the number of roots this slot had enrolled before it.
  /// The word is preserved by withdrawal, so a lock-free reader can never
  /// mistake a later root in the same slot for the one it began reading.
  let generation: UInt64
  /// Zero at the end of a bucket chain, otherwise one plus the next slot.
  let chain: UInt64
}

@inline(__always)
private func trustRoleByte(_ role: SigningRole) -> UInt8 {
  switch role {
  case .release: return 0
  case .device: return 1
  case .developer: return 2
  case .enrolledPlatform: return 3
  }
}

@inline(__always)
private func trustRole(forByte byte: UInt8) -> SigningRole? {
  switch byte {
  case 0: return .release
  case 1: return .device
  case 2: return .developer
  case 3: return .enrolledPlatform
  default: return nil
  }
}

/// The same FNV-1a-shaped index hash as the loader's trust store. This is
/// not authentication: a positive answer requires the complete byte-for-byte
/// certificate comparison below.
@inline(__always)
private func trustRootHash(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
  var hash: UInt64 = 0xcbf2_9ce4_8422_2325
  for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
  return hash ^ (hash >> 29)
}

extension KernelProtectedData {
  public var trustRootCapacity: Int { layout.trustRootCapacity }

  @inline(__always)
  private func trustCertificateByte(first: Int, index: Int) -> UInt8 {
    let relative = 8 + index / 8
    let word = trustRootPages.load(first + relative)
    return UInt8(truncatingIfNeeded: word >> UInt64((index % 8) * 8))
  }

  private func trustSlotState(_ slot: Int) -> ProtectedTrustSlotState {
    guard let trustLayout = layout.trustRootLayout,
      let first = trustLayout.firstWord(ofSlot: slot)
    else { return .corrupt }
    let head = trustRootPages.load(first)
    if head == 0 { return .empty }
    // A live header publishes every metadata and certificate word written
    // before it. Do not let those reads move ahead of the header load on a
    // weakly ordered architecture.
    kernelMemoryFenceAcquire()
    guard UInt8(truncatingIfNeeded: head) == 1,
      let role = trustRole(forByte: UInt8(truncatingIfNeeded: head >> 8)),
      head >> 16 & 0xFFFF == 0
    else { return .corrupt }
    let byteCountBits = head >> 32
    guard byteCountBits <= UInt64(Int.max) else { return .corrupt }
    let byteCount = Int(byteCountBits)
    guard byteCount > 0,
      byteCount <= ProtectedTrustRootLayout.maximumCertificateByteCount,
      trustRootPages.load(first + 3) == 0,
      trustRootPages.load(first + 4) == 0,
      trustRootPages.load(first + 5) == 0,
      trustRootPages.load(first + 7) == 0
    else { return .corrupt }
    let generation = trustRootPages.load(first + 2)
    let chain = trustRootPages.load(first + 6)
    guard generation != 0, chain <= UInt64(trustLayout.rootCapacity) else { return .corrupt }
    return .enrolled(
      ProtectedTrustSlotRecord(
        role: role, byteCount: byteCount, hash: trustRootPages.load(first + 1),
        generation: generation, chain: chain))
  }

  /// Decode one slot as one coherent incarnation. A single ordered copy can
  /// otherwise be torn across withdrawal: the header may come from the live
  /// record while the chain word is already erased, making a live predecessor
  /// look like the end of the bucket. The validation copy is fenced after the
  /// first copy. Equality is incarnation evidence because withdrawal never
  /// returns a slot to live and re-enrollment advances the generation; a
  /// mutation interleaving the copies therefore cannot produce the same
  /// complete record. Persistent mutation or corruption is bounded no-answer
  /// evidence rather than a reader spin.
  private func coherentTrustSlotState(_ slot: Int) -> ProtectedTrustSlotState {
    var attempt = 0
    while attempt < protectedTrustSlotReadAttempts {
      let first = trustSlotState(slot)
      kernelMemoryFenceSeqCst()
      let second = trustSlotState(slot)
      if first == second { return first }
      attempt += 1
    }
    return .corrupt
  }

  /// Constant-time equality over the certificate length. The length itself
  /// is public certificate shape; byte positions never change the amount of
  /// comparison work.
  private func trustCertificateBytesMatch(
    first: Int, byteCount: Int, certificate: UnsafeRawBufferPointer
  ) -> Bool {
    guard byteCount == certificate.count else { return false }
    var difference: UInt8 = 0
    for index in 0..<certificate.count {
      difference |= trustCertificateByte(first: first, index: index) ^ certificate[index]
    }
    return difference == 0
  }

  private func trustCertificateMatches(
    first: Int, record: ProtectedTrustSlotRecord, certificate: UnsafeRawBufferPointer,
    hash: UInt64
  ) -> Bool {
    record.hash == hash
      && trustCertificateBytesMatch(
        first: first, byteCount: record.byteCount, certificate: certificate)
  }

  /// Walk one bucket once. Every node is decoded as one coherent incarnation
  /// before its chain or certificate evidence is used. An empty node reached
  /// from a chain is mutation or corruption evidence: a consistent chain never
  /// names an empty slot. The walk therefore restarts at the bucket head
  /// rather than treating a torn erased chain word as the end of the chain;
  /// this is what keeps withdrawal of an unrelated predecessor from hiding a
  /// later root that remains enrolled.
  private func trustRootLookupPass(
    certificate: UnsafeRawBufferPointer, hash: UInt64, trustLayout: ProtectedTrustRootLayout
  ) -> ProtectedTrustRootLookupPass {
    var encoded = trustRootPages.load(trustLayout.bucketWord(forHash: hash))
    // The bucket head is the publication edge of a complete enrollment. Its
    // acquire half must precede the record reads the link leads to.
    kernelMemoryFenceAcquire()
    var steps = 0
    while encoded != 0, steps < trustLayout.rootCapacity {
      guard encoded <= UInt64(trustLayout.rootCapacity) else { return .corrupt }
      let slot = Int(encoded - 1)
      guard let first = trustLayout.firstWord(ofSlot: slot) else { return .corrupt }
      switch coherentTrustSlotState(slot) {
      case .enrolled(let record):
        if trustCertificateMatches(
          first: first, record: record, certificate: certificate, hash: hash)
        {
          // The bytes are immutable only while exactly this generation of the
          // slot remains live. Re-decoding after the comparison proves the
          // comparison did not span withdrawal or a withdrawal/re-enrollment
          // ABA in the same slot; if it did, this answer is no evidence and
          // lookup retries rather than returning bytes cleared or replaced
          // underneath it. The validation reread itself must remain after the
          // comparison it authenticates; otherwise a weakly ordered processor
          // could prove the old generation before reading replacement bytes.
          kernelMemoryFenceSeqCst()
          guard case .enrolled(let still) = coherentTrustSlotState(slot), still == record
          else { return .retry }
          return .enrolled(record.role)
        }
        encoded = record.chain
        steps += 1
      case .empty:
        // A chain belonging to one consistent instant cannot contain an
        // empty slot. The reader either copied the link before a withdrawal
        // and the slot afterwards, or the protected words are corrupt. Both
        // are answered by a bounded fresh walk, never by treating the copied
        // zero chain of the erased record as proof that later roots are absent.
        return .retry
      case .corrupt:
        return .corrupt
      }
    }
    return .notEnrolled
  }

  /// The signer class of the exact root bytes, or nil when they are not
  /// enrolled. Lookup follows the protected hash bucket, but a positive
  /// answer is always decided by the complete protected certificate bytes.
  /// Chain traversal is bounded by the fixed root capacity, and mutation
  /// evidence restarts it at most a fixed number of times, so corrupt or
  /// continuously changing protected metadata cannot turn a query into an
  /// unbounded walk and cannot hide a root that remains enrolled.
  public func trustRootClass(ofRoot certificate: UnsafeRawBufferPointer) -> SigningRole? {
    guard let trustLayout = layout.trustRootLayout,
      !certificate.isEmpty, certificate.baseAddress != nil,
      certificate.count <= ProtectedTrustRootLayout.maximumCertificateByteCount
    else { return nil }
    let hash = trustRootHash(certificate)
    var attempt = 0
    while attempt < protectedTrustRootLookupAttempts {
      switch trustRootLookupPass(
        certificate: certificate, hash: hash, trustLayout: trustLayout)
      {
      case .enrolled(let role):
        return role
      case .notEnrolled, .corrupt:
        return nil
      case .retry:
        attempt += 1
      }
    }
    return nil
  }

  private func writeProtectedTrustWord(
    writer: inout GatedWriter, word: Int, value: UInt64
  ) -> GatedWriteOutcome {
    writer.write(
      validate: { true },
      maskInterrupts: { trustRootPages.maskInterrupts() },
      openAlias: { trustRootPages.openAlias(forWord: word) },
      writeBytes: { trustRootPages.store(word, value) },
      closeAlias: { trustRootPages.closeAlias() },
      unmaskInterrupts: { trustRootPages.unmaskInterrupts($0) })
  }

  @inline(__always)
  private func trustRecordWord(
    _ relative: Int, certificate: UnsafeRawBufferPointer, hash: UInt64,
    role: SigningRole, generation: UInt64, chain: UInt64
  ) -> UInt64 {
    switch relative {
    case 0:
      return 1 | UInt64(trustRoleByte(role)) << 8 | UInt64(certificate.count) << 32
    case 1:
      return hash
    case 2:
      return generation
    case 6:
      return chain
    case 3, 4, 5, 7:
      return 0
    default:
      let firstByte = (relative - 8) * 8
      var value = UInt64(0)
      for lane in 0..<8 {
        let byte = firstByte + lane
        if byte < certificate.count {
          value |= UInt64(certificate[byte]) << UInt64(lane * 8)
        }
      }
      return value
    }
  }

  /// Write one complete enrollment record in descending word order. The
  /// header word is therefore the record's last store; until it lands the
  /// slot remains empty whatever certificate or chain words were written.
  /// Each batch is confined to one page because the gate opens one page on
  /// a CPU at a time.
  private func writeProtectedTrustEnrollmentRecord(
    writer: inout GatedWriter, first: Int, certificate: UnsafeRawBufferPointer,
    hash: UInt64, role: SigningRole, generation: UInt64, chain: UInt64
  ) -> GatedWriteOutcome {
    var end = first + ProtectedTrustRootLayout.recordWordCount - 1
    while true {
      let pageStart = end - end % port.pageWordCount
      let start = pageStart > first ? pageStart : first
      let outcome = writer.write(
        validate: { true },
        maskInterrupts: { trustRootPages.maskInterrupts() },
        openAlias: { trustRootPages.openAlias(forWord: end) },
        writeBytes: {
          var word = end
          while true {
            let value = trustRecordWord(
              word - first, certificate: certificate, hash: hash, role: role,
              generation: generation, chain: chain)
            if word == first {
              // The header is the live edge. Every certificate, hash,
              // generation and chain word written above must be visible
              // before it can be observed.
              kernelMemoryFenceRelease()
            }
            if !trustRootPages.store(word, value) { return false }
            if word == start { break }
            word -= 1
          }
          return true
        },
        closeAlias: { trustRootPages.closeAlias() },
        unmaskInterrupts: { trustRootPages.unmaskInterrupts($0) })
      guard outcome == .written else { return outcome }
      if start == first { return .written }
      end = start - 1
    }
  }

  /// Clear a record in ascending word order. The header is first, so the
  /// root stops being reachable as live authority before certificate bytes
  /// or chain metadata are erased.
  private func clearProtectedTrustRecord(
    writer: inout GatedWriter, first: Int, preservingGeneration generation: UInt64
  ) -> GatedWriteOutcome {
    let last = first + ProtectedTrustRootLayout.recordWordCount - 1
    var position = first
    while position <= last {
      let pageOffset = position % port.pageWordCount
      let pageRemaining = port.pageWordCount - pageOffset
      let batchEnd = position + pageRemaining - 1 < last
        ? position + pageRemaining - 1
        : last
      let outcome = writer.write(
        validate: { true },
        maskInterrupts: { trustRootPages.maskInterrupts() },
        openAlias: { trustRootPages.openAlias(forWord: position) },
        writeBytes: {
          var word = position
          while word <= batchEnd {
            let value = word == first + 2 ? generation : UInt64(0)
            if !trustRootPages.store(word, value) { return false }
            if word == first {
              // Clearing the header is withdrawal of authority. Erasure of
              // the certificate and chain words must not move ahead of it.
              kernelMemoryFenceSeqCst()
            }
            word += 1
          }
          return true
        },
        closeAlias: { trustRootPages.closeAlias() },
        unmaskInterrupts: { trustRootPages.unmaskInterrupts($0) })
      guard outcome == .written else { return outcome }
      position = batchEnd + 1
    }
    return .written
  }

  /// Enroll the exact DER bytes of one image-trust root as `role`.
  ///
  /// The certificate is copied into protected storage under the slot's next
  /// generation. It is not enough for
  /// the input merely to be pinned during the call: because the protected
  /// writes and the copy interleave, input overlapping the protected run is
  /// refused before the first write. Input overlapping the protected-data
  /// lock state or this CPU's writer is likewise refused because taking the
  /// store lock would overwrite it before the copy. Duplicate detection is
  /// exact byte equality, never hash equality alone. A successful enrollment
  /// is visible only when the bucket head store lands after the complete
  /// record.
  public func enrollTrustRoot(
    _ certificate: UnsafeRawBufferPointer, as role: SigningRole
  ) -> ProtectedTrustRootEnrollment {
    guard let trustLayout = layout.trustRootLayout else { return .noStorage }
    guard !certificate.isEmpty, certificate.baseAddress != nil else {
      return .malformedCertificate
    }
    guard certificate.count <= ProtectedTrustRootLayout.maximumCertificateByteCount else {
      return .certificateTooLarge
    }
    guard let protectedRun = port.protectedRunBytes else { return .protectedRunUnprovable }
    guard memoryRegionsDisjoint(
      protectedRun.baseAddress, protectedRun.count,
      certificate.baseAddress, certificate.count)
    else { return .inputOverlapsProtectedRun }
    guard !inputOverlapsProtectedControlMemory(certificate) else {
      return .inputOverlapsControlMemory
    }

    return store { writer, _ in
      let hash = trustRootHash(certificate)
      var emptySlot: Int? = nil
      var slot = 0
      while slot < trustLayout.rootCapacity {
        switch trustSlotState(slot) {
        case .empty:
          if emptySlot == nil { emptySlot = slot }
        case .enrolled(let record):
          guard let first = trustLayout.firstWord(ofSlot: slot) else { return .corruptStore }
          if trustCertificateBytesMatch(
            first: first, byteCount: record.byteCount, certificate: certificate)
          {
            // The byte equality is authoritative even when corruption has
            // damaged only the hash index metadata: re-enrolling the same
            // bytes under another class would let that corruption grant new
            // authority. Correct metadata is a duplicate; incorrect metadata
            // is corrupt fail-closed store evidence.
            return record.hash == hash ? .duplicate : .corruptStore
          }
        case .corrupt:
          return .corruptStore
        }
        slot += 1
      }
      guard let target = emptySlot, let first = trustLayout.firstWord(ofSlot: target)
      else { return .full }

      let bucket = trustLayout.bucketWord(forHash: hash)
      let head = trustRootPages.load(bucket)
      guard head <= UInt64(trustLayout.rootCapacity) else { return .corruptStore }
      if head != 0 {
        guard case .enrolled = trustSlotState(Int(head - 1)) else { return .corruptStore }
      }

      let generation = trustRootPages.load(first + 2)
      guard generation != UInt64.max else { return .full }
      var outcome = writeProtectedTrustEnrollmentRecord(
        writer: &writer, first: first, certificate: certificate,
        hash: hash, role: role, generation: generation + 1, chain: head)
      guard outcome == .written else { return .storeFailed(outcome) }
      // Linking the bucket publishes the complete record. Keep every record
      // store before this visibility edge on weakly ordered memory.
      kernelMemoryFenceRelease()
      outcome = writeProtectedTrustWord(
        writer: &writer, word: bucket, value: UInt64(target + 1))
      guard outcome == .written else { return .storeFailed(outcome) }
      return .enrolled(slot: target)
    }
  }

  /// Withdraw the exact enrolled root bytes. A root that was never enrolled
  /// is `.notEnrolled` and writes nothing. Withdrawal first rewrites the
  /// bucket or predecessor chain around the record, which is the operation's
  /// visibility edge for lock-free readers, and only then clears the record
  /// header and body.
  public func withdrawTrustRoot(
    _ certificate: UnsafeRawBufferPointer
  ) -> ProtectedTrustRootWithdrawal {
    guard let trustLayout = layout.trustRootLayout else { return .notEnrolled }
    guard !certificate.isEmpty, certificate.baseAddress != nil else {
      return .malformedCertificate
    }
    guard certificate.count <= ProtectedTrustRootLayout.maximumCertificateByteCount else {
      return .certificateTooLarge
    }
    guard let protectedRun = port.protectedRunBytes else { return .protectedRunUnprovable }
    guard memoryRegionsDisjoint(
      protectedRun.baseAddress, protectedRun.count,
      certificate.baseAddress, certificate.count)
    else { return .inputOverlapsProtectedRun }
    guard !inputOverlapsProtectedControlMemory(certificate) else {
      return .inputOverlapsControlMemory
    }

    return store { writer, _ in
      let hash = trustRootHash(certificate)
      var target: Int? = nil
      var targetRecord: ProtectedTrustSlotRecord? = nil
      var slot = 0
      while slot < trustLayout.rootCapacity {
        switch trustSlotState(slot) {
        case .empty:
          break
        case .enrolled(let record):
          guard let first = trustLayout.firstWord(ofSlot: slot) else { return .corruptStore }
          if trustCertificateBytesMatch(
            first: first, byteCount: record.byteCount, certificate: certificate)
          {
            guard target == nil, record.hash == hash else { return .corruptStore }
            target = slot
            targetRecord = record
          }
        case .corrupt:
          return .corruptStore
        }
        slot += 1
      }
      guard let target, let targetRecord else { return .notEnrolled }

      let bucket = trustLayout.bucketWord(forHash: hash)
      var encoded = trustRootPages.load(bucket)
      var predecessor: Int? = nil
      var steps = 0
      while encoded != 0, steps < trustLayout.rootCapacity {
        guard encoded <= UInt64(trustLayout.rootCapacity) else { return .corruptStore }
        let current = Int(encoded - 1)
        guard trustLayout.firstWord(ofSlot: current) != nil,
          case .enrolled(let currentRecord) = trustSlotState(current)
        else { return .corruptStore }
        if current == target {
          let next = targetRecord.chain
          let unlinkWord: Int
          if let previous = predecessor {
            guard let previousFirst = trustLayout.firstWord(ofSlot: previous)
            else { return .corruptStore }
            unlinkWord = previousFirst + 6
          } else {
            unlinkWord = bucket
          }
          var outcome = writeProtectedTrustWord(
            writer: &writer, word: unlinkWord, value: next)
          guard outcome == .written else { return .storeFailed(outcome) }
          // The unlink is withdrawal's visibility edge. Record erasure may
          // not become visible ahead of it on a weakly ordered machine.
          kernelMemoryFenceSeqCst()
          guard let targetFirst = trustLayout.firstWord(ofSlot: target)
          else { return .corruptStore }
          outcome = clearProtectedTrustRecord(
            writer: &writer, first: targetFirst,
            preservingGeneration: targetRecord.generation)
          guard outcome == .written else { return .storeFailed(outcome) }
          return .withdrawn
        }
        predecessor = current
        encoded = currentRecord.chain
        steps += 1
      }
      return .corruptStore
    }
  }
}
