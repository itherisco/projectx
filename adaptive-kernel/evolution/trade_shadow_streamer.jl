#!/usr/bin/env julia
"""
trade_shadow_streamer.jl - Historical trade shadowing for Itheris training

Streams historical trade execution data through ZMQ to train the cognitive core
on risk management patterns. Mimics live trade_outcome intent flow.

Usage:
    julia --project=.. trade_shadow_streamer.jl [--file PATH] [--speedup N]
    
Options:
    --file PATH    Path to trade JSON (default: ./trades.json)
    --speedup N    Accelerate time by N (default: 1000x)
    --dry-run      Validate without streaming
"""
module TradeShadowStreamer

using JSON3, Dates, ZMQ

const DEFAULT_TRADE_FILE = joinpath(@__DIR__, "trades.json")
const DEFAULT_SPEEDUP = 1000  # 1000x faster than real-time
const CHAT_PORT = parse(Int, get(ENV, "ITHERIS_ZMQ_CHAT_PORT", "5555"))

# Trade record structure matching MQL4 export
struct TradeRecord
    ticket::UInt64
    time::String
    symbol::String
    type::String
    volume::Float64
    price_open::Float64
    price_close::Float64
    sl::Float64
    tp::Float64
    profit::Float64
    predicted_conf::Float32
    actual_reward::Float32
    tags::Vector{String}
end

"""
    parse_trade_records(json_path::String) -> Vector{TradeRecord}

Load trades from JSON file exported by TradeLogger.mqh
"""
function parse_trade_records(json_path::String)::Vector{TradeRecord}
    !isfile(json_path) && throw(ArgumentError("Trade file not found: $json_path"))
    
    data = JSON3.read(json_path)
    records = TradeRecord[]
    
    for d in data
        push!(records, TradeRecord(
            get(d, :ticket, 0),
            get(d, :time, ""),
            get(d, :symbol, ""),
            get(d, :type, "buy"),
            get(d, :volume, 0.0),
            get(d, :price_open, 0.0),
            get(d, :price_close, 0.0),
            get(d, :sl, 0.0),
            get(d, :tp, 0.0),
            get(d, :profit, 0.0),
            Float32(get(d, :predicted_conf, 0.5)),
            Float32(get(d, :actual_reward, 0.0)),
            String[],
        ))
    end
    
    return records
end

"""
    stream_trades_to_zmq(trades::Vector{TradeRecord}, speedup::Int=1000)

Stream historical trades through ZMQ socket, mimicking live trade_outcome intents.
Each trade is sent as a trade_outcome message to trigger evolution metrics.
Connects to the ZMQBridge router socket (port 5555).
"""
function stream_trades_to_zmq(trades::Vector{TradeRecord}, speedup::Int=DEFAULT_SPEEDUP)
    ctx = ZMQ.Context()
    socket = ZMQ.Socket(ctx, ZMQ.REQ)  # Connect to DEALER router
    
    # Connect to chat port where ZMQBridge listens
    ZMQ.connect(socket, "tcp://127.0.0.1:$CHAT_PORT")
    println("[TradeStreamer] Connected to ZMQBridge at port $CHAT_PORT")
    
    # Track running statistics for perception calibration
    equity_start = 10000.0
    cumulative_pnl = 0.0
    peak_equity = equity_start
    max_drawdown = 0.0
    
    println("[TradeStreamer] Streaming $(length(trades)) trades...")
    
    for (idx, trade) in enumerate(trades)
        # Calculate drawdown for perception input
        cumulative_pnl += trade.profit
        equity_now = equity_start + cumulative_pnl
        peak_equity = max(peak_equity, equity_now)
        
        if equity_now < peak_equity
            dd = (peak_equity - equity_now) / peak_equity
            max_drawdown = max(max_drawdown, dd)
        end
        
        # Build trade_outcome intent payload for ZMQBridge
        success = trade.actual_reward > 0.0
        payload = JSON3.write(Dict(
            :type => "trade_outcome",
            :session_id => "shadow_training",
            :message_id => string(trade.ticket),
            :content => JSON3.write(Dict(
                :ticket => trade.ticket,
                :symbol => trade.symbol,
                :type => trade.type,
                :volume => trade.volume,
                :profit => trade.profit,
                :predicted_confidence => trade.predicted_conf,
                :actual_reward => trade.actual_reward,
                :success => success,
                :drawdown => max_drawdown,
                :equity => equity_now,
            )),
        ))
        
        # Send through ZMQ (received by ZMQBridge.handle_message!)
        ZMQ.send(socket, payload)
        response = ZMQ.recv(socket)  # Wait for ack
        
        println("[TradeStreamer] Trade $(idx)/$(length(trades)): " *
                "$(trade.type) $(trade.symbol) PnL=$(round(trade.profit, digits=2)) " *
                "conf=$(round(trade.predicted_conf, digits=2)) reward=$(round(trade.actual_reward, digits=2))")
        
        # Simulate real-time gap (accelerated)
        sleep(0.001 * speedup / length(trades))
    end
    
    ZMQ.close(socket)
    ZMQ.close(ctx)
    
    println("[TradeStreamer] Completed streaming $(length(trades)) trades. Final max drawdown: $(round(max_drawdown*100, digits=2))%")
    return max_drawdown
end

"""
    run_shadow_training(file::String=DEFAULT_TRADE_FILE, dry_run::Bool=false)

Main entry point for Phase 1 historical shadowing.
"""
function run_shadow_training(; file::String=DEFAULT_TRADE_FILE, dry_run::Bool=false)
    println("[TradeStreamer] Loading trades from $file")
    
    try
        trades = parse_trade_records(file)
        println("[TradeStreamer] Loaded $(length(trades)) trade records")
        
        # Calculate baseline statistics for threshold calibration
        confidences = [t.predicted_conf for t in trades]
        rewards = [t.actual_reward for t in trades]
        
        avg_conf = mean(confidences)
        avg_reward = mean(rewards)
        bad_trades = count(t -> t.actual_reward < 0, trades)
        
        println("[TradeStreamer] Baseline stats: avg_conf=$(round(avg_conf, digits=3)) avg_reward=$(round(avg_reward, digits=3)) loss_rate=$(round(bad_trades/length(trades)*100, digits=1))%")
        
        # Threshold calibration suggestion
        if avg_reward < 0
            println("[TradeStreamer] ⚠️ Suggestion: Adjust should_trigger_evolution threshold - cumulative_surprise correlation detected")
        end
        
        dry_run && return nothing
        
        # Stream to ZMQ for Itheris training
        return stream_trades_to_zmq(trades)
        
    catch e
        @error "[TradeStreamer] Failed to load trades" error=e
        rethrow(e)
    end
end

export parse_trade_records, stream_trades_to_zmq, run_shadow_training

end # module

# Main execution
if abspath(PROGRAM_FILE) == @__FILE__
    # Parse CLI args
    args = parse.(get(ARGS, i, "") for i in 1:length(ARGS))
    
    file_arg = findfirst(==("--file"), args)
    speedup_arg = findfirst(==("--speedup"), args)
    dry_run = "--dry-run" in args
    
    trade_file = file_arg !== nothing && file_arg < length(args) ? args[file_arg + 1] : TradeShadowStreamer.DEFAULT_TRADE_FILE
    speedup = speedup_arg !== nothing && speedup_arg < length(args) ? parse(Int, args[speedup_arg + 1]) : TradeShadowStreamer.DEFAULT_SPEEDUP
    
    TradeShadowStreamer.run_shadow_training(file=trade_file, dry_run=dry_run)
end