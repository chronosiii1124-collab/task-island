// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct UsageNotice:Identifiable,Equatable {
    let id:String
    let task:String?
    let text:String
    let at:Double
}
struct UsageAlertPolicy {
    private(set) var receipts=[String:Double]()
    init(receipts:[String:Double]=[:]) {self.receipts=receipts}
    // No system push, sounds, or process control. Only live samples trigger a notice.
    mutating func evaluate(_ data:UsageSnapshot,settings s:UsageAlerts,now:Double,front:String?,
                           since:Double)->[UsageNotice] {
        guard !data.pending else{return []}
        receipts=receipts.filter{now-$0.value<35*86400}
        var result=[UsageNotice]()
        func add(_ id:String,_ task:String?,_ text:String,cooldown:Double=35*86400) {
            let key=usageFingerprint(id)
            guard now-(receipts[key] ?? -1e12)>cooldown else{return}
            receipts[key]=now
            result.append(UsageNotice(id:key,task:task,text:text,at:now))
        }
        for q in data.windows(now:now) where q.fresh(now) && q.at>=since && q.reset != nil {
            if s.low && q.remaining<=Double(s.percent) {
                add("low"+data.noticeCycle(q),nil,q.label+"剩余 "+UsageText.percent(q.remaining))
            } else if s.forecast,let f=data.forecast(q,now:now),f.shortfall>60 {
                add("forecast"+data.noticeCycle(q),nil,q.label+"或提前 "+UsageText.duration(f.shortfall)+" 耗尽",cooldown:3600)
            }
        }
        for id in data.roots {
            guard let task=data.tasks[id],task.last>=since,now-task.last<180 else{continue}
            let family=data.family(id)
            guard family.contains(where:{($0.points.last?.at ?? 0)>=since}) else{continue}
            if s.completion,task.turn.state=="done",let end=task.turn.end,end>=since {
                add("end"+id,id,"本轮结束 · "+UsageText.short(task.family.total)+" Token")
                continue
            }
            guard task.live(now) else{continue}
            if s.task && task.family.total>=s.taskWan*10000 {
                add("total"+id,id,"本轮已用 "+UsageText.short(task.family.total)+" Token")
            }
            guard s.sustained || s.background || s.spike else{continue}
            let points=family.flatMap(\.points).filter{now-$0.at<=Double(max(s.minutes+3,10))*60}.sorted{$0.at<$1.at}
            func amount(_ lo:Double,_ hi:Double)->Int {
                points.filter{$0.at>now-hi && $0.at<=now-lo}.reduce(0){$0+$1.count.total}
            }
            if s.sustained,let first=points.first,now-first.at>=Double(s.minutes)*60,
               zip(points,points.dropFirst()).allSatisfy({$1.at-$0.at<=180}) {
                add("long"+id,id,"持续消耗已达 \(s.minutes) 分钟")
            }
            // "Background" is an observed foreground-app heuristic, not a runaway verdict.
            if s.background,let front,front != task.provider,amount(0,300)>=s.backgroundWan*10000 {
                add("back"+id,id,"后台 5 分钟已用 "+UsageText.short(amount(0,300)),cooldown:1800)
            }
            let base=amount(60,360),current=amount(0,60)
            if s.spike,task.turn.start<now-360,base>=5000,current>=10000,current*5>=base*s.multiplier {
                add("spike"+id,id,"近 1 分钟消耗超过均速 \(s.multiplier) 倍",cooldown:1800)
            }
        }
        return result
    }
}
enum UsageText {
    static func short(_ n:Int)->String {
        if n>=100000000 {return String(format:"%.2f 亿",Double(n)/1e8)}
        if n>=10000 {return String(format:"%.1f 万",Double(n)/10000)}
        return n.formatted()
    }
    static func percent(_ n:Double)->String {String(format:n.rounded()==n ? "%.0f%%":"%.1f%%",n)}
    static func duration(_ seconds:Double)->String {
        guard seconds.isFinite,seconds>=0,seconds<1e11 else{return "未知"}
        let n=Int(seconds)
        if n>=86400 {return "\(n/86400) 天 \(n%86400/3600) 小时"}
        if n>=3600 {return "\(n/3600) 小时 \(n%3600/60) 分"}
        if n>=60 {return "\(n/60) 分 \(n%60) 秒"}
        return "\(n) 秒"
    }
    static func date(_ seconds:Double,year:Bool=false)->String {
        let d=Date(timeIntervalSince1970:seconds)
        return d.formatted(date:year ? .abbreviated:.numeric,time:.shortened)
    }
    static func time(_ seconds:Double)->String {
        Date(timeIntervalSince1970:seconds).formatted(date:.omitted,time:.standard)
    }
}
