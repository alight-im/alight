import FuzzCore
import TarwinBoot
import TarwinImage
import TarwinPackaging
import TarwinUpdate

/// Malformed-input harness for the decisions release discovery evidence
/// drives before any train object is fetched (Tarwin sections 29, 33 and
/// 36): mirror catalog selection, whole-image/delta download planning and
/// the update path a running system may take. Catalogs and metadata are
/// hostile discovery evidence even after they decode, because a manually
/// constructed or wrongly ordered population can still ask these pure
/// decision boundaries for an answer.
///
/// Byte 0 picks the surface:
///
///   0  catalog release selection under a hostile entry population
///   1  download edition planning under hostile metadata and slot state
///   2  release update planning and its path selection composition
public enum PackagingPlanningFuzz: FuzzTarget {
  public static let name = "packaging-planning"
  public static let surface = "mirror-selection-download-update-planning"
  public static let maximumInputBytes = 192
  public static let failureVocabulary = [
    "selection-result-differs", "selection-error-differs", "selection-order-differs",
    "selection-constraint-violated", "selection-not-newest",
    "download-plan-differs", "download-error-differs", "download-image-binding-differs",
    "download-edition-binding-differs", "download-replaced-live-volume",
    "update-plan-differs", "update-error-differs", "update-target-differs",
    "update-path-differs", "update-download-inconsistent",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 3 {
    case 0: return selectionCase(&bytes)
    case 1: return downloadCase(&bytes)
    default: return updateCase(&bytes)
    }
  }

  public static func seeds() -> [[UInt8]] {
    var seeds: [[UInt8]] = []

    // Selection: empty, architecture-absent, floor-absent, ordinary newest,
    // equal-train prefix ties and exact duplicate entries.
    seeds.append([0])
    seeds.append([0, 0, 3, 2, 20, 0, 4, 9, 0, 1, 40, 0, 5, 2, 0, 2, 2])
    seeds.append([0, 0, 2, 2, 20, 0, 0, 1, 0, 1, 40, 0, 0, 2, 0, 2, 3])
    seeds.append([0, 0, 1, 3, 30, 0, 0, 8, 0, 1, 20, 0, 0, 9, 0, 2, 10, 0, 1, 7, 0, 3, 0])
    seeds.append([0, 0, 1, 2, 50, 0, 0, 9, 0, 0, 50, 0, 0, 9, 0, 1, 1])
    seeds.append([0, 0, 1, 2, 50, 0, 0, 9, 0, 0, 50, 0, 0, 9, 0, 0, 4])

    // Download planning: no editions, no whole image, exact delta, missing
    // delta fallback, replaceable and live-volume refusals.
    seeds.append([1, 2, 0, 1])
    seeds.append([1, 1, 2, 1, 2])
    seeds.append([1, 0, 2, 0, 2, 30, 0, 1, 31, 0])
    seeds.append([1, 0, 4, 1, 2, 30, 0, 1, 31, 0])
    seeds.append([1, 0, 4, 0, 2, 30, 0, 1, 31, 0])
    seeds.append([1, 5, 1, 1])
    seeds.append([1, 3, 5, 1, 2, 30, 0, 1, 31, 0])

    // Update planning: live activation, equal train, firmware and tarboot
    // reboots, soft-reboot acceptance, window miss and the UP-043 live volume.
    seeds.append([2, 0, 0, 0, 1, 0, 0, 2, 1])
    seeds.append([2, 1, 0, 0, 1, 0, 0, 2, 1])
    seeds.append([2, 2, 0, 0, 1, 0, 0, 2, 1])
    seeds.append([2, 3, 1, 0, 1, 0, 0, 2, 1])
    seeds.append([2, 4, 0, 1, 1, 0, 0, 2, 1])
    seeds.append([2, 5, 0, 0, 1, 0, 0, 2, 1])
    seeds.append([2, 7, 0, 0, 0, 0, 4, 2, 1])
    return seeds
  }

  // MARK: Shared model construction

  static func architecture(_ selector: UInt8) -> KernelImageArchitecture {
    switch selector % 3 {
    case 0: return .aarch64
    case 1: return .x64
    default: return .rv64
    }
  }

