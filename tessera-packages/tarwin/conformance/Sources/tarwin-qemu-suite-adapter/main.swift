import Foundation
import QemuSuiteAdapter

exit(runQemuSuiteAdapter(Array(CommandLine.arguments.dropFirst())))
