/// Byte-granularity host memory behind a translated guest access. Values are
/// little-endian in the low bytes of the returned or supplied word. A store
/// is atomic for the access width the contract uses: either every byte is
/// written or the answer is false and no byte is written.
public protocol NestedByteMemory {
  func loadBytes(_ hostAddress: UInt64, width: Int) -> UInt64?
  func storeBytes(_ hostAddress: UInt64, width: Int, value: UInt64) -> Bool
}

public enum NestedTranslationMode: Equatable, Sendable {
  /// Guest addresses are already intermediate physical addresses; only the
  /// outer virtual machine's stage-two translation applies.
  case direct
  /// Guest virtual addresses first go through the inner guest's stage-one
  /// tables, whose walkers themselves make their table accesses through
  /// stage two.
  case stage1(NestedStageOneDescription)
  /// AArch64 stage one with both architectural translation-table banks:
  /// TTBR0 for the low canonical half and TTBR1 for the high canonical half.
  case armStage1Bank(ArmStageOneBank)
}

/// The all-or-nothing page-spanning memory bus TVISA instructions use. An
/// access is at most sixteen bytes and therefore touches at most two pages of
/// the smallest supported translation granule. Both page translations are
/// resolved before any byte is moved. A write that cannot complete writes no
/// byte, including when the access crosses a page boundary.
public struct NestedTranslatedMemoryBus<M: NestedPhysicalMemory & NestedByteMemory, S: NestedStageTwoSpace>: TVISAMemoryBus {
  public let mode: NestedTranslationMode
  public let memory: M
  public let stage2: S
  public let pageBytes: UInt64
  public let privilege: NestedPrivilege
  /// PKRU used by an x64 stage-one walk. It is ignored by every other
  /// architecture and when the inner configuration does not expose CR4.PKE.
  public let protectionKey: UInt32

  public init(
    mode: NestedTranslationMode, memory: M, stage2: S,
    pageBytes: UInt64 = 4096, privilege: NestedPrivilege = .user,
    protectionKey: UInt32 = 0
  ) {
    self.mode = mode
    self.memory = memory
    self.stage2 = stage2
    self.pageBytes = pageBytes
    self.privilege = privilege
    self.protectionKey = protectionKey
  }

  private func fault(
    _ address: UInt64, _ operation: NestedMemoryOperation, _ cause: NestedFault
  ) -> TVISAMemoryFault {
    let permission: Bool
    switch cause {
    case .stage1Permission, .stage2Permission: permission = true
    default: permission = false
    }
    return TVISAMemoryFault(
      address: address, operation: operation, isPermission: permission,
      width: 0, register: 0, value: 0, cause: cause)
  }

  private func directHost(
    _ intermediate: UInt64, _ operation: NestedMemoryOperation
  ) -> Result<(host: UInt64, permissions: NestedPermissions), NestedFault> {
    switch stage2.translate(intermediateAddress: intermediate, operation: operation) {
    case .missing: return .failure(.stage2Missing(intermediate))
    case .permission: return .failure(.stage2Permission(intermediate, operation))
    case .translated(let host, let permissions):
      guard permissions.contains(nestedRequiredPermission(operation)) else {
        return .failure(.stage2Permission(intermediate, operation))
      }
      return .success((host, permissions))
    }
  }

  private func translatedHost(
    _ address: UInt64, _ operation: NestedMemoryOperation
  ) -> Result<UInt64, NestedFault> {
    switch mode {
    case .direct:
      switch directHost(address, operation) {
      case .failure(let fault): return .failure(fault)
      case .success(let translated): return .success(translated.host)
      }
    case .stage1(let description):
      let result = description.translate(
        virtualAddress: address, operation: operation, privilege: privilege,
        stage2: stage2, memory: memory, protectionKey: protectionKey)
      switch result {
      case .fault(let fault): return .failure(fault)
      case .translated(let host, _, let permissions):
        guard permissions.contains(nestedRequiredPermission(operation)) else {
          return .failure(.stage1Permission(address, operation))
        }
        return .success(host)
      }
    case .armStage1Bank(let bank):
      switch bank.translate(
        virtualAddress: address, operation: operation, privilege: privilege,
        stage2: stage2, memory: memory)
      {
      case .fault(let fault): return .failure(fault)
      case .translated(let host, _, let permissions):
        guard permissions.contains(nestedRequiredPermission(operation)) else {
          return .failure(.stage1Permission(address, operation))
        }
        return .success(host)
      }
    }
  }

