/// First-stage translation modes valid for rv64 (`DC.tc.SXL == 0`). Tarwin
/// does not run 32-bit IO virtual machines, so the Sv32 encoding shared by
/// this field is deliberately outside this enum.
public enum RvIOMMUFirstStageMode: UInt64, Equatable, Sendable {
  case bare = 0
  case sv39 = 8
  case sv48 = 9
  case sv57 = 10

  @_semantics("tarwin.context.any")
  func supported(by capabilities: RvIOMMUCapabilities) -> Bool {
    switch self {
    case .bare: return true
    case .sv39: return capabilities.supportsSv39
    case .sv48: return capabilities.supportsSv48
    case .sv57: return capabilities.supportsSv57
    }
  }
}

/// Second-stage modes valid when `fctl.GXL == 0`, the only xlen form Tarwin's
/// rv64 machines use. The widened top level is architecturally part of x4
/// translation rather than a software convention.
public enum RvIOMMUSecondStageMode: UInt64, Equatable, Sendable {
  case bare = 0
  case sv39x4 = 8
  case sv48x4 = 9
  case sv57x4 = 10

  @_semantics("tarwin.context.any")
  func supported(by capabilities: RvIOMMUCapabilities) -> Bool {
    switch self {
    case .bare: return true
    case .sv39x4: return capabilities.supportsSv39x4
    case .sv48x4: return capabilities.supportsSv48x4
    case .sv57x4: return capabilities.supportsSv57x4
    }
  }
}

public enum RvIOMMUProcessDirectoryMode: UInt64, Equatable, Sendable {
  case bare = 0
  case pd8 = 1
  case pd17 = 2
  case pd20 = 3

  @_semantics("tarwin.context.any")
  func supported(by capabilities: RvIOMMUCapabilities) -> Bool {
    switch self {
    case .bare: return true
    case .pd8: return capabilities.supportsPD8
    case .pd17: return capabilities.supportsPD17
    case .pd20: return capabilities.supportsPD20
    }
  }
}

public enum RvIOMMUMSITableMode: UInt64, Equatable, Sendable {
  case off = 0
  case flat = 1
}

/// Encode an iosatp/pdtp-style field. Active translation roots are page
/// aligned and inside PAS; a bare mode carries zero rather than ignored
/// address residue. The optional process-directory mode occupies the same
/// mode field when `PDTV` is set and is encoded by the same layout.
@_semantics("tarwin.context.any")
private func rvIOMMUAddressTranslationPointer(
  mode: UInt64,
  physicalRoot: UInt64,
  capabilities: RvIOMMUCapabilities,
  guestSoftContextID: UInt32 = 0,
  rootAlignment: UInt64 = 4096
) -> UInt64? {
  guard mode < 16, guestSoftContextID < 1 << 16 else { return nil }
  if mode == 0 { return physicalRoot == 0 && guestSoftContextID == 0 ? 0 : nil }
  guard physicalRoot != 0, rootAlignment == 4096 || rootAlignment == 16_384,
    physicalRoot & (rootAlignment - 1) == 0,
    physicalRoot < UInt64(1) << capabilities.physicalAddressBits,
    physicalRoot < UInt64(1) << 56
  else { return nil }
  return ((physicalRoot >> 12) & ((UInt64(1) << 44) - 1))
    | (UInt64(guestSoftContextID) << 44) | (mode << 60)
}

/// Validate the mode/address capability pair for a first-stage iosatp.
@_semantics("tarwin.context.any")
public func rvIOMMUFirstStagePointer(
  mode: RvIOMMUFirstStageMode,
  physicalRoot: UInt64,
  capabilities: RvIOMMUCapabilities
) -> UInt64? {
  guard mode.supported(by: capabilities) else { return nil }
  return rvIOMMUAddressTranslationPointer(
    mode: mode.rawValue, physicalRoot: physicalRoot, capabilities: capabilities)
}

/// Validate an iohgatp. Non-bare roots are 16 KiB and 16 KiB aligned because
/// x4 translation widens the root table by two architectural index bits.
@_semantics("tarwin.context.any")
public func rvIOMMUSecondStagePointer(
  mode: RvIOMMUSecondStageMode,
  physicalRoot: UInt64,
  guestSoftContextID: UInt32,
  capabilities: RvIOMMUCapabilities
) -> UInt64? {
  guard mode.supported(by: capabilities) else { return nil }
  if mode == .bare { return physicalRoot == 0 && guestSoftContextID == 0 ? 0 : nil }
  return rvIOMMUAddressTranslationPointer(
    mode: mode.rawValue, physicalRoot: physicalRoot, capabilities: capabilities,
    guestSoftContextID: guestSoftContextID, rootAlignment: 16_384)
}

