/// What a tarboot image (the raw SoC payload or the UEFI application) wrote
/// on its console: the steps it announces and the section 35 codes it raised.
/// Firmware shares the console, so everything else is ignored.
///
/// tarboot announces three steps, each on its own line: that it started
/// (`tarboot` or `tarboot: raw payload`), `tarboot: platform admitted` once
/// section 5 holds, and `tarboot: kernel measured and installed` once slot
/// selection, loading, authentication, measurement and placement are done. A
/// refusal is a section 35 code (`TARWIN-Bnnnn`) where the section names one,
/// and one `tarboot: <reason>` line.
///
/// The UEFI application's console is firmware's, which is gone once it has
/// exited boot services: it announces no installation. After its admission
/// line and no refusal, the stage the kernel published is the evidence that
/// the steps between were taken, since only the entered kernel writes it.
public struct TarbootConsole: Equatable, Sendable {
  public var started = false
  /// tarboot's QEMU platform stand-in wrote on the console. It is harness
  /// evidence, not a tarboot step.
  public var platformStandIn = false
  public var platformAdmitted = false
  public var kernelInstalled = false
  /// Section 35 boot codes, in the order raised.
  public var diagnostics: [UInt16] = []
  /// The last `tarboot: ` line that is not one of the announced steps.
  public var refusal: String?

  public init() {}

  /// Read a console capture in one pass over its bytes.
  public init(console: some Sequence<UInt8>) {
    var line: [UInt8] = []
    for byte in console {
      if byte == 0x0a || byte == 0x0d {
        accept(line)
        line.removeAll(keepingCapacity: true)
      } else if line.count < 256 {
        line.append(byte)
      }
    }
    // A line cut off before its terminator is not evidence.
  }

  private static let name = Array("tarboot".utf8)
  private static let codePrefix = Array("TARWIN-B".utf8)
  private static let payload = Array(": raw payload".utf8)
  private static let standInReport = Array("platform stand-in:".utf8)
  private static let admitted = Array(": platform admitted".utf8)
  private static let installed = Array(": kernel measured and installed".utf8)

  /// Where `needle` starts in `line`: its first occurrence, or its last.
  private static func position(of needle: [UInt8], in line: [UInt8], last: Bool) -> Int? {
    guard line.count >= needle.count else { return nil }
    let first = needle[0]
    var found: Int?
    var start = 0
    let limit = line.count - needle.count
    while start <= limit {
      if line[start] == first, line[start..<start + needle.count].elementsEqual(needle) {
        if !last { return start }
        found = start
      }
      start += 1
    }
    return found
  }

  private mutating func accept(_ line: [UInt8]) {
    if line.isEmpty { return }
    if Self.position(of: Self.standInReport, in: line, last: false) != nil {
      platformStandIn = true
      return
    }
    // A line that ends with a section 35 boot code.
    if let start = Self.position(of: Self.codePrefix, in: line, last: true) {
      let digits = line[(start + Self.codePrefix.count)...]
      if digits.count == 4, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
        diagnostics.append(digits.reduce(0) { $0 * 10 + UInt16($1 - 0x30) })
        return
      }
    }
    // Firmware may leave escape sequences before tarboot's text on a line.
    guard let start = Self.position(of: Self.name, in: line, last: false) else { return }
    let rest = line[(start + Self.name.count)...]
    if rest.isEmpty || rest.elementsEqual(Self.payload) {
      started = true
    } else if rest.elementsEqual(Self.admitted) {
      platformAdmitted = true
    } else if rest.elementsEqual(Self.installed) {
      kernelInstalled = true
    } else if rest.count >= 2, rest.prefix(2).elementsEqual([0x3a, 0x20]) {
      started = true
      refusal = String(decoding: rest.dropFirst(2), as: UTF8.self)
    }
  }

  /// Whether tarboot is done with the console: it refused the boot, or it
  /// installed the kernel and has nothing more to say.
  public var finished: Bool { kernelInstalled || refusal != nil || !diagnostics.isEmpty }

  public enum SecureUEFIStartError: Error, Equatable {
    /// tarboot ran on the Secure Boot chain without the platform stand-in
    /// firmware was meant to start first.
    case platformStandInMissing
  }

  /// Check the Secure Boot chain's start evidence. On every architecture the
  /// chain is firmware starting the platform stand-in, which has firmware
  /// verify and start tarboot; a direct tarboot start is not the chain under
  /// test even when tarboot's later console lines are identical. A console in
  /// which tarboot never started carries no direct-start evidence here: the
  /// ordinary chain evaluation places it at firmware start.
  public static func validateSecureUEFIStart(console: TarbootConsole) throws {
    guard console.started, !console.platformStandIn else { return }
    throw SecureUEFIStartError.platformStandInMissing
  }

  private var refusalReasons: [BoundaryReason] {
    var reasons: [BoundaryReason] = []
    for code in diagnostics {
      let reason: BoundaryReason
      switch code {
      case 1: reason = .bootSetSignatureInvalid
      case 2: reason = .bootSetBelowRollbackFloor
      case 3: reason = .slotTriesExhausted
      case 4: reason = .mandatoryHardwareMissing
      default: reason = .tarbootRefused
      }
      if !reasons.contains(reason) { reasons.append(reason) }
    }
    return reasons.isEmpty ? [.tarbootRefused] : reasons
  }

  /// Where the boot stopped. `stage` is what the kernel published, read from
  /// the machine's memory after tarboot's console went quiet.
  ///
  /// `leftMemory` is the observation that the boot processor was executing
  /// outside the machine's memory: an image that says nothing and is there
  /// was started and trapped before it had a console.
  public func chainResult(
    build: BuildOutcome, stage: KernelStage?, exceptions: Int = 0, leftMemory: Bool = false
  ) -> ChainResult {
    if let refusal = build.refusal { return refusal }
    guard started else {
      if leftMemory {
        return ChainResult(
          reached: .firmwareStart, boundary: .bootServices, reasons: [.bootImageLeftMemory])
      }
      return ChainResult(reached: nil, boundary: .firmwareStart, reasons: [.noReport])
    }
    guard platformAdmitted else {
      // Having printed at all, tarboot had bound its console and the boot
      // chain's (or firmware's) services.
      return ChainResult(
        reached: .bootServices, boundary: .firmwareAdmission, reasons: refusalReasons)
    }
    guard kernelInstalled else {
      if let stage, refusal == nil, diagnostics.isEmpty {
        return stage.result(exceptions: exceptions, partial: build.partial)
      }
      // Section 35 separates a refused signature or version from the rest;
      // without a code the console does not say which step refused, so the
      // boundary is the first step after admission.
      let reasons = refusalReasons
      if reasons.contains(.bootSetSignatureInvalid) || reasons.contains(.bootSetBelowRollbackFloor) {
        return ChainResult(reached: .bootSetLoad, boundary: .authentication, reasons: reasons)
      }
      return ChainResult(
        reached: .firmwareAdmission, boundary: .slotSelection,
        reasons: refusal == nil && diagnostics.isEmpty ? [.reportEnded] : reasons)
    }
    guard let stage else {
      // Nothing after the installation line shows the transfer happened.
      var reasons: [BoundaryReason] = [.kernelStageUnpublished]
      if refusal != nil { reasons.append(.tarbootRefused) }
      if build.partial { reasons.append(.kernelCompositionPartial) }
      return ChainResult(reached: .kernelPlacement, boundary: .firmwareExit, reasons: reasons)
    }
    return stage.result(exceptions: exceptions, partial: build.partial)
  }
}
