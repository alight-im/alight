import TarwinLoader

/// Why a user code fault was not served. Every case leaves the frame
/// exactly as the caller supplied it; nothing is published, zeroed or
/// retried through an unsigned mapping.
public enum W1UserFaultRefusal: Equatable {
  /// The faulting address is inside neither image reservation of the plan.
  /// It is not a demand-paging fault of this pair at all: the memory manager
  /// owns it, and serving it here would fabricate pages for another object.
  case outsideReservations
  /// The frame is not exactly one machine page. A partial or overlong frame
  /// cannot be verified against the canonical stream, so it is never touched.
  case frameSizeMismatch
  /// The fault page is inside a reservation but is not a file-backed RX page:
  /// writable data, RELRO, zero-fill trailing pages or the guard interior.
  /// Nothing may be paged in for it from the signed executable stream.
  case notFileBackedCode
  /// The witness output buffer overlaps the frame or cannot hold the proof.
  /// Emitting or verifying through aliased storage is never attempted.
  case witnessUnavailable
  /// The frame bytes do not verify against the authenticated build
  /// identifier. The frame must be discarded and the process terminated
  /// with CodeSignatureInvalid; the caller must not retry the mapping.
  case verificationFailed
}

/// A verified, unpublished frame ready to publish at one exact page.
/// `pageVA` is the page-aligned fault address inside the named image's
/// reservation; `process` selects which of the two images it belongs to.
/// The frame carries file bytes up to the end of the executable segment and
/// zeros beyond it. This outcome installs no PTE and grants no entry.
public struct W1UserFaultPage: Equatable {
  public let pageVA: UInt64
  public let process: Bool
}

/// The exact outcome of one served fault. `.prepared` carries the verified
/// page description; `.prepared`'s frame is the only memory that may ever be
/// published for it. `.refused` carries why nothing was written.
public enum W1UserFaultOutcome: Equatable {
  case prepared(W1UserFaultPage)
  case refused(W1UserFaultRefusal)
}

private func faultServeExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  guard count >= 0 else { return nil }
  if count == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(count) <= UInt.max - start else { return nil }
  return start..<(start + UInt(count))
}

extension W1UserExecutableSegments {
  /// Serve one demand-paging fault of the placed W1 user pair exactly.
  ///
  /// `address` is the raw faulting user virtual address; the plan's
  /// reservations, never caller input, translate it to an image-relative
  /// page. The same pinned witness caches passed to
  /// `captureUserExecutableSegments` must be supplied unchanged. `witnesses`
  /// is scratch output disjoint from the frame, and `frame` is the exact
  /// private, DMA-inaccessible machine page the fault will be answered with.
  ///
  /// On `.prepared` the frame alone carries the verified page and may be
  /// published read-only or executable at the outcome's `pageVA`; the caller
  /// still owns the PTE installation, never this routine. On `.refused` the
  /// frame is byte-for-byte what the caller supplied: a refusal never
  /// writes, so a half-verified page can never be published by accident.
  /// `.verificationFailed` additionally forfeits the process: discard the
  /// frame and terminate with CodeSignatureInvalid.
  public func serveUserCodeFault(
    address: UInt64,
    plan: W1AddressPlan,
    processNodes: UnsafeBufferPointer<BlakeCv>,
    libraryNodes: UnsafeBufferPointer<BlakeCv>,
    witnesses witnessOutput: UnsafeMutableRawBufferPointer,
    frame: UnsafeMutableBufferPointer<UInt8>
  ) -> W1UserFaultOutcome {
    let processBase = plan.processReservation.range.lowerBound
    let libraryBase = plan.libraryReservation.range.lowerBound
    let inProcess = plan.processReservation.range.contains(address)
    let inLibrary = plan.libraryReservation.range.contains(address)
    guard inProcess || inLibrary else { return .refused(.outsideReservations) }
    let segment = inProcess ? process : library
    let base = inProcess ? processBase : libraryBase
    let nodes = inProcess ? processNodes : libraryNodes
    let page = segment.pageSize
    guard page != 0, page <= UInt64(Int.max), frame.count == Int(page) else {
      return .refused(.frameSizeMismatch)
    }
    // The frame and the witness scratch must not alias: a proof emitted into
    // the page being verified could rewrite the bytes under inspection.
    guard let frameExtent = faultServeExtent(
      UnsafeRawPointer(frame.baseAddress), frame.count),
      let witnessExtent = faultServeExtent(UnsafeRawPointer(witnessOutput.baseAddress), witnessOutput.count),
      !frameExtent.overlaps(witnessExtent)
    else { return .refused(.witnessUnavailable) }
    let pageVA = address - address % page
    let pageRVA = pageVA - base
    guard segment.fileOffset(pageRVA: pageRVA) != nil else {
      return .refused(.notFileBackedCode)
    }
    guard let used = segment.witnesses(pageRVA: pageRVA, nodes: nodes, into: witnessOutput),
      let witnessBase = witnessOutput.baseAddress
    else { return .refused(.witnessUnavailable) }
    let proof = UnsafeBufferPointer(
      start: witnessBase.assumingMemoryBound(to: UInt8.self), count: used)
    guard segment.prepare(pageRVA: pageRVA, frame: frame, witnesses: proof) else {
      return .refused(.verificationFailed)
    }
    return .prepared(W1UserFaultPage(pageVA: pageVA, process: inProcess))
  }
}
