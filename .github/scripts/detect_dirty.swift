import Foundation

// Detect which Swift packages are dirty for the monorepo CI.
//
// Walks the tree for Package.swift roots, reads each manifest's local
// `.package(path:)` dependencies into a graph, maps the push's changed files
// to package roots, and closes over dependents: a package is dirty when its
// own files changed or a package it (transitively) depends on changed.
//
// Emits GitHub Actions outputs (JSON matrices) on $GITHUB_OUTPUT:
//
//   macos           [{name, path, slug, tests}]         jobs on xcode-27
//   ios             [{name, path, slug, tests}]         iOS simulator jobs
//   linux           [{name, path, slug, tests, runner, arch}]
//   binaries-macos  [{name, path, slug, product}]       release binaries
//   binaries-linux  [{name, path, slug, product, runner, arch}]
//
// `--release-info` instead emits the release matrices as `macos` and `linux`,
// the exact artifact names as `artifacts`, and the validation filters plus
// package-local dependency export paths as the line-separated multiline
// outputs `validations` and `release_paths`.
//
// Usage:
//   swift detect_dirty.swift --before <sha> --after <sha>   diff two commits
//   swift detect_dirty.swift --changed-files <file>         take a file list
//   swift detect_dirty.swift --release-info <package-path>  release matrix
//
// With no usable base (first push, deleted branch, unfetchable history) every
// covered package is dirty — the safe side of "careful".

let macos: Set<String> = ["macos"]
let macosLinux: Set<String> = ["macos", "linux"]
let all: Set<String> = ["macos", "ios", "linux"]

// Directory segments that keep a package out of the build matrices. Vendored
// trees (ThirdParty, third-party) stay graph nodes — changes under them dirty
// dependents — but never get jobs of their own. Packages under a Tests/ or
// Apps/ directory are fixtures and samples; their change dirties the package
// they live in instead.
let excludedSegments: Set<String> = [".build", "checkouts", "ThirdParty",
                                     "third-party", "xtool", ".xtool-tmp"]
let fixtureSegments: Set<String> = ["Tests", "Apps", "Fixtures"]

let linuxInfra: Set<String> = [
    "infrastructure/cairn-swift",
    "infrastructure/meshscale",
]

// Packages whose executable products are worth keeping as binaries: built
// release-mode on every push that dirties them (Actions artifacts from the
// `binaries-*` jobs), and buildable by release.yml for a tagged release.
// `macos` products build on xcode-27; `linux` products in the Swift container.
// This script is published with the open-source mirror, so it names only
// packages that mirror carries; projects mirrored separately keep their own
// release metadata out of this table.
let releaseProducts: [String: [String: [String]]] = [
    "apps/kcode/CLI": ["macos": ["kcode"]],
    "infrastructure/cairn-swift": [
        "macos": ["cairnd", "cairn", "cairn-bench", "CairnFileSystem"],
        "linux": ["cairn", "cairnd", "cairn-bench"],
    ],
    "infrastructure/meshscale": [
        "macos": ["meshscaled", "meshscale", "meshscale-management",
                  "meshscale-signal", "meshscale-relay"],
        "linux": ["meshscaled", "meshscale", "meshscale-management",
                  "meshscale-signal", "meshscale-relay"],
    ],
    "tessera-packages/tarwin/tarwin-image": [
        "macos": [
            "tarwin-image-link", "tarwin-image-sign", "tarwin-image-bootsign",
            "tarwin-image-compose", "tarwin-image-stage", "tarwin-image-verify",
        ],
        "linux": [
            "tarwin-image-link", "tarwin-image-sign", "tarwin-image-bootsign",
            "tarwin-image-compose", "tarwin-image-stage", "tarwin-image-verify",
        ],
    ],
    "tessera-packages/tarwin/packaging": [
        "macos": ["tarwin-package-check", "tarwin-package-pack"],
        "linux": ["tarwin-package-check", "tarwin-package-pack"],
    ],
]

// Executable products that are deliberately not release artifacts. The
// release planner requires every executable product a registered package
// declares to be either in releaseProducts or here, so adding a host tool to
// a package cannot silently omit it from the release contract; the omission
// must be an explicit classification instead. Benchmarks and other internal
// development executables belong here rather than in publication matrices.
let releaseProductExclusions: [String: [String]] = [
    "infrastructure/cairn-swift": ["cairn-server-bench"],
]

