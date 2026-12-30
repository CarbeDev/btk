# M0 decisions and evidence

## Execution

One [Blood v0.0.28](https://github.com/anomalyco/blood/tree/v0.0.28)
package exposes `btk.main`. The entry point provides `std.sys.Host`.
`std.os.args_bytes()` excludes BTK's argv[0] and preserves raw POSIX words.
The text API replaces malformed UTF-8. The binary test covers an empty word,
a newline, a flag, shell syntax and byte FF.

One `std.sys.RawCommand` goes through one `std.sys.run_raw_inherit` call.
Blood's [POSIX implementation](https://github.com/anomalyco/blood/blob/v0.0.28/std/sys/process/capture/read_pipe.blood)
uses spawn and wait. Bare names use PATH. Inherited descriptors avoid pipe
buffering, decoding, output limits and the need for concurrent readers.
There is no shell construction, capture, replay or retry. The test fixture
explicitly requests sh to append one line, emit distinct streams including
a NUL, and exit 42. A second invocation of printf verifies exit 0.

The child shares the foreground process group and starts with SIGPIPE reset.
Blood distinguishes Code, Signal and Unknown. A u8 main returns normal
codes directly and maps SIGTERM to 143 in the test. This convention loses
the distinction between a signal and a normal exit with the same number.
No signal proxy, job control or PTY emulation is provided. Interactive
terminal behavior has not been independently tested. Process errors use
Blood's formatted I/O diagnostic. Missing paths return 127, other failures
and unknown termination return 125. An error never triggers another spawn.

## Capability checks

Native `blood test` discovers `*_tests.blood` in the package. The status
test covers exit 255, signal and unknown status. The feasibility test writes
and reads a temporary file via `std.sys.write_text` and `std.sys.Fs.read_text`,
then forks and joins a scoped task under `std.tasks.PoolTasks`. This verifies
the APIs without measuring parallel speedup. The test script disables verdict
caching and exercises the actual binary separately. Check and lint also cover
the executable entry point.

## Host setup

The [release](https://github.com/anomalyco/blood/releases/tag/v0.0.28)
provides per-host archives. The bootstrap script embeds SHA-256 values from
its SHA256SUMS.txt and checks the archive before extraction. The archive
includes the matching std store. A failed checksum stops the build. Remove
the affected cached archive to fetch it again.

On NixOS 26.05 x86_64 the generic ELF interpreter hit the NixOS stub loader.
The script patches only the extracted blood and blood-dev interpreters using
the Nix compiler wrapper's loader path. Blood required Clang for native
emission. The shell supplies Clang, LLD and patchelf. Local verification used
Clang 21.1.8. The shell follows the host nixpkgs selection, so the Blood
archive is pinned but system tool versions and binary hashes can vary.

[Upstream target notes](https://github.com/anomalyco/blood/blob/v0.0.28/docs/targets.md)
list GNU Linux x86_64 CI, cross-built and QEMU-smoked GNU Linux arm64,
and Apple Silicon macOS 15+ CI. Use native builds on each host. Only Linux
x86_64 was exercised for BTK. No musl or Windows support is claimed.

## Future organization

Keep a single package with namespace declarations independent of directory
names. Split src/main.blood into src/cli and src/execution when needed.
Future namespaces can separate src/filters/{git,system,search}, src/registry,
src/metrics and src/history. Keep package tests under tests/unit, executable
comparisons under tests/differential, data under tests/fixtures, performance
work under benchmarks and decisions under docs. These are proposed locations
only. No filtering or persistence is part of M0.

## Reference boundary

[RTK 0.49.0](https://github.com/rtk-ai/rtk/tree/71ee8894753c3069f1d7170af8018e20cae2e998)
on develop at `71ee8894753c3069f1d7170af8018e20cae2e998` is a behavioral
reference. Apache-2.0 scope covers the root rtk crate (LICENSE, Cargo.toml,
src, tests, docs) and text (rtk-text). Exclude engine (rtk-engine), plugin
(rtk-plugin) and proxy (rtk-proxy) entirely from reuse and porting under
BUSL-1.1. The shipped binary links rtk-engine. BTK uses no RTK code or binary.
