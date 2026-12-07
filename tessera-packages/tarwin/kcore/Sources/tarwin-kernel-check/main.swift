// The Tarwin section 8.1 kernel profile check, run by a kernel build.
//
//   tarwin-kernel-check --module <Name> --sil <file> [--module … --sil …]
//                       [--annotations <file>]… [--source <file.swift>]…
//                       [--emit-activations <file>] [--emit-context-debt <file>]
//
// An annotation file states what no Swift attribute can, one fact a line:
// `anycontext <symbol>` for a C or assembly routine that never blocks,
// `entry <symbol>` for a C name under which the entry assembly gives control
// to Swift where nothing may block, `fpsave <symbol>` and
// `fprestore <symbol>` for the assembly routines that perform the
// section 12.10 floating-point bracket's lazy save and restore of the
// current user state.
//
// `--sil` files are `swiftc -emit-silgen -Xllvm -sil-print-debuginfo`
// output of the kernel's modules; `--source` files are checked for
// `TARWIN-K0003`. Exit status 0 when the profile holds, 1 with one
// diagnostic per line on standard error when it does not, 2 on bad usage.

import Foundation
import KernelProfileCheck

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-kernel-check: \(message)\n".utf8))
  exit(2)
}

func read(_ path: String) -> String {
  guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
  return String(decoding: data, as: UTF8.self)
}

var modules: [String] = []
var silPaths: [String] = []
var sourcePaths: [String] = []
var annotations = ContextAnnotations()
var activationsPath: String?
var contextDebtPath: String?

var arguments = CommandLine.arguments.dropFirst()
while let option = arguments.popFirst() {
  guard let value = arguments.popFirst() else { fail("\(option) needs a value") }
  switch option {
  case "--module": modules.append(value)
  case "--sil": silPaths.append(value)
  case "--source": sourcePaths.append(value)
  case "--emit-activations": activationsPath = value
  case "--emit-context-debt": contextDebtPath = value
  case "--annotations":
    guard let parsed = ContextAnnotations(text: read(value)) else {
      fail("\(value): malformed annotation")
    }
    annotations.formUnion(parsed)
  default: fail("unknown option \(option)")
  }
}
if silPaths.isEmpty && sourcePaths.isEmpty { fail("nothing to check") }
if !silPaths.isEmpty && modules.isEmpty { fail("--sil needs the --module names it holds") }

var diagnostics: [KernelDiagnostic] = []
for path in sourcePaths {
  diagnostics += UnsafeInvariantChecker.diagnostics(source: read(path), file: path)
}

var program = SILProgram()
for path in silPaths { program.add(sil: read(path)) }

// Source lines, read once per file, to tell a written `init` from a
// synthesized one.
final class SourceCache {
  var files: [String: [Substring]] = [:]
  func text(_ position: SourcePosition) -> String? {
    if files[position.file] == nil {
      guard let data = FileManager.default.contents(atPath: position.file) else { return nil }
      files[position.file] = String(decoding: data, as: UTF8.self)
        .split(separator: "\n", omittingEmptySubsequences: false)
    }
    guard let lines = files[position.file], position.line <= lines.count else { return nil }
    let line = lines[position.line - 1].utf8
    guard position.column >= 1, position.column <= line.count + 1 else { return nil }
    return String(line.dropFirst(position.column - 1)) ?? nil
  }
}
let cache = SourceCache()

var checker = KernelContextChecker(
  program: program, modules: modules, annotations: annotations, source: cache.text)
diagnostics += checker.contextDiagnostics()
diagnostics += checker.floatingPointDiagnostics()
diagnostics += checker.recursionDiagnostics()

if let activationsPath {
  // The stated bounds in the stack-depth annotation form
  // (`activations <symbol> <count>`).
  let text = checker.recursionBounds().map { "activations \($0.symbol) \($0.activations)\n" }
    .joined()
  guard FileManager.default.createFile(atPath: activationsPath, contents: Data(text.utf8)) else {
    fail("cannot write \(activationsPath)")
  }
}

if let contextDebtPath {
  // The asserted-context evidence-debt inventory, one row per trusted symbol
  // (`asserted <symbol> semantics` or `asserted <symbol> annotation`). The
  // composition diffs or audits this file when it justifies its escape
  // hatches; rows it cannot justify are evidence debt to remove, not
  // diagnostics the check itself can refuse.
  let text = checker.contextDebt().map { "asserted \($0.symbol) \($0.assertedBy)\n" }
    .joined()
  guard FileManager.default.createFile(atPath: contextDebtPath, contents: Data(text.utf8)) else {
    fail("cannot write \(contextDebtPath)")
  }
}

if diagnostics.isEmpty { exit(0) }
FileHandle.standardError.write(
  Data((diagnostics.map(\.rendered).joined(separator: "\n") + "\n").utf8))
exit(1)
