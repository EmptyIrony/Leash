#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "../Vendor/sherpa-onnx/c-api.h"

typedef const SherpaOnnxOfflineRecognizer *(*fn_create_t)(const SherpaOnnxOfflineRecognizerConfig *);
typedef void (*fn_destroy_t)(const SherpaOnnxOfflineRecognizer *);
typedef const SherpaOnnxOfflineStream *(*fn_create_stream_t)(const SherpaOnnxOfflineRecognizer *);
typedef void (*fn_destroy_stream_t)(const SherpaOnnxOfflineStream *);
typedef void (*fn_accept_t)(const SherpaOnnxOfflineStream *, int32_t, const float *, int32_t);
typedef void (*fn_decode_t)(const SherpaOnnxOfflineRecognizer *, const SherpaOnnxOfflineStream *);
typedef const SherpaOnnxOfflineRecognizerResult *(*fn_result_t)(const SherpaOnnxOfflineStream *);
typedef void (*fn_destroy_result_t)(const SherpaOnnxOfflineRecognizerResult *);

static void *g_lib = NULL;
static fn_create_t g_create = NULL;
static fn_destroy_t g_destroy = NULL;
static fn_create_stream_t g_create_stream = NULL;
static fn_destroy_stream_t g_destroy_stream = NULL;
static fn_accept_t g_accept = NULL;
static fn_decode_t g_decode = NULL;
static fn_result_t g_result = NULL;
static fn_destroy_result_t g_destroy_result = NULL;

int32_t leash_sv_load_runtime(const char *dylib_path) {
    if (g_lib != NULL && g_create != NULL) {
        return 1;
    }
    if (dylib_path == NULL || dylib_path[0] == '\0') {
        return 0;
    }
    void *h = dlopen(dylib_path, RTLD_NOW | RTLD_LOCAL);
    if (!h) {
        return 0;
    }
    fn_create_t f_create = (fn_create_t)dlsym(h, "SherpaOnnxCreateOfflineRecognizer");
    fn_destroy_t f_destroy = (fn_destroy_t)dlsym(h, "SherpaOnnxDestroyOfflineRecognizer");
    fn_create_stream_t f_cs = (fn_create_stream_t)dlsym(h, "SherpaOnnxCreateOfflineStream");
    fn_destroy_stream_t f_ds = (fn_destroy_stream_t)dlsym(h, "SherpaOnnxDestroyOfflineStream");
    fn_accept_t f_acc = (fn_accept_t)dlsym(h, "SherpaOnnxAcceptWaveformOffline");
    fn_decode_t f_dec = (fn_decode_t)dlsym(h, "SherpaOnnxDecodeOfflineStream");
    fn_result_t f_res = (fn_result_t)dlsym(h, "SherpaOnnxGetOfflineStreamResult");
    fn_destroy_result_t f_dres = (fn_destroy_result_t)dlsym(h, "SherpaOnnxDestroyOfflineRecognizerResult");

    if (!f_create || !f_destroy || !f_cs || !f_ds || !f_acc || !f_dec || !f_res || !f_dres) {
        dlclose(h);
        return 0;
    }

    g_lib = h;
    g_create = f_create;
    g_destroy = f_destroy;
    g_create_stream = f_cs;
    g_destroy_stream = f_ds;
    g_accept = f_acc;
    g_decode = f_dec;
    g_result = f_res;
    g_destroy_result = f_dres;
    return 1;
}

void *leash_sv_create(const char *model_path, const char *tokens_path, const char *language, int32_t num_threads) {
    if (!g_create || !model_path || !tokens_path) {
        return NULL;
    }
    SherpaOnnxOfflineRecognizerConfig cfg;
    memset(&cfg, 0, sizeof(cfg));

    cfg.feat_config.sample_rate = 16000;
    cfg.feat_config.feature_dim = 80;

    cfg.model_config.sense_voice.model = model_path;
    cfg.model_config.sense_voice.language = (language && language[0] != '\0') ? language : "auto";
    cfg.model_config.sense_voice.use_itn = 1;
    cfg.model_config.tokens = tokens_path;
    cfg.model_config.num_threads = num_threads > 0 ? num_threads : 4;
    cfg.model_config.debug = 0;
    cfg.model_config.provider = "cpu";
    cfg.decoding_method = "greedy_search";
    cfg.max_active_paths = 4;

    return (void *)g_create(&cfg);
}

char *leash_sv_transcribe(void *handle, const float *samples, int32_t num_samples, int32_t sample_rate) {
    if (!handle || !samples || num_samples <= 0 || !g_create_stream || !g_decode) {
        return NULL;
    }
    const SherpaOnnxOfflineRecognizer *rec = (const SherpaOnnxOfflineRecognizer *)handle;
    const SherpaOnnxOfflineStream *stream = g_create_stream(rec);
    if (!stream) {
        return NULL;
    }
    g_accept(stream, sample_rate > 0 ? sample_rate : 16000, samples, num_samples);
    g_decode(rec, stream);

    const SherpaOnnxOfflineRecognizerResult *res = g_result(stream);
    char *copy = NULL;
    if (res && res->text) {
        copy = strdup(res->text);
    }
    if (res) {
        g_destroy_result(res);
    }
    g_destroy_stream(stream);
    return copy;
}

void leash_sv_free_string(char *s) {
    if (s) {
        free(s);
    }
}

void leash_sv_destroy(void *handle) {
    if (handle && g_destroy) {
        g_destroy((const SherpaOnnxOfflineRecognizer *)handle);
    }
}