  static func trainSerial(_ train: TarwinTrainVersion) -> Int {
    (Int(train.year) - 1) * 60 + (Int(train.month) - 1) * 5 + Int(train.week) - 1
  }

  static func train(serial: Int) -> TarwinTrainVersion {
    let serialCount = 99 * 12 * 5
    let bounded = ((serial % serialCount) + serialCount) % serialCount
    let year = UInt8(bounded / 60 + 1)
    let month = UInt8((bounded % 60) / 5 + 1)
    let week = UInt8(bounded % 5 + 1)
    guard let train = TarwinTrainVersion(year: year, month: month, week: week)
    else { fatalError("enumerated train version is invalid") }
    return train
  }

  static func trainPrecedes(_ lhs: TarwinTrainVersion, _ rhs: TarwinTrainVersion) -> Bool {
    trainSerial(lhs) < trainSerial(rhs)
  }

  static func nonzeroDigest(_ marker: UInt64) -> Digest256 {
    fuzzDigest((marker << 1) | 1)
  }

  static func history(endingAt endTrain: TarwinTrainVersion, count rawCount: Int, stride: Int) -> [TarwinTrainVersion] {
    let end = trainSerial(endTrain)
    let count = max(1, min(rawCount, 8))
    let step = max(1, min(stride, 9))
    var serials: [Int] = []
    for index in 0..<(count - 1) {
      let distance = (count - 1 - index) * step
      serials.append(max(0, end - distance))
    }
    serials.append(end)
    var unique: [Int] = []
    for serial in serials where unique.last != serial { unique.append(serial) }
    if unique.last != end { unique.append(end) }
    return unique.map { train(serial: $0) }
  }

  static func window(history: [TarwinTrainVersion]) -> TrainWindow {
    history.withUnsafeBufferPointer { buffer in
      TrainWindow(history: buffer) ?? TrainWindow(first: history[history.count - 1])
    }
  }

  static func metadata(
    train: TarwinTrainVersion, history: [TarwinTrainVersion], editions: [TrainReleaseEdition],
    kernelChanged: Bool = true, firmwareChanged: Bool = false, tarbootChanged: Bool = false,
    kernelDigest: Digest256? = nil, systemCallTable: Digest256? = nil
  ) -> TrainReleaseMetadata {
    TrainReleaseMetadata(
      train: train, securityVersion: 9, kernelArchitecture: .aarch64,
      systemRoot: nonzeroDigest(10), kernelDigest: kernelDigest ?? nonzeroDigest(11),
      systemCallTable: systemCallTable ?? nonzeroDigest(12), packageDigest: nonzeroDigest(13),
      packageBytes: 4096, kernelChanged: kernelChanged, firmwareChanged: firmwareChanged,
      tarbootChanged: tarbootChanged, trainWindow: window(history: history), editions: editions)
  }

  // MARK: Surface 0: catalog release selection

  enum SelectionOutcome: Equatable {
    case selected(TrainReleaseCatalogEntry)
    case architectureUnavailable
    case securityFloorUnavailable
    case unexpected
  }

  static func selectionOracle(
    entries: [TrainReleaseCatalogEntry], architecture: KernelImageArchitecture, floor: UInt64
  ) -> SelectionOutcome {
    var sawArchitecture = false
    var selected: TrainReleaseCatalogEntry?
    for entry in entries where entry.kernelArchitecture == architecture {
      sawArchitecture = true
      guard entry.securityVersion >= floor else { continue }
      if let current = selected {
        if trainPrecedes(current.train, entry.train) {
          selected = entry
        } else if current.train == entry.train,
          Array(entry.releasePrefix.utf8).lexicographicallyPrecedes(Array(current.releasePrefix.utf8))
        {
          selected = entry
        }
      } else {
        selected = entry
      }
    }
    if let selected { return .selected(selected) }
    return sawArchitecture ? .securityFloorUnavailable : .architectureUnavailable
  }

