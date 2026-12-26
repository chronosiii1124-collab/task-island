import Foundation

struct DetectionRules:Decodable {
    let transitionBusy:[String], busy:[String], ready:[String], approval:[String], apps:[String]
    static let shared:Self = {
        let url=Bundle.main.url(forResource:"detection",withExtension:"json") ??
            URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Shared/detection.json")
        if let data=try? Data(contentsOf:url),let rules=try? JSONDecoder().decode(Self.self,from:data) {return rules}
        return Self(transitionBusy:[],busy:[],ready:[],approval:[],apps:[])
    }()
    static func normalized(_ label:String)->String {
        label.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of:"\\s*[(（](?:esc|escape|enter|return|⌘↵)[)）]$",with:"",options:.regularExpression)
    }
    func matches(_ label:String,custom:String?,values:[String])->Bool {
        let text=Self.normalized(label)
        return !text.isEmpty && (values.contains(text) || custom.map{Self.normalized($0)}==text)
    }
}

extension Watch {
    var supplementsControls:Bool {kind == .program && fallbackControls == true && !usesControls && AIProgram.identify(bundleID) != nil}
    var usesControls:Bool {
        // 2.4.1 通用来源总是写 customScan=true，未设置原生来源的补检选项。
        if bundleID==AIProgram.orca.rawValue && fallbackControls==nil {return false}
        return kind == .program && scanNative == true && (AIProgram.identify(bundleID)==nil || customScan==true)
    }
}

// 只在同一窗口连续观察到“生成中 → 可发送”时才报告本轮结束。
struct ControlSnapshot {
    var window:String
    var buttons=Set<String>()
    var bars=[ProgressItem]()
    var museTyping=false
    var museComposerReady=false

    var museChatName:String?
    // 仅取组合按钮上的本地会话简称。它会在生成期间改名，不用来判断是否是同一轮。
    mutating func recordMuseButton(_ attributes:[String]) {
        if let running=MuseSignals.composerRunning(attributes) {
            if running {museTyping=true} else {museComposerReady=true}
            if let name=MuseSignals.chatName(attributes) {museChatName=name}
            return
        }
        for value in attributes where value.count<=240 {buttons.insert(value)}
    }
    func classify(_ watch:Watch,scan:inout ProgressScan) {
        if watch.bundleID==MuseSignals.bundle && MuseSignals.classify(self,scan:&scan) {return}
        let rules=DetectionRules.shared
        let busy=buttons.contains{rules.matches($0,custom:watch.busyButton,values:rules.busy)}
        let ready=buttons.contains{rules.matches($0,custom:watch.readyButton,values:rules.ready)}
        let key="generation/"+window
        if buttons.contains(where:{rules.matches($0,custom:nil,values:rules.approval)}) {
            scan.approval.insert(key)
            return
        }
        if busy {
            let single=bars.count==1 ? bars.first : nil
            scan.items.append(ProgressItem(key:key,title:single?.title,percent:single?.percent,turn:true))
            if single != nil {return}
        } else if buttons.contains(where:{rules.matches($0,custom:nil,values:rules.transitionBusy)}) && bars.isEmpty {
            if !ready {scan.possibleTurns.insert(key)}
            else {scan.ambiguous.insert(key)}
        } else if ready {
            scan.ready.insert(key)
        }
        scan.items+=bars
    }
}


// 只根据实际观察到的同一轮任务给出结论。自检不创建任务、不触发通知。
struct AppProbe:Equatable {
    let since:Double
    private var matched:String?
    private(set) var sawRunning=false
    private(set) var sawApproval=false
    private(set) var percent:Int?
    private(set) var outcome:Phase?
    private(set) var entry=""
    private(set) var route=""
    private(set) var lost=false
    private var lastSeen:Double
    init(since:Double) {self.since=since;lastSeen=since}

