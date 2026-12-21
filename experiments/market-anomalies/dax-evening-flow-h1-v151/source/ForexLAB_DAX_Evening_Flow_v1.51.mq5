//+------------------------------------------------------------------+
//  ForexLAB Open Source Research | DAX Evening Flow v1.51 | MT5
//  ForexLAB research edition: https://ea-forexlab.com/
//  Prepared for the ForexLAB open-code research series.
//  v1.51 groups inputs by function; trading logic and defaults are unchanged.
//  Research edition by ForexLAB.
//+------------------------------------------------------------------+
//  A long-only intraday model calibrated for German 40 H1.
//  It evaluates the completed candle, then enters on the next candle's
//  first tick when all three filters accept it:
//    - normalized close displacement over PriceLookbackBars is below its ceiling;
//    - mean tick activity over ActivityLookbackBars divided by the immediately
//      preceding, non-overlapping ActivityReferenceBars mean is below the
//      RelativeActivityCeiling (relative mode, default);
//    - directional activity over FlowLookbackBars normalized by the sample
//      deviation of tick activity over FlowNormalizationBars and sqrt of the
//      flow lookback exceeds its floor.
//  Absolute activity mode reproduces the v1.20 filter with the original
//  lookbacks and ceilings. Relative defaults are research hypotheses, not
//  calibrated settings. All windows use completed candles only for entries.
//  Directional activity is weighted continuously by the close location
//  within each candle: tick volume * (2 * relative close location - 1).
//
//  Default signal candles: 17:00 through 20:59, Monday-Friday, server time.
//  H1 entries normally occur from 18:00 to 21:00, within the configured
//  execution window. Stop and target are 4.0 and 1.5 times Wilder ATR(14).
//  The EA schedules liquidation five minutes before the configured daily
//  deadline (23:00) or an earlier trading-session end, whichever comes first.
//  An overdue position is retried on subsequent ticks, including after a
//  trading break or day rollover. A 200-candle time exit also applies.
//  Only positions with the configured strategy ID and chart symbol are managed.
//
//  Calibration assumptions: broker server UTC+2/UTC+3 following US DST.
//  Relative activity removes a constant multiplicative tick-count scale.
//  Differences in broker sessions, missing ticks and relative volume patterns
//  still matter. The Journal records measured activity and ratio diagnostics.
//  All chart symbols and intervals use identical signal and execution rules.
//  Every entry requires all three filters; the configured server-clock windows
//  always apply. No tester-only entries are used.
//  Fixed volume mode preserves the original lot-step and minimum-lot behavior.
//  Optional ATR-capped volume scales the requested base lot by min(1, reference
//  ATR / current closed-bar ATR). It is rounded DOWN to the broker volume step;
//  orders below the minimum are skipped, never rounded up to increase exposure.
//  The default ATR reference (50 price units) is a research hypothesis, not a
//  recommended risk setting. Stop and target formulas are unchanged.
//  Order rejection, session gaps or missing ticks may prevent liquidation.
//+------------------------------------------------------------------+
#property copyright "ForexLAB"
#property version   "1.51"
#property link      "https://ea-forexlab.com/"
#property strict
#property description "ForexLAB Open Source Research | DAX Evening Flow v1.51"
#property description "ForexLAB research edition. Intraday long-only model for German 40 H1."

#property description "Research edition: adjustable signal windows and relative or absolute tick activity."
#property description "Fixed or volatility-capped volume; ATR stop/target and server-clock liquidation."

#include <Trade/Trade.mqh>

// Fixed sizing remains the default for exact v1.40 comparisons.
enum PositionVolumeKind
{
   VOLUME_FIXED = 0,       // Original fixed-volume behavior
   VOLUME_ATR_CAPPED = 1   // Reduce base volume as volatility rises
};

// Execution configuration
input group "01. Trading and position sizing"
input bool    TradingEnabled            = true;    // Enable new positions
input double  OrderVolume               = 0.01;    // Base volume (lots)
input PositionVolumeKind VolumeSizingMode = VOLUME_FIXED; // Position volume mode
input double  VolumeATRReference        = 50.0;    // ATR(14) reference in raw price units (not points)

// Activity mode: absolute retains the v1.20 baseline for controlled comparisons.
enum ActivityFilterKind
{
   ACTIVITY_ABSOLUTE = 0, // Absolute mean tick count (baseline)
   ACTIVITY_RELATIVE = 1  // Recent mean / previous reference mean
};

// Signal filter settings
input group "02. Price deviation filter"
input int     PriceLookbackBars         = 80;     // Price deviation lookback
input double  PriceDeviationCeiling     = 2.0;    // Upper limit: normalized close displacement

input group "03. Market activity filter"
input ActivityFilterKind ActivityFilterMode = ACTIVITY_RELATIVE; // Activity filter mode
input int     ActivityLookbackBars      = 252;    // Recent mean tick count lookback
input double  ActivityCeiling           = 2520;   // Absolute activity ceiling (absolute mode only)
input int     ActivityReferenceBars     = 1008;   // Prior non-overlapping reference lookback
input double  RelativeActivityCeiling   = 0.90;   // Recent mean / prior mean ceiling (relative mode)

