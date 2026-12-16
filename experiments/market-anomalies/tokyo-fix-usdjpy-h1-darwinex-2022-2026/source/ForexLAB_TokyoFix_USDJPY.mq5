//+------------------------------------------------------------------+
//|                              ForexLAB_TokyoFix_USDJPY.mq5        |
//|                                                  ForexLAB        |
//|                                                                  |
//|  ForexLAB TokyoFix - open-source USDJPY Expert Advisor.           |
//|  Trading build: works on demo/live accounts and in the tester.    |
//|                                                                  |
//|  Strategy (short only, at most one trade per Tokyo calendar day): |
//|   - days: 5, 10, 15, 20, 25, 30 and the last calendar day of the   |
//|     Tokyo month; Saturday/Sunday of the Tokyo date are skipped,    |
//|     dates are never shifted, Japanese holidays are not filtered    |
//|   - entry: first tick with spread <= InpMaxSpreadPips inside the   |
//|     UTC window InpEntryStartSec..InpEntryEndSec (00:55..01:10)     |
//|   - exit: first tick at/after InpExitSec (02:00 UTC), or the       |
//|     mandatory stop loss of InpSlPips pips from the entry bid       |
//|   - risk: InpRiskPercent of equity on that stop, lot rounded DOWN  |
//|     to the volume step; below the minimum lot the day is skipped   |
//|                                                                  |
//|  SAFETY                                                          |
//|   - trading is OFF until InpEnableTrading = true (live/demo only;  |
//|     the strategy tester always runs)                              |
//|   - a stop loss is always sent with the entry                      |
//|   - one position at a time, no averaging, no martingale, no grid   |
//|   - the EA never touches positions of other experts                |
//|                                                                  |
//|  Research prototype: backtests do not guarantee future results.    |
//|  Test on a demo account first.                                    |
//+------------------------------------------------------------------+
#property copyright   "ForexLAB"
#property link        "https://github.com/forexlab"
#property version     "1.10"
#property description "ForexLAB TokyoFix (USDJPY): short-only entry around the Tokyo 01:00 UTC fix"
#property description "At most one trade per Tokyo calendar day; the stop loss is mandatory"
#property description "Research prototype - demo testing first; backtests do not guarantee results"

#include <Trade\Trade.mqh>

//--- inputs
input string S1                    = "===== ForexLAB: general =====";
input bool   InpEnableTrading      = false;       // Master switch: allow live/demo trading
input long   InpMagic              = 29001;       // Magic number
input string InpComment            = "ForexLAB TF"; // Order comment
input int    InpSlippagePoints     = 10;          // Deviation, points

input string S2                    = "===== ForexLAB: schedule (UTC) =====";
input int    InpEntryStartSec      = 3300;        // Entry window start, seconds after 00:00 UTC (3300 = 00:55)
input int    InpEntryEndSec        = 4200;        // Entry window end, seconds after 00:00 UTC (4200 = 01:10)
input int    InpExitSec            = 7200;        // Forced exit, seconds after 00:00 UTC (7200 = 02:00)
input int    InpServerOffsetMin    = -1000;       // Broker offset, minutes; -1000 = auto

input string S3                    = "===== ForexLAB: filters =====";
input double InpMaxSpreadPips      = 2.0;         // Max spread at entry, pips
input int    InpPipPoints          = 10;          // Points per pip for a JPY pair (0.010 / 0.001)

input string S4                    = "===== ForexLAB: risk =====";
input double InpSlPips             = 15.0;        // Stop loss, pips from the entry bid
input double InpRiskPercent        = 0.5;         // Risk per trade, % of equity
input double InpMaxLot             = 1.0;         // Hard lot cap
input double InpMaxMarginPercent   = 30.0;        // Max % of free margin per trade (0 = off)

input string S5                    = "===== ForexLAB: misc =====";
input bool   InpVerbose            = false;       // Verbose journal logging

//--- globals
CTrade   trade;
ulong    g_openTicket   = 0;
double   g_slPrice      = 0.0;
datetime g_lastTradeDay = 0;      // Tokyo date (00:00) already traded
datetime g_entryUtc     = 0;
bool     g_isTester     = false;
bool     g_isHedging    = false;
int      g_liveOffsetSec = 0;     // broker offset used outside the tester

