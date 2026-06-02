# Itheris Trading Evolution Pipeline

This directory implements the Phase 1-3 training pipeline for the cognitive core to govern your MT4 execution bot.

## Components

### Phase 1: Historical Shadowing

**TradeLogger.mqh** - MT4 Expert Advisor hook for logging trades
- Place in `MQL4/Include/` or `MQL4/Experts/`
- Call `LogTrade()` after each order close with predicted confidence and P&L
- Exports to JSON format compatible with streamer

**mt4_tradelog_extractor.py** - Python extractor for MT4 history
```bash
python mt4_tradelog_extractor.py --generate --count 500 --output ./trades.json
# Or extract from MT4 CSV export:
python mt4_tradelog_extractor.py --source ./history.csv --output ./trades.json
```

**trade_shadow_streamer.jl** - ZMQ streamer for historical trades
```julia
julia --project=.. trade_shadow_streamer.jl --file ./trades.json --speedup 5000
```

### Phase 2: Evolution Agent Action Space

**TradingEvolution.jl** - Restricted parameter sandbox
The Evolution Agent CAN mutate:
- Position sizing (0.1x to 1.0x based on `evolution_debt`)
- Execution pacing (halt for N cycles when `cascade_count >= 3`)
- Strategy parameters (EMA period, ATR multipliers)

The Evolution Agent CANNOT mutate:
- Memory allocators
- System calls
- Core kernel logic

### Phase 3: Paper Integration

The `trade_message` handler in `ZMQBridge.jl` processes live trade outcomes:

```
[ZMQBridge] Receives: {:type=>"trade_outcome", :content=>{...}}
          ↓
[CognitiveRuntime] _update_evolution_metrics!(success, predicted_conf, actual_reward)
          ↓
[Perception] Updates: cascade_ema, cumulative_surprise, evolution_debt
          ↓
[EvolutionAgent] Triggers if thresholds exceeded
          ↓
[Rust Warden] Validates any proposed mutations
```

## Threshold Calibration

Run the streamer to get baseline values:

```
[TradeStreamer] Baseline stats: avg_conf=0.75 avg_reward=0.18 loss_rate=40.0%
[TradeStreamer] ⚠️ Suggestion: Adjust should_trigger_evolution threshold...
```

Current thresholds in `CognitiveRuntime.jl:244-250`:
```julia
is_cascading = (p.cascade_ema > 0.40f0) || (p.cascade_count >= 3)
is_dissonant = p.cumulative_surprise > 8.0f0
```

Adjust based on your bot's historical drawdown patterns.

## Zero-Allocation Design

All evolution metrics use `Float32` primitives with in-place updates:
- No heap allocations during metric updates
- Perception struct pre-allocated at initialization
- ZMQ streaming uses pre-serialized buffers

## Usage

1. Export trades from MT4 (last 6-12 months)
2. Run the streamer to calibrate thresholds
3. Adjust `should_trigger_evolution` based on correlation analysis
4. Enable paper trading with live telemetry feed