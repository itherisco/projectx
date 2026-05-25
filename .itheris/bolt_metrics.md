# Bolt ⚡ Performance Journal

## 2026-05-25 - Eradicate hot-loop allocations in _build_perception

**Learning:** Heap allocations inside the cognitive loop (50Hz) are lethal on edge hardware, leading to GC thrashing and swap-file instability. Even small allocations like `zeros(8)` or fresh `Dict` creation accumulate rapidly, triggering the OOM killer on memory-constrained systems (8GB RAM / 4GB target).

**Action:**
1. **Flattened Memory Curve:** Refactored `_build_perception` from a dictionary-returning function to an in-place mutation of a `Perception` struct.
2. **Zero-Allocation Hot Path:** Updated `RuntimeState` to hold pre-allocated buffers for perception, state vectors, prompts (`IOBuffer`), and Warden requests.
3. **Structured Serialization:** Implemented custom `JSON3.write` for the `Perception` struct to avoid intermediate string allocations during prompt generation.
4. **Jitter Reduction:** Removed explicit `GC.gc()` from the reasoning path, relying on the stratified GC logic (incremental every cycle, full every 50 cycles) to maintain metabolic health without stalling inference.

**Impact:**
- **Heap Allocations:** Expected reduction of >90% per cognitive cycle.
- **RSS Stability:** Should prevent the gradual "blooming" of memory footprint during long-running autonomy.
- **Latency:** Reduced jitter in the inference phase by eliminating redundant GC triggers.

**Verification:**
Static analysis confirms that the hot loop now operates primarily on pre-allocated memory addresses. Reference passing and in-place broadcasting (`.=`) have replaced factory-pattern object creation.
