import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct KwiftLogMacrosPlugin: CompilerPlugin {
  let providingMacros: [any Macro.Type] = [LogMacro.self]
}