input group "04. Directional flow filter"
input int     FlowLookbackBars          = 20;     // Directional flow accumulation lookback
input int     FlowNormalizationBars     = 50;     // Tick-count sample deviation lookback
input double  FlowStrengthFloor         = 0.6;    // Lower limit: normalized directional flow

// Server-clock windows and calendar
input group "05. Trading hours and weekdays"
input int     SignalFromHour            = 17;      // Signal candle opening hour, first (server)
input int     SignalThroughHour         = 20;      // Signal candle opening hour, last inclusive (server)
input int     ExecutionFromHour         = 17;      // Execution candle opening hour, first (server)
input int     ExecutionThroughHour      = 22;      // Execution candle opening hour, last inclusive (server)
input int     ActiveWeekdays            = 31;      // Weekday flags: Mon=1 Tue=2 Wed=4 Thu=8 Fri=16

// Position exit settings
input group "06. Stop, target and maximum holding"
input double  StopRangeFactor           = 4.0;     // Stop distance multiplier of ATR(14)
input double  ProfitRangeFactor         = 1.5;     // Profit distance multiplier of ATR(14)
input int     MaximumHoldingCandles     = 200;     // Maximum position age (candles)

input group "07. Session liquidation and retries"
input int     LiquidationHour           = 23;      // Daily liquidation deadline (server; 24 = midnight)
input int     ExitLeadMinutes           = 5;       // Minutes before daily deadline or session end
input int     ExitRetrySeconds          = 5;       // Minimum seconds between attempts per ticket

// Execution limits and position ownership
input group "08. Execution and position ownership"
input int     SpreadLimitPoints         = 0;       // Maximum permitted spread in points; 0 disables
input long    StrategyIdentifier        = 273040;  // Position ownership ID

// Runtime state

CTrade   executionEngine;
datetime observedCandle = 0;

int    countExamined = 0, countDeviationRejects = 0, countActivityRejects = 0, countFlowRejects = 0,
       countQualified = 0, countPreparationRejects = 0, countExecutionRejects = 0, countPurchases = 0;
double measuredActivityTotal = 0;
int    measuredActivitySamples = 0;
double measuredRatioTotal = 0;
int    measuredRatioSamples = 0;
int    countActivityUnavailable = 0;
int    countAdaptiveReduced = 0, countAdaptiveTooSmall = 0, countAdaptiveInvalid = 0;
double adaptiveVolumeTotal = 0;
int    adaptiveVolumeSamples = 0;

// Track pending exits independently for each owned position ticket.
struct ExitTracker
{
   ulong    ticket;
   datetime openedAt;
   datetime dayEnd;
   datetime deadline;
   datetime lastAttempt;
   bool     pending;
   bool     overnightReported;
   string   reason;
};
ExitTracker exitTrackers[];
int countExitRequests = 0, countExitAttempts = 0, countExitRetries = 0,
    countExitConfirmed = 0, countExitUnconfirmed = 0, countExitAlreadyGone = 0,
    countOvernightObserved = 0, countCutoffEntryRejects = 0, countClosedSessionRejects = 0;

#define MISSING_READING EMPTY_VALUE

//----------------------------------------------------------------------
// Chart context and clock utilities
//----------------------------------------------------------------------

bool IsGermanIndex()
{
   string symbolUppercase = _Symbol;
   StringToUpper(symbolUppercase);
   return(StringFind(symbolUppercase, "GER40") >= 0 || StringFind(symbolUppercase, "DE40") >= 0 ||
          StringFind(symbolUppercase, "DAX") >= 0   || StringFind(symbolUppercase, "GER30") >= 0 ||
          StringFind(symbolUppercase, "DE30") >= 0  || StringFind(symbolUppercase, "GERMANY40") >= 0 ||
          StringFind(symbolUppercase, "DEU40") >= 0);
}

void DescribeChartContext()
{
   if(!IsGermanIndex())
   {
      string notice = StringFormat("DAX Evening Flow was calibrated for the German 40 index. Current chart: %s; "
                                "orders on %s still use that calibration.", _Symbol, _Symbol);
      Print("Chart context warning: ", notice);
      if(!MQLInfoInteger(MQL_TESTER))
         Alert(notice);
   }
   if(_Period != PERIOD_H1)
      PrintFormat("Interval mismatch: H1 calibration; active interval %s.", EnumToString(_Period));
}

int CandleServerHour(int shift)
{
   MqlDateTime candleClock;
   TimeToStruct(CandleTimestamp(shift), candleClock);
   return(candleClock.hour);
}

int CandleWeekdayIndex(int shift)
{
   MqlDateTime candleClock;
   TimeToStruct(CandleTimestamp(shift), candleClock);
   return(candleClock.day_of_week == 0 ? 6 : candleClock.day_of_week - 1);
}

string WeekdaySummary()
{
   string weekdayNames[5] = {"Monday", "Tuesday", "Wednesday", "Thursday", "Friday"};
   string summary = "";
   for(int dayIndex = 0; dayIndex < 5; dayIndex++)
      if((ActiveWeekdays & (1 << dayIndex)) != 0)
         summary += (summary == "" ? "" : ", ") + weekdayNames[dayIndex];
   return(summary);
}