//+------------------------------------------------------------------+
//| Calendar helpers                                                 |
//+------------------------------------------------------------------+
int DaysInMonth(const int year, const int month)
  {
   static const int dm[12] = {31,28,31,30,31,30,31,31,30,31,30,31};
   if(month < 1 || month > 12)
      return 0;
   if(month == 2)
     {
      bool leap = ((year % 4 == 0 && year % 100 != 0) || (year % 400 == 0));
      return leap ? 29 : 28;
     }
   return dm[month - 1];
  }

//--- UTC timestamp of the n-th Sunday of a month at a given hour (US DST rule)
datetime NthSundayUtc(const int year, const int month, const int nth, const int hourUtc)
  {
   MqlDateTime d;
   d.year = year; d.mon = month; d.day = 1;
   d.hour = 0; d.min = 0; d.sec = 0;
   d.day_of_week = 0; d.day_of_year = 0;
   datetime first = StructToTime(d);

   MqlDateTime fd;
   TimeToStruct(first, fd);
   int add = (7 - fd.day_of_week) % 7;          // Sunday == 0
   int day = 1 + add + (nth - 1) * 7;
   if(day > DaysInMonth(year, month))
      day -= 7;                                 // defensive, never expected

   d.day  = day;
   d.hour = hourUtc;
   return StructToTime(d);
  }

//--- true when the given UTC instant is inside US daylight saving time
bool IsUsDstUtc(const datetime utc)
  {
   MqlDateTime d;
   TimeToStruct(utc, d);
   datetime start = NthSundayUtc(d.year, 3, 2, 7);    // 2nd Sunday of March, 02:00 EST = 07:00 UTC
   datetime end   = NthSundayUtc(d.year, 11, 1, 6);   // 1st Sunday of November, 02:00 EDT = 06:00 UTC
   return (utc >= start && utc < end);
  }

//--- broker offset in seconds; inside the tester the reference TDS feed model is used
int ServerOffsetSeconds(const datetime serverTime)
  {
   if(!g_isTester)
      return g_liveOffsetSec;

   //--- USDJPY_GMT+2_US-DST reference feed: UTC+2 in winter, UTC+3 in US DST
   datetime approxUtc = serverTime - 2 * 3600;
   if(IsUsDstUtc(approxUtc))
      return 3 * 3600;
   datetime utc3 = serverTime - 3 * 3600;
   if(IsUsDstUtc(utc3))
      return 3 * 3600;
   return 2 * 3600;
  }

datetime ToUtc(const datetime serverTime)
  {
   return (datetime)(serverTime - ServerOffsetSeconds(serverTime));
  }

datetime DayStart(const datetime t)
  {
   MqlDateTime d;
   TimeToStruct(t, d);
   d.hour = 0; d.min = 0; d.sec = 0;
   return StructToTime(d);
  }

//--- trade day rule: 5, 10, 15, 20, 25, 30 or the last calendar day of the Tokyo month
bool IsTradingDay(const datetime tokyoTime, string &tag)
  {
   MqlDateTime d;
   TimeToStruct(tokyoTime, d);
   tag = "";
   if(d.day_of_week == 0 || d.day_of_week == 6)
     {
      tag = "weekend";
      return false;
     }
   int last = DaysInMonth(d.year, d.mon);
   if(d.day == 5 || d.day == 10 || d.day == 15 || d.day == 20 || d.day == 25 || d.day == 30)
     {
      tag = "fixday";
      return true;
     }
   if(d.day == last)
     {
      tag = "month-end";
      return true;
     }
   tag = "not-a-fixday";
   return false;
  }

