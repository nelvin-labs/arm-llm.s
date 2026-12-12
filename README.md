# arm-llm.s

A from-scratch LLM inference engine written entirely in **handwritten AArch64
assembly**, for the Cortex-A53 in a Raspberry Pi 3 Model A+. It runs the llama2.c
model format (tested with the 15M-parameter `stories15M` TinyStories model). The
production binary is static and links no libc, libm or other library: it uses Linux
syscalls directly and implements its own math, memory management, tokenizer and
sampling.

On the Pi 3 A+ it generates **35.5 tokens/s**. That is 2.15× the pinned llama2.c
`run.c` built with `-O2`, and 1.08× the same code built with `-Ofast`. Its output
is identical to the reference's in every build compared.

## Highlights

- **About 4,000 lines of assembly**, under `src/asm/`, including the loader,
  forward pass, tokenizer, sampler and CLI. The production binary is 207 KiB with
  no dynamic section, no interpreter and no undefined symbols.
- **AdvSIMD (NEON) matrix-vector kernel** tuned on the board by measured A/B
  experiments: 2.16× faster end to end than the scalar build. Only instructions the Cortex-A53 has
  are used (ARMv8.0-A: no SDOT/UDOT, SVE or I8MM). `make isa` enforces this on
  every build.
- **Verified against the reference.** Greedy output is byte-identical to the pinned
  llama2.c fixture. Every logit and KV-cache value over 256 positions is compared
  with `run.c` and with a double-precision model, to a stated error budget.
- **Defensive by design.** Every syscall result is checked, and sizes and offsets
  use overflow-checked arithmetic. Malformed checkpoints and tokenizers are rejected
  with a diagnostic and a distinct exit status. The tests include fault injection, resource-ownership checks
  and a mutation test of the test suite itself.
- **Measured honestly.** Every benchmark run records the board's clock,
  temperature and throttle state, and every published number traces back to a raw
  record under `bench/`. QEMU is used only for functional testing, never to
  measure performance.

## Performance on the Raspberry Pi 3 Model A+

BCM2837B0, 4× Cortex-A53 at 1.4 GHz, 512 MB RAM. Single-threaded, greedy decoding,
model in the page cache. Medians of 10 runs, in tokens per second; no run was
throttled.

| Build | 64 positions | 255 positions |
| --- | --- | --- |
| llama2.c `run.c`, `-O2` | 16.51 | 15.57 |
| llama2.c `run.c`, `-Ofast` | 32.82 | 30.96 |
| this engine, scalar kernels | 16.42 | 15.56 |
| **this engine, AdvSIMD (production)** | **35.51** | **31.76** |

All four builds print identical text. The production binary's peak RSS is
62.4 MiB, against a budget of 128 MiB. Generation is limited by memory bandwidth:
about 2 GB/s from DRAM, with an IPC of 0.41. At long contexts `-Ofast` gains
ground, and is faster per position from about position 190. The likely cause is
that GCC vectorises the attention loop, which here is still scalar.

The full results are in [PROGRESS.md](PROGRESS.md) and
[bench/m6/summary.txt](bench/m6/summary.txt). They include cold-cache runs, time to
first token, per-position timing, PMU counters and the limitations. The board was
bare, with no heatsink.

## Building and testing

Building needs an x86-64 Linux host with the AArch64 cross toolchain and QEMU
user-mode emulation. The project is developed and tested on **Ubuntu 24.04 under
WSL2**; any Ubuntu 24.04 host with the same packages should work.

```bash
git clone https://github.com/nelvin-labs/arm-llm.s.git
cd arm-llm.s
git submodule update --init --recursive   # the pinned reference/llama2.c

# one-time toolchain install
sudo apt-get update && sudo apt-get install -y \
    gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu qemu-user build-essential

# fetch the stories15M checkpoint from a pinned revision and verify its SHA-256
bash tools/fetch_stories15m.sh

make build   # production binary: build/arm-llm (pure assembly, static, no libc)
make test    # the full suite under QEMU (about an hour)
```

The production code is assembled and linked with GNU binutils directly
(`aarch64-linux-gnu-as -mcpu=cortex-a53`, `aarch64-linux-gnu-ld -static`), not
through the `gcc` driver. C and Python appear only in tests and dev tools.

### Generating text

The flags and defaults are those of llama2.c's `run`; `-k` (top-k) and `-c`
(context length) are additions.

```bash
qemu-aarch64 -cpu cortex-a53 build/arm-llm reference/stories15M.bin \
    -z reference/llama2.c/tokenizer.bin -t 0.8 -p 0.9 -s 42 -n 128 -i "Once upon a time"
#   -t temperature (0 = greedy)   -p top-p   -k top-k   -s seed   -n steps
#   -i prompt   -z tokenizer   -c context length   --info (summary only, no generation)

# load, validate and summarise a checkpoint without generating
qemu-aarch64 -cpu cortex-a53 build/arm-llm reference/stories15M.bin --info
```

### On the Raspberry Pi

