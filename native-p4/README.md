# Folio Plapre 4 runtime

Android uses one to four passage workers and the streaming decoder from Kyutai Pocket TTS
v4.0.2 (5d508edee5daec438dbbed2c5714b55aaa49f751). The adapted modules in
src remove networking, voice cloning, the server and CLI. We load only the
two verified speaker states. The audio callback is internal. Folio queues
completed, filtered passages so cancellation, checkpoint offsets and playback
order use the existing reader protocol. Mid-passage playback while still
generating the same passage is not implemented.

The original syv.ai configs are embedded. Nano uses Q80F32 at load time,
full uses FP32 with the additional unconditioned pass and 2.0 guidance.
The FIR tables reproduce the 257-tap brightness curves in the syv.ai helper.
See CREDITS.txt and the included licenses. Presets are generated speech.
No external service is contacted during synthesis.

## Building the Android libraries
Use Rust stable with aarch64-linux-android and x86_64-linux-android targets,
and Android NDK r27. From a fresh checkout set CARGO_HOME to a local cache,
run cargo fetch, then python prepare_runtime.py. This patches the downloaded
xn 0.2.11 in a private local copy so the test can switch CPU pool widths.
The half 2.7.1 patch checks for AVX before using F16C on virtual x86 CPUs.
Each lane has a dedicated CPU pool per tested width. Decoder threads inherit
the caller's lane and width. A shared, immutable model serves several passage
states with separate noise generators and stop flags. The benchmark changes
the width between trials without reopening the verified model. Nano runs
on one lane. Worker limits apply immediately and restore one lane per 15
seconds under improved conditions. Cooldown survives benchmark rounds while
their reported reasons and limits are measured independently.

Full Plapre 4 can run on xn Vulkan in an optional dedicated Android process.
Use NDK shader-tools with glslc on PATH when building Rust. On Windows a
small device-local BAR heap falls back to coherent host-visible memory.
The GPU diagnostic checks a matrix product and loads the original model and
speaker states. CPU and Vulkan each run one warm-up and two timed sentences.
The diagnostic never changes the narration engine. If a driver fails, the
test times out or the process disconnects, CPU narration is still available.
On desktop run folio-p4 <folder> vk or folio-p4 <folder> cpu. Both overwrite
the corresponding preview raw files, so use a separate working copy.

qualcomm_probe.py exports fixed-size FP32 graphs of the first transformer
feed-forward layer for batches 1, 2 and 4 and compares ONNX CPU outputs to
NumPy. This is a component validation tool only. No QNN runtime or model
weights are bundled and no Hexagon speed claim follows from CPU validation.
Run cargo build --lib --release --target <triple> and copy libfolio_p4.so
to app/src/main/jniLibs/{arm64-v8a,x86_64}. The bundled .so files are
already compiled. Android builds do not need Cargo.

## Model pack reproduction
Download model.safetensors, tokenizer.model and voices/{freja,soren}.safetensors
into toolchain/p4/plapre-4[-nano] (flatten the voices directory).
Use syvai/plapre-4@0f6a72dda1902385bfc8709d6a17c695a807fb4d and
syvai/plapre-4-nano@e6f18e8c826a6023d92d9960c1ec05d845834f83.
Save each Hugging Face model API response with blobs=true alongside its
directory as <directory>.meta. Run the desktop binary with each directory
as sole argument to generate preview PCM. Run python pack_p4.py from
android-reader before packaging a new release. Publish under fresh versioned
URLs and regenerate the signed catalogue when changing weights or samples.


## Initial desktop tests, 0.21.2

Desktop RX 5700 XT, FP32, one 4.72-second output per voice, excluding load.
Freja took 6.35 s on four CPU threads and 13.15 s on Vulkan. Søren took
6.48 s and 12.34 s. The CPU/GPU waveform correlations were 0.99999999
and 0.998946. The discrete GPU uses coherent host-visible memory when its
device-local mapped heap is too small. These are not Adreno measurements.

A separate short profiled run spent 87.8% of GPU time on GEMV. Run
cargo run --release --example projection -- <model.safetensors> to compare
the first 4096 by 1024 feed-forward projection with one, two or four rows.
Five batches of 40 operations measured 1210, 1217, and 551 microseconds per
row respectively (median). This is an isolated projection test, without the
scheduling, KV-cache or latency costs of batching entire speech requests.
No batching speedup is assumed by the app. CPU remains the playback path.