string FormatAdjustedClock(int minuteOfDay, int hourAdjustment)
{
   int adjustedMinute = ((minuteOfDay + hourAdjustment * 60) % 1440 + 1440) % 1440;
   return(StringFormat("%02d:%02d", adjustedMinute / 60, adjustedMinute % 60));
}

//----------------------------------------------------------------------
// Historical series and numerical primitives
//----------------------------------------------------------------------

bool IsMissing(double value)
{
   return(value == EMPTY_VALUE || !MathIsValidNumber(value));
}

double   CandleClose(int shift) { return(iClose(_Symbol, _Period, shift)); }

double   CandleHigh(int shift) { return(iHigh(_Symbol, _Period, shift)); }

double   CandleLow(int shift) { return(iLow(_Symbol, _Period, shift)); }

double   CandleTicks(int shift) { return((double)iTickVolume(_Symbol, _Period, shift)); }

datetime CandleTimestamp(int shift) { return(iTime(_Symbol, _Period, shift)); }

int      HistoryCount() { return(Bars(_Symbol, _Period)); }

double DivideIfDefined(double numerator, double denominator)
{
   if(denominator == 0 || IsMissing(numerator) || IsMissing(denominator))
      return(MISSING_READING);
   return(numerator / denominator);
}

double RangeIncludingGap(int shift)
{
   double previousClose = CandleClose(shift + 1);
   return(MathMax(CandleHigh(shift) - CandleLow(shift), MathMax(MathAbs(CandleHigh(shift) - previousClose), MathAbs(CandleLow(shift) - previousClose))));
}

// Wilder smoothing, with the original warm-up length and starting range.
double SmoothedRange(int length, int shift)
{
   int warmupBars = length * 12;
   if(shift + warmupBars + 2 > HistoryCount())
      warmupBars = HistoryCount() - shift - 3;
   if(warmupBars < length)
      return(MISSING_READING);
   double smoothed = RangeIncludingGap(shift + warmupBars);
   double smoothingWeight = 1.0 / length;
   for(int cursor = shift + warmupBars - 1; cursor >= shift; cursor--)
      smoothed = smoothed + smoothingWeight * (RangeIncludingGap(cursor) - smoothed);
   return(smoothed);
}

double MeanClose(int length, int shift)
{
   double closeTotal = 0;
   for(int offset = 0; offset < length; offset++)
      closeTotal += CandleClose(shift + offset);
   return(closeTotal / length);
}

// Sample deviation; denominator is length - 1, not length.
double CloseSampleDeviation(int length, int shift)
{
   double mean = MeanClose(length, shift), squaredError = 0;
   for(int offset = 0; offset < length; offset++)
      squaredError += MathPow(CandleClose(shift + offset) - mean, 2);
   return(MathSqrt(squaredError / (length - 1)));
}

double MeanTickActivity(int length, int shift)
{
   double activityTotal = 0;
   for(int offset = 0; offset < length; offset++)
      activityTotal += CandleTicks(shift + offset);
   return(activityTotal / length);
}

// Sample dispersion of the broker-reported tick counts.
double ActivitySampleDeviation(int length, int shift)
{
   double mean = MeanTickActivity(length, shift), squaredError = 0;
   for(int offset = 0; offset < length; offset++)
      squaredError += MathPow(CandleTicks(shift + offset) - mean, 2);
   return(MathSqrt(squaredError / (length - 1)));
}

double RelativeCloseLocation(int shift)
{
   return(DivideIfDefined(CandleClose(shift) - CandleLow(shift), CandleHigh(shift) - CandleLow(shift)));
}

// Close location weights the tick count between -1 and +1.
double WeightedDirectionalActivity(int shift)
{
   double relativeLocation = RelativeCloseLocation(shift);
   if(IsMissing(relativeLocation))
      relativeLocation = 0.5;
   return(CandleTicks(shift) * (2.0 * relativeLocation - 1.0));
}

//----------------------------------------------------------------------
// Entry model: three sequential filters
//----------------------------------------------------------------------

double PriceDeviation(int shift)
{
   if(shift + (long)PriceLookbackBars > HistoryCount())
      return(MISSING_READING);
   return(DivideIfDefined(CandleClose(shift) - MeanClose(PriceLookbackBars, shift),
                          CloseSampleDeviation(PriceLookbackBars, shift)));
}

double RecentActivityMean(int shift)
{
   if(shift + (long)ActivityLookbackBars > HistoryCount())
      return(MISSING_READING);
   return(MeanTickActivity(ActivityLookbackBars, shift));
}

// The reference begins immediately BEFORE the recent window in series indexing.
// For shift=1, recent=252: recent shifts 1..252, reference shifts 253..1260.
// A zero/missing reference is not a valid trading signal.
double RelativeActivity(int shift, double recentMean)
{
   if(IsMissing(recentMean) || recentMean < 0 ||
      shift + (long)ActivityLookbackBars + ActivityReferenceBars > HistoryCount())
      return(MISSING_READING);
   double referenceMean = MeanTickActivity(ActivityReferenceBars, shift + ActivityLookbackBars);
   if(IsMissing(referenceMean) || referenceMean <= 0)
      return(MISSING_READING);
   return(DivideIfDefined(recentMean, referenceMean));
}

