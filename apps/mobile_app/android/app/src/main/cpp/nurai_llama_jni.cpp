#include <jni.h>

#include <atomic>
#include <string>

#ifdef NURAI_HAS_LLAMA_CPP
#include "llama.h"
#include <vector>
#endif

namespace {
std::atomic<bool> g_cancel_requested{false};

void throw_java_illegal_state(JNIEnv* env, const char* message) {
  jclass cls = env->FindClass("java/lang/IllegalStateException");
  if (cls != nullptr) {
    env->ThrowNew(cls, message);
  }
}

std::string jstring_to_utf8(JNIEnv* env, jstring value) {
  if (value == nullptr) return {};
  const char* chars = env->GetStringUTFChars(value, nullptr);
  if (chars == nullptr) return {};
  std::string out(chars);
  env->ReleaseStringUTFChars(value, chars);
  return out;
}
}  // namespace

extern "C" JNIEXPORT jstring JNICALL
Java_com_nurai_nurai_1mobile_LlamaCppJniBridge_nativeRunGbnf(
    JNIEnv* env,
    jobject /* thiz */,
    jstring j_model_path,
    jstring j_prompt,
    jstring j_gbnf_grammar,
    jint max_tokens,
    jint context_tokens,
    jdouble temperature) {
  g_cancel_requested.store(false);
  const std::string model_path = jstring_to_utf8(env, j_model_path);
  const std::string prompt = jstring_to_utf8(env, j_prompt);
  const std::string grammar = jstring_to_utf8(env, j_gbnf_grammar);
  (void)max_tokens;
  (void)context_tokens;
  (void)temperature;
  (void)prompt;
  (void)grammar;

#ifdef NURAI_HAS_LLAMA_CPP
  llama_backend_init();
  llama_model_params mparams = llama_model_default_params();
  llama_model* model = llama_model_load_from_file(model_path.c_str(), mparams);
  if (model == nullptr) {
    throw_java_illegal_state(env, "Failed to load GGUF model from disk.");
    return nullptr;
  }

  llama_context_params cparams = llama_context_default_params();
  cparams.n_ctx = static_cast<uint32_t>(context_tokens > 0 ? context_tokens : 2048);
  llama_context* ctx = llama_init_from_model(model, cparams);
  if (ctx == nullptr) {
    llama_model_free(model);
    throw_java_illegal_state(env, "Failed to create llama.cpp context.");
    return nullptr;
  }

  const llama_vocab* vocab = llama_model_get_vocab(model);
  std::vector<llama_token> tokens(prompt.size() + 8);
  const int n_prompt = llama_tokenize(
      vocab, prompt.c_str(), static_cast<int32_t>(prompt.size()),
      tokens.data(), static_cast<int32_t>(tokens.size()), true, true);
  if (n_prompt < 0) {
    llama_free(ctx);
    llama_model_free(model);
    throw_java_illegal_state(env, "Failed to tokenize prompt.");
    return nullptr;
  }
  tokens.resize(static_cast<size_t>(n_prompt));

  llama_sampler* sampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
  if (!grammar.empty()) {
    llama_sampler_chain_add(sampler, llama_sampler_init_grammar(vocab, grammar.c_str(), "root"));
  }
  llama_sampler_chain_add(
      sampler, temperature <= 0.0 ? llama_sampler_init_greedy()
                                  : llama_sampler_init_temp(static_cast<float>(temperature)));

  llama_batch batch = llama_batch_get_one(tokens.data(), static_cast<int32_t>(tokens.size()));
  std::string output;
  for (int i = 0; i < max_tokens; ++i) {
    if (g_cancel_requested.load()) break;
    if (llama_decode(ctx, batch) != 0) break;
    const llama_token next_tok = llama_sampler_sample(sampler, ctx, -1);
    if (llama_vocab_is_eog(vocab, next_tok)) break;
    char piece[256];
    const int n = llama_token_to_piece(vocab, next_tok, piece, sizeof(piece), 0, true);
    if (n > 0) output.append(piece, static_cast<size_t>(n));
    llama_token single = next_tok;
    batch = llama_batch_get_one(&single, 1);
  }

  llama_sampler_free(sampler);
  llama_free(ctx);
  llama_model_free(model);
  return env->NewStringUTF(output.c_str());
#else
  (void)model_path;
  throw_java_illegal_state(
      env,
      "libnurai_llama.so compiled without NURAI_HAS_LLAMA_CPP; pass -PnuraiLlamaCppDir=<path>.");
  return nullptr;
#endif
}

extern "C" JNIEXPORT void JNICALL
Java_com_nurai_nurai_1mobile_LlamaCppJniBridge_nativeCancel(
    JNIEnv* /* env */,
    jobject /* thiz */) {
  g_cancel_requested.store(true);
}
