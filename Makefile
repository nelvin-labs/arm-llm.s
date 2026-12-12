# Run from WSL Ubuntu (see README.md). Production code is assembled and linked with
# GNU binutils only; C appears solely in the test harness under tests/.

AS      := aarch64-linux-gnu-as
LD      := aarch64-linux-gnu-ld
CC      := aarch64-linux-gnu-gcc
CPU     := cortex-a53
QEMU    := qemu-aarch64 -cpu $(CPU)
BUILD   := build

# llm_matmul build parameters (src/asm/kernels.s; PLAN.md, Milestone 5). The values here
# are the production choice, each kept only after an A/B run on the Pi 3 A+ (PROGRESS.md).
# Other values build test-only variants, e.g. make BUILD=build/v MM_ACC=4 MM_UNROLL=8 build
MM_ACC    ?= 2
MM_UNROLL ?= 2
MM_ROWS   ?= 1
MM_PF     ?= 0
MM_DEFS := --defsym MM_ACC=$(MM_ACC) --defsym MM_UNROLL=$(MM_UNROLL) \
           --defsym MM_ROWS=$(MM_ROWS) --defsym MM_PF=$(MM_PF)
ASFLAGS := -mcpu=$(CPU) -I src/asm/include $(MM_DEFS)
# separate-code: .text is the only executable section (.rodata is not executable);
# noexecstack: emit a non-executable GNU_STACK. Default 64 KiB segment alignment keeps
# the binary loadable on 4K-, 16K- and 64K-page kernels.
LDFLAGS := -static -z separate-code -z noexecstack
LIB_SRC := sys io str arith arena mapfile model state mathf kernels attention rope forward \
           tokenizer sampler generate signal
LIB_OBJ := $(LIB_SRC:%=$(BUILD)/obj/%.o)
DBG_OBJ := $(LIB_SRC:%=$(BUILD)/dbg/%.o) $(BUILD)/dbg/main.o
INC     := src/asm/include/defs.inc

BIN     := $(BUILD)/arm-llm
DBG_BIN := $(BUILD)/debug/arm-llm
HARNESS := $(BUILD)/test/harness
FAULT   := $(BUILD)/test/fault_test
KTEST   := $(BUILD)/test/kernel_test
RSSPROBE:= $(BUILD)/test/rss_probe
MODEL   := reference/stories15M.bin
REF_COMMIT := 350e04fe35433e6d2941dce5a1f53308f87058eb
# run.c from the pinned commit's blob, immune to working-tree edits and CRLF conversion.
REF_SRC := $(BUILD)/ref/run.c
# Milestone 6 benchmark workloads (prompt files, no trailing newline). The kernel suites
# replay W2 and W3 from here (PLAN.md, Milestone 6).
M6_PROMPTS := bench/m6/prompts

.PHONY: all build debug smoke gate isa test unit kernels tokens cli rss fixture clean scalar scalar-provenance \
        mm-params-test devtools bench-bins bench-check trace-abi m6-devtools
SHELL := /bin/bash

all: build

build: $(BIN)
debug: $(DBG_BIN)

$(BUILD)/obj/%.o: src/asm/%.s $(INC)
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

$(BUILD)/dbg/%.o: src/asm/%.s $(INC)
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -g -o $@ $<

# Every object assembled with ASFLAGS, and the production kernel_test, depend on the MM_*
# values actually in effect (review M05-03). The stamp holds them; it is rewritten only
# when they change, so a command-line override, or a return to the defaults, rebuilds
# what it affects, and an illegal value always reaches the assembler's checks. Not just
# kernels.o: --defsym also records the values in every object's symbol table, so a
# reused directory would otherwise link objects from two configurations.
MM_STAMP := $(BUILD)/mm-params
.PHONY: mm-params-force
mm-params-force:
$(MM_STAMP): mm-params-force
	@mkdir -p $(dir $@)
	@echo '$(MM_DEFS)' | cmp -s - $@ 2>/dev/null || echo '$(MM_DEFS)' > $@