double DirectionalFlow(int shift)
{
   if(shift + (long)MathMax(FlowLookbackBars, FlowNormalizationBars) > HistoryCount())
      return(MISSING_READING);
   double signedActivityTotal = 0;
   for(int offset = 0; offset < FlowLookbackBars; offset++)
      signedActivityTotal += WeightedDirectionalActivity(shift + offset);
   return(DivideIfDefined(signedActivityTotal,
                          ActivitySampleDeviation(FlowNormalizationBars, shift) * MathSqrt((double)FlowLookbackBars)));
}

// Preserve the original filter order: diagnostic counters depend on early returns.
bool EvaluateEntryFilters(int shift)
{
   countExamined++;

   double deviation = PriceDeviation(shift);
   if(IsMissing(deviation) || !(deviation < PriceDeviationCeiling))
   {
      countDeviationRejects++;
      return(false);
   }

   double activity = RecentActivityMean(shift);
   if(!IsMissing(activity))
   {
      measuredActivityTotal += activity;
      measuredActivitySamples++;
   }
   double activityReading = activity;
   double activityLimit = ActivityCeiling;
   if(ActivityFilterMode == ACTIVITY_RELATIVE)
   {
      activityReading = RelativeActivity(shift, activity);
      activityLimit = RelativeActivityCeiling;
      if(!IsMissing(activityReading))
      {
         measuredRatioTotal += activityReading;
         measuredRatioSamples++;
      }
   }
   if(IsMissing(activityReading) || !(activityReading < activityLimit))
   {
      if(IsMissing(activityReading))
         countActivityUnavailable++;
      countActivityRejects++;
      return(false);
   }

   double flow = DirectionalFlow(shift);
   if(IsMissing(flow) || !(flow > FlowStrengthFloor))
   {
      countFlowRejects++;
      return(false);
   }

   countQualified++;
   return(true);
}

//----------------------------------------------------------------------
// Position volume: original fixed sizing and optional volatility cap
//----------------------------------------------------------------------

bool FitOrderVolume(double &volume)
{
   double lotIncrement = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(lotIncrement > 0)
      volume = MathFloor(volume / lotIncrement + 1e-9) * lotIncrement;
   volume = MathMax(volume, SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN));
   return(volume > 0);
}

// Return 1 on success, 0 below broker minimum, -1 for invalid parameters.
// This helper depends only on explicit inputs and can be tested independently.
int CalculateATRCappedVolume(double baseVolume, double currentATR, double referenceATR,
                             double lotStep, double minimumLot, double maximumLot,
                             double &rawVolume, double &fittedVolume)
{
   rawVolume = 0.0;
   fittedVolume = 0.0;
   if(!MathIsValidNumber(baseVolume) || !MathIsValidNumber(currentATR) ||
      !MathIsValidNumber(referenceATR) || !MathIsValidNumber(lotStep) ||
      !MathIsValidNumber(minimumLot) || !MathIsValidNumber(maximumLot) ||
      baseVolume <= 0.0 || currentATR <= 0.0 || referenceATR <= 0.0 ||
      lotStep <= 0.0 || minimumLot <= 0.0 || maximumLot < minimumLot)
      return(-1);

   double scaleFactor = MathMin(1.0, referenceATR / currentATR);
   rawVolume = MathMin(baseVolume * scaleFactor, maximumLot);
   if(!MathIsValidNumber(rawVolume) || rawVolume <= 0.0)
      return(-1);

   // Floor instead of rounding to nearest. The epsilon only corrects floating
   // representation at a valid grid point; it must not increase exposure.
   double epsilon = lotStep * 1e-8;
   double candidate = NormalizeDouble(MathFloor(rawVolume / lotStep + 1e-9) * lotStep, 8);
   if(candidate > rawVolume + epsilon)
      candidate = NormalizeDouble(candidate - lotStep, 8);
   if(candidate < minimumLot - epsilon || candidate <= 0.0)
      return(0);
   if(candidate > maximumLot + epsilon || candidate > baseVolume + epsilon ||
      candidate > rawVolume + epsilon)
      return(-1);
   fittedVolume = candidate;
   return(1);
}

bool PrepareEntryVolume(double currentATR, double &volume)
{
   if(VolumeSizingMode == VOLUME_FIXED)
      return(FitOrderVolume(volume));

   double minimumLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maximumLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double rawVolume, fittedVolume;
   int status = CalculateATRCappedVolume(OrderVolume, currentATR, VolumeATRReference,
                                         lotStep, minimumLot, maximumLot, rawVolume, fittedVolume);
   if(status == 0)
   {
      countAdaptiveTooSmall++;
      Print("VOLUME skipped | ATR ", DoubleToString(currentATR, 4),
            " | desired lots ", DoubleToString(rawVolume, 8),
            " | broker minimum ", DoubleToString(minimumLot, 8));
      return(false);
   }
   if(status < 0)
   {
      countAdaptiveInvalid++;
      Print("VOLUME skipped | invalid ATR or broker volume specification");
      return(false);
   }
   if(fittedVolume < OrderVolume - lotStep * 1e-8)
      countAdaptiveReduced++;
   adaptiveVolumeTotal += fittedVolume;
   adaptiveVolumeSamples++;
   volume = fittedVolume;
   return(true);
}

