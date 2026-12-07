import Foundation
import Tarboot
import TarwinImage
import TarwinImageHost
import TarwinImageLink
import TarwinLoader

// The testable command implementation behind tarwin-image-verify. The
// executable target is only process entry and output plumbing; argument
// validation, artifact files, authentication evidence and the stable report
// are produced here so release fixtures exercise the same code the command
// runs.

public struct TarwinImageVerifyFailure: Error, Equatable, Sendable {
  public var message: String

  public init(_ message: String) {
    self.message = message
  }
}

private func commandFailure(_ message: String) -> TarwinImageVerifyFailure {
  TarwinImageVerifyFailure(message)
}

private func hex(_ bytes: [UInt8]) -> String {
  bytes.map { String(format: "%02x", $0) }.joined()
}

private func blakeCvFromHexDigest(_ text: String) -> BlakeCv? {
  guard text.count == 64 else { return nil }
  var bytes: [UInt8] = []
  bytes.reserveCapacity(32)
  var index = text.startIndex
  while index < text.endIndex {
    let next = text.index(index, offsetBy: 2)
    guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
    bytes.append(byte)
    index = next
  }
  func word(_ at: Int) -> UInt32 {
    UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
      | UInt32(bytes[at + 3]) << 24
  }
  return BlakeCv(
    w0: word(0), w1: word(4), w2: word(8), w3: word(12),
    w4: word(16), w5: word(20), w6: word(24), w7: word(28))
}

private func finalizationEvidenceArgument(_ text: String) -> LoaderFinalizationEvidence? {
  guard let colon = text.firstIndex(of: ":") else { return nil }
  let inputText = String(text[..<colon])
  let buildText = String(text[text.index(after: colon)...])
  guard let input = blakeCvFromHexDigest(inputText),
    let build = blakeCvFromHexDigest(buildText)
  else { return nil }
  return LoaderFinalizationEvidence(tvisaInput: input, libtirrtBuild: build)
}

private func readFile(_ path: String) throws(TarwinImageVerifyFailure) -> [UInt8] {
  guard let contents = FileManager.default.contents(atPath: path), !contents.isEmpty else {
    throw commandFailure("cannot read \(path)")
  }
  return [UInt8](contents)
}

private func signerName(_ signer: BootSignerClass) -> String {
  switch signer {
  case .tesseraRelease: return "release"
  case .device: return "device"
  case .developer: return "developer"
  case .userPlatform: return "user-platform"
  }
}

private func signerName(_ signer: LoaderSignerClass) -> String {
  switch signer {
  case .tesseraRelease: return "release"
  case .device: return "device"
  case .developer: return "developer"
  case .userPlatform: return "user-platform"
  }
}

private func signerName(_ signer: BootSetNativeImageSignerClass) -> String {
  switch signer {
  case .tesseraRelease: return "release"
  case .device: return "device"
  case .developer: return "developer"
  case .userPlatform: return "user-platform"
  }
}

private func loaderSignerClass(named name: String) -> LoaderSignerClass? {
  switch name {
  case "release": return .tesseraRelease
  case "device": return .device
  case "developer": return .developer
  case "user-platform": return .userPlatform
  default: return nil
  }
}

private func enrolledRootParts(_ argument: String) -> (className: String, path: String)? {
  guard let equals = argument.firstIndex(of: "=") else { return nil }
  let className = String(argument[..<equals])
  let path = String(argument[argument.index(after: equals)...])
  return className.isEmpty || path.isEmpty ? nil : (className, path)
}

private func bootSetAuthenticationInputFailure(
  _ rejection: BootSetArchiveAuthenticationEvidenceRejection
) -> TarwinImageVerifyFailure {
  switch rejection {
  case .unreadableFile(let path):
    return commandFailure("cannot read \(path)")
  case .missingRevocations:
    return commandFailure("--signature needs --revocations")
  case .invalidAuthenticationTime:
    return commandFailure("--signature needs --at as a decimal trusted Unix time")
  case .noEnrolledRoots:
    return commandFailure("--signature needs at least one --enrolled-root")
  case .malformedEnrolledRoot:
    return commandFailure("--enrolled-root needs <class>=<der-file>")
  case .unknownEnrolledRootClass(let className):
    return commandFailure("unknown enrolled-root class \(className)")
  }
}