//--- broker offset for trading: manual input or derived from the terminal clock
bool ResolveLiveOffset()
  {
   if(InpServerOffsetMin > -1000)
     {
      g_liveOffsetSec = InpServerOffsetMin * 60;
      return true;
     }

   datetime srv = TimeTradeServer();
   datetime gmt = TimeGMT();
   if(srv <= 0 || gmt <= 0)
      return false;

   double diff = (double)((long)srv - (long)gmt);
   double rounded = MathRound(diff / 900.0) * 900.0;       // whole 15-minute steps
   if(MathAbs(diff - rounded) > 60.0)
     {
      PrintFormat("ForexLAB: server offset %.0f s is not a whole 15-minute step", diff);
      return false;
     }
   if(MathAbs(rounded) > 14.0 * 3600.0)
     {
      PrintFormat("ForexLAB: server offset %.0f s is out of range", rounded);
      return false;
     }
   g_liveOffsetSec = (int)rounded;
   return true;
  }

//+------------------------------------------------------------------+
//| Symbol and money helpers                                         |
//+------------------------------------------------------------------+
double PipSize()
  {
   return InpPipPoints * _Point;   // 10 points x 0.001 = 0.010 for a 3-digit JPY pair
  }

double SpreadPips()
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double pip = PipSize();
   if(ask <= 0.0 || bid <= 0.0 || pip <= 0.0)
      return DBL_MAX;
   return (ask - bid) / pip;
  }

double TickValuePerPoint()
  {
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickValue <= 0.0)
      tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0.0 || tickValue <= 0.0)
      return 0.0;
   return tickValue * (_Point / tickSize);
  }

double NormalizeLotsDown(double lots)
  {
   double vmin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vmax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double vstep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(vstep <= 0.0)
      vstep = 0.01;
   if(vmax <= 0.0)
      vmax = lots;
   double capMax = MathMin(vmax, InpMaxLot);
   if(capMax < vmin)
      return 0.0;

   int digits = 0;
   double s = vstep;
   while(digits < 8 && MathAbs(s - MathRound(s)) > 1e-9)
     {
      s *= 10.0;
      digits++;
     }

   double v = MathFloor(lots / vstep + 1e-8) * vstep;      // rounded DOWN on purpose
   v = NormalizeDouble(v, digits);
   if(v > capMax)
     {
      v = MathFloor(capMax / vstep + 1e-8) * vstep;
      v = NormalizeDouble(v, digits);
     }
   if(v < vmin)
      return 0.0;                                          // skip: risk must not be exceeded
   return v;
  }

double CalcLotsByStop(const double slPoints)
  {
   if(slPoints <= 0.0)
      return 0.0;
   double perPoint = TickValuePerPoint();
   if(perPoint <= 0.0)
      return 0.0;
   double riskMoney = AccountInfoDouble(ACCOUNT_EQUITY) * InpRiskPercent / 100.0;
   return NormalizeLotsDown(riskMoney / (slPoints * perPoint));
  }

bool MarginFits(const double lots, const double price)
  {
   if(InpMaxMarginPercent <= 0.0)
      return true;                                          // limit disabled
   if(lots <= 0.0 || price <= 0.0)
      return false;
   double need = 0.0;
   if(!OrderCalcMargin(ORDER_TYPE_SELL, _Symbol, lots, price, need))
      return false;
   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   if(freeMargin <= 0.0)
      return false;
   return (need <= freeMargin * InpMaxMarginPercent / 100.0);
  }

bool ValidateSymbol(string &err)
  {
   string profit = SymbolInfoString(_Symbol, SYMBOL_CURRENCY_PROFIT);
   if(profit != "JPY")
     {
      err = "profit currency is " + profit + ", JPY is expected";
      return false;
     }
   if(_Digits != 3)
     {
      err = StringFormat("digits=%d, a 3-digit JPY quote is expected", _Digits);
      return false;
     }
   if(InpPipPoints <= 0 || PipSize() <= 0.0)
     {
      err = "invalid pip size";
      return false;
     }
   if(TickValuePerPoint() <= 0.0)
     {
      err = "tick value/tick size are not set by the broker";
      return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
//| Position and history helpers                                     |
//+------------------------------------------------------------------+
int CountEAPositions(ulong &ticket)
  {
   ticket = 0;
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;
      count++;
      if(ticket == 0)
         ticket = t;
     }
   return count;
  }

int CountForeignPositions()
  {
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) == InpMagic)
         continue;
      count++;
     }
   return count;
  }

