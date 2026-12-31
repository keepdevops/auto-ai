# auto-ai

A scatter/gather web scraper with pluggable local LLM inference — no cloud API required. Structured data is extracted from URLs using on-device models.

The product has two runtimes that can both load YAML config, but they do **not** share the same target shape:

- **C++ binary** (`auto-ai`) — libcurl scrape + llama.cpp extract loop; reads a top-level `targets:` list (ignores `roles:`); without `--url` / top-level targets, scrapes a demo `https://example.com` task; ends with an Aggregator summary (no ChromaDB)
- **Python pipeline** — async scrape/extract/store with ChromaDB, Playwright, RSS, and a full safety layer (auth tokens, route interception, HITL); driven by `roles:` (or a legacy top-level `targets:` list as a single `default` role)

**Source code is private.** This repository is the public install face: GitHub Releases, `install.sh`, and the [project website](https://keepdevops.github.io/auto-ai/).

## Install

```bash
curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash
```

The installer detects OS/arch (macOS arm64 first; Linux x86_64 when that asset is published), downloads the latest GitHub Release tarball plus `SHA256SUMS` from `${AUTO_AI_REPO:-keepdevops/auto-ai}`, verifies the checksum, unpacks to `~/.auto-ai/<version>`, and symlinks entry points into `~/.local/bin`.

```bash
# Preview
curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash -s -- --dry-run

# Pin a version
curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash -s -- --version 1.0.0
```

If no release exists yet, the installer fails with a clear message.

## Requirements

- **Supported platforms:** macOS Apple Silicon (arm64); Linux x86_64 when a matching release asset is published
- **Tools:** `curl`, `tar`, and `sha256sum` or `shasum`
- **Models:** a local GGUF or mlx 4-bit model (or a running llama-server) for LLM extraction
- Ensure `~/.local/bin` is on your `PATH`

## Uninstall

```bash
curl -fsSL https://keepdevops.github.io/auto-ai/install.sh | bash -s -- --uninstall
```

## Architecture

Shared queue order (sequential — scrapers feed extractors, not parallel branches):

```
ScraperTasks
    │
    ▼
[scrape_queue] ──► N × scraper_workers
                          │
                          ▼
                  [extract_queue] ──► M × extractor_workers  (LLM backends)
                          │
                          ▼
                  [result_queue] ──► gather
                                       ├─ Python: → VectorStore (ChromaDB)
                                       └─ C++:    Aggregator summary
```

### LLM backends

| Backend | Notes |
|---------|-------|
| `auto` / `llama_server` | Any OpenAI-compat server (typically `localhost:8080`) |
| `mlx_lm` | Apple Silicon; server typically on `localhost:8081` |
| `llama_cpp` | Direct llama.cpp (C++ path) |
| `fallback` / `pool` | Python path: try backends in order, or round-robin |

### Safety layer (Python)

Every stage in the Python pipeline is gated by:

| Layer | What it does |
|-------|-------------|
| **JIT tokens** | Ephemeral task-scoped credentials; auto-revoked on stage exit |
| **Route interceptor** | Schema → allowlist → policy → HITL before each tool call |
| **Audit trail** | JSONL log of every `user_request / agent_step / tool_call / tool_output` |

## Website

Product page: [https://keepdevops.github.io/auto-ai/](https://keepdevops.github.io/auto-ai/)

## License

Copyright 2026 Bret Kuhne, Coficube LLC. All rights reserved.

The binaries and installer distributed from this repository are proprietary. Source is not published here.
