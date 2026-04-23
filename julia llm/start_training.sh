#!/bin/bash
# SuperNano Training Quick Start
# Usage: ./start_training.sh [phase]

cd "$(dirname "$0")"

echo "============================================================"
echo "  SuperNano Training System"
echo "  Sovereign LLM for Itheris"
echo "============================================================"
echo ""

PHASE=${1:-prepare}

case $PHASE in
  prepare|base|itheris|distill|all)
    echo "Starting phase: $PHASE"
    echo ""
    julia train_supernano.jl "$PHASE"
    ;;
  *)
    echo "Usage: $0 [phase]"
    echo ""
    echo "Phases:"
    echo "  prepare  - Create training corpus (5 min)"
    echo "  base     - Train base model (2-8 hours)"
    echo "  itheris  - Fine-tune on Itheris data (30-60 min)"
    echo "  distill  - Distill from teacher (1 hour, optional)"
    echo "  all      - Full pipeline"
    echo ""
    exit 1
    ;;
esac