//--- restart protection: was there already an entry of this EA today (server time)
bool AlreadyTradedToday(const datetime utc)
  {
   datetime from = (datetime)(DayStart(utc) + ServerOffsetSeconds(TimeCurrent()));
   datetime to   = (datetime)(TimeCurrent() + 60);
   if(from >= to)
      return false;
   if(!HistorySelect(from, to))
      return false;

   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
     {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0)
         continue;
      if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol)
         continue;
      if(HistoryDealGetInteger(deal, DEAL_MAGIC) != InpMagic)
         continue;
      if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal, DEAL_ENTRY) != DEAL_ENTRY_IN)
         continue;
      return true;
     }
   return false;
  }

void RecoverState()
  {
   ulong ticket = 0;
   if(CountEAPositions(ticket) <= 0)
      return;
   if(!PositionSelectByTicket(ticket))
      return;
   g_openTicket = ticket;
   g_slPrice    = PositionGetDouble(POSITION_SL);
   g_entryUtc   = (datetime)PositionGetInteger(POSITION_TIME);
   PrintFormat("ForexLAB: recovered open position %I64u, sl=%.3f", ticket, g_slPrice);
  }

//+------------------------------------------------------------------+
//| Trading permissions                                              |
//+------------------------------------------------------------------+
bool TradingAvailable()
  {
   if(!InpEnableTrading && !g_isTester)
      return false;                                        // master switch is off
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
      return false;
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
      return false;
   if(!AccountInfoInteger(ACCOUNT_TRADE_ALLOWED))
      return false;
   if(!AccountInfoInteger(ACCOUNT_TRADE_EXPERT))
      return false;
   if((ENUM_SYMBOL_TRADE_MODE)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
      return false;
   return true;
  }

//+------------------------------------------------------------------+
//| Entry / exit                                                     |
//+------------------------------------------------------------------+
void TryEntry(const datetime utc, const datetime tokyoDay)
  {
   if(!TradingAvailable())
      return;

   double spread = SpreadPips();
   if(spread > InpMaxSpreadPips)
      return;                                   // wait for the next valid tick

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0)
      return;

   //--- netting accounts cannot hold two positions in the same symbol
   if(!g_isHedging && CountForeignPositions() > 0)
     {
      Print("ForexLAB: entry skipped, a foreign position occupies the symbol");
      return;
     }

   double slDistance = InpSlPips * PipSize();   // 15 pips = 0.150 JPY
   double minStop    = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(slDistance < minStop)
     {
      PrintFormat("ForexLAB: SL %.3f is below the broker stops level %.3f", slDistance, minStop);
      return;
     }

   double slPrice = NormalizeDouble(bid + slDistance, _Digits);
   if(slPrice - ask < minStop)
     {
      PrintFormat("ForexLAB: SL %.3f is rejected, ask %.3f, stops level %.3f", slPrice, ask, minStop);
      return;
     }

   double lots = CalcLotsByStop(slDistance / _Point);
   if(lots <= 0.0)
     {
      g_lastTradeDay = tokyoDay;                // do not retry the same day
      PrintFormat("ForexLAB: skip %s, lot below minimum (risk %.2f%%)",
                  TimeToString(utc, TIME_DATE | TIME_MINUTES), InpRiskPercent);
      return;
     }

   if(!MarginFits(lots, bid))
     {
      PrintFormat("ForexLAB: skip %s, margin limit %.1f%% would be exceeded",
                  TimeToString(utc, TIME_DATE | TIME_MINUTES), InpMaxMarginPercent);
      return;                                   // the risk logic must not be overridden
     }

   if(!trade.Sell(lots, _Symbol, 0.0, slPrice, 0.0, InpComment))
     {
      PrintFormat("ForexLAB: entry failed retcode=%d (%s)", trade.ResultRetcode(), trade.ResultComment());
      return;
     }

   ulong ticket = 0;
   CountEAPositions(ticket);
   g_openTicket   = ticket;
   g_slPrice      = slPrice;
   g_entryUtc     = utc;
   g_lastTradeDay = tokyoDay;

   PrintFormat("TF_ENTRY utc=%s server=%s lots=%.2f bid=%.3f sl=%.3f spread=%.1fp",
               TimeToString(utc, TIME_DATE | TIME_SECONDS),
               TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS),
               lots, bid, slPrice, spread);
  }

