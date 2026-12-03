import TarwinLoader
import TarwinSecurity
import TarwinSecurityKernel

// The order in which a kernel makes one image instance executable and
// serves its code-page faults (Tarwin.md section 7.2 step 3 and section
// 25.3), over the protected code-signing records. The memory manager owns
// the frames and the mappings; what it is asked to do is `ImageInstanceMemory`.
// The order is the rule: no code page of an instance exists in any address
// space before its relocated data is read-only and its record says
// `executable`, each page is verified when it is paged in, and an instance
// whose page failed keeps no code page mapped anywhere.

/// The memory manager under one image instance.
public protocol ImageInstanceMemory {
  /// Every loader write to the instance is done. Give each page of the
  /// reservation the protection `protections` holds for it (one
  /// `ImagePageProtection` byte per page, as `planImageLoadProtections`
  /// wrote them), except that no executable page is mapped yet: those
  /// arrive through `publishCodePage`. False when a page could not be
  /// protected; the instance is then withdrawn.
  mutating func sealData(protections: UnsafeBufferPointer<UInt8>) -> Bool

  /// A frame nothing else can reach, not mapped anywhere and not reachable
  /// by a device, holding the image's storage page at `fileOffset`. Nil when
  /// there is no frame or the storage cannot be read.
  mutating func readCodePage(fileOffset: UInt64) -> UnsafeMutableBufferPointer<UInt8>?

  /// `frame` verified: map it read-execute at `pageRVA` of the instance.
  /// False when it could not be mapped; the frame is the memory manager's
  /// to release.
  mutating func publishCodePage(pageRVA: UInt64, frame: UnsafeMutableBufferPointer<UInt8>) -> Bool

  /// `frame` is not to be used: release it unmapped.
  mutating func discardCodePage(_ frame: UnsafeMutableBufferPointer<UInt8>)

  /// Remove every mapping of the instance's code from every address space
  /// that has one. Processes that mapped it end with the cause the fault
  /// that found it reports when they next touch it.
  mutating func withdraw()
}

/// What making an instance executable came to.
public enum ImageInstanceLoad: Equatable {
  /// The record says `executable` and the data is sealed: code pages may be
  /// paged in.
  case executable(CodeSigningReference)
  /// The image could not be named; nothing was mapped.
  case notNamed(CodeSigningNaming)
  /// The memory manager could not protect the data. The record is unloaded.
  case protectionFailed
  /// The gate refused to mark the instance executable. The record is
  /// unloaded and the mappings withdrawn.
  case refused(GatedWriteOutcome)
}

/// What one fault on a code page came to.
public enum CodePageFault: Equatable {
  /// The page is mapped; resume the thread.
  case published
  /// The address is not a code page of the instance: an ordinary fault.
  case notCode
  /// The record does not say the instance is executable: nothing was read
  /// or mapped. A process still running it ends with `CodeSignatureInvalid`
  /// when the record is `invalid`.
  case notExecutable
  /// No frame, unreadable storage or no room to map: retry or fail the
  /// fault as memory pressure, not as a signature failure.
  case unavailable
  /// The page failed verification (section 25.3 rule 2). The instance's
  /// code is withdrawn; end the process with the cause. `recorded` is false
  /// when the gate could not mark the record, with its outcome.
  case terminate(NativeCodeTerminationCause, recorded: Bool, GatedWriteOutcome)
}

extension KernelProtectedData {
  /// Section 7.2 step 3's end for the instance `code` belongs to: name it
  /// `loading`, make its data final (relocated data read-only), and only
  /// then mark it executable. A failure leaves no record and no mapping.
  /// The stores are three single records; nothing depends on how many
  /// images are loaded.
  public func makeExecutable<Memory: ImageInstanceMemory>(
    _ code: NativeExecutableSegment, train: UInt32,
    protections: UnsafeBufferPointer<UInt8>, memory: inout Memory
  ) -> ImageInstanceLoad {
    // A page both writable and executable is never asked of the memory
    // manager, whatever wrote the plan.
    let writableExecutable = ImagePageProtection.write.rawValue | ImagePageProtection.execute.rawValue
    for byte in protections where byte & writableExecutable == writableExecutable {
      return .protectionFailed
    }
    let naming = nameImage(code, train: train)
    guard case .named(let image) = naming else { return .notNamed(naming) }
    guard memory.sealData(protections: protections) else {
      memory.withdraw()
      _ = unload(image)
      return .protectionFailed
    }
    let marked = markExecutable(image)
    guard marked == .written else {
      memory.withdraw()
      _ = unload(image)
      return .refused(marked)
    }
    return .executable(image)
  }