// The package word a release tag must start with. This cannot be derived
// from the path basename: kcode lives below apps/kcode/CLI while Tarwin's
// packaging tools are released as `packaging`, and several package names
// themselves contain hyphens. Making the association explicit keeps one
// registered package's binaries from being published under another package's
// tag merely because both names satisfy the version-tag grammar.
let releaseTagPrefixes: [String: String] = [
    "apps/kcode/CLI": "kcode",
    "infrastructure/cairn-swift": "cairn",
    "infrastructure/meshscale": "meshscale",
    "tessera-packages/tarwin/tarwin-image": "tarwin-image",
    "tessera-packages/tarwin/packaging": "packaging",
]

// Test-suite filters release.yml runs before building a package for
// publication. A filter names either a whole test target or one suite type;
// release-info verifies that promise against the checkout before any build
// starts. Tarwin releases publish image and train-package tooling whose
// behavioral contracts are the release artifact's contract, so publication
// does not start until those suites pass at the tagged commit.
let releaseValidationFilters: [String: [String]] = [
    "tessera-packages/tarwin/tarwin-image": [
        "TarwinImageTests", "TarwinImageLinkTests",
    ],
    // Packaging validates through its whole test target rather than a list
    // of suite types: publication, recovery-media, archive and metadata
    // behavior plus the large-object throughput benchmark are all part of
    // the release contract, and a newly added suite must become release
    // evidence without a second registration that can be forgotten.
    "tessera-packages/tarwin/packaging": ["TarwinPackagingTests"],
]

// Unsafe flags are not inherently external input, but only the flags vetted
// here are known not to inject a search path, library, linker object or other
// host-dependent input. `-enable-builtin-module` exposes the compiler's own
// builtin module to Tarwin's kernel-oriented sources; `-O` is KwiftDB's
// deterministic optimisation override in debug validation builds. Anything
// else must be vetted here before a release closure may use it.
let inputFreeUnsafeBuildFlags: Set<String> = ["-enable-builtin-module", "-O"]

let linuxRunners: [[String: String]] = [
    ["runner": "ubuntu-24.04", "arch": "x86_64"],
    ["runner": "ubuntu-24.04-arm", "arch": "aarch64"],
]

let pruneDirs: Set<String> = [".git", ".build", "checkouts", "node_modules",
                              "DerivedData", "xtool", ".xtool-tmp",
                              "xcuserdata"]

func groups(_ pattern: String, in text: String) -> [String] {
    guard let expression = try? NSRegularExpression(pattern: pattern) else {
        return []
    }
    let range = NSRange(text.startIndex..., in: text)
    return expression.matches(in: text, range: range).compactMap { match in
        let group = match.numberOfRanges > 1 ? 1 : 0
        return Range(match.range(at: group), in: text)
            .map { String(text[$0]) }
    }
}

func findPackages(root: String) -> [String] {
    var packages: [String] = []
    guard let enumerator = FileManager.default.enumerator(atPath: root) else {
        return []
    }
    while let item = enumerator.nextObject() as? String {
        let last = (item as NSString).lastPathComponent
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: (root as NSString)
            .appendingPathComponent(item), isDirectory: &isDirectory)
        if isDirectory.boolValue {
            if pruneDirs.contains(last) || last.hasSuffix(".xcodeproj") {
                enumerator.skipDescendants()
            }
        } else if last == "Package.swift" {
            packages.append((item as NSString).deletingLastPathComponent)
        }
    }
    return packages.sorted()
}

func coveredPlatforms(_ path: String) -> Set<String>? {
    let parts = path.split(separator: "/").map(String.init)
    if parts.contains(where: { excludedSegments.contains($0) }) { return nil }
    if parts.dropFirst().contains(where: { fixtureSegments.contains($0) }) {
        return nil
    }
    switch parts[0] {
    case "kios": return macos
    case "swift-packages": return all
    case "apps": return macos
    case "infrastructure": return linuxInfra.contains(path) ? macosLinux : macos
    case "languages": return macosLinux
    case "tessera-packages":
        // Tarwin's release tooling publishes Linux host tools, so its tests
        // run there too rather than letting the release matrix be the first
        // Linux build.
        return [
            "tessera-packages/tarwin/tarwin-image",
            "tessera-packages/tarwin/packaging",
        ].contains(path) ? macosLinux : macos
    default: return nil
    }
}

