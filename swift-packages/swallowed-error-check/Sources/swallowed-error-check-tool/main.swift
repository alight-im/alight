import Foundation
import SwiftParser
import SwiftSyntax

// `swallowed-error-check-tool <stamp> <source>...`: reports every swallowed
// error in the sources as a compiler error and exits 1, failing the build.
// When there is none it writes `stamp`, a Swift file with only a comment,
// which the target compiles so this check runs before every build of it.

let arguments = CommandLine.arguments.dropFirst()
guard let stampPath = arguments.first else {
  FileHandle.standardError.write(Data("usage: swallowed-error-check-tool <stamp> <source>...\n".utf8))
  exit(2)
}

var failed = false
for path in arguments.dropFirst() {
  let source: String
  do {
    source = try String(contentsOfFile: path, encoding: .utf8)
  } catch {
    FileHandle.standardError.write(Data("\(path): error: could not read the file: \(error)\n".utf8))
    failed = true
    continue
  }
  let tree = Parser.parse(source: source)
  let finder = SwallowedErrorFinder(converter: SourceLocationConverter(fileName: path, tree: tree))
  finder.walk(tree)
  for finding in finder.findings {
    FileHandle.standardError.write(Data("\(path):\(finding.line):\(finding.column): error: \(finding.message)\n".utf8))
    failed = true
  }
}
if failed { exit(1) }

do {
  try "// Checked by swallowed-error-check-tool: no swallowed errors.\n".write(
    toFile: stampPath, atomically: true, encoding: .utf8)
} catch {
  FileHandle.standardError.write(Data("\(stampPath): error: could not write the stamp: \(error)\n".utf8))
  exit(1)
}
