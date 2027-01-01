# Folio NPU speech test 3

Private test build. Run from android-reader with the toolchain and AARs used
for npu-test v2. First run the v2 graph export. Use compile.ps1 to prepare the
private vendor copy and build ARM64, desktop.ps1 for the host DLL, then
validate.py with nputools on PYTHONPATH. This also produces the stripped ONNX
template and layout used by build.py. Build with python native-p4/npu-speech/build.py.
Keep the test APK separate from production signing and distribution.

The first N spans cover output projection, residuals, FFN, normalization and
next QKV. Independent conditional and unconditional rows share one graph call.
The original prompt, attention, rotary positions, KV caches, remaining layers,
flow sampler, Mimi and FIR remain on CPU. One passage worker, four CPU threads,
fixed seed and prompt. WPM includes synthesis and JNI, excludes setup, warm-up
and the playback-only gap. Compare the two samples by ear. This short CPU-first
test does not measure continuous playback, energy, or thermal stability.
CPU fallback is disabled on all QNN graphs. Start with 8 sections, retry 1
if memory or QNN setup fails. 16 and 23 are experimental and memory-intensive.

Desktop comparison uses ONNX Runtime CPU FP32, not HTP. For eight sections
and Freja, 40 calls per section, both outputs 3.12 seconds, correlation
0.999999994. This is a wiring check, not a phone performance result.