$(LIB_OBJ) $(BUILD)/obj/main.o $(DBG_OBJ): $(MM_STAMP)

$(BIN): $(LIB_OBJ) $(BUILD)/obj/main.o
	$(LD) $(LDFLAGS) -o $@ $^

$(DBG_BIN): $(DBG_OBJ)
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) -o $@ $^

# ---- Milestone 0 smoke test ----
$(BUILD)/smoke.o: src/asm/smoke/smoke.s
	@mkdir -p $(BUILD)
	$(AS) -mcpu=$(CPU) -o $@ $<

$(BUILD)/smoke: $(BUILD)/smoke.o
	$(LD) -static -o $@ $^

smoke: $(BUILD)/smoke
	@bash tools/run_smoke_test.sh

# The gate's own regression tests, plus fixture/download integrity (reviews/milestone-00.md).
gate: $(BUILD)/smoke
	@bash tests/gate/run_gate_tests.sh $(BUILD)/smoke

fixture:
	@bash tools/reference_fixture.sh

# ---- Test harness (dev-only C linked against the production objects) ----
$(REF_SRC):
	@mkdir -p $(dir $@)
	git -C reference/llama2.c show $(REF_COMMIT):run.c > $@

$(HARNESS): tests/harness/test_main.c tests/harness/llm_api.h tests/harness/abi_probe.s $(LIB_OBJ) $(REF_SRC)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -mcpu=$(CPU) \
	    -I tests/harness -isystem $(BUILD)/ref \
	    -o $@ tests/harness/test_main.c tests/harness/abi_probe.s $(LIB_OBJ) -lm

# Milestone 2 kernel tests. kernel_test.c is compiled with -ffp-contract=off so its
# operation-identical references do exactly the IEEE operations written. The pinned
# run.c (runc_ref.c) keeps the compiler's default FP behaviour.
$(BUILD)/test/runc_ref.o: tests/harness/runc_ref.c tests/harness/runc_ref.h $(REF_SRC)
	@mkdir -p $(dir $@)
	$(CC) -c -O2 -w -mcpu=$(CPU) -I tests/harness -isystem $(BUILD)/ref -o $@ $<

$(KTEST): tests/harness/kernel_test.c tests/harness/llm_api.h tests/harness/runc_ref.h \
          tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o $(LIB_OBJ) $(MM_STAMP)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -ffp-contract=off -mcpu=$(CPU) -I tests/harness \
	    -DMM_ACC=$(MM_ACC) \
	    -o $@ tests/harness/kernel_test.c tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o $(LIB_OBJ) -lm

# Milestone 3 tokenizer/sampler tests, and the pinned run.c built for AArch64 (default
# GCC FP contraction, static) so the CLI tests can compare generated text under QEMU.
TTEST   := $(BUILD)/test/tok_test
REF_A64 := $(BUILD)/test/run_ref_a64
$(TTEST): tests/harness/tok_test.c tests/harness/llm_api.h tests/harness/runc_ref.h \
          tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o $(LIB_OBJ)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -ffp-contract=off -mcpu=$(CPU) -I tests/harness \
	    -o $@ tests/harness/tok_test.c tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o $(LIB_OBJ) -lm

# Generation with a failing clock (review M03-01): the production objects, every
# clock_gettime call routed through a C stub by the linker.
GTEST := $(BUILD)/test/gen_test
$(GTEST): tests/harness/gen_test.c tests/harness/llm_api.h tests/harness/abi_probe.s $(LIB_OBJ)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -mcpu=$(CPU) -I tests/harness -Wl,--wrap=sys_clock_gettime \
	    -o $@ tests/harness/gen_test.c tests/harness/abi_probe.s $(LIB_OBJ)

# Ownership, failure sweep and signal policy (Milestone 4, review M03-04): the
# production objects, with mmap/munmap/openat/close/clock_gettime routed through
# tracking wrappers by the linker.
OTEST := $(BUILD)/test/own_test
OWN_WRAP := -Wl,--wrap=sys_mmap,--wrap=sys_munmap,--wrap=sys_openat,--wrap=sys_close,--wrap=sys_clock_gettime \
            -Wl,--wrap=sys_rt_sigaction,--wrap=sys_rt_sigprocmask
