import Foundation
import TarwinDocumentationIndexVerificationCore

var verifier = TarwinDocumentationIndexVerifier()
let exitCode = verifier.run(arguments: CommandLine.arguments)
exit(Int32(exitCode))