func ownerPackage(_ filePath: String, _ packageDirs: [String]) -> String? {
    var best: String? = nil
    for package in packageDirs {
        if filePath == package || filePath.hasPrefix(package + "/") {
            if best == nil || package.count > best!.count { best = package }
        }
    }
    return best
}

// The covered package a changed file belongs to. Files under an uncovered
// nested package (a fixture, a vendored tree) belong to the nearest covered
// package above them; files outside every package belong to nothing.
func coveredOwner(_ filePath: String, _ packageDirs: [String],
                  _ platforms: [String: Set<String>]) -> String? {
    var candidate: String? = filePath
    while let path = candidate {
        guard let package = ownerPackage(path, packageDirs) else { return nil }
        if platforms[package] != nil { return package }
        candidate = (package as NSString).deletingLastPathComponent
        if candidate!.isEmpty { return nil }
    }
    return nil
}

func dependentsClosure(_ changed: Set<String>,
                       _ deps: [String: Set<String>]) -> Set<String> {
    var dirty = changed
    var queue = Array(changed)
    while let dep = queue.popLast() {
        for (package, packageDeps) in deps
        where packageDeps.contains(dep) && !dirty.contains(package) {
            dirty.insert(package)
            queue.append(package)
        }
    }
    return dirty
}

func resolvePath(_ package: String, _ relative: String) -> String {
    // Never reinterpret an absolute manifest path as one below the package:
    // split(separator:) drops the leading empty component of `/…`, and a
    // Windows drive or UNC path is absolute even when the release planner is
    // running on a POSIX host. Keeping the input visibly absolute makes the
    // caller's checkout/package containment check refuse it.
    let characters = Array(relative)
    let windowsDriveAbsolute = characters.count >= 3 &&
        characters[0].isLetter && characters[1] == ":" &&
        (characters[2] == "/" || characters[2] == "\\")
    if relative.hasPrefix("/") || relative.hasPrefix("\\") || windowsDriveAbsolute {
        return relative
    }
    var parts: [String] = []
    for component in (package + "/" + relative).split(separator: "/") {
        switch component {
        case ".": break
        case "..":
            if parts.isEmpty || parts.last == ".." {
                // Keep an escape above the checkout root visible as one.
                // Dropping it would reinterpret the dependency as a different
                // root-relative package and could mirror-check or export the
                // wrong tree.
                parts.append("..")
            } else {
                parts.removeLast()
            }
        default: parts.append(String(component))
        }
    }
    return parts.joined(separator: "/")
}

func slug(_ path: String) -> String {
    path.replacingOccurrences(of: "/", with: "-")
}

func changedFilesGit(before: String, after: String) throws -> [String] {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "diff", "--name-only",
                         "--diff-filter=ACMRD", before, after]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "git", code: Int(process.terminationStatus))
    }
    return String(decoding: data, as: UTF8.self)
        .split(separator: "\n").map(String.init)
}

func appendGitHubOutput(_ text: String) {
    guard let output = ProcessInfo.processInfo.environment["GITHUB_OUTPUT"]
    else { return }
    if !FileManager.default.fileExists(atPath: output),
       !FileManager.default.createFile(atPath: output, contents: nil) {
        fatalError("cannot create GitHub output file \(output)")
    }
    guard let handle = FileHandle(forWritingAtPath: output) else {
        fatalError("cannot open GitHub output file \(output)")
    }
    handle.seekToEndOfFile()
    handle.write(Data(text.utf8))
    handle.closeFile()
}

func emit(_ name: String, _ value: Any) {
    let text: String
    if let data = try? JSONSerialization.data(
        withJSONObject: value, options: [.withoutEscapingSlashes]),
       let encoded = String(data: data, encoding: .utf8) {
        text = encoded
    } else {
        text = "\(value)"
    }
    appendGitHubOutput("\(name)=\(text)\n")
    print("\(name)=\(text)")
}

// Emits one shell-readable value per line through GitHub's multiline output
// form. The validation jobs consume this without jq, which the Swift release
// container does not guarantee.
func emitLines(_ name: String, _ values: [String]) {
    let marker = "TARWIN_RELEASE_OUTPUT_END"
    for value in values where value.contains("\n") || value == marker {
        fatalError("multiline output \(name) cannot carry \(value)")
    }
    var output = "\(name)<<\(marker)\n"
    if !values.isEmpty {
        output += values.joined(separator: "\n") + "\n"
    }
    output += marker + "\n"
    appendGitHubOutput(output)
    print("\(name)=\(values.joined(separator: " "))")
}