$(OTEST): tests/harness/own_test.c tests/harness/llm_api.h tests/harness/abi_probe.s $(LIB_OBJ)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -mcpu=$(CPU) -I tests/harness $(OWN_WRAP) \
	    -o $@ tests/harness/own_test.c tests/harness/abi_probe.s $(LIB_OBJ)

own: $(OTEST) $(BUILD)/test/models/.stamp
	timeout 600 $(QEMU) $(OTEST) $(MODEL) reference/llama2.c/tokenizer.bin $(BUILD)/test/models

$(REF_A64): $(REF_SRC)
	@mkdir -p $(dir $@)
	$(CC) -static -O2 -w -mcpu=$(CPU) -o $@ $(REF_SRC) -lm

tokens: $(TTEST) $(GTEST) $(BUILD)/test/models/.stamp
	timeout 900 $(QEMU) $(TTEST) reference/llama2.c/tokenizer.bin $(BUILD)/test/models
	timeout 300 $(QEMU) $(GTEST) $(BUILD)/test/models

kernels: $(KTEST) $(BUILD)/test/models/.stamp
	timeout 2400 $(QEMU) $(KTEST) $(MODEL) $(BUILD)/test/models reference/llama2.c/tokenizer.bin \
	    tests/fixtures/reference/greedy_stdout.txt $(M6_PROMPTS)

# ---- Milestone 5: scalar-reference build (test-only; PLAN.md, Milestone 5, decision 1) ----
# tests/oracle/*_scalar.s are the scalar kernels as approved in Milestone 4, kept under
# their original symbol names. They are linked only into kernel_test_scalar and
# arm-llm-scalar, in place of the production kernels.o / attention.o, so the complete
# Milestone 2 suite and the pinned reference fixture keep proving the pipeline matches
# run.c exactly while the production kernels change. Never part of the production binary.
SCALAR_APPROVED := a7a12af
SCALAR_KOBJ := $(BUILD)/scalar/kernels.o $(BUILD)/scalar/attention.o
SCALAR_OBJ  := $(filter-out $(BUILD)/obj/kernels.o $(BUILD)/obj/attention.o,$(LIB_OBJ)) $(SCALAR_KOBJ)
KTEST_SCALAR := $(BUILD)/test/kernel_test_scalar
SCALAR_BIN  := $(BUILD)/test/arm-llm-scalar

$(BUILD)/scalar/%.o: tests/oracle/%_scalar.s $(INC) $(MM_STAMP)
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

$(KTEST_SCALAR): tests/harness/kernel_test.c tests/harness/llm_api.h tests/harness/runc_ref.h \
                 tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o $(SCALAR_OBJ)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -ffp-contract=off -mcpu=$(CPU) -I tests/harness \
	    -o $@ tests/harness/kernel_test.c tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o $(SCALAR_OBJ) -lm

$(SCALAR_BIN): $(SCALAR_OBJ) $(BUILD)/obj/main.o
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) -o $@ $^

# Review M05-10: the production objects with every llm_forward call counted
# (tests/bench/count_forward.s, test-only). Used by tools/count_engine_calls.sh to certify
# how many positions a workload executes in the engine itself.
COUNT_BIN := $(BUILD)/test/arm-llm-count
$(BUILD)/test/count_forward.o: tests/bench/count_forward.s $(INC) $(MM_STAMP)
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<
$(COUNT_BIN): $(LIB_OBJ) $(BUILD)/obj/main.o $(BUILD)/test/count_forward.o
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) --wrap=llm_forward --wrap=sys_exit_group -o $@ $^

# Provenance: the oracles must stay byte-identical to the approved Milestone 4 sources.
scalar-provenance:
	@for k in kernels attention; do \
	    git show $(SCALAR_APPROVED):src/asm/$$k.s | tr -d '\r' | cmp -s - <(tr -d '\r' < tests/oracle/$${k}_scalar.s) \
	        || { echo "tests/oracle/$${k}_scalar.s differs from src/asm/$$k.s at $(SCALAR_APPROVED)" >&2; exit 1; }; \
	done; echo "scalar oracles identical to the approved Milestone 4 kernels ($(SCALAR_APPROVED))"

