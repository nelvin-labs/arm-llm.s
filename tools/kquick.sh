#!/bin/bash
# Quick kernel suites (KTEST_QUICK=1) for the production and scalar-reference builds.
# Run from WSL in the repository root after building build/test/kernel_test{,_scalar}.
rc=0
for t in kernel_test kernel_test_scalar; do
  KTEST_QUICK=1 timeout 900 qemu-aarch64 -cpu cortex-a53 "build/test/$t" reference/stories15M.bin \
    build/test/models reference/llama2.c/tokenizer.bin tests/fixtures/reference/greedy_stdout.txt \
    > "/tmp/kq_$t.log" 2>&1 || rc=1
  echo "== $t"
  grep -E 'build:|guarded|FAIL|kernel tests' "/tmp/kq_$t.log"
done
exit $rc
