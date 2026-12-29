// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite3

// Only event envelopes are interpreted. Never decode prompt, answer or tool payloads.
// One running foreground turn per desktop thread. Different threads remain independent.
final class CodexTurns {
    private struct Edge {
        let turn:UUID
        let at:Double
        let phase:Phase
    }
    private struct Question {
        let call:String
        let at:Double
        let asynchronous:Bool
    }
    private struct Snapshot {
        var bytes:UInt64=0
        var size:UInt64
        var modified:Date
        var start:Edge?
        var result:Edge?
        var question:Question?
    }
    private struct Scope:Equatable {
        let folders:Set<String>, all:Bool, workspace:URL, root:URL?, paused:Set<String>
    }
    private var scopeKey:Scope?
    private var active=[UUID:Job]()
    private var cache=[URL:Snapshot]()
    private let directory:URL
    private let orca:Bool
    private let formatter=ISO8601DateFormatter()
    private let simple=ISO8601DateFormatter()
    private let envelope=try! NSRegularExpression(pattern:
        #"^\{"timestamp":"([^"]{16,32})",(?:"ordinal":[0-9]+,)?"type":"event_msg","payload":\{"type":"(task_started|task_complete|turn_aborted)",(?:"turn_attribution":\{[^{}]{0,360}\},)?(?:"root_turn_id":"[a-fA-F0-9-]{36}",)?"turn_id":"([a-fA-F0-9-]{36})""#)
    init(home:URL,orca:Bool=false) {
        self.orca=orca
        directory=home.appendingPathComponent(".codex").standardizedFileURL
        formatter.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    }
    private func edge(_ bytes:Data.SubSequence)->Edge? {
        guard bytes.starts(with:Self.begin),bytes.prefix(128).range(of:Self.event) != nil else {return nil}
        let head=String(decoding:bytes.prefix(600),as:UTF8.self)
        guard let m=envelope.firstMatch(in:head,range:NSRange(head.startIndex...,in:head)) else {return nil}
        func field(_ i:Int)->String {Range(m.range(at:i),in:head).map {String(head[$0])} ?? ""}
        guard let id=UUID(uuidString:field(3)),let date=formatter.date(from:field(1)) ?? simple.date(from:field(1)) else {return nil}
        let kind=field(2)
        return Edge(turn:id,at:date.timeIntervalSince1970,
                    phase:kind=="task_started" ? .running : (kind=="turn_aborted" ? .stopped : .done))
    }
    private static let begin=Data(#"{"timestamp":"#.utf8)
    private static let event=Data(#""type":"event_msg""#.utf8)
    private static let response=Data(#""type":"response_item""#.utf8)
    private static let request=Data(#""payload":{"type":"function_call","#.utf8)
    private static let output=Data(#""payload":{"type":"function_call_output","#.utf8)
    private static let message=Data(#""payload":{"type":"message","#.utf8)
    private static let callField=Data(#""call_id":""#.utf8)
    private static let reply=Data(#""text":"<send_user_message_question_reply>\n[{\"questionItemId\":\"[\\\"request_user_input_async\\\",\\\""#.utf8)
    // 异步请求的工具返回仅表示已受理。只有用户回复里的配对编号才结束等待。
    // 只提取协议字段，不解码选项、回答、消息正文或工具参数。
    private func updateQuestion(_ line:Data.SubSequence, in value:inout Snapshot) {
        guard let start=value.start,value.result==nil,line.starts(with:Self.begin) else {return}
        let head=line.prefix(420)
        func call(_ bytes:Data.SubSequence)->String? {
            guard let field=bytes.range(of:Self.callField,options:.backwards) else {return nil}
            let suffix=bytes[field.upperBound...].prefix(110)
            guard let end=suffix.firstIndex(of:34) else {return nil}
            let id=String(decoding:suffix[..<end],as:UTF8.self)
            return id.range(of:"^call_[a-zA-Z0-9_-]{3,96}$",options:.regularExpression) != nil ? id : nil
        }
        if head.range(of:Self.request) != nil {
            let async=head.range(of:Data(#""name":"request_user_input_async""#.utf8)) != nil
            guard async || head.range(of:Data(#""name":"request_user_input""#.utf8)) != nil,
                  let id=call(line.suffix(2048)) else {return}
            let stamp=String(decoding:head.dropFirst(Self.begin.count+1).prefix(32).prefix(while:{$0 != 34}),as:UTF8.self)
            guard let at=(formatter.date(from:stamp) ?? simple.date(from:stamp))?.timeIntervalSince1970,
                  at>=start.at else {return}
            value.question=Question(call:id,at:at,asynchronous:async)
        } else if let pending=value.question {
            if pending.asynchronous {
                guard head.range(of:Self.message) != nil,head.range(of:Data(#""role":"user""#.utf8)) != nil,
                      let prefix=head.range(of:Self.reply),
                      line[prefix.upperBound...].starts(with:Data((pending.call+"\\").utf8)) else {return}
            } else {
                guard head.range(of:Self.output) != nil,call(head)==pending.call else {return}
            }
            value.question=nil
        }
    }

    // Long tool results or compaction can put the start outside the last block.
    // Locate the newest start in bounded chunks, without building the whole log in memory.
    private static let chunk:UInt64=4*1024*1024
    // 64 MiB is a diagnostic threshold only. Read backward to the latest start.
    private static let startMarker=Data(#""payload":{"type":"task_started","#.utf8)
    private func replayFrom(_ file:FileHandle, floor:UInt64, size:UInt64) throws ->UInt64 {
        guard size-floor>Self.chunk else {return floor}
        var end=size
        while end>floor {
            let offset=end-floor>Self.chunk ? end-Self.chunk : floor
            try file.seek(toOffset:offset)
            // Overlap the following block so a split start envelope is still recognizable.
            let bytes=try file.read(upToCount:Int(min(size,end+640)-offset)) ?? Data()
            var limit=bytes.endIndex
            while let mark=bytes[..<limit].range(of:Self.startMarker,options:.backwards) {
                let back=bytes[..<mark.lowerBound].suffix(160)
                let newline=back.lastIndex(of:10)
                if newline != nil || offset==0 {
                    let index=newline.map{$0+1} ?? 0
                    let head=bytes[index...].prefix(600).prefix(while:{$0 != 10})
                    if edge(head)?.phase == .running {return offset+UInt64(index)}
                }
                limit=mark.lowerBound
            }
            end=offset
        }
        return floor
    }
    // Codex can switch the indexed log to …-<thread>_<uuid>.jsonl mid-conversation.
    // The first ID still identifies the thread. Never follow an unindexed sibling.
    private static func matchesRollout(_ name:String,thread:UUID)->Bool {
        let ext=".jsonl"
        guard name.hasPrefix("rollout-"),name.lowercased().hasSuffix(ext) else {return false}
        let parts=name.dropLast(ext.count).split(separator:"_",maxSplits:1,omittingEmptySubsequences:false)
        guard parts[0].lowercased().hasSuffix("-"+thread.uuidString.lowercased()) else {return false}
        return parts.count==1 || (parts[1].utf8.count==36 && UUID(uuidString:String(parts[1])) != nil)
    }
    private func snapshot(_ url:URL,thread:UUID) throws ->Snapshot {
        let root=directory.appendingPathComponent("sessions",isDirectory:true)
        guard url.path.hasPrefix(root.path+"/"),url.standardizedFileURL.path==url.path,
              url.resolvingSymlinksInPath().path==url.path,
              Self.matchesRollout(url.lastPathComponent,thread:thread) else {throw SourceError.unavailable}
        let info=try url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard info.isRegularFile==true,info.isSymbolicLink==false,let count=info.fileSize,let modified=info.contentModificationDate else {throw SourceError.unavailable}
        let size=UInt64(count)
        if let old=cache[url],old.size==size,old.modified==modified {return old}
        let file=try FileHandle(forReadingFrom:url)
        defer {try? file.close()}
        let minimum:UInt64=0
        let prior=cache[url].flatMap{$0.size<size && $0.size>=minimum ? $0 : nil}
        var value=Snapshot(bytes:size,size:size,modified:modified,start:prior?.start,result:prior?.result,question:prior?.question)
        func consume(_ line:Data.SubSequence) {
            guard let change=edge(line) else {
                if line.prefix(112).range(of:Self.response) != nil {updateQuestion(line,in:&value)}
                return
            }
            if change.phase == .running {
                value.start=change
                value.result=nil
                value.question=nil
            } else if change.turn==value.start?.turn && change.at >= (value.start?.at ?? 0) {
                value.result=change
                value.question=nil
            } else if value.start==nil {
                value.result=change
            }
        }
        var offset=try replayFrom(file,floor:prior?.size ?? minimum,size:size)
        try file.seek(toOffset:offset)
        var pending=Data()
        value.size=offset
        while offset<size {
            guard let block=try file.read(upToCount:Int(min(size-offset,Self.chunk))),!block.isEmpty else {throw SourceError.unavailable}
            var pos=block.startIndex
            while pos<block.endIndex {
                let end=block[pos...].firstIndex(of:10) ?? block.endIndex
                let part=block[pos..<end]
                do {
                    if pending.isEmpty && end<block.endIndex {consume(part)}
                    else {
                        // Across a block boundary keep only the header and call-id tail.
                        if part.count>3072 {pending.append(part.prefix(1024));pending.append(part.suffix(2048))}
                        else {pending.append(part)}
                        if pending.count>3072 {pending=Data(pending.prefix(1024))+pending.suffix(2048)}
                        if end<block.endIndex {consume(pending);pending.removeAll(keepingCapacity:true)}
                    }
                }
                guard end<block.endIndex else {break}
                pos=end+1
                // Resume at a line boundary. Never accept a partially written event.
                value.size=offset+UInt64(pos)
            }
            offset+=UInt64(block.count)
        }
        return value
    }

    func reset(){cache.removeAll(); active.removeAll(); scopeKey=nil}
    private func retain(_ ids:Set<UUID>,into sample:inout Sample,health:inout CodexHealth) {
        for id in ids {
            guard var job=active[id],!sample.jobs.contains(where:{$0.origin==id}) else {continue}
            job.phase = .unknown
            job.questionAt=nil
            sample.jobs.append(job)
            health.retained+=1
        }
    }
    func indexFailure(into sample:inout Sample) {
        var h=CodexHealth(indexFailed:true)
        retain(Set(active.keys),into:&sample,health:&h)
        if orca {sample.orcaHealth=h} else {sample.health=h}
    }
    // Match the indexed working directory, never enumerate a project or read its files.
    // SQL narrows the candidates. Check path components and symlinks before opening a rollout.
    static func inWorkspace(_ path:String,root:URL,paused:Set<String>)->Bool {
        let base=root.standardizedFileURL.path
        guard base != "/",path.hasPrefix(base+"/") else {return false}
        let suffix=path.dropFirst(base.count+1)
        let parts=suffix.split(separator:"/")
        guard let project=parts.first,!paused.contains(String(project)),
              !parts.contains(where:{$0.hasPrefix(".")}) else {return false}
        let dir=URL(fileURLWithPath:path,isDirectory:true)
        return dir.standardizedFileURL.path==dir.path && dir.resolvingSymlinksInPath().path.hasPrefix(base+"/")
    }
    private struct IndexError:Error {}
    func collect(scope:Set<String>,allProjects:Bool=false,workspace:URL,root:URL?=nil,paused:Set<String>=[],now:Double,cutoff:Double,into sample:inout Sample) throws -> String {
        // Only SQLite open/prepare/step errors are retried on the scanner queue.
        // Each failed attempt closes the connection before waiting. Scope checks
        // and individual log failures never trigger a retry of the whole scan.
        for delay in [0.0,0.10,0.25] {
            if delay>0 {Thread.sleep(forTimeInterval:delay)}
            do {
                return try scanIndex(scope:scope,allProjects:allProjects,workspace:workspace,
                                     root:root,paused:paused,now:now,cutoff:cutoff,into:&sample)
            } catch is IndexError {continue}
        }
        throw SourceError.unavailable
    }
    private func scanIndex(scope:Set<String>,allProjects:Bool=false,workspace:URL,root:URL?=nil,paused:Set<String>=[],now:Double,cutoff:Double,into sample:inout Sample) throws -> String {
        let key=Scope(folders:scope,all:allProjects,workspace:workspace,root:root,paused:paused)
        if key != scopeKey {reset();scopeKey=key}
        var health=CodexHealth()
        var uncertain=Set<UUID>()
        let file=directory.appendingPathComponent("state_5.sqlite")
        guard file.resolvingSymlinksInPath().path==file.path else {throw SourceError.unavailable}
        var db:OpaquePointer?
        defer {sqlite3_close(db)}
        guard sqlite3_open_v2(file.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK else {throw IndexError()}
        sqlite3_busy_timeout(db,80)
        let hasModel=sqlite3_table_column_metadata(db,nil,"threads","model",nil,nil,nil,nil,nil)==SQLITE_OK
        let receipts = !orca && sqlite3_table_column_metadata(db,nil,"thread_read_receipts","last_published_turn",nil,nil,nil,nil,nil)==SQLITE_OK &&
                     sqlite3_table_column_metadata(db,nil,"thread_read_receipts","first_unread_turn",nil,nil,nil,nil,nil)==SQLITE_OK
        let hubs=sample.jobs.filter{$0.id.hasPrefix("hub-") && $0.origin != nil && $0.program=="Codex"}
        let links=Set(hubs.compactMap{$0.origin?.uuidString.lowercased()})
        let prefix=root.map{$0.standardizedFileURL.path+"/"}
        let params=allProjects ? [] : Array(scope)+Array(links)+(prefix.map{[$0]} ?? [])
        guard allProjects || !params.isEmpty,params.count<=900 else {throw SourceError.unavailable}
        func list(_ n:Int)->String {Array(repeating:"?",count:n).joined(separator:",")}
        // Only inspect the desktop client index. Rollout reads remain confined to its sessions directory.
        let filter=allProjects ? "substr(t.cwd,1,1)='/'" : [scope.isEmpty ? nil : "t.cwd IN ("+list(scope.count)+")",
                    links.isEmpty ? nil : "t.id IN ("+list(links.count)+")",
                    prefix==nil ? nil : "instr(t.cwd,?)=1"].compactMap{$0}.joined(separator:" OR ")
        let sql="""
        SELECT t.id, t.rollout_path, \(orca ? "t.name" : "substr(t.name,1,120)"),
               \(receipts ? "r.last_published_turn,r.first_unread_turn IS NULL" : "NULL,0"),t.cwd,
               \(hasModel ? "CASE WHEN length(t.model)<=48 THEN t.model END" : "NULL")
        FROM threads t \(receipts ? "LEFT JOIN thread_read_receipts r ON t.id=r.thread_id" : "")
        WHERE t.archived=0 AND t.originator=? AND t.thread_source='user'
          AND t.updated_at>=? AND (\(filter))
        ORDER BY t.updated_at DESC LIMIT 65
        """
        var stmt:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK,let stmt else {throw IndexError()}
        defer {sqlite3_finalize(stmt)}
        sqlite3_bind_text(stmt,1,orca ? "orca_desktop" : "Codex Desktop",-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
        sqlite3_bind_double(stmt,2,now-86400)
        for (i,param) in params.enumerated(){
            sqlite3_bind_text(stmt,Int32(i+3),param,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
        }
        func text(_ i:Int32)->String {sqlite3_column_text(stmt,i).map{String(cString:$0)} ?? ""}
        var rows=[(UUID,URL,String,UUID?,String?,String?)]()
        var orcaNames=[UUID:OrcaIndex.Name]()
        while true {
            let rc=sqlite3_step(stmt)
            if rc==SQLITE_DONE {break}
            guard rc==SQLITE_ROW else {throw IndexError()}
            guard let thread=UUID(uuidString:text(0)) else {health.invalid+=1;continue}
            let cwd=text(5)
            if !allProjects && !scope.contains(cwd) && !links.contains(text(0)) {
                guard let root,Self.inWorkspace(cwd,root:root,paused:paused) else {continue}
            }
            guard text(1).hasPrefix("/") else {health.invalid+=1;uncertain.insert(thread);continue}
            let seen=sqlite3_column_int(stmt,4)==1 ? UUID(uuidString:text(3)) : nil
            let project=scope.contains(cwd) || !links.contains(text(0)) ?
                Job.folderProject(cwd,workspace:workspace,home:directory.deletingLastPathComponent(),tree:!allProjects && !scope.contains(cwd)) : nil
            if orca {orcaNames[thread]=OrcaIndex.Name.read(stmt,2)}
            let name=orca ? (orcaNames[thread]?.value ?? "") : text(2)
            rows.append((thread,URL(fileURLWithPath:text(1)),name,seen,Job.displayModel(text(6)),project))
        }
        let threads=Set(rows.map{$0.0})
        let bindings=orca ? (try? OrcaIndex.lookup(threads,home:directory.deletingLastPathComponent())) ?? [:] : [:]
        // 打卡可能先于日志或晚于上一轮。保留其原始线程号，禁止转去 Codex 桌面版。
        var titles=[UUID:String](),rejectedTitles=Set<UUID>()
        for row in rows {
            guard orca else {titles[row.0]=Job.safeConversationTitle(row.2);continue}
            let session=bindings[row.0]?.name ?? .missing
            // A rejected session name can have a derived thread alias. Only a missing
            // or generic session may use the thread. An independently named session takes priority.
            let thread=orcaNames[row.0] ?? .missing
            if session == .rejected || thread == .rejected {rejectedTitles.insert(row.0)}
            titles[row.0]=(session == .missing || session == .placeholder ? thread:session).value
        }
        for i in sample.jobs.indices where sample.jobs[i].id.hasPrefix("hub-") {
            guard let thread=sample.jobs[i].origin,threads.contains(thread) else {continue}
            sample.jobs[i].conversationTitle=titles[thread]
            if orca {
                if rejectedTitles.contains(thread) {
                    sample.jobs[i].orcaTitleRejected=true
                    sample.jobs[i].localName=nil
                }
                sample.jobs[i].programName="Orca"
                sample.jobs[i].orcaSession=bindings[thread]?.id
                sample.jobs[i].orcaProject=bindings[thread]?.project
                sample.jobs[i].orcaWorkspace=bindings[thread]?.workspace
            }
        }
        var next=[URL:Snapshot](),matched=Set<String>(),turns=[Job]()
        health.capped=rows.count>64
        if health.capped {uncertain.formUnion(active.keys)}
        for (thread,url,name,seen,model,folderProject) in rows.prefix(64) {
            uncertain.insert(thread)
            health.scanned+=1
            guard Self.matchesRollout(url.lastPathComponent,thread:thread) else {health.rejected+=1;continue}
            guard let snap=try? snapshot(url,thread:thread) else {health.unreadable+=1;continue}
            health.maxBytes=max(health.maxBytes,snap.bytes)
            if snap.bytes>64*1048576 {health.large+=1}
            next[url]=snap
            // Idle conversations only: a follow-up message should not wait for the 2s poll.
            // Observe no more than eight recent logs. Drop the watch once generation starts.
            if sample.idleCodexLogs.count<8 && (snap.start==nil || snap.result != nil) {
                sample.idleCodexLogs.append(url)
            }
            guard let start=snap.start,start.at>0,start.at<=now+5 else {
                if snap.result==nil || active[thread] != nil {health.missingStart+=1}
                continue
            }
            let question=snap.question
            let last=snap.result ?? question.map{Edge(turn:start.turn,at:$0.at,phase:.waiting)} ?? start
            guard last.at<=now+5 else {health.invalid+=1;continue}
            uncertain.remove(thread)
            guard last.phase.active || last.at>=cutoff else {continue}
            let upper=last.phase.active ? now : last.at
            let overlap=hubs.filter{$0.origin==thread && $0.start>=start.at.rounded(.down) && $0.start<=upper}
            let latest=overlap.max{$0.start<$1.start}
            let read=seen==start.turn && last.phase.result
            let binding=bindings[thread]
            let rejected=rejectedTitles.contains(thread)
            // Never derive a title or a phone label from rejected raw text or a linked brief.
            let title:String
            if orca {
                // A local replacement for a generic tab must not expose a new thread name to phones.
                let shared=binding?.name == .placeholder ? nil:titles[thread]
                title=rejected ? "Orca 对话" : (latest?.localName ?? shared.flatMap(Job.brief) ?? "Orca 对话")
            } else {
                title=latest?.localName ?? Job.brief(name) ?? "Codex 对话"
            }
            var job=Job(id:(orca ? "orca-turn-" : "codex-turn-")+start.turn.uuidString.lowercased(),source:orca ? "Orca" : "Codex",
                        title:title,phase:last.phase,start:start.at,updated:last.at,origin:thread,
                        navigationHash:Job.titleHash(name))
            let projects=Set(overlap.map(\.title))
            if projects.isEmpty {job.nativeProject=folderProject}
            else if projects.count==1 {job.nativeProject=Job.shortIdentity(projects.first)}
            job.orcaSession=binding?.id
            job.orcaProject=binding?.project
            job.orcaWorkspace=binding?.workspace
            if rejected {job.orcaTitleRejected=true}
            job.conversationTitle=titles[thread]
            job.readAtSource=read
            job.modelName=model
            job.questionAt=question?.at
            job.asyncQuestion=question?.asynchronous
            turns.append(job)
            matched.formUnion(overlap.map(\.id))
        }
        cache=next
        sample.jobs.removeAll{matched.contains($0.id)}
        sample.jobs+=turns
        retain(uncertain,into:&sample,health:&health)
        active=active.filter{uncertain.contains($0.key)}
        for job in turns where job.phase.active {if let id=job.origin {active[id]=job}}
        if orca {sample.orcaHealth=health} else {sample.health=health}
        if health.issue {return "部分对话信号不可读 · 已保留项目检测"}
        if orca {
            if turns.contains(where:{$0.orcaSession==nil}) {return "已识别任务 · 部分对话编号暂不可用"}
            return turns.isEmpty ? "已连接 · 等待本机新对话" : "已连接 · 可定位原对话"
        }
        if !receipts {return "已连接 · 对话已读状态不可用"}
        if allProjects {return "已连接 · 全部本地项目"}
        return root == nil ? "已连接 · 会话与项目" : "已连接 · 含工作区子目录"
    }
}