// Extract the parenthesised body of each call to one manifest API. Manifests
// nest arrays and product references inside those calls, so a regex that
// stops at the first closing parenthesis cannot reliably find a target's
// custom path or a dependency's location. String contents do not count toward
// the nesting: interpolation in a manifest string is data to this static
// scan, not a checkout path.
func callBlocks(named needle: String, in manifest: String) -> [String] {
    var blocks: [String] = []
    var searchStart = manifest.startIndex
    while let needleRange = manifest.range(
        of: needle, range: searchStart..<manifest.endIndex) {
        var index = needleRange.upperBound
        while index < manifest.endIndex && manifest[index].isWhitespace {
            index = manifest.index(after: index)
        }
        guard index < manifest.endIndex && manifest[index] == "(" else {
            searchStart = needleRange.upperBound
            continue
        }
        let blockStart = index
        var depth = 0
        var inString = false
        var escaped = false
        var blockEnd: String.Index?
        while index < manifest.endIndex {
            let character = manifest[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth == 0 {
                    blockEnd = index
                    break
                }
            }
            index = manifest.index(after: index)
        }
        guard let end = blockEnd else { break }
        blocks.append(String(manifest[blockStart...end]))
        searchStart = manifest.index(after: end)
    }
    return blocks
}

// Extract a path argument only when the argument is exactly one ordinary
// string literal. A regex that accepts the first literal without checking
// where it ends mistakes `path: "mirrored" + "/../private"` for the static
// mirrored prefix even though SwiftPM evaluates the concatenated path when
// it runs the manifest. The closing comma or parenthesis is part of the
// match, so every computed expression falls back to the caller's dynamic-
// path refusal instead of being partially interpreted.
func staticPathArgument(in block: String) -> String? {
    groups("path\\s*:\\s*\"([^\"]+)\"\\s*[,)]", in: block).first
}

func testTargetBlocks(in manifest: String) -> [String] {
    callBlocks(named: ".testTarget", in: manifest)
}

func packageDependencyBlocks(in manifest: String) -> [String] {
    callBlocks(named: ".package", in: manifest)
}

// The test identifiers a release-validation filter may name: whole test
// targets plus the suite types declared inside their source directories.
// Validation filters deliberately do not name individual methods: a release
// must run a complete suite rather than one convenient case from it.
func releaseTestIdentifiers(package: String, checkoutRoot: String,
                            manifest: String) -> Set<String> {
    var identifiers: Set<String> = []
    for block in testTargetBlocks(in: manifest) {
        guard let target = groups("name:\\s*\"([^\"]+)\"", in: block).first
        else { continue }
        identifiers.insert(target)
        let explicitPath = groups("path:\\s*\"([^\"]+)\"", in: block).first
        let testPath = resolvePath(package, explicitPath ?? "Tests/\(target)")
        let absolutePath = (checkoutRoot as NSString)
            .appendingPathComponent(testPath)
        guard let enumerator = FileManager.default.enumerator(atPath: absolutePath)
        else { continue }
        while let item = enumerator.nextObject() as? String {
            guard item.hasSuffix(".swift") else { continue }
            let filePath = (absolutePath as NSString).appendingPathComponent(item)
            guard let source = try? String(contentsOfFile: filePath,
                                           encoding: .utf8) else { continue }
            identifiers.formUnion(groups(
                "(?:class|struct|enum)\\s+([A-Za-z_][A-Za-z0-9_]*)",
                in: source))
        }
    }
    return identifiers
}

// --- main -------------------------------------------------------------------

var arguments = ProcessInfo.processInfo.arguments
arguments.removeFirst()
func option(_ flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count
    else { return nil }
    return arguments[index + 1]
}
let before = option("--before")
let after = option("--after")
let changedFilesPath = option("--changed-files")
let releaseInfoPath = option("--release-info")

let root = FileManager.default.currentDirectoryPath
let packageDirs = findPackages(root: root).filter { !$0.isEmpty }
let known = Set(packageDirs)

var manifests: [String: String] = [:]
var names: [String: String] = [:]
for package in packageDirs {
    let manifestPath = (root as NSString)
        .appendingPathComponent("\(package)/Package.swift")
    guard let manifest = try? String(contentsOfFile: manifestPath,
                                     encoding: .utf8) else { continue }
    manifests[package] = manifest
    names[package] = groups("Package\\s*\\(\\s*name:\\s*\"([^\"]+)\"",
                            in: manifest).first
        ?? (package as NSString).lastPathComponent
}

