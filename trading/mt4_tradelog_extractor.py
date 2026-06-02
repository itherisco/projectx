#!/usr/bin/env python3
"""
mt4_tradelog_extractor.py - Extract MT4 trade history for Itheris training

Extracts trade execution logs from MT4 history files (CSV format) and converts
them to JSON for streaming through the ZMQ bridge.

Supports:
- Direct CSV export from MT4 History Center
- JSON export from custom EA (TradeLogger.mqh)
- Synthetic data generation for testing

Usage:
    python mt4_tradelog_extractor.py --source ./history.csv --output ./trades.json
    python mt4_tradelog_extractor.py --generate --count 1000 --output ./trades.json
"""

import argparse
import json
import csv
import random
from datetime import datetime, timedelta
from pathlib import Path
from typing import List, Dict, Any, Optional

EXPECTED_FIELDS = [
    "ticket", "time", "type", "symbol", "volume", 
    "price_open", "price_close", "sl", "tp", "profit",
    "predicted_conf", "actual_reward"
]


def extract_from_csv(csv_path: str, output_path: str) -> int:
    """Extract trades from MT4 CSV export."""
    trades = []
    
    with open(csv_path, 'r', encoding='utf-16') as f:  # MT4 exports as UTF-16
        reader = csv.DictReader(f)
        for row in reader:
            trade = {
                "ticket": int(row.get("Ticket", 0)),
                "time": row.get("Time", datetime.now().isoformat()),
                "symbol": row.get("Symbol", "EURUSD"),
                "type": row.get("Type", "buy").lower(),
                "volume": float(row.get("Volume", 0.1)),
                "price_open": float(row.get("PriceOpen", 1.0)),
                "price_close": float(row.get("PriceClose", 1.0)),
                "sl": float(row.get("SL", 0)),
                "tp": float(row.get("TP", 0)),
                "profit": float(row.get("Profit", 0)),
                "predicted_conf": float(row.get("PredictedConf", 0.5)),
                "actual_reward": float(row.get("ActualReward", 0)),
                "tags": []
            }
            trades.append(trade)
    
    # Write output
    Path(output_path).parent.mkdir(parents=True, exist_ok=True)
    with open(output_path, 'w') as f:
        json.dump(trades, f, indent=2)
    
    return len(trades)


def generate_synthetic_trades(count: int, win_rate: float = 0.55, 
                            avg_win: float = 50, avg_loss: float = -30) -> List[Dict]:
    """Generate synthetic trade data for testing the pipeline."""
    trades = []
    base_time = datetime.now() - timedelta(days=180)
    
    for i in range(count):
        is_win = random.random() < win_rate
        profit = random.uniform(avg_win * 0.5, avg_win * 1.5) if is_win else random.uniform(avg_loss * 1.5, avg_loss * 0.5)
        
        # Calibrate predicted_conf: wins should have higher confidence
        predicted_conf = random.uniform(0.7, 0.95) if is_win else random.uniform(0.2, 0.5)
        
        trade = {
            "ticket": 1000 + i,
            "time": (base_time + timedelta(minutes=i*5)).isoformat(),
            "symbol": random.choice(["EURUSD", "GBPUSD", "USDJPY", "XAUUSD"]),
            "type": random.choice(["buy", "sell"]),
            "volume": round(random.uniform(0.1, 1.0), 2),
            "price_open": round(random.uniform(1.0, 2.0), 5),
            "price_close": 0,  # Will be computed
            "sl": 0,
            "tp": 0,
            "profit": round(profit, 2),
            "predicted_conf": round(predicted_conf, 3),
            "actual_reward": round(profit / 1000.0, 3),  # Normalize to [-1, 1] range
            "tags": ["synthetic"] if is_win else ["synthetic", "loser"]
        }
        trades.append(trade)
    
    return trades


def normalize_reward(profit: float, equity: float = 10000.0) -> float:
    """Normalize P&L to [-1, 1] range based on 2% account risk rule."""
    return max(-1.0, min(1.0, profit / (equity * 0.02)))


