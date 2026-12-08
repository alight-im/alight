# Kira AI SDK for Swift

The AI SDK is published as five independent Swift Package Manager packages,
on top of the separate ModelBoard package, which owns the model types and registry:

| Package directory | Product | Purpose |
| --- | --- | --- |
| core | AI | Typed messages, routing, transport, and streaming |
| openai | AIOpenAI | OpenAI chat-completions and compatible endpoints |
| anthropic | AIAnthropic | Anthropic Messages API |
| openrouter | AIOpenRouter | OpenRouter routing on the shared OpenAI codec |
| ai-gateway | AIGateway | Opinionated layer: key pools, 401/429 key rotation, failover across backends |
| ../model-board | ModelBoard | Model, identity, capability and endpoint types, plus the complete built-in registry (no dependencies) |

Each directory has its own Package.swift (swift-tools-version 6.4, Swift 6 language mode,
with NonisolatedNonsendingByDefault, InferIsolatedConformances, ExistentialAny and
MemberImportVisibility enabled). The
core package depends on ModelBoard, which depends on nothing in the SDK; the
provider packages depend on core and ModelBoard, and OpenRouter also depends on
the OpenAI package. Files that use `Model`, `Service`, `Region` and the other
registry types import ModelBoard explicitly; AI does not re-export it.

## Add a package

Use local package dependencies while working inside this repository. A target
that calls Anthropic can declare:

~~~swift
dependencies: [
    .package(path: "../swift-packages/ai-sdk/ai-core"),
    .package(path: "../swift-packages/ai-sdk/anthropic"),
    .package(path: "../swift-packages/model-board")
]
~~~

Then add the AI, AIAnthropic, and ModelBoard products to the target dependencies.
OpenAI and OpenRouter use products named AIOpenAI and AIOpenRouter.

The complete AI SDK guide is `../../docs/swift-packages/Sources/SwiftPackagesDocumentation/AISDKGuide.swift`.
