// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// The only adapter with access to raw JSONL. No string payloads cross this boundary.
protocol UsageAdapter {
    func accept(_ line:Data, source:UsageSource, cursor:inout UsageCursor, output:inout UsageBatch,
                firstObservation:(String)throws->Bool) throws
}
struct UsageBatch {
    var turns=[String:UsageTurn]()
    var points=[UsagePoint]()
    var quotas=[UsageQuota]()
}
final class CodexUsageAdapter:UsageAdapter {
    private let iso=ISO8601DateFormatter()
    private let plain=ISO8601DateFormatter()
    private let envelope=try! NSRegularExpression(pattern:#"^\s*\{\s*"timestamp"\s*:\s*"([^"]{16,40})"\s*,\s*(?:"ordinal"\s*:\s*[0-9]+\s*,\s*)?"type"\s*:\s*"(event_msg|turn_context|session_meta|compacted)"\s*,\s*"payload"\s*:\s*\{\s*(?:"type"\s*:\s*"([a-z_]+)")?"#)
    private let uuidFields=try! NSRegularExpression(pattern:#""(turn_id|root_turn_id|parent_turn_id)"\s*:\s*"([a-fA-F0-9-]{36})""#)
    init(){iso.formatOptions=[.withInternetDateTime,.withFractionalSeconds]}
    private func update(_ turn:UsageTurn,_ cursor:inout UsageCursor,_ output:inout UsageBatch) {
        cursor.active[turn.turn]=turn
        output.turns[turn.turn]=turn
    }
    private func recordQuota(_ value:Any?,at:Double,source:UsageSource,output:inout UsageBatch) {
        guard let dict=value as? [String:Any] else{return}
        let plan=usageLabel(dict["plan_type"]) ?? "未知套餐"
        let limit=usageLabel(dict["limit_id"]) ?? "codex"
        for k in ["primary","secondary"] {
            guard let window=dict[k] as? [String:Any],let n=window["window_minutes"] as? Int,n>0,n<525601,
                  let used=window["used_percent"] as? Double,(0...100).contains(used) else{continue}
            let r=(window["resets_at"] as? Double).flatMap{ $0>0 && $0<4102444800 ? $0:nil }
            output.quotas.append(UsageQuota(account:source.account,limit:limit,plan:plan,minutes:n,used:used,reset:r,at:at))
        }
    }
    func accept(_ line:Data,source:UsageSource,cursor c:inout UsageCursor,output b:inout UsageBatch,
                firstObservation:(String)throws->Bool) throws {
        guard !line.isEmpty else{return}
        let head=String(decoding:line.prefix(1400),as:UTF8.self)
        guard let m=envelope.firstMatch(in:head,range:NSRange(head.startIndex...,in:head)) else{return}
        func field(_ i:Int)->String {Range(m.range(at:i),in:head).map{String(head[$0])} ?? ""}
        guard let at=(iso.date(from:field(1)) ?? plain.date(from:field(1)))?.timeIntervalSince1970,
              at>0,at<4102444800 else {c.anomalies+=1;return}
        let kind=field(2)=="event_msg" ? field(3):field(2)
        if kind=="compacted" || kind=="context_compacted" {c.compactions+=1;return}
        if kind=="session_meta" {
            if head.contains(#""forked_from_id":""#) || head.contains(#""forked_from":""#) {c.fork=true;if c.forkEnds==nil {c.forkEnds=0}}
            if head.contains(#""subagent":"#) {c.inherited=true}
            return
        }
        if ["task_started","turn_aborted","task_complete"].contains(kind) {
            // Complete messages can contain a full assistant answer. Read the envelope only.
            var ids=[String:String]()
            for match in uuidFields.matches(in:head,range:NSRange(head.startIndex...,in:head)) {
                if let k=Range(match.range(at:1),in:head),let v=Range(match.range(at:2),in:head),
                   let id=usageUUID(String(head[v])) {ids[String(head[k])]=id}
            }
            guard let turn=ids["turn_id"] else{
                if kind=="task_started" {
                    for var prior in c.active.values {prior.state="incomplete";b.turns[prior.turn]=prior}
                    c.active.removeAll()
                }
                c.anomalies+=1;return
            }
            guard try firstObservation(kind+":"+turn) else{return}
            if let prior=c.lastBoundary,at<prior {c.anomalies+=1;return}
            c.lastBoundary=at
            if kind=="task_started" {
                // A new foreground start supersedes a missing end; never invent its end time.
                for var prior in Array(c.active.values) {
                    prior.state="incomplete";b.turns[prior.turn]=prior;c.anomalies+=1
                }
                c.active.removeAll()
                let row=UsageTurn(thread:source.thread,turn:turn,root:ids["root_turn_id"],parent:ids["parent_turn_id"],start:at)
                update(row,&c,&b)
            } else if var row=c.active[turn],at>=row.start {
                c.active.removeValue(forKey:turn)
                row.state=kind=="task_complete" ? "done":"stopped";row.end=at;b.turns[turn]=row
            } else if c.fork && c.active[turn]==nil {
                // Copied fork prefixes can contain a terminal marker for a turn
                // opened outside this file. No start and no local billable task.
                c.forkEnds=(c.forkEnds ?? 0)+1
            } else {c.anomalies+=1}
            return
        }
        guard kind=="token_count" || kind=="turn_context" else{return}
        guard line.count<=131072,let obj=try? JSONSerialization.jsonObject(with:line) as? [String:Any],
              let p=obj["payload"] as? [String:Any] else{c.anomalies+=1;return}
        let direct=usageUUID(p["turn_id"])
        let invalidReference=p["turn_id"] != nil && !(p["turn_id"] is NSNull) && direct==nil
        if kind=="turn_context" {
            guard let id=direct,var row=c.active[id] else{return}
            if let model=usageLabel(p["model"]) {row.model=model}
            if let effort=usageLabel(p["effort"] ?? p["reasoning_effort"]) {row.effort=effort}
            if let service=usageLabel(p["service_tier"] ?? p["speed"]) {row.speed=service}
            else if let fast=p["fast_mode"] as? Bool {row.speed=fast ? "fast":"standard"}
            update(row,&c,&b)
            return
        }
        recordQuota(p["rate_limits"],at:at,source:source,output:&b)
        guard let info=p["info"] as? [String:Any] else{return}
        let last=UsageCount(info["last_token_usage"])
        let total=UsageCount(info["total_token_usage"])
        guard let total else{c.anomalies+=1;return}
        let sig=usageFingerprint("\(field(1))|\(total.input)|\(total.output)|\(last?.total ?? -1)")
        guard try firstObservation("u:"+sig) else{return}
        if let latest=c.lastSample,at<latest {c.anomalies+=1;return}
        c.lastSample=at
        if total==c.previous {return}
        let row=direct.flatMap{c.active[$0]} ?? (direct==nil && c.active.count==1 ? c.active.values.first:nil)
        var owner=(row?.start ?? .infinity)<=at ? row?.turn ?? "" : ""
        if invalidReference {owner=""}
        var quality=direct==nil ? "interval":"explicit"
        let before=c.previous
        c.previous=total
        let delta:UsageCount
        if before==nil && (source.child || c.fork || c.inherited) && owner.isEmpty {
            // Pre-start counters are inherited history. Establish a baseline only.
            c.inheritedBaseline=total;c.discarded+=1;return
        }
        if let before,let d=total.minus(before) {
            if let last,d.total != last.total || d.input != last.input || d.output != last.output {
                // The cumulative gap can straddle multiple turns. Only attribute the last request.
                c.anomalies+=1
                if let gap=d.minus(last),gap.total>0 {
                    b.points.append(UsagePoint(at:at,owner:"",count:gap,model:"",effort:"",speed:"",quality:"gap",fingerprint:sig+"g"))
                    delta=last;quality="last"
                } else {delta=d;owner="";quality="conflict"}
            } else {delta=d}
        } else {
            if before != nil {c.segment+=1;c.anomalies+=1;quality="reset"}
            guard let last,last.input<=total.input,last.output<=total.output else {c.anomalies+=1;return}
            if last.total != total.total {
                if before==nil {c.initialCarry=total.minus(last)}
                c.discarded+=1;quality="last"
            }
            delta=last
        }
        guard delta.total>0 else{return}
        if owner.isEmpty {c.anomalies+=1}
        b.points.append(UsagePoint(at:at,owner:owner,count:delta,model:row?.model ?? "",effort:row?.effort ?? "",
                                   speed:row?.speed ?? "",quality:quality,fingerprint:sig))
    }
}
