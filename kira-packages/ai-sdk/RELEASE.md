# 26.11.1

**Project:** Kira Model SDK  
**Release week:** 2026-11-02 – 2026-11-08

## Highlights

No changes to this package's source files have landed since the `26.10.4` release baseline. This weekly source release updates version metadata only where the package declares a version; it does not claim new functionality or fresh build validation.

## Model registry

- The per-model registry (`core/app/models/`, one file per provider, family and release) is now the only place models are declared. `core/app/Catalog.kira` is removed and `claudeDirect` with it.
- Added Claude Opus 5.5, Sonnet 5.5, Haiku 5.5, Fable 5.6, Inkling Small and Nemotron 3 Super and Ultra to the registry; `AI.Providers.Anthropic.Claude.v5_5.*`, `AI.Providers.Anthropic.Claude.v5_6.Fable`, `AI.Providers.Nvidia.Nemotron.v3.Super/Ultra` and `AI.Providers.ThinkingMachines.Inkling.Small` keep working.
- GPT-5.6 Sol and Luna now match OpenAI's documentation: text and image input, text output; routes are OpenAI, OpenRouter, Amazon Bedrock (US and global profiles) and Azure.
- Claude Opus 4.6 gains its Claude API and Bedrock routes. It is now `AI.Models.Anthropic.Claude.Opus.v4_6`.