/// Validate a process-directory pointer for a device context using PDTV.
@_semantics("tarwin.context.any")
public func rvIOMMUProcessDirectoryPointer(
  mode: RvIOMMUProcessDirectoryMode,
  physicalRoot: UInt64,
  capabilities: RvIOMMUCapabilities
) -> UInt64? {
  guard mode.supported(by: capabilities) else { return nil }
  return rvIOMMUAddressTranslationPointer(
    mode: mode.rawValue, physicalRoot: physicalRoot, capabilities: capabilities)
}

/// Translation-control bits of a device context. Construction validates only
/// architectural dependencies that do not require capabilities; whole-context
/// admission additionally compares ATS, T2GPA and A/D update use with the
/// unit's capability evidence.
public struct RvIOMMUTranslationControl: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    enableATS: Bool = false,
    enablePRI: Bool = false,
    translateResponsesToGPA: Bool = false,
    disableTranslationFaults: Bool = false,
    processDirectory: Bool = false,
    pageResponsePASIDRequired: Bool = false,
    secondStageAccessDirtyUpdate: Bool = false,
    firstStageAccessDirtyUpdate: Bool = false,
    defaultProcessID: Bool = false
  ) {
    // Bit zero is V. SXL and SBE are always zero in Tarwin's rv64 little-
    // endian 64-bit profile; DPE is meaningful only with a process directory,
    // PRI requires ATS and PRPR requires PRI. T2GPA requires ATS.
    guard !translateResponsesToGPA || enableATS,
      !enablePRI || enableATS,
      !pageResponsePASIDRequired || enablePRI,
      !defaultProcessID || processDirectory
    else { return nil }
    rawValue = 1
      | (enableATS ? UInt64(1) << 1 : 0)
      | (enablePRI ? UInt64(1) << 2 : 0)
      | (translateResponsesToGPA ? UInt64(1) << 3 : 0)
      | (disableTranslationFaults ? UInt64(1) << 4 : 0)
      | (processDirectory ? UInt64(1) << 5 : 0)
      | (pageResponsePASIDRequired ? UInt64(1) << 6 : 0)
      | (secondStageAccessDirtyUpdate ? UInt64(1) << 7 : 0)
      | (firstStageAccessDirtyUpdate ? UInt64(1) << 8 : 0)
      | (defaultProcessID ? UInt64(1) << 9 : 0)
  }

  @_semantics("tarwin.context.any") public var enableATS: Bool { rawValue & 2 != 0 }
  @_semantics("tarwin.context.any") public var enablePRI: Bool { rawValue & 4 != 0 }
  @_semantics("tarwin.context.any") public var translateResponsesToGPA: Bool { rawValue & 8 != 0 }
  @_semantics("tarwin.context.any") public var processDirectory: Bool { rawValue & 32 != 0 }
  @_semantics("tarwin.context.any") public var usesAccessDirtyUpdate: Bool { rawValue & 0x180 != 0 }
  @_semantics("tarwin.context.any") public var defaultProcessID: Bool { rawValue & 0x200 != 0 }
  @_semantics("tarwin.context.any") public var xlen32: Bool { rawValue & 0x800 != 0 }
  @_semantics("tarwin.context.any") public var bigEndianFirstStage: Bool { rawValue & 0x400 != 0 }
}

/// One validated extended-format device context. Tarwin uses extended format
/// because MSI page-table redirection is mandatory for interrupt isolation;
/// word 7 is architectural zero and never becomes software scratch.
public struct RvIOMMUDeviceContext: Equatable, Sendable {
  public let translationControl: RvIOMMUTranslationControl
  public let firstStageOrProcessDirectory: UInt64
  public let secondStage: UInt64
  public let translationAttributes: UInt64
  public let msiTablePointer: UInt64
  public let msiAddressMask: UInt64
  public let msiAddressPattern: UInt64

  /// The architectural eight doublewords in memory order: tc, iohgatp, ta,
  /// fsc, msiptp, msi_addr_mask, msi_addr_pattern, zero.
  @_semantics("tarwin.context.any")
  public var words: InlineArray<8, UInt64> {
    var words = InlineArray<8, UInt64>(repeating: 0)
    words[0] = translationControl.rawValue
    words[1] = secondStage
    words[2] = translationAttributes
    words[3] = firstStageOrProcessDirectory
    words[4] = msiTablePointer
    words[5] = msiAddressMask
    words[6] = msiAddressPattern
    return words
  }

