# Bolt Journal

## 2026-07-03 - [Zero-Allocation Veto Gate Registry] Learning: Re-creating HashMap lookup tables and heap Strings on hot-path verification functions allocates memory on every evaluation. Action: Always wrap immutable lookup registries in `once_cell::sync::Lazy` with `#[inline(always)]`.
