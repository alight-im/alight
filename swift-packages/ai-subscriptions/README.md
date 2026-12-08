# AI subscriptions

Signing in to ChatGPT subscriptions and calling OpenAI's models with those
logins through the Swift AI SDK, plus the provider-neutral pieces every
subscription login shares. It is kept apart from the AI SDK on purpose: the
Codex backend is not a public API.

The subscription guide is `../../docs/swift-packages/Sources/SwiftPackagesDocumentation/AISubscriptionsGuide.swift`.

## Develop

```sh
swiftq run kcode build --no-kios
swiftq run kcode test --no-kios --filter AISubscriptionsTests
```

CI checks out the AI SDK and ModelBoard beside this repository and runs every
test on macOS 27, the iOS 27 simulator and Linux. The package is developed in
the Tessera monorepo and mirrored here by Cairn; the version is the `version`
constant in `Package.swift`, and `RELEASE.md` holds the current week's notes.