The binary needs only a **64-bit** OS, such as Raspberry Pi OS Lite (64-bit). It is
static, so the board needs no toolchain. Copy over `build/arm-llm`,
`reference/stories15M.bin` and `reference/llama2.c/tokenizer.bin`, then run it
without `qemu-aarch64`.

### Make targets

| Target | What it does |
| --- | --- |
| `make build` / `make debug` | Production binary; `debug` adds DWARF line info (`build/debug/arm-llm`) |
| `make test` | The full suite: every check below, plus the smoke, gate, fixture, unit, fault-injection and CLI tests |
| `make kernels` | Numerical suite: math, kernels and the forward pass against `run.c` and a double-precision model, including a 256-position run |
| `make scalar` | The same suite on the frozen scalar kernels |
| `make tokens` | Tokenizer and sampler suite |
| `make own` | Resource ownership, failure sweep and signal tests |
| `make isa` | Fails if the binary contains any instruction the Cortex-A53 lacks |
| `make rss` | Peak RSS under QEMU (an upper bound, not a board figure); fails at ≥ 128 MiB |
| `make mm-params-test` | `matmul` build-parameter transitions and the variant gate's self-test |
| `make devtools` / `make m6-devtools` | Input checks of the benchmark tools, including the board tooling against a fake board |
| `make bench-bins` | The four benchmark builds and their traced copies, with `BUILDINFO.txt` |
| `make bench-check` | Those builds on the three benchmark workloads under QEMU (functional only) |
| `make trace-abi` | The test harnesses linked through the trace wrapper |

To regenerate the reference fixture from the pinned `run.c`, run
`bash tools/reference_fixture.sh`. Afterwards,
`tests/fixtures/reference/greedy_stdout.txt` must be unchanged.
`python3 tools/mutation_test.py . build/test/models <scratch-dir>` measures how many
planted defects the test suite catches.

## Repository layout

| Path | Contents |
| --- | --- |
| `src/asm/` | The production engine: the only code linked into `build/arm-llm` |
| `tests/` | C test harnesses, scalar oracle kernels, CLI and gate tests, reference fixtures |
| `tools/` | Model fetch, fixture generation, ISA scan, RSS measurement, mutation testing, board benchmark scripts |
| `bench/` | Raw board records and summaries (Milestone 5 tuning experiments, Milestone 6 benchmark) |
| `reference/llama2.c` | The numerical reference, a git submodule pinned to one commit |
| `reviews/` | Independent review reports, our responses and the reviewers' evidence, for every milestone |
| [ARCHITECTURE.md](ARCHITECTURE.md) | How the engine works: memory layout, kernels, error policy, ABI |
| [PLAN.md](PLAN.md) | Milestone plans, design decisions and acceptance criteria |
| [PROGRESS.md](PROGRESS.md) | What was done and measured, milestone by milestone, with the limitations |

## Status

| Milestone | Status |
| --- | --- |
| 0. Toolchain, pinned reference, smoke test | Done |
| 1. Model loading and memory safety | Done (the final review verdict was waived; see PROGRESS.md) |
| 2. Scalar kernels and forward pass | Done, review approved |
| 3. Tokenizer, sampling, generation, CLI | Done, review approved |
| 4. Syscall and error-handling hardening | Done, review approved |
| 5. Cortex-A53 NEON optimisation | Done, review approved |
| 6. Benchmarking on the board | Done, review approved |
| 7. INT8 quantisation | Next: design first |

Planned later: INT8 weights (the board is bandwidth-bound), an AdvSIMD attention
kernel for long contexts, and multicore.

## How it is developed

Each milestone is planned, implemented and tested, then committed as a review
candidate. A separate reviewer re-runs the full test suite from a clean checkout,
probes for defects and writes a report with a verdict. Every finding is answered in
a responses file before the next round. The reports, responses and evidence logs
are committed in `reviews/` as the audit trail.

The implementation is written with Claude Code, and the reviews are done with
OpenAI Codex. The instruction files for these agents are [CLAUDE.md](CLAUDE.md) and
[AGENTS.md](AGENTS.md); CLAUDE.md also records the project's hard constraints.

Milestones 0–6 were developed in a private repository. Their history was condensed
into a single commit for publication. Commit SHAs cited in `reviews/`, PLAN.md and
PROGRESS.md refer to that private history and do not resolve in this repository.
Machine-specific paths and host names in the evidence logs are redacted.

## Acknowledgements

- [llama2.c](https://github.com/karpathy/llama2.c) by Andrej Karpathy (MIT
  License). This project uses its model format, its tokenizer file and its `run.c`
  as the numerical reference; `run.c` is compiled only into the tests.
- The `stories15M` checkpoint, trained on the
  [TinyStories](https://arxiv.org/abs/2305.07759) dataset, is downloaded from the
  pinned Hugging Face revision named in `tools/fetch_stories15m.sh`. It is not
  included in this repository.

## License

[MIT](LICENSE). The `reference/llama2.c` submodule keeps its own MIT license.
