#include <llama.h>
#include <algorithm>
#include <cmath>
#include <unistd.h>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <vector>
#include <stdexcept>

bool llama_set_embeddings_layer_inp_attn(llama_context *, bool);

static void ensure(bool ok) {
    if (!ok)
        throw std::runtime_error("Invalid feature capture");
}

static int capture(const char *file) {
    constexpr int length = 197, total = 210;
    std::vector<llama_token> input(total);
    ensure(fread(input.data(), sizeof(llama_token), length, stdin) == length);
    for (int i = 0; i < length; ++i)
        ensure(input[i] >= 0 && input[i] < 248320);
    auto mp = llama_model_default_params();
    mp.n_gpu_layers = 0;
    mp.load_mode = LLAMA_LOAD_MODE_MMAP;
    mp.load_mtp = false;
    std::unique_ptr<llama_model, decltype(&llama_model_free)> model(llama_model_load_from_file(file, mp),
                                                                    llama_model_free);
    ensure(model && llama_model_n_embd(model.get()) == 2048 && llama_model_n_embd_out(model.get()) == 8192);
    ensure(llama_model_n_layer(model.get()) >= 37);
    auto opt = llama_context_default_params();
    opt.n_ctx = 512;
    opt.n_batch = 512;
    opt.n_ubatch = 512;
    opt.n_threads = 6;
    opt.n_threads_batch = 6;
    opt.offload_kqv = false;
    std::unique_ptr<llama_context, decltype(&llama_free)> ctx(llama_init_from_model(model.get(), opt),
                                                              llama_free);
    ensure(bool(ctx));
    const int layers[] = {20, 24, 28, 32, 36};
    for (int layer : layers)
        llama_set_embeddings_layer_inp(ctx.get(), layer, true);
    ensure(llama_set_embeddings_layer_inp_attn(ctx.get(), true));
    std::unique_ptr<llama_batch_ext, decltype(&llama_batch_ext_free)> batch(llama_batch_ext_init(ctx.get()),
                                                                            llama_batch_ext_free);
    ensure(bool(batch));
    const char label[] = "attn_input";
    ensure(fwrite(label, 1, sizeof(label) - 1, stdout) == sizeof(label) - 1);
    ensure(fwrite(layers, sizeof(int), 5, stdout) == 5);
    auto size = llama_vocab_n_tokens(llama_model_get_vocab(model.get()));
    ensure(size <= 248320 && size > 248046);
    for (int i = 0; i < total;) {
        int count = i ? 1 : length;
        llama_batch_ext_clear(batch.get());
        for (int k = 0; k < count; ++k) {
            int pos = i + k;
            int idx = llama_batch_ext_add_token(batch.get(), 0, input[pos]);
            ensure(idx == k && llama_batch_ext_set_pos(batch.get(), idx, &pos));
            ensure(llama_batch_ext_set_output_logits(batch.get(), idx, true));
        }
        ensure(llama_process(ctx.get(), LLAMA_PROCESS_TYPE_DECODE, batch.get()) == 0);
        llama_synchronize(ctx.get());
        float *scores = llama_get_logits_ith(ctx.get(), -1);
        ensure(scores && std::all_of(scores, scores + size, [](float x) { return std::isfinite(x); }));
        int token = int(std::max_element(scores, scores + size) - scores);
        ensure(fwrite(&token, sizeof(token), 1, stdout) == 1);
        for (int layer : layers) {
            auto values = llama_get_embeddings_layer_inp(ctx.get(), layer);
            ensure(values &&
                   std::all_of(values, values + count * 2048, [](float x) { return std::isfinite(x); }));
            ensure(fwrite(values, sizeof(float), count * 2048, stdout) == size_t(count * 2048));
        }
        ensure(fflush(stdout) == 0);
        if (token == 248044 || token == 248046)
            break;
        if (i + count < total) {
            ensure(getchar() == 'N');
            input[i + count] = token;
        }
        i += count;
    }
    return 0;
}

int main(int argc, char **argv) {
    static_assert(sizeof(llama_token) == 4 && sizeof(int) == 4 && sizeof(float) == 4);
    if (argc != 2 || isatty(fileno(stdout)) || isatty(fileno(stdin)))
        return 2;
    try {
        llama_backend_init();
        int code = capture(argv[1]);
        llama_backend_free();
        return code;
    } catch (const std::exception &error) {
        std::fprintf(stderr, "%s\n", error.what());
        return 1;
    }
}