  @_semantics("tarwin.context.any")
  fileprivate init(
    translationControl: RvIOMMUTranslationControl,
    firstStageOrProcessDirectory: UInt64,
    secondStage: UInt64,
    translationAttributes: UInt64,
    msiTablePointer: UInt64,
    msiAddressMask: UInt64,
    msiAddressPattern: UInt64
  ) {
    self.translationControl = translationControl
    self.firstStageOrProcessDirectory = firstStageOrProcessDirectory
    self.secondStage = secondStage
    self.translationAttributes = translationAttributes
    self.msiTablePointer = msiTablePointer
    self.msiAddressMask = msiAddressMask
    self.msiAddressPattern = msiAddressPattern
  }

  /// Validate and retain an extended context. This implements the ratified
  /// device-context configuration checks for Tarwin's fixed little-endian,
  /// 64-bit profile; reserved encodings, unsupported modes and inconsistent
  /// feature bits are all refused before a device can consume the context.
  @_semantics("tarwin.context.any")
  public init?(words: InlineArray<8, UInt64>, capabilities: RvIOMMUCapabilities) {
    let tc = words[0]
    // Reserved tc bits 31:12 and 63:32, plus SBE/SXL in this fixed profile.
    guard tc & 1 != 0, tc & (UInt64(0xfffff000) | (UInt64.max << 32) | 0xc00) == 0,
      let control = RvIOMMUTranslationControl(rawValueExact: tc)
    else { return nil }
    if control.enableATS || tc & 0x46 != 0 {
      guard capabilities.supportsATS else { return nil }
    }
    if control.translateResponsesToGPA {
      guard capabilities.supportsTranslatedRequestsToGPA, words[1] >> 60 != 0
      else { return nil }
    }
    if control.usesAccessDirtyUpdate {
      guard capabilities.supportsAtomicAccessDirtyUpdate else { return nil }
    }

    let gmode = words[1] >> 60
    guard let secondMode = RvIOMMUSecondStageMode(rawValue: gmode),
      secondMode.supported(by: capabilities)
    else { return nil }
    if secondMode == .bare {
      guard words[1] == 0 else { return nil }
    } else {
      let root = ((words[1] & ((UInt64(1) << 44) - 1)) << 12)
      guard root & 16_383 == 0,
        root < UInt64(1) << capabilities.physicalAddressBits
      else { return nil }
    }

    let fmode = words[3] >> 60
    if control.processDirectory {
      guard let processMode = RvIOMMUProcessDirectoryMode(rawValue: fmode),
        processMode.supported(by: capabilities)
      else { return nil }
      if processMode == .bare {
        guard words[3] == 0 else { return nil }
      } else {
        let root = (words[3] & ((UInt64(1) << 44) - 1)) << 12
        guard root != 0, root & 4095 == 0,
          root < UInt64(1) << capabilities.physicalAddressBits
        else { return nil }
      }
    } else {
      guard !control.defaultProcessID,
        let firstMode = RvIOMMUFirstStageMode(rawValue: fmode),
        firstMode.supported(by: capabilities)
      else { return nil }
      if firstMode == .bare {
        guard words[3] == 0 else { return nil }
      } else {
        let root = (words[3] & ((UInt64(1) << 44) - 1)) << 12
        guard root != 0, root & 4095 == 0,
          root < UInt64(1) << capabilities.physicalAddressBits
        else { return nil }
      }
    }

    let msiMode = words[4] >> 60
    guard msiMode == RvIOMMUMSITableMode.off.rawValue
      || (capabilities.supportsFlatMSITables && msiMode == RvIOMMUMSITableMode.flat.rawValue),
      words[7] == 0
    else { return nil }
    if msiMode == RvIOMMUMSITableMode.off.rawValue {
      guard words[4] == 0 else { return nil }
    } else {
      let root = (words[4] & ((UInt64(1) << 44) - 1)) << 12
      guard root != 0, root & 4095 == 0,
        root < UInt64(1) << capabilities.physicalAddressBits
      else { return nil }
    }

    // ta.PSCID occupies bits 31:12; the rest is reserved in a device context.
    guard words[2] & ~(UInt64(0xfffff) << 12) == 0 else { return nil }
    self.init(
      translationControl: control,
      firstStageOrProcessDirectory: words[3],
      secondStage: words[1],
      translationAttributes: words[2],
      msiTablePointer: words[4],
      msiAddressMask: words[5],
      msiAddressPattern: words[6])
  }