scalar: scalar-provenance $(KTEST_SCALAR) $(SCALAR_BIN) $(BUILD)/test/models/.stamp
	timeout 2400 $(QEMU) $(KTEST_SCALAR) $(MODEL) $(BUILD)/test/models reference/llama2.c/tokenizer.bin \
	    tests/fixtures/reference/greedy_stdout.txt $(M6_PROMPTS)
	@bash tools/check_fixture_cmd.sh --self-test
	@bash tools/check_fixture_cmd.sh tests/fixtures/reference/greedy_stdout.txt \
	    $(QEMU) $(SCALAR_BIN) $(MODEL) -z reference/llama2.c/tokenizer.bin -t 0 -n 64 -i "Once upon a time" \
	    && echo "scalar CLI exits 0 and reproduces the pinned reference fixture byte for byte"

# Fault injection: the production objects minus sys.o, linked against fake syscalls.
FAULT_OBJ := $(filter-out $(BUILD)/obj/sys.o,$(LIB_OBJ))
$(FAULT): tests/harness/fault_test.c tests/harness/misalign.s tests/harness/llm_api.h $(FAULT_OBJ)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -mcpu=$(CPU) -I tests/harness \
	    -o $@ tests/harness/fault_test.c tests/harness/misalign.s $(FAULT_OBJ)

$(RSSPROBE): tests/harness/rss_probe.c tests/harness/llm_api.h $(LIB_OBJ)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -Wall -Wextra -Werror -mcpu=$(CPU) -I tests/harness \
	    -o $@ tests/harness/rss_probe.c $(LIB_OBJ)

$(BUILD)/test/models/.stamp: tools/gen_test_models.py $(MODEL) reference/llama2.c/tokenizer.bin
	python3 tools/gen_test_models.py $(MODEL) $(BUILD)/test/models
	@touch $@

isa: $(BIN)
	@bash tools/check_isa.sh --self-test
	@bash tools/check_isa.sh $(BIN) src/asm

unit: $(HARNESS) $(FAULT) $(BUILD)/test/models/.stamp
	timeout 600 $(QEMU) $(HARNESS) $(MODEL) $(BUILD)/test/models
	timeout 300 $(QEMU) $(FAULT) $(MODEL) $(BUILD)/test/models

cli: $(BIN) $(REF_A64) $(BUILD)/test/models/.stamp
	@bash tests/cli/run_cli_tests.sh $(BIN) $(MODEL) $(BUILD)/test/models

rss: $(RSSPROBE) $(BIN)
	@bash tools/measure_rss.sh $(RSSPROBE) $(BIN) $(MODEL)

# Milestone 5 review: build-parameter transitions (M05-03), the variant gate (M05-02) and
# the dev benchmark's input checks (M05-06).
mm-params-test:
	@bash tools/check_mm_params.sh --self-test
	@bash tools/check_mm_params.sh
	@bash tools/mm_variants.sh selftest

# Round 2 of the Milestone 5 review adds: count tools that fail on a bad exit or count
# (M05-09), the board launcher's controls against a fake board, with planted defects
# (M05-09, M05-11), and the engine's own forward-call count on the certified long
# workload (M05-10).
devtools: $(COUNT_BIN)
	@bash tools/check_stream_read.sh
	@python3 tools/ab_summary.py --self-test
	@bash tools/count_positions.sh --self-test
	@bash tools/count_engine_calls.sh --self-test
	@bash tools/check_pi_ab_run.sh
	@bash tools/check_pi_ab_run.sh --mutants
	@out=$$(COUNT_BIN_PREBUILT=1 bash tools/count_engine_calls.sh 255 "Lily and Tom went to the big forest") \
	    || { echo "FAIL: engine forward-call count failed" >&2; exit 1; }; \
	    echo "$$out"; \
	    case "$$out" in "engine_calls=255 steps=255 sha=38ea80d2b4487dfb "*) \
	        echo "certified long workload: the engine makes all 255 forward calls (positions 0..254)";; \
	    *) echo "FAIL: the certified workload no longer makes 255 engine forward calls" >&2; exit 1;; esac

