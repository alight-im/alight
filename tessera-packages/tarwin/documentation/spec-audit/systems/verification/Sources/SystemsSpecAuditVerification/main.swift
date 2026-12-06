import Foundation

var verifier = SystemsSpecAuditVerifier()
let exitCode = verifier.run(arguments: CommandLine.arguments)
exit(Int32(exitCode))
