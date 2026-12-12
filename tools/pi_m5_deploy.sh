#!/bin/bash
# Runs in WSL from the repository root. Builds the production and debug binaries and the
# test-only roofline probe, and copies them with the model, tokenizer and bench script to
# ~/m5 on the Pi (ssh alias "pi"). Nothing outside ~/m5 is touched on the board.
set -eu
PI=${PI:-pi}
make build debug >/dev/null
mkdir -p build/bench
aarch64-linux-gnu-gcc -static -O2 -mcpu=cortex-a53 -o build/bench/stream_read tests/bench/stream_read.c
ssh "$PI" 'mkdir -p ~/m5'
scp -q build/arm-llm "$PI":~/m5/arm-llm
scp -q build/debug/arm-llm "$PI":~/m5/arm-llm-debug
tr -d '\r' < tools/pi_bench.sh > build/bench/pi_bench.sh   # no CRLF on the board
scp -q build/bench/stream_read build/bench/pi_bench.sh "$PI":~/m5/
scp -q reference/stories15M.bin reference/llama2.c/tokenizer.bin "$PI":~/m5/
ssh "$PI" 'chmod +x ~/m5/arm-llm ~/m5/arm-llm-debug ~/m5/stream_read ~/m5/pi_bench.sh; cd ~/m5 && sha256sum arm-llm arm-llm-debug stories15M.bin tokenizer.bin'
sha256sum build/arm-llm build/debug/arm-llm