# ---- Milestone 6: benchmark executables (test-only; PLAN.md, Milestone 6) ----
# Four single-threaded builds compared on the board, plus traced copies of each for the
# load / time-to-first-token breakdown. Nothing here is linked into build/arm-llm.
#   c-acc       pinned run.c, the REF_A64 recipe (the build the pinned fixture matches)
#   c-fast      pinned run.c, llama2.c's "runfast" recipe (-Ofast) plus -mcpu
#   asm-scalar  this engine with the frozen Milestone 4 kernels (SCALAR_BIN)
#   asm-neon    the production executable (BIN)
# *-trace: the C builds with tests/bench/run_trace.patch applied to a copy of the pinned
# blob (never the submodule; --fuzz=0, so it must apply exactly); the asm builds linked
# through tests/bench/trace_forward.s with ld --wrap.
M6           := $(BUILD)/bench/m6
C_ACC_FLAGS  := -static -O2 -w -mcpu=$(CPU)
C_FAST_FLAGS := -static -Ofast -w -mcpu=$(CPU)
TRACE_WRAP   := --wrap=llm_signals_init --wrap=llm_forward --wrap=llm_sample --wrap=sys_exit_group
M6_BINS := $(M6)/c-acc $(M6)/c-fast $(M6)/asm-scalar $(M6)/asm-neon \
           $(M6)/c-acc-trace $(M6)/c-fast-trace $(M6)/asm-scalar-trace $(M6)/asm-neon-trace

$(M6)/run_trace.c: $(REF_SRC) tests/bench/run_trace.patch
	@mkdir -p $(dir $@)
	patch --fuzz=0 -s -o $@ $(REF_SRC) < tests/bench/run_trace.patch
$(M6)/c-acc: $(REF_SRC)
	@mkdir -p $(dir $@)
	$(CC) $(C_ACC_FLAGS) -o $@ $(REF_SRC) -lm
$(M6)/c-fast: $(REF_SRC)
	@mkdir -p $(dir $@)
	$(CC) $(C_FAST_FLAGS) -o $@ $(REF_SRC) -lm
$(M6)/c-acc-trace: $(M6)/run_trace.c
	$(CC) $(C_ACC_FLAGS) -o $@ $< -lm
$(M6)/c-fast-trace: $(M6)/run_trace.c
	$(CC) $(C_FAST_FLAGS) -o $@ $< -lm
$(M6)/asm-scalar: $(SCALAR_BIN)
	@mkdir -p $(dir $@)
	cp $< $@
$(M6)/asm-neon: $(BIN)
	@mkdir -p $(dir $@)
	cp $< $@
$(BUILD)/test/trace_forward.o: tests/bench/trace_forward.s $(INC) $(MM_STAMP)
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<
$(M6)/asm-neon-trace: $(LIB_OBJ) $(BUILD)/obj/main.o $(BUILD)/test/trace_forward.o
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) $(TRACE_WRAP) -o $@ $^
$(M6)/asm-scalar-trace: $(SCALAR_OBJ) $(BUILD)/obj/main.o $(BUILD)/test/trace_forward.o
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) $(TRACE_WRAP) -o $@ $^

