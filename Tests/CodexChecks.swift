// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite3

enum CodexChecks {
    static func verify(home:URL) throws {
        let workspace=home.appendingPathComponent("workspace")
        let dir=home.appendingPathComponent(".codex"),folder=dir.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let time=Date().timeIntervalSince1970.rounded(.down)
        let formatter=ISO8601DateFormatter()
        formatter.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        var db:OpaquePointer?
        precondition(sqlite3_open(dir.appendingPathComponent("state_5.sqlite").path,&db)==SQLITE_OK)
        defer {sqlite3_close(db)}
        func sql(_ s:String) {precondition(sqlite3_exec(db,s,nil,nil,nil)==SQLITE_OK)}
        sql("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE threads(id,rollout_path,name,cwd,archived,originator,thread_source,updated_at);
        CREATE TABLE thread_read_receipts(thread_id,last_published_turn,first_unread_turn);
        """)
        let a=UUID(),b=UUID(),first=UUID(),second=UUID()
        func url(_ thread:UUID)->URL {folder.appendingPathComponent("rollout-test-"+thread.uuidString.lowercased()+".jsonl")}
        func insert(_ thread:UUID,_ path:URL,source:String="user") {
            func escape(_ value:String)->String {value.replacingOccurrences(of:"'",with:"''")}
            sql("INSERT INTO threads VALUES ('\(thread.uuidString.lowercased())','\(escape(url(thread).path))','同名任务','\(escape(path.path))',0,'Codex Desktop','\(escape(source))',\(time))")
        }
        func line(_ kind:String,_ turn:UUID,_ t:Double)->Data {
            let stamp=formatter.string(from:Date(timeIntervalSince1970:time+t))
            let extra=kind=="task_started" ? "\"turn_attribution\":{\"turn_id\":\"\(turn)\",\"turn_trigger\":\"composer\"}," : ""
            return Data("{\"timestamp\":\"\(stamp)\",\"ordinal\":128,\"type\":\"event_msg\",\"payload\":{\"type\":\"\(kind)\",\(extra)\"root_turn_id\":\"\(turn)\",\"turn_id\":\"\(turn)\"}}\n".utf8)
        }
        func append(_ thread:UUID,_ data:Data) throws {
            let f=try FileHandle(forWritingTo:url(thread))
            defer {try? f.close()}
            try f.seekToEnd()
            try f.write(contentsOf:data)
        }
        insert(a,workspace)
        let project=workspace.appendingPathComponent("未打卡项目")
        try FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
        insert(b,project)
        let outside=home.appendingPathComponent("workspace-alt")
        try FileManager.default.createDirectory(at:outside,withIntermediateDirectories:true)
        let shortcut=workspace.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at:shortcut,withDestinationURL:outside)
        let foreign=UUID(),child=UUID(),alias=UUID(),hidden=UUID()
        insert(foreign,outside)
        insert(alias,shortcut)
        insert(hidden,workspace.appendingPathComponent(".hidden"))
        insert(child,project,source:"subagent")
        for thread in [a,foreign,child,alias,hidden] {try line("task_started",first,1).write(to:url(thread))}
        precondition(CodexTurns.inWorkspace(project.appendingPathComponent("sub").path,root:workspace,paused:[]))
        precondition(!CodexTurns.inWorkspace(project.path,root:workspace,paused:[project.lastPathComponent]))
        precondition(!CodexTurns.inWorkspace(project.appendingPathComponent("../../outside").path,root:workspace,paused:[]))
        precondition(!CodexTurns.inWorkspace(shortcut.path,root:workspace,paused:[]))
        try line("task_started",second,2).write(to:url(b))
        let watch=Watch(kind:.program,name:"Codex",bundleID:AIProgram.codex.rawValue,includeNestedThreads:true)
        let scanner=LocalTurns(workspace:workspace,home:home,startup:time)
        func read(_ n:Double,_ hub:[Job]=[],_ w:Watch?=nil)->[Job] {
            var s=Sample(jobs:hub)
            scanner.collect([w ?? watch],now:time+n,into:&s)
            return s.jobs
        }
        let multi=Scanner(turns:LocalTurns(workspace:home,home:home,allProjects:true,startup:time))
        let found=multi.scan([watch],access:false,now:time+3,running:[:]).jobs
        let origins=Set(found.compactMap(\.origin))
        precondition(origins.isSuperset(of:[a,b,foreign]) && !origins.contains(child))
        precondition(found.first{$0.origin==foreign}?.nativeProject=="workspace-alt")
        let external=UUID()
        insert(external,URL(fileURLWithPath:"/Volumes/Test Disk/Other"))
        let externalTurn=UUID()
        try line("task_started",externalTurn,3).write(to:url(external))
        precondition(multi.scan([watch],access:false,now:time+4,running:[:]).jobs.contains{$0.origin==external})
        // A resumed conversation may move to a new indexed log while the old one still exists.
        do {
            let id=external.uuidString.lowercased(),extra=UUID().uuidString.lowercased()
            let stem="rollout-2026-12-18T03-42-43-"
            let revised=folder.appendingPathComponent(stem+id+"_"+extra+".jsonl")
            func pointTo(_ log:URL) {
                sql("UPDATE threads SET rollout_path='\(log.path)' WHERE id='\(id)'")
            }
            func scanAll(_ t:Double)->Sample {
                multi.scan([watch],scripts:false,access:false,now:time+t,running:[:])
            }
            var notifications=Changes(now:time)
            let before=scanAll(4)
            precondition(notifications.poll(before.jobs,milestones:false).isEmpty)
            let start=line("task_started",externalTurn,3)
            try start.write(to:revised)
            pointTo(revised)
            try append(external,line("turn_aborted",externalTurn,5))
            let moved=scanAll(5)
            precondition(moved.aiStates[watch.id]=="已连接 · 全部本地项目")
            precondition(moved.jobs.filter{$0.origin==external}==before.jobs.filter{$0.origin==external})
            precondition(notifications.poll(moved.jobs,milestones:false).isEmpty)
            let file=try FileHandle(forWritingTo:revised)
            try file.seekToEnd()
            try file.write(contentsOf:line("task_complete",externalTurn,6))
            let completed=scanAll(6)
            precondition(completed.idleCodexLogs.contains(revised) && !completed.idleCodexLogs.contains(url(external)))
            let notices=notifications.poll(completed.jobs,milestones:false)
            precondition(notices.count==1 && notices[0].job.origin==external && notices[0].job.phase == .done)
            precondition(completed.jobs.contains{$0.origin==a && $0.phase == .running})
            precondition(notifications.poll(scanAll(7).jobs,milestones:false).isEmpty)
            let followup=UUID()
            try file.write(contentsOf:line("task_started",followup,8))
            try file.close()
            precondition(scanAll(8).jobs.contains{$0.origin==external && $0.start==time+8 && $0.phase == .running})
            precondition(!read(8).contains{$0.origin==external})
            for invalid in [extra+"_"+id,id+"_",id+"_bad",id+"_"+extra+"_"+extra] {
                let bad=folder.appendingPathComponent(stem+invalid+".jsonl")
                try start.write(to:bad)
                pointTo(bad)
                let broken=scanAll(9)
                precondition(broken.jobs.contains{$0.origin==external && $0.phaseLabel=="待确认" && $0.start==time+8})
                precondition(broken.health?.rejected==1 && broken.health?.emptyText=="检测异常 · 重试中")
                precondition(broken.jobs.contains{$0.origin==a && $0.phase == .running})
            }
            let link=folder.appendingPathComponent(stem+id+"_"+UUID().uuidString+".jsonl")
            try FileManager.default.createSymbolicLink(at:link,withDestinationURL:revised)
            pointTo(link)
            precondition(scanAll(9).jobs.contains{$0.origin==external && $0.phase == .unknown})
            precondition(scanAll(9).health?.unreadable==1)
            pointTo(revised)
            precondition(scanAll(10).health?.emptyText=="暂无任务")
            let baseline=scanAll(10)
            var changes=Changes(now:time+9)
            _=changes.poll(baseline.jobs,milestones:false)
            let held=revised.appendingPathExtension("offline")
            try FileManager.default.moveItem(at:revised,to:held)
            for _ in 0..<2 {
                let interrupted=scanAll(11)
                precondition(interrupted.health?.retained==1 && interrupted.health?.unreadable==1)
                precondition(interrupted.jobs.contains{$0.origin==external && $0.phase == .unknown})
                precondition(interrupted.jobs.contains{$0.origin==a && $0.phase == .running})
                precondition(changes.poll(interrupted.jobs,milestones:false).isEmpty)
            }
            try FileManager.default.moveItem(at:held,to:revised)
            precondition(scanAll(12).jobs.contains{$0.origin==external && $0.phase == .running})
            precondition(changes.poll(scanAll(12).jobs,milestones:false).isEmpty)
            sql("ALTER TABLE threads RENAME TO offline_threads")
            let failed=scanAll(13)
            precondition(failed.health?.indexFailed==true && failed.health?.retained==baseline.jobs.filter{$0.phase.active}.count)
            precondition(changes.poll(failed.jobs,milestones:false).isEmpty)
            sql("ALTER TABLE offline_threads RENAME TO threads")
            let handle=try FileHandle(forWritingTo:revised)
            try handle.seekToEnd()
            try handle.write(contentsOf:line("task_complete",followup,14))
            try handle.close()
            let finished=changes.poll(scanAll(15).jobs,milestones:false)
            precondition(finished.count==1 && finished[0].job.origin==external && finished[0].job.phase == .done)
            precondition(changes.poll(scanAll(16).jobs,milestones:false).isEmpty)
            print("PASS · log outage, parallel task isolation, index failure, recovery and one notification")
            let chunk=Data(("{\"output\":\""+String(repeating:"x",count:1048576)+"\"}\n").utf8)
            let long=try FileHandle(forWritingTo:revised)
            try long.seekToEnd()
            for _ in 0..<65 {try long.write(contentsOf:chunk)}
            try long.close()
            let cold=Scanner(turns:LocalTurns(workspace:home,home:home,allProjects:true,startup:time))
            let replay=cold.scan([watch],access:false,now:time+17,running:[:])
            precondition(replay.jobs.contains{$0.origin==external && $0.phase == .done})
            precondition(replay.health?.large==1 && replay.health?.report.contains("65 MiB")==true)
            precondition(!replay.health!.report.contains(id) && !replay.health!.report.contains(home.path))
            print("PASS · cold replay over 64 MiB, result retained, aggregate diagnostics")
            precondition(CodexHealth(indexFailed:true).issue)
            print("PASS · Codex cross-project log switch, independent result once, follow-up, scope, wrong IDs, malformed suffixes and symlinks")
        }
        precondition(multi.scan([],access:false,now:time+5,running:[:]).jobs.isEmpty)
        print("PASS · Codex cross-folder and newly indexed external project, disabled and subagent filtered")
        var changes=Changes(now:time)
        // Relative offsets of the two observed turns. Only the timestamps are replayed.
        try line("task_started",second,-18).write(to:url(b))
        try Data().write(to:url(a))
        func counts(_ at:Double)->Int {read(at).filter{$0.phase == .running}.count}
        precondition(counts(-1)==1)
        precondition(read(-1).first?.modelName==nil)
        sql("ALTER TABLE threads ADD COLUMN model TEXT")
        sql("UPDATE threads SET model='gpt-5'")
        precondition(read(-1).first?.modelName=="gpt-5")
        precondition(Job.displayModel("https://example.invalid")==nil && Job.displayModel("secret-example")==nil)
        print("PASS · Codex model label, legacy schema and unsafe metadata fallback")
        try append(a,line("task_started",first,0))
        precondition(counts(1)==2)
        try append(b,line("task_complete",second,12))
        precondition(counts(13)==1)
        print("PASS · 16:17:51 / 16:18:09 / 16:18:21 replay → 1 / 2 / 1 live turns")
        try line("task_started",first,1).write(to:url(a))
        try line("task_started",second,2).write(to:url(b))
        var exact=watch;exact.includeNestedThreads=nil
        precondition(read(3,[],exact).map(\.origin)==[a])
        var paused=Sample()
        scanner.collect([watch,Watch(kind:.project,name:project.lastPathComponent,enabled:false)],now:time+3,into:&paused)
        precondition(paused.jobs.map(\.origin)==[a])
        var selected=Sample()
        scanner.collect([exact,Watch(kind:.project,name:project.lastPathComponent)],now:time+3,into:&selected)
        precondition(selected.jobs.count==2)
        let start=read(3)
        precondition(start.count==2 && Set(start.compactMap(\.origin))==[a,b])
        precondition(start.allSatisfy{$0.phase == .running} && changes.poll(start,milestones:false).isEmpty)
        let hub=Job(id:"hub-link",source:"Codex",title:"项目",phase:.running,start:time+3,updated:time+3,origin:a)
        precondition(start.first{$0.origin==a}?.phoneProject==nil)
        precondition(start.first{$0.origin==b}?.phoneProject=="未打卡项目")
        let merged=read(4,[hub])
        var expected=start
        expected[expected.firstIndex{$0.origin==a}!].nativeProject="项目"
        precondition(merged==expected && merged.first{$0.origin==a}?.phoneProject=="项目")
        let linked=Job(id:"hub-more",source:"Codex",title:"另一个项目",phase:.running,start:time+3,updated:time+3,origin:a)
        precondition(read(4,[linked,hub]).first{$0.origin==a}?.phoneProject==nil)
        precondition(Job.folderProject(project.appendingPathComponent("src").path,workspace:workspace,home:home,tree:true)=="未打卡项目")
        precondition(Job.folderProject(home.path,workspace:workspace,home:home)==nil)
        print("PASS · Codex project identity stays separate from progress titles and ambiguous projects")
        print("PASS · root plus unregistered subproject = two tasks, one after opt-out, paused projects, sibling, hidden paths, symlinks and subagents excluded")
        var scoped=watch;scoped.includeRootThreads=false
        precondition(read(4,[hub],scoped).map(\.origin)==[a])
        let end=line("task_complete",first,5)
        try append(a,end.dropLast(1))
        precondition(read(5).allSatisfy{$0.phase == .running})
        try append(a,Data([10]))
        try append(b,line("task_complete",first,5))
        let done=read(6,[hub])
        precondition(done.count==2 && done.first{$0.origin==b}?.phase == .running)
        precondition(changes.poll(done,milestones:false).map(\.job.origin)==[a])
        sql("INSERT INTO thread_read_receipts VALUES ('\(a.uuidString.lowercased())','\(first)','\(first)')")
        precondition(!read(6).contains{$0.readAtSource==true})
        sql("UPDATE thread_read_receipts SET first_unread_turn=NULL")
        precondition(read(7).filter{$0.readAtSource==true}.map(\.origin)==[a])
        precondition(changes.poll(read(7),milestones:false).isEmpty)
        let third=UUID()
        var idle=Sample()
        scanner.collect([watch],now:time+7,into:&idle)
        precondition(idle.idleCodexLogs==[url(a)])
        var latencies=[Int]()
        let begin=ProcessInfo.processInfo.systemUptime
        let monitor=SessionChanges(log:url(a)){
            var resumed=Sample()
            scanner.collect([watch],now:time+8,into:&resumed)
            guard resumed.jobs.contains(where:{$0.origin==a && $0.phase == .running && $0.start==time+8}) else {return}
            precondition(!resumed.idleCodexLogs.contains(url(a)))
            latencies.append(Int((ProcessInfo.processInfo.systemUptime-begin)*1000))
        }
        precondition(monitor != nil)
        try append(a,line("task_started",third,8))
        RunLoop.main.run(until:Date().addingTimeInterval(0.65))
        withExtendedLifetime(monitor) { precondition(latencies.count==1) }
        print("PASS · same conversation after idle, log append to detection",latencies[0],"ms (fixture)")
        try append(a,line("task_complete",third,8.3))
        try append(b,line("turn_aborted",second,8.2))
        let more=read(9)
        precondition(more.count==2 && more.allSatisfy{$0.readAtSource != true})
        precondition(Set(changes.poll(more,milestones:false).map(\.job.phase))==[.done,.stopped])
        func event(_ raw:String,_ n:Double) ->Data {
            let stamp=formatter.string(from:Date(timeIntervalSince1970:time+n))
            return Data("{\"timestamp\":\"\(stamp)\",\"ordinal\":20,\"type\":\"response_item\",\"payload\":\(raw)}\n".utf8)
        }
        let ask=#"{"type":"function_call","id":"fc_1","name":"request_user_input_async","arguments":"{}","call_id":"call_test_1"}"#
        let ack=#"{"type":"function_call_output","id":"fco_1","call_id":"call_test_1","output":"accepted"}"#
        let reply=#"{"type":"message","role":"user","content":[{"type":"input_text","text":"<send_user_message_question_reply>\n[{\"questionItemId\":\"[\\\"request_user_input_async\\\",\\\"call_test_1\\\",0]\",\"answer\":\"yes\"}]\n</send_user_message_question_reply>"}]}"#
        let fourth=UUID()
        try append(a,line("task_started",fourth,10))
        try append(a,event(ask,11))
        try append(a,event(ack,11.1))
        let asked=read(12)
        precondition(asked.first{$0.origin==a}?.needsInput==true)
        precondition(changes.poll(asked,milestones:false).count==1)
        try append(a,event(reply.replacingOccurrences(of:"call_test_1",with:"call_other"),12))
        precondition(read(12).first{$0.origin==a}?.phase == .waiting)
        precondition(changes.poll(read(12),milestones:false).isEmpty)
        try append(a,event(reply,13))
        precondition(read(13).first{$0.origin==a}?.phase == .running)
        try append(a,event(ask.replacingOccurrences(of:"test_1",with:"test_2"),14))
        precondition(changes.poll(read(14),milestones:false).map(\.job.phase)==[.waiting])
        try append(a,line("task_complete",fourth,15))
        precondition(changes.poll(read(15),milestones:false).map(\.job.phase)==[.done])
        print("PASS · async Codex choice waits past tool acceptance, matches answer, second prompt alerts, finish clears")
        let longTurn=UUID()
        let padding=Data(repeating:65,count:5*1024*1024)+Data([10])
        try append(a,line("task_started",longTurn,16))
        try append(a,padding)
        try append(a,event(ask,17))
        try append(a,event(ack,17.1))
        func cold(_ t:Double)->Job? {
            var sample=Sample(jobs:[hub])
            LocalTurns(workspace:workspace,home:home,startup:time).collect([watch],now:time+t,into:&sample)
            return sample.jobs.first{$0.origin==a && $0.id.hasPrefix("codex-turn-")}
        }
        precondition(cold(18)?.needsInput==true)
        precondition(read(18).first{$0.origin==a}?.needsInput==true)
        try append(a,event(reply,19).dropLast())
        precondition(cold(19)?.needsInput==true)
        try append(a,Data([10]))
        precondition(read(20).first{$0.origin==a}?.phase == .running)
        precondition(cold(20)?.phase == .running)
        try append(a,line("task_complete",longTurn,21))
        precondition(cold(22)?.phase == .done)
        print("PASS · long turn on restart and large append, question, incomplete reply, resume and completion")
        var off=watch;off.enabled=false
        precondition(read(10,[hub],off).isEmpty)
        sql("DROP TABLE threads")
        precondition(read(11,[hub])==[hub])
        print("PASS · Codex native turns without check-in, parallel identical titles, scope, partial writes, receipts, quick reply, interruption and fallback")
    }
}
