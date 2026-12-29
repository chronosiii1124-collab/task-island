// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite3

// 每个 Store 的后台扫描串行调用。只保留允许范围内的短标题和任务状态。
final class LocalTurns {
    let workspace:URL
    let allProjects:Bool
    private let home:URL
    private let codex:CodexTurns
    private let orca:CodexTurns
    private let recent:Double
    private var orcaGravity=[UUID:Job]()
    private var gravityScope:Set<String>?
    private func collectGravity(scope:Set<String>?,root:URL?,paused:Set<String>,now:Double,cutoff:Double,into sample:inout Sample) throws {
        let key=Set((scope ?? []).map{"path:"+$0}+paused.map{"paused:"+$0}+["root:"+(root?.path ?? ""),"all:"+String(scope==nil)])
        if key != gravityScope {orcaGravity.removeAll();gravityScope=key}
        let records=try OrcaIndex.lookup([],home:home,gravity:true)
        var next=[UUID:Job]()
        for (native,r) in records {
            let path=r.location?.components(separatedBy:"::").dropFirst().first ?? ""
            guard scope==nil || scope!.contains(path) || (root.map{CodexTurns.inWorkspace(path,root:$0,paused:paused)} ?? false) else {continue}
            guard r.at>0,r.at<=now+5 else {continue}
            var job:Job
            if r.state=="open" {
                job=Job(id:"orca-agi-"+native.uuidString.lowercased(),source:"Orca",title:"反重力对话",phase:.running,start:r.at,updated:r.at,origin:native,orcaSession:r.id)
            } else {
                // Only close observed turns. Never import historical results as new alerts.
                guard r.state=="settled",var prior=orcaGravity[native],prior.orcaSession==r.id,prior.start<=r.at else {continue}
                if !prior.phase.result {
                    switch r.outcome {
                    case "success":prior.phase = .done
                    case "cancellation":prior.phase = .stopped
                    case "failure","error":prior.phase = .failed
                    default:prior.phase = .unknown
                    }
                    prior.updated=now
                }
                guard prior.updated>=cutoff else {continue}
                job=prior
            }
            job.orcaTitleRejected=r.name == .rejected ? true:nil
            job.orcaProject=r.project
            job.orcaWorkspace=r.workspace
            job.title=r.workspace ?? "反重力对话"
            job.conversationTitle=r.title // Local only. Keep job.title and the remote board unchanged.
            next[native]=job
        }
        orcaGravity=next
        sample.jobs+=next.values
    }
    private var cache=[URL:CachedSession]()
    private var cacheScope:Set<String>?
    private var runningAntigravity=Set<String>()
    private var pendingAntigravity=[String:Double]()
    private var hasHistory=false
    private struct CachedSession {
        let modified:Double
        let bytes:Int
        let job:Job?
        var matched=false
    }
    init(workspace:URL=Locations.workspace,home:URL=FileManager.default.homeDirectoryForCurrentUser,
         allProjects:Bool=false,startup:Double=Date().timeIntervalSince1970) {
        self.allProjects=allProjects
        self.workspace=workspace.standardizedFileURL
        self.home=home
        codex=CodexTurns(home:home)
        orca=CodexTurns(home:home,orca:true)
        recent=startup-3600
    }