var deps: [String: Set<String>] = [:]
var unresolvedDeps: [String: Set<String>] = [:]
var nonExportableDeps: [String: Set<String>] = [:]
for (package, manifest) in manifests {
    var packageDeps: Set<String> = []
    var missing: Set<String> = []
    var nonExportable: Set<String> = []
    for block in packageDependencyBlocks(in: manifest) {
        let declaresLocalPath = !groups("path\\s*:", in: block).isEmpty
        if declaresLocalPath {
            if let relative = staticPathArgument(in: block) {
                if relative.contains("\\") {
                    nonExportable.insert(
                        "dynamic local dependency path \(relative)")
                } else {
                    let resolved = resolvePath(package, relative)
                    if known.contains(resolved) {
                        packageDeps.insert(resolved)
                    } else {
                        missing.insert(resolved)
                    }
                }
            } else {
                // SwiftPM evaluates computed manifest paths when it runs the
                // manifest, so they are not statically knowable checkout
                // paths a release export can prove or mirror-check.
                nonExportable.insert("a dynamic local dependency path")
            }
        } else {
            let identity = groups("(?:url|id)\\s*:\\s*\"([^\"]+)\"", in: block).first
                ?? "an external dependency with no literal identity"
            nonExportable.insert(identity)
        }
    }
    // Package dependencies are not the only manifest inputs whose bytes can
    // come from outside the tagged export. A remote binary target is fetched
    // when the build runs; a computed or package-escaping binary path cannot
    // be exported or mirror-checked statically. A literal binary-target path
    // inside its own package is already part of that package's exported tree.
    for block in callBlocks(named: ".binaryTarget", in: manifest) {
        if let url = groups("url\\s*:\\s*\"([^\"]+)\"", in: block).first {
            nonExportable.insert("remote binary target \(url)")
        } else if !groups("path\\s*:", in: block).isEmpty {
            if let relative = staticPathArgument(in: block),
               !relative.contains("\\") {
                let resolved = resolvePath(package, relative)
                if relative.hasPrefix("/") ||
                    (resolved != package && !resolved.hasPrefix(package + "/")) {
                    nonExportable.insert(
                        "binary target path \(relative) outside its package")
                }
            } else {
                nonExportable.insert("a dynamic binary target path")
            }
        } else {
            nonExportable.insert("a binary target without a static local path")
        }
    }
    // System-library targets and pkg-config entries resolve against the build
    // host rather than the tagged commit, while unsafe flags can inject search
    // paths or linker inputs the static export cannot enumerate. A release
    // closure must be source-contained and statically inspectable, so these
    // inputs fail planning before any builder starts.
    if !callBlocks(named: ".systemLibrary", in: manifest).isEmpty ||
        !groups("pkgConfig\\s*:", in: manifest).isEmpty {
        nonExportable.insert("a system-library or pkg-config build input")
    }
    // Unsafe flags need the explicit input-free vetting above: every other
    // flag can inject a search path, library, linker object or toolchain
    // detail the tagged export does not carry.
    for block in callBlocks(named: ".unsafeFlags", in: manifest) {
        let flags = groups("\"([^\"]*)\"", in: block)
        if flags.isEmpty ||
            flags.contains(where: { !inputFreeUnsafeBuildFlags.contains($0) }) {
            nonExportable.insert("unvetted unsafe build flags")
        }
    }
    deps[package] = packageDeps
    unresolvedDeps[package] = missing
    nonExportableDeps[package] = nonExportable
}