  /// Resolves the one or two pages an access touches before any byte moves.
  /// The fault address of a boundary-crossing access is the first byte of the
  /// page that failed, matching the architectural stage-two report.
  private func resolve(
    address: UInt64, width: Int, operation: NestedMemoryOperation
  ) -> Result<(UInt64, UInt64?), TVISAMemoryFault> {
    guard width > 0, width <= 8 else {
      return .failure(fault(address, operation, .invalidState))
    }
    guard pageBytes == 4096 || pageBytes == 16384 else {
      return .failure(fault(address, operation, .unsupported))
    }
    let first: UInt64
    switch translatedHost(address, operation) {
    case .failure(let cause): return .failure(fault(address, operation, cause))
    case .success(let host): first = host
    }
    let last = address &+ UInt64(width - 1)
    let pageMask = pageBytes - 1
    if last >= address, last & ~pageMask == address & ~pageMask {
      return .success((first, nil))
    }
    let boundary = (address & ~pageMask) &+ pageBytes
    guard last >= address, boundary != 0 else {
      return .failure(fault(boundary, operation, .memoryMissing(boundary)))
    }
    switch translatedHost(boundary, operation) {
    case .failure(let cause): return .failure(fault(boundary, operation, cause))
    case .success(let second): return .success((first, second))
    }
  }

  public func load(
    address: UInt64, width: Int, operation: NestedMemoryOperation
  ) -> Result<UInt64, TVISAMemoryFault> {
    switch resolve(address: address, width: width, operation: operation) {
    case .failure(let fault): return .failure(fault)
    case .success(let pages):
      let pageMask = pageBytes - 1
      let within = Int(address & pageMask)
      let head = min(width, Int(pageBytes) - within)
      guard head >= 0, let low = memory.loadBytes(pages.0, width: head) else {
        return .failure(fault(address, operation, .memoryMissing(pages.0)))
      }
      guard head < width, let second = pages.1 else { return .success(low) }
      guard let high = memory.loadBytes(second, width: width - head) else {
        return .failure(fault((address & ~pageMask) &+ pageBytes, operation, .memoryMissing(second)))
      }
      return .success(low | high << UInt64(head * 8))
    }
  }

  public func store(address: UInt64, width: Int, value: UInt64) -> TVISAMemoryFault? {
    switch resolve(address: address, width: width, operation: .write) {
    case .failure(let fault): return fault
    case .success(let pages):
      let pageMask = pageBytes - 1
      let within = Int(address & pageMask)
      let head = min(width, Int(pageBytes) - within)
      // Translation resolution proves permission, not backing-store presence.
      // Probe every destination before the first write and keep the original
      // bytes: a backing failure in the second half rolls the first half back,
      // so even a page-spanning access never becomes a half-written store.
      guard let originalLow = memory.loadBytes(pages.0, width: head) else {
        return fault(address, .write, .memoryMissing(pages.0))
      }
      if head < width, let second = pages.1,
        memory.loadBytes(second, width: width - head) == nil
      {
        return fault(
          (address & ~pageMask) &+ pageBytes, .write, .memoryMissing(second))
      }
      guard memory.storeBytes(pages.0, width: head, value: value) else {
        return fault(address, .write, .memoryMissing(pages.0))
      }
      guard head < width, let second = pages.1 else { return nil }
      let rest = value >> UInt64(head * 8)
      guard memory.storeBytes(second, width: width - head, value: rest) else {
        // This restore cannot fail in memory that honors the serialized lane:
        // the same bytes just accepted a write through the same backing. Its
        // result is deliberately not a second fault the caller could act on.
        _ = memory.storeBytes(pages.0, width: head, value: originalLow)
        return fault(
          (address & ~pageMask) &+ pageBytes, .write, .memoryMissing(second))
      }
      return nil
    }
  }

