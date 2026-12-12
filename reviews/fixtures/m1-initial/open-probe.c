#include <stdint.h>
#include <stdio.h>
extern uint64_t llm_model_open(const char *, void *);
int main(int argc, char **argv) { uint64_t model[25] = {0}; if(argc != 2) return 2; uint64_t r = llm_model_open(argv[1], model); fprintf(stderr, "status=%llu\n", (unsigned long long)r); return r ? 1 : 0; }