  /// Build one ordinary host DMA context: no process directory, no guest
  /// stage, a validated first-stage root and a PSCID allocated by composition.
  @_semantics("tarwin.context.any")
  public static func hostDomain(
    firstStageMode: RvIOMMUFirstStageMode,
    firstStageRoot: UInt64,
    processSoftContextID: UInt32,
    control: RvIOMMUTranslationControl,
    capabilities: RvIOMMUCapabilities
  ) -> RvIOMMUDeviceContext? {
    guard !control.processDirectory, processSoftContextID < 1 << 20 else { return nil }
    if control.enableATS || control.rawValue & 0x46 != 0 {
      guard capabilities.supportsATS else { return nil }
    }
    // A host-only context has no second stage, so returning a GPA to a
    // device ATC would leave the transaction without its required nested
    // containment translation.
    guard !control.translateResponsesToGPA,
      !control.usesAccessDirtyUpdate || capabilities.supportsAtomicAccessDirtyUpdate,
      let fsc = rvIOMMUFirstStagePointer(
        mode: firstStageMode, physicalRoot: firstStageRoot, capabilities: capabilities)
    else { return nil }
    let ta = firstStageMode == .bare ? 0 : UInt64(processSoftContextID) << 12
    return RvIOMMUDeviceContext(
      translationControl: control,
      firstStageOrProcessDirectory: fsc,
      secondStage: 0,
      translationAttributes: ta,
      msiTablePointer: 0,
      msiAddressMask: 0,
      msiAddressPattern: 0)
  }
}

private extension RvIOMMUTranslationControl {
  /// Exact-word restoration used after reserved bits have already been
  /// rejected. It revalidates architectural bit dependencies without treating
  /// them as permission to rewrite the input.
  @_semantics("tarwin.context.any")
  init?(rawValueExact rawValue: UInt64) {
    guard rawValue & 1 != 0,
      rawValue & 8 == 0 || rawValue & 2 != 0,
      rawValue & 4 == 0 || rawValue & 2 != 0,
      rawValue & 64 == 0 || rawValue & 4 != 0,
      rawValue & 512 == 0 || rawValue & 32 != 0
    else { return nil }
    self.rawValue = rawValue
  }
}

/// Encode a flat-MSI table pointer. The table root is a real supervisor
/// physical address even when the device context is otherwise nested; only
/// first-stage and process-directory roots are guest addresses.
@_semantics("tarwin.context.any")
public func rvIOMMUMSITablePointer(
  mode: RvIOMMUMSITableMode,
  physicalRoot: UInt64,
  capabilities: RvIOMMUCapabilities
) -> UInt64? {
  guard mode == .off || capabilities.supportsFlatMSITables else { return nil }
  return rvIOMMUAddressTranslationPointer(
    mode: mode.rawValue, physicalRoot: physicalRoot, capabilities: capabilities)
}

/// Whether a guest physical address names one of the virtual interrupt-file
/// pages selected by an MSI mask/pattern pair. The comparison is made on page
/// numbers exactly as the architecture states; mask bits are wildcarded from
/// both sides.
@_semantics("tarwin.context.any")
public func rvIOMMUMSIAddressMatches(
  guestPhysicalAddress: UInt64,
  mask: UInt64,
  pattern: UInt64
) -> Bool {
  let page = guestPhysicalAddress >> 12
  return page & ~mask == pattern & ~mask
}

/// Extract the flat MSI interrupt-file number by parallel bit extraction of
/// the guest physical page number using the mask. This is the architecture's
/// exact packed index into the MSI page table.
@_semantics("tarwin.context.any")
public func rvIOMMUMSIInterruptFileNumber(guestPhysicalAddress: UInt64, mask: UInt64) -> UInt64 {
  var source = (guestPhysicalAddress >> 12) & mask
  var bit: UInt64 = 1
  var result: UInt64 = 0
  var outputShift: UInt64 = 0
  while bit != 0 {
    if mask & bit != 0 {
      if source & bit != 0 { result |= UInt64(1) << outputShift }
      source &= ~bit
      outputShift += 1
    }
    bit <<= 1
  }
  return result
}