void ManageOpenPosition(const datetime utc)
  {
   ulong ticket = 0;
   int open = CountEAPositions(ticket);
   if(open <= 0)
     {
      g_openTicket = 0;
      return;
     }

   if(!PositionSelectByTicket(ticket))
      return;

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   //--- a missing stop loss is never tolerated: restore it next to the market
   double posSl = PositionGetDouble(POSITION_SL);
   if(posSl <= 0.0)
     {
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double slPrice   = NormalizeDouble(openPrice + InpSlPips * PipSize(), _Digits);
      if(ask > 0.0 && slPrice - ask > 0.0)
        {
         if(trade.PositionModify(ticket, slPrice, 0.0))
            PrintFormat("ForexLAB: protective SL restored at %.3f", slPrice);
         else
            PrintFormat("ForexLAB: SL restore failed retcode=%d (%s)",
                        trade.ResultRetcode(), trade.ResultComment());
        }
     }

   bool timeExpired = (utc >= (datetime)(DayStart(utc) + InpExitSec));
   if(!timeExpired)
      return;

   double askRef = ask;
   if(!trade.PositionClose(ticket))
     {
      PrintFormat("ForexLAB: exit failed %I64u retcode=%d (%s)", ticket,
                  trade.ResultRetcode(), trade.ResultComment());
      return;
     }

   PrintFormat("TF_EXIT utc=%s server=%s reason=TIME ask=%.3f sl=%.3f entryUtc=%s retcode=%d",
               TimeToString(utc, TIME_DATE | TIME_SECONDS),
               TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS),
               askRef, PositionGetDouble(POSITION_SL),
               TimeToString(g_entryUtc, TIME_DATE | TIME_SECONDS), trade.ResultRetcode());
   g_openTicket = 0;
  }

//+------------------------------------------------------------------+
//| Events                                                           |
//+------------------------------------------------------------------+
int OnInit()
  {
   g_isTester  = (bool)MQLInfoInteger(MQL_TESTER);
   g_isHedging = (AccountInfoInteger(ACCOUNT_MARGIN_MODE) == ACCOUNT_MARGIN_MODE_RETAIL_HEDGING);

   string err = "";
   if(!ValidateSymbol(err))
     {
      PrintFormat("ForexLAB: %s", err);
      return INIT_PARAMETERS_INCORRECT;
     }

   if(InpEntryStartSec < 0 || InpEntryEndSec <= InpEntryStartSec ||
      InpExitSec <= InpEntryEndSec || InpExitSec >= 86400)
     {
      Print("Invalid schedule (UTC seconds)");
      return INIT_PARAMETERS_INCORRECT;
     }
   if(InpSlPips <= 0.0 || InpRiskPercent <= 0.0 || InpRiskPercent > 5.0)
     {
      Print("SL and risk must be positive; risk <= 5%");
      return INIT_PARAMETERS_INCORRECT;
     }
   if(InpMaxSpreadPips <= 0.0 || InpMaxSpreadPips > 20.0)
     {
      Print("Max spread must be positive and <= 20 pips");
      return INIT_PARAMETERS_INCORRECT;
     }
   if(InpMaxLot <= 0.0)
     {
      Print("Max lot must be positive");
      return INIT_PARAMETERS_INCORRECT;
     }
   if(InpServerOffsetMin > -1000 && (InpServerOffsetMin < -720 || InpServerOffsetMin > 840))
     {
      Print("Server offset must be within -720..840 minutes or -1000 for auto");
      return INIT_PARAMETERS_INCORRECT;
     }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpSlippagePoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetAsyncMode(false);
   trade.LogLevel(LOG_LEVEL_ERRORS);

   if(!g_isTester)
     {
      if(!ResolveLiveOffset())
        {
         Print("ForexLAB: cannot determine the broker server offset, set InpServerOffsetMin manually");
         return INIT_FAILED;
        }
      EventSetTimer(300);                                  // keep the offset fresh
     }

   g_openTicket   = 0;
   g_slPrice      = 0.0;
   g_lastTradeDay = 0;
   RecoverState();

   PrintFormat("ForexLAB init: %s digits=%d entry %s-%s UTC exit %s UTC SL %.1f pips risk %.2f%% spread<=%.1f pips mode=%s offset=%+.1fh tester=%s",
               _Symbol, _Digits,
               TimeToString((datetime)InpEntryStartSec, TIME_MINUTES),
               TimeToString((datetime)InpEntryEndSec, TIME_MINUTES),
               TimeToString((datetime)InpExitSec, TIME_MINUTES),
               InpSlPips, InpRiskPercent, InpMaxSpreadPips,
               (g_isHedging ? "hedging" : "netting"),
               (g_isTester ? 0.0 : g_liveOffsetSec / 3600.0),
               (g_isTester ? "yes" : "no"));

   if(!g_isTester && !InpEnableTrading)
      Print("ForexLAB: trading is disabled (InpEnableTrading=false). The EA only monitors the market.");
   Print("WARNING: research prototype. Backtests do not guarantee future results; a stop loss is always sent.");
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   if(!g_isTester)
      EventKillTimer();
   g_openTicket = 0;
  }