  /// The resolved page pieces of one attestation transfer. Even 104 bytes
  /// starting at the last byte of a 4 KiB page touch only that page and the
  /// next one, so two exact slots cover every supported translation granule.
  private struct AttestationSpan {
    var guests = InlineArray<2, UInt64>(repeating: 0)
    var hosts = InlineArray<2, UInt64>(repeating: 0)
    var byteCounts = InlineArray<2, Int>(repeating: 0)
    var count = 0
  }

  /// Resolve every page of a fixed attestation transfer before any byte is
  /// moved. Unlike ordinary scalar accesses these transfers are larger than
  /// one architectural memory access, so partial translation is not enough:
  /// a missing or unwritable later page must leave even the first page
  /// untouched.
  private func attestationSpan(
    address: UInt64, byteCount: Int, operation: NestedMemoryOperation
  ) -> Result<AttestationSpan, TVISAMemoryFault> {
    guard byteCount > 0, byteCount <= TVISAAttestationFormat.reportByteCount,
      pageBytes == 4096 || pageBytes == 16384,
      UInt64(byteCount - 1) <= UInt64.max - address
    else { return .failure(fault(address, operation, .invalidState)) }

    var span = AttestationSpan()
    var cursor = address
    var remaining = byteCount
    while remaining > 0 {
      guard span.count < 2 else {
        return .failure(fault(cursor, operation, .invalidState))
      }
      switch translatedHost(cursor, operation) {
      case .failure(let cause): return .failure(fault(cursor, operation, cause))
      case .success(let host):
        span.guests[span.count] = cursor
        span.hosts[span.count] = host
      }
      let offset = Int(cursor & (pageBytes - 1))
      let inPage = min(remaining, Int(pageBytes) - offset)
      span.byteCounts[span.count] = inPage
      span.count += 1
      remaining -= inPage
      cursor &+= UInt64(inPage)
    }
    return .success(span)
  }

  private func attestationFault(
    _ span: AttestationSpan, _ piece: Int, _ operation: NestedMemoryOperation
  ) -> TVISAMemoryFault {
    // The architectural fault address is guest-visible state; the missing
    // backing address in the cause is host physical evidence.
    TVISAMemoryFault(
      address: span.guests[piece], operation: operation, isPermission: false,
      width: 0, register: 0, value: 0,
      cause: .memoryMissing(span.hosts[piece]))
  }

  /// Read the complete challenge. Backing presence is proven piece by piece
  /// before the value is used. Because this is a read, no partial store can
  /// become visible even when a later piece is absent.
  public func loadAttestationChallenge(
    address: UInt64
  ) -> Result<TVISAAttestationChallenge, TVISAMemoryFault> {
    switch attestationSpan(
      address: address, byteCount: TVISAAttestationFormat.challengeByteCount,
      operation: .read)
    {
    case .failure(let failure): return .failure(failure)
    case .success(let span):
      var challenge = TVISAAttestationChallenge()
      var output = 0
      for piece in 0..<span.count {
        var done = 0
        while done < span.byteCounts[piece] {
          let width = min(8, span.byteCounts[piece] - done)
          let (host, overflow) = span.hosts[piece].addingReportingOverflow(UInt64(done))
          guard !overflow, let word = memory.loadBytes(host, width: width) else {
            return .failure(attestationFault(span, piece, .read))
          }
          for index in 0..<width {
            challenge[output] = UInt8(truncatingIfNeeded: word >> UInt64(index * 8))
            output += 1
          }
          done += width
        }
      }
      return .success(challenge)
    }
  }

