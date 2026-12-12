# Run from WSL Ubuntu (see README.md). Production code is assembled and linked with
# GNU binutils only; C appears solely in the test harness under tests/.

AS      := aarch64-linux-gnu-as
LD      := aarch64-linux-gnu-ld
CC      := aarch64-linux-gnu-gcc
CPU     := cortex-a53
QEMU    := qemu-aarch64 -cpu $(CPU)
BUILD   := build

ASFLAGS := -mcpu=$(CPU) -I src/asm/include
LIB_SRC := sys io str arith arena model state
LIB_OBJ := $(LIB_SRC:%=$(BUILD)/obj/%.o)
DBG_OBJ := $(LIB_SRC:%=$(BUILD)/dbg/%.o) $(BUILD)/dbg/main.o
INC     := src/asm/include/defs.inc

BIN     := $(BUILD)/arm-llm
DBG_BIN := $(BUILD)/debug/arm-llm
HARNESS := $(BUILD)/test/harness
RSSPROBE:= $(BUILD)/test/rss_probe
MODEL   := reference/stories15M.bin

.PHONY: all build debug smoke isa test unit cli rss clean

all: build

build: $(BIN)
debug: $(DBG_BIN)

$(BUILD)/obj/%.o: src/asm/%.s $(INC)
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

$(BUILD)/dbg/%.o: src/asm/%.s $(INC)
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -g -o $@ $<

$(BIN): $(LIB_OBJ) $(BUILD)/obj/main.o
	$(LD) -static -o $@ $^

$(DBG_BIN): $(DBG_OBJ)
	@mkdir -p $(dir $@)
	$(LD) -static -o $@ $^

# ---- Milestone 0 smoke test ----
$(BUILD)/smoke.o: src/asm/smoke/smoke.s
	@mkdir -p $(BUILD)
	$(AS) -mcpu=$(CPU) -o $@ $<

$(BUILD)/smoke: $(BUILD)/smoke.o
	$(LD) -static -o $@ $^

smoke: $(BUILD)/smoke
	@bash tools/run_smoke_test.sh

# ---- Test harness (dev-only C linked against the production objects) ----
$(HARNESS): tests/harness/test_main.c tests/harness/llm_api.h tests/harness/abi_probe.s $(LIB_OBJ)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -g -Wall -Wextra -Werror -mcpu=$(CPU) \
	    -I tests/harness -isystem reference/llama2.c \
	    -o $@ tests/harness/test_main.c tests/harness/abi_probe.s $(LIB_OBJ) -lm

$(RSSPROBE): tests/harness/rss_probe.c tests/harness/llm_api.h $(LIB_OBJ)
	@mkdir -p $(dir $@)
	$(CC) -static -O1 -Wall -Wextra -Werror -mcpu=$(CPU) -I tests/harness \
	    -o $@ tests/harness/rss_probe.c $(LIB_OBJ)

$(BUILD)/test/models/.stamp: tools/gen_test_models.py $(MODEL)
	python3 tools/gen_test_models.py $(MODEL) $(BUILD)/test/models
	@touch $@

isa: $(BIN)
	@bash tools/check_isa.sh $(BIN) src/asm

unit: $(HARNESS) $(BUILD)/test/models/.stamp
	$(QEMU) $(HARNESS) $(MODEL) $(BUILD)/test/models

cli: $(BIN) $(BUILD)/test/models/.stamp
	@bash tests/cli/run_cli_tests.sh $(BIN) $(MODEL) $(BUILD)/test/models

rss: $(RSSPROBE) $(BIN)
	@python3 tools/measure_rss.py $(RSSPROBE) $(BIN) $(MODEL)

test: smoke isa unit cli

clean:
	rm -rf $(BUILD)
