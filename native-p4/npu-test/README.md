# Folio NPU Test (standalone, local only)

Use Python 3.10 with ONNX 1.17, NumPy 1.26 and ONNX Runtime 1.22.1.
From android-reader, place Microsoft onnxruntime-android-qnn 1.29.0 and
Qualcomm qnn-runtime 2.42.0 AARs from Maven Central in toolchain/p4 as
qnn.aar and htp.aar. Use the existing Folio Android SDK, debug signing
key and full Plapre 4 voice pack. Run:

    python native-p4/qualcomm_probe.py PATH_TO_MODEL.safetensors toolchain/p4/npu
    python native-p4/npu-test/export.py
    python native-p4/npu-test/build.py

The exporter verifies all six batch sizes (1–32) differ only in shape bytes per graph.
The test uses fixed shapes, Gaussian inputs, the original FFN plus a second test spanning layer 0 output projection through layer 1 QKV,
10 warmups, one accuracy check, 100 synchronous timed calls per backend.
Times include Java dispatch and closing the result. Setup is separate.
HTP uses FP16 with CPU fallback disabled. Relative L2 error above 2%
fails this screening test. No speech, audio comparison or sustained
playback prediction is possible from this test alone. Report the full
results from the physical phone. No network permissions. Private
diagnostic only, review vendor redistribution terms before publication.

