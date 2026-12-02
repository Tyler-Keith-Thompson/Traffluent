# Fuzzing

Coverage-guided fuzz targets for [libFuzzer](https://llvm.org/docs/LibFuzzer.html), one per
module, in their own package so the library never links the fuzzer runtime.

| Target | Checks against |
|---|---|
| `FuzzAsyncQueues` | An `InMemoryDestination`'s `deliveries`, an `AsyncQueue` keeping the newest 1 to 4 batches or every batch, driven by received batches, reads and readers let go and replaced: every read is the oldest batch a model of a plain array holds, a new reader reads on from the next, and once the destination is gone the rest are the model's, in order, then nothing |
| `FuzzCollectorEncoding` | `CollectorBatchDecoder`, on arbitrary bytes, on batches of up to four records each broken or not (an id, event name, timestamp, out-of-range or mistyped property, session, or a version no type has or that isn't an integer), and on timestamps: arbitrary bytes throw `NotACollectorBatch` or decode and report as many records as `JSONSerialization` finds in `records`, each reported offset once and in order, and what decodes encodes, decodes and encodes again to the same bytes; a built batch decodes exactly its valid records, keeping their ids, timestamps, properties and sessions, each into the type of its stated version (1 when it states none), and reports the rest by offset; a millisecond's timestamp parses back to that millisecond, and any text of a timestamp's characters parses to nil or to a date whose timestamp is that text |
| `FuzzDeepLinkTracking` | `DeepLinkOpened(url:)` on URLs built from a scheme (its own letters, or `file` in any case), an authority or none (a host, a user and password, a port, an empty host), path segments with parameters and a user and password before the first, a query and a fragment, each part drawn from letters no other part has, and on arbitrary text: a built URL's scheme, host and path are a naive split's, a file URL throws `NotADeepLink`, and no letter of a user, password, parameter, query or fragment survives; for any text Foundation makes a URL of, it throws exactly when the scheme is `file`, and otherwise keeps no `?`, `#` or `;` in the path, no `@` in the path's first segment or the host, and a lowercase scheme and host |
| `FuzzPersistence` | Segment files built from records (with their version or without it), delivery marks and undecodable records (an event stored at another version among them), then damaged (a flipped bit, a cut tail, garbage appended), or arbitrary bytes: recovery never crashes, returns exactly the decodable records of the intact frames a reference reader finds (so never one whose CRC-32 fails), in order, with their redelivery marks and the context members they hold (a session, sample rate, screen, app, device, operating system, locale and network connection, each there or not; a form factor or network name no case has reads as that key absent, and any other malformed member makes its record undecodable), and cuts the file to the intact prefix or deletes it |
| `FuzzPropertyJSON` | `BatchLimit`'s split of batches of records of 0 to 12 bytes of text, or whose encoding throws, under limits of 1 to 5 records, 1 to 48 bytes and 1 to 16 bytes a record, in a bare array or an object envelope: after every batch the requests, their bodies and the records left out, with their reasons, are a naive greedy model's, and no body is over the limit |
| `FuzzTrackers` | Two trackers sharing a `Consent` with a small hold, driven by tracks of three categories, grants, denials, finishes and readers of the decisions started mid-run: after every operation the consent holds as many records as a model of plain arrays, each tracker's records are the model's, in order, and the drop reports are the model's, in order; a reader started mid-run reads the model's status first (only that once both trackers have finished), and readers of each category and of every category, started with the consent, read the model's statuses, changes only, until both trackers finish; each track has a session or none and goes through the tracker, its copy deduplicated within the session by a flag (or no identity), or a copy of that copy: the records are those a model keeping each flag's first event within a run of one session keeps, judging no event without a session or flag, or whose category is denied; readers of each tracker's sessions, started with it, read each session that differs from the last one an event had, and one started mid-run reads the current session first, or only that once its tracker has finished |

Each target reads its input as a sequence of small choices (`FuzzInput`): an operation and its
arguments. Every byte string decodes, and a mutation of one byte changes one choice, so libFuzzer
explores operation sequences rather than parse errors.

## Running

| Command | Does |
|---|---|
| `just fuzz` | Every target for 60 s, all at once, splitting the cores between them |
| `just fuzz FuzzPersistence -t 600 -j 16` | One target for 10 minutes on 16 workers |
| `just fuzz-regress` | Replays every seed and corpus input once (seconds); run after changing a fuzzed module |
| `just fuzz-repro <target> <crash file>` | Replays a crash and writes a minimized copy beside it |

A run is bounded by wall time. New inputs that add coverage are merged into `Fuzz/Corpus/<target>/`
(local, not committed), so the next run resumes from there. Crashes are written to
`Fuzz/Crashes/<target>/`; each one becomes a test in the module's suite, and then the file is
deleted.

`Fuzz/Seeds/<target>/` holds hand-picked inputs for a target, and it is committed. A run reads
them along with the corpus, but writes new inputs only to `Fuzz/Corpus/<target>/`, which stays a
local cache. `just fuzz-regress` replays the seeds too, so it has something to check on a fresh
clone.

## Toolchain

Xcode's toolchain does not include the libFuzzer runtime (`libclang_rt.fuzzer_osx.a`); the
swift.org toolchains do. The scripts build with `swiftly run swift build +6.4.3` (override with
`<PROJECT>_FUZZ_SWIFT`, the project's name in capitals), so install it once with
`swiftly install 6.4.3`. The build may print `unknown argument: '-target-arch-variant'` while
reading a newer SDK's interfaces, then falls back and succeeds; the scripts hide it.

Targets are built in release mode with AddressSanitizer: preconditions stay on, and unsafe buffer
code is checked for out-of-bounds access.

SwiftPM links each executable against its own `main`, which conflicts with libFuzzer's, so each
target has an `@main` that calls `runFuzzer`, which starts libFuzzer through
`LLVMFuzzerRunDriver`.

## Adding a target

Add a directory `Sources/Fuzz<Module>/` with an `@main` enum calling `runFuzzer`, a line in
`Package.swift` naming the modules it imports (their SwiftPM products), and a row in the table
above. Check against a model simple enough to be obviously right, check after every operation,
keep values small so collisions and ties are common, and include a snapshot copy to catch
copy-on-write bugs.
