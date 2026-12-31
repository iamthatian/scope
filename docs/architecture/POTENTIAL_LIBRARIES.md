Yes. There are several libraries worth using beyond Loro, SQLite and UniFFI. Given that Haru is Apple-exclusive, I would favor native Apple frameworks first, mature Rust libraries second, and third-party UI frameworks only where they solve a genuinely difficult problem.

The goal is to avoid spending months implementing commodity functionality while retaining ownership of the actual product.

## **1. Core Rust dependencies**

These are the dependencies I would expect to become part of Haru's shared foundation.

| Library                                                                   | Responsibility                    | Priority    |
| ------------------------------------------------------------------------- | --------------------------------- | ----------- |
| [loro](https://github.com/loro-dev/loro?utm_source=chatgpt.com)           | CRDTs and replica reconciliation  | Essential   |
| [rusqlite](https://github.com/rusqlite/rusqlite?utm_source=chatgpt.com)   | SQLite integration                | Essential   |
| [uniffi](https://github.com/mozilla/uniffi-rs?utm_source=chatgpt.com)     | Swift bindings                    | Essential   |
| [serde](https://github.com/serde-rs/serde?utm_source=chatgpt.com)         | Serialization                     | Essential   |
| [uuid](https://github.com/uuid-rs/uuid?utm_source=chatgpt.com)            | Stable entity identities          | Essential   |
| [jiff](https://docs.rs/jiff/?utm_source=chatgpt.com)                      | Date, time and timezone semantics | Essential   |
| [thiserror](https://github.com/dtolnay/thiserror?utm_source=chatgpt.com)  | Typed errors                      | Essential   |
| [tracing](https://github.com/tokio-rs/tracing?utm_source=chatgpt.com)     | Structured diagnostics            | Essential   |
| [blake3](https://github.com/BLAKE3-team/BLAKE3?utm_source=chatgpt.com)    | Attachment hashing and integrity  | Recommended |
| [zstd](https://github.com/gyscos/zstd-rs?utm_source=chatgpt.com)          | Snapshot and archive compression  | When needed |
| [postcard](https://github.com/jamesmunns/postcard?utm_source=chatgpt.com) | Compact binary serialization      | Optional    |
| [rayon](https://github.com/rayon-rs/rayon?utm_source=chatgpt.com)         | Parallel CPU-intensive operations | When needed |

I would not introduce Tokio as a mandatory runtime initially. Swift concurrency and CloudKit handle the asynchronous platform work, while most Rust domain and persistence operations can remain synchronous and execute on background queues.

This avoids maintaining two application-wide asynchronous runtimes unnecessarily.

## **2. Text editing and document processing**

| Library                                                                                                           | Purpose                                 | Application         |
| ----------------------------------------------------------------------------------------------------------------- | --------------------------------------- | ------------------- |
| [STTextView](https://github.com/krzyzanowskim/STTextView?utm_source=chatgpt.com)                                  | Alternative TextKit 2 editing component | Notes, Journal      |
| [SwiftTreeSitter](https://github.com/tree-sitter/swift-tree-sitter?utm_source=chatgpt.com)                        | Incremental syntax parsing              | Notes, code blocks  |
| [tree-sitter](https://github.com/tree-sitter/tree-sitter?utm_source=chatgpt.com)                                  | Incremental parsing in Rust             | Structured editors  |
| [pulldown-cmark](https://github.com/pulldown-cmark/pulldown-cmark?utm_source=chatgpt.com)                         | Markdown parsing                        | Import/export       |
| [swift-markdown](https://github.com/swiftlang/swift-markdown/blob/main/README.md?plain=1\&utm_source=chatgpt.com) | Structured Markdown AST in Swift        | Document processing |
| [unicode-segmentation](https://github.com/unicode-rs/unicode-segmentation?utm_source=chatgpt.com)                 | Grapheme and word boundaries            | Editor              |
| [unicode-normalization](https://github.com/unicode-rs/unicode-normalization?utm_source=chatgpt.com)               | Unicode normalization                   | Search and indexing |
| [similar](https://github.com/mitsuhiko/similar?utm_source=chatgpt.com)                                            | Text and sequence diffs                 | Document history    |
| [regex](https://github.com/rust-lang/regex?utm_source=chatgpt.com)                                                | Advanced search and replacement         | Notes, Journal      |

STTextView is especially worth investigating. It implements advanced text editing over TextKit 2, including annotations, multicursor editing, selection, undo, dictation and syntax-highlighting plugins.

It could eliminate a considerable amount of platform-specific editing work. However, its compatibility with Loro-backed structured documents and IME composition needs testing.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://github.com\&sz=32)

GitHub+1



I would choose one Markdown parser rather than using both Swift Markdown and pulldown-cmark for the same document semantics.

I would also avoid adopting RichTextKit as a foundational dependency. Its maintainer has explicitly questioned its future direction now that newer SwiftUI versions support editing attributed strings directly.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://github.com\&sz=32)

GitHub



## **3. Calendar, recurrence and scheduling**

Calendar logic is deceptively difficult. Time zones, daylight saving transitions, recurring events and exceptions create a large number of edge cases.

| Library                                                                               | Purpose                                  |
| ------------------------------------------------------------------------------------- | ---------------------------------------- |
| [jiff](https://docs.rs/jiff/latest/jiff/?utm_source=chatgpt.com)                      | Timezone-aware dates and civil time      |
| [rrule](https://docs.rs/crate/rrule/latest?utm_source=chatgpt.com)                    | RFC 5545 recurrence rules                |
| [icalendar](https://github.com/hoodie/icalendar?utm_source=chatgpt.com)               | ICS import/export                        |
| [ical](https://docs.rs/ical/latest/ical/?utm_source=chatgpt.com)                      | Parsing existing iCalendar files         |
| [HorizonCalendar](https://github.com/airbnb/HorizonCalendar?utm_source=chatgpt.com)   | Efficient iOS calendar month views       |
| [EventKit](https://developer.apple.com/documentation/eventkit?utm_source=chatgpt.com) | Apple Calendar and Reminders integration |

We should distinguish four kinds of temporal values in the domain model:

| Type            | Example                               |
| --------------- | ------------------------------------- |
| Instant         | Task completed at a particular moment |
| Civil date      | Task due December 31                  |
| Local time      | Habit reminder every morning at 08:00 |
| Zoned date-time | Meeting at 09:00 Asia/Seoul           |

Do not represent everything as a Unix timestamp.

One integration concern is that `rrule` currently uses Chrono rather than Jiff. We should evaluate that compatibility before settling on the recurrence implementation.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://docs.rs\&sz=32)

Rust+1



## **4. Search and indexing**

SQLite FTS5 should remain the primary search engine. However, additional libraries could significantly improve the search experience.

| Library                                                                   | Purpose                           | When to introduce                 |
| ------------------------------------------------------------------------- | --------------------------------- | --------------------------------- |
| SQLite FTS5                                                               | Full-text indexing                | Initially                         |
| [nucleo](https://github.com/helix-editor/nucleo?utm_source=chatgpt.com)   | Fast fuzzy matching               | Quick open and command palette    |
| [ICU4X](https://github.com/unicode-org/icu4x?utm_source=chatgpt.com)      | Internationalized text processing | Multilingual search requirements  |
| [Tantivy](https://github.com/quickwit-oss/tantivy?utm_source=chatgpt.com) | Advanced full-text search         | Only if FTS5 becomes insufficient |
| [usearch](https://github.com/unum-cloud/usearch?utm_source=chatgpt.com)   | Local vector similarity search    | Future semantic search            |

For Korean search specifically, we should evaluate FTS5 tokenization carefully. Whitespace-based tokenization alone will not provide a particularly good search experience for all Korean text.

I would use Nucleo for quick navigation across notes, projects, tasks and canvases. It serves a different purpose from full-text document indexing.

## **5. Attachments and media**

Apple already provides much of what we need here.

| Framework / library                                                                                               | Functionality                               |
| ----------------------------------------------------------------------------------------------------------------- | ------------------------------------------- |
| [PDFKit](https://developer.apple.com/documentation/pdfkit?utm_source=chatgpt.com)                                 | PDF viewing, text extraction and annotation |
| [Quick Look](https://developer.apple.com/documentation/quicklook/?utm_source=chatgpt.com)                         | Native file previews                        |
| [Quick Look Thumbnailing](https://developer.apple.com/documentation/quicklookthumbnailing?utm_source=chatgpt.com) | Attachment thumbnails                       |
| [Vision](https://developer.apple.com/documentation/vision?utm_source=chatgpt.com)                                 | OCR and image analysis                      |
| [VisionKit](https://developer.apple.com/documentation/visionkit?utm_source=chatgpt.com)                           | Document scanning                           |
| [Image I/O](https://developer.apple.com/documentation/imageio?utm_source=chatgpt.com)                             | Image decoding, resizing and metadata       |
| [AVFoundation](https://developer.apple.com/documentation/avfoundation?utm_source=chatgpt.com)                     | Audio recording and playback                |
| [Speech](https://developer.apple.com/documentation/speech?utm_source=chatgpt.com)                                 | Audio transcription                         |
| [PencilKit](https://developer.apple.com/documentation/pencilkit?utm_source=chatgpt.com)                           | Apple Pencil drawing                        |
| [LinkPresentation](https://developer.apple.com/documentation/linkpresentation?utm_source=chatgpt.com)             | Rich URL previews                           |
| [Nuke](https://github.com/kean/Nuke?utm_source=chatgpt.com)                                                       | Remote image loading and caching, if needed |

These would enable features typically associated with paid productivity applications without requiring our own processing services.

For example, Haru Notes could scan a document, extract its text locally, index the text in FTS5 and store the original PDF in CloudKit.


## **6. Import, export and backup**

Haru's data ownership philosophy makes this more important than usual.

| Library                                                                            | Purpose                                       |
| ---------------------------------------------------------------------------------- | --------------------------------------------- |
| [zip](https://github.com/zip-rs/zip2?utm_source=chatgpt.com)                       | Portable workspace archives                   |
| [csv](https://github.com/BurntSushi/rust-csv?utm_source=chatgpt.com)               | Spreadsheet-compatible import/export          |
| [serde_json](https://github.com/serde-rs/json?utm_source=chatgpt.com)              | Structured data interchange                   |
| [orgize](https://github.com/PoiScript/orgize?utm_source=chatgpt.com)               | Emacs Org-mode import                         |
| [scraper](https://github.com/rust-scraper/scraper?utm_source=chatgpt.com)          | HTML parsing and imported document processing |
| [html2text](https://github.com/jugglerchris/rust-html2text?utm_source=chatgpt.com) | HTML-to-text conversion                       |
| [age](https://github.com/str4d/rage?utm_source=chatgpt.com)                        | Portable encrypted backup files               |
| [tempfile](https://github.com/Stebalien/tempfile?utm_source=chatgpt.com)           | Temporary files and safe file staging         |

Over time, Haru should make migration from competing products easy.

| Import source           | Destination            |
| ----------------------- | ---------------------- |
| Apple Notes             | Haru Notes             |
| Obsidian Markdown vault | Haru Notes             |
| Emacs Org-mode          | Notes, Tasks, Calendar |
| Todoist CSV             | Haru Tasks             |
| Day One exports         | Haru Journal           |
| ICS calendars           | Haru Calendar          |
| Excalidraw JSON         | Haru Canvas            |

Some competitors do not expose convenient programmatic export mechanisms, so import support will depend on their available export formats.

## **7. Security and encryption**

| Library / framework                                                                     | Purpose                                        |
| --------------------------------------------------------------------------------------- | ---------------------------------------------- |
| [CryptoKit](https://developer.apple.com/documentation/cryptokit?utm_source=chatgpt.com) | Native cryptographic operations                |
| [Security](https://developer.apple.com/documentation/security?utm_source=chatgpt.com)   | Keychain integration                           |
| [zeroize](https://github.com/RustCrypto/utils?utm_source=chatgpt.com)                   | Clearing sensitive memory                      |
| [secrecy](https://docs.rs/secrecy/?utm_source=chatgpt.com)                              | Secret-handling types in Rust                  |
| [argon2](https://docs.rs/argon2/?utm_source=chatgpt.com)                                | Password-derived encryption keys               |
| [age](https://github.com/str4d/rage?utm_source=chatgpt.com)                             | Encrypted portable archives                    |
| [SQLCipher](https://github.com/sqlcipher/sqlcipher?utm_source=chatgpt.com)              | Optional application-level database encryption |

For V1, Apple's platform data protection and Keychain may be sufficient for the initial local security model.

If we introduce Haru-specific end-to-end encryption over CloudKit, we will also need key synchronization, recovery, account-change handling and a clear threat model. Cryptographic primitives alone do not solve those problems.

## **8. Swift application infrastructure**

I would keep the Swift dependency graph comparatively small.

| Library                                                                                                | Purpose                                                   |
| ------------------------------------------------------------------------------------------------------ | --------------------------------------------------------- |
| [swift-collections](https://github.com/apple/swift-collections?utm_source=chatgpt.com)                 | Ordered collections, deques and heaps                     |
| [swift-algorithms](https://github.com/apple/swift-algorithms?utm_source=chatgpt.com)                   | Collection algorithms                                     |
| [swift-async-algorithms](https://github.com/apple/swift-async-algorithms?utm_source=chatgpt.com)       | Debouncing, throttling and merging event streams          |
| [swift-clocks](https://github.com/pointfreeco/swift-clocks?utm_source=chatgpt.com)                     | Testable time-dependent functionality                     |
| [swift-snapshot-testing](https://github.com/pointfreeco/swift-snapshot-testing?utm_source=chatgpt.com) | UI snapshot tests                                         |
| [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts?utm_source=chatgpt.com)          | Configurable macOS global shortcuts                       |
| [Sparkle](https://github.com/sparkle-project/Sparkle?utm_source=chatgpt.com)                           | Updates if we distribute macOS apps outside the App Store |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser?utm_source=chatgpt.com)         | Future macOS CLI                                          |

I would not introduce The Composable Architecture or another comprehensive state-management framework initially.

We already have a command/query architecture backed by Rust. SwiftUI Observation, structured concurrency and relatively simple view models should suffice without establishing another competing application architecture.

## **9. Future local AI functionality**

Because Haru is Apple-exclusive, we can exploit on-device AI without introducing a token bill.

| Technology                                                                                             | Potential functionality                                                |
| ------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------- |
| [Foundation Models](https://developer.apple.com/documentation/foundationmodels?utm_source=chatgpt.com) | On-device summarization and structured generation on supported devices |
| [Natural Language](https://developer.apple.com/documentation/naturallanguage?utm_source=chatgpt.com)   | Language identification and linguistic analysis                        |
| [Core ML](https://developer.apple.com/documentation/coreml?utm_source=chatgpt.com)                     | Local machine-learning inference                                       |
| [MLX Swift](https://github.com/ml-explore/mlx-swift?utm_source=chatgpt.com)                            | Custom local model execution                                           |
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp?utm_source=chatgpt.com)                          | Offline transcription                                                  |
| [llama.cpp](https://github.com/ggml-org/llama.cpp?utm_source=chatgpt.com)                              | Local LLM inference                                                    |
| [rmcp](https://github.com/modelcontextprotocol/rust-sdk?utm_source=chatgpt.com)                        | Local MCP server for external agents                                   |

Potential Haru functionality includes semantic search, automatically suggested backlinks, extracting tasks from meeting notes, natural-language scheduling and summarizing journal history.

These should remain optional local capabilities. AI should not become a prerequisite for ordinary application functionality, and availability will vary with device hardware.

## **10. Testing and engineering infrastructure**

These are dependencies I would introduce much earlier than AI or advanced UI libraries.

| Tool                                                                               | Responsibility                           |
| ---------------------------------------------------------------------------------- | ---------------------------------------- |
| [proptest](https://github.com/proptest-rs/proptest?utm_source=chatgpt.com)         | Property-based testing                   |
| [insta](https://github.com/mitsuhiko/insta?utm_source=chatgpt.com)                 | Snapshot testing                         |
| [cargo-fuzz](https://github.com/rust-fuzz/cargo-fuzz?utm_source=chatgpt.com)       | Fuzzing parsers and replication imports  |
| [criterion](https://github.com/bheisler/criterion.rs?utm_source=chatgpt.com)       | Performance benchmarks                   |
| [cargo-nextest](https://github.com/nextest-rs/nextest?utm_source=chatgpt.com)      | Fast Rust test execution                 |
| [loom](https://github.com/tokio-rs/loom?utm_source=chatgpt.com)                    | Concurrent Rust execution testing        |
| [cargo-deny](https://github.com/EmbarkStudios/cargo-deny?utm_source=chatgpt.com)   | Dependency license and security policies |
| [cargo-audit](https://github.com/RustSec/rustsec?utm_source=chatgpt.com)           | Dependency vulnerability checks          |
| [Swift Testing](https://github.com/swiftlang/swift-testing?utm_source=chatgpt.com) | Swift unit testing                       |
| XCTest / XCUITest                                                                  | Apple application integration testing    |

Property-based testing is particularly important for Haru because of Loro and independently modified replicas.

We should generate thousands of randomized sequences of edits, deletions, imports, retries and simulated crashes, then verify that every replica converges without losing acknowledged operations.

## **12. Dependency adoption roadmap**

Phase 0 — Foundation

**Persistence and replication**

loro

rusqlite

uniffi

serde

uuid

jiff

thiserror

tracing

blake3

proptest

Phase 1 — Notes and Journal

**Editing, search and media**

STTextView (evaluate)

pulldown-cmark

unicode-segmentation

nucleo

similar

Vision

PDFKit

Quick Look

Phase 2 — Tasks and Calendar

**Scheduling**

rrule

icalendar

EventKit

HorizonCalendar (evaluate)

UserNotifications

Phase 4 — Interoperability and advanced functionality

**Portability and intelligence**

orgize

age

zip

typst

Foundation Models

usearch

rmcp

## **13. What we should implement ourselves**

Even with all these libraries available, certain components constitute Haru's intellectual property and competitive advantage.

| Component                               | Build ourselves?             |
| --------------------------------------- | ---------------------------- |
| Shared entity model                     | Yes                          |
| Cross-application relationships         | Yes                          |
| Domain commands and queries             | Yes                          |
| CloudKit–Loro synchronization bridge    | Yes                          |
| Multi-process persistence coordination  | Yes                          |
| Structured document semantics           | Yes                          |
| Task completion and recurrence policies | Yes                          |
| Native interaction design               | Yes                          |
| Graphics engine                         | Core Graphics                 |
| CRDT algorithms                         | No                           |
| Database engine                         | No                           |
| Text layout                             | No, except specialized needs |
| Cryptographic algorithms                | No                           |
| Standard file-format parsers            | No                           |
| Cloud infrastructure                    | No                           |

The listed libraries are an adoption shortlist, not an audited dependency manifest. Licensing, transitive dependencies, maintenance status and integration behavior should be verified before adoption, particularly for libraries embedded in paid proprietary apps.

**Own the semantics. Reuse the mechanisms.**

Haru's value lies in how information moves naturally between its applications, not in whether we implemented another Markdown parser, calendar recurrence algorithm or database engine.
