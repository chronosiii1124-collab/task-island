import Foundation
import SQLite3
import AppKit
import ApplicationServices

enum Locations {
    static let root = Bundle.main.bundleURL.deletingLastPathComponent()
    static let legacyWorkspace = root.deletingLastPathComponent()
    static var workspace:URL {
        if let path=UserDefaults.standard.string(forKey:"workspaceFolder"),path.hasPrefix("/") {
            return URL(fileURLWithPath:path,isDirectory:true).standardizedFileURL
        }
        if FileManager.default.fileExists(atPath:db(in:legacyWorkspace).path) {return legacyWorkspace}
        return FileManager.default.homeDirectoryForCurrentUser
    }
    static func db(in root:URL)->URL {root.appendingPathComponent(".task-island/shared.sqlite")}
    static var database:URL {db(in:workspace)}
    static let portableEvents=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".task-island/events")
    static let events = root.appendingPathComponent(".build/events")
}

enum SourceError: Error { case unavailable }

struct Collaboration {
    let file: URL
    func read(project: String, now: Double) throws -> [Job] {
        // 部分 macOS SQLite 构建以只读模式打开已检查点化的 WAL 库时无法新建共享内存。
        // 只有不存在待合并 WAL 时才读主库快照，遇到写入切回普通只读连接。
        let wal=file.path+"-wal"
        let fm=FileManager.default
        if !fm.fileExists(atPath:wal), let snapshot=try? query(project:project,now:now,closed:true), !fm.fileExists(atPath:wal) {
            return snapshot
        }
        return try query(project:project,now:now,closed:false)
    }
    private func query(project:String, now:Double, closed:Bool) throws -> [Job] {
        var db: OpaquePointer?
        let path=closed ? file.absoluteString+"?mode=ro&immutable=1" : file.path
        let flags=closed ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw SourceError.unavailable
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 300)
        let hasName=sqlite3_table_column_metadata(db,nil,"collab_runs","task",nil,nil,nil,nil,nil)==SQLITE_OK
        let nameClause=hasName ? "substr(task,1,72)" : "NULL"
        let query = """
          SELECT run_id,model,status,unixepoch(started_at),unixepoch(lease_until),unixepoch(finished_at), \(nameClause)
          FROM collab_runs WHERE product=? AND
          (status='running' OR unixepoch(finished_at)>=?)
          ORDER BY started_at DESC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,query,-1,&stmt,nil) == SQLITE_OK else { throw SourceError.unavailable }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt,1,project,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
        sqlite3_bind_double(stmt,2,now-86400)
        let string: (Int32) -> String = { i in
            guard let s = sqlite3_column_text(stmt,i) else { return "" }
            return String(cString:s)
        }
        var jobs = [Job]()
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            if step != SQLITE_ROW { throw SourceError.unavailable }
            let id = string(0), model = string(1), state = string(2)
            let start = sqlite3_column_double(stmt,3), lease = sqlite3_column_double(stmt,4)
            let finish = sqlite3_column_double(stmt,5)
            var phase: Phase
            switch state {
            case "running": phase = lease >= now ? .running : .unknown
            // 协作中心以 blocked 或 stale 结单时已释放文件锁，不代表仍有审批在等用户。
            // 保留这轮记录和跳转目标，让已有的已读标记继续生效。
            case "blocked", "stale": phase = .stopped
            case "completed": phase = .done
            case "failed": phase = .failed
            default: phase = .unknown
            }
            let time = finish > 0 ? finish : (phase == .unknown ? lease : start)
            guard start > 0, phase != .unknown || time >= now-86400 else { continue }
            var job=Job(id:"hub-"+id,source:model,title:project,phase:phase,percent:nil,start:start,updated:time)
            job.localName=Job.brief(string(6))
            job.origin=JobTarget.origin(job,workspace:file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
            jobs.append(job)
        }
        return jobs
    }
}

struct ScriptEvents {
    let folder: URL
    private struct Record: Decodable {
        var id: String, title: String
        var phase: Phase
        var percent: Int?
        var start: Double, updated: Double
        var pid: Int32?
        var program:String?
    }
    func read(now: Double) -> [Job] {
        let keys: Set<URLResourceKey> = [.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]
        let files = (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)) ?? []
        return files.compactMap { url -> Job? in
            guard url.pathExtension=="json",
                  let props=try? url.resourceValues(forKeys:keys), props.isRegularFile==true, props.isSymbolicLink==false,
                  let size=props.fileSize, size<=4096, let data=try? Data(contentsOf:url),
                  let r=try? JSONDecoder().decode(Record.self,from:data),
                  r.id+".json"==url.lastPathComponent, r.id.count==32, r.id.allSatisfy({$0.isHexDigit}),
                  r.start>0, r.start<=r.updated, r.updated<=now+60,
                  (0...100).contains(r.percent ?? 0) else { return nil }
            var phase=r.phase
            if phase.active, let pid=r.pid, pid<=1 || (kill(pid,0) != 0 && errno==ESRCH) { phase = .unknown }
            guard phase.active || r.updated>=now-86400 else { return nil }
            return Job(id:"cli-"+r.id,source:"终端",title:String(r.title.prefix(60)),phase:phase,percent:r.percent,start:r.start,updated:r.updated,programName:r.program)
        }
    }
}

struct CodexHealth:Equatable {
    var indexFailed=false
    var maxBytes:UInt64=0
    var large=0, retained=0
    var scanned=0, rejected=0, unreadable=0, missingStart=0, invalid=0
    var capped=false
    var issue:Bool {indexFailed || capped || rejected+unreadable+missingStart+invalid>0}
    var emptyText:String {issue ? "检测异常 · 重试中" : "暂无任务"}
    var report:String {
        if indexFailed {return "会话索引读取失败 · 待确认 \(retained)"}
        return "最大日志 \(maxBytes/1048576) MiB · 超过 64 MiB \(large) · 待确认 \(retained) · 已查 \(scanned) · 编号异常 \(rejected) · 日志读取失败 \(unreadable) · 缺开始信号 \(missingStart) · 索引行异常 \(invalid) · 超扫描上限 \(capped ? "是":"否")"
    }
}
struct Sample {
    var health:CodexHealth?
    var orcaHealth:CodexHealth?
    var jobs=[Job]()
    // In-memory only. The UI and notifications never receive local file paths.
    var idleCodexLogs=[URL]()
    var unavailable=false
    var observations=[ProgramObservation]()
    var aiStates=[String:String]()
    var lost=Set<String>()
    var reached=Set<String>()
}

enum Recognition {
    static func primaryActive(_ program:String,rows:[Job],now:Double)->Bool {
        rows.contains { job in
            guard job.program==program, job.source=="Skill" || job.turnApp != nil || job.id.hasPrefix("hub-") else {return false}
            return job.phase.active || now-job.updated<5
        }
    }
}

struct Scanner {
    var turns=LocalTurns()
    var portable:URL=Locations.portableEvents
    func scan(_ list:[Watch], scripts:Bool, access:Bool, now:Double, running: [pid_t:Double],bundles:[pid_t:String]=[:],legacyAccess:Bool?=nil) -> Sample {
        var result=Sample()
        let db=Collaboration(file:Locations.db(in:turns.workspace))
        if scripts {
            result.jobs=ScriptEvents(folder:Locations.events).read(now:now)
            let disabled=Set(list.filter{$0.kind == .program && !$0.enabled}.map{ProgramName.normalize($0.name,bundle:$0.bundleID)})
            for var job in ScriptEvents(folder:portable).read(now:now) where !disabled.contains(job.program) {
                if job.updated<now-86400 {continue}
                job.source="Skill"
                if !result.jobs.contains(where:{$0.id==job.id}) {result.jobs.append(job)}
            }
        }
        var cache=[pid_t:ProgressScan]()
        func scanApp(_ pid:pid_t)->ProgressScan {
            if let value=cache[pid]{return value}
            let value=ProgressReader.read(pid)
            cache[pid]=value
            return value
        }
        for w in list where w.enabled {
            if w.kind == .program {
                continue
            }
            if w.kind == .project {
                do { result.jobs += try db.read(project:w.name,now:now) }
                catch { result.unavailable=true }
                continue
            }
            var state=w.phase, pct=w.percent, time=w.end ?? now, source=w.app ?? "手动"
            if w.kind == .manual {source="手动"}
            if w.kind == .demo {
                source="体验"
                pct=min(100, max(0, Int((now-w.start)*100/30)))
                if now>=w.start+30 { state = .done; time=w.start+30 }
            } else if w.kind == .app && state == .running, let pid=w.pid {
                if let launched=running[pid], w.launched == nil || abs(launched-w.launched!) < 1 {
                    if (legacyAccess ?? access) && w.scanNative != false {
                        let scan=scanApp(pid)
                        if scan.complete && scan.items.count==1 {pct=scan.items.first?.percent}
                    }
                    if pct==100 { result.reached.insert(w.id); state = .waiting }
                } else {
                    result.lost.insert(w.id)
                    state = .waiting
                }
            }
            if w.kind == .app && state == .running && pct==nil { source += " · 仅计时" }
            if w.kind == .app && state == .waiting { source += pct==100 ? " · 进度满，请确认" : (pct == nil ? " · 已退出，请确认" : " · 进度中断，请确认") }
            guard state.active || time>=now-86400 else { continue }
            result.jobs.append(Job(id:w.id,source:source,title:w.name,phase:state,percent:pct,start:w.start,updated:time,programName:w.app))
        }
        turns.collect(list,now:now,into:&result)
        // 先收集本地信号，确认没有活跃任务后才扫描对应应用的控件。
        for var w in list where w.enabled && w.kind == .program {
            let ai=AIProgram.identify(w.bundleID)
            let name=ProgramName.normalize(w.name,bundle:w.bundleID)
            if result.jobs.contains(where:{$0.program==name && $0.source=="Skill" && ($0.phase.active || now-$0.updated<6)}) {
                result.aiStates[w.id]="已接收 Skill 任务"
                continue
            }
            if ai != nil && !w.usesControls && !w.supplementsControls {continue}
            if Recognition.primaryActive(name,rows:result.jobs,now:now) {continue}
            if w.supplementsControls {w.scanNative=true}
            let pids=bundles.keys.filter {pid in
                guard let id=bundles[pid] else {return false}
                return id==w.bundleID || (ai != nil && AIProgram.identify(id)==ai)
            }.sorted()
            var reads=[ProcessRead]()
            if w.scanNative == true && access {
                for pid in pids {
                    reads.append(ProcessRead(pid:pid,launch:running[pid] ?? 0,scan:ProgressReader.read(pid,watch:w)))
                }
            }
            let observation=ProgramObservation(watch:w,online:!pids.isEmpty,authorized:access,reads:reads)
            if w.supplementsControls {
                let primary=result.aiStates[w.id] ?? "等待工作区信号"
                result.aiStates[w.id]=(access && !reads.isEmpty) ? "界面补检 · "+observation.state :
                    primary+" · "+(access ? "软件未运行" : "补检需辅助功能")
            }
            result.observations.append(observation)
        }
        return result
    }
}

// Accelerate DSH when an atomic cache update changes the directory. An event only
// requests a fresh sample. It never creates or completes an inferred task.
final class SessionChanges {
    private let source:DispatchSourceFileSystemObject
    private var queued=false
    private(set) var valid=true
    convenience init?(folder:URL,refresh:@escaping ()->Void) {
        self.init(url:folder,directory:true,delay:0.18,refresh:refresh)
    }
    convenience init?(log:URL,refresh:@escaping ()->Void) {
        self.init(url:log,directory:false,delay:0.06,refresh:refresh)
    }
    private init?(url:URL,directory:Bool,delay:Double,refresh:@escaping ()->Void) {
        guard url.resolvingSymlinksInPath().path==url.standardizedFileURL.path else {return nil}
        let fd=Darwin.open(url.path,O_EVTONLY | (directory ? O_DIRECTORY : 0) | O_CLOEXEC | O_NOFOLLOW)
        guard fd>=0 else {return nil}
        source=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.delete,.rename,.revoke],queue:.main)
        source.setCancelHandler {Darwin.close(fd)}
        source.setEventHandler { [weak self] in
            guard let self else {return}
            if !source.data.intersection([.delete,.rename,.revoke]).isEmpty {
                valid=false;source.cancel();return
            }
            guard !queued else {return}
            queued=true
            DispatchQueue.main.asyncAfter(deadline:.now()+delay) { [weak self] in
                guard let self,self.valid else {return}
                self.queued=false
                refresh()
            }
        }
        source.resume()
    }
    deinit {source.cancel()}
}
