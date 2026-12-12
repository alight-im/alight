import KCore
import TarwinSecurity

// Train revocation state in protected pages (Tarwin.md sections 25.2 and
// 25.3 rule 4). The canonical signed TRV1 member is copied into the
// protected region byte-for-byte, packed little-endian into its 64-bit
// words after one validity word. That word is zero whenever no complete
// member is installed. Installation clears it before the body and writes
// the exact byte count last, so a partial or failed mutation reads as no
// revocation evidence rather than as a truncated list that could widen or
// forget authority.

private enum ProtectedRevocationState {
  case empty
  case installed(ProtectedRevocationShape)
  case corrupt
}

private struct ProtectedRevocationShape {
  let byteCount: Int
  let train: TarwinTrainVersion
  let buildIdentifierCount: Int
  let serialCount: Int
  let serialsStart: Int
}

/// The exact result of installing or replacing the protected train
/// revocation member. Validation refusals happen before the first protected
/// write. `.storeFailed` after mutation begins is fatal update evidence:
/// the validity word has already been cleared, so lookups fail closed, and
/// the composition must not continue as if either the old or new list were
/// intact.
public enum ProtectedRevocationInstallation: Equatable, Sendable {
  case installed(train: TarwinTrainVersion)
  case noStorage
  case malformedUpdate
  case updateTooLarge
  case protectedRunUnprovable
  case inputOverlapsProtectedRun
  case inputOverlapsControlMemory
  case currentCorrupt
  case rollbackOrNotMonotone
  case storeFailed(GatedWriteOutcome)
}

extension ProtectedRevocationInstallation: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .storeFailed(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    guard case .storeFailed(.aliasOpenFailed) = self else { return self }
    return .storeFailed(.aliasCloseFailed)
  }
}

@inline(__always)
private func revocationWireRoleByte(_ role: SigningRole) -> UInt8 {
  switch role {
  case .release: return 0
  case .device: return 1
  case .developer: return 2
  case .enrolledPlatform: return 3
  }
}

@inline(__always)
private func revocationRawLe64(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
  var value = UInt64(0)
  for index in 0..<8 {
    value |= UInt64(bytes[at + index]) << UInt64(index * 8)
  }
  return value
}

extension KernelProtectedData {
  /// Bytes available for one complete canonical TRV1 member. Word zero of
  /// the revocation region is the validity word and is never member bytes.
  public var revocationByteCapacity: Int {
    guard layout.revocationWordCount > 0 else { return 0 }
    return layout.revocationWordCount * 8 - 8
  }

  @inline(__always)
  private func revocationByte(at index: Int) -> UInt8 {
    let word = revocationPages.load(1 + index / 8)
    return UInt8(truncatingIfNeeded: word >> UInt64((index % 8) * 8))
  }

  @inline(__always)
  private func revocationLe32(at index: Int) -> UInt32 {
    UInt32(revocationByte(at: index))
      | UInt32(revocationByte(at: index + 1)) << 8
      | UInt32(revocationByte(at: index + 2)) << 16
      | UInt32(revocationByte(at: index + 3)) << 24
  }

  @inline(__always)
  private func revocationLe64(at index: Int) -> UInt64 {
    var value = UInt64(0)
    for lane in 0..<8 {
      value |= UInt64(revocationByte(at: index + lane)) << UInt64(lane * 8)
    }
    return value
  }

  /// The self-describing state of the validity word and fixed TRV1 header.
  /// Canonical entry ordering is established by the validating installation
  /// boundary, exactly as record-table transition shape is established by
  /// the other protected writers; readers do not rescan the whole list.
  private func revocationState() -> ProtectedRevocationState {
    guard layout.revocationWordCount > 0 else { return .empty }
    let countWord = revocationPages.load(0)
    if countWord == 0 { return .empty }
    guard countWord <= UInt64(Int.max) else { return .corrupt }
    let byteCount = Int(countWord)
    guard byteCount >= RevocationWireList.headerBytes,
      byteCount <= revocationByteCapacity
    else { return .corrupt }

    guard revocationByte(at: 0) == 0x54, revocationByte(at: 1) == 0x52,
      revocationByte(at: 2) == 0x56, revocationByte(at: 3) == 0x31,
      revocationByte(at: 7) == 0, revocationLe32(at: 16) == 0,
      let train = TarwinTrainVersion(
        year: revocationByte(at: 4), month: revocationByte(at: 5),
        week: revocationByte(at: 6))
    else { return .corrupt }

    let buildCount = Int(revocationLe32(at: 8))
    let serialCount = Int(revocationLe32(at: 12))
    let buildBytes = buildCount.multipliedReportingOverflow(
      by: RevocationWireList.buildIdentifierBytes)
    let serialBytes = serialCount.multipliedReportingOverflow(
      by: RevocationWireList.serialRecordBytes)
    let buildsEnd = RevocationWireList.headerBytes.addingReportingOverflow(
      buildBytes.partialValue)
    let total = buildsEnd.partialValue.addingReportingOverflow(serialBytes.partialValue)
    guard !buildBytes.overflow, !serialBytes.overflow, !buildsEnd.overflow,
      !total.overflow, total.partialValue == byteCount
    else { return .corrupt }
    return .installed(
      ProtectedRevocationShape(
        byteCount: byteCount, train: train, buildIdentifierCount: buildCount,
        serialCount: serialCount, serialsStart: buildsEnd.partialValue))
  }

