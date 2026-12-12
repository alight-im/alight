import TarwinDevice

// PCI family decision fuzz oracle (DeviceKit.md section 20.4). Inputs are
// scripts of fixed-size operation records for the pure section 10.1 feature
// decisions: resizable-BAR selection, L1.2 link timing calculation and
// SR-IOV VF BAR resource publication. Hardware enumeration facts are fixed
// trusted fixtures; only client/composition-controlled geometry and resource
// evidence come from the bytes. The encodings are oracle inputs, never PCI
// wire formats.
//
// Integer fields are little endian. As in the low-speed oracle, their low
// nibbles select exact boundary evidence so one-byte mutations move directly
// across lower bounds, upper bounds, overflow and ordinary values rather than
// waiting for random bytes to assemble those edges.

private enum PciFeatureFuzzCoding {
  static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
    index < input.count ? input[index] : 0
  }

  static func uint16(_ input: [UInt8], at index: Int) -> UInt16 {
    UInt16(byte(input, at: index)) | UInt16(byte(input, at: index + 1)) << 8
  }

  static func uint32(_ input: [UInt8], at index: Int) -> UInt32 {
    UInt32(byte(input, at: index))
      | UInt32(byte(input, at: index + 1)) << 8
      | UInt32(byte(input, at: index + 2)) << 16
      | UInt32(byte(input, at: index + 3)) << 24
  }

  static func uint64(_ input: [UInt8], at index: Int) -> UInt64 {
    var value: UInt64 = 0
    for offset in 0..<8 {
      value |= UInt64(byte(input, at: index + offset)) << UInt64(offset * 8)
    }
    return value
  }

  /// Map one raw integer into exact boundary evidence and ordinary values.
  /// The callers keep `maximum` far below the integer roof except when the
  /// boundary being exercised is itself the roof; the saturating cases make
  /// even that mutation total rather than trapping inside the oracle.
  static func edge64(_ raw: UInt64, minimum: UInt64, maximum: UInt64) -> UInt64 {
    return switch raw & 0x0f {
    case 0: 0
    case 1: 1
    case 2: minimum == 0 ? 0 : minimum - 1
    case 3: minimum
    case 4: minimum == UInt64.max ? UInt64.max : minimum + 1
    case 5: maximum == 0 ? 0 : maximum - 1
    case 6: maximum
    case 7: maximum == UInt64.max ? UInt64.max : maximum + 1
    case 8: UInt64.max
    case 9: maximum > UInt64.max / 2 ? UInt64.max : maximum * 2
    default: raw % (maximum >= UInt64.max - 1 ? UInt64.max : maximum + 2)
    }
  }

  static func bytes(pages: UInt64, pageBytes: UInt64 = 4_096) -> UInt64 {
    guard pageBytes != 0, pages <= UInt64.max / pageBytes else { return UInt64.max }
    return pages * pageBytes
  }

  static func saturatingAdd(_ left: UInt64, _ right: UInt64) -> UInt64 {
    let (sum, overflow) = left.addingReportingOverflow(right)
    return overflow ? UInt64.max : sum
  }

  static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
    .violation(.invariant(invariant))
  }

  static func validRange(base: UInt64, length: UInt64) -> Bool {
    length != 0 && length - 1 <= UInt64.max - base
  }

  static func aligned(_ value: UInt64, to alignment: UInt64) -> Bool {
    alignment != 0 && alignment & (alignment - 1) == 0 && value & (alignment - 1) == 0
  }

  static func rangesOverlap(
    _ leftBase: UInt64, _ leftLength: UInt64,
    _ rightBase: UInt64, _ rightLength: UInt64
  ) -> Bool {
    guard validRange(base: leftBase, length: leftLength),
      validRange(base: rightBase, length: rightLength)
    else { return false }
    if leftBase <= rightBase { return rightBase - leftBase < leftLength }
    return leftBase - rightBase < rightLength
  }
}

