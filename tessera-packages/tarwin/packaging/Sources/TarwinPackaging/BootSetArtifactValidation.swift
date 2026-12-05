import TarwinImage
import TarwinImageLink
import TarwinUpdateAuthority

// Boot-set artifact validation for release packaging. tarboot's archive
// authentication proves inventory digests, configuration and signatures; the
// release gate additionally proves the native-image artifact contract of the
// kernel, early executables, LibTessera and every policy-selected driver with
// the independent image verification used by the image toolchain. This is
// deliberately run only after archive authentication: packaging never
// interprets native-image structure as a substitute for boot authority.

/// Why a boot set's native-image artifact contract cannot be established.
/// The detail is reporting text rather than a separately meaningful code:
/// packaging errors map it into the public error of the operation being run.
struct BootSetArtifactValidationFailure: Error, Equatable {
  var detail: String
}

/// Infer the kernel image architecture from the ELF header of the
/// authenticated archive's kernel member. Nil means there is no readable
/// kernel member whose ELF machine is one of Tarwin's three kernel targets.
func bootSetArtifactArchitecture(_ archive: [UInt8]) -> KernelImageArchitecture? {
  archive.withUnsafeBytes { raw in
    guard let kernel = kernelImage(ofBootSet: raw), kernel.size >= 20 else { return nil }
    let machine = UInt16(raw[kernel.offset + 18]) | UInt16(raw[kernel.offset + 19]) << 8
    return KernelImageArchitecture(machine: machine)
  }
}

/// Verify one authenticated boot-set archive's complete native-image
/// artifact contract and answer its kernel architecture. `driverNames` is
/// the installation policy in load order, exactly as tarboot requires.
func checkBootSetArtifact(
  _ archive: [UInt8], driverNames: [String], label: String
) -> Result<KernelImageArchitecture, BootSetArtifactValidationFailure> {
  let hasKernel = archive.withUnsafeBytes { kernelImage(ofBootSet: $0) != nil }
  guard hasKernel else {
    return .failure(.init(detail: "\(label): kernel member is unreadable"))
  }
  guard let architecture = bootSetArtifactArchitecture(archive) else {
    return .failure(.init(detail: "\(label): kernel architecture is unknown"))
  }
  do {
    _ = try verifyBootSetArtifact(
      archive, architecture: architecture, driverNames: driverNames)
    return .success(architecture)
  } catch {
    return .failure(.init(detail: "\(label): \(error)"))
  }
}