def compute_evolution_correlation(trades: List[Dict]) -> Dict[str, float]:
    """Compute correlation between trades and evolution primitives for threshold calibration."""
    cumulative_surprise_sum = 0.0
    cascade_ema = 0.0
    cascade_count = 0
    alpha = 0.3  # EMA smoothing
    
    for trade in trades:
        predicted = trade.get("predicted_conf", 0.5)
        actual = trade.get("actual_reward", 0)
        
        # Success based on positive reward
        success = actual > 0
        
        # Simulate cascade_ema update
        if not success:
            cascade_count += 1
            cascade_ema = min(cascade_ema * 0.7 + alpha, 1.0)
        else:
            cascade_count = max(0, cascade_count - 1)
            cascade_ema = max(0.0, cascade_ema * 0.7)
        
        confidence_delta = abs(predicted - (1.0 if success else 0.0))
        reward_delta = actual - predicted
        cumulative_surprise_sum = (cumulative_surprise_sum * 0.9) + (confidence_delta + abs(reward_delta))
    
    # Baseline thresholds (for Itheris calibration)
    # If cumulative_surprise > 8.0 typically triggers evolution
    # Adjust based on your trading bot's behavior
    baseline_threshold = cumulative_surprise_sum * 0.8
    
    return {
        "final_cascade_ema": cascade_ema,
        "max_cascade_count": cascade_count,
        "cumulative_surprise": cumulative_surprise_sum,
        "suggested_evolution_threshold": round(baseline_threshold, 2),
        "current_threshold_default": 8.0,
        "threshold_adjustment": "reduce" if baseline_threshold > 8.0 else "maintain",
    }


def main():
    parser = argparse.ArgumentParser(description="Extract MT4 trade logs for Itheris training")
    parser.add_argument("--source", help="Source CSV file from MT4 History Center")
    parser.add_argument("--output", required=True, help="Output JSON file path")
    parser.add_argument("--generate", action="store_true", help="Generate synthetic data")
    parser.add_argument("--count", type=int, default=500, help="Number of synthetic trades")
    parser.add_argument("--win-rate", type=float, default=0.55, help="Win rate for synthetic data")
    
    args = parser.parse_args()
    
    if args.generate:
        trades = generate_synthetic_trades(args.count, args.win_rate)
        print(f"Generated {len(trades)} synthetic trades")
    elif args.source:
        trades = []
        with open(args.source, 'r', encoding='utf-16') as f:
            reader = csv.DictReader(f)
            for row in reader:
                trade = {
                    "ticket": int(row.get("Ticket", 0)),
                    "time": row.get("Time", datetime.now().isoformat()),
                    "symbol": row.get("Symbol", "EURUSD"),
                    "type": row.get("Type", "buy").lower(),
                    "volume": float(row.get("Volume", 0.1)),
                    "price_open": float(row.get("PriceOpen", 1.0)),
                    "price_close": float(row.get("PriceClose", 1.0)),
                    "sl": float(row.get("SL", 0)),
                    "tp": float(row.get("TP", 0)),
                    "profit": float(row.get("Profit", 0)),
                    "predicted_conf": float(row.get("PredictedConf", 0.5)),
                    "actual_reward": float(row.get("ActualReward", 0)),
                    "tags": []
                }
                trades.append(trade)
        print(f"Extracted {len(trades)} trades from {args.source}")
    else:
        print("Error: Must specify --source or --generate")
        return 1
    
    # Write output
    Path(args.output).parent.mkdir(parents=True, exist_ok=True)
    with open(args.output, 'w') as f:
        json.dump(trades, f, indent=2)
    
    print(f"Wrote {len(trades)} trades to {args.output}")
    
    # Compute evolution correlations
    correlations = compute_evolution_correlation(trades)
    print("\n[Evolution Calibration Baseline]")
    print(f"  Final cascade_ema: {correlations['final_cascade_ema']:.3f}")
    print(f"  Cumulative surprise: {correlations['cumulative_surprise']:.2f}")
    print(f"  Suggested threshold: {correlations['suggested_evolution_threshold']:.2f}")
    print(f"  Threshold adjustment: {correlations['threshold_adjustment']} (current: {correlations['current_threshold_default']})")
    
    return 0


if __name__ == "__main__":
    exit(main())