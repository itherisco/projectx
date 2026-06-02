// TradeLogger.mqh - Export trade execution logs for Itheris training
// Stores trade data as JSON for extraction and streaming through ZMQ

#property script_show_inputs

input string LogPath = "itheris_trades.json";  // Relative to MQL4/Files/
input bool EnableLogging = true;

// Trade record structure for JSON export
struct TradeRecord
{
   ulong ticket;
   datetime time;
   string symbol;
   ENUM_TRADE_ACTION action;
   ENUM_ORDER_STATE state;
   ENUM_POSITION_TYPE type;
   double volume;
   double price_open;
   double price_close;
   double sl;
   double tp;
   double profit;
   double predicted_conf;  // Confidence score from strategy
   double actual_reward;   // Normalized P&L for Itheris (-1.0 to 1.0)
   string tags;            // JSON array of signal tags
};

// Append trade record to JSON log file
void LogTrade(ulong ticket, string symbol, ENUM_POSITION_TYPE type, 
              double volume, double price_open, double sl, double tp,
              double price_close, double profit, double predicted_conf)
{
   if(!EnableLogging) return;
   
   TradeRecord record;
   record.ticket = ticket;
   record.time = TimeCurrent();
   record.symbol = symbol;
   record.action = TRADE_ACTION_DEAL;
   record.state = ORDER_STATE_FILLED;
   record.type = type;
   record.volume = volume;
   record.price_open = price_open;
   record.price_close = price_close;
   record.sl = sl;
   record.tp = tp;
   record.profit = profit;
   record.predicted_conf = predicted_conf;
   
   // Normalize P&L to [-1, 1] range for Itheris
   // Uses 2% account drawdown as threshold for -1.0 reward
   double account_risk = 0.02;  // 2% of equity
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   record.actual_reward = MathMax(-1.0, MathMin(1.0, profit / (equity * account_risk)));
   
   // Build JSON manually (MQL4 has limited JSON support)
   string json = StringFormat(
      "{\"ticket\":%llu,\"time\":\"%s\",\"symbol\":\"%s\",\"type\":\"%s\",\"volume\":%.2f,"
      "\"price_open\":%.5f,\"price_close\":%.5f,\"sl\":%.5f,\"tp\":%.5f,"
      "\"profit\":%.2f,\"predicted_conf\":%.3f,\"actual_reward\":%.3f,\"tags\":[]}",
      ticket,
      TimeToString(record.time, TIME_DATE|TIME_MINUTES),
      symbol,
      (type == POSITION_TYPE_BUY) ? "buy" : "sell",
      volume,
      price_open,
      price_close,
      sl,
      tp,
      profit,
      predicted_conf,
      record.actual_reward
   );
   
   int handle = FileOpen(LogPath, FILE_WRITE|FILE_CSV|FILE_ANSI|FILE_COMMON);
   if(handle != INVALID_HANDLE)
   {
      FileSeek(handle, 0, SEEK_END);
      FileWrite(handle, json);
      FileClose(handle);
   }
}

// Export all historical trades from last N days
void ExportHistoricalTrades(int days = 365)
{
   int total = HistoryTotal();
   datetime cutoff = TimeCurrent() - days * 86400;
   
   int handle = FileOpen(LogPath, FILE_WRITE|FILE_ANSI|FILE_COMMON);
   if(handle == INVALID_HANDLE)
   {
      Print("Failed to open trade log: ", GetLastError());
      return;
   }
   
   FileWrite(handle, "[");
   bool first = true;
   
   for(int i = total - 1; i >= 0; i--)
   {
      if(!HistoryOrderSelect(i)) continue;
      
      datetime time = (datetime)HistoryOrderGetInteger(ORDER_TIME);
      if(time < cutoff) break;
      
      if(HistoryOrderGetInteger(ORDER_TYPE) != ORDER_TYPE_BUY && 
         HistoryOrderGetInteger(ORDER_TYPE) != ORDER_TYPE_SELL) continue;
      
      // We need to reconstruct the full trade (open + close)
      ulong ticket = HistoryOrderGetInteger(ORDER_TICKET);
      string symbol = HistoryOrderGetString(ORDER_SYMBOL);
      ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)HistoryOrderGetInteger(ORDER_TYPE);
      double volume = HistoryOrderGetDouble(ORDER_VOLUME_INITIAL);
      double price_open = HistoryOrderGetDouble(ORDER_PRICE_OPEN);
      double price_close = HistoryOrderGetDouble(ORDER_PRICE_CLOSE);
      double profit = HistoryOrderGetDouble(ORDER_PROFIT);
      double commission = HistoryOrderGetDouble(ORDER_COMMISSION);
      double swap = HistoryOrderGetDouble(ORDER_SWAP);
      profit = profit + commission + swap;
      
      // Extract SL/TP from the order
      double sl = HistoryOrderGetDouble(ORDER_SL);
      double tp = HistoryOrderGetDouble(ORDER_TP);
      
      // Write JSON (simplified - no actual_reward for historical without confidence data)
      string json = StringFormat(
         "%s{\"ticket\":%llu,\"time\":\"%s\",\"symbol\":\"%s\",\"type\":\"%s\",\"volume\":%.2f,"
         "\"price_open\":%.5f,\"price_close\":%.5f,\"sl\":%.5f,\"tp\":%.5f,"
         "\"profit\":%.2f,\"predicted_conf\":0.5,\"actual_reward\":%.3f,\"tags\":[]}",
         first ? "" : ",",
         ticket,
         TimeToString(time, TIME_DATE|TIME_MINUTES),
         symbol,
         (type == POSITION_TYPE_BUY) ? "buy" : "sell",
         volume,
         price_open,
         price_close,
         sl,
         tp,
         profit,
         MathMax(-1.0, MathMin(1.0, profit / (AccountInfoDouble(ACCOUNT_EQUITY) * 0.02)))
      );
      
      FileWrite(handle, json);
      first = false;
   }
   
   FileWrite(handle, "]");
   FileClose(handle);
   
   Print("Exported ", first ? 0 : total, " historical trades to ", LogPath);
}