/// Family-protocol fuzz oracle for PCI feature decision logic. One input is
/// a sequence of 64-byte records. Byte zero selects the operation: resizable
/// BAR policy, L1.2 timing or SR-IOV resource publication. A short final
/// record is zero padded. Every record consumes cooperative budget before it
/// is interpreted, and SR-IOV publication additionally consumes the VF and
/// window population it validates.
public struct DeviceKitPciFeatureFuzzTarget: Sendable {
  private typealias Coding = PciFeatureFuzzCoding

  private enum Invariant {
    static let resizeShapeMismatch: UInt64 = 1
    static let resizeDecisionMismatch: UInt64 = 2
    static let l1ShapeMismatch: UInt64 = 3
    static let l1ProgramMismatch: UInt64 = 4
    static let windowShapeMismatch: UInt64 = 5
    static let assignmentMismatch: UInt64 = 6
    static let aperturePublicationMismatch: UInt64 = 7
  }

  private enum DecisionCoverage {
    static let resizeBase: UInt64 = 0x60_0000
    static let l1Base: UInt64 = 0x61_0000
    static let assignmentBase: UInt64 = 0x62_0000
  }

  private static let recordBytes = 64
  private static let windowBase: UInt64 = 0x0000_0001_0000_0000
  private static let windowSpacing: UInt64 = 0x0000_0000_0100_0000

  public init() {}

  // MARK: Resizable BAR

  /// Independent transcription of the section 10.1 resize policy. It works
  /// only from integer evidence, not by asking the production decision to
  /// grade itself.
  private static func expectedResizeDecision(
    capability: PciResizableBar, currentBytes: UInt64,
    platformMaximumBytes: UInt64, duringEnumeration: Bool
  ) -> PciResizableBarDecision {
    guard duringEnumeration, platformMaximumBytes != 0 else { return .leaveUnchanged }
    var selected: UInt8?
    var bit: UInt8 = 27
    while true {
      if capability.supportedSizes & (UInt32(1) << bit) != 0 {
        let bytes = UInt64(1) << (UInt32(bit) + 20)
        if bytes <= platformMaximumBytes {
          selected = bit
          break
        }
      }
      if bit == 0 { break }
      bit -= 1
    }
    guard let encoding = selected else { return .leaveUnchanged }
    let bytes = UInt64(1) << (UInt32(encoding) + 20)
    if bytes == currentBytes { return .alreadyLargest(bytes: bytes) }
    return .resize(barIndex: capability.barIndex, encoding: encoding, bytes: bytes)
  }

  private static func executeResize(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let barIndex = Coding.byte(input, at: base + 1)
    let supportedSizes = Coding.uint32(input, at: base + 2)
    let currentBytes = Coding.edge64(
      Coding.uint64(input, at: base + 6), minimum: 1 << 20,
      maximum: UInt64(1) << 47)
    let platformMaximum = Coding.edge64(
      Coding.uint64(input, at: base + 14), minimum: 1 << 20,
      maximum: UInt64(1) << 47)
    let duringEnumeration = Coding.byte(input, at: base + 22) & 1 != 0

    let expectedValid = barIndex < 6 && supportedSizes != 0
      && supportedSizes & 0xf000_0000 == 0
    let capability = PciResizableBar(barIndex: barIndex, supportedSizes: supportedSizes)
    guard (capability != nil) == expectedValid else {
      return Coding.violation(Invariant.resizeShapeMismatch)
    }
    coverage.insert(DecisionCoverage.resizeBase | (expectedValid ? 1 : 2))
    guard let capability else { return nil }

    guard capability.barIndex == barIndex, capability.supportedSizes == supportedSizes else {
      return Coding.violation(Invariant.resizeShapeMismatch)
    }

    let actual = pciResizableBarDecision(
      capability: capability, currentBytes: currentBytes,
      platformMaximumBytes: platformMaximum, duringEnumeration: duringEnumeration)
    let expected = expectedResizeDecision(
      capability: capability, currentBytes: currentBytes,
      platformMaximumBytes: platformMaximum, duringEnumeration: duringEnumeration)
    guard actual == expected else {
      return Coding.violation(Invariant.resizeDecisionMismatch)
    }
    switch actual {
    case .leaveUnchanged:
      coverage.insert(DecisionCoverage.resizeBase | 0x10)
    case .alreadyLargest:
      coverage.insert(DecisionCoverage.resizeBase | 0x20)
    case .resize:
      coverage.insert(DecisionCoverage.resizeBase | 0x30)
    }
    return nil
  }

  // MARK: L1.2 timing

  private static func expectedTimingCapabilityValid(_ word: UInt32) -> Bool {
    (word & 0x10) != 0 && ((word >> 16) & 0x3) != 3
  }

  private static func powerOnMicroseconds(scale: UInt8, value: UInt8) -> UInt32 {
    let unit: UInt32 = scale == 0 ? 2 : scale == 1 ? 10 : 100
    return unit * UInt32(value)
  }

  /// Independent calculation of PCIe's larger-common/larger-power timing
  /// rule and threshold encoding, decoded directly from the input words.
  private static func expectedL12Program(
    upstreamWord: UInt32, downstreamWord: UInt32
  ) -> PciL12TimingProgram {
    let upstreamCommon = UInt8((upstreamWord >> 8) & 0xff)
    let downstreamCommon = UInt8((downstreamWord >> 8) & 0xff)
    let upstreamScale = UInt8((upstreamWord >> 16) & 0x3)
    let downstreamScale = UInt8((downstreamWord >> 16) & 0x3)
    let upstreamValue = UInt8((upstreamWord >> 19) & 0x1f)
    let downstreamValue = UInt8((downstreamWord >> 19) & 0x1f)
    let upstreamPower = powerOnMicroseconds(scale: upstreamScale, value: upstreamValue)
    let downstreamPower = powerOnMicroseconds(scale: downstreamScale, value: downstreamValue)

    let common = max(upstreamCommon, downstreamCommon)
    let useUpstreamPower = upstreamPower > downstreamPower
    let powerScale = useUpstreamPower ? upstreamScale : downstreamScale
    let powerValue = useUpstreamPower ? upstreamValue : downstreamValue
    let power = useUpstreamPower ? upstreamPower : downstreamPower
    let thresholdNanoseconds = (UInt64(2 + 4) + UInt64(common) + UInt64(power)) * 1_000

    var thresholdScale: UInt8 = 0
    var unit: UInt64 = 1
    var thresholdValue = thresholdNanoseconds
    while thresholdScale < 5, thresholdNanoseconds > unit * 0x3ff {
      thresholdScale += 1
      unit = thresholdScale == 1 ? 32 : unit * 32
      thresholdValue = (thresholdNanoseconds + unit - 1) / unit
    }
    if thresholdScale == 5, thresholdNanoseconds > unit * 0x3ff {
      thresholdValue = 0x3ff
    }

    let control1 = UInt32(common) << 8 | UInt32(thresholdValue) << 16
      | UInt32(thresholdScale) << 29
    let control2 = UInt32(powerScale) | UInt32(powerValue) << 3
    return PciL12TimingProgram(
      control1: control1, control2: control2,
      commonModeRestoreMicroseconds: common, powerOnMicroseconds: power,
      thresholdNanoseconds: thresholdNanoseconds)
  }

  private static func executeL1Timing(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let upstreamWord = Coding.uint32(input, at: base + 24)
    let downstreamWord = Coding.uint32(input, at: base + 28)
    let upstream = PciL1SubstateTimingCapability(capabilityWord: upstreamWord)
    let downstream = PciL1SubstateTimingCapability(capabilityWord: downstreamWord)
    let expectedUpstreamValid = expectedTimingCapabilityValid(upstreamWord)
    let expectedDownstreamValid = expectedTimingCapabilityValid(downstreamWord)
    guard (upstream != nil) == expectedUpstreamValid,
      (downstream != nil) == expectedDownstreamValid
    else { return Coding.violation(Invariant.l1ShapeMismatch) }
    coverage.insert(
      DecisionCoverage.l1Base | (expectedUpstreamValid ? 1 : 2)
        | (expectedDownstreamValid ? 4 : 8))
    guard let upstream, let downstream else { return nil }
    guard upstream.commonModeRestoreMicroseconds == UInt8((upstreamWord >> 8) & 0xff),
      downstream.commonModeRestoreMicroseconds == UInt8((downstreamWord >> 8) & 0xff),
      upstream.powerOnScale == UInt8((upstreamWord >> 16) & 0x3),
      downstream.powerOnScale == UInt8((downstreamWord >> 16) & 0x3),
      upstream.powerOnValue == UInt8((upstreamWord >> 19) & 0x1f),
      downstream.powerOnValue == UInt8((downstreamWord >> 19) & 0x1f)
    else { return Coding.violation(Invariant.l1ShapeMismatch) }

    let actual = pciL12TimingProgram(upstream: upstream, downstream: downstream)
    let expected = expectedL12Program(
      upstreamWord: upstreamWord, downstreamWord: downstreamWord)
    guard actual == expected else {
      return Coding.violation(Invariant.l1ProgramMismatch)
    }
    coverage.insert(DecisionCoverage.l1Base | 0x10)
    return nil
  }

  // MARK: SR-IOV resource publication

  private struct WindowEvidence: Equatable {
    var barIndex: UInt8
    var prefetchable: Bool
    var apertureBase: UInt64
    var apertureLength: UInt64
    var perVirtualFunctionBytes: UInt64
    var systemPageBytes: UInt64
  }

  private static func windowEvidenceValid(_ evidence: WindowEvidence) -> Bool {
    evidence.barIndex < 6
      && evidence.systemPageBytes >= 4_096
      && evidence.systemPageBytes <= UInt64(1) << 43
      && evidence.systemPageBytes & (evidence.systemPageBytes - 1) == 0
      && Coding.validRange(base: evidence.apertureBase, length: evidence.apertureLength)
      && Coding.aligned(evidence.apertureBase, to: evidence.systemPageBytes)
      && evidence.apertureLength % evidence.systemPageBytes == 0
      && evidence.perVirtualFunctionBytes != 0
      && evidence.perVirtualFunctionBytes % evidence.systemPageBytes == 0
      && evidence.perVirtualFunctionBytes <= evidence.apertureLength
  }

  private static func windowFits(
    _ window: PciSriovBarWindow, count: UInt16
  ) -> Bool {
    let (required, overflow) = window.perVirtualFunctionBytes.multipliedReportingOverflow(
      by: UInt64(count))
    return !overflow && required <= window.aperture.length
  }

  /// Independent transcription of VF BAR attachment: canonical sorted unique
  /// BAR windows, one consistent system page, no overlap, enough aperture for
  /// every VF and exact consecutive slices in ascending VF order.
  private static func expectedAssignment(
    virtualFunctions: [PciVirtualFunctionNodePlan], windows: [PciSriovBarWindow]
  ) -> [PciVirtualFunctionNodePlan]? {
    guard !virtualFunctions.isEmpty, virtualFunctions.count <= Int(UInt16.max),
      windows.count <= 6
    else { return nil }
    let count = UInt16(virtualFunctions.count)
    var requesters = Set<UInt16>()
    let deviceID = virtualFunctions[0].deviceID
    for (position, function) in virtualFunctions.enumerated() {
      guard function.index == UInt16(position), function.deviceID == deviceID,
        !requesters.contains(function.requester)
      else { return nil }
      requesters.insert(function.requester)
    }

    let ordered = windows.sorted { $0.barIndex < $1.barIndex }
    for position in ordered.indices {
      let window = ordered[position]
      guard windowFits(window, count: count) else { return nil }
      if position != ordered.startIndex {
        let previous = ordered[position - 1]
        guard previous.barIndex != window.barIndex,
          previous.systemPageBytes == window.systemPageBytes
        else { return nil }
      }
      for otherPosition in ordered.indices where otherPosition > position {
        let other = ordered[otherPosition]
        guard !Coding.rangesOverlap(
          window.aperture.base, window.aperture.length,
          other.aperture.base, other.aperture.length)
        else { return nil }
      }
    }

    var plans: [PciVirtualFunctionNodePlan] = []
    for function in virtualFunctions {
      var assignments: [PciVirtualFunctionBarAssignment] = []
      for window in ordered {
        guard count != 0, function.index < count else { return nil }
        let (required, overflow) = window.perVirtualFunctionBytes.multipliedReportingOverflow(
          by: UInt64(count))
        guard !overflow, required <= window.aperture.length else { return nil }
        let offset = window.perVirtualFunctionBytes * UInt64(function.index)
        let range = DeviceRange(
          base: window.aperture.base + offset, length: window.perVirtualFunctionBytes)
        guard let assignment = PciVirtualFunctionBarAssignment(
          barIndex: window.barIndex, prefetchable: window.prefetchable, range: range)
        else { return nil }
        assignments.append(assignment)
      }
      plans.append(PciVirtualFunctionNodePlan(
        index: function.index, requester: function.requester,
        deviceID: function.deviceID, bars: assignments))
    }
    return plans
  }

  private static func makeVirtualFunctions(
    count: Int, mutationFlags: UInt8
  ) -> [PciVirtualFunctionNodePlan] {
    var functions: [PciVirtualFunctionNodePlan] = []
    guard count > 0 else { return functions }
    for index in 0..<count {
      var planIndex = UInt16(index)
      var requester = UInt16(0x0108 + index * 2)
      var deviceID: UInt16 = 0xbeef
      if count > 1, index == count - 1 {
        if mutationFlags & 1 != 0 { planIndex = 0 }
        if mutationFlags & 2 != 0 { requester = 0x0108 }
        if mutationFlags & 4 != 0 { deviceID = 0xbee0 }
      }
      functions.append(PciVirtualFunctionNodePlan(
        index: planIndex, requester: requester, deviceID: deviceID))
    }
    return functions
  }

  private static func decodeWindow(
    input: [UInt8], descriptor: Int, position: Int, mutationFlags: UInt8
  ) -> (evidence: WindowEvidence, window: PciSriovBarWindow?, failure: DeviceKitFuzzOutcome?) {
    let barByte = Coding.byte(input, at: descriptor)
    let flags = Coding.byte(input, at: descriptor + 1)
    let barIndex = barByte % 8
    let prefetchable = flags & 1 != 0
    let perVFPages = Coding.edge64(
      UInt64(Coding.uint16(input, at: descriptor + 2)), minimum: 1, maximum: 8)
    let aperturePages = Coding.edge64(
      UInt64(Coding.uint16(input, at: descriptor + 4)), minimum: 1, maximum: 32)
    let basePages = Coding.edge64(
      UInt64(Coding.uint16(input, at: descriptor + 6)), minimum: 0, maximum: 8)
    // Byte eight selects the composition page granularity. The fixture keeps
    // most inputs on 4 KiB pages while still making uniform 64 KiB windows
    // and mixed-page rejection ordinary nearby mutations. Spacing is 16 MiB,
    // so both page sizes divide every canonical fixture base exactly and the
    // largest encoded aperture still fits inside its position's slot.
    let windowPageBytes: UInt64 = Coding.byte(input, at: descriptor + 8) % 4 == 3
      ? 65_536 : 4_096
    let perVirtualFunctionBytes = Coding.bytes(
      pages: perVFPages, pageBytes: windowPageBytes)
    let apertureLength = Coding.bytes(pages: aperturePages, pageBytes: windowPageBytes)
    var apertureBase = Coding.saturatingAdd(
      windowBase + UInt64(position) * windowSpacing,
      Coding.bytes(pages: basePages, pageBytes: windowPageBytes))
    if flags & 2 != 0 { apertureBase = Coding.saturatingAdd(apertureBase, 0x800) }
    if position != 0, mutationFlags & 8 != 0 {
      apertureBase = Coding.saturatingAdd(
        windowBase, Coding.bytes(pages: basePages, pageBytes: windowPageBytes))
    }

    let evidence = WindowEvidence(
      barIndex: barIndex, prefetchable: prefetchable,
      apertureBase: apertureBase, apertureLength: apertureLength,
      perVirtualFunctionBytes: perVirtualFunctionBytes,
      systemPageBytes: windowPageBytes)
    let range = DeviceRange(base: apertureBase, length: apertureLength)
    let window = PciSriovBarWindow(
      barIndex: barIndex, prefetchable: prefetchable, aperture: range,
      perVirtualFunctionBytes: perVirtualFunctionBytes,
      systemPageBytes: windowPageBytes)
    guard (window != nil) == windowEvidenceValid(evidence) else {
      return (evidence, nil, Coding.violation(Invariant.windowShapeMismatch))
    }
    if let window {
      guard window.barIndex == barIndex, window.prefetchable == prefetchable,
        window.aperture == range, window.perVirtualFunctionBytes == perVirtualFunctionBytes,
        window.systemPageBytes == windowPageBytes
      else { return (evidence, nil, Coding.violation(Invariant.windowShapeMismatch)) }
    }
    return (evidence, window, nil)
  }