if let releaseInfo = releaseInfoPath {
    func releaseError(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
    guard let products = releaseProducts[releaseInfo] else {
        releaseError(
            "\(releaseInfo) has no release products (not in releaseProducts)")
    }
    let manifestPath = (root as NSString)
        .appendingPathComponent("\(releaseInfo)/Package.swift")
    guard FileManager.default.fileExists(atPath: manifestPath) else {
        releaseError("\(releaseInfo) has no Package.swift in this checkout")
    }
    // The workflow runs on the public mirror. Even with a checkout missing
    // an unmirrored package (caught above), keep the boundary explicit so a
    // mirrored-path mistake cannot turn release automation into a way to
    // publish a private package's binaries.
    let allowListPath = (root as NSString)
        .appendingPathComponent("GITHUB_MIRROR_ALLOW_LIST.txt")
    guard let allowList = try? String(contentsOfFile: allowListPath,
                                      encoding: .utf8) else {
        releaseError("GITHUB_MIRROR_ALLOW_LIST.txt is missing from this checkout")
    }
    func mirrorPublishes(_ path: String) -> Bool {
        for rawLine in allowList.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let entry = line.split(separator: " ").first.map(String.init)
            else { continue }
            if path == entry || path.hasPrefix(entry + "/") {
                return true
            }
        }
        return false
    }
    if !mirrorPublishes(releaseInfo) {
        releaseError("\(releaseInfo) is not published to the GitHub mirror")
    }
    // A release is only as publishable as its local dependency closure. The
    // mirror omits private packages, so a missing path dependency must fail
    // the plan here rather than after a release matrix has started.
    var dependencyQueue = [releaseInfo]
    var dependenciesSeen: Set<String> = []
    var missingReleaseDeps: Set<String> = []
    var nonExportableReleaseDeps: Set<String> = []
    while let package = dependencyQueue.popLast() {
        for dependency in deps[package] ?? [] {
            if dependenciesSeen.insert(dependency).inserted {
                dependencyQueue.append(dependency)
            }
        }
        missingReleaseDeps.formUnion(unresolvedDeps[package] ?? [])
        for dependency in nonExportableDeps[package] ?? [] {
            nonExportableReleaseDeps.insert("\(package) depends on \(dependency)")
        }
    }
    if !missingReleaseDeps.isEmpty {
        releaseError("\(releaseInfo) has local dependencies missing from " +
            "this checkout: " + missingReleaseDeps.sorted().joined(separator: ", "))
    }
    // A release must be reproducible from the tagged commit alone. Remote
    // package dependencies and binary targets fetch bytes outside that commit
    // at build time; computed local paths cannot be statically exported or
    // checked against the mirror boundary; system-library/pkg-config inputs
    // resolve against the build host; and unsafe flags can name inputs the
    // static export cannot enumerate. Any one would make the artifact depend
    // on state the release does not carry, so planning fails before any
    // builder starts.
    if !nonExportableReleaseDeps.isEmpty {
        releaseError("\(releaseInfo) has build inputs outside the " +
            "exported tagged commit: " +
            nonExportableReleaseDeps.sorted().joined(separator: ", "))
    }
    // Checking only the release package against the mirror allow list is not
    // enough in a private checkout: every package its products compile in is
    // part of the published artifact, so an unmirrored path dependency must
    // refuse the release rather than carry private code into a public binary.
    // In the public mirror such a dependency is usually absent and fails
    // above; this check closes the same boundary when the private monorepo
    // can resolve it.
    let exportClosure = dependenciesSeen.union([releaseInfo]).sorted()
    let unmirroredReleaseDeps = exportClosure.filter {
        $0 != releaseInfo && !mirrorPublishes($0)
    }
    if !unmirroredReleaseDeps.isEmpty {
        releaseError("\(releaseInfo) has local dependencies not published " +
            "to the GitHub mirror: " +
            unmirroredReleaseDeps.joined(separator: ", "))
    }
    // A release tag is `<package-word>-<numeric version>`, e.g.
    // `meshscale-26.11.4`, and the package word is the exact one registered
    // for this package rather than any prefix that satisfies the grammar.
    // Refusing a malformed or wrong-package tag here — before any builder
    // starts — keeps a typo or a mismatched dispatch from burning the whole
    // matrix only to publish one package's binaries under another's release.
    if let tag = option("--tag") {
        guard let prefix = releaseTagPrefixes[releaseInfo] else {
            releaseError(
                "\(releaseInfo) has no release tag prefix (not in releaseTagPrefixes)")
        }
        let shape = "^" + NSRegularExpression.escapedPattern(for: prefix) +
            "-[0-9]+\\.[0-9]+(\\.[0-9]+)?(-[A-Za-z0-9.]+)?$"
        let range = NSRange(tag.startIndex..., in: tag)
        let matches = (try? NSRegularExpression(pattern: shape))?
            .firstMatch(in: tag, range: range) != nil
        if !matches {
            releaseError(
                "tag '\(tag)' is not \(prefix)-<major>.<minor>[.patch]")
        }
    }
    // Release products are a hand-maintained allowlist. Check each one
    // against the package manifest before any builder starts: a renamed or
    // removed executable must fail the plan, not the last matrix job. Names
    // become matrix values, artifact names, paths and shell-visible upload
    // arguments, so the registry also refuses anything outside the portable
    // alphanumeric/dash/underscore contract check_release_artifacts.sh relies
    // on rather than letting punctuation become path or option syntax later.
    func portableProductName(_ product: String) -> Bool {
        !product.isEmpty && product.allSatisfy { character in
            character.isASCII &&
                (character.isLetter || character.isNumber ||
                 character == "-" || character == "_")
        }
    }
    let declaredExecutables = Set(groups(
        "\\.executable\\s*\\(\\s*name:\\s*\"([^\"]+)\"",
        in: manifests[releaseInfo] ?? ""))
    var classifiedProducts: Set<String> = []
    for platform in products.keys.sorted() {
        var platformProducts: Set<String> = []
        for product in products[platform] ?? [] {
            if !portableProductName(product) {
                releaseError(
                    "\(releaseInfo) release product '\(product)' is not a portable artifact name")
            }
            if !platformProducts.insert(product).inserted {
                releaseError(
                    "\(releaseInfo) registers release product '\(product)' twice for \(platform)")
            }
            if !declaredExecutables.contains(product) {
                releaseError(
                    "\(releaseInfo) does not declare executable product '\(product)'")
            }
            classifiedProducts.insert(product)
        }
    }
    // Classification must be total in both directions. A newly declared
    // executable cannot drift out of the release contract unnoticed, while a
    // stale or contradictory exclusion cannot hide that drift after the tool
    // is renamed or registered.
    let excludedProducts = Set(releaseProductExclusions[releaseInfo] ?? [])
    for product in excludedProducts {
        if !portableProductName(product) {
            releaseError(
                "\(releaseInfo) excluded product '\(product)' is not a portable artifact name")
        }
        if !declaredExecutables.contains(product) {
            releaseError(
                "\(releaseInfo) excludes undeclared executable product '\(product)'")
        }
    }
    let contradictoryProducts = classifiedProducts.intersection(excludedProducts)
    if !contradictoryProducts.isEmpty {
        releaseError("\(releaseInfo) both releases and excludes executable products: " +
            contradictoryProducts.sorted().joined(separator: ", "))
    }
    let unclassifiedProducts = declaredExecutables
        .subtracting(classifiedProducts)
        .subtracting(excludedProducts)
    if !unclassifiedProducts.isEmpty {
        releaseError("\(releaseInfo) declares executable products with no release classification: " +
            unclassifiedProducts.sorted().joined(separator: ", "))
    }
    // Validation evidence is part of the release plan. A filter renamed away
    // from its test target or suite cannot be left for the validation job to
    // discover after the plan has succeeded: resolve every registration
    // against the tagged checkout before any matrix starts.
    let validationFilters = releaseValidationFilters[releaseInfo] ?? []
    let testIdentifiers = releaseTestIdentifiers(
        package: releaseInfo, checkoutRoot: root,
        manifest: manifests[releaseInfo] ?? "")
    let unknownValidationFilters = validationFilters.filter {
        !testIdentifiers.contains($0)
    }
    if !unknownValidationFilters.isEmpty {
        releaseError("\(releaseInfo) has release validation filters that " +
            "name no test target or suite type: " +
            unknownValidationFilters.joined(separator: ", "))
    }
    let base: [String: Any] = [
        "name": names[releaseInfo] ?? releaseInfo,
        "path": releaseInfo,
        "slug": slug(releaseInfo),
    ]
    let macosEntries = (products["macos"] ?? []).map { product -> [String: Any] in
        var entry = base
        entry["product"] = product
        return entry
    }
    let linuxEntries = (products["linux"] ?? []).flatMap { product in
        linuxRunners.map { runner -> [String: Any] in
            var entry = base
            entry["product"] = product
            entry["runner"] = runner["runner"]
            entry["arch"] = runner["arch"]
            return entry
        }
    }
    var artifactNames: [String] = []
    for entry in macosEntries {
        if let product = entry["product"] as? String {
            artifactNames.append("\(product)-macos-arm64")
        }
    }
    for entry in linuxEntries {
        if let product = entry["product"] as? String,
           let arch = entry["arch"] as? String {
            artifactNames.append("\(product)-linux-\(arch)")
        }
    }
    emit("macos", macosEntries)
    emit("linux", linuxEntries)
    emit("artifacts", artifactNames)
    emitLines("validations", validationFilters)
    emitLines("release_paths", exportClosure)
    exit(0)
}