void OnTimer()
  {
   if(g_isTester)
      return;
   int previous = g_liveOffsetSec;
   if(!ResolveLiveOffset())
     {
      Print("ForexLAB: server offset refresh failed");
      return;
     }
   if(InpVerbose && previous != g_liveOffsetSec)
      PrintFormat("ForexLAB: server offset is now %+.1f h", g_liveOffsetSec / 3600.0);
  }

void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD)
      return;
   ulong deal = trans.deal;
   if(deal == 0 || !HistoryDealSelect(deal))
      return;
   if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol)
      return;
   if(HistoryDealGetInteger(deal, DEAL_MAGIC) != InpMagic)
      return;

   ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal, DEAL_ENTRY);
   if(entry == DEAL_ENTRY_IN)
     {
      g_openTicket = (ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID);
      if(InpVerbose)
         PrintFormat("ForexLAB: fill deal=%I64u price=%.3f volume=%.2f sl=%.3f", deal,
                     HistoryDealGetDouble(deal, DEAL_PRICE),
                     HistoryDealGetDouble(deal, DEAL_VOLUME), g_slPrice);
      return;
     }
   if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
     {
      double net = HistoryDealGetDouble(deal, DEAL_PROFIT)
                   + HistoryDealGetDouble(deal, DEAL_SWAP)
                   + HistoryDealGetDouble(deal, DEAL_COMMISSION);
      PrintFormat("TF_CLOSED deal=%I64u utc=%s price=%.3f net=%.2f %s sl=%.3f",
                  deal,
                  TimeToString(ToUtc((datetime)HistoryDealGetInteger(deal, DEAL_TIME)),
                               TIME_DATE | TIME_SECONDS),
                  HistoryDealGetDouble(deal, DEAL_PRICE), net,
                  AccountInfoString(ACCOUNT_CURRENCY), g_slPrice);
      g_openTicket = 0;
      g_slPrice    = 0.0;
     }
  }

void OnTick()
  {
   datetime utc = ToUtc(TimeCurrent());

   //--- exit management comes first, so no entry can happen while a position is open
   ManageOpenPosition(utc);

   ulong ticket = 0;
   if(CountEAPositions(ticket) > 0)
      return;

   datetime tokyo = (datetime)(utc + 9 * 3600);       // Tokyo local time
   string tag = "";
   if(!IsTradingDay(tokyo, tag))
      return;

   datetime tokyoDay = DayStart(tokyo);
   if(g_lastTradeDay == tokyoDay)
      return;                                         // no duplicates on the same Tokyo date

   int secOfDay = (int)(utc % 86400);
   if(secOfDay < InpEntryStartSec || secOfDay > InpEntryEndSec)
      return;                                         // never fill after the deadline

   //--- restart protection: history may already hold today's entry
   if(AlreadyTradedToday(utc))
     {
      g_lastTradeDay = tokyoDay;
      return;
     }

   TryEntry(utc, tokyoDay);
  }
//+------------------------------------------------------------------+
