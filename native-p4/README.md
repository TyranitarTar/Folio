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
on one lane. Memory or thermal pressure restricts new requests to lane zero.

The Android adapter is bound to xn CpuDevice. The optional xn Vulkan backend
is not a switch for the model. It would need a port of its tensor allocations,
states, and decoder operations followed by actual Adreno timing. QNN HTP via
ONNX Runtime would require a fixed shape export and quantization. Neither
accelerator is used here. The full model remains FP32 with guidance enabled. Build with
RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384" and the NDK's API 26
clang linker for each target via CARGO_TARGET_<TRIPLE>_LINKER.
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