var platforms: [String: Set<String>] = [:]
for package in packageDirs {
    if let plats = coveredPlatforms(package) { platforms[package] = plats }
}
let covered = packageDirs.filter { platforms[$0] != nil }.sorted()

var note = ""
var haveFiles = false
var files: [String] = []
if let listPath = changedFilesPath {
    files = (try? String(contentsOfFile: listPath, encoding: .utf8))?
        .split(separator: "\n").map(String.init) ?? []
    haveFiles = true
} else if let before, let after,
          before != String(repeating: "0", count: 40),
          after != String(repeating: "0", count: 40) {
    do {
        files = try changedFilesGit(before: before, after: after)
        haveFiles = true
    } catch {
        note = "diff \(before)..\(after) failed; " +
            "every covered package counts as dirty"
    }
} else {
    note = "no usable base; every covered package counts as dirty"
}

let dirty: Set<String>
if haveFiles {
    var changed: Set<String> = []
    var outside = 0
    var ciTouched = false
    for file in files {
        if file.hasPrefix(".github/") { ciTouched = true; continue }
        guard let node = ownerPackage(file, packageDirs) else {
            outside += 1
            continue
        }
        // The node itself, so vendored and fixture packages dirty their
        // dependents, plus its covered ancestor when it has one (a fixture
        // belongs to the package it lives in).
        changed.insert(node)
        if let owner = coveredOwner(file, packageDirs, platforms) {
            changed.insert(owner)
        }
    }
    var dirtySet = dependentsClosure(changed, deps)
    if ciTouched {
        dirtySet.formUnion(covered)
        note = "CI itself changed; every covered package counts as dirty"
    }
    dirty = dirtySet
    if note.isEmpty {
        note = "\(files.count) changed files, \(outside) outside packages; " +
            "\(changed.count) directly touched, \(dirty.count) dirty after " +
            "dependent closure"
    }
} else {
    dirty = Set(covered)
}

