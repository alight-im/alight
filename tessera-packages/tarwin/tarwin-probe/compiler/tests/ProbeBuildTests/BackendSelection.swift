import Foundation
import ProbeBuild
import Testing

/// Backend selection is part of the exact-module evidence chain: the clang
/// beside the selected Swift toolchain is preferred because it is the backend
/// most likely to understand that toolchain's emitted LLVM IR. The files are
/// empty executables because resolution, not compilation, is the behavior
/// under test.
@Test func llvmBackendCompilerPrefersTheSelectedSwiftCompilersSibling() throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("probe-backend-selection-\(UUID().uuidString)")
  let toolchain = root.appendingPathComponent("toolchain/bin")
  let linkFolder = root.appendingPathComponent("links")
  try FileManager.default.createDirectory(at: toolchain, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: linkFolder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let swiftc = toolchain.appendingPathComponent("swiftc")
  let clang = toolchain.appendingPathComponent("clang")
  try Data().write(to: swiftc)
  try Data().write(to: clang)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swiftc.path)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: clang.path)
  let link = linkFolder.appendingPathComponent("swiftc")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: swiftc)

  #expect(probeLLVMBackendCompiler(matchingSwiftc: link.path) == clang.path)
}