    func collect(_ watches:[Watch],now:Double,into sample:inout Sample) {
        let projects=watches.filter{$0.enabled && $0.kind == .project}.map(\.name)
        var allowed:Set<String>=[workspace.path]
        for name in projects where !name.contains("/") && !["",".",".."].contains(name) {
            allowed.insert(workspace.appendingPathComponent(name).standardizedFileURL.path)
        }
        let watched=watches.filter{$0.enabled && $0.kind == .program}
        let hubs=sample.jobs.filter{$0.id.hasPrefix("hub-")}
        let cutoff=max(recent,now-86400)
        for app in AIProgram.allCases {
            let sources=watched.filter{AIProgram.identify($0.bundleID)==app}
            if sources.isEmpty {
                // 显式关闭软件时，一并暂停来自协作项目的同软件提醒。
                if watches.contains(where:{$0.kind == .program && AIProgram.identify($0.bundleID)==app}) {
                    sample.jobs.removeAll{$0.id.hasPrefix("hub-") && $0.program==app.name}
                }
                if app == .codex {codex.reset()}
                if app == .orca {orca.reset();orcaGravity.removeAll()}
                if app == .dsh {cache.removeAll()}
                if app == .antigravity {runningAntigravity.removeAll();pendingAntigravity.removeAll()}
                continue
            }
            if sources.contains(where:{$0.usesControls}) {
                if app == .codex {codex.reset()}
                if app == .orca {orca.reset();orcaGravity.removeAll()}
                continue
            }
            // 指定软件目录只替换它自己的本地会话范围，不切换其他软件。
            let explicit=Set(sources.compactMap{ $0.workFolder }.filter{$0.hasPrefix("/")})
            // nil is an explicit all-projects choice, never inferred from an empty set.
            let scope:Set<String>? = !explicit.isEmpty ? explicit : (allProjects ? nil : allowed)
            hasHistory=false
            var state:String
            do {
                var jobs=[Job]()
                switch app {
                case .codex,.orca:
                    var folders=scope ?? []
                    if sources.allSatisfy({$0.includeRootThreads==false}) || (workspace.path==home.path && explicit.isEmpty) {
                        folders.remove(workspace.path)
                    }
                    if scope != nil && folders.isEmpty && !hubs.contains(where:{$0.origin != nil}) {
                        (app == .orca ? orca : codex).reset()
                        state="请先选择工作区或项目"
                    } else {
                        do {
                            let followTree=folders.contains(workspace.path) && workspace.path != "/" &&
                                sources.contains{$0.includeRootThreads != false && $0.includeNestedThreads == true}
                            let paused=Set(watches.filter{$0.kind == .project && !$0.enabled}.map(\.name))
                            state=try (app == .orca ? orca : codex).collect(scope:folders,allProjects:scope == nil,workspace:workspace,root:followTree ? workspace : nil,paused:paused,
                                                    now:now,cutoff:cutoff,into:&sample)
                        } catch {
                            (app == .orca ? orca : codex).indexFailure(into:&sample)
                            state=app == .orca ? "会话不可读 · 请检查 Orca 和本地 Codex" : (projects.isEmpty ? "会话不可读 · 请检查 Codex 版本或工作区" : "会话不可读 · 仅跟进协作项目")
                        }
                    }
                case .antigravity:
                    jobs=try antigravity(allowed:scope,now:now,cutoff:cutoff)
                    var pending=[String:Double]()
                    for i in jobs.indices where jobs[i].questionAt != nil {
                        let key=jobs[i].runKey
                        let first=pendingAntigravity[key] ?? jobs[i].updated
                        jobs[i].questionAt=first
                        pending[key]=first
                    }
                    pendingAntigravity=pending
                    // 刚切换为空闲时留出一轮采样，防止步骤间的短暂停顿误报结束。
                    for i in jobs.indices where jobs[i].phase == .done && now-jobs[i].updated<2 {
                        if runningAntigravity.contains(jobs[i].id) {jobs[i].phase = .running}
                    }
                    runningAntigravity=Set(jobs.filter{$0.phase.active}.map(\.id))
                    state="已连接 · 自动跟进本地会话"
                case .dsh:
                    jobs=try sessions(allowed:scope,now:now,cutoff:cutoff)
                    state="已连接 · 自动跟进本地会话"
                }
                if app == .orca {
                    let tree=scope?.contains(workspace.path)==true && workspace.path != "/" && sources.contains{$0.includeRootThreads != false && $0.includeNestedThreads == true}
                    let paused=Set(watches.filter{$0.kind == .project && !$0.enabled}.map(\.name))
                    do {
                        try collectGravity(scope:scope,root:tree ? workspace:nil,paused:paused,now:now,cutoff:cutoff,into:&sample)
                    } catch {
                        for var row in orcaGravity.values where !row.phase.result {
                            row.phase = .unknown
                            sample.jobs.append(row)
                        }
                        state+=" · 反重力状态不可读"
                    }
                    for source in sources {sample.aiStates[source.id]=state}
                    continue
                }
                if app != .codex && jobs.isEmpty {
                    state=hasHistory ? "已匹配历史记录 · 等待新对话" : (scope == nil ? "等待本机新对话" : "近期未匹配到对话 · 请核对目录")
                } else if app != .codex {
                    state=jobs.contains(where:{$0.phase.active}) ? "已识别活动会话" : "已匹配历史会话 · 等待新任务"
                }
                // 仅在同软件、同简称且时间重叠时采用更精确的打卡状态。
                sample.jobs += jobs.filter { job in
                    !hubs.contains { hub in
                        hub.program==app.name && hub.localName==job.displayName &&
                        hub.start <= (job.phase.active ? now : job.updated)+1 &&
                        job.start <= (hub.phase.active ? now : hub.updated)+1
                    }
                }
            } catch {
                state="会话记录暂不可读 · 请在本机启动软件并开始对话"
            }
            for source in sources {sample.aiStates[source.id]=state}
        }
        let embedded=Set(sample.jobs.filter{$0.id.hasPrefix("orca-agi-")}.compactMap(\.origin))
        sample.jobs.removeAll{row in row.id.hasPrefix("agi-") && row.conversationID.map{embedded.contains($0)}==true}
    }