  /// A thread faulted at `pageRVA` of the instance `image` names. The page
  /// is read into a fresh frame, proved against the build identifier with
  /// the chaining values `nodes` caches, and mapped only if it proves.
  /// `witnessScratch` holds the proof; `NativePageIndex` bounds its size.
  /// The cost is one page's read and verification.
  public func codePageFault<Memory: ImageInstanceMemory>(
    _ code: NativeExecutableSegment, image: CodeSigningReference, pageRVA: UInt64,
    nodes: UnsafeBufferPointer<BlakeCv>, witnessScratch: UnsafeMutableRawBufferPointer,
    memory: inout Memory
  ) -> CodePageFault {
    guard let offset = code.fileOffset(pageRVA: pageRVA) else { return .notCode }
    // Before any storage is read: an instance that is not executable gets
    // no frame.
    guard permitsExecution(image, identity: code.codeSigningIdentity) else {
      return .notExecutable
    }
    guard let count = code.witnesses(pageRVA: pageRVA, nodes: nodes, into: witnessScratch),
      count >= 0, count <= witnessScratch.count
    else { return .unavailable }
    guard let frame = memory.readCodePage(fileOffset: offset) else { return .unavailable }
    guard UInt64(frame.count) == code.pageSize else {
      memory.discardCodePage(frame)
      return .unavailable
    }
    let witnesses = UnsafeBufferPointer(
      start: witnessScratch.baseAddress?.assumingMemoryBound(to: UInt8.self), count: count)
    switch pageIn(code, image: image, pageRVA: pageRVA, frame: frame, witnesses: witnesses) {
    case .prepared:
      if memory.publishCodePage(pageRVA: pageRVA, frame: frame) { return .published }
      return .unavailable
    case .notExecutable:
      // Another CPU's page failed between the check above and this one.
      memory.discardCodePage(frame)
      return .notExecutable
    case .invalidated(let cause):
      memory.discardCodePage(frame)
      memory.withdraw()
      return .terminate(cause, recorded: true, .written)
    case .invalidatedUnrecorded(let cause, let outcome):
      memory.discardCodePage(frame)
      memory.withdraw()
      return .terminate(cause, recorded: false, outcome)
    }
  }

  /// The last mapping of the instance is gone: its record names nothing.
  public func unloadInstance<Memory: ImageInstanceMemory>(
    _ image: CodeSigningReference, memory: inout Memory
  ) -> GatedWriteOutcome {
    // The record first: a fault on another CPU after it finds nothing
    // executable and publishes no page behind the withdrawal.
    let outcome = unload(image)
    memory.withdraw()
    return outcome
  }
}

/// A process about to exist over an executable image instance (Tarwin.md
/// section 11.2 step 1): what `ProcessLaunchMachine.prepareProcess` returns
/// as `executableEntitlements`, and what the process's end gives back.
public struct PreparedProcessImage: Equatable, Sendable {
  public let image: CodeSigningReference
  public let entitlements: ProcessEntitlementRecord
}

public enum ProcessImagePreparation: Equatable {
  case ready(PreparedProcessImage)
  /// The loader refused the executable (section 7.2 steps 1 and 2).
  case imageRefused(LoaderAdmissionRefusal)
  /// The instance is not executable under this identity: it is still
  /// loading, was invalidated, or the reference names another image.
  case notExecutable
  case entitlementsRefused(EntitlementInstallation)
}

extension KernelProtectedData {
  /// Records the process `owner`, created to run the executable `admission`
  /// judged and `image` names. The entitlement record is made only for an
  /// admitted executable whose instance the protected records say is
  /// executable now, so no process holds entitlements signed for code that
  /// cannot run.
  public func prepareProcess(
    owner: UInt64, admission: LoaderExecutionAdmission, jobCeiling: UInt64,
    executable: NativeExecutableSegment, image: CodeSigningReference
  ) -> ProcessImagePreparation {
    if case .refused(let refusal) = admission { return .imageRefused(refusal) }
    guard permitsExecution(image, identity: executable.codeSigningIdentity) else {
      return .notExecutable
    }
    switch recordProcess(owner: owner, admission: admission, jobCeiling: jobCeiling) {
    case .recorded(let record): return .ready(PreparedProcessImage(image: image, entitlements: record))
    case .imageRefused(let refusal): return .imageRefused(refusal)
    case .refused(let installation): return .entitlementsRefused(installation)
    }
  }

  /// `ProcessLaunchMachine.discardProcess`, and the process's end: its
  /// entitlement record goes. The instance stays for its other processes.
  public func discardProcess(_ prepared: PreparedProcessImage) -> GatedWriteOutcome {
    endProcess(prepared.entitlements)
  }
}
