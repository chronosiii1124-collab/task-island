// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite3

enum AntigravityChecks {
    static func verify(home:URL) throws {
        let fm=FileManager.default
        let root=home.appendingPathComponent("workspace")
        let dbURL=home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
        let sessions=home.appendingPathComponent(".dsh/storages/session_projcache/sessions")
        try fm.createDirectory(at:dbURL.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.createDirectory(at:sessions,withIntermediateDirectories:true)
        let now=Date().timeIntervalSince1970.rounded(.down)
        var db:OpaquePointer?
        precondition(sqlite3_open(dbURL.path,&db)==SQLITE_OK)
        defer {sqlite3_close(db)}
        func sql(_ text:String) {
            precondition(sqlite3_exec(db,text,nil,nil,nil)==SQLITE_OK)
        }
        sql("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE conversation_summaries(
            workspace_uris,conversation_id,status,not_fully_idle,killed,step_count,last_user_input_step_index,
            last_user_input_time,last_modified_time,title,nesting_depth,parent_conversation_id);
        """)
        func insert(_ folder:URL,depth:Int=0,parent:String="") {
            sql("""
            INSERT INTO conversation_summaries VALUES
            ('["\(folder.absoluteString.replacingOccurrences(of:"'",with:"''"))"]','\(UUID().uuidString)','CASCADE_RUN_STATUS_RUNNING',0,0,8,6,
            datetime(\(now-21),'unixepoch'),datetime(\(now-4),'unixepoch'),'检查界面',\(depth),'\(parent)');
            """)
        }
        insert(root)
        insert(root,depth:1)
        insert(root,parent:"child")
        insert(home.appendingPathComponent("unrelated"))
        insert(root.appendingPathComponent("not-selected"))
        let dsh=sessions.appendingPathComponent("session-"+UUID().uuidString+".json")
        func update(_ url:URL,start:Double,modified:Double,open:Bool=false,other:Bool=false,sub:Bool=false,kind:String="end") throws {
            let path=String(decoding:try JSONEncoder().encode(other ? home.path : root.path),as:UTF8.self)
            let value="""
            {"record":{"identity":{"cwd":\(path)},"rows":{
            "title":{"val":"生成报告"},"turnOutline":{"val":"irrelevant"},"subagent":{"val":{\(sub ? "\"parentSessionId\":\"test\"" : "")}},
            "sessionListMetadata":{"val":{"blank":false,"lastPromptAt":\(Int64(start*1000))}},
            "modelSelection":\(open ? #"{"val":{"lastUsed":{"model":"DeepSeek-V3"}}}"# : "[]"),
            "turnBoundary":{"val":{"openTurnStartSeq":\(open ? "15" : "null"),"lastTurn":1,"lastStepBoundary":{"kind":"\(kind)","seq":21}}},
            "approvalState":{"val":{"turnOpen":false}}
            }}}
            """
            try Data(value.utf8).write(to:url,options:.atomic)
            try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:modified)],ofItemAtPath:url.path)
        }
        try update(dsh,start:now-22,modified:now-3,open:true)
        func another()->URL {sessions.appendingPathComponent("session-"+UUID().uuidString+".json")}
        try update(another(),start:now-20,modified:now-3,other:true)
        try update(another(),start:now-20,modified:now-3,sub:true)
        try update(another(),start:now-20,modified:now-3,kind:"unknown")
        try update(another(),start:now-9900,modified:now-5)
        try Data("not a session".utf8).write(to:another())
        try fm.createSymbolicLink(at:another(),withDestinationURL:dsh)
        let a=Watch(kind:.program,name:"Antigravity",bundleID:AIProgram.antigravity.rawValue,scanNative:false)
        let wrapper=Watch(kind:.program,name:"反重力",bundleID:"com.antigravity.hans.wrapper.antigravity")
        let b=Watch(kind:.program,name:"DeepSeek Harness",bundleID:AIProgram.dsh.rawValue,scanNative:true)
        let scanner=Scanner(turns:LocalTurns(workspace:root,home:home,startup:now))
        func read(_ seconds:Double)->[Job] {
            let sample=scanner.scan([a,b,wrapper],scripts:false,access:false,now:now+seconds,running:[:])
            precondition(sample.observations.isEmpty && sample.aiStates.count==3)
            return sample.jobs
        }
        var changes=Changes(now:now)
        var dedicated=a
        dedicated.workFolder=home.appendingPathComponent("unrelated").path
        let multi=Scanner(turns:LocalTurns(workspace:home,home:home,allProjects:true,startup:now))
        let all=multi.scan([a,b],access:false,now:now,running:[:])
        precondition(all.jobs.filter{$0.turnApp == .antigravity}.count==3)
        precondition(all.jobs.filter{$0.turnApp == .dsh}.count==2)
        var restricted=b;restricted.workFolder=root.path
        let limited=multi.scan([dedicated,restricted],access:false,now:now,running:[:])
        precondition(limited.jobs.count==2)
        precondition(multi.scan([b],access:false,now:now,running:[:]).jobs.count==2)
        print("PASS · Antigravity and DeepSeek across directories, per-app overrides and cache reset")
        let scoped=scanner.scan([dedicated,b],scripts:false,access:false,now:now,running:[:])
        precondition(scoped.jobs.count==2)
        precondition(scoped.jobs.first{$0.turnApp == .antigravity}?.phoneProject=="unrelated")
        precondition(scoped.jobs.first{$0.turnApp == .dsh}?.phoneProject==nil)
        let isolated=Scanner(turns:LocalTurns(workspace:home.appendingPathComponent("other"),home:home,startup:now))
        var explicitB=b;explicitB.workFolder=root.path
        let projects=isolated.scan([explicitB],scripts:false,access:false,now:now,running:[:]).jobs
        precondition(projects.count==1 && projects.first?.phoneProject=="workspace")
        dedicated.workFolder=home.appendingPathComponent("empty").path
        dedicated.fallbackControls=true
        let noMatch=scanner.scan([dedicated,b],scripts:false,access:false,now:now,running:[:])
        precondition(noMatch.jobs.count==1 && noMatch.jobs.first?.turnApp == .dsh && noMatch.observations.count==1)
        precondition(noMatch.aiStates[a.id]?.contains("未匹配")==true)
        dedicated.workFolder=nil
        let preferred=scanner.scan([dedicated],scripts:false,access:false,now:now,running:[:])
        precondition(preferred.observations.isEmpty && preferred.jobs.count==1)
        let running=read(0)
        precondition(running.first{$0.turnApp == .dsh}?.modelName=="DeepSeek-V3")
        precondition(running.count==2 && running.allSatisfy{$0.phase == .running && $0.percent==nil})
        precondition(Set(running.map(\.program))==[a.name,b.name])
        precondition(changes.poll(running,milestones:false).isEmpty)
        sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE',not_fully_idle=1")
        precondition(read(2).allSatisfy{$0.phase == .running})
        sql("UPDATE conversation_summaries SET not_fully_idle=0, last_modified_time=datetime(\(now+3),'unixepoch')")
        try update(dsh,start:now-22,modified:now+3)
        precondition(read(3).contains{$0.turnApp == .dsh && $0.modelName==nil && $0.phase == .done})
        print("PASS · DSH uses last used model only, unknown model formats preserve task completion")
        precondition(read(4).first{$0.turnApp == .antigravity}?.phase == .running)
        let done=read(6)
        let notes=changes.poll(done,milestones:true)
        precondition(notes.count==2 && notes.allSatisfy{$0.label=="本轮结束" && !$0.publicText.contains($0.job.title)})
        precondition(changes.poll(read(8),milestones:true).isEmpty)
        var restart=Changes(now:now+9)
        precondition(restart.poll(read(9),milestones:true).isEmpty)
        try update(dsh,start:now-22,modified:now+10)
        precondition(changes.poll(read(11),milestones:false).isEmpty)
        sql("UPDATE conversation_summaries SET last_user_input_step_index=8, step_count=10, last_user_input_time=datetime(\(now+11),'unixepoch'),last_modified_time=datetime(\(now+12),'unixepoch')")
        try update(dsh,start:now+11,modified:now+12)
        let quick=read(15)
        precondition(quick.count==2 && Set(done.map(\.id)).isDisjoint(with:Set(quick.map(\.id))))
        precondition(changes.poll(quick,milestones:false).count==2)
        precondition(changes.poll(read(16),milestones:false).isEmpty)
        var sample=Sample()
        sample.jobs=[Job(id:"hub-aa",source:"Antigravity",title:"Test",phase:.done,start:now+11,updated:now+12,localName:"检查界面")]
        scanner.turns.collect([a,b],now:now+16,into:&sample)
        precondition(sample.jobs.count==2 && !sample.jobs.contains{$0.turnApp == .antigravity})
        let history=scanner.scan([dedicated],scripts:false,access:false,now:now+19,running:[:])
        precondition(history.observations.count==1 && history.jobs.count==1)
        sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_WAITING_FOR_USER'")
        let question=read(16).first{$0.phase == .waiting}
        precondition(question?.needsInput==true)
        sql("UPDATE conversation_summaries SET last_modified_time=datetime(\(now+16),'unixepoch')")
        precondition(read(16).first{$0.needsInput}?.openedKey==question?.openedKey)
        sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_ERROR'")
        precondition(read(17).contains{$0.phase == .failed})
        sql("UPDATE conversation_summaries SET last_user_input_time=datetime(\(now-7500),'unixepoch'),last_modified_time=datetime(\(now-7000),'unixepoch')")
        let prior=scanner.scan([a],scripts:false,access:false,now:now+17,running:[:])
        precondition(prior.jobs.isEmpty && prior.aiStates[a.id]?.contains("历史记录")==true)
        sql("UPDATE conversation_summaries SET killed=1, last_modified_time=datetime(\(now+17),'unixepoch')")
        precondition(read(17).contains{$0.phase == .stopped})
        // 真实首轮形态：索引一直为 -1，只有用户和回复两步。不得把空会话当作完成。
        sql("UPDATE conversation_summaries SET killed=0,status='CASCADE_RUN_STATUS_IDLE',last_user_input_step_index=-1,step_count=1,last_user_input_time=datetime(\(now+20),'unixepoch'),last_modified_time=datetime(\(now+20),'unixepoch')")
        func firstTurn(_ seconds:Double)->[Job] { read(seconds).filter{$0.turnApp == .antigravity} }
        var firstNotices=Changes(now:now+19)
        precondition(firstTurn(20).isEmpty)
        sql("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING'")
        let initial=firstTurn(21)
        precondition(initial.count==1 && initial.first?.phase == .running)
        precondition(firstNotices.poll(initial,milestones:false).isEmpty)
        sql("UPDATE conversation_summaries SET step_count=2,status='CASCADE_RUN_STATUS_IDLE',not_fully_idle=1,last_modified_time=datetime(\(now+25),'unixepoch')")
        precondition(firstTurn(25).first?.phase == .running)
        sql("UPDATE conversation_summaries SET not_fully_idle=0")
        precondition(firstTurn(26).first?.phase == .running)
        let ended=firstTurn(28)
        precondition(ended.count==1 && ended[0].id==initial[0].id && ended[0].phase == .done)
        precondition(firstNotices.poll(ended,milestones:false).count==1)
        sql("UPDATE conversation_summaries SET last_user_input_step_index=0")
        precondition(firstTurn(29).first?.id==initial[0].id && firstNotices.poll(firstTurn(29),milestones:false).isEmpty)
        sql("UPDATE conversation_summaries SET last_user_input_step_index=-1,last_user_input_time=datetime(\(now+30),'unixepoch'),last_modified_time=datetime(\(now+31),'unixepoch')")
        precondition(firstNotices.poll(firstTurn(32),milestones:false).count==1)
        precondition(firstNotices.poll(firstTurn(33),milestones:false).isEmpty)
        sql("UPDATE conversation_summaries SET last_user_input_step_index=-2")
        precondition(firstTurn(34).isEmpty)
        sql("UPDATE conversation_summaries SET last_user_input_step_index=-1,last_user_input_time=NULL")
        precondition(firstTurn(35).isEmpty)
        print("PASS · Antigravity first turn -1, time guard, partial input, background, debounced completion, late index, instant result once")
        var off=a
        off.enabled=false
        let hidden=scanner.scan([off],scripts:false,access:true,now:now,running:[:])
        precondition(hidden.jobs.isEmpty && hidden.aiStates.isEmpty)
        precondition(AIProgram.identify("com.apple.Safari")==nil && AIProgram.identify("com.tencent.xinWeChat")==nil)
        print("PASS · AI turns, open/idle, isolated scopes, aliases, WAL, subagents, short turns, disable, cache rewrites and deduplication")
    }
}
