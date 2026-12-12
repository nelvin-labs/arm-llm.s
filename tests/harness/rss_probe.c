/* Dev-only memory probe: loads the model with the production loader, allocates the run
 * state at the full context length, then touches every weight page (read) and every state
 * page (write), so that peak RSS approximates a forward pass's working set. */
#include <stdio.h>

#include "llm_api.h"

int main(int argc, char **argv) {
    LlmModel m;
    LlmState s;
    if (argc != 2) return 2;
    if (llm_model_open(argv[1], &m) != LLM_OK) return 1;
    if (llm_state_alloc(&m, m.seq_len, &s) != LLM_OK) return 1;
    volatile uint64_t sum = 0;
    for (uint64_t off = 0; off < m.file_size; off += 4096) sum += m.map_base[off];
    for (uint64_t off = 0; off < s.arena.size; off += 4096) s.arena.base[off] = 1;
    printf("touched weights=%llu bytes state=%llu bytes (checksum %llu)\n",
           (unsigned long long)m.file_size, (unsigned long long)s.arena.size,
           (unsigned long long)sum);
    return 0;
}
