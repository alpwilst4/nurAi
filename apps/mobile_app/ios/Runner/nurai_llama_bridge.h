#ifndef NURAI_LLAMA_BRIDGE_H
#define NURAI_LLAMA_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

/// Runs constrained GBNF completion on a GGUF model and returns a heap-allocated UTF-8 string
/// (caller must release with `nurai_llama_free_string`), or NULL on error.
const char* nurai_llama_run_gbnf(
    const char* model_path,
    const char* prompt,
    const char* gbnf_grammar,
    int max_tokens,
    int context_tokens,
    double temperature);

void nurai_llama_free_string(const char* ptr);
void nurai_llama_cancel(void);

/// Optional C ABI embedder hook for compiled native sentence-embedding XCFrameworks.
/// Returns number of floats written to `out_values`, or <= 0 on failure.
int nurai_embed_float32(
    const char* model_revision,
    const char* input_text,
    float* out_values,
    int target_dimensions);

#ifdef __cplusplus
}
#endif

#endif  // NURAI_LLAMA_BRIDGE_H
