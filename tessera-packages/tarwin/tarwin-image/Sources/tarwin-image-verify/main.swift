import Foundation
import Tarboot
import TarwinImage
import TarwinImageLink
import TarwinLoader

// tarwin-image-verify <aarch64|x64|rv64> [--role <kernel|system-executable|system-framework|driver>]
//     [--authenticate --enrolled-root <class>=<der>... --revocations <trv1> --at <unix-time>] <image>
// tarwin-image-verify <aarch64|x64|rv64> --boot-set --driver <path> [--driver <path>...]
//     [--signature <tsg1> --enrolled-root <class>=<der>... --revocations <trv1> --at <unix-time>] <archive>
//
// Verifies image artifacts against the loader's own consumer inspections
// (Tarwin §7.1, §7.5) and reports what verification established as stable
// key=value lines. An unsigned image must pass the unsigned-artifact
// inspection; a signed image must additionally have its recomputed build
// identifier, transcript and hybrid proof verify against the leaf keys of
// the chain it carries. --authenticate adds the loader's production
// native-image authentication: certificate chains, validity at the trusted
// instant, canonical revocations and independent root enrollment decide the
// reported signer class; artifact bytes never enroll themselves.
//
// Boot-set verification composes tarboot's complete TIRA inventory scan,
// exact member digests and canonical boot configuration with those image
// proofs for the kernel and every early native image (§6.3). With
// --signature, tarboot's detached TSG1 authentication runs first over the
// complete archive digest; the enrolled roots, revocation member and trusted
// instant are independent command-line evidence, never derived from the
// artifact. The kernel member's own section 7.1 signature is then
// authenticated through tarboot's production kernel boundary and must carry
// the same enrolled signer class as the archive. That class bounds the boot
// configuration's flag and option admission exactly as tarboot's does.
// Signer policy, train admission and CPU admission remain the consumer's
// platform decisions.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-verify: \(message)\n".utf8))
  exit(1)
}

func hex(_ bytes: [UInt8]) -> String {
  bytes.map { String(format: "%02x", $0) }.joined()
}

func readFile(_ path: String) -> [UInt8] {
  guard let contents = FileManager.default.contents(atPath: path), !contents.isEmpty else {
    fail("cannot read \(path)")
  }
  return [UInt8](contents)
}

func signerName(_ signer: BootSignerClass) -> String {
  switch signer {
  case .tesseraRelease: return "release"
  case .device: return "device"
  case .developer: return "developer"
  case .userPlatform: return "user-platform"
  }
}

func signerName(_ signer: LoaderSignerClass) -> String {
  switch signer {
  case .tesseraRelease: return "release"
  case .device: return "device"
  case .developer: return "developer"
  case .userPlatform: return "user-platform"
  }
}

func bootSignerClass(named name: String) -> BootSignerClass? {
  switch name {
  case "release": return .tesseraRelease
  case "device": return .device
  case "developer": return .developer
  case "user-platform": return .userPlatform
  default: return nil
  }
}

func loaderSignerClass(named name: String) -> LoaderSignerClass? {
  switch name {
  case "release": return .tesseraRelease
  case "device": return .device
  case "developer": return .developer
  case "user-platform": return .userPlatform
  default: return nil
  }
}

