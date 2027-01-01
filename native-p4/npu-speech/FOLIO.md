# Folio 0.21.3 narration

The normal speech queue uses NpuEngine only on 64-bit SM-S948 phones reporting
SM8850 with full Plapre 4 and Automatic selected. The separate CPU diagnostics
still measure CPU. CPU-only preferences, Nano and other devices use the previous
path. The reader retains the model lease and verifies the installed voice pack.
No second pack is needed.

NpuService is private to the application. It runs in :folio_npu with its own
runtime and sends ordered sample arrays via Android shared memory. The reader
retains presentation, checkpoint and highlighting ownership. Up to four pending
requests share the 23 cached graph sessions (eight guidance rows). A partial
batch pads unused rows and discards their outputs. The first uncached passage
may be generated alone. QNN context caching is local to cache/htp4 and keyed
by model, runtime, graph version, lane count and OS build. CPU fallback lasts
until engine release. Stopping narration releases idle models after a minute.
The standalone test app has separate private storage.

WPM refers to spoken words before extra pauses. A target can be limited by
the pitch-preserving 0.5x–3x output range or unavailable audio. Android system
speech retains multiplier controls. Rates are calculated against original
PCM frames and never used as cache keys for natural-rate WPM speech.

## Build inputs

The staged Android libraries are sufficient for Gradle. To regenerate from
Test 4, use native-p4/npu-speech/compile.ps1, the validated blank and layout
from validate.py, and stage_main.py from the android-reader directory.
The Android JNI library links the renamed Microsoft runtime so the original
CPU library ABI stays unchanged. Source AARs are com.microsoft.onnxruntime
onnxruntime-android-qnn 1.29.0 and com.qualcomm.qti qnn-runtime 2.42.0.
The model is never bundled. HTP V81 support and notices are packaged for ARM64.
Review vendor licensing before public distribution.

## Device verification

On S26 Ultra, choose Plapre 4 and Automatic, then start a new uncached chapter.
Check Read aloud for Qualcomm NPU and batch size. Test changing target WPM
while playing and paused, then resume after a restart. Confirm chapter transitions,
uneven sentences and correct highlight order. Check that the second cold launch
reports reused sections. Compare CPU only and observe heat and memory over time.
