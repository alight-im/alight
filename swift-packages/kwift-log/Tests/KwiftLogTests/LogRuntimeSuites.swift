import Testing

/// Every suite reconfigures the process-wide `LogRuntime`, so they nest under
/// this parent and run one at a time: `.serialized` on a suite also
/// serializes the suites inside it, where separate serialized suites would
/// still run alongside each other and see each other's events.
@Suite(.serialized)
enum LogRuntimeSuites {}