  static func runSelection(
    entries: [TrainReleaseCatalogEntry], architecture: KernelImageArchitecture, floor: UInt64
  ) -> SelectionOutcome {
    do {
      let selected = try selectTrainRelease(
        catalog: TrainReleaseCatalog(entries: entries), kernelArchitecture: architecture,
        securityFloor: floor)
      return .selected(selected)
    } catch let error as TrainMirrorSelectionError {
      switch error {
      case .architectureUnavailable(_): return .architectureUnavailable
      case .securityFloorUnavailable(_): return .securityFloorUnavailable
      default: return .unexpected
      }
    } catch {
      return .unexpected
    }
  }

  static func selectionEntry(index: Int, bytes: inout FuzzBytes, queryArchitecture: KernelImageArchitecture) -> TrainReleaseCatalogEntry {
    let serial = Int(bytes.u16() % 5_000)
    let architectureSelector = bytes.u8()
    let entryArchitecture = architectureSelector & 1 == 0
      ? queryArchitecture : architecture(architectureSelector >> 1)
    let security = UInt64(bytes.u16() % 12)
    let prefixIndex = bytes.u8() % 4
    let prefix = "/r\(prefixIndex)-\(serial % 5)-\(index)/"
    return TrainReleaseCatalogEntry(
      releasePrefix: prefix, train: train(serial: serial), securityVersion: security,
      kernelArchitecture: entryArchitecture, systemRoot: nonzeroDigest(UInt64(100 + index)),
      packageDigest: nonzeroDigest(UInt64(120 + index)), packageBytes: UInt64(1_000 + index),
      metadataBytes: UInt64(300 + index), metadataDigest: nonzeroDigest(UInt64(140 + index)))
  }