/// Run the complete verifier command except for writing its report to the
/// process. `arguments` excludes the executable name, exactly as the command
/// line parser receives it.
///
/// Single-image mode has three explicit evidence levels. The default proves
/// artifact structure and any self-contained signature proof. `--authenticate`
/// adds enrolled-root, canonical revocation and trusted-time evidence.
/// `--execute` includes authentication and then applies production execution
/// admission using independently supplied train, CPU-feature, vector-scale,
/// entitlement-policy and installation facts; no fact is read from the host or
/// inferred from image bytes. `--execute-shared` applies the same independent
/// machine facts while deliberately leaving the process vector-scale question
/// deferred, proving the judge-once admission shape section 7.2 gives a
/// kernel. Boot-set mode remains a separate archive/member boundary. It rejects
/// one-image execution policy, while `--machine-admission` supplies the
/// narrower independent train, baseline, CPU-feature and fixed vector-scale
/// evidence needed to prove section 6.3's device-target requirement.
public func runTarwinImageVerify(
  arguments: [String]
) throws(TarwinImageVerifyFailure) -> String {
  let architecture: KernelImageArchitecture?
  switch arguments.first {
  case "aarch64": architecture = .aarch64
  case "x64": architecture = .x64
  case "rv64": architecture = .rv64
  default: architecture = nil
  }
  guard arguments.count >= 2, let architecture, let architectureName = arguments.first else {
    throw commandFailure(
      "usage: tarwin-image-verify <aarch64|x64|rv64>"
        + " [--role <kernel|app-executable|app-framework|app-plugin|system-executable|system-framework|system-plugin|driver>]"
        + " [--authenticate|--execute|--execute-shared --enrolled-root <class>=<der>..."
        + " --revocations <trv1> --at <unix-time>]"
        + " [--execute|--execute-shared --current-train <y.m.w> --architecture-baseline <yes|no>"
        + " --trusted-features <file> [--process-vscale <none|n>]"
        + " --entitlement-policy <file> --installation <certified|standard>"
        + " --device-key <this-device|other-device> --developer-mode <yes|no>]"
        + " [--finalization-evidence <tvisa-blake3-256>:<finalizer-build-blake3-256>] <image>"
        + " or tarwin-image-verify <aarch64|x64|rv64> --boot-set"
        + " --driver <path> [--driver <path>...]"
        + " [--signature <tsg1> --enrolled-root <class>=<der>..."
        + " --revocations <trv1> --at <unix-time>]"
        + " [--machine-admission --current-train <y.m.w> --architecture-baseline <yes|no>"
        + " --trusted-features <file> --process-vscale <none|n>]"
        + " [--boot-admission --selected-slot <a|b|recovery> --security-floor <decimal|unavailable>] <archive>")
  }
  var role = ImageRole.kernel
  var roleGiven = false
  var bootSetMode = false
  var machineAdmission = false
  var bootAdmission = false
  var selectedSlotText: String?
  var securityFloorText: String?
  var authenticateImage = false
  var executeImage = false
  var executeSharedImage = false
  var currentTrainText: String?
  var architectureBaselineText: String?
  var trustedFeaturesPath: String?
  var processVScaleText: String?
  var entitlementPolicyPath: String?
  var installationText: String?
  var deviceKeyText: String?
  var developerModeText: String?
  var driverNames: [String] = []
  var signaturePath: String?
  var revocationsPath: String?
  var authenticationTimeText: String?
  var finalizationEvidenceText: String?
  var enrolledRootArguments: [String] = []
  var positional: [String] = []
  var index = 1
  while index < arguments.count {
    switch arguments[index] {
    case "--role":
      index += 1
      guard index < arguments.count, let parsed = ImageRole(arguments[index]) else {
        throw commandFailure("--role needs one of: kernel, app-executable, app-framework, app-plugin, system-executable, system-framework, system-plugin, driver")
      }
      role = parsed
      roleGiven = true
    case "--boot-set":
      bootSetMode = true
    case "--machine-admission":
      machineAdmission = true
    case "--boot-admission":
      bootAdmission = true
    case "--selected-slot":
      index += 1
      guard index < arguments.count, ["a", "b", "recovery"].contains(arguments[index]),
        selectedSlotText == nil
      else { throw commandFailure("--selected-slot needs a, b or recovery") }
      selectedSlotText = arguments[index]
    case "--security-floor":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty, securityFloorText == nil else {
        throw commandFailure("--security-floor needs one decimal anti-rollback floor or unavailable")
      }
      securityFloorText = arguments[index]
    case "--authenticate":
      authenticateImage = true
    case "--execute":
      executeImage = true
    case "--execute-shared":
      executeSharedImage = true
    case "--current-train":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty, currentTrainText == nil else {
        throw commandFailure("--current-train needs one <year>.<month>.<week> train")
      }
      currentTrainText = arguments[index]
    case "--architecture-baseline":
      index += 1
      guard index < arguments.count, ["yes", "no"].contains(arguments[index]),
        architectureBaselineText == nil
      else {
        throw commandFailure("--architecture-baseline needs yes or no")
      }
      architectureBaselineText = arguments[index]
    case "--trusted-features":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty, trustedFeaturesPath == nil else {
        throw commandFailure("--trusted-features needs one canonical feature-set file")
      }
      trustedFeaturesPath = arguments[index]
    case "--process-vscale":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty, processVScaleText == nil else {
        throw commandFailure("--process-vscale needs none or a decimal scale")
      }
      processVScaleText = arguments[index]
    case "--entitlement-policy":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty, entitlementPolicyPath == nil else {
        throw commandFailure("--entitlement-policy needs one canonical entitlement-array file")
      }
      entitlementPolicyPath = arguments[index]
    case "--installation":
      index += 1
      guard index < arguments.count, ["certified", "standard"].contains(arguments[index]),
        installationText == nil
      else { throw commandFailure("--installation needs certified or standard") }
      installationText = arguments[index]
    case "--device-key":
      index += 1
      guard index < arguments.count, ["this-device", "other-device"].contains(arguments[index]),
        deviceKeyText == nil
      else { throw commandFailure("--device-key needs this-device or other-device") }
      deviceKeyText = arguments[index]
    case "--developer-mode":
      index += 1
      guard index < arguments.count, ["yes", "no"].contains(arguments[index]),
        developerModeText == nil
      else { throw commandFailure("--developer-mode needs yes or no") }
      developerModeText = arguments[index]
    case "--driver":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty else {
        throw commandFailure("--driver needs an archive path")
      }
      driverNames.append(arguments[index])
    case "--signature":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty, signaturePath == nil else {
        throw commandFailure("--signature needs one detached TSG1 file")
      }
      signaturePath = arguments[index]
    case "--revocations":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty, revocationsPath == nil else {
        throw commandFailure("--revocations needs one canonical TRV1 file")
      }
      revocationsPath = arguments[index]
    case "--at":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty, authenticationTimeText == nil else {
        throw commandFailure("--at needs one trusted Unix time")
      }
      authenticationTimeText = arguments[index]
    case "--enrolled-root":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty else {
        throw commandFailure("--enrolled-root needs <class>=<der-file>")
      }
      enrolledRootArguments.append(arguments[index])
    case "--finalization-evidence":
      index += 1
      guard index < arguments.count, !arguments[index].isEmpty, finalizationEvidenceText == nil
      else {
        throw commandFailure("--finalization-evidence needs <tvisa-blake3-256>:<finalizer-build-blake3-256>")
      }
      finalizationEvidenceText = arguments[index]
    default:
      positional.append(arguments[index])
    }
    index += 1
  }
  guard positional.count == 1 else { throw commandFailure("exactly one artifact file") }

  if bootSetMode {
    guard !roleGiven else { throw commandFailure("--role is for one image, not --boot-set") }
    guard !authenticateImage else {
      throw commandFailure("--authenticate is for one image, not --boot-set")
    }
    guard finalizationEvidenceText == nil else {
      throw commandFailure("--finalization-evidence is for one image, not --boot-set")
    }
    guard !executeImage, !executeSharedImage else {
      throw commandFailure("--execute and --execute-shared are for one image, not --boot-set")
    }
    let bootSetMachineEvidence: BootSetMachineEvidence?
    if machineAdmission {
      guard let currentTrainText else {
        throw commandFailure("--machine-admission needs --current-train")
      }
      let trainParts = currentTrainText.split(separator: ".").map(String.init)
      guard trainParts.count == 3, let year = UInt8(trainParts[0]),
        let month = UInt8(trainParts[1]), let week = UInt8(trainParts[2]),
        let train = Tarboot.LoaderTrainVersion(year: year, month: month, week: week)
      else { throw commandFailure("--current-train needs a valid <year>.<month>.<week> train") }
      guard let architectureBaselineText else {
        throw commandFailure("--machine-admission needs --architecture-baseline")
      }
      guard architectureBaselineText == "yes" || architectureBaselineText == "no" else {
        throw commandFailure("--architecture-baseline needs yes or no")
      }
      guard let trustedFeaturesPath else {
        throw commandFailure("--machine-admission needs --trusted-features")
      }
      guard let processVScaleText else {
        throw commandFailure("--machine-admission needs --process-vscale")
      }
      guard entitlementPolicyPath == nil, installationText == nil, deviceKeyText == nil,
        developerModeText == nil
      else {
        throw commandFailure("entitlement and installation inputs are for one-image execution, not --machine-admission")
      }
      let processVScale: UInt8?
      if processVScaleText == "none" {
        processVScale = nil
      } else {
        guard let scale = UInt8(processVScaleText), scale != 0 else {
          throw commandFailure("--process-vscale needs none or a nonzero decimal scale")
        }
        processVScale = scale
      }
      bootSetMachineEvidence = BootSetMachineEvidence(
        currentTrain: train,
        architectureBaselineSupported: architectureBaselineText == "yes",
        trustedFeatures: try readFile(trustedFeaturesPath),
        processVScale: processVScale)
    } else {
      guard currentTrainText == nil, architectureBaselineText == nil,
        trustedFeaturesPath == nil, processVScaleText == nil, entitlementPolicyPath == nil,
        installationText == nil, deviceKeyText == nil, developerModeText == nil
      else { throw commandFailure("execution and machine inputs need --machine-admission, --execute or --execute-shared") }
      bootSetMachineEvidence = nil
    }
    let bootAdmissionEvidence: BootSetBootAdmissionEvidence?
    if bootAdmission {
      guard let selectedSlotText else {
        throw commandFailure("--boot-admission needs --selected-slot")
      }
      guard let securityFloorText else {
        throw commandFailure("--boot-admission needs --security-floor")
      }
      let securityFloor: UInt64?
      if securityFloorText == "unavailable" {
        securityFloor = nil
      } else {
        guard let floor = UInt64(securityFloorText) else {
          throw commandFailure("--boot-admission needs --security-floor as a decimal integer or unavailable")
        }
        securityFloor = floor
      }
      let selection: ProtectedBootSelection
      switch selectedSlotText {
      case "a": selection = .slot(.a)
      case "b": selection = .slot(.b)
      default: selection = .recovery
      }
      bootAdmissionEvidence = BootSetBootAdmissionEvidence(
        selection: selection, securityFloor: securityFloor)
    } else {
      guard selectedSlotText == nil, securityFloorText == nil else {
        throw commandFailure("--selected-slot and --security-floor need --boot-admission")
      }
      bootAdmissionEvidence = nil
    }
    guard !driverNames.isEmpty else {
      throw commandFailure("--boot-set needs at least one --driver")
    }
    guard let archive = ArchiveFileByteSource.open(positional[0]), archive.byteCount() != 0
    else {
      throw commandFailure("cannot read \(positional[0])")
    }

    var authenticatedSigner: BootSignerClass?
    var nonKernelImageAuthentication: BootSetNonKernelImageAuthenticationInput?
    if let signaturePath {
      let evidence: BootSetArchiveAuthenticationEvidence
      do {
        evidence = try loadBootSetArchiveAuthenticationEvidence(
          signaturePath: signaturePath, revocationsPath: revocationsPath,
          authenticationTimeText: authenticationTimeText,
          enrolledRootArguments: enrolledRootArguments)
      } catch let rejection {
        throw bootSetAuthenticationInputFailure(rejection)
      }
      let archiveSigner: BootSignerClass
      do {
        archiveSigner = try verifyBootSetDetachedSignature(
          archive: archive, envelope: evidence.envelope,
          revocations: evidence.revocations, at: evidence.at,
          enrolledRoots: evidence.enrolledRoots)
      } catch let rejection {
        if archive.failed { throw commandFailure("cannot read \(positional[0])") }
        throw commandFailure("boot-set detached signature does not authenticate: \(rejection)")
      }
      guard !archive.failed else { throw commandFailure("cannot read \(positional[0])") }
      let kernelSigner: BootSignerClass
      do {
        kernelSigner = try verifyBootKernelImageSignature(
          archive: archive, architecture: architecture,
          revocations: evidence.revocations, at: evidence.at,
          enrolledRoots: evidence.enrolledRoots)
      } catch let rejection {
        if archive.failed { throw commandFailure("cannot read \(positional[0])") }
        throw commandFailure("kernel image signature does not authenticate: \(rejection)")
      }
      guard !archive.failed else { throw commandFailure("cannot read \(positional[0])") }
      guard kernelSigner == archiveSigner else {
        throw commandFailure(
          "kernel image signer \(signerName(kernelSigner)) is not the boot-set signer "
            + signerName(archiveSigner))
      }
      nonKernelImageAuthentication = BootSetNonKernelImageAuthenticationInput(
        revocations: evidence.revocations, at: evidence.at,
        enrolledRoots: evidence.enrolledRoots)
      authenticatedSigner = archiveSigner
    } else {
      guard revocationsPath == nil, authenticationTimeText == nil, enrolledRootArguments.isEmpty
      else {
        throw commandFailure("--enrolled-root, --revocations and --at need --signature")
      }
    }

    let verification: BootSetVerification
    do {
      verification = try verifyBootSetArtifact(
        archive, architecture: architecture, driverNames: driverNames,
        authenticatedSigner: authenticatedSigner,
        nonKernelImageAuthentication: nonKernelImageAuthentication,
        machineEvidence: bootSetMachineEvidence,
        bootAdmissionEvidence: bootAdmissionEvidence)
    } catch let rejection {
      if archive.failed { throw commandFailure("cannot read \(positional[0])") }
      switch rejection {
      case .inventory(let refusal):
        throw commandFailure("boot-set inventory refused: \(refusal)")
      case .memberExtentUnreadable(let member):
        throw commandFailure("boot-set member extent is unreadable: \(member)")
      case .image(let member, let imageRejection):
        throw commandFailure("boot-set member \(member) does not verify: \(imageRejection)")
      case .imageAuthentication(let member, let imageRejection):
        throw commandFailure(
          "boot-set member \(member) signature does not authenticate: \(imageRejection)")
      case .finalizedNativeImage(let member):
        throw commandFailure("boot-set member \(member) is finalized, not unfinalized native code")
      case .machineAdmission(let member, let failure):
        throw commandFailure("boot-set member \(member) is not admitted for this machine: \(failure)")
      case .bootConfigurationAdmission(let admission):
        throw commandFailure(
          "boot-set configuration is not admitted for the protected boot evidence: \(admission)")
      case .invalidLibTesseraSystemCallInterval:
        throw commandFailure("boot-set member LibTessera has no singular system-call interval")
      }
    }
    guard !archive.failed else { throw commandFailure("cannot read \(positional[0])") }

    var lines: [String] = []
    lines.append("artifact=boot-set")
    lines.append("architecture=\(architectureName)")
    lines.append("verification=inventory-and-native-image-proofs-valid")
    if let authenticatedSigner {
      lines.append("archive-signature=detached-tsg1-authenticated")
      lines.append("archive-signer=\(signerName(authenticatedSigner))")
      lines.append("kernel-signature=native-image-authenticated")
      lines.append("kernel-signer=\(signerName(authenticatedSigner))")
      lines.append("member-signatures=all-native-images-authenticated")
    } else {
      lines.append("archive-signature=external-policy-required")
    }
    lines.append("machine-admission=\(verification.machineAdmitted ? "target-admitted" : "not-requested")")
    if let admission = verification.bootAdmissionEvidence {
      let selection: String
      switch admission.selection {
      case .slot(.a): selection = "a"
      case .slot(.b): selection = "b"
      case .recovery: selection = "recovery"
      case .persistenceUncertain: selection = "persistence-uncertain"
      }
      lines.append("boot-admission=admitted")
      lines.append("boot-selected-slot=\(selection)")
      if let floor = admission.securityFloor {
        lines.append("security-floor=\(floor)")
      } else {
        lines.append("security-floor=unavailable")
      }
    } else {
      lines.append("boot-admission=not-requested")
    }
    lines.append("archive-bytes=\(verification.archiveBytes)")
    lines.append("archive-blake3-256=\(hex(verification.archiveBLAKE3Digest))")
    lines.append("slot=\(verification.slot)")
    lines.append("security-version=\(verification.securityVersion)")
    lines.append("flags=0x\(String(verification.flags, radix: 16))")
    lines.append("kernel-options=0x\(String(verification.kernelOptions, radix: 16))")
    lines.append("system-root=\(hex(verification.systemRootHash))")
    lines.append("drivers=\(verification.driverCount)")
    lines.append("device-tree-overlays=\(verification.deviceTreeOverlayCount)")
    // Overlay extents are machine evidence in the same application order the
    // boot chain must use. They let release automation compare the verified
    // members a staged or target boot will merge without reinterpreting TIRA.
    for (index, extent) in verification.deviceTreeOverlayExtents.enumerated() {
      lines.append(
        "device-tree-overlay.\(index)=0x\(String(extent.lowerBound, radix: 16))"
          + ":0x\(String(extent.upperBound, radix: 16))")
    }
    func imageLines(_ name: String, _ image: ImageVerification) {
      lines.append("\(name)-signed=\(image.signed ? "yes" : "no")")
      lines.append("\(name)-build-id=\(hex(image.buildID))")
      lines.append("\(name)-target=\(image.target)")
      lines.append("\(name)-features=\(image.featureCount)")
      lines.append("\(name)-initializers=\(image.initializerCount)")
      lines.append("\(name)-trap-entries=\(image.trapEntryCount)")
      lines.append("\(name)-exports=\(image.exportCount)")
      if let linkageWrites = image.signedLinkageWriteCount {
        lines.append("\(name)-linkage-validation=signed-write-set-proven")
        lines.append("\(name)-linkage-writes=\(linkageWrites)")
      } else {
        lines.append("\(name)-linkage-validation=unsigned-interchange-not-applicable")
      }
    }
    imageLines("kernel", verification.kernel)
    imageLines("init", verification.initProcess)
    if let signer = verification.authenticatedImageSigners["tessera.init"] {
      lines.append("init-signer=\(signerName(signer))")
    }
    imageLines("devicekit-manager", verification.deviceKitManager)
    if let signer = verification.authenticatedImageSigners["devicekit.manager"] {
      lines.append("devicekit-manager-signer=\(signerName(signer))")
    }
    imageLines("libtessera", verification.libTessera)
    if let interval = verification.libTessera.singularExecutableInterval {
      lines.append(
        "libtessera-system-call-interval=0x\(String(interval.lowerBound, radix: 16))"
          + ":0x\(String(interval.upperBound, radix: 16))")
    }
    if let signer = verification.authenticatedImageSigners["LibTessera"] {
      lines.append("libtessera-signer=\(signerName(signer))")
    }
    for (index, driver) in verification.drivers.enumerated() {
      imageLines("driver.\(index)", driver)
      if index < driverNames.count,
        let signer = verification.authenticatedImageSigners[driverNames[index]]
      {
        lines.append("driver.\(index)-signer=\(signerName(signer))")
      }
    }
    return lines.joined(separator: "\n") + "\n"
  }

  let artifact = try readFile(positional[0])
  guard !machineAdmission else { throw commandFailure("--machine-admission is for --boot-set") }
  guard !bootAdmission, selectedSlotText == nil, securityFloorText == nil else {
    throw commandFailure("--boot-admission, --selected-slot and --security-floor are for --boot-set")
  }
  guard driverNames.isEmpty else { throw commandFailure("--driver is for --boot-set") }
  guard signaturePath == nil else { throw commandFailure("--signature is for --boot-set") }
  guard !(executeImage && executeSharedImage) else {
    throw commandFailure("do not combine --execute with --execute-shared")
  }
  guard !(authenticateImage && (executeImage || executeSharedImage)) else {
    throw commandFailure("execution admission includes authentication; do not combine it with --authenticate")
  }
  let finalizationEvidence: LoaderFinalizationEvidence?
  if let finalizationEvidenceText {
    guard let parsed = finalizationEvidenceArgument(finalizationEvidenceText) else {
      throw commandFailure(
        "--finalization-evidence needs two 64-digit hexadecimal BLAKE3-256 digests")
    }
    finalizationEvidence = parsed
  } else {
    finalizationEvidence = nil
  }
  var imageEnrolledRoots: [NativeImageEnrolledRoot] = []
  var imageAuthenticationTime: Int64?
  var imageRevocationBytes: [UInt8]?
  if authenticateImage || executeImage || executeSharedImage {
    let mode = executeImage ? "--execute" : executeSharedImage ? "--execute-shared" : "--authenticate"
    guard let revocationsPath else { throw commandFailure("\(mode) needs --revocations") }
    guard let authenticationTimeText, let authenticationTime = Int64(authenticationTimeText)
    else { throw commandFailure("\(mode) needs --at as a decimal trusted Unix time") }
    guard !enrolledRootArguments.isEmpty else {
      throw commandFailure("\(mode) needs at least one --enrolled-root")
    }
    imageRevocationBytes = try readFile(revocationsPath)
    imageAuthenticationTime = authenticationTime
    for argument in enrolledRootArguments {
      guard let parts = enrolledRootParts(argument),
        let signerClass = loaderSignerClass(named: parts.className)
      else {
        throw commandFailure("--enrolled-root needs <class>=<der-file> with a known class")
      }
      imageEnrolledRoots.append(
        NativeImageEnrolledRoot(certificate: try readFile(parts.path), signerClass: signerClass))
    }
  } else {
    guard revocationsPath == nil, authenticationTimeText == nil, enrolledRootArguments.isEmpty
    else {
      throw commandFailure(
        "--enrolled-root, --revocations and --at need --authenticate, --execute or --boot-set --signature")
    }
  }
  var executionInput: (
    train: TarwinLoader.LoaderTrainVersion, baseline: Bool, features: [UInt8], vscale: UInt8?,
    entitlements: [UInt8], context: LoaderSignerContext)?
  if executeImage || executeSharedImage {
    let executionMode = executeImage ? "--execute" : "--execute-shared"
    guard let currentTrainText else {
      throw commandFailure("\(executionMode) needs --current-train")
    }
    let trainParts = currentTrainText.split(separator: ".").map(String.init)
    guard trainParts.count == 3, let year = UInt8(trainParts[0]),
      let month = UInt8(trainParts[1]), let week = UInt8(trainParts[2]),
      let train = TarwinLoader.LoaderTrainVersion(year: year, month: month, week: week)
    else { throw commandFailure("--current-train needs a valid <year>.<month>.<week> train") }
    guard let architectureBaselineText else {
      throw commandFailure("\(executionMode) needs --architecture-baseline")
    }
    guard let trustedFeaturesPath else {
      throw commandFailure("\(executionMode) needs --trusted-features")
    }
    guard let entitlementPolicyPath else {
      throw commandFailure("\(executionMode) needs --entitlement-policy")
    }
    guard let installationText else { throw commandFailure("\(executionMode) needs --installation") }
    guard let deviceKeyText else { throw commandFailure("\(executionMode) needs --device-key") }
    guard let developerModeText else { throw commandFailure("\(executionMode) needs --developer-mode") }
    let processVScale: UInt8?
    if executeImage {
      guard let processVScaleText else {
        throw commandFailure("--execute needs --process-vscale")
      }
      if processVScaleText == "none" {
        processVScale = nil
      } else {
        guard let scale = UInt8(processVScaleText), scale != 0 else {
          throw commandFailure("--process-vscale needs none or a nonzero decimal scale")
        }
        processVScale = scale
      }
    } else {
      guard processVScaleText == nil else {
        throw commandFailure("--execute-shared defers the process vector scale; omit --process-vscale")
      }
      processVScale = nil
    }
    executionInput = (
      train: train,
      baseline: architectureBaselineText == "yes",
      features: try readFile(trustedFeaturesPath),
      vscale: processVScale,
      entitlements: try readFile(entitlementPolicyPath),
      context: LoaderSignerContext(
        installationKind: installationText == "standard" ? .standard : .certified,
        deviceKeyIsThisDevice: deviceKeyText == "this-device",
        developerMode: developerModeText == "yes"))
  } else {
    guard currentTrainText == nil, architectureBaselineText == nil, trustedFeaturesPath == nil,
      processVScaleText == nil, entitlementPolicyPath == nil, installationText == nil,
      deviceKeyText == nil, developerModeText == nil
    else { throw commandFailure("execution-admission inputs need --execute or --execute-shared") }
    executionInput = nil
  }

  let verification: ImageVerification
  var authenticatedImageSigner: LoaderSignerClass?
  var admittedEntitlementMask: UInt64?
  if executeImage || executeSharedImage {
    guard let imageRevocationBytes, let imageAuthenticationTime, let executionInput else {
      throw commandFailure("internal execution-admission input missing")
    }
    if executeImage {
      let outcome: NativeImageExecutionAdmissionOutcome
      do {
        outcome = try admitNativeImageForExecution(
          image: artifact, architecture: architecture, role: role,
          revocations: imageRevocationBytes, at: imageAuthenticationTime,
          enrolledRoots: imageEnrolledRoots,
          currentTrain: executionInput.train,
          architectureBaselineSupported: executionInput.baseline,
          trustedFeatures: executionInput.features, processVScale: executionInput.vscale,
          authorizedEntitlements: executionInput.entitlements,
          signerContext: executionInput.context,
          finalizationEvidence: finalizationEvidence)
      } catch let rejection {
        throw commandFailure("native image execution admission input is invalid: \(rejection)")
      }
      switch outcome {
      case .admitted(let admission):
        verification = admission.artifact
        admittedEntitlementMask = admission.entitlements.mask
      case .refused(let refusal):
        throw commandFailure("native image execution admission refused: \(refusal)")
      }
    } else {
      let outcome: NativeImageSharedAdmissionOutcome
      do {
        outcome = try admitNativeImageForSharedExecution(
          image: artifact, architecture: architecture, role: role,
          revocations: imageRevocationBytes, at: imageAuthenticationTime,
          enrolledRoots: imageEnrolledRoots,
          currentTrain: executionInput.train,
          architectureBaselineSupported: executionInput.baseline,
          trustedFeatures: executionInput.features,
          authorizedEntitlements: executionInput.entitlements,
          signerContext: executionInput.context,
          finalizationEvidence: finalizationEvidence)
      } catch let rejection {
        throw commandFailure("native image execution admission input is invalid: \(rejection)")
      }
      switch outcome {
      case .admitted(let admission):
        verification = admission.artifact
        admittedEntitlementMask = admission.entitlements.mask
      case .refused(let refusal):
        throw commandFailure("native image shared execution admission refused: \(refusal)")
      }
    }
  } else if authenticateImage {
    guard let imageRevocationBytes, let imageAuthenticationTime else {
      throw commandFailure("internal authentication input missing")
    }
    do {
      let authentication = try verifyNativeImageSignature(
        image: artifact, architecture: architecture, role: role,
        revocations: imageRevocationBytes, at: imageAuthenticationTime,
        enrolledRoots: imageEnrolledRoots, finalizationEvidence: finalizationEvidence)
      verification = authentication.artifact
      authenticatedImageSigner = authentication.signerClass
    } catch let rejection {
      throw commandFailure("native image signature does not authenticate: \(rejection)")
    }
  } else {
    do {
      verification = try verifyImageArtifact(
        artifact, architecture: architecture, role: role,
        finalizationEvidence: finalizationEvidence)
    } catch let rejection {
      switch rejection {
      case .notAnImage:
        throw commandFailure("not an image of architecture \(architectureName) and this role")
      case .signatureProofInvalid:
        throw commandFailure(
          "signed structure, but the build identifier or hybrid proof does not verify")
      case .roleMismatch(let profile, let kind):
        throw commandFailure("note 7 is profile \(profile) kind \(kind), not the required role")
      case .finalizationEvidenceWithoutNote:
        throw commandFailure("finalization evidence was supplied for an unfinalized image")
      case .finalizationEvidenceMismatch:
        throw commandFailure("note 6 does not match the independent finalization evidence")
      }
    }
  }

  func version(_ v: KernelImageVersion) -> String { "\(v.year).\(v.month).\(v.week)" }
  var lines: [String] = []
  lines.append("architecture=\(architectureName)")
  lines.append("signed=\(verification.signed ? "yes" : "no")")
  lines.append(
    "verification=\(verification.signed ? "signature-proof-verified" : "unsigned-artifact-valid")")
  if let authenticatedImageSigner {
    lines.append("image-signature=native-image-authenticated")
    lines.append("image-signer=\(signerName(authenticatedImageSigner))")
  }
  if executeImage || executeSharedImage {
    if let admittedEntitlementMask {
      lines.append("execution-admission=\(executeImage ? "admitted" : "shared-admitted")")
      lines.append("execution-entitlement-mask=0x\(String(admittedEntitlementMask, radix: 16))")
      if executeSharedImage { lines.append("execution-process-scale=deferred") }
    }
  }
  lines.append("build-id=\(hex(verification.buildID))")
  lines.append("entry=0x\(String(verification.entry, radix: 16))")
  lines.append("segments=\(verification.loadSegments)")
  lines.append("image-extent-bytes=\(verification.imageExtentBytes)")
  lines.append("load-alignment=\(verification.strictestLoadAlignment)")
  let census = verification.segmentCensus
  lines.append("segment-census-program-headers=\(census.programHeaders)")
  lines.append("segment-census-loads=\(census.loads)")
  lines.append("segment-census-read-execute=\(census.readExecuteLoads)")
  lines.append("segment-census-read-only=\(census.readOnlyLoads)")
  lines.append("segment-census-read-write=\(census.readWriteLoads)")
  lines.append("segment-census-other-protection=\(census.otherProtectionLoads)")
  lines.append("segment-census-tls=\(census.tlsDescriptions)")
  lines.append("segment-census-relro=\(census.relroDescriptions)")
  lines.append("segment-census-note=\(census.noteDescriptions)")
  lines.append("segment-census-other=\(census.otherHeaders)")
  lines.append("loader-records=\(verification.hasLoaderRecords ? "yes" : "no")")
  lines.append("initializers=\(verification.initializerCount)")
  lines.append("trap-entries=\(verification.trapEntryCount)")
  lines.append("exports=\(verification.exportCount)")
  if let linkageWrites = verification.signedLinkageWriteCount {
    lines.append("linkage-validation=signed-write-set-proven")
    lines.append("linkage-writes=\(linkageWrites)")
  } else {
    lines.append("linkage-validation=unsigned-interchange-not-applicable")
  }
  lines.append("train-build=\(version(verification.buildTrain))")
  lines.append("train-tir=\(version(verification.tirVersion))")
  lines.append("train-expiry=\(version(verification.expiryTrain))")
  lines.append("target=\(verification.target)")
  lines.append("features=\(verification.featureCount)")
  switch verification.scalableVectors {
  case .agnostic: lines.append("svec=agnostic")
  case .fixed(let vscale): lines.append("svec=fixed:\(vscale)")
  }
  lines.append("profile=\(verification.profile)")
  lines.append("kind=\(verification.kind)")
  lines.append("finalized=\(verification.finalized ? "yes" : "no")")
  if let tvisaHash = verification.finalizerTVISAHash,
    let buildHash = verification.finalizerBuildHash
  {
    lines.append("finalizer-tvisa-blake3-256=\(hex(tvisaHash))")
    lines.append("finalizer-build-blake3-256=\(hex(buildHash))")
    lines.append("finalization-evidence=\(finalizationEvidence == nil ? "not-supplied" : "verified")")
  }
  lines.append("entitlements=\(verification.entitlementCount)")
  lines.append("entitlement-bytes=\(verification.entitlementBytes.count)")
  return lines.joined(separator: "\n") + "\n"
}