//----------------------------------------------------------------------
// Position management and execution
//----------------------------------------------------------------------

// Server-calendar midnight for a timestamp (no local-clock conversion).
datetime ServerDayStart(datetime stamp)
{
   MqlDateTime calendar;
   TimeToStruct(stamp, calendar);
   calendar.hour = 0;
   calendar.min = 0;
   calendar.sec = 0;
   return(StructToTime(calendar));
}

// Use the session's time-of-day offsets, not the date part of the values.
// A session with end <= start crosses midnight (00:00..00:00 means 24h).
datetime SessionEndIfActive(datetime stamp, datetime dayStart, datetime from, datetime to)
{
   int startSecond = (int)(from % 86400);
   int endSecond = (int)(to % 86400);
   if(endSecond <= startSecond)
      endSecond += 86400;
   datetime begins = dayStart + startSecond;
   datetime ends = dayStart + endSecond;
   if(stamp >= begins && stamp < ends)
      return(ends);
   return(0);
}

// Search today's sessions and any overnight session that began yesterday.
// hasTodaySchedule distinguishes a known closed period from absent metadata.
bool FindActiveSessionEnd(datetime stamp, datetime &sessionEnd, bool &hasTodaySchedule)
{
   datetime today = ServerDayStart(stamp);
   sessionEnd = 0;
   hasTodaySchedule = false;
   for(int dayOffset = 0; dayOffset <= 1; dayOffset++)
   {
      datetime dayStart = today - dayOffset * 86400;
      MqlDateTime calendar;
      TimeToStruct(dayStart, calendar);
      datetime from, to;
      for(uint sessionIndex = 0; sessionIndex < 32; sessionIndex++)
      {
         if(!SymbolInfoSessionTrade(_Symbol, (ENUM_DAY_OF_WEEK)calendar.day_of_week,
                                    sessionIndex, from, to))
            break;
         if(dayOffset == 0)
            hasTodaySchedule = true;
         datetime ends = SessionEndIfActive(stamp, dayStart, from, to);
         if(ends > 0 && (sessionEnd == 0 || ends < sessionEnd))
            sessionEnd = ends;
      }
   }
   return(sessionEnd > 0);
}

// Opening-session deadline remains attached to the position even after reopening.
datetime BufferedDeadline(datetime stamp, bool &knownClosedSession)
{
   datetime deadline = ServerDayStart(stamp) + LiquidationHour * 3600;
   datetime sessionEnd;
   bool hasTodaySchedule;
   bool activeSession = FindActiveSessionEnd(stamp, sessionEnd, hasTodaySchedule);
   knownClosedSession = hasTodaySchedule && !activeSession;
   if(activeSession && sessionEnd < deadline)
      deadline = sessionEnd;
   return(deadline - ExitLeadMinutes * 60);
}

bool EntryBeforeDeadline(datetime now)
{
   bool knownClosedSession;
   datetime cutoff = BufferedDeadline(now, knownClosedSession);
   if(knownClosedSession)
   {
      countClosedSessionRejects++;
      return(false);
   }
   if(now >= cutoff)
   {
      countCutoffEntryRejects++;
      return(false);
   }
   return(true);
}

int LocateExitTracker(ulong ticket, datetime openedAt)
{
   for(int index = 0; index < ArraySize(exitTrackers); index++)
      if(exitTrackers[index].ticket == ticket && exitTrackers[index].openedAt == openedAt)
         return(index);
   int index = ArraySize(exitTrackers);
   if(ArrayResize(exitTrackers, index + 1) != index + 1)
   {
      Print("Exit tracking allocation failed for #", ticket);
      return(-1);
   }
   bool knownClosedSession;
   exitTrackers[index].ticket = ticket;
   exitTrackers[index].openedAt = openedAt;
   exitTrackers[index].dayEnd = ServerDayStart(openedAt) + 86400;
   exitTrackers[index].deadline = BufferedDeadline(openedAt, knownClosedSession);
   exitTrackers[index].lastAttempt = 0;
   exitTrackers[index].pending = false;
   exitTrackers[index].overnightReported = false;
   exitTrackers[index].reason = "";
   return(index);
}

void QueueExit(int index, string reason)
{
   if(exitTrackers[index].pending)
      return;
   exitTrackers[index].pending = true;
   exitTrackers[index].reason = reason;
   countExitRequests++;
   Print("EXIT queued #", exitTrackers[index].ticket, " | ", reason,
         " | cutoff ", TimeToString(exitTrackers[index].deadline, TIME_DATE | TIME_SECONDS));
}