  /// The train of the complete installed revocation member, or nil when
  /// none is installed or the protected header is not one valid member.
  public var installedRevocationTrain: TarwinTrainVersion? {
    guard case .installed(let shape) = revocationState() else { return nil }
    return shape.train
  }

  @inline(__always)
  private func compareProtectedBuild(at protectedAt: Int, raw: UnsafeRawBufferPointer) -> Int {
    for word in 0..<4 {
      let left = revocationLe64(at: protectedAt + word * 8)
      let right = revocationRawLe64(raw, word * 8)
      if left < right { return -1 }
      if left > right { return 1 }
    }
    return 0
  }

  /// Binary-search the protected canonical build identifiers. Malformed
  /// candidate length or absent/corrupt protected state is a negative
  /// answer, never a partial comparison.
  public func revocationBuildIdentifierRevoked(_ identifier: UnsafeRawBufferPointer) -> Bool {
    guard identifier.count == RevocationWireList.buildIdentifierBytes,
      case .installed(let shape) = revocationState()
    else { return false }
    var low = 0
    var high = shape.buildIdentifierCount
    while low < high {
      let mid = low + (high - low) / 2
      let at = RevocationWireList.headerBytes + mid * RevocationWireList.buildIdentifierBytes
      let comparison = compareProtectedBuild(at: at, raw: identifier)
      if comparison < 0 {
        low = mid + 1
      } else if comparison > 0 {
        high = mid
      } else {
        return true
      }
    }
    return false
  }

  @inline(__always)
  private func compareProtectedSerial(
    at protectedAt: Int, role: SigningRole, serial: UnsafeRawBufferPointer
  ) -> Int {
    let leftRole = revocationByte(at: protectedAt)
    let rightRole = revocationWireRoleByte(role)
    if leftRole != rightRole { return leftRole < rightRole ? -1 : 1 }
    let leftLength = Int(revocationByte(at: protectedAt + 1))
    if leftLength != serial.count { return leftLength < serial.count ? -1 : 1 }
    for index in 0..<leftLength {
      let left = revocationByte(at: protectedAt + 4 + index)
      let right = serial[index]
      if left != right { return left < right ? -1 : 1 }
    }
    return 0
  }

  /// Binary-search one certificate serial in the protected canonical
  /// revocation member. The candidate remains image-owned immutable input;
  /// no fixed or heap copy is made.
  public func revocationSerialRevoked(role: SigningRole, serial: UnsafeRawBufferPointer) -> Bool {
    guard (1...20).contains(serial.count), case .installed(let shape) = revocationState()
    else { return false }
    var low = 0
    var high = shape.serialCount
    while low < high {
      let mid = low + (high - low) / 2
      let at = shape.serialsStart + mid * RevocationWireList.serialRecordBytes
      let comparison = compareProtectedSerial(at: at, role: role, serial: serial)
      if comparison < 0 {
        low = mid + 1
      } else if comparison > 0 {
        high = mid
      } else {
        return true
      }
    }
    return false
  }

  private func updateContainsProtectedBuild(
    _ update: RevocationWireList, protectedAt: Int
  ) -> Bool {
    var low = 0
    var high = update.buildIdentifierCount
    while low < high {
      let mid = low + (high - low) / 2
      guard let candidate = update.buildIdentifierBytes(at: mid) else { return false }
      // The helper's left side is a protected entry; here the protected
      // bytes are the needle and the update entry is the list midpoint.
      let comparison = -compareProtectedBuild(at: protectedAt, raw: candidate)
      if comparison < 0 {
        low = mid + 1
      } else if comparison > 0 {
        high = mid
      } else {
        return true
      }
    }
    return false
  }

  private func updateContainsProtectedSerial(
    _ update: RevocationWireList, protectedAt: Int
  ) -> Bool {
    var low = 0
    var high = update.serialCount
    while low < high {
      let mid = low + (high - low) / 2
      guard let candidate = update.serialBytes(at: mid) else { return false }
      // As with build identifiers, invert the needle-versus-midpoint
      // comparison for the update list's ordering.
      let comparison = -compareProtectedSerial(
        at: protectedAt, role: candidate.role, serial: candidate.bytes)
      if comparison < 0 {
        low = mid + 1
      } else if comparison > 0 {
        high = mid
      } else {
        return true
      }
    }
    return false
  }

