// Folio Pico Android JNI bridge. ONNX Runtime headers: Microsoft, MIT (see include notices).
#include <jni.h>
#include <unordered_map>
#include "pico_engine.h"

namespace {
using folio::pico::Engine;
std::mutex engines_mutex;
std::atomic<jlong> next_id{1};
std::unordered_map<jlong,std::shared_ptr<Engine>> engines;
std::shared_ptr<Engine> get(jlong id) {
    std::lock_guard<std::mutex> lock(engines_mutex);
    auto found=engines.find(id);
    if(found==engines.end()) throw std::runtime_error("Pico engine is closed.");
    return found->second;
}
void error(JNIEnv* env,const std::exception& e) {env->ThrowNew(env->FindClass("java/lang/IllegalStateException"),e.what());}
}

extern "C" JNIEXPORT jlong JNICALL Java_app_folio_reader_PicoNative_open(JNIEnv* env,jobject,jstring folder,jint threads) {
    try {
        if(threads<1 || threads>8) throw std::runtime_error("Unsupported Pico thread count.");
        const char* raw=env->GetStringUTFChars(folder,nullptr);
        std::string path(raw); env->ReleaseStringUTFChars(folder,raw);
        auto engine=std::make_shared<Engine>(path,threads);
        auto id=next_id.fetch_add(1);
        std::lock_guard<std::mutex> lock(engines_mutex); engines[id]=engine; return id;
    } catch(const std::exception& e) {error(env,e);return 0;}
}
extern "C" JNIEXPORT jlong JNICALL Java_app_folio_reader_PicoNative_openPlapre3(JNIEnv* env,jobject,jstring folder,jint threads) {
    try {
        if(sizeof(void*)!=8) throw std::runtime_error("Plapre 3 needs a 64-bit Android device.");
        if(threads<1 || threads>8) throw std::runtime_error("Unsupported Plapre 3 thread count.");
        const char* raw=env->GetStringUTFChars(folder,nullptr);
        std::string path(raw);env->ReleaseStringUTFChars(folder,raw);
        auto engine=std::make_shared<Engine>(path,threads,true);
        auto id=next_id.fetch_add(1);
        std::lock_guard<std::mutex> lock(engines_mutex);engines[id]=engine;return id;
    } catch(const std::exception& e) {error(env,e);return 0;}
}
extern "C" JNIEXPORT jfloatArray JNICALL Java_app_folio_reader_PicoNative_generate(JNIEnv* env,jobject,jlong id,jintArray prompt,jfloatArray prefix,jfloatArray speaker,jint eos,jint audio_start,jint seed,jobject cancellation,jlong expected) {
    try {
        auto engine=get(id);
        if(static_cast<size_t>(env->GetArrayLength(prefix))!=engine->hidden || env->GetArrayLength(speaker)!=128 || env->GetArrayLength(prompt)>512 || eos!=0 || audio_start!=8002)
            throw std::runtime_error("Pico input configuration is invalid.");
        std::vector<int> tokens(env->GetArrayLength(prompt)); std::vector<float> projected(engine->hidden),voice(128);
        env->GetIntArrayRegion(prompt,0,tokens.size(),tokens.data());
        env->GetFloatArrayRegion(prefix,0,engine->hidden,projected.data()); env->GetFloatArrayRegion(speaker,0,128,voice.data());
        auto counter_class=env->GetObjectClass(cancellation);
        auto counter_get=env->GetMethodID(counter_class,"get","()J");
        if(!counter_get) throw std::runtime_error("Pico cancellation counter is unavailable.");
        auto audio=engine->generate(tokens,projected,voice,eos,audio_start,static_cast<uint32_t>(seed),
            [&] {return env->CallLongMethod(cancellation,counter_get)!=expected;});
        auto result=env->NewFloatArray(audio.size());
        if(result) env->SetFloatArrayRegion(result,0,audio.size(),audio.data());
        return result;
    } catch(const std::exception& e) {error(env,e);return nullptr;}
}
extern "C" JNIEXPORT void JNICALL Java_app_folio_reader_PicoNative_cancel(JNIEnv*,jobject,jlong id) {
    try {auto engine=get(id);engine->cancelled.store(true);engine->run_options.SetTerminate();} catch(...) {}
}
extern "C" JNIEXPORT jlongArray JNICALL Java_app_folio_reader_PicoNative_profile(JNIEnv* env,jobject,jlong id) {
    try {
        auto engine=get(id);std::lock_guard<std::mutex> lock(engine->profile_mutex);
        auto result=env->NewLongArray(engine->last_profile.size());
        if(result) env->SetLongArrayRegion(result,0,engine->last_profile.size(),engine->last_profile.data());
        return result;
    }catch(const std::exception& e){error(env,e);return nullptr;}
}
extern "C" JNIEXPORT void JNICALL Java_app_folio_reader_PicoNative_close(JNIEnv*,jobject,jlong id) {
    std::lock_guard<std::mutex> lock(engines_mutex);engines.erase(id);
}
