import Foundation
import TarwinImageVerify

// tarwin-image-verify <aarch64|x64|rv64> [--role <kernel|app-executable|app-framework|app-plugin|system-executable|system-framework|system-plugin|driver>]
//     [--authenticate --enrolled-root <class>=<der>... --revocations <trv1> --at <unix-time>]
//     [--finalization-evidence <tvisa-blake3-256>:<finalizer-build-blake3-256>] <image>
// tarwin-image-verify <aarch64|x64|rv64> --boot-set --driver <path> [--driver <path>...]
//     [--signature <tsg1> --enrolled-root <class>=<der>... --revocations <trv1> --at <unix-time>] <archive>
//
// Process entry only. TarwinImageVerify owns argument validation, file input,
// artifact and trust authentication, and the stable report so those behaviors
// are directly testable with release fixtures.

do {
  let report = try runTarwinImageVerify(arguments: Array(CommandLine.arguments.dropFirst()))
  FileHandle.standardOutput.write(Data(report.utf8))
} catch let failure {
  FileHandle.standardError.write(Data("tarwin-image-verify: \(failure.message)\n".utf8))
  exit(1)
}