  private static func verifyAperturePublication(
    plans: [PciVirtualFunctionNodePlan], displayController: Bool
  ) -> Bool {
    for plan in plans {
      guard let apertures = pciSriovVirtualFunctionMmioApertures(
        plan, displayController: displayController)
      else { return false }
      guard apertures.count == plan.bars.count, !apertures.overflowed else { return false }
      for position in plan.bars.indices {
        let bar = plan.bars[position]
        let aperture = apertures[position]
        guard aperture.range == bar.range,
          aperture.frameBuffer == (displayController && bar.prefetchable)
        else { return false }
      }
    }
    return true
  }

  private static func executeSriovAssignment(
    input: [UInt8], base: Int, budget: inout DeviceKitFuzzBudget,
    coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let countByte = Coding.byte(input, at: base + 1) % 5
    let mutationFlags = Coding.byte(input, at: base + 2)
    let displayController = Coding.byte(input, at: base + 3) & 1 != 0
    let windowCount = Int(Coding.byte(input, at: base + 4) % 4)
    let functions = makeVirtualFunctions(count: Int(countByte), mutationFlags: mutationFlags)
    for _ in functions {
      guard budget.consume() else { return .incomplete }
    }

    var windows: [PciSriovBarWindow] = []
    var invalidWindows = 0
    for position in 0..<windowCount {
      guard budget.consume() else { return .incomplete }
      let decoded = decodeWindow(
        input: input, descriptor: base + 16 + position * 16,
        position: position, mutationFlags: mutationFlags)
      if let failure = decoded.failure { return failure }
      if let window = decoded.window {
        windows.append(window)
      } else {
        invalidWindows += 1
      }
    }
    coverage.insert(
      DecisionCoverage.assignmentBase | (UInt64(min(windowCount, 3)) << 4)
        | (invalidWindows == 0 ? 1 : 2))
    guard invalidWindows == 0 else { return nil }

    let actual = pciSriovAssignVirtualFunctionBars(functions, windows: windows)
    let expected = expectedAssignment(virtualFunctions: functions, windows: windows)
    guard actual == expected else {
      return Coding.violation(Invariant.assignmentMismatch)
    }
    guard let assigned = actual else {
      coverage.insert(DecisionCoverage.assignmentBase | 0x100)
      return nil
    }
    guard verifyAperturePublication(plans: assigned, displayController: displayController)
    else { return Coding.violation(Invariant.aperturePublicationMismatch) }
    coverage.insert(DecisionCoverage.assignmentBase | 0x200)
    return nil
  }

  /// Execute one input. Every record and every variable population element
  /// consumes budget before work, so truncated execution is incomplete rather
  /// than a pass over only part of the hostile input.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let failure: DeviceKitFuzzOutcome?
      switch Coding.byte(input, at: base) % 3 {
      case 0:
        failure = Self.executeResize(input: input, base: base, coverage: &coverage)
      case 1:
        failure = Self.executeL1Timing(input: input, base: base, coverage: &coverage)
      default:
        failure = Self.executeSriovAssignment(
          input: input, base: base, budget: &budget, coverage: &coverage)
      }
      if let failure { return failure }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one PCI feature campaign closure. State is
/// constructed inside the call so reproduction never depends on campaign
/// iteration history.
public func executeDeviceKitPciFeatureFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitPciFeatureFuzzTarget().execute(input: input, budget: &budget)
}
