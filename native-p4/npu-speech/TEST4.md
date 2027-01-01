# Test 4 · parallel Plapre 4

Install over Test 3. The app ID, signature and pack layout are unchanged.
Run a quick comparison twice with 23 sections and two passages. The second
run reports reused contexts independently of model loading. Switch to four
passages, then compare the better configuration over 1, 5 or 15 minutes.
Only the latest report is retained. Changing lane count replaces the prior
cache. Clear compiled graphs removes only this diagnostic's private cache.

Each group starts 1, 2 or 4 independent sentences. A worker contributes two
guidance rows per step. The final arrival dispatches one shared QNN call.
Finished workers leave the barrier. Unused rows duplicate valid inputs and
their outputs are discarded. Timed runs count completed words in order,
including worker synchronization and short final groups. The CPU reference
uses four sentences on one worker. Longer runs cycle through twelve sentences
and finish their last group. Playback samples contain the first two sentences.
Peak RSS is the process high-water mark including earlier tests in that process.
Thermal and available memory readings are sampled between groups and at setup.

Build as for v3 using compile.ps1, desktop.ps1, validate.py and build.py.
BatchCheck.java runs on a desktop JVM with Batch.java. It covers staggered
worker exits, output routing, and injected kernel errors. Actual HTP cache
support, memory pressure and sustained throughput require a physical phone.