  /// The monotone train-update rule, evaluated directly between the
  /// protected current member and the validated immutable update. Every
  /// current entry is binary-searched in the update without copying either
  /// population into a heap representation.
  private func protectedRevocationUpdatePermitted(
    current shape: ProtectedRevocationShape, update: RevocationWireList
  ) -> Bool {
    guard update.train >= shape.train else { return false }
    for index in 0..<shape.buildIdentifierCount {
      let at = RevocationWireList.headerBytes + index * RevocationWireList.buildIdentifierBytes
      guard updateContainsProtectedBuild(update, protectedAt: at) else { return false }
    }
    for index in 0..<shape.serialCount {
      let at = shape.serialsStart + index * RevocationWireList.serialRecordBytes
      guard updateContainsProtectedSerial(update, protectedAt: at) else { return false }
    }
    return true
  }

  private func writeProtectedRevocationWord(
    writer: inout GatedWriter, word: Int, value: UInt64
  ) -> GatedWriteOutcome {
    writer.write(
      validate: { true },
      maskInterrupts: { revocationPages.maskInterrupts() },
      openAlias: { revocationPages.openAlias(forWord: word) },
      writeBytes: { revocationPages.store(word, value) },
      closeAlias: { revocationPages.closeAlias() },
      unmaskInterrupts: { revocationPages.unmaskInterrupts($0) })
  }

  /// Write the canonical member body in page-sized batches. The validity
  /// word is already clear; padding lanes in the final partial word are
  /// zero and are outside the member because the stored byte count excludes
  /// them.
  private func writeProtectedRevocationBody(
    writer: inout GatedWriter, bytes: UnsafeRawBufferPointer
  ) -> GatedWriteOutcome {
    let dataWordCount = bytes.count / 8 + (bytes.count % 8 == 0 ? 0 : 1)
    let endWord = 1 + dataWordCount
    var firstWord = 1
    while firstWord < endWord {
      let page = firstWord / port.pageWordCount
      var pageEnd = (page + 1) * port.pageWordCount
      if pageEnd > endWord { pageEnd = endWord }
      let outcome = writer.write(
        validate: { true },
        maskInterrupts: { revocationPages.maskInterrupts() },
        openAlias: { revocationPages.openAlias(forWord: firstWord) },
        writeBytes: {
          var word = firstWord
          while word < pageEnd {
            let firstByte = (word - 1) * 8
            var value = UInt64(0)
            for lane in 0..<8 {
              let byte = firstByte + lane
              if byte < bytes.count {
                value |= UInt64(bytes[byte]) << UInt64(lane * 8)
              }
            }
            if !revocationPages.store(word, value) { return false }
            word += 1
          }
          return true
        },
        closeAlias: { revocationPages.closeAlias() },
        unmaskInterrupts: { revocationPages.unmaskInterrupts($0) })
      guard outcome == .written else { return outcome }
      firstWord = pageEnd
    }
    return .written
  }

  /// Install or replace the machine's train revocation member in protected
  /// storage. `bytes` must be the complete authenticated canonical TRV1
  /// member and remain immutable for the call. The update is validated and
  /// proved monotone against the complete current member under the same
  /// protected-data store lock as the mutation, so no other protected
  /// revocation installation can interleave with the proof.
  ///
  /// The validity word is cleared before the body and written with the exact
  /// byte count only after every body word lands. Lock-free readers therefore
  /// see either the previously complete member or no member during the copy,
  /// never a shortened or mixed list presented as valid. A gate failure after
  /// mutation begins is fatal update evidence rather than rollback.
  public func installRevocations(
    _ bytes: UnsafeRawBufferPointer
  ) -> ProtectedRevocationInstallation {
    guard layout.revocationWordCount > 0 else { return .noStorage }
    guard let protectedRun = port.protectedRunBytes else { return .protectedRunUnprovable }
    guard memoryRegionsDisjoint(
      protectedRun.baseAddress, protectedRun.count, bytes.baseAddress, bytes.count)
    else { return .inputOverlapsProtectedRun }
    // Taking the store lock writes the protected-data state and this CPU's
    // writer before the canonical bytes can be validated or copied. Input
    // overlapping either control region would therefore not be the evidence
    // the caller presented, exactly like input overlapping protected memory.
    // This memory-shape proof precedes parsing because bytes it condemns are
    // not stable evidence to interpret.
    guard !inputOverlapsProtectedControlMemory(bytes) else {
      return .inputOverlapsControlMemory
    }
    guard let update = RevocationWireList(bytes) else { return .malformedUpdate }
    guard bytes.count <= revocationByteCapacity else { return .updateTooLarge }

    return store { writer, _ in
      switch revocationState() {
      case .empty:
        break
      case .installed(let shape):
        guard protectedRevocationUpdatePermitted(current: shape, update: update)
        else { return .rollbackOrNotMonotone }
      case .corrupt:
        return .currentCorrupt
      }

      var outcome = writeProtectedRevocationWord(writer: &writer, word: 0, value: 0)
      guard outcome == .written else { return .storeFailed(outcome) }
      outcome = writeProtectedRevocationBody(writer: &writer, bytes: bytes)
      guard outcome == .written else { return .storeFailed(outcome) }
      outcome = writeProtectedRevocationWord(writer: &writer, word: 0, value: UInt64(bytes.count))
      guard outcome == .written else { return .storeFailed(outcome) }
      return .installed(train: update.train)
    }
  }
}