    func sampling(_ now:Double)->Bool { outcome==nil && now-since<60 }
    mutating func observe(_ rows:[Job],program:String,now:Double) {
        guard outcome==nil else {return}
        let relevant=rows.filter { j in
            j.program==program && (j.turnApp != nil || j.nativePID != nil ||
                j.id.hasPrefix("hub-") || j.source=="Skill") && j.source != "已手动确认"
        }
        var item=matched.flatMap{id in relevant.first{$0.id==id}}
        if matched==nil {
            // 首选新一轮，其次跟进已运行的同一任务。旧结束记录和示例任务不能通过自检。
            guard sampling(now) else {return}
            item=relevant.filter{$0.start>=since || $0.phase == .running || $0.phase == .waiting && $0.updated>=since-4}
                .filter{$0.phase.active || ($0.phase.result && $0.start>=since)}
                .max{$0.start<$1.start}
        }
        if item==nil, matched != nil, now-lastSeen>5 {
            lost=true
            // 权威来源接管界面识别后，重新采样，不拼接两条不同任务的开始和结束。
            if entry=="界面",relevant.contains(where:{$0.nativePID==nil && $0.start>=since && $0.phase.active}) {
                self=AppProbe(since:since)
                item=relevant.filter{$0.nativePID==nil && $0.start>=since && $0.phase.active}.max{$0.start<$1.start}
            }
        }
        guard let job=item else {return}
        matched=job.id;lastSeen=now;lost=false
        entry=job.source=="Skill" ? "Skill" : job.nativePID != nil ? "界面" : job.turnApp != nil ? "会话" : "项目"
        if job.origin != nil {route="有对话链接"}
        else if job.turnApp != nil || job.program=="Muse" {route="侧栏定位待验证"}
        else {route=job.nativePID != nil || job.source=="Skill" ? "仅可切回软件" : "本地详情"}
        if job.phase == .running {sawRunning=true}
        if job.phase == .waiting && (job.source=="等待确认" || job.turnApp != nil || job.source=="Skill") {sawApproval=true}
        if let p=job.percent {percent=p}
        if job.phase.result {outcome=job.phase}
    }
    func summary(at now:Double)->String {
        if lost {return "任务信号中断 · 未确认结束，请检查窗口或工作区"}
        if matched==nil {
            if sampling(now) {return "请在软件里发一句话 · 快速检测还剩 \(min(60,max(1,Int(ceil(60-(now-since)))))) 秒"}
            return "未检测到新任务 · 核对工作区、权限或校准按钮"
        }
        var parts=[entry]
        if sawRunning {parts.append("已识别运行")}
        if let percent {parts.append(outcome == nil ? "进度 \(percent)%" : "可读百分比")}
        else if sawRunning {parts.append("仅计时")}
        if sawApproval {parts.append("识别到确认请求")}
        if let result=outcome {
            parts.append(result == .done ? (sawRunning ? "已识别结束" : "仅捕捉到结束") : "已识别"+result.text)
        } else {parts.append("结束待验证")}
        parts.append(route)
        return parts.joined(separator:" · ")
    }
}