func pkgEntry(_ path: String) -> [String: Any] {
    [
        "name": names[path] ?? (path as NSString).lastPathComponent,
        "path": path,
        "slug": slug(path),
        "tests": groups("\\.testTarget\\s*\\(", in: manifests[path] ?? "")
            .count > 0,
    ]
}

var macosJobs: [[String: Any]] = []
var iosJobs: [[String: Any]] = []
var linuxJobs: [[String: Any]] = []
var binMacos: [[String: Any]] = []
var binLinux: [[String: Any]] = []
for path in dirty.sorted() {
    guard let plats = platforms[path] else { continue }
    let entry = pkgEntry(path)
    if plats.contains("macos") { macosJobs.append(entry) }
    if plats.contains("ios") { iosJobs.append(entry) }
    if plats.contains("linux") {
        for runner in linuxRunners {
            var job = entry
            job["runner"] = runner["runner"]
            job["arch"] = runner["arch"]
            linuxJobs.append(job)
        }
    }
    let products = releaseProducts[path] ?? [:]
    for product in products["macos"] ?? [] {
        var job = entry
        job["product"] = product
        binMacos.append(job)
    }
    for product in products["linux"] ?? [] {
        for runner in linuxRunners {
            var job = entry
            job["product"] = product
            job["runner"] = runner["runner"]
            job["arch"] = runner["arch"]
            binLinux.append(job)
        }
    }
}

emit("macos", macosJobs)
emit("ios", iosJobs)
emit("linux", linuxJobs)
emit("binaries-macos", binMacos)
emit("binaries-linux", binLinux)

let uncovered = dirty.filter { platforms[$0] == nil }.sorted()
var lines = [note, "",
             "macOS jobs: \(macosJobs.count), iOS jobs: \(iosJobs.count), " +
             "Linux jobs: \(linuxJobs.count), " +
             "binary jobs: \(binMacos.count + binLinux.count)", ""]
if !uncovered.isEmpty {
    lines.append("Dirty but not CI-covered (dependency inputs only):")
    lines += uncovered.map { "  \($0)" }
}
let summary = lines.joined(separator: "\n")
if let summaryPath = ProcessInfo.processInfo
    .environment["GITHUB_STEP_SUMMARY"],
   let handle = FileHandle(forWritingAtPath: summaryPath) {
    handle.seekToEndOfFile()
    handle.write(Data(("## Dirty packages\n\n" + summary + "\n\n```\n"
        + dirty.sorted().joined(separator: "\n") + "\n```\n").utf8))
    handle.closeFile()
}
print(summary)
