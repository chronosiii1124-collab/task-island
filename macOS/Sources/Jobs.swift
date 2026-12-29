import Foundation

enum Phase: String, Codable {
    case running, waiting, done, failed, stopped, unknown

    var text: String {
        switch self {
        case .running: return "进行中"
        case .waiting: return "待处理"
        case .done: return "已完成"
        case .failed: return "失败"
        case .stopped: return "已停止"
        case .unknown: return "状态未知"
        }
    }
    var active: Bool { self == .running || self == .waiting }
    var result: Bool { self == .done || self == .failed || self == .stopped }
}

struct Job: Identifiable, Equatable, Codable {
    let id: String
    var source: String
    var title: String
    var phase: Phase
    var percent: Int?
    var start: Double
    var updated: Double
    var origin: UUID? = nil
    var localName: String? = nil
    var programName: String? = nil
    var nativePID: Int32? = nil
    var nativeLaunch: Double? = nil
    // 和进程启动时间一起使用，仅帮助恢复原窗口，不能证明会话已读。
    var nativeWindow:String? = nil
    // 只用于本次进程内精确比对完整侧栏名称，显示简称不能作为长标题的前缀匹配。
    var navigationHash:Int? = nil
    var readAtSource:Bool? = nil
    var modelName:String? = nil
    var questionAt:Double? = nil
    var asyncQuestion:Bool? = nil
    var runningWithQuestion:Bool {needsInput && asyncQuestion == true}
    var inProgress:Bool {phase == .running || runningWithQuestion}
    var keepAfterRead:Bool {needsInput && (turnApp == .orca || turnApp == .codex)}
    // Keep the project identity separate from navigation, progress and conversation titles.
    var nativeProject:String? = nil
    // Orca 的标签页编号与本地 Codex 线程编号不同。只在本机定位时使用。
    var orcaSession:UUID? = nil
    var orcaProject:String? = nil
    var orcaWorkspace:String? = nil
    // Missing permits an independent task label. Rejected must never recover its own summary.
    var orcaTitleRejected:Bool? = nil
    // Only affects the local island. Never infer a bot, dispatch or destination from a label.
    private var orcaIslandJob:Bool {
        turnApp == .orca || (program=="Orca" && (id.hasPrefix("orca-agi-") || id.hasPrefix("hub-")))
    }
    static func isOrcaPlaceholder(_ name:String)->Bool {
        name.range(of:#"(?i)^(bot[\p{Pd}_ ]*\p{Nd}+|未命名对话|新对话|Orca 对话|Codex 对话|反重力对话|New Chat|Untitled)$"#,options:.regularExpression) != nil
    }
    static func islandName(_ raw:String?,explicitProject:Bool=false)->String? {
        guard let raw,raw.unicodeScalars.count<=120,raw.rangeOfCharacter(from:.newlines)==nil,
              let name=safeConversationTitle(raw),shortIdentity(raw) != nil,
              name.range(of:#"\d{7,}|[\p{Cf}\p{Zl}\p{Zp}]"#,options:.regularExpression)==nil else {return nil}
        // Keep an explicitly registered project, even if its name resembles a folder alias.
        if !explicitProject && isOrcaPlaceholder(name) {return nil}
        return name
    }
    private var orcaLabels:(context:String,subject:String) {
        let project=Self.islandName(orcaProject,explicitProject:true)
                    ?? Self.islandName(id.hasPrefix("hub-") ? title : nativeProject)
        let space=Self.islandName(orcaWorkspace)
        // An unsafe full title must not reappear as a shortened displayName.
        let mayUseSummary=conversationTitle==nil && orcaTitleRejected != true
        let chat=Self.islandName(conversationTitle) ?? (mayUseSummary ? Self.islandName(displayName):nil)
        let context=project ?? (chat != nil && chat != space ? space:nil) ?? "Orca"
        let subject=[chat,space].compactMap{$0}.first{$0 != context} ?? "对话 "+code
        return (context,subject)
    }
    var listTitle:String {
        guard program=="Orca" else {return displayName}
        guard orcaIslandJob else {return Self.islandName(displayName) ?? "Orca · 任务 "+code}
        let names=orcaLabels
        return String(names.context.prefix(24))+" · "+String(names.subject.prefix(24))+(id.hasPrefix("orca-agi-") ? " · 反重力":"")
    }
    // Local conversation metadata only. The phone and navigation use their own fields.
    var conversationTitle:String? = nil

    static func shortIdentity(_ raw:String?) -> String? {
        guard let raw, !raw.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
              raw.range(of:#"[/\\:@%?#]|[\u202A-\u202E\u2066-\u2069]"#,options:.regularExpression)==nil else {return nil}
        let name=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,!name.hasPrefix("."),!name.hasPrefix("sk-"),
              !name.hasPrefix("SPT_"),!name.hasPrefix("UID_") else {return nil}
        if name.count==1 && name.first?.isLetter==true {return name}
        return brief(name)
    }
    var phoneProject:String? {
        let hub=id.hasPrefix("hub-")
        let raw=hub ? title : nativeProject
        guard let name=raw,let old=Self.shortIdentity(name == "任务桌宠" ? "任务岛" : name) else {return nil}
        // Never forward bare numbered bot folders, even when a standalone collector saw the folder.
        guard old.range(of:#"(?i)^bot[\p{Pd}_ ]*\p{Nd}+$"#,options:.regularExpression)==nil else {return nil}
        guard program=="Orca" || turnApp == .orca else {return old}
        // Only suppress an existing phone label. Never substitute a workspace, chat, bot or new repo name.
        // A hub title comes from the explicitly watched project. For a native turn require
        // an unambiguous session and agreement between the old project label and registered repo.
        guard orcaTitleRejected != true,hub || (id.hasPrefix("orca-turn-") && orcaSession != nil && orcaProject==name),
              name != conversationTitle, name != localName, hub || name != title,
              old==name || name=="任务桌宠", Self.islandName(name) != nil,
              name.range(of:#"^[\p{L}\p{M}0-9 _-]{1,24}$"#,options:.regularExpression) != nil,
              name.filter(\.isNumber).count<5,
              name.range(of:#"(?i)^(bots?|orca)($|[ _0-9-])|^(sk[-_]|spt_|uid_)|手机号|身份证|银行卡|口令|私钥|授权码|助记词|passwd|credential|bearer"#,options:.regularExpression)==nil else {return nil}
        return old
    }
    var phoneApp:String? {
        switch turnApp {
        case .codex,.orca: return turnApp?.name
        case .antigravity: return "反重力"
        case .dsh: return "DeepSeek"
        case nil: break
        }
        let raw=programName ?? source
        guard Self.shortIdentity(raw) != nil else {return nil}
        switch program {
        case AIProgram.antigravity.name: return "反重力"
        case AIProgram.dsh.name: return "DeepSeek"
        case "其他","界面识别","原生进度","等待确认","Skill","手动","体验": return nil
        default:return Self.shortIdentity(program)
        }
    }
    // Called only on already matched folders. Never store a filesystem path as a notification label.
    static func folderProject(_ cwd:String,workspace:URL,home:URL,tree:Bool=false)->String? {
        guard cwd.hasPrefix("/"),cwd != "/",cwd != home.standardizedFileURL.path,
              cwd != workspace.standardizedFileURL.path else {return nil}
        let url=URL(fileURLWithPath:cwd,isDirectory:true).standardizedFileURL
        guard url.path==cwd,!home.path.hasPrefix(cwd+"/") else {return nil}
        let prefix=workspace.standardizedFileURL.path+"/"
        if tree && cwd.hasPrefix(prefix) {
            return shortIdentity(cwd.dropFirst(prefix.count).split(separator:"/").first.map(String.init))
        }
        return shortIdentity(url.lastPathComponent)
    }
    // 进度条消失、窗口失联等不确定状态不能作为用户选择请求。
    var needsInput:Bool {
        phase == .waiting && (questionAt != nil || source=="等待确认" || source=="Skill")
    }
    var inputStamp:Double {questionAt ?? updated}
    // 只接受来自模型元数据的短名称。不要把链接、路径或疑似凭据带到悬浮窗。
    static func displayModel(_ raw:String?) -> String? {
        guard let name=raw?.trimmingCharacters(in:.whitespacesAndNewlines),
              (2...48).contains(name.count),
              name.range(of:#"^[\p{L}0-9][\p{L}0-9_. +()-]*$"#,options:.regularExpression) != nil,
              name.range(of:#"(?i)token|secret|password|cookie|key|sk-|密码|密钥|令牌|[a-z0-9]{20,}"#,options:.regularExpression)==nil
        else {return nil}
        return name
    }
    var conversationID:UUID? {
        if turnApp == .orca || program=="Orca" {return orcaSession}
        return origin ?? (turnApp != nil ? UUID(uuidString:String(id.suffix(36))) : nil)
    }
    // 同一软件可同时开多个会话。不能用项目、软件名或截断的标题猜测哪一轮已经看过。
    static func supersededResults(in rows:[Job])->[Job] {
        var latest=[UUID:Double]()
        for row in rows where row.program=="Codex" || row.program=="Orca" {
            guard let id=row.origin else {continue}
            latest[id]=max(row.start,latest[id] ?? 0)
        }
        return rows.filter { row in
            guard row.phase == .done || row.phase == .stopped,let id=row.origin,
                  (row.program=="Codex" || row.program=="Orca"),let start=latest[id] else {return false}
            return row.start<start && row.updated<=start
        }
    }
    static func titleHash(_ raw:String)->Int? {
        let value=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (2...119).contains(value.count),brief(value) != nil else {return nil}
        return value.hashValue
    }
    var program:String { ProgramName.normalize(programName ?? source) }
    var islandTitle:String {
        if orcaIslandJob {
            let subject=Self.islandName(conversationTitle) ?? orcaLabels.subject
            return phase == .done ? subject : String(subject.prefix(24))
        }
        if phase == .done,let conversationTitle {return conversationTitle}
        if program=="Muse" && displayName.hasPrefix("对话 · ") {return "Muse 对话 · "+startClock}
        return displayName
    }
    var displayName: String {
        let name=localName ?? title
        if program=="Muse" && (name=="Muse 对话" || name=="Muse 任务" || name.hasPrefix("#")) {
            return "对话 · "+startClock
        }
        return name
    }
    // 通知和点击都定位到同一轮，显示名称、进度、最近更新时间变化不产生新轮次。
    var runKey:String {id+"/"+String(start.bitPattern,radix:16)}
    var openedKey:String {needsInput ? "input/"+runKey+"/"+String(inputStamp.bitPattern,radix:16) : "opened/"+runKey}
    var receiptKey:String {"announced/"+(needsInput ? openedKey : runKey)}
    var startClock:String {
        let parts=Calendar.current.dateComponents([.hour,.minute,.second],from:Date(timeIntervalSince1970:start))
        return String(format:"%02d:%02d:%02d",parts.hour ?? 0,parts.minute ?? 0,parts.second ?? 0)
    }
    var sourceCaption:String {
        program=="Muse" ? "Muse · "+startClock : (program=="Orca" ? "Orca" : displaySource)+"  "+code
    }
    var turnApp:AIProgram? {
        if id.hasPrefix("orca-turn-") || orcaSession != nil {return .orca}
        if id.hasPrefix("codex-turn-") {return .codex}
        if id.hasPrefix("agi-") {return .antigravity}
        if id.hasPrefix("dsh-") {return .dsh}
        return nil
    }
    // 同一轮结束后，软件仍可能更新标题或重写缓存。
    var resultStamp:Double {needsInput ? inputStamp : (turnApp == nil ? updated : start)}
    var isConversation:Bool {turnApp != nil || id.hasPrefix("ax-turn-")}
    var canDismissPending:Bool {phase == .waiting || phase == .unknown}
    var phaseLabel:String {
        if phase == .unknown && (turnApp == .codex || turnApp == .orca) {return "待确认"}
        if runningWithQuestion {return "进行中 · 待确认"}
        if needsInput {return turnApp == .codex ? "等你选择" : "等你确认"}
        return isConversation && phase == .done ? "本轮结束" : phase.text
    }
    var displaySource: String {
        if localName != nil {return title+" · "+source}
        if programName != nil && program != source && !source.hasPrefix(program+" ·") {return program+" · "+source}
        return source
    }
    // 提取可显示的简称，隐藏可能包含凭据或长标识的内容。
    private static let sensitiveTitlePattern="(?i)token|cookie|secret|password|key|密码|密钥|令牌|验证码|https?://|[a-z0-9_-]{16,}"
    static func safeConversationTitle(_ raw:String) -> String? {
        guard raw.range(of:sensitiveTitlePattern,
                        options:.regularExpression)==nil else {return nil}
        let value=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty,value.rangeOfCharacter(from:.controlCharacters)==nil else {return nil}
        return String(value.prefix(120))
    }
    static func brief(_ raw:String) -> String? {
        guard raw.range(of:sensitiveTitlePattern,options:.regularExpression)==nil else {return nil}
        let phrase=raw.components(separatedBy:CharacterSet(charactersIn:"，,。；;\n")).first ?? ""
        let title=phrase.trimmingCharacters(in:.whitespacesAndNewlines)
        return title.count>=2 ? String(title.prefix(24)) : nil
    }

    var status: String {
        if phase == .running, let percent { return "\(percent)%" }
        return phaseLabel
    }

    func duration(at now: Double) -> String {
        let seconds = max(0, Int((inProgress ? now : updated) - start))
        if seconds >= 3600 { return "\(seconds / 3600) 小时 \(seconds % 3600 / 60) 分" }
        if seconds >= 60 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds) 秒"
    }
}

func sortedJobs(_ jobs: [Job]) -> [Job] {
    let rank: [Phase:Int] = [.waiting:0, .running:1, .failed:2, .done:2, .stopped:2, .unknown:3]
    return jobs.sorted {
        let a = rank[$0.phase]!, b = rank[$1.phase]!
        if a != b { return a < b }
        if $0.updated == $1.updated { return $0.id < $1.id }
        return $0.updated > $1.updated
    }
}

enum WatchKind: String, Codable {
    case project, app, manual, demo, program
}

struct Watch: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var kind: WatchKind
    var name: String
    var enabled = true
    var app: String?
    var pid: Int32?
    var launched: Double?
    var bundleID:String?
    var scanNative:Bool?
    var customScan:Bool?
    var fallbackControls:Bool?
    var workFolder:String?
    var includeRootThreads:Bool?
    var includeNestedThreads:Bool?
    var busyButton:String?
    var readyButton:String?
    var start = Date().timeIntervalSince1970
    var end: Double?
    var phase: Phase = .running
    var percent: Int?
    var detail: String {
        switch kind {
        case .project: return "协作项目 · 按打卡状态自动更新"
        case .program: return scanNative == true ? "软件 · 跟进原生进度" : "软件 · 已加入"
        case .manual: return app.map { "手动任务 · "+$0 } ?? "手动任务"
        case .demo: return "演示 · 30 秒"
        case .app: return "应用 · " + (app ?? "未知")
        }
    }
}

struct Notice: Equatable {
    let job: Job
    let milegroupa: Int?

    var label: String {
        if let n = milegroupa { return "进度达到 \(n)%" }
        return job.phaseLabel
    }

    // 不把任务名、项目路径或命令发送到推送服务。
    var publicText: String {
        let code = job.id.filter { $0.isHexDigit }.suffix(4).uppercased()
        return "Mac 任务 #\(code) · \(label)\n用时 \(job.duration(at: job.updated))"
    }
}

struct Changes {
    private var known = [String:Job]()
    private var seen = Set<String>()
    private var since: Double

    init(now: Double) { since = now }

    mutating func poll(_ jobs: [Job], milegroupas: Bool) -> [Notice] {
        var out = [Notice]()
        for job in jobs {
            let old = known.updateValue(job, forKey: job.runKey)
            let fresh = old != nil || job.resultStamp >= since
            if job.phase == .running, let old,old.phase == .done {
                seen.remove(job.id + "/done/" + String(old.resultStamp))
                for mark in [25,50,75] {seen.remove("\(job.id)/\(mark)")}
            }
            if job.phase.result || job.phase == .waiting {
                let key = job.id + "/" + job.phase.rawValue + "/" + String(job.resultStamp)
                let first = seen.insert(key).inserted
                let changed=old?.phase != job.phase || (job.needsInput && old?.openedKey != job.openedKey)
                if first && fresh && changed { out.append(Notice(job: job, milegroupa:nil)) }
            } else if job.phase == .running, let pct = job.percent {
                var last: Int?
                for mark in [25,50,75] where pct >= mark {
                    if seen.insert("\(job.id)/\(mark)").inserted { last = mark }
                }
                if milegroupas, let mark = last, fresh, old != nil || job.start >= since {
                    out.append(Notice(job:job,milegroupa:mark))
                }
            }
        }
        return out
    }
}

extension Job {
    var code: String { "#" + id.filter { $0.isHexDigit }.suffix(4).uppercased() }
}


enum AIProgram:String,CaseIterable {
    case antigravity="com.google.antigravity"
    case dsh="com.deepseek.dsh"
    case orca="com.stablyai.orca"
    case codex="com.openai.codex"
    static func identify(_ id:String?) -> AIProgram? {
        if id=="com.antigravity.hans.wrapper.antigravity" {return .antigravity}
        return id.flatMap(Self.init(rawValue:))
    }
    var name:String {
        switch self {
        case .antigravity:return "Antigravity"
        case .dsh:return "DeepSeek Harness"
        case .orca:return "Orca"
        case .codex:return "Codex"
        }
    }
    var shortName:String {
        switch self {
        case .antigravity:return "反重力"
        case .dsh:return "DSH"
        case .codex,.orca:return name
        }
    }
}

enum ProgramName {
    static func normalize(_ raw:String, bundle:String?=nil) -> String {
        if let ai=AIProgram.identify(bundle) {return ai.name}
        switch bundle {
        case "com.apple.Terminal":return "终端"
        default:break
        }
        let name=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        switch name.lowercased() {
        case "codex":return "Codex"
        case "antigravity","反重力","antigravity 中文":return "Antigravity"
        case "dsh","deepseek harness":return "DeepSeek Harness"
        case "terminal","terminal.app":return "终端"
        default:return name.isEmpty ? "其他" : String(name.prefix(48))
        }
    }
}

enum TaskLookup {
    static func software(_ name:String,_ query:String)->Bool {
        let aliases=["Antigravity":"反重力","DeepSeek Harness":"DSH 深度求索","Codex":"OpenAI"]
        let text=name+" "+(aliases[name] ?? "")
        return query.isEmpty || text.localizedCaseInsensitiveContains(query)
    }
    static func matches(_ job:Job,_ query:String)->Bool {
        query.split(whereSeparator:{$0.isWhitespace}).allSatisfy { part in
            let term=String(part)
            return software(job.program,term) || job.listTitle.localizedCaseInsensitiveContains(term) || job.displayName.localizedCaseInsensitiveContains(term)
                || (job.phoneProject ?? "").localizedCaseInsensitiveContains(term)
        }
    }
}

struct ProgramGroup:Identifiable {
    let name:String
    let jobs:[Job]
    let state:String?
    let bundle:String?
    var id:String {name}
    var running:Int {jobs.filter{$0.inProgress}.count}
    var waiting:Int {jobs.filter{[Phase.waiting,.failed,.unknown].contains($0.phase)}.count}
    var done:Int {jobs.filter{$0.phase == .done}.count}
    var rank:Int {jobs.contains(where:\.needsInput) ? -1 : running>0 ? 0 : waiting>0 ? 1 : jobs.isEmpty ? 3 : 2}
    var counts:String {
        var parts=[String]()
        if running>0 {parts.append("\(running) 进行中")}
        if waiting>0 {parts.append("\(waiting) 待处理")}
        if done>0 {parts.append("\(done) "+(jobs.contains{$0.isConversation} ? "结束" : "完成"))}
        return parts.isEmpty ? (jobs.isEmpty ? "暂无任务" : "已停止") : parts.joined(separator:"  ·  ")
    }
    static func collect(jobs:[Job],watches:[Watch],states:[String:String],includeIdle:Bool,projectPrograms:Set<String>=[]) -> [ProgramGroup] {
        let grouped=Dictionary(grouping:jobs,by:\.program)
        var programs=[String:Watch]()
        for w in watches where w.enabled && w.kind == .program {programs[ProgramName.normalize(w.name,bundle:w.bundleID)]=w}
        var names=Set(grouped.keys)
        if includeIdle {names.formUnion(programs.keys);names.formUnion(projectPrograms)}
        return names.map {name in
            let w=programs[name]
            return ProgramGroup(name:name,jobs:grouped[name] ?? [],state:w.flatMap{states[$0.id]},bundle:w?.bundleID)
        }.sorted { a,b in
            if a.rank != b.rank {return a.rank < b.rank}
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