    private func antigravity(allowed:Set<String>?,now:Double,cutoff:Double) throws -> [Job] {
        let file=home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
        guard file.resolvingSymlinksInPath().path==file.standardizedFileURL.path else {throw SourceError.unavailable}
        let wal=file.path+"-wal"
        let fm=FileManager.default
        if !fm.fileExists(atPath:wal),
           let result=try? query(file,closed:true,allowed:allowed,now:now,cutoff:cutoff),
           !fm.fileExists(atPath:wal) {return result}
        return try query(file,closed:false,allowed:allowed,now:now,cutoff:cutoff)
    }

    private func query(_ file:URL,closed:Bool,allowed:Set<String>?,now:Double,cutoff:Double) throws -> [Job] {
        var db:OpaquePointer?
        let path=closed ? file.absoluteString+"?mode=ro&immutable=1" : file.path
        let flags=closed ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READONLY
        defer {sqlite3_close(db)}
        guard sqlite3_open_v2(path,&db,flags,nil)==SQLITE_OK else {throw SourceError.unavailable}
        sqlite3_busy_timeout(db,200)
        let sql="""
        SELECT workspace_uris, conversation_id, status, not_fully_idle, killed, step_count,
               last_user_input_step_index, round((julianday(last_user_input_time)-2440587.5)*86400,3),
               round((julianday(last_modified_time)-2440587.5)*86400,3), substr(title,1,120)
        FROM conversation_summaries
        WHERE nesting_depth=0 AND coalesce(parent_conversation_id,'')=''
          AND unixepoch(last_modified_time)>=? AND last_user_input_step_index>=-1
        """
        var stmt:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK else {throw SourceError.unavailable}
        defer {sqlite3_finalize(stmt)}
        sqlite3_bind_double(stmt,1,now-86400)
        func string(_ index:Int32)->String {
            sqlite3_column_text(stmt,index).map{String(cString:$0)} ?? ""
        }
        var jobs=[Job]()
        while true {
            let status=sqlite3_step(stmt)
            if status==SQLITE_DONE {break}
            guard status==SQLITE_ROW else {throw SourceError.unavailable}
            guard let roots=try? JSONDecoder().decode([String].self,from:Data(string(0).utf8)),
                  (allowed == nil || !roots.isEmpty),roots.allSatisfy({raw in
                      guard let url=URL(string:raw),url.isFileURL,["","localhost"].contains(url.host ?? ""),url.path.hasPrefix("/") else {return false}
                      return allowed?.contains(url.standardizedFileURL.path) ?? true
                  }), let uuid=UUID(uuidString:string(1)) else {continue}
            let start=sqlite3_column_double(stmt,7), updated=sqlite3_column_double(stmt,8)
            // 反重力在首轮短对话中会保留 -1。与首步 0 视为同一轮，
            // 仍要求有效输入时间，并至少出现第二步后才将空闲判为结束。
            guard sqlite3_column_type(stmt,6)==SQLITE_INTEGER else {continue}
            let input=max(0,sqlite3_column_int64(stmt,6)), steps=sqlite3_column_int64(stmt,5)
            guard start>0,start<=updated,updated<=now+60 else {continue}
            let phase:Phase
            if sqlite3_column_int(stmt,4) != 0 {phase = .stopped}
            else {
                switch string(2) {
                case "CASCADE_RUN_STATUS_RUNNING","CASCADE_RUN_STATUS_PENDING": phase = .running
                case "CASCADE_RUN_STATUS_WAITING","CASCADE_RUN_STATUS_WAITING_FOR_USER":phase = .waiting
                case "CASCADE_RUN_STATUS_FAILED","CASCADE_RUN_STATUS_ERROR":phase = .failed
                case "CASCADE_RUN_STATUS_CANCELLED","CASCADE_RUN_STATUS_CANCELED":phase = .stopped
                case "CASCADE_RUN_STATUS_IDLE":
                    if sqlite3_column_int(stmt,3) != 0 {phase = .running}
                    else if steps>0 && input<steps-1 {phase = .done}
                    else {continue}
                default:continue
                }
            }
            hasHistory=true
            guard phase.active || updated>=cutoff else {continue}
            let id="agi-\(input)-\(Int64(start*1000))-"+uuid.uuidString.lowercased()
            let paths=Set(roots.compactMap{URL(string:$0)?.standardizedFileURL.path})
            let project=paths.count==1 ? Job.folderProject(paths.first!,workspace:workspace,home:home) : nil
            jobs.append(Job(id:id,source:AIProgram.antigravity.name,title:Job.brief(string(9)) ?? "AI 会话",
                            phase:phase,start:start,updated:updated,navigationHash:Job.titleHash(string(9)),
                            questionAt:string(2)=="CASCADE_RUN_STATUS_WAITING_FOR_USER" ? updated : nil,nativeProject:project,
                            conversationTitle:Job.safeConversationTitle(string(9))))
        }
        return jobs
    }

