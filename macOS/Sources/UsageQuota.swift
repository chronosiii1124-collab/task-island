// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Always keep the provider's actual snapshot on screen. Only derived metrics
// use a tolerance for out-of-order concurrent replies and reset-clock jitter.
struct UsageQuotaTrend {
    static let resetTolerance=120.0
    static let confirmation=90.0
    let anchor:UsageQuota
    private(set) var last:UsageQuota
    private var high:Double
    private var dip:Double?
    private var needsSecondReading:Double?
    private var conflicted=false
    private(set) var corrections=0
    private(set) var count=1
    private(set) var gap=0.0
    private(set) var drift=false
    init(_ row:UsageQuota) {anchor=row;last=row;high=row.used}
    var consistent:Bool {!conflicted && dip==nil && needsSecondReading==nil}
    var duration:Double {last.at-anchor.at}
    var delta:Double? {
        guard consistent,count>=2,duration>0,last.used>=anchor.used else{return nil}
        return last.used-anchor.used
    }
    static func compatible(_ first:UsageQuota,_ next:UsageQuota)->Bool {
        guard first.account==next.account,first.limit==next.limit,first.minutes==next.minutes,
              first.plan==next.plan,let a=first.reset,let b=next.reset,
              abs(a-b)<=min(resetTolerance,Double(first.minutes)*0.1),first.at<min(a,b),next.at<min(a,b) else{return false}
        return true
    }
    mutating func append(_ row:UsageQuota) {
        if row.at<last.at {conflicted=true;return}
        if row.at>last.at {count+=1}
        gap=max(gap,row.at-last.at)
        if row.reset != anchor.reset {drift=true}
        if row.used<high {
            if high-row.used>1.000001 {conflicted=true}
            if let dip,row.at-dip>Self.confirmation {conflicted=true}
            if dip==nil {dip=row.at}
        } else {
            if let start=dip {
                // Silence is not a second observation of the lower value. If
                // recovery was delayed, require an additional independent time.
                if row.at-start>1200 {conflicted=true}
                if row.at-start>Self.confirmation || row.at==start {needsSecondReading=row.at}
                corrections+=1;dip=nil
            } else if let second=needsSecondReading,row.at>second {
                if row.at-second>1200 {conflicted=true}
                needsSecondReading=nil
            }
            high=row.used
        }
        last=row
    }
}
struct UsageMovement {
    var change:Double?
    var corrections=0,drift=false,conflicted=false
}
extension UsageSnapshot {
    // Partition in time order rather than grouping by rounded reset timestamp.
    // A real reset, a plan switch, or an invalid sample breaks the sequence.
    func trends(_ q:UsageQuota,since:Double)->[UsageQuotaTrend] {
        var result=[UsageQuotaTrend]()
        var current:UsageQuotaTrend?
        for p in history where p.at>=since && p.at<=q.at && p.account==q.account && p.limit==q.limit && p.minutes==q.minutes {
            guard p.reset != nil,p.reset!>p.at,p.plan==q.plan else {
                if let row=current {result.append(row);current=nil}
                continue
            }
            if let a=current?.anchor,UsageQuotaTrend.compatible(a,p) {
                current?.append(p)
            } else {
                if let row=current {result.append(row)}
                current=UsageQuotaTrend(p)
            }
        }
        if let row=current {result.append(row)}
        return result
    }
    func observedMovement(_ q:UsageQuota,since:Double)->UsageMovement {
        var result=UsageMovement()
        for row in trends(q,since:since) {
            result.drift = result.drift || row.drift
            result.corrections+=row.corrections
            if !row.consistent {result.conflicted=true;result.change=nil;return result}
            if let delta=row.delta {result.change=(result.change ?? 0)+delta}
        }
        return result
    }
    func movement(_ q:UsageQuota,since:Double)->Double? {
        observedMovement(q,since:since).change
    }
    func forecast(_ q:UsageQuota,now:Double)->UsageForecast? {
        guard q.fresh(now),now-q.at<=600,let reset=q.reset,reset>now,
              let row=trends(q,since:now-3600).last,row.last==q,
              row.count>=3,row.duration>=600,row.gap<=1200,
              let delta=row.delta,delta>0 else{return nil}
        let pace=delta*3600/row.duration
        guard pace.isFinite,pace>0 else{return nil}
        let seconds=max(0,q.remaining*3600/pace-max(0,now-q.at))
        return UsageForecast(rate:pace,seconds:seconds,shortfall:reset-now-seconds,coverage:row.duration)
    }
    // Stable within a window for alert throttling. Raw q.cycle remains available
    // to the UI, diagnostics and strict per-turn estimates.
    func noticeCycle(_ q:UsageQuota)->String {
        guard let reset=q.reset else{return q.cycle}
        let from=reset-Double(q.minutes)*60-UsageQuotaTrend.resetTolerance
        return trends(q,since:from).last?.anchor.cycle ?? q.cycle
    }
}