func enrolledRootParts(_ argument: String) -> (className: String, path: String)? {
  guard let equals = argument.firstIndex(of: "=") else { return nil }
  let className = String(argument[..<equals])
  let path = String(argument[argument.index(after: equals)...])
  return className.isEmpty || path.isEmpty ? nil : (className, path)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let architecture: KernelImageArchitecture?
switch arguments.first {
case "aarch64": architecture = .aarch64
case "x64": architecture = .x64
case "rv64": architecture = .rv64
default: architecture = nil
}
guard arguments.count >= 2, let architecture else {
  fail(
    "usage: tarwin-image-verify <aarch64|x64|rv64>"
      + " [--role <kernel|system-executable|system-framework|driver>]"
      + " [--authenticate --enrolled-root <class>=<der>..."
      + " --revocations <trv1> --at <unix-time>] <image>"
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
var enrolledRootArguments: [String] = []
var positional: [String] = []
var index = 1
while index < arguments.count {
  switch arguments[index] {
  case "--role":
    index += 1
    guard index < arguments.count, let parsed = ImageRole(arguments[index]) else {
      fail("--role needs kernel, system-executable, system-framework or driver")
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
      fail("--driver needs an archive path")
    }
    driverNames.append(arguments[index])
  case "--signature":
    index += 1
    guard index < arguments.count, !arguments[index].isEmpty, signaturePath == nil else {
      fail("--signature needs one detached TSG1 file")
    }
    signaturePath = arguments[index]
  case "--revocations":
    index += 1
    guard index < arguments.count, !arguments[index].isEmpty, revocationsPath == nil else {
      fail("--revocations needs one canonical TRV1 file")
    }
    revocationsPath = arguments[index]
  case "--at":
    index += 1
    guard index < arguments.count, !arguments[index].isEmpty, authenticationTimeText == nil else {
      fail("--at needs one trusted Unix time")
    }
    authenticationTimeText = arguments[index]
  case "--enrolled-root":
    index += 1
    guard index < arguments.count, !arguments[index].isEmpty else {
      fail("--enrolled-root needs <class>=<der-file>")
    }
    enrolledRootArguments.append(arguments[index])
  default:
    positional.append(arguments[index])
  }
  index += 1
}
guard positional.count == 1 else { fail("exactly one artifact file") }
let artifact = readFile(positional[0])

if bootSetMode {
  guard !roleGiven else { fail("--role is for one image, not --boot-set") }
  guard !authenticateImage else { fail("--authenticate is for one image, not --boot-set") }
  guard !driverNames.isEmpty else { fail("--boot-set needs at least one --driver") }

  var authenticatedSigner: BootSignerClass?
  if let signaturePath {
    guard let revocationsPath else { fail("--signature needs --revocations") }
    guard let authenticationTimeText, let authenticationTime = Int64(authenticationTimeText)
    else { fail("--signature needs --at as a decimal trusted Unix time") }
    guard !enrolledRootArguments.isEmpty else {
      fail("--signature needs at least one --enrolled-root")
    }
    var enrolledRoots: [BootSetEnrolledRoot] = []
    for argument in enrolledRootArguments {
      guard let parts = enrolledRootParts(argument) else {
        fail("--enrolled-root needs <class>=<der-file>")
      }
      guard let signerClass = bootSignerClass(named: parts.className) else {
        fail("unknown enrolled-root class \(parts.className)")
      }
      enrolledRoots.append(
        BootSetEnrolledRoot(certificate: readFile(parts.path), signerClass: signerClass))
    }
    let archiveSigner: BootSignerClass
    let revocationBytes = readFile(revocationsPath)
    do {
      archiveSigner = try verifyBootSetDetachedSignature(
        archive: artifact, envelope: readFile(signaturePath),
        revocations: revocationBytes, at: authenticationTime,
        enrolledRoots: enrolledRoots)
    } catch let rejection {
      fail("boot-set detached signature does not authenticate: \(rejection)")
    }
    let kernelSigner: BootSignerClass
    do {
      kernelSigner = try verifyBootKernelImageSignature(
        archive: artifact, architecture: architecture,
        revocations: revocationBytes, at: authenticationTime,
        enrolledRoots: enrolledRoots)
    } catch let rejection {
      fail("kernel image signature does not authenticate: \(rejection)")
    }
    guard kernelSigner == archiveSigner else {
      fail(
        "kernel image signer \(signerName(kernelSigner)) is not the boot-set signer \(signerName(archiveSigner))"
      )
    }
    authenticatedSigner = archiveSigner
  } else {
    guard revocationsPath == nil, authenticationTimeText == nil, enrolledRootArguments.isEmpty
    else { fail("--enrolled-root, --revocations and --at need --signature") }
  }

  let verification: BootSetVerification
  do {
    verification = try verifyBootSetArtifact(
      artifact, architecture: architecture, driverNames: driverNames,
      authenticatedSigner: authenticatedSigner)
  } catch BootSetVerificationRejection.inventory(let refusal) {
    fail("boot-set inventory refused: \(refusal)")
  } catch BootSetVerificationRejection.memberExtentUnreadable(let member) {
    fail("boot-set member extent is unreadable: \(member)")
  } catch BootSetVerificationRejection.image(let member, let rejection) {
    fail("boot-set member \(member) does not verify: \(rejection)")
  } catch BootSetVerificationRejection.debugKernelOptionsWithoutDebugImage {
    fail("boot-set configuration requests debug-only kernel options without the debug-image flag")
  }

  var lines: [String] = []
  lines.append("artifact=boot-set")
  lines.append("architecture=\(arguments[0])")
  lines.append("verification=inventory-and-native-image-proofs-valid")
  if let authenticatedSigner {
    lines.append("archive-signature=detached-tsg1-authenticated")
    lines.append("archive-signer=\(signerName(authenticatedSigner))")
    lines.append("kernel-signature=native-image-authenticated")
    lines.append("kernel-signer=\(signerName(authenticatedSigner))")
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
  imageLines("devicekit-manager", verification.deviceKitManager)
  imageLines("libtessera", verification.libTessera)
  for (index, driver) in verification.drivers.enumerated() {
    imageLines("driver.\(index)", driver)
  }
  FileHandle.standardOutput.write(Data((lines.joined(separator: "\n") + "\n").utf8))
  exit(0)
}

guard driverNames.isEmpty else { fail("--driver is for --boot-set") }
guard signaturePath == nil else { fail("--signature is for --boot-set") }
var imageEnrolledRoots: [NativeImageEnrolledRoot] = []
var imageAuthenticationTime: Int64?
var imageRevocationBytes: [UInt8]?
if authenticateImage {
  guard let revocationsPath else { fail("--authenticate needs --revocations") }
  guard let authenticationTimeText, let authenticationTime = Int64(authenticationTimeText)
  else { fail("--authenticate needs --at as a decimal trusted Unix time") }
  guard !enrolledRootArguments.isEmpty else {
    fail("--authenticate needs at least one --enrolled-root")
  }
  imageRevocationBytes = readFile(revocationsPath)
  imageAuthenticationTime = authenticationTime
  for argument in enrolledRootArguments {
    guard let parts = enrolledRootParts(argument),
      let signerClass = loaderSignerClass(named: parts.className)
    else { fail("--enrolled-root needs <class>=<der-file> with a known class") }
    imageEnrolledRoots.append(
      NativeImageEnrolledRoot(certificate: readFile(parts.path), signerClass: signerClass))
  }
} else {
  guard revocationsPath == nil, authenticationTimeText == nil, enrolledRootArguments.isEmpty
  else { fail("--enrolled-root, --revocations and --at need --authenticate or --boot-set --signature") }
}
let verification: ImageVerification
var authenticatedImageSigner: LoaderSignerClass?
if authenticateImage {
  guard let imageRevocationBytes, let imageAuthenticationTime else {
    fail("internal authentication input missing")
  }
  do {
    let authentication = try verifyNativeImageSignature(
      image: artifact, architecture: architecture, role: role,
      revocations: imageRevocationBytes, at: imageAuthenticationTime,
      enrolledRoots: imageEnrolledRoots)
    verification = authentication.artifact
    authenticatedImageSigner = authentication.signerClass
  } catch let rejection {
    fail("native image signature does not authenticate: \(rejection)")
  }
} else {
  do {
    verification = try verifyImageArtifact(artifact, architecture: architecture, role: role)
  } catch ImageVerificationRejection.notAnImage {
    fail("not an image of architecture \(arguments[0]) and this role")
  } catch ImageVerificationRejection.signatureProofInvalid {
    fail("signed structure, but the build identifier or hybrid proof does not verify")
  } catch ImageVerificationRejection.roleMismatch(let profile, let kind) {
    fail("note 7 is profile \(profile) kind \(kind), not the required role")
  }
}

func version(_ v: KernelImageVersion) -> String { "\(v.year).\(v.month).\(v.week)" }
var lines: [String] = []
lines.append("architecture=\(arguments[0])")
lines.append("signed=\(verification.signed ? "yes" : "no")")
lines.append("verification=\(verification.signed ? "signature-proof-verified" : "unsigned-artifact-valid")")
if let authenticatedImageSigner {
  lines.append("image-signature=native-image-authenticated")
  lines.append("image-signer=\(signerName(authenticatedImageSigner))")
}
lines.append("build-id=\(hex(verification.buildID))")
lines.append("entry=0x\(String(verification.entry, radix: 16))")
lines.append("segments=\(verification.loadSegments)")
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
lines.append("entitlements=\(verification.entitlementCount)")
lines.append("entitlement-bytes=\(verification.entitlementBytes.count)")
FileHandle.standardOutput.write(Data((lines.joined(separator: "\n") + "\n").utf8))