  static func selectionCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "release-selection")
    let queryArchitecture = architecture(bytes.u8())
    let floorSelector = bytes.u8()
    let floor: UInt64 = switch floorSelector % 6 {
    case 0: 0
    case 1: 1
    case 2: 8
    case 3: 9
    case 4: 10
    default: UInt64.max
    }
    let count = Int(bytes.u8() % 9)
    var entries: [TrainReleaseCatalogEntry] = []
    for index in 0..<count {
      entries.append(selectionEntry(index: index, bytes: &bytes, queryArchitecture: queryArchitecture))
    }

    let variant = bytes.u8() % 6
    if count >= 2 {
      switch variant {
      case 1:
        // Equal trains with different prefixes exercise lexicographic tie selection.
        entries[1].train = entries[0].train
        entries[1].kernelArchitecture = queryArchitecture
        entries[0].kernelArchitecture = queryArchitecture
        entries[1].securityVersion = max(entries[0].securityVersion, entries[1].securityVersion)
        entries[0].securityVersion = entries[1].securityVersion
        entries[0].releasePrefix = "/z/"
        entries[1].releasePrefix = "/a/"
      case 2:
        let absentArchitecture = queryArchitecture == .aarch64 ? KernelImageArchitecture.x64 : KernelImageArchitecture.aarch64
        for index in entries.indices { entries[index].kernelArchitecture = absentArchitecture }
      case 3:
        for index in entries.indices where entries[index].kernelArchitecture == queryArchitecture {
          entries[index].securityVersion = floor == 0 ? 0 : floor - 1
        }
      case 4:
        entries[1] = entries[0]
      default:
        break
      }
    }
    evaluation.edge("selection:variant:\(variant)")
    evaluation.edge("selection:count:\(min(count, 8))")
    evaluation.edge("selection:floor:\(floor == UInt64.max ? "max" : String(floor))")

    let expected = selectionOracle(entries: entries, architecture: queryArchitecture, floor: floor)
    let actual = runSelection(entries: entries, architecture: queryArchitecture, floor: floor)
    evaluation.edge("selection:expected:\(expected.edgeName)")
    evaluation.require(actual == expected, actual.isError ? "selection-error-differs" : "selection-result-differs")

    let reversed = runSelection(entries: Array(entries.reversed()), architecture: queryArchitecture, floor: floor)
    evaluation.require(reversed == actual, "selection-order-differs")

    if case .selected(let entry) = actual {
      evaluation.require(
        entry.kernelArchitecture == queryArchitecture && entry.securityVersion >= floor,
        "selection-constraint-violated")
      var newest = true
      for other in entries where other.kernelArchitecture == queryArchitecture && other.securityVersion >= floor {
        if trainPrecedes(entry.train, other.train) { newest = false }
        if entry.train == other.train,
          Array(other.releasePrefix.utf8).lexicographicallyPrecedes(Array(entry.releasePrefix.utf8))
        {
          newest = false
        }
      }
      evaluation.require(newest, "selection-not-newest")
    }
    return evaluation
  }

  // MARK: Surface 1: download edition planning

  enum DownloadOutcome: Equatable {
    case planned(TrainReleaseDownloadPlan)
    case missingWholeImage
    case systemImageInUse
    case unexpected

    var isError: Bool { planned == nil }
    var planned: TrainReleaseDownloadPlan? {
      if case .planned(let plan) = self { return plan }
      return nil
    }
  }

  static func downloadEditions(variant: UInt8, bytes: inout FuzzBytes) -> ([TrainReleaseEdition], [Digest256]) {
    let rootA = nonzeroDigest(UInt64(1_000 + bytes.u8()))
    let rootB = nonzeroDigest(UInt64(2_000 + bytes.u8()))
    func edition(_ root: Digest256, _ marker: UInt64) -> TrainReleaseEdition {
      TrainReleaseEdition(
        baseRoot: root, imageSize: UInt64(128 + bytes.u8()),
        imageDigest: nonzeroDigest(marker))
    }
    switch variant % 8 {
    case 0:
      return ([edition(.zero, 11), edition(rootA, 12), edition(rootB, 13)], [rootA, rootB])
    case 1:
      return ([edition(rootA, 14), edition(rootB, 15)], [rootA, rootB])
    case 2:
      return ([], [rootA, rootB])
    case 3:
      return ([edition(.zero, 16), edition(rootA, 17), edition(rootA, 18)], [rootA, rootB])
    case 4:
      return ([edition(rootA, 19), edition(.zero, 20)], [rootA, rootB])
    case 5:
      return ([edition(.zero, 21)], [rootA, rootB])
    case 6:
      return ([edition(.zero, 22), edition(rootB, 23), edition(rootA, 24)], [rootA, rootB])
    default:
      return ([edition(.zero, 25), edition(.zero, 26), edition(rootA, 27)], [rootA, rootB])
    }
  }

  static func heldRoot(mode: UInt8, roots: [Digest256]) -> Digest256? {
    switch mode % 6 {
    case 0: return nil
    case 1: return .zero
    case 2: return roots[0]
    case 3: return roots[min(1, roots.count - 1)]
    case 4: return nonzeroDigest(9_999)
    default: return roots[0]
    }
  }

  static func downloadOracle(
    metadata: TrainReleaseMetadata, holding root: Digest256?, replaceable: Bool
  ) -> DownloadOutcome {
    guard let whole = metadata.editions.first(where: { $0.baseRoot.isZero }) else {
      return .missingWholeImage
    }
    if let root, !root.isZero,
      let delta = metadata.editions.first(where: { $0.baseRoot == root })
    {
      return .planned(TrainReleaseDownloadPlan(
        edition: .delta(from: root), image: delta, usedWholeImageFallback: false))
    }
    guard replaceable else { return .systemImageInUse }
    return .planned(TrainReleaseDownloadPlan(
      edition: .wholeImage, image: whole, usedWholeImageFallback: root?.isZero == false))
  }

  static func runDownload(
    metadata: TrainReleaseMetadata, holding root: Digest256?, replaceable: Bool
  ) -> DownloadOutcome {
    do {
      return .planned(try planTrainReleaseDownload(
        release: metadata, holding: root, volumeReplaceable: replaceable))
    } catch TrainReleaseDownloadPlanningError.missingWholeImageEdition {
      return .missingWholeImage
    } catch TrainReleaseDownloadPlanningError.systemImageInUse {
      return .systemImageInUse
    } catch {
      return .unexpected
    }
  }

  static func downloadCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "download-planning")
    let variant = bytes.u8() % 8
    let heldMode = bytes.u8()
    let replaceable = bytes.u8() & 1 != 0
    let releaseSerial = 200 + Int(bytes.u8())
    let (editions, roots) = downloadEditions(variant: variant, bytes: &bytes)
    let holding = heldRoot(mode: heldMode, roots: roots)
    let releaseTrain = train(serial: releaseSerial)
    let history = history(endingAt: releaseTrain, count: 1, stride: 1)
    let release = metadata(train: releaseTrain, history: history, editions: editions)

    evaluation.edge("download:variant:\(variant)")
    evaluation.edge("download:held:\(heldMode % 6)")
    evaluation.edge("download:replaceable:\(replaceable)")

    let expected = downloadOracle(metadata: release, holding: holding, replaceable: replaceable)
    let actual = runDownload(metadata: release, holding: holding, replaceable: replaceable)
    evaluation.edge("download:expected:\(expected.edgeName)")
    evaluation.require(actual == expected, actual.isError ? "download-error-differs" : "download-plan-differs")

    if case .planned(let plan) = actual {
      evaluation.require(release.editions.contains(plan.image), "download-image-binding-differs")
      switch plan.edition {
      case .delta(let root):
        evaluation.require(plan.image.baseRoot == root && holding == root, "download-edition-binding-differs")
      case .wholeImage:
        evaluation.require(plan.image.baseRoot.isZero, "download-edition-binding-differs")
        evaluation.require(replaceable, "download-replaced-live-volume")
      }
    }
    return evaluation
  }

  // MARK: Surface 2: release update planning and path composition

  enum UpdateOutcome: Equatable {
    case planned(TrainReleaseUpdatePlan)
    case trainNotNewer
    case missingWholeImage
    case systemImageInUse
    case unexpected

    var isError: Bool { planned == nil }
    var planned: TrainReleaseUpdatePlan? {
      if case .planned(let plan) = self { return plan }
      return nil
    }
  }

  static func pathOracle(
    release: TrainReleaseMetadata, history: [TarwinTrainVersion], running: RunningSystem
  ) -> UpdatePath {
    if release.firmwareChanged || release.tarbootChanged { return .fullReboot }
    if !release.kernelChanged, release.kernelDigest == running.kernelDigest,
      release.systemCallTable == running.systemCallTable
    {
      return .liveActivation
    }
    if running.softRebootAvailable && history.contains(running.kernelTrain) { return .softReboot }
    return .fullReboot
  }

  static func updateOracle(
    release: TrainReleaseMetadata, history: [TarwinTrainVersion], running: RunningSystem,
    holding: Digest256?
  ) -> UpdateOutcome {
    guard trainPrecedes(running.train, release.train) else { return .trainNotNewer }
    let target: BootSlot = running.slot == .a ? .b : .a
    let replaceable = running.imageSlot != target
    switch downloadOracle(metadata: release, holding: holding, replaceable: replaceable) {
    case .planned(let download):
      return .planned(TrainReleaseUpdatePlan(
        targetSlot: target, targetVolumeReplaceable: replaceable,
        path: pathOracle(release: release, history: history, running: running), download: download))
    case .missingWholeImage: return .missingWholeImage
    case .systemImageInUse: return .systemImageInUse
    case .unexpected: return .unexpected
    }
  }

  static func runUpdate(
    release: TrainReleaseMetadata, running: RunningSystem, holding: Digest256?
  ) -> UpdateOutcome {
    do {
      return .planned(try planTrainReleaseUpdate(release: release, running: running, holding: holding))
    } catch TrainReleaseUpdatePlanningError.trainNotNewer {
      return .trainNotNewer
    } catch TrainReleaseDownloadPlanningError.missingWholeImageEdition {
      return .missingWholeImage
    } catch TrainReleaseDownloadPlanningError.systemImageInUse {
      return .systemImageInUse
    } catch {
      return .unexpected
    }
  }

  static func updateCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "update-planning")
    let variant = bytes.u8() % 8
    let slot: BootSlot = bytes.u8() & 1 == 0 ? .a : .b
    let softRebootAvailable = bytes.u8() & 1 != 0
    let imageSlotMode = bytes.u8() % 4
    let downloadVariant = bytes.u8()
    let heldMode = bytes.u8()

    let runningTrain = train(serial: 500)
    let releaseSerial: Int
    if variant == 1 {
      releaseSerial = 500 - Int(bytes.u8() % 20)
    } else {
      releaseSerial = 500 + 1 + Int(bytes.u8() % 20)
    }
    let releaseTrain = train(serial: releaseSerial)
    let releaseHistory = history(
      endingAt: releaseTrain, count: 2 + Int(bytes.u8() % 5), stride: 1 + Int(bytes.u8() % 4))
    let kernelTrainInWindow = variant == 4 || (bytes.u8() & 2 != 0 && variant != 5)
    let kernelTrain = kernelTrainInWindow ? releaseHistory[0] : train(serial: releaseSerial + 40)
    let runningKernelDigest = nonzeroDigest(7_001)
    let runningTableDigest = nonzeroDigest(7_002)
    let kernelDigestMatches = variant == 0 || bytes.u8() & 1 != 0
    let tableDigestMatches = variant == 0 || bytes.u8() & 1 != 0
    var running = RunningSystem(
      train: runningTrain, slot: slot, kernelDigest: runningKernelDigest,
      systemCallTable: runningTableDigest, softRebootAvailable: softRebootAvailable,
      kernelTrain: kernelTrain)
    if imageSlotMode == 0 { running.imageSlot = running.slot == .a ? .b : .a }

    let (editions, roots) = downloadEditions(variant: downloadVariant, bytes: &bytes)
    let holding = heldRoot(mode: heldMode, roots: roots)
    let release = metadata(
      train: releaseTrain, history: releaseHistory, editions: editions,
      kernelChanged: variant != 0, firmwareChanged: variant == 2, tarbootChanged: variant == 3,
      kernelDigest: kernelDigestMatches ? runningKernelDigest : nonzeroDigest(8_001),
      systemCallTable: tableDigestMatches ? runningTableDigest : nonzeroDigest(8_002))

    evaluation.edge("update:variant:\(variant)")
    evaluation.edge("update:download:\(downloadVariant % 8)")
    evaluation.edge("update:soft:\(softRebootAvailable)")
    evaluation.edge("update:image-slot-mode:\(imageSlotMode)")

    let expected = updateOracle(
      release: release, history: releaseHistory, running: running, holding: holding)
    let actual = runUpdate(release: release, running: running, holding: holding)
    evaluation.edge("update:expected:\(expected.edgeName)")
    evaluation.require(actual == expected, actual.isError ? "update-error-differs" : "update-plan-differs")

    let expectedPath = pathOracle(release: release, history: releaseHistory, running: running)
    evaluation.require(
      updatePath(release: release, running: running) == expectedPath, "update-path-differs")

    if case .planned(let plan) = actual {
      let target: BootSlot = running.slot == .a ? .b : .a
      evaluation.require(
        plan.targetSlot == target && plan.targetVolumeReplaceable == (running.imageSlot != target),
        "update-target-differs")
      let download = downloadOracle(
        metadata: release, holding: holding, replaceable: plan.targetVolumeReplaceable)
      evaluation.require(download.planned == plan.download, "update-download-inconsistent")
    }
    return evaluation
  }
}

extension PackagingPlanningFuzz.SelectionOutcome {
  var isError: Bool {
    switch self {
    case .architectureUnavailable, .securityFloorUnavailable, .unexpected: return true
    case .selected: return false
    }
  }

  var edgeName: String {
    switch self {
    case .selected: return "selected"
    case .architectureUnavailable: return "architecture-unavailable"
    case .securityFloorUnavailable: return "security-floor-unavailable"
    case .unexpected: return "unexpected"
    }
  }
}

extension PackagingPlanningFuzz.DownloadOutcome {
  var edgeName: String {
    switch self {
    case .planned: return "planned"
    case .missingWholeImage: return "missing-whole-image"
    case .systemImageInUse: return "system-image-in-use"
    case .unexpected: return "unexpected"
    }
  }
}

extension PackagingPlanningFuzz.UpdateOutcome {
  var edgeName: String {
    switch self {
    case .planned: return "planned"
    case .trainNotNewer: return "train-not-newer"
    case .missingWholeImage: return "missing-whole-image"
    case .systemImageInUse: return "system-image-in-use"
    case .unexpected: return "unexpected"
    }
  }
}