// The CTrade boolean alone is not proof of execution. Re-select the ticket
// after checking the trade server response; leave partial/rejected exits pending.
void AttemptExit(int index, datetime now)
{
   ulong ticket = exitTrackers[index].ticket;
   if(exitTrackers[index].lastAttempt != 0 && now >= exitTrackers[index].lastAttempt &&
      now - exitTrackers[index].lastAttempt < ExitRetrySeconds)
      return;
   if(exitTrackers[index].lastAttempt != 0)
      countExitRetries++;
   exitTrackers[index].lastAttempt = now;
   countExitAttempts++;

   ResetLastError();
   bool submitted = executionEngine.PositionClose(ticket);
   uint responseCode = executionEngine.ResultRetcode();
   string responseText = executionEngine.ResultRetcodeDescription();
   int localError = GetLastError();
   bool remains = PositionSelectByTicket(ticket);
   if(!remains && submitted &&
      (responseCode == TRADE_RETCODE_DONE || responseCode == TRADE_RETCODE_DONE_PARTIAL))
   {
      countExitConfirmed++;
      Print("EXIT confirmed #", ticket, " | ", exitTrackers[index].reason,
            " | retcode ", responseCode, " ", responseText);
      return;
   }
   if(!remains)
   {
      countExitAlreadyGone++;
      Print("EXIT position no longer present #", ticket,
            " | retcode ", responseCode, " ", responseText, " | local error ", localError);
      return;
   }
   countExitUnconfirmed++;
   Print("EXIT pending/retry #", ticket, " | retcode ", responseCode, " ", responseText,
         " | local error ", localError, " | remaining lots ",
         DoubleToString(PositionGetDouble(POSITION_VOLUME), 8));
}

// Returns true if an owned position existed at the beginning of this tick.
// This also prevents a fresh entry on the same candle as an overdue exit.
bool ManageOwnedPositions(datetime now, bool newCandle)
{
   bool hadOwnedPosition = false;
   for(int positionIndex = PositionsTotal() - 1; positionIndex >= 0; positionIndex--)
   {
      ulong ticket = PositionGetTicket(positionIndex);
      if(!PositionSelectByTicket(ticket))
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != StrategyIdentifier ||
         PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;
      hadOwnedPosition = true;
      datetime openedAt = (datetime)PositionGetInteger(POSITION_TIME);
      int tracker = LocateExitTracker(ticket, openedAt);
      if(tracker < 0)
         continue;

      // Refresh earlier deadlines only. Never postpone a cached exit cutoff.
      if(newCandle && now < exitTrackers[tracker].dayEnd)
      {
         bool knownClosedSession;
         datetime refreshed = BufferedDeadline(now, knownClosedSession);
         if(refreshed < exitTrackers[tracker].deadline)
            exitTrackers[tracker].deadline = refreshed;
      }
      if(now >= exitTrackers[tracker].dayEnd)
      {
         if(!exitTrackers[tracker].overnightReported)
         {
            exitTrackers[tracker].overnightReported = true;
            countOvernightObserved++;
            Print("EXIT overnight carry observed #", ticket, " | opened ",
                  TimeToString(openedAt, TIME_DATE | TIME_SECONDS));
         }
         QueueExit(tracker, "overdue exit after server-day rollover");
      }
      if(now >= exitTrackers[tracker].deadline)
         QueueExit(tracker, "buffered daily/session deadline");
      if(newCandle && !exitTrackers[tracker].pending)
      {
         int held = iBarShift(_Symbol, _Period, openedAt, false);
         if(held >= MaximumHoldingCandles)
            QueueExit(tracker, StringFormat("holding limit: %d bars", held));
      }
      if(exitTrackers[tracker].pending)
         AttemptExit(tracker, now);
   }
   // Clear stale trackers when flat; prune old ticket records on new candles.
   if(!hadOwnedPosition)
   {
      if(ArraySize(exitTrackers) > 0)
         ArrayResize(exitTrackers, 0);
   }
   else if(newCandle)
   {
      for(int index = ArraySize(exitTrackers) - 1; index >= 0; index--)
      {
         if(PositionSelectByTicket(exitTrackers[index].ticket))
            continue;
         int last = ArraySize(exitTrackers) - 1;
         if(index != last)
            exitTrackers[index] = exitTrackers[last];
         ArrayResize(exitTrackers, last);
      }
   }
   return(hadOwnedPosition);
}

void SubmitLongOrder()
{
   double rangeEstimate = SmoothedRange(14, 1);
   if(IsMissing(rangeEstimate) || rangeEstimate <= 0)
      return;

   double entryQuote = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(entryQuote <= 0)
      return;

   int quoteDigits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double stopPrice   = NormalizeDouble(entryQuote - StopRangeFactor   * rangeEstimate, quoteDigits);
   double targetPrice   = NormalizeDouble(entryQuote + ProfitRangeFactor * rangeEstimate, quoteDigits);
   double volume = OrderVolume;

   if(!PrepareEntryVolume(rangeEstimate, volume))
   {
      countPreparationRejects++;
      return;
   }

   if(executionEngine.Buy(volume, _Symbol, entryQuote, stopPrice, targetPrice, "DAX Evening Flow") &&
      executionEngine.ResultRetcode() == TRADE_RETCODE_DONE)
   {
      Print("Long filled: ", DoubleToString(volume, 2), " ", _Symbol, " at ", DoubleToString(executionEngine.ResultPrice(), quoteDigits),
            " | stop ", DoubleToString(stopPrice, quoteDigits), " | target ", DoubleToString(targetPrice, quoteDigits),
            " | range ", DoubleToString(rangeEstimate, quoteDigits));
      countPurchases++;
   }
   else
   {
      countExecutionRejects++;
      Print("Entry rejected: ", executionEngine.ResultRetcode(), " ", executionEngine.ResultRetcodeDescription());
   }
}