// Muse 16.x 在窗口中提供独立的任务操作和带状态的可访问性标签。
// 只解析已知模式。静态聊天文字、文本框、联系人与输入的内容不参与检测。
enum MuseSignals {
    static let bundle="com.meta.endo"
    static let states:[String:Phase]=[
        "正在工作":.running,"进行中":.running,"正在运行":.running,"已排队":.running,
        "working":.running,"in progress":.running,"running":.running,"queued":.running,
        "等你处理":.waiting,"等你完成":.waiting,"正在等待批准":.waiting,"需要批准":.waiting,
        "waiting for approval":.waiting,"waiting for you":.waiting,"needs approval":.waiting,
        "已完成":.done,"completed":.done,"失败":.failed,"failed":.failed,
        "已停止":.stopped,"stopped":.stopped
    ]
    static func isTyping(_ label:String)->Bool {
        ["assistant 正在输入","助手正在输入","muse 正在输入","assistant is typing","muse is typing"]
            .contains(label.trimmingCharacters(in:.whitespacesAndNewlines).lowercased())
    }
    static func refinedTitle(_ previous:String,_ current:String)->Bool {
        guard previous != current,previous.count<24,current.count<24,current.count>=8,
              previous.hasPrefix("只"),!current.hasPrefix("#") else {return false}
        return String(previous.dropFirst()).trimmingCharacters(in:.whitespaces)==current
    }
    static func chatName(_ attributes:[String])->String? {
        for raw in attributes {
            guard let line=raw.split(whereSeparator:{$0.isNewline}).first else {continue}
            let text=line.trimmingCharacters(in:.whitespaces)
            guard let end=[" 附加文件"," attach files"," attach file"].compactMap({
                text.range(of:$0,options:[.backwards,.caseInsensitive])?.lowerBound
            }).max() else {continue}
            let part=String(text[..<end]).trimmingCharacters(in:.whitespaces)
            if ["消息","message"].contains(part.lowercased()) {return "主聊天"}
            for prefix in ["message in ","发消息给 ","发消息给","消息 "] where part.lowercased().hasPrefix(prefix) {
                let name=String(part.dropFirst(prefix.count)).trimmingCharacters(in:.whitespaces)
                guard !name.hasPrefix("#"),name.lowercased() != "muse" else {return nil}
                return Job.brief(name)
            }
        }
        return nil
    }
    static func composerRunning(_ attributes:[String])->Bool? {
        var composer=false,stop=false
        for label in attributes {
            let lines=label.split(whereSeparator:{$0.isNewline})
            guard let first=lines.first else {continue}
            let head=first.trimmingCharacters(in:.whitespaces).lowercased()
            let input=head.hasPrefix("message in ") || head.hasPrefix("message ") ||
                head.hasPrefix("消息 ") || head.hasPrefix("发消息给")
            if input && (head.contains(" 附加文件") || head.contains(" attach files") || head.contains(" attach file")) {
                composer=true
            }
            if lines.contains(where:{ ["停止","stop","停止生成","stop generating"].contains(DetectionRules.normalized(String($0))) }) {
                stop=true
            }
        }
        return composer ? stop : nil
    }
    static func tagged(_ raw:String)->(String,Phase)? {
        let value=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard value.count<=240,!value.contains("\n") else {return nil}
        for prefix in ["停止任务：","停止任务:","stop task:"] where value.lowercased().hasPrefix(prefix) {
            let title=String(value.dropFirst(prefix.count)).trimmingCharacters(in:.whitespaces)
            return title.isEmpty ? nil : (title,.running)
        }
        let compact=value.trimmingCharacters(in:CharacterSet(charactersIn:"。. "))
        for delimiter in ["。",". "," · "] {
            if let pos=compact.range(of:delimiter,options:.backwards),
               let phase=states[String(compact[pos.upperBound...]).lowercased()] {
                let title=String(compact[..<pos.lowerBound]).trimmingCharacters(in:.whitespaces)
                if !title.isEmpty {return (title,phase)}
            }
        }
        return nil
    }
    static func classify(_ view:ControlSnapshot,scan:inout ProgressScan)->Bool {
        var records=[String:Phase]()
        var busy=view.museTyping,ready=view.museComposerReady,permission=false
        for raw in view.buttons.sorted() {
            let text=DetectionRules.normalized(raw)
            if isTyping(raw) {
                busy=true
            } else if let (title,phase)=tagged(raw) {
                if records[title] == .waiting {continue}
                if records[title] == .running && phase.result {continue}
                records[title]=phase
            } else if ["停止任务","stop task","正在工作","working","等待智能体","waiting for agents"].contains(text)
                        || text.hasSuffix("正在工作") || text.hasSuffix(" is working") {
                busy=true
            } else if ["需要批准","正在等待批准","needs approval","waiting for approval","等你处理","waiting for you"].contains(text)
                        || DetectionRules.shared.approval.contains(text) {
                permission=true
            } else if text.hasPrefix("发消息给") || text.hasPrefix("send message to ") {
                ready=true
            }
        }
        for title in records.keys.sorted() {
            guard let phase=records[title] else {continue}
            // 不把标签、路径或原始任务编号写入本地事件编号。
            let key="muse/"+view.window+"/"+String(title.hashValue)
            if phase.result {scan.outcomes[key]=phase;continue}
            scan.items.append(ProgressItem(key:key,title:Job.brief(title) ?? "Muse 任务",percent:nil,turn:true,window:view.window))
            if phase == .waiting {scan.approval.insert(key)}
        }
        if records.values.contains(where:{$0.active}) {return true}
        let key="generation/"+view.window
        if let name=view.museChatName {scan.chatNames[key]=name}
        if permission || busy {
            scan.items.append(ProgressItem(key:key,title:"Muse 对话",percent:nil,turn:true,window:view.window))
            if permission {scan.approval.insert(key)}
            return true
        }
        if ready {scan.ready.insert(key)}
        return false
    }
}