  /// Prove the complete report destination without generating or publishing
  /// a report. Translation of every page is already atomic through
  /// `attestationSpan`; this probe additionally proves backing-store presence
  /// for every byte. No byte is written.
  public func validateAttestationReportDestination(
    address: UInt64
  ) -> TVISAMemoryFault? {
    switch attestationSpan(
      address: address, byteCount: TVISAAttestationFormat.reportByteCount,
      operation: .write)
    {
    case .failure(let failure): return failure
    case .success(let span):
      for piece in 0..<span.count {
        var done = 0
        while done < span.byteCounts[piece] {
          let width = min(8, span.byteCounts[piece] - done)
          let (host, overflow) = span.hosts[piece].addingReportingOverflow(UInt64(done))
          guard !overflow, memory.loadBytes(host, width: width) != nil else {
            return attestationFault(span, piece, .write)
          }
          done += width
        }
      }
      return nil
    }
  }

  /// Write the complete report. Every translated page and backing byte is
  /// proven and every original byte is copied before the first store. If a
  /// backing store fails part-way through, preceding pieces are restored on
  /// the serialized vCPU lane, so the guest never observes a partial report
  /// or a mixture of two reports.
  public func storeAttestationReport(
    address: UInt64, report: TVISAAttestationReport
  ) -> TVISAMemoryFault? {
    switch attestationSpan(
      address: address, byteCount: TVISAAttestationFormat.reportByteCount,
      operation: .write)
    {
    case .failure(let failure): return failure
    case .success(let span):
      var original = TVISAAttestationReport()
      var input = 0
      for piece in 0..<span.count {
        var done = 0
        while done < span.byteCounts[piece] {
          let width = min(8, span.byteCounts[piece] - done)
          let (host, overflow) = span.hosts[piece].addingReportingOverflow(UInt64(done))
          guard !overflow, let word = memory.loadBytes(host, width: width) else {
            return attestationFault(span, piece, .write)
          }
          for index in 0..<width {
            original[input] = UInt8(truncatingIfNeeded: word >> UInt64(index * 8))
            input += 1
          }
          done += width
        }
      }

      input = 0
      for piece in 0..<span.count {
        var done = 0
        while done < span.byteCounts[piece] {
          let width = min(8, span.byteCounts[piece] - done)
          var value: UInt64 = 0
          for index in 0..<width {
            value |= UInt64(report[input + index]) << UInt64(index * 8)
          }
          let (host, overflow) = span.hosts[piece].addingReportingOverflow(UInt64(done))
          guard !overflow, memory.storeBytes(host, width: width, value: value) else {
            // Roll back exactly the chunks already written. The backing bytes
            // were read through these same primitives immediately before the
            // publication attempt, so a restore failure is corruption of the
            // memory contract itself; the writeback failure returned here is
            // already the quarantine boundary.
            var rollbackInput = 0
            for rollbackPiece in 0..<span.count {
              var rollbackDone = 0
              while rollbackDone < span.byteCounts[rollbackPiece] {
                if rollbackPiece == piece && rollbackDone >= done { break }
                let rollbackWidth = min(8, span.byteCounts[rollbackPiece] - rollbackDone)
                var originalWord: UInt64 = 0
                for index in 0..<rollbackWidth {
                  originalWord |= UInt64(original[rollbackInput + index]) << UInt64(index * 8)
                }
                let rollbackHost = span.hosts[rollbackPiece] + UInt64(rollbackDone)
                _ = memory.storeBytes(
                  rollbackHost, width: rollbackWidth, value: originalWord)
                rollbackInput += rollbackWidth
                rollbackDone += rollbackWidth
              }
              if rollbackPiece == piece { break }
            }
            return attestationFault(span, piece, .write)
          }
          input += width
          done += width
        }
      }
      return nil
    }
  }
}