//----------------------------------------------------------------------
// Terminal event handlers
//----------------------------------------------------------------------

// Record the current candle so attachment does not trigger a mid-candle entry.
int OnInit()
{
   if(PriceLookbackBars < 2 || ActivityLookbackBars < 1 ||
      FlowLookbackBars < 1 || FlowNormalizationBars < 2 ||
      !MathIsValidNumber(PriceDeviationCeiling) || !MathIsValidNumber(FlowStrengthFloor))
   {
      Print("Invalid research configuration: signal lookbacks or thresholds.");
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(ActivityFilterMode == ACTIVITY_ABSOLUTE)
   {
      if(!MathIsValidNumber(ActivityCeiling) || ActivityCeiling <= 0)
         return(INIT_PARAMETERS_INCORRECT);
   }
   else if(ActivityFilterMode == ACTIVITY_RELATIVE)
   {
      if(ActivityReferenceBars < 1 || !MathIsValidNumber(RelativeActivityCeiling) ||
         RelativeActivityCeiling <= 0)
         return(INIT_PARAMETERS_INCORRECT);
   }
   else
      return(INIT_PARAMETERS_INCORRECT);

   if(LiquidationHour < 1 || LiquidationHour > 24 || ExitLeadMinutes < 1 ||
      ExitLeadMinutes >= LiquidationHour * 60 || ExitRetrySeconds < 1 ||
      MaximumHoldingCandles < 1)
   {
      Print("Invalid exit configuration: deadline, buffer, retry interval or holding limit.");
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(!MathIsValidNumber(OrderVolume) || OrderVolume <= 0)
   {
      Print("Invalid configuration: order volume must be positive.");
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(VolumeSizingMode != VOLUME_FIXED && VolumeSizingMode != VOLUME_ATR_CAPPED)
      return(INIT_PARAMETERS_INCORRECT);
   if(VolumeSizingMode == VOLUME_ATR_CAPPED)
   {
      if(!MathIsValidNumber(VolumeATRReference) || VolumeATRReference <= 0)
      {
         Print("Invalid configuration: ATR volume reference must be positive.");
         return(INIT_PARAMETERS_INCORRECT);
      }
      double minimumLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
      if(minimumLot > 0 && OrderVolume < minimumLot - MathMax(lotStep, minimumLot) * 1e-8)
      {
         Print("Invalid adaptive sizing configuration: base volume ", DoubleToString(OrderVolume, 8),
               " is below broker minimum ", DoubleToString(minimumLot, 8),
               ". Adaptive sizing never raises the requested volume.");
         return(INIT_PARAMETERS_INCORRECT);
      }
   }
   if(ActiveWeekdays < 1 || ActiveWeekdays > 31)
   {
      Print("Invalid configuration: weekday bitmask must be between 1 and 31.");
      return(INIT_PARAMETERS_INCORRECT);
   }
   if(SignalFromHour > SignalThroughHour || ExecutionFromHour > ExecutionThroughHour)
   {
      Print("Invalid configuration: a window begins after its closing hour.");
      return(INIT_PARAMETERS_INCORRECT);
   }

   executionEngine.SetExpertMagicNumber(StrategyIdentifier);
   executionEngine.SetDeviationInPoints(20);
   executionEngine.SetAsyncMode(false);

   observedCandle = iTime(_Symbol, _Period, 0);

   DescribeChartContext();

   PrintFormat("Market %s / interval %s / buy-side only / enabled weekdays: %s",
               _Symbol, EnumToString(_Period), WeekdaySummary());
   PrintFormat("Signal candle window %02d:00-%02d:59; execution window %02d:00-%02d:59; daily liquidation %02d:00 (server clock).",
               SignalFromHour, SignalThroughHour, ExecutionFromHour, ExecutionThroughHour, LiquidationHour);

   PrintFormat("Exit settings | lead %d minutes | retry %d seconds | overdue catch-up enabled", ExitLeadMinutes, ExitRetrySeconds);
   if(VolumeSizingMode == VOLUME_ATR_CAPPED)
      PrintFormat("Volume mode: ATR-capped | base %.8f | reference ATR %.4f | minimum %.8f | step %.8f | below minimum: skip",
                  OrderVolume, VolumeATRReference, SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN),
                  SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP));
   else
      PrintFormat("Volume mode: original fixed sizing | requested %.8f", OrderVolume);
   PrintFormat("Research settings | price %d / %.4f | flow %d / dispersion %d / %.4f",
               PriceLookbackBars, PriceDeviationCeiling, FlowLookbackBars, FlowNormalizationBars, FlowStrengthFloor);
   double activity = RecentActivityMean(1);
   if(ActivityFilterMode == ACTIVITY_RELATIVE)
   {
      PrintFormat("Activity mode: relative | recent %d | prior reference %d | ratio ceiling %.4f",
                  ActivityLookbackBars, ActivityReferenceBars, RelativeActivityCeiling);
      double ratio = RelativeActivity(1, activity);
      if(!IsMissing(ratio))
         PrintFormat("Initial activity: recent mean %.2f | relative ratio %.4f", activity, ratio);
      else
         Print("Activity reference not yet available; entries require sufficient closed-bar history.");
   }
   else
   {
      PrintFormat("Activity mode: absolute | recent %d | mean tick-count ceiling %.2f",
                  ActivityLookbackBars, ActivityCeiling);
      if(!IsMissing(activity))
         PrintFormat("Initial mean tick activity: %.2f", activity);
   }

   if(!MQLInfoInteger(MQL_TESTER))
   {
      int serverUtcOffset = (int)MathRound((double)(TimeCurrent() - TimeGMT()) / 3600.0);
      PrintFormat("Trading server UTC%+d | signal window %s-%s UTC | liquidation %s UTC.",
                  serverUtcOffset,
                  FormatAdjustedClock(SignalFromHour * 60, -serverUtcOffset),
                  FormatAdjustedClock(SignalThroughHour * 60 + 59, -serverUtcOffset),
                  FormatAdjustedClock(LiquidationHour * 60, -serverUtcOffset));
      if(serverUtcOffset != 2 && serverUtcOffset != 3)
         PrintFormat("Clock mismatch: source calibration used UTC+2 in winter and UTC+3 in summer. This server is UTC%+d; "
                     "identical server hours therefore refer to different actual times. Adjust both trading windows "
                     "and the liquidation hour by the offset difference.", serverUtcOffset);
   }

   PrintFormat("DAX Evening Flow initialized | volume %.2f | strategy ID %d.", OrderVolume, (int)StrategyIdentifier);
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int shutdownReason)
{
   if(!MQLInfoInteger(MQL_TESTER))
      return;
   PrintFormat("TEST SUMMARY | examined candles: %d", countExamined);
   PrintFormat("TEST SUMMARY | rejected by price deviation: %d", countDeviationRejects);
   PrintFormat("TEST SUMMARY | rejected by activity ceiling: %d", countActivityRejects);
   PrintFormat("TEST SUMMARY | rejected by directional flow: %d", countFlowRejects);
   PrintFormat("TEST SUMMARY | activity unavailable: %d | raw activity samples %d | mean %.2f",
               countActivityUnavailable, measuredActivitySamples,
               measuredActivitySamples > 0 ? measuredActivityTotal / measuredActivitySamples : 0.0);
   if(ActivityFilterMode == ACTIVITY_RELATIVE)
      PrintFormat("TEST SUMMARY | relative activity samples %d | mean ratio %.4f | ceiling %.4f",
                  measuredRatioSamples, measuredRatioSamples > 0 ? measuredRatioTotal / measuredRatioSamples : 0.0,
                  RelativeActivityCeiling);
   else
      PrintFormat("TEST SUMMARY | absolute activity ceiling %.2f", ActivityCeiling);
   PrintFormat("TEST SUMMARY | qualified %d | filled %d | preparation skips %d | execution rejections %d",
               countQualified, countPurchases, countPreparationRejects, countExecutionRejects);
   PrintFormat("EXIT SUMMARY | queued %d | attempts %d | retries %d | confirmed %d | unconfirmed attempts %d | already gone %d",
               countExitRequests, countExitAttempts, countExitRetries, countExitConfirmed, countExitUnconfirmed, countExitAlreadyGone);
   PrintFormat("EXIT SUMMARY | overnight positions observed %d | blocked at cutoff %d | blocked in known closed session %d",
               countOvernightObserved, countCutoffEntryRejects, countClosedSessionRejects);
   if(VolumeSizingMode == VOLUME_ATR_CAPPED)
      PrintFormat("VOLUME SUMMARY | prepared %d | reduced %d | below minimum %d | invalid %d | average prepared volume %.8f",
                  adaptiveVolumeSamples, countAdaptiveReduced, countAdaptiveTooSmall, countAdaptiveInvalid,
                  adaptiveVolumeSamples > 0 ? adaptiveVolumeTotal / adaptiveVolumeSamples : 0.0);
}

// Exit deadlines and pending retries run on every tick; entries only on new candles.
void OnTick()
{
   datetime now = TimeCurrent();
   datetime currentCandle = iTime(_Symbol, _Period, 0);
   bool newCandle = (currentCandle > 0 && currentCandle != observedCandle);
   bool hadOwnedPosition = ManageOwnedPositions(now, newCandle);
   if(!newCandle)
      return;
   observedCandle = currentCandle;
   if(hadOwnedPosition)
      return;

   if(!TradingEnabled)
      return;

   MqlDateTime openingClock;
   TimeToStruct(currentCandle, openingClock);
   int executionHour = openingClock.hour;
   int closedCandleHour   = CandleServerHour(1);
   int closedCandleWeekday     = CandleWeekdayIndex(1);

   if(executionHour < ExecutionFromHour || executionHour > ExecutionThroughHour)
      return;
   if(closedCandleHour < SignalFromHour || closedCandleHour > SignalThroughHour)
      return;

   if(((ActiveWeekdays >> closedCandleWeekday) & 1) == 0)
      return;

   if(SpreadLimitPoints > 0 && SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) > SpreadLimitPoints)
      return;

   if(!EntryBeforeDeadline(now))
      return;

   if(!EvaluateEntryFilters(1))
      return;

   SubmitLongOrder();
}