    // 只读目录、显示名、最近使用的模型和轮次边界。模型字段变化不应导致任务漏检。
    private struct Projection:Decodable {
        struct Identity:Decodable {let cwd:String}
        struct Value<T:Decodable>:Decodable {let val:T}
        struct Metadata:Decodable {let blank:Bool;let lastPromptAt:Int64?}
        struct Step:Decodable {let kind:String}
        struct Turn:Decodable {let openTurnStartSeq:Int?;let lastTurn:Int?;let lastStepBoundary:Step?}
        struct Approval:Decodable {let turnOpen:Bool}
        struct Agent:Decodable {let parentSessionId:String?}
        struct ModelSelection:Decodable {
            struct Last:Decodable {let model:String}
            struct Selection:Decodable {let lastUsed:Last}
            let name:String?
            init(from decoder:Decoder) throws {
                let selection=try? Value<Selection>(from:decoder)
                name=Job.displayModel(selection?.val.lastUsed.model)
            }
        }
        struct Rows:Decodable {
            let modelSelection:ModelSelection?
            let sessionListMetadata:Value<Metadata>
            let turnBoundary:Value<Turn>
            let approvalState:Value<Approval>?
            let subagent:Value<Agent>?
            let title:Value<String?>?
        }
        struct Location:Decodable {
            struct Root:Decodable {let identity:Identity}
            let record:Root
        }
        struct Record:Decodable {let rows:Rows}
        let record:Record
    }

