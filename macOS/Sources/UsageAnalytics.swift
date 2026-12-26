// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension UsageSnapshot {
    static func assemble(_ sessions:[String:UsageSession],now:Double)->Self {
        var answer=Self(updated:now)
        var byTurn=[String:[String]](),pointsSeen=Set<String>(),roots=[String]()
        let ordered=sessions.values.sorted { a,b in
            let aChild=a.source.child || a.stream.cursor.inherited || a.stream.cursor.fork
            let bChild=b.source.child || b.stream.cursor.inherited || b.stream.cursor.fork
            if aChild != bChild {return !aChild}
            return a.source.thread<b.source.thread
        }
        let linked=Set(ordered.compactMap{$0.source.parentThread})
        let childRoots=Set(ordered.flatMap{$0.stream.turns.values.compactMap{r in r.root != r.turn ? r.root:nil}})
        // Forked agents can replay a parent's task_started with a *different*
        // timestamp. A closed zero-use shadow with a confirmed original is never
        // a new child and must not make a unique root look ambiguous.
        var original=[String:Set<String>]()
        for session in ordered where !session.source.child && !session.stream.cursor.inherited && !session.stream.cursor.fork {
            let source=session.source
            let domain=source.account+"\n"+source.project
            for row in session.stream.turns.values where row.parent==nil && (row.root==nil || row.root==row.turn) {
                original[domain,default:[]].insert(row.turn)
            }
        }
        var known=Set<String>()
        for session in ordered {
            let source=session.source,s=session.stream
            let crossCheck=source.child || s.cursor.inherited || linked.contains(source.thread) ||
                s.turns.keys.contains(where:childRoots.contains)
            answer.reduced=answer.reduced || s.points.contains(where:{$0.observations != nil})
            answer.errors+=s.cursor.anomalies
            answer.compactions+=s.cursor.compactions
            answer.excluded+=s.cursor.discarded
            answer.history.append(contentsOf:s.quotas)
            let turns=s.turns.values.sorted{$0.start<$1.start}
            let billable=s.cursor.fork ? Set(s.points.map(\.owner)):Set<String>()
            for (n,row) in turns.enumerated() {
                let inherited=source.child || s.cursor.inherited
                if inherited,s.cursor.fork,row.end != nil,row.parent==nil,row.root==nil || row.root==row.turn,
                   !billable.contains(row.turn),original[source.account+"\n"+source.project]?.contains(row.turn)==true {
                    answer.audit.skippedCopies+=1;answer.excluded+=1;continue
                }
                let marker=source.account+"/"+row.turn+"/"+String(row.start)
                // Forks may copy a parent's complete prefix including task_started.
                if !known.insert(marker).inserted {answer.excluded+=1;continue}
                let isChild=inherited || (row.root != nil && row.root != row.turn) || row.parent != nil
                let title=source.title.isEmpty ? source.project:source.title
                var task=UsageTask(turn:row,account:source.account,project:source.project,provider:source.provider,
                                   title:title+" · 第 \(n+1) 轮",child:isChild)
                task.partial=row.state=="incomplete"
                answer.tasks[row.id]=task
                byTurn[row.turn,default:[]].append(row.id)
                if !isChild {roots.append(row.id)}
            }
            for point in s.points {
                let id=source.thread+"/"+point.owner
                // Deduplicate exact timestamp + counters only within a shared lineage.
                if crossCheck {
                let root=s.turns[point.owner]?.root ?? point.owner
                let marker=source.account+"/"+(root.isEmpty ? source.thread:root)+"/"+point.fingerprint
                if !pointsSeen.insert(marker).inserted {answer.excluded+=1;continue}
                }
                guard !point.owner.isEmpty,answer.tasks[id] != nil else {
                    if !point.owner.isEmpty && s.turns[point.owner] != nil {answer.excluded+=1;continue}
                    answer.unassigned.append(point);continue
                }
                answer.tasks[id]?.points.append(point)
                let sum=answer.tasks[id]!.own+point.count;answer.tasks[id]?.own=sum
                if !["explicit","interval"].contains(point.quality) {answer.tasks[id]?.partial=true}
            }
        }
        // Each descendant belongs to just one root. Never add a subtree twice.
        func unique(_ turn:String?,_ task:UsageTask)->String? {
            guard let turn,let ids=byTurn[turn],ids.count==1,let id=ids.first,let parent=answer.tasks[id],
                  parent.account==task.account,parent.project==task.project,parent.turn.start<=task.turn.start else{return nil}
            return id
        }
        func resolve(_ child:UsageTask)->String? {
            var node=child,visited=Set<String>()
            while node.child {
                guard visited.insert(node.id).inserted,visited.count<64 else{return nil}
                let parentThread=sessions[node.turn.thread]?.source.parentThread
                var next=unique(node.turn.parent,node)
                if let next,let parentThread,answer.tasks[next]?.turn.thread != parentThread {return nil}
                if next==nil,node.turn.root != node.turn.turn {next=unique(node.turn.root,node)}
                if next==nil,let parentThread,let stream=sessions[parentThread]?.stream {
                    let candidates=stream.turns.values.filter{$0.start<=node.turn.start && ($0.end ?? .infinity)>=node.turn.start && $0.state != "incomplete"}
                    if candidates.count==1 {next=unique(candidates[0].turn,node)}
                }
                guard let id=next,let parent=answer.tasks[id],id != node.id else{return nil}
                node=parent
            }
            if let expected=child.turn.root,expected != child.turn.turn && expected != node.turn.turn {return nil}
            return node.id
        }
        for id in Array(answer.tasks.keys).sorted() {
            guard let row=answer.tasks[id] else{continue}
            answer.tasks[id]?.family=row.own
            if row.child,let root=resolve(row) {
                answer.tasks[id]?.link=root
                answer.tasks[root]?.children.append(id)
            }
        }
        for key in roots {
            guard var row=answer.tasks[key] else{continue}
            row.children.sort{(answer.tasks[$0]?.turn.start ?? 0)<(answer.tasks[$1]?.turn.start ?? 0)}
            for id in row.children {
                guard let child=answer.tasks[id] else{continue}
                row.family=row.family+child.own
                row.partial=row.partial || child.partial
            }
            answer.tasks[key]=row
        }
        answer.roots=roots.sorted{(answer.tasks[$0]?.turn.start ?? 0)>(answer.tasks[$1]?.turn.start ?? 0)}
        answer.history.sort{a,b in a.at==b.at ? a.id<b.id : a.at<b.at}
        if answer.history.count>1 {
            var write=1
            for i in 1..<answer.history.count where answer.history[i] != answer.history[write-1] {
                if write != i {answer.history[write]=answer.history[i]}
                write+=1
            }
            answer.history.removeLast(answer.history.count-write)
        }
        return answer
    }

    func snapshots(_ q:UsageQuota,since:Double=0)->[UsageQuota] {
        history.filter{$0.id==q.id && $0.at>=since && $0.at<=q.at && $0.plan==q.plan}
    }
    // Only observed, bracketed movement. Never divide a shared change among concurrent turns.
    func estimate(_ item:UsageTask)->UsageEstimate {
        guard let end=item.turn.end,end>item.turn.start,!item.child,!item.partial,item.turn.state=="done",
              item.family.total>0,!item.account.hasPrefix("unverified-"),!pending,unreadable==0,
              !audit.needsReview,item.recovery != .branch else{return .unknown("记录不完整或尚未结束")}
        let start=item.turn.start
        let candidates=history.filter{$0.account==item.account && $0.at>=start-120 && $0.at<=end+120}
        let windows=Set(candidates.map(\.minutes)).sorted(by:>)
        for m in windows {
            let qs=candidates.filter{$0.minutes==m && $0.limit=="codex"}
            guard let before=qs.last(where:{$0.at<=start}),let after=qs.first(where:{$0.at>=end}),
                  let reset=before.reset,reset==after.reset,reset>after.at,before.plan==after.plan else {continue}
            let interval=qs.filter{$0.at>=before.at && $0.at<=after.at}
            guard interval.count>=4,after.used-before.used>=2,
                  interval.allSatisfy({$0.reset==reset && $0.plan==before.plan}),
                  zip(interval,interval.dropFirst()).allSatisfy({$1.used >= $0.used && $1.at-$0.at<=180}) else{continue}
            let ids=Set(item.children+[item.id])
            if tasks.values.contains(where:{row in
                row.account==item.account && !ids.contains(row.id) && row.turn.start<after.at &&
                    (row.turn.end ?? max(row.last+180,row.live(updated) ? updated:0))>before.at
            }) {return .unknown("同期存在其他任务，无法分摊")}
            if unassigned.contains(where:{$0.at>=before.at && $0.at<=after.at}) {return .unknown("同期有未归属消耗")}
            guard family(item.id).allSatisfy({$0.turn.end != nil && $0.last<=after.at}) else{continue}
            return .observed(before,after)
        }
        return .unknown("缺少同一重置周期内的连续前后快照")
    }
}
struct UsageForecast {
    var rate:Double,seconds:Double,shortfall:Double,coverage:Double
}
enum UsageEstimate {
    case unknown(String),observed(UsageQuota,UsageQuota)
}
enum UsagePeriod:String,CaseIterable {
    case today="今日",week="本周",seven="近 7 天",month="近 30 天",all="全部",custom="自定"
    func interval(now:Date,from:Date,to:Date,calendar:Calendar=Calendar.current)->Range<Double> {
        let today=calendar.startOfDay(for:now)
        let start:Date
        var upper=calendar.date(byAdding:.day,value:1,to:today)!
        switch self {
        case .today:start=today
        case .week:
            let offset=(calendar.component(.weekday,from:today)+5)%7
            start=calendar.date(byAdding:.day,value:-offset,to:today)!
        case .seven,.month:start=calendar.date(byAdding:.day,value:self == .seven ? -6:-29,to:today)!
        case .all:start=Date(timeIntervalSince1970:0)
        case .custom:
            start=calendar.startOfDay(for:min(from,to))
            upper=calendar.date(byAdding:.day,value:1,to:calendar.startOfDay(for:max(from,to)))!
        }
        return start.timeIntervalSince1970..<upper.timeIntervalSince1970
    }
}
struct UsageAggregate {
    var total=UsageCount()
    var projects=[String:Int](),models=[String:Int](),byTask=[String:Int](),trend=[Double:Int]()
    var standalone=0,multi=0,agent=0,orphan=0,unknown=0
    var requests=0
    // The time range filters usage, not membership in the monitored project list.
    func rankedProjects(_ names:[String],search:String="")->[String] {
        let query=search.trimmingCharacters(in:.whitespacesAndNewlines)
        return names.filter{query.isEmpty || $0.localizedCaseInsensitiveContains(query)}.sorted {
            let left=projects[$0] ?? 0,right=projects[$1] ?? 0
            return left==right ? $0<$1:left>right
        }
    }
    init(_ snapshot:UsageSnapshot,range:Range<Double>,project:String?=nil,calendar:Calendar = .current) {
        let unit:Calendar.Component=range.countSeconds<=90000 ? .hour:.day
        var lastBucket:DateInterval?
        for row in snapshot.tasks.values where project==nil || row.project==project {
            let id=row.link ?? row.id
            if range.contains(row.turn.start) {byTask[id,default:0]+=0}
            for p in row.points where range.contains(p.at) {
                requests+=p.requests
                total=total+p.count
                let amount=p.count.total
                projects[row.project,default:0]+=amount
                models[p.model.isEmpty ? "未知模型":p.model,default:0]+=amount
                byTask[id,default:0]+=amount
                let moment=Date(timeIntervalSince1970:p.at)
                if lastBucket==nil || moment<lastBucket!.start || moment>=lastBucket!.end {
                    lastBucket=calendar.dateInterval(of:unit,for:moment)
                }
                if let bucket=lastBucket?.start {
                    trend[bucket.timeIntervalSince1970,default:0]+=amount
                }
                if row.child {agent+=amount}
                if row.child && row.link==nil {orphan+=amount}
                else if row.link != nil || !row.children.isEmpty {multi+=amount}
                else {standalone+=amount}
            }
        }
        if project==nil {unknown=snapshot.unassigned.filter{range.contains($0.at)}.reduce(0){$0+$1.count.total}}
    }
}
private extension Range where Bound==Double {
    var countSeconds:Double {upperBound-lowerBound}
}
