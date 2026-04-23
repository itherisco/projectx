#!/bin/bash
# train_stage2.sh — Stage 2: Expanded context (4 → 32 chars)
# Phase 1 of Curriculum Scaling

set -e

cd "$(dirname "$0")"

echo "=== ITHERIS Stage 2 Training: Context Expansion ==="
echo "Context: 4 → 32 chars"
echo "Target: 100K-200K parameters"
echo ""

# Step 1: Generate system corpus
echo "[1/3] Generating system command corpus..."
python3 generate_system_corpus.py

# Step 2: Mix datasets (50% TinyStories + 50% System)
echo "[2/3] Mixing TinyStories + System Commands..."
python3 mix_datasets.py

# Step 3: Train with expanded context
echo "[3/3] Training with ctx_size=32..."
python3 train.py mixed_corpus.txt \
    --stage 2 \
    --ctx-size 32 \
    --embed-dim 64 \
    --hidden 256 \
    --batches 20000 \
    --output itheris_stage2.npz

echo ""
echo "=== Stage 2 Complete ==="
echo "Model saved to: itheris_stage2.npz"
echo "Next: Run train_stage3.sh for gradient accumulation"