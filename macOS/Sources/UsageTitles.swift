// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Scoped display labels exist only for this process. Never use titles for attribution.
// Only exact thread IDs already supplied by UsageIndex can receive names.
struct UsageTitles {
    private var last=0.0
    private var known=Set<String>()
    private var labels=[String:String]()
    private var rejected=Set<String>()
    private var checkins=[String:String]()
    mutating func attach(to data:inout UsageSnapshot,folders:[UsageFolder],home:URL,now:Double) {
        let threads=Set(data.tasks.values.filter{$0.provider=="Orca"}.map(\.turn.thread))
        if known != threads || now-last>=90 || now<last {
            known=threads;last=now;labels.removeAll();rejected.removeAll();checkins.removeAll()
            let ids=threads.compactMap(UUID.init(uuidString:))
            for offset in stride(from:0,to:ids.count,by:800) {
                let batch=Set(ids[offset..<min(ids.count,offset+800)])
                if let names=try? OrcaIndex.lookup(batch,home:home) {
                    for (id,entry) in names {
                        let key=id.uuidString.lowercased()
                        if entry.name == .rejected {rejected.insert(key)}
                        labels[key]=entry.title
                    }
                }
            }
            let workspace=home.appendingPathComponent("Projects")
            let index=Locations.db(in:workspace)
            let allowed=Set(folders.map{UsageFolder(path:UsageFolder.canonical($0.path,home:home),project:$0.project)}
                .filter{URL(fileURLWithPath:$0.path).deletingLastPathComponent().path==workspace.path})
            guard !allowed.isEmpty,FileManager.default.fileExists(atPath:index.path),
                  index.resolvingSymlinksInPath().path==index.path,let db=try? UsageDB(index.path,readOnly:true) else{
                apply(&data);return
            }
            let turns=Dictionary(grouping:data.tasks.values.filter{!$0.child},by:\.turn.thread)
            var matches=[String:Set<String>]()
            for folder in allowed {
                let pathName=URL(fileURLWithPath:folder.path).lastPathComponent
                let sql="""
                    SELECT run_id,unixepoch(started_at),substr(task,1,72)
                    FROM collab_runs WHERE product=? AND model='Codex' ORDER BY started_at DESC LIMIT 1000
                    """
                try? db.rows(sql,[pathName]) {r in
                    guard let time=Double(r[1]),let name=Job.brief(r[2]) else{return}
                    let job=Job(id:"hub-"+r[0],source:"Codex",title:pathName,phase:.running,start:time,updated:time)
                    guard let thread=JobTarget.origin(job,workspace:workspace)?.uuidString.lowercased(),
                          let candidates=turns[thread] else{return}
                    let selected=candidates.filter{$0.project==folder.project && $0.turn.start.rounded(.down)<=time &&
                        time<=($0.turn.end ?? ($0.live(now) ? now:$0.last))}
                    if selected.count==1 {matches[selected[0].id,default:[]].insert(name)}
                }
            }
            for (id,names) in matches where names.count==1 {checkins[id]=names.first}
        }
        apply(&data)
    }
    private func apply(_ data:inout UsageSnapshot) {
        for id in Array(data.tasks.keys) {
            guard let row=data.tasks[id] else{continue}
            if row.provider=="Orca",rejected.contains(row.turn.thread) {
                let suffix=row.title.range(of:" · 第",options:.backwards).map{String(row.title[$0.lowerBound...])} ?? ""
                data.tasks[id]?.title=row.project+suffix
            } else if let name=checkins[id] {
                data.tasks[id]?.title=name
            } else if let label=labels[row.turn.thread],let suffix=row.title.range(of:" · 第",options:.backwards) {
                data.tasks[id]?.title=label+String(row.title[suffix.lowerBound...])
            }
        }
    }
}
final class UsageWorker {
    let engine:UsageEngine
    private var names=UsageTitles()
    init(_ engine:UsageEngine){self.engine=engine}
    func stop(){names=UsageTitles();engine.stop()}
    func read(_ settings:UsageSettings,now:Double,force:Bool,index:Bool,cancel:()->Bool)throws->UsageScan {
        var result=try engine.scan(settings,now:now,force:force,checkIndex:index,cancellation:cancel)
        if result.report != nil && !cancel() && !result.pending {
            names.attach(to:&result.report!,folders:engine.folders,home:engine.home,now:now)
        }
        return result
    }
}