    private func sessions(allowed:Set<String>?,now:Double,cutoff:Double) throws -> [Job] {
        let folder=home.appendingPathComponent(".dsh/storages/session_projcache/sessions")
        guard folder.resolvingSymlinksInPath().path==folder.standardizedFileURL.path else {throw SourceError.unavailable}
        let keys:Set<URLResourceKey>=[.isRegularFileKey,.isSymbolicLinkKey,.contentModificationDateKey,.fileSizeKey]
        let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)
        if allowed != cacheScope {cache.removeAll();cacheScope=allowed}
        var next=[URL:CachedSession]()
        var candidates=0,decoded=0
        for url in files where url.pathExtension=="json" && url.lastPathComponent.hasPrefix("session-") {
            let name=url.deletingPathExtension().lastPathComponent.dropFirst(8)
            guard let uuid=UUID(uuidString:String(name)),
                  let info=try? url.resourceValues(forKeys:keys),
                  info.isRegularFile==true,info.isSymbolicLink==false,let size=info.fileSize,size<=8*1024*1024,
                  let updated=info.contentModificationDate?.timeIntervalSince1970,
                  updated>=now-86400,updated<=now+60 else {continue}
            candidates+=1
            if let hit=cache[url],hit.modified==updated,hit.bytes==size {
                decoded+=1
                next[url]=hit
                continue
            }
            let decoder=JSONDecoder()
            guard let data=try? Data(contentsOf:url),
                  let location=try? decoder.decode(Projection.Location.self,from:data) else {continue}
            // 未选目录只记文件版本号，下次不再打开，范围变化时重新判断。
            if !(allowed?.contains(location.record.identity.cwd) ?? location.record.identity.cwd.hasPrefix("/")) {
                decoded+=1
                next[url]=CachedSession(modified:updated,bytes:size,job:nil)
                continue
            }
            guard let rows=try? decoder.decode(Projection.self,from:data).record.rows else {continue}
            decoded+=1
            next[url]=CachedSession(modified:updated,bytes:size,job:nil)
            let meta=rows.sessionListMetadata.val,turn=rows.turnBoundary.val
            guard rows.subagent?.val.parentSessionId==nil,!meta.blank,
                  let stamp=meta.lastPromptAt,stamp>0 else {continue}
            let start=Double(stamp)/1000
            guard start<=updated+1,start<=now+60 else {continue}
            let phase:Phase
            if turn.openTurnStartSeq != nil || rows.approvalState?.val.turnOpen==true {phase = .running}
            else {
                guard (turn.lastTurn ?? 0)>0 else {continue}
                switch turn.lastStepBoundary?.kind {
                case "end":phase = .done
                case "abort","cancel":phase = .stopped
                case "error","failed":phase = .failed
                default:continue
                }
            }
            next[url]?.matched=true
            guard phase.active || start>=cutoff || cache[url]?.job?.phase.active==true else {continue}
            let id="dsh-\(stamp)-"+uuid.uuidString.lowercased()
            let job=Job(id:id,source:AIProgram.dsh.name,title:Job.brief(rows.title?.val ?? "") ?? "AI 会话",
                        phase:phase,start:start,updated:max(start,updated),navigationHash:Job.titleHash(rows.title?.val ?? ""),
                        modelName:rows.modelSelection?.name,
                        nativeProject:Job.folderProject(location.record.identity.cwd,workspace:workspace,home:home),
                        conversationTitle:Job.safeConversationTitle(rows.title?.val ?? ""))
            next[url]=CachedSession(modified:updated,bytes:size,job:job)
        }
        if candidates>0 && decoded==0 {throw SourceError.unavailable}
        cache=next
        hasHistory=next.values.contains{$0.matched || $0.job != nil}
        return next.values.compactMap(\.job)
    }
}