# Builds everything and records how: compiler, flags, SHA-256 and size of every
# executable. c-acc must be byte-identical to REF_A64, the reference the suites use.
bench-bins: $(M6_BINS) $(REF_A64)
	@cmp -s $(M6)/c-acc $(REF_A64) || { echo "FAIL: c-acc differs from $(REF_A64)" >&2; exit 1; }
	@{ echo "# Milestone 6 benchmark executables"; \
	   echo "compiler: $$($(CC) --version | head -1)"; \
	   echo "assembler: $$($(AS) --version | head -1)"; \
	   echo "c-acc flags: $(C_ACC_FLAGS)"; echo "c-fast flags: $(C_FAST_FLAGS)"; \
	   echo "asm trace wrap: $(TRACE_WRAP)"; \
	   echo "reference: $(REF_COMMIT)"; \
	   echo "matmul: MM_ACC=$(MM_ACC) MM_UNROLL=$(MM_UNROLL) MM_ROWS=$(MM_ROWS) MM_PF=$(MM_PF)"; \
	   cd $(M6) && sha256sum $(notdir $(M6_BINS)) && stat -c '%n %s bytes' $(notdir $(M6_BINS)); \
	 } > $(M6)/BUILDINFO.txt
	@cat $(M6)/BUILDINFO.txt

# Under QEMU (function only, never timing): every build on every workload; traced stdout
# equals unmodified stdout; traces complete and consistent; positions counted.
bench-check: bench-bins
	@bash tools/m6_qemu_check.sh $(M6) $(MODEL) reference/llama2.c/tokenizer.bin $(M6_PROMPTS) \
	    tests/fixtures/reference/greedy_stdout.txt

# The harnesses linked through the trace wrapper: every wrapped llm_forward and llm_sample
# call still passes the ABI probe (callee-saved registers, stack) and the numerical and
# sampler checks. Quick mode for the kernels; the full tokenizer/sampler suite.
KTEST_TRACE := $(BUILD)/test/kernel_test_trace
TTEST_TRACE := $(BUILD)/test/tok_test_trace
# The same four wraps as the traced executables (the wrapper object refers to all four
# __real_ symbols); the harnesses call llm_forward and llm_sample.
HARNESS_WRAP := -Wl,--wrap=llm_signals_init,--wrap=llm_forward,--wrap=llm_sample,--wrap=sys_exit_group
$(KTEST_TRACE): tests/harness/kernel_test.c tests/harness/llm_api.h tests/harness/runc_ref.h \
                tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o $(LIB_OBJ) $(BUILD)/test/trace_forward.o $(MM_STAMP)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -ffp-contract=off -mcpu=$(CPU) -I tests/harness \
	    -DMM_ACC=$(MM_ACC) $(HARNESS_WRAP) \
	    -o $@ tests/harness/kernel_test.c tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o \
	    $(LIB_OBJ) $(BUILD)/test/trace_forward.o -lm
$(TTEST_TRACE): tests/harness/tok_test.c tests/harness/llm_api.h tests/harness/runc_ref.h \
                tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o $(LIB_OBJ) $(BUILD)/test/trace_forward.o
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -ffp-contract=off -mcpu=$(CPU) -I tests/harness $(HARNESS_WRAP) \
	    -o $@ tests/harness/tok_test.c tests/harness/abi_probe.s $(BUILD)/test/runc_ref.o \
	    $(LIB_OBJ) $(BUILD)/test/trace_forward.o -lm
trace-abi: $(KTEST_TRACE) $(TTEST_TRACE) $(BUILD)/test/models/.stamp
	KTEST_QUICK=1 timeout 1200 $(QEMU) $(KTEST_TRACE) $(MODEL) $(BUILD)/test/models reference/llama2.c/tokenizer.bin \
	    tests/fixtures/reference/greedy_stdout.txt
	timeout 900 $(QEMU) $(TTEST_TRACE) reference/llama2.c/tokenizer.bin $(BUILD)/test/models
	@echo "trace wrapper: the kernel and sampler harnesses pass with every llm_forward / llm_sample call wrapped"

# Milestone 6 dev tools: the trace parser and summary refusals, and the board session
# tooling against a fake board, with planted defects.
m6-devtools:
	@python3 tools/m6_summary.py --self-test
	@bash tools/check_pi_m6.sh
	@bash tools/check_pi_m6.sh --mutants

test: smoke gate fixture isa unit kernels scalar tokens own cli rss mm-params-test devtools \
      trace-abi m6-devtools bench-check

clean:
	rm -rf $(BUILD)
