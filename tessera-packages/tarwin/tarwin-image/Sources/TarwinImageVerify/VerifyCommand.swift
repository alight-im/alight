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
        + " [--role <kernel|system-executable|system-framework|driver>]"
        + " [--authenticate --enrolled-root <class>=<der>..."
        + " --revocations <trv1> --at <unix-time>]"
        + " [--finalization-evidence <tvisa-blake3-256>:<finalizer-build-blake3-256>] <image>"
        + " or tarwin-image-verify <aarch64|x64|rv64> --boot-set"
        + " --driver <path> [--driver <path>...]"
        + " [--signature <tsg1> --enrolled-root <class>=<der>..."
        + " --revocations <trv1> --at <unix-time>] <archive>")
  }
  var role = ImageRole.kernel
  var roleGiven = false
  var bootSetMode = false
  var authenticateImage = false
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
        throw commandFailure("--role needs kernel, system-executable, system-framework or driver")
      }
      role = parsed
      roleGiven = true
    case "--boot-set":
      bootSetMode = true
    case "--authenticate":
      authenticateImage = true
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
        nonKernelImageAuthentication: nonKernelImageAuthentication)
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
      case .debugKernelOptionsWithoutDebugImage:
        throw commandFailure(
          "boot-set configuration requests debug-only kernel options without the debug-image flag")
      case .finalizedNativeImage(let member):
        throw commandFailure("boot-set member \(member) is finalized, not unfinalized native code")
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
    lines.append("archive-bytes=\(verification.archiveBytes)")
    lines.append("archive-blake3-256=\(hex(verification.archiveBLAKE3Digest))")
    lines.append("slot=\(verification.slot)")
    lines.append("security-version=\(verification.securityVersion)")
    lines.append("flags=0x\(String(verification.flags, radix: 16))")
    lines.append("kernel-options=0x\(String(verification.kernelOptions, radix: 16))")
    lines.append("system-root=\(hex(verification.systemRootHash))")
    lines.append("drivers=\(verification.driverCount)")
    lines.append("device-tree-overlays=\(verification.deviceTreeOverlayCount)")
    func imageLines(_ name: String, _ image: ImageVerification) {
      lines.append("\(name)-signed=\(image.signed ? "yes" : "no")")
      lines.append("\(name)-build-id=\(hex(image.buildID))")
      lines.append("\(name)-target=\(image.target)")
      lines.append("\(name)-features=\(image.featureCount)")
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
  guard driverNames.isEmpty else { throw commandFailure("--driver is for --boot-set") }
  guard signaturePath == nil else { throw commandFailure("--signature is for --boot-set") }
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
  if authenticateImage {
    guard let revocationsPath else { throw commandFailure("--authenticate needs --revocations") }
    guard let authenticationTimeText, let authenticationTime = Int64(authenticationTimeText)
    else { throw commandFailure("--authenticate needs --at as a decimal trusted Unix time") }
    guard !enrolledRootArguments.isEmpty else {
      throw commandFailure("--authenticate needs at least one --enrolled-root")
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
        "--enrolled-root, --revocations and --at need --authenticate or --boot-set --signature")
    }
  }
  let verification: ImageVerification
  var authenticatedImageSigner: LoaderSignerClass?
  if authenticateImage {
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
