import SwiftUI
import ApplicationServices

enum PhoneDevice:String,CaseIterable {
    case huawei="华为",android="其他安卓",ios="iPhone"
}

final class Store:ObservableObject {
    let usage:UsageController
    var usageNotice:UsageNotice? {usage.enabled && islandAnnouncement==nil && transient==nil && decisions.isEmpty ? usage.toast:nil}
    var compactWidth:CGFloat {StripGeometry.compact.width + (usage.quota==nil ? 0:54)}

    // 保留来源快照用于检测状态变化。所有列表和计数共用 visibleJobs。
    @Published var jobs:[Job]=[] {
        didSet {reconcileCompletions()}
    }
    @Published private(set) var preferencesIssue=false
    @Published private(set) var health=[String:CodexHealth]()
    private var lastIssue=[String:(Double,CodexHealth)]()
    var emptyText:String {
        for name in ["Orca","Codex"] where health[name]?.indexFailed==true {
            return name+" 索引重试中"
        }
        return health.values.first(where:{$0.issue})?.emptyText ?? "暂无任务"
    }
    func diagnosticSummary()->String {
        let version=Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "测试"
        var lines=["任务岛 Mac "+version,"辅助功能 "+(accessOK ? "可用":"不可用"),
                   "来源偏好 "+(preferencesIssue ? "读写异常":"未发现错误")]
        for app in AIProgram.allCases {
            let enabled=sources(for:app).contains{$0.enabled}
            let rows=jobs.filter{$0.program==app.name}
            let count=rows.filter{$0.inProgress}.count
            let result=rows.filter{$0.phase.result}.count
            let probe=probes[app.name]
            let state=probe?.outcome?.text ?? (probe == nil ? "未启动":(probe?.sampling(now)==true ? "采样中":"未确认结束"))
            lines.append(app.name+" · 直接启用 "+(enabled ? "是":"否")+" · 运行 "+String(count)+" · 结束 "+String(result))
            lines.append("自检 "+state+" · 见到运行 "+(probe?.sawRunning == true ? "是":"否")+" · 信号中断 "+(probe?.lost == true ? "是":"否"))
        }
        for name in ["Codex","Orca"] {
            if let h=health[name] {lines.append(name+" · "+h.report)}
            if let (at,h)=lastIssue[name],now-at<86400 {
                lines.append(name+" 本次启动最近异常 · "+String(max(0,Int(now-at)))+" 秒前 · "+h.report)
            }
        }
        return lines.joined(separator:"\n")
    }
    @Published var watches:[Watch] {
        didSet {
            if let old=readStorage.data(forKey:"watches"),(try? JSONDecoder().decode([Watch].self,from:old))==nil {
                preferencesIssue=true
                return
            }
            guard let data=try? JSONEncoder().encode(watches) else {preferencesIssue=true;return}
            readStorage.set(data,forKey:"watches")
            preferencesIssue=readStorage.data(forKey:"watches") != data
        }
    }
    @Published var tab=0
    @Published var transient:Notice?
    private var noticeQueue=[Notice]()
    private var noticeUntil=0.0
    func previewSound() {
        soundError=playChime() ? "" : "提示音未能播放，请检查音频输出。"
    }
    func previewQuestionSound() {
        soundError=playQuestionChime() ? "" : "待确认提示音未能播放，请检查音频输出。"
    }
    private func liveNotice(_ notice:Notice)->Notice? {
        guard let job=jobs.first(where:{$0.runKey==notice.job.runKey && $0.phase==notice.job.phase}),
              job.openedKey==notice.job.openedKey,
              viewed[job.openedKey]==nil,!hasViewed(job) else {return nil}
        return Notice(job:job,milegroupa:notice.milegroupa)
    }
    // 每一轮各占一段显示时间。到展示时再次排除已经看过或被新一轮取代的结果。
    func enqueueIsland(_ notices:[Notice],at clock:Double=ProcessInfo.processInfo.systemUptime) {
        for notice in notices {
            guard liveNotice(notice) != nil else {continue}
            if notice.milegroupa != nil {noticeQueue.removeAll{$0.job.runKey==notice.job.runKey && $0.milegroupa != nil}}
            if let current=transient,current.job.openedKey==notice.job.openedKey,
               current.job.phase==notice.job.phase,current.milegroupa==notice.milegroupa {continue}
            if !noticeQueue.contains(where:{$0.job.openedKey==notice.job.openedKey && $0.job.phase==notice.job.phase && $0.milegroupa==notice.milegroupa}) {
                noticeQueue.append(notice)
            }
        }
        if noticeQueue.contains(where:{$0.job.phase == .done || $0.job.needsInput}) {
            noticeQueue.removeAll{$0.job.phase != .done && !$0.job.needsInput}
            if transient?.job.phase != .done && transient?.job.needsInput != true {transient=nil}
        }
        advanceIsland(at:clock)
    }
    func advanceIsland(at clock:Double) {
        let previous=transient
        if let current=transient {
            if clock>=noticeUntil {transient=nil}
            else if let live=liveNotice(current) {
                if live != current {transient=live;redraw?()}
                return
            } else {transient=nil}
        }
        while !noticeQueue.isEmpty {
            guard let next=liveNotice(noticeQueue.removeFirst()) else {continue}
            transient=next
            noticeUntil=clock+(next.job.phase == .done ? 7 : next.job.needsInput ? 6 : 2)
            if soundEnabled && next.job.phase == .done {previewSound()}
            if soundEnabled && next.job.needsInput {previewQuestionSound()}
            break
        }
        if transient != previous {redraw?()}
    }
    // 沿用之前的标记，让已查看的结果在升级后仍保持隐藏。
    let systemDelivery:SystemDelivery
    let iPhoneDelivery:SystemDelivery
    private let readStorage:UserDefaults
    private static let readKey="islandViewedCompletions.v1"
    @Published private var viewed:[String:Double]
    @Published var jumpFailure:String?
    @Published var navigationHint:String?
    func hasViewed(_ job:Job)->Bool {
        if job.phase == .running {return false}
        if viewed[job.openedKey] != nil {return true}
        return job.phase.result && viewed[Self.readID(job)]==job.resultStamp
    }
    private static func readID(_ job:Job)->String {
        job.phase == .done ? job.id : job.phase.rawValue+"/"+job.id
    }
    @discardableResult func clearFinished(_ program:String)->Int {
        let matches=visibleJobs.filter{$0.program==program && $0.phase.result}
        guard !matches.isEmpty else {return 0}
        var next=viewed
        for item in matches {
            next["finished/"+item.runKey]=now
            next[item.openedKey]=now
        }
        if let item=transient?.job,item.program==program && item.phase.result {transient=nil}
        saveViewed(next)
        if selected?.program==program,selected?.phase.result==true {leaveViewedDetail()}
        if !programFilter.isEmpty && chosenProgram.isEmpty {programFilter=""}
        if filter != 0 && filtered.isEmpty {filter=0}
        redraw?()
        publish()
        return matches.count
    }
    var visibleJobs:[Job] {jobs.filter{$0.keepAfterRead || !hasViewed($0)}}
    private func reconcileCompletions() {
        if let note=transient,!jobs.contains(where:{$0.runKey==note.job.runKey && $0.phase==note.job.phase}) {transient=nil}
        // 在筛选、计数及通知之前处理。只收起同会话下一轮开始前已结束的旧结果。
        rememberOpened(Job.supersededResults(in:jobs) + jobs.filter{$0.readAtSource==true && $0.phase.result})
        guard !viewed.isEmpty else {return}
        var next=viewed.filter{$0.value>=now-86400}
        // 旧版按结果时间保存的标记，在用户重新开始一轮时失效。
        for job in jobs where job.phase == .running {
            if job.turnApp == nil && next.removeValue(forKey:"finished/"+job.runKey) != nil {
                next[job.openedKey]=nil
                next[job.receiptKey]=nil
            }
            next[job.id]=nil;next["failed/"+job.id]=nil;next["stopped/"+job.id]=nil
        }
        if next != viewed {saveViewed(next)}
    }
    private func saveViewed(_ next:[String:Double]) {
        viewed=next
        readStorage.set(next,forKey:Self.readKey)
    }
    // 窄条只播报新结果一次，手动展开仍能找到未读结果。
    var compactCompletion:Job? {
        guard let notice=transient,notice.job.phase == .done else {return nil}
        return completed.first{$0.runKey==notice.job.runKey}
    }
    @discardableResult private func rememberOpened(_ rows:[Job])->Bool {
        // Viewing work in progress must not acknowledge a future result.
        let unread=rows.filter{$0.phase != .running && viewed[$0.openedKey]==nil}
        guard !unread.isEmpty else {return false}
        var next=viewed
        for current in unread {
            next[current.openedKey]=now
            if current.phase.result {next["finished/"+current.runKey]=now}
            if transient?.job.runKey==current.runKey {transient=nil}
            noticeQueue.removeAll{$0.job.runKey==current.runKey}
        }
        saveViewed(next)
        return true
    }
    func markViewed(_ job:Job) {
        guard let current=jobs.first(where:{$0.runKey==job.runKey}),
              current.phase==job.phase,current.openedKey==job.openedKey,
              !job.phase.result || (job.phase == current.phase && job.resultStamp==current.resultStamp),
              rememberOpened([current]) else {return}
        refreshAfterViewing()
    }
    // 只取消这一轮的提醒。用户点下按钮后，任务可能已继续运行或切换到新一轮。
    func dismissPending(_ job:Job) {
        guard job.canDismissPending,
              let row=jobs.first(where:{$0.runKey==job.runKey}),
              row.phase==job.phase,row.updated==job.updated else {return}
        markViewed(row)
        if selected?.runKey==row.runKey {leaveViewedDetail()}
    }
    private func refreshAfterViewing() {
        if !programFilter.isEmpty && chosenProgram.isEmpty {programFilter=""}
        if filter != 0 && filtered.isEmpty {filter=0}
        redraw?()
        publish()
    }
    func noticesForCurrentJobs()->[Notice] {
        var next=viewed
        let events=changes.poll(jobs,milegroupas:steps).filter{note in
            let row=note.job
            guard !hasViewed(row),next[row.openedKey]==nil else {return false}
            guard row.phase.result || row.needsInput else {return true}
            guard next[row.receiptKey]==nil else {return false}
            next[row.receiptKey]=now
            return true
        }
        if next != viewed {saveViewed(next)}
        return events
    }
    // A restart can land inside an unanswered prompt. Only recover recent, unseen
    // prompts locally. Never replay a phone message or an old completion.
    func recoverIslandQuestions()->[Notice] {
        var recovered=[Notice]()
        var next=viewed
        for row in decisions where row.questionAt != nil && next[row.receiptKey]==nil {
            guard (0...600).contains(now-row.inputStamp) else {continue}
            next[row.receiptKey]=now
            recovered.append(Notice(job:row,milegroupa:nil))
        }
        if !recovered.isEmpty {saveViewed(next)}
        return recovered
    }
    func leaveViewedDetail() {
        guard tab==3,let job=selected,hasViewed(job) else {return}
        tab=0;selected=nil;jumpFailure=nil
    }
    @Published var peek:PeekMode = .closed
    var islandAnnouncement:Job? {
        guard let note=transient,note.job.phase == .done || note.job.needsInput else {return nil}
        return liveNotice(note)?.job
    }
    func tapIsland() {
        // 点窄条始终切换列表。正在播报的任务回到所属分组，不标成已读。
        if islandAnnouncement != nil {transient=nil}
        peek.tap()
        redraw?()
    }
    func openFromIsland(_ item:Job) {
        // 短时间内同一会话可能已开始下一轮，不能拿旧行打开或标记新一轮。
        guard let current=visibleJobs.first(where:{$0.runKey==item.runKey && $0.openedKey==item.openedKey}) else {return}
        if transient?.job.runKey==current.runKey {transient=nil}
        peek = .closed
        redraw?()
        jump?(current,.island)
    }
    @Published var peekOpening=PopupOpening()
    @Published private(set) var peekFolded=Set<String>()
    func togglePeekGroup(_ name:String) {
        if !peekFolded.insert(name).inserted {peekFolded.remove(name)}
        redraw?()
    }
    var peekPlan:PeekPlan {
        // 已读项目只留下软件名，不把完成记录或计数带回小条。
        let projects=Set(watches.filter{$0.enabled && $0.kind == .project}.map(\.name))
        let known=Set(jobs.filter{$0.id.hasPrefix("hub-") && projects.contains($0.title)}.map(\.program))
        let groups=ProgramGroup.collect(jobs:visibleJobs,watches:watches,states:programStates,
                                        includeIdle:true,projectPrograms:known)
        return PeekPlan(groups:groups,folded:peekFolded)
    }
    static let transparencyOptions=[25,40,55]
    @Published var transparency:Int {
        didSet {readStorage.set(transparency,forKey:"panelTransparency")}
    }
    var panelOpacity:Double {1-Double(transparency)/100}
    var expanded:Bool {peek != .closed}
    @Published var selected:Job?
    @Published var pages:[String:String] {
        didSet {readStorage.set(pages,forKey:"taskPages")}
    }
    enum JumpEntry {case island, settings}
    var jump:((Job,JumpEntry)->Void)?
    @Published var index=0
    var focus:Job? {let list=active;return list.isEmpty ? nil : list[index%list.count]}
    @Published var filter=0
    @Published var folded=Set<String>()
    @Published var programFilter=""
    @Published var programStates=[String:String]()
    @Published private(set) var probes=[String:AppProbe]()
    @Published var addMode=0
    func check(_ name:String,at time:Double=Date().timeIntervalSince1970) {
        probes[name]=AppProbe(since:time)
        if timer != nil {changed()}
    }
    func useDirectory(_ url:URL?,for app:AIProgram) {
        guard app != .codex else {return}
        let path=url?.resolvingSymlinksInPath().standardizedFileURL.path
        for i in watches.indices where watches[i].kind == .program && AIProgram.identify(watches[i].bundleID)==app {
            watches[i].workFolder=path
        }
        turns=LocalTurns(workspace:workspace,allProjects:allProjects)
        check(app.name)
    }
    func endCheck(_ name:String) {probes.removeValue(forKey:name)}
    func updateChecks(_ rows:[Job],time:Double) {
        guard !probes.isEmpty else {return}
        let names=Set(watches.filter{$0.enabled && $0.kind == .program}.map{ProgramName.normalize($0.name,bundle:$0.bundleID)})
        var next=probes.filter{names.contains($0.key) || ($0.key=="Codex" && sources(for:.codex).isEmpty && watches.contains{$0.kind == .project && $0.enabled})}
        for name in Array(next.keys) {next[name]?.observe(rows,program:name,now:time)}
        if next != probes {probes=next}
    }
    @Published var presetProgram=""
    private var tracker=ProgramTracker()
    private var turns:LocalTurns
    @Published private(set) var allProjects:Bool
    func setAllProjects(_ enabled:Bool) {
        guard enabled != allProjects else {return}
        // Keep collaboration, scripts, Muse and phone settings independent.
        for i in watches.indices where watches[i].kind == .program && AIProgram.identify(watches[i].bundleID) != nil {
            watches[i].enabled=false
            watches[i].workFolder=nil
        }
        allProjects=enabled
        readStorage.set(enabled,forKey:"allLocalProjects")
        turns=LocalTurns(workspace:workspace,allProjects:enabled)
        for app in AIProgram.allCases {probes.removeValue(forKey:app.name)}
        if timer != nil {changed()}
    }
    @Published private(set) var workspace=Locations.workspace
    var programs:[ProgramGroup] {
        ProgramGroup.collect(jobs:visibleJobs,watches:watches,states:programStates,includeIdle:true)
    }
    var chosenProgram:String { programs.contains{$0.name==programFilter} ? programFilter : "" }
    var scoped:[Job] {
        let program=chosenProgram
        return program.isEmpty ? visibleJobs : visibleJobs.filter{$0.program==program}
    }
    var programGroups:[ProgramGroup] {
        let chosen=chosenProgram
        return ProgramGroup.collect(jobs:filtered,watches:watches,states:programStates,includeIdle:filter==0)
            .filter{chosen.isEmpty || $0.name==chosen}
    }
    func selectSoftware(_ name:String) {
        programFilter=name
        filter=0
        folded.remove(name)
    }
    func createInProgram(_ name:String) {
        presetProgram=name
        addMode=2
        tab=1
    }
    func openAdd() {
        presetProgram=""
        addMode=1
        tab=1
    }
    func sources(for app:AIProgram)->[Watch] {
        watches.filter{$0.kind == .program && AIProgram.identify($0.bundleID)==app}
    }
    func changeWorkspace(_ folder:URL) {
        let url=folder.resolvingSymlinksInPath().standardizedFileURL
        guard url.path != workspace.path else {return}
        for i in watches.indices where watches[i].kind == .project {watches[i].enabled=false}
        probes.removeAll()
        workspace=url
        readStorage.set(url.path,forKey:"workspaceFolder")
        turns=LocalTurns(workspace:url,allProjects:allProjects)
        changed()
    }
    func addApplication(_ url:URL)->Bool {
        guard let bundle=Bundle(url:url),let id=bundle.bundleIdentifier,id != Bundle.main.bundleIdentifier else {return false}
        if let app=AIProgram.identify(id) {setFollow(app,enabled:true);return true}
        let label=ProgramName.normalize((bundle.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String) ?? url.deletingPathExtension().lastPathComponent,bundle:id)
        if let i=watches.firstIndex(where:{$0.kind == .program && $0.bundleID==id}) {
            watches[i].enabled=true;watches[i].scanNative=true
        } else {
            watches.append(Watch(kind:.program,name:label,bundleID:id,scanNative:true,customScan:true))
        }
        folded.remove(label);peekFolded.remove(label)
        check(label)
        return true
    }
    func setFollow(_ app:AIProgram,enabled:Bool) {
        let ids=Set(sources(for:app).map(\.id))
        if ids.isEmpty {
            watches.append(Watch(kind:.program,name:app.name,enabled:enabled,bundleID:app.rawValue,scanNative:false,customScan:false,fallbackControls:app != .orca))
        } else {
            for index in watches.indices where ids.contains(watches[index].id) {
                watches[index].enabled=enabled
            }
        }
        if enabled {folded.remove(app.name);peekFolded.remove(app.name);check(app.name)}
        if !enabled {changed()}
    }
    @Published var now=Date().timeIntervalSince1970
    @Published var error=""
    @Published var soundError=""
    @Published var phoneMessage=""
    @Published var phoneMode:Int {
        didSet {readStorage.set(phoneMode,forKey:"phoneMode")}
    }
    @Published var phoneDevice:PhoneDevice {
        didSet {readStorage.set(phoneDevice.rawValue,forKey:"phoneDevice")}
    }
    @Published private(set) var testingPhone=false
    @Published private(set) var acceptedPhoneTest:UUID?
    private var testVersion=0
    @Published var localURL:String?
    @Published var localMessage=""
    @Published var asking=false
    @Published var accessOK=AXIsProcessTrusted()
    @Published var topic:String
    @Published var scripts:Bool { didSet { save("scripts",scripts) } }
    @Published var access:Bool { didSet { save("access",access) } }
    @Published var showPet:Bool { didSet { save("showPet",showPet);updatePet?() } }
    @Published var push:Bool {
        didSet {
            readStorage.set(push,forKey:"push")
            testVersion+=1
            testingPhone=false
            acceptedPhoneTest=nil
            phoneMessage=""
        }
    }
    @Published var steps:Bool { didSet { save("steps",steps) } }
    @Published var soundEnabled:Bool { didSet {readStorage.set(soundEnabled,forKey:"islandSoundEnabled")} }
    @Published var shareNames=false { didSet { publish() } }
    var updatePet:(()->Void)?
    var redraw:(()->Void)?
    var playChime:()->Bool = IslandChime.play
    var playQuestionChime:()->Bool = IslandChime.playQuestion
    private var changes=Changes(now:Date().timeIntervalSince1970)
    private let board=LocalBoard()
    private var busy=false
    private var generation=0
    private var boardID=0
    private var lastPercents=[String:Int]()
    private var missing=[String:Int]()
    private var timer:Timer?
    private var pending=false
    private var dshChanges:SessionChanges?
    private var codexChanges=[URL:SessionChanges]()
    private func followIdleCodex(_ urls:[URL]) {
        guard timer != nil else {return}
        let wanted=Set(urls.prefix(8))
        codexChanges=codexChanges.filter{wanted.contains($0.key) && $0.value.valid}
        for url in wanted where codexChanges[url]==nil {
            codexChanges[url]=SessionChanges(log:url){[weak self] in self?.refresh()}
        }
    }
    private func trackSessionChanges(_ list:[Watch]) {
        guard timer != nil,list.contains(where:{$0.enabled && $0.kind == .program &&
              AIProgram.identify($0.bundleID) == .dsh && !$0.usesControls}) else {dshChanges=nil;return}
        if dshChanges?.valid==true {return}
        let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".dsh/storages/session_projcache/sessions")
        dshChanges=SessionChanges(folder:folder){[weak self] in self?.refresh()}
    }
    private var lastSourceFocus:Int?
    private var observedFocus=false
    private var previousFront:pid_t?
    private var previousChat:String?
    func observeSelection(_ selection:TaskSelection?) {
        let current=selection?.fingerprint
        defer {lastSourceFocus=current;observedFocus=true}
        guard observedFocus,let selection,current != lastSourceFocus,
              rememberOpened(selection.matches(jobs).filter{!$0.needsInput}) else {return}
        refreshAfterViewing()
    }

    init(readStorage:UserDefaults = .standard,delivery:SystemDelivery?=nil,iPhone:SystemDelivery?=nil) {
        usage=UsageController(defaults:readStorage)
        self.readStorage=readStorage
        if readStorage === UserDefaults.standard && readStorage.string(forKey:"workspaceFolder")==nil &&
            FileManager.default.fileExists(atPath:Locations.database.path) {
            readStorage.set(Locations.workspace.path,forKey:"workspaceFolder")
        }
        let fresh=readStorage.object(forKey:"workspaceFolder")==nil && readStorage.object(forKey:"watches")==nil
        let automatic=readStorage.object(forKey:"allLocalProjects")==nil ? fresh : readStorage.bool(forKey:"allLocalProjects")
        allProjects=automatic
        turns=LocalTurns(workspace:Locations.workspace,allProjects:automatic)
        if fresh {readStorage.set(automatic,forKey:"allLocalProjects")}
        systemDelivery=delivery ?? SystemDelivery(defaults:readStorage)
        iPhoneDelivery=iPhone ?? SystemDelivery(defaults:readStorage,channel:.bark)
        let level=readStorage.integer(forKey:"panelTransparency")
        transparency=Self.transparencyOptions.contains(level) ? level : 40
        let saved=readStorage.dictionary(forKey:Self.readKey) as? [String:Double] ?? [:]
        let cutoff=Date().timeIntervalSince1970-86400
        viewed=saved.filter{$0.value>=cutoff}
        let d=readStorage
        pages=d.dictionary(forKey:"taskPages") as? [String:String] ?? [:]
        watches=d.data(forKey:"watches").flatMap{try? JSONDecoder().decode([Watch].self,from:$0)} ??
            (FileManager.default.fileExists(atPath:Locations.database.path) && Locations.root.lastPathComponent=="任务桌宠" ? [Watch(kind:.project,name:"任务桌宠")] : [])
        if let data=d.data(forKey:"watches"),(try? JSONDecoder().decode([Watch].self,from:data))==nil {
            preferencesIssue=true
        }
        scripts=d.object(forKey:"scripts")==nil || d.bool(forKey:"scripts")
        showPet=d.object(forKey:"showPet")==nil || d.bool(forKey:"showPet")
        push=readStorage.bool(forKey:"push")
        phoneMode=readStorage.object(forKey:"phoneMode") as? Int ?? (d.bool(forKey:"wxEnabled") ? 2 : (readStorage.bool(forKey:"push") ? 0 : 3))
        phoneDevice=PhoneDevice(rawValue:readStorage.string(forKey:"phoneDevice") ?? "") ?? .huawei
        steps=d.bool(forKey:"steps")
        access=d.bool(forKey:"access")
        soundEnabled=readStorage.object(forKey:"islandSoundEnabled")==nil || readStorage.bool(forKey:"islandSoundEnabled")
        topic=readStorage.string(forKey:"topic") ?? "pet-"+String(randomKey().prefix(24))
        readStorage.set(topic,forKey:"topic")
        usage.canShowNotice={ [weak self] in
            guard let self else{return false}
            return self.showPet && self.transient==nil && self.decisions.isEmpty && self.islandAnnouncement==nil
        }
        usage.changed={ [weak self] in
            self?.objectWillChange.send()
            self?.redraw?()
        }
    }
    func save(_ key:String,_ value:Bool){readStorage.set(value,forKey:key)}
    var active:[Job]{jobs.filter{$0.inProgress}}
    var waiting:[Job]{visibleJobs.filter{[.failed,.waiting,.unknown].contains($0.phase)}}
    var decisions:[Job]{visibleJobs.filter{$0.needsInput && !hasViewed($0)}}
    var completed:[Job]{visibleJobs.filter{$0.phase == .done}}
    var filtered:[Job] {
        switch filter {
        case 1:return scoped.filter{$0.inProgress}
        case 2:return scoped.filter{[Phase.waiting,.failed,.unknown].contains($0.phase)}
        case 3:return scoped.filter{$0.phase == .done}
        default:return scoped
        }
    }

    func run(){
        usage.start()
        refresh()
        // 空闲时两秒扫描一次；自检短时间提速，避免错过很快恢复的生成按钮。
        var due=0.0
        let pulse=Timer(timeInterval:0.5,repeats:true){ [weak self] _ in
            guard let self else {return}
            let wall=Date().timeIntervalSince1970
            let clock=ProcessInfo.processInfo.systemUptime
            self.advanceIsland(at:clock)
            if clock>=due || self.probes.values.contains(where:{$0.sampling(wall)}) {
                due=clock+1.85
                self.refresh()
            }
        }
        pulse.tolerance=0.05
        timer=pulse
        RunLoop.main.add(pulse,forMode:.common)
        trackSessionChanges(watches)
    }
    func changed(){
        generation+=1
        refresh()
    }
    func refresh(){
        if busy { pending=true;return }
        busy=true
        let time=Date().timeIntervalSince1970
        let list=watches, cli=scripts, gen=generation
        trackSessionChanges(list)
        let trusted=AXIsProcessTrusted()
        if trusted != accessOK {
            accessOK=trusted
            for watch in list where watch.kind == .program && watch.enabled && watch.usesControls {
                probes[watch.name]=trusted ? AppProbe(since:time) : nil
            }
        }
        let ax=access && trusted
        var apps=[pid_t:Double](),bundles=[pid_t:String]()
        if list.contains(where:{$0.enabled && (($0.kind == .program && (AIProgram.identify($0.bundleID)==nil || $0.usesControls || $0.supplementsControls)) || ($0.kind == .app && $0.phase == .running))}) {
            for a in NSWorkspace.shared.runningApplications {
                apps[a.processIdentifier]=a.launchDate?.timeIntervalSince1970 ?? 0
                if let id=a.bundleIdentifier {bundles[a.processIdentifier]=id}
            }
        }
        let liveApps=apps,liveBundles=bundles,feed=turns
        let front:(pid_t,String)? = {
            guard trusted,let app=NSWorkspace.shared.frontmostApplication,let id=app.bundleIdentifier else {return nil}
            let ai=AIProgram.identify(id)
            // Orca 的已读只由准确的标签页回执决定，不能靠截短标题匹配。
            if ai == .orca {return nil}
            if let w=list.first(where:{$0.enabled && $0.kind == .program &&
                ($0.bundleID==id || (ai != nil && AIProgram.identify($0.bundleID)==ai))}) {
                return (app.processIdentifier,ProgramName.normalize(w.name,bundle:w.bundleID))
            }
            if ai == .codex, list.contains(where:{$0.enabled && $0.kind == .project}),
               !list.contains(where:{$0.kind == .program && AIProgram.identify($0.bundleID) == .codex}) {
                return (app.processIdentifier,AIProgram.codex.name)
            }
            return nil
        }()
        DispatchQueue.global(qos:.utility).async {
            let sample=Scanner(turns:feed).scan(list,scripts:cli,access:trusted,now:time,running:liveApps,bundles:liveBundles,legacyAccess:ax)
            let selected=front.flatMap{TaskSelection.read(pid:$0.0,program:$0.1)}
            let chat=front.flatMap{ $0.1=="Muse" ? TaskSelection.composer(pid:$0.0,observations:sample.observations) : nil }
            DispatchQueue.main.async {
                if self.generation==gen {
                    let sameFront=NSWorkspace.shared.frontmostApplication?.processIdentifier==front?.0
                    let pid=sameFront ? front?.0 : nil
                    // 输入栏从生成中变回空闲不是点击。仅在回到 Muse 或切换旁聊时使用空闲控件。
                    let renamed=self.previousChat.flatMap{old in chat?.label.map{MuseSignals.refinedTitle(old,$0)}} ?? false
                    let changedChat=self.previousFront != pid || (!renamed && self.previousChat != nil && self.previousChat != chat?.label)
                    if self.previousFront != pid {self.previousChat=nil}
                    self.previousFront=pid
                    if sameFront,let chat {self.previousChat=chat.label}
                    // Muse 的输入栏比「发送」等按钮的焦点更能标识当前旁聊。
                    let focus = changedChat && chat != nil ? chat : selected
                    self.receive(sample,time:time,ax:ax,selection:sameFront ? focus : nil)
                }
                self.busy=false
                if self.pending {self.pending=false;self.refresh()}
            }
        }
    }
    private func receive(_ sample:Sample,time:Double,ax:Bool,selection:TaskSelection?) {
        now=time
        followIdleCodex(sample.idleCodexLogs)
        error=sample.unavailable ? "协作记录暂时不可读，请检查工作区。" : ""
        var rows=sample.jobs
        for index in rows.indices {
            let id=rows[index].id
            guard let i=watches.firstIndex(where:{$0.id==id}),watches[i].phase == .running else { continue }
            let watch=watches[i]
            if watch.kind == .demo && rows[index].phase == .done {
                watches[i].phase = .done
                watches[i].end=rows[index].updated
            }
            guard watch.kind == .app else {continue}
            if let pct=rows[index].percent {lastPercents[id]=pct;missing[id]=0}
            else if ax && lastPercents[id] != nil { missing[id,default:0]+=1 }
            else { lastPercents[id]=nil;missing[id]=nil }
            if sample.lost.contains(id) || sample.reached.contains(id) || (missing[id] ?? 0)>=3 {
                rows[index].phase = .waiting
                watches[i].phase = .waiting
                watches[i].end=time
                watches[i].percent=rows[index].percent ?? lastPercents[id]
                if !sample.lost.contains(id) && !sample.reached.contains(id) { rows[index].source=(watch.app ?? "应用")+" · 进度条消失" }
            }
        }
        rows += tracker.update(sample.observations,now:time)
        let states=tracker.states.merging(sample.aiStates){_,ai in ai}
        let stats=["Codex":sample.health,"Orca":sample.orcaHealth].compactMapValues{$0}
        for (name,h) in stats where h.issue {lastIssue[name]=(time,h)}
        if stats != health {health=stats}
        if programStates != states {programStates=states}
        updateChecks(rows,time:time)
        jobs=sortedJobs(rows)
        if timer != nil {usage.jobsChanged(jobs)}
        observeSelection(selection)
        if !programFilter.isEmpty && chosenProgram.isEmpty {programFilter=""}
        if active.count>1 && !expanded {index=Int(time/6) % active.count}
        if active.count<=1 && index != 0 {index=0}
        let notices=noticesForCurrentJobs()
        enqueueIsland(notices+recoverIslandQuestions())
        deliverToPhones(notices)
        redraw?()
        publish()
    }
    func deliverToPhones(_ notices:[Notice]) {
        for note in notices {
            if push { send(note) }
            systemDelivery.notify(note)
            iPhoneDelivery.notify(note)
        }
    }
    func demo(){
        guard !watches.contains(where:{$0.kind == .demo && $0.phase == .running}) else {tab=0;selectSoftware("");folded.remove("体验");return}
        watches.removeAll{$0.kind == .demo}
        add(Watch(kind:.demo,name:"30 秒体验任务"))
    }
    func add(_ watch:Watch) {
        if watch.kind == .project, let i=watches.firstIndex(where:{$0.kind == .project && $0.name==watch.name}) {
            watches[i].enabled=true
        } else {watches.append(watch)}
        programFilter=""
        if let name=watch.app {folded.remove(name)} else if watch.kind == .manual {folded.remove("手动")}
        if watch.kind == .demo {folded.remove("体验")}
        if watch.kind == .project {
            folded.removeAll()
            for i in watches.indices where AIProgram.identify(watches[i].bundleID) == .codex {
                watches[i].customScan=false
            }
        }
        changed();tab=0;filter=0
    }
    func remove(_ id:String) { pages[id]=nil;watches.removeAll{$0.id==id};changed() }
    func adjust(_ id:String, phase:Phase, percent:Int?=nil){
        if phase.result,let job=jobs.first(where:{$0.id==id}) {markViewed(job)}
        if id.hasPrefix("ax-") {
            tracker.resolve(id,phase:phase,now:Date().timeIntervalSince1970)
            changed()
            return
        }
        guard let i=watches.firstIndex(where:{$0.id==id}) else { return }
        if phase == .running && watches[i].phase.result {watches[i].start=Date().timeIntervalSince1970}
        watches[i].phase=phase
        watches[i].percent=percent
        watches[i].end=phase == .running ? nil : Date().timeIntervalSince1970
        missing[id]=nil;lastPercents[id]=nil
        changed()
    }
    func newTopic(){
        push=false;topic="pet-"+String(randomKey().prefix(24))
        readStorage.set(topic,forKey:"topic")
        phoneMessage="订阅名已更换，请在手机上重新订阅，再开启提醒。"
    }
    private func send(_ note:Notice){
        guard push else { return }
        let current=topic
        Push.send(topic:current,text:note.publicText,priority:note.milegroupa==nil ? .high : .normal){ ok in
            guard self.push,self.topic==current,!self.testingPhone else { return }
            if !ok {self.phoneMessage="任务提醒发送失败，请检查 Mac 网络后再测试。"}
        }
    }
    // 服务器只确认接收请求。锁屏是否展示，只能由手机端核对。
    func testPhone(using deliver:(String,String,Push.Priority,@escaping (Bool)->Void)->Void = Push.send) {
        guard !testingPhone else {return}
        acceptedPhoneTest=nil
        testingPhone=true
        testVersion+=1
        let version=testVersion
        let stamp=Date().formatted(date:.omitted,time:.standard)
        phoneMessage="正在发送测试通知…"
        deliver(topic,"锁屏测试 · "+stamp,.high) { [weak self] ok in
            guard let self,self.testVersion==version else {return}
            self.testingPhone=false
            if ok {self.acceptedPhoneTest=UUID()}
            self.phoneMessage=ok ? "ntfy 已接收。请核对手机锁屏上有没有「锁屏测试 · "+stamp+"」。"
                                 : "测试没有送达 ntfy。请确认 Mac 能访问 ntfy.sh 后重试。"
        }
    }
    private var boardRoutes=BoardRoutes()
    var boardData:BoardData {
        BoardData(jobs:visibleJobs.map{PhoneRow($0,names:shareNames,routes:boardRoutes)},now:now,unavailable: !error.isEmpty)
    }
    func publish() {
        guard asking || localURL != nil else { return }
        board.publish(boardData)
    }
    func toggleBoard() {
        boardID+=1
        boardRoutes=BoardRoutes()
        if localURL != nil || asking {
            localURL=nil;asking=false;board.stop();shareNames=false;localMessage=""
            return
        }
        asking=true;localMessage="正在启动…"
        publish()
        let id=boardID
        board.start { url,err in
            guard id==self.boardID else {return}
            self.asking=false
            self.localURL=url;self.localMessage=err ?? ""
        }
    }
}
