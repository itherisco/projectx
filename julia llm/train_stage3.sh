#!/bin/bash
# train_stage3.sh — Stage 3: Full curriculum with gradient accumulation
# Phase 3 of Curriculum Scaling (4GB RAM optimization)

set -e

cd "$(dirname "$0")"

echo "=== ITHERIS Stage 3 Training: Gradient Accumulation ==="
echo "Context: 32 chars"
echo "Gradient Accumulation: 8 steps (simulates large batch without RAM overhead)"
echo "Target: 100K-200K parameters with large-batch intelligence"
echo ""

# Use the mixed corpus from Stage 2
if [ ! -f "mixed_corpus.txt" ]; then
    echo "Error: mixed_corpus.txt not found. Run train_stage2.sh first."
    exit 1
fi

# Train with gradient accumulation
# accumulation_steps=8 means we update weights every 8 mini-batches
# This simulates a batch 8x larger while keeping memory usage constant
python3 train.py mixed_corpus.txt \
    --stage 3 \
    --ctx-size 32 \
    --embed-dim 64 \
    --hidden 256 \
    --accumulation-steps 8 \
    --batches 40000 \
    --output itheris_stage3.npz

echo ""
echo "=== Stage 3 Complete ==="
echo "Model saved to: itheris_stage3.npz"
echo ""
echo "=== Scaling Roadmap Summary ==="
echo "Stage 1: 4 chars, 35K params (baseline)"
echo "Stage 2: 32 chars, 100K-200K params (word recognition)"
echo "Stage 3: 32 chars + grad accum, 100K-200K params (large-batch intelligence)"