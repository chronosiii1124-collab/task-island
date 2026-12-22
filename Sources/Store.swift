// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import ApplicationServices

final class Store:ObservableObject {
    // 保留来源快照用于检测状态变化。所有列表和计数共用 visibleJobs。
    @Published var jobs:[Job]=[] {
        didSet {reconcileCompletions()}
    }
    @Published private(set) var preferencesIssue=false
    @Published private(set) var health:CodexHealth?
    var emptyText:String {health?.emptyText ?? "暂无任务"}
    private var lastIssue:(Double,CodexHealth)?
    func diagnosticSummary()->String {
        let version=Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "测试"
        var lines=["任务岛 Mac "+version,"辅助功能 "+(accessOK ? "可用":"不可用"),
                   "来源偏好 "+(preferencesIssue ? "读写异常":"未发现错误")]
        for app in AIProgram.allCases {
            let enabled=sources(for:app).contains{$0.enabled}
            let rows=jobs.filter{$0.program==app.name}
            let count=rows.filter{$0.phase == .running}.count
            let result=rows.filter{$0.phase.result}.count
            let probe=probes[app.name]
            let state=probe?.outcome?.text ?? (probe == nil ? "未启动":(probe?.sampling(now)==true ? "采样中":"未确认结束"))
            lines.append(app.name+" · 直接启用 "+(enabled ? "是":"否")+" · 运行 "+String(count)+" · 结束 "+String(result))
            lines.append("自检 "+state+" · 见到运行 "+(probe?.sawRunning == true ? "是":"否")+" · 信号中断 "+(probe?.lost == true ? "是":"否"))
        }
        lines.append("Codex · "+(health?.report ?? "未采样"))
        if let (at,issue)=lastIssue, now-at<86400 {
            lines.append("本次启动最近异常 · "+String(max(0,Int(now-at)))+" 秒前 · "+issue.report)
        }
        return lines.joined(separator:"\n")
    }
    @Published var watches:[Watch] {
        didSet {
            if let old=readStorage.object(forKey:"watches"),
               (old as? Data).flatMap({try? JSONDecoder().decode([Watch].self,from:$0)})==nil {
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
        return Notice(job:job,milestone:notice.milestone)
    }
    // 每一轮各占一段显示时间。到展示时再次排除已经看过或被新一轮取代的结果。
    func enqueueIsland(_ notices:[Notice],at clock:Double=ProcessInfo.processInfo.systemUptime) {
        for notice in notices {
            guard liveNotice(notice) != nil else {continue}
            if notice.milestone != nil {noticeQueue.removeAll{$0.job.runKey==notice.job.runKey && $0.milestone != nil}}
            if let current=transient,current.job.openedKey==notice.job.openedKey,
               current.job.phase==notice.job.phase,current.milestone==notice.milestone {continue}
            if !noticeQueue.contains(where:{$0.job.openedKey==notice.job.openedKey && $0.job.phase==notice.job.phase && $0.milestone==notice.milestone}) {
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
        return matches.count
    }
    var visibleJobs:[Job] {jobs.filter{!hasViewed($0)}}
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
              current.openedKey==job.openedKey,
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
    }
    func noticesForCurrentJobs()->[Notice] {
        var next=viewed
        let events=changes.poll(jobs,milestones:false).filter{note in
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
            recovered.append(Notice(job:row,milestone:nil))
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
    enum JumpEntry {case island, settings}
    var jump:((Job,JumpEntry)->Void)?
    @Published var index=0
    var focus:Job? {let list=active;return list.isEmpty ? nil : list[index%list.count]}
    @Published var filter=0
    @Published var folded=Set<String>()
    @Published var programFilter=""
    @Published var programStates=[String:String]()
    @Published private(set) var probes=[String:AppProbe]()
    @Published var addMode=1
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
    @Published private(set) var workspace:URL
    @Published private(set) var allProjects:Bool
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
        guard Self.validWorkspace(url),allProjects || url.path != workspace.path else {return}
        changeScope(folder:url)
    }
    func useAllProjects() {
        guard !allProjects else {return}
        changeScope(folder:nil)
    }
    private func changeScope(folder:URL?) {
        // Pause before widening the scope. Users explicitly re-enable the apps they want.
        for i in watches.indices where watches[i].kind == .program {
            watches[i].enabled=false
            watches[i].workFolder=nil
        }
        probes.removeAll()
        if let folder {readStorage.set(folder.path,forKey:"workspaceFolder")}
        allProjects=folder == nil
        readStorage.set(allProjects,forKey:"allLocalProjects")
        let base=folder ?? FileManager.default.homeDirectoryForCurrentUser
        workspace=base
        turns=LocalTurns(workspace:base,allProjects:allProjects)
        tracker=ProgramTracker()
        if timer != nil {changed()}
    }
    static func validWorkspace(_ url:URL)->Bool {
        let resolved=url.resolvingSymlinksInPath().standardizedFileURL.path
        let home=FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path
        return resolved != "/" && resolved != home && !home.hasPrefix(resolved+"/")
    }
    var readyForAI:Bool { allProjects || Self.validWorkspace(workspace) }
    func setFollow(_ app:AIProgram,enabled:Bool) {
        guard !enabled || readyForAI else {return}
        if enabled && allProjects {readStorage.set(true,forKey:"allLocalProjects")}
        let ids=Set(sources(for:app).map(\.id))
        if ids.isEmpty {
            watches.append(Watch(kind:.program,name:app.name,enabled:enabled,bundleID:app.rawValue,scanNative:false,customScan:false,fallbackControls:false))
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
    @Published var accessOK=AXIsProcessTrusted()
    @Published var showPet:Bool { didSet { updatePet?() } }
    @Published var soundEnabled:Bool { didSet {readStorage.set(soundEnabled,forKey:"islandSoundEnabled")} }
    var updatePet:(()->Void)?
    var redraw:(()->Void)?
    var playChime:()->Bool = IslandChime.play
    var playQuestionChime:()->Bool = IslandChime.playQuestion
    private var changes=Changes(now:Date().timeIntervalSince1970)
    private var busy=false
    private var generation=0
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
        let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".dsh/storages/session_projcache/sessions")
        guard folder.resolvingSymlinksInPath().path==folder.standardizedFileURL.path else {dshChanges=nil;return}
        if dshChanges?.valid==true {return}
        dshChanges=SessionChanges(folder:folder){[weak self] in self?.refresh()}
    }
    private var lastSourceFocus:Int?
    private var observedFocus=false
    func observeSelection(_ selection:TaskSelection?) {
        let current=selection?.fingerprint
        defer {lastSourceFocus=current;observedFocus=true}
        guard observedFocus,let selection,current != lastSourceFocus,
              rememberOpened(selection.matches(jobs).filter{!$0.needsInput}) else {return}
        refreshAfterViewing()
    }

    init(readStorage:UserDefaults = .standard,iPhone:SystemDelivery?=nil) {
        self.readStorage=readStorage
        iPhoneDelivery=iPhone ?? SystemDelivery(defaults:readStorage)
        let level=readStorage.integer(forKey:"panelTransparency")
        transparency=Self.transparencyOptions.contains(level) ? level : 40
        let saved=readStorage.dictionary(forKey:Self.readKey) as? [String:Double] ?? [:]
        let cutoff=Date().timeIntervalSince1970-86400
        viewed=saved.filter{$0.value>=cutoff}
        // Existing installations stay scoped. A missing folder never authorizes
        // reactivation of an old software watch in all-projects mode.
        let savedFolder=readStorage.string(forKey:"workspaceFolder")
        let folder=savedFolder.flatMap{$0.hasPrefix("/") ? URL(fileURLWithPath:$0,isDirectory:true).standardizedFileURL : nil}
        let optedIn=readStorage.bool(forKey:"allLocalProjects")
        let automatic=optedIn || readStorage.object(forKey:"workspaceFolder")==nil
        let base=(automatic ? nil : folder) ?? FileManager.default.homeDirectoryForCurrentUser
        workspace=base
        allProjects=automatic
        turns=LocalTurns(workspace:base,allProjects:automatic)
        let canWatch=optedIn || Self.validWorkspace(base)
        let stored=readStorage.data(forKey:"watches")
        let decoded=stored.flatMap {try? JSONDecoder().decode([Watch].self,from:$0)}
        preferencesIssue=readStorage.object(forKey:"watches") != nil && decoded == nil
        let savedWatches=decoded ?? []
        watches=savedWatches.filter {
            $0.kind == .manual || $0.kind == .demo ||
                (canWatch && $0.kind == .program && AIProgram.identify($0.bundleID) != nil)
        }
        // 隐藏仅对本次运行生效，重新打开应用时始终能找到悬浮条。
        showPet=true
        soundEnabled=readStorage.object(forKey:"islandSoundEnabled")==nil || readStorage.bool(forKey:"islandSoundEnabled")
    }
    func save(_ key:String,_ value:Bool){readStorage.set(value,forKey:key)}
    var active:[Job]{jobs.filter{$0.phase == .running}}
    var waiting:[Job]{visibleJobs.filter{[.failed,.waiting,.unknown].contains($0.phase)}}
    var decisions:[Job]{visibleJobs.filter(\.needsInput)}
    var completed:[Job]{visibleJobs.filter{$0.phase == .done}}
    var filtered:[Job] {
        switch filter {
        case 1:return scoped.filter{$0.phase == .running}
        case 2:return scoped.filter{[Phase.waiting,.failed,.unknown].contains($0.phase)}
        case 3:return scoped.filter{$0.phase == .done}
        default:return scoped
        }
    }

    func run(){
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
        let list=watches, gen=generation
        trackSessionChanges(list)
        let trusted=AXIsProcessTrusted()
        if trusted != accessOK {
            accessOK=trusted
            for watch in list where watch.kind == .program && watch.enabled && watch.usesControls {
                probes[watch.name]=trusted ? AppProbe(since:time) : nil
            }
        }
        var apps=[pid_t:Double](),bundles=[pid_t:String]()
        if trusted && list.contains(where:{$0.enabled && $0.kind == .program && ($0.usesControls || $0.supplementsControls)}) {
            for a in NSWorkspace.shared.runningApplications {
                apps[a.processIdentifier]=a.launchDate?.timeIntervalSince1970 ?? 0
                if let id=a.bundleIdentifier {bundles[a.processIdentifier]=id}
            }
        }
        let liveApps=apps,liveBundles=bundles,feed=turns
        let front:(pid_t,String)? = {
            guard trusted,let app=NSWorkspace.shared.frontmostApplication,let id=app.bundleIdentifier else {return nil}
            let ai=AIProgram.identify(id)
            if let w=list.first(where:{$0.enabled && $0.kind == .program &&
                ($0.bundleID==id || (ai != nil && AIProgram.identify($0.bundleID)==ai))}) {
                return (app.processIdentifier,ProgramName.normalize(w.name,bundle:w.bundleID))
            }
            return nil
        }()
        DispatchQueue.global(qos:.utility).async {
            let sample=Scanner(turns:feed).scan(list,access:trusted,now:time,running:liveApps,bundles:liveBundles)
            let selected=front.flatMap{TaskSelection.read(pid:$0.0,program:$0.1)}
            DispatchQueue.main.async {
                if self.generation==gen {
                    let sameFront=NSWorkspace.shared.frontmostApplication?.processIdentifier==front?.0
                    self.receive(sample,time:time,selection:sameFront ? selected : nil)
                }
                self.busy=false
                if self.pending {self.pending=false;self.refresh()}
            }
        }
    }
    private func receive(_ sample:Sample,time:Double,selection:TaskSelection?) {
        now=time
        followIdleCodex(sample.idleCodexLogs)
        var rows=sample.jobs
        for index in rows.indices {
            let id=rows[index].id
            guard let i=watches.firstIndex(where:{$0.id==id}),watches[i].phase == .running else { continue }
            let watch=watches[i]
            if watch.kind == .demo && rows[index].phase == .done {
                watches[i].phase = .done
                watches[i].end=rows[index].updated
            }
        }
        rows += tracker.update(sample.observations,now:time)
        let states=tracker.states.merging(sample.aiStates){_,ai in ai}
        if let h=sample.health,h.issue {lastIssue=(time,h)}
        if health != sample.health {health=sample.health}
        if programStates != states {programStates=states}
        updateChecks(rows,time:time)
        jobs=sortedJobs(rows)
        observeSelection(selection)
        if !programFilter.isEmpty && chosenProgram.isEmpty {programFilter=""}
        if active.count>1 && !expanded {index=Int(time/6) % active.count}
        if active.count<=1 && index != 0 {index=0}
        let notices=noticesForCurrentJobs()
        enqueueIsland(notices+recoverIslandQuestions())
        deliverToPhones(notices)
        redraw?()
    }
    func deliverToPhones(_ notices:[Notice]) {
        for note in notices {
            iPhoneDelivery.notify(note)
        }
    }
    func demo(){
        guard !watches.contains(where:{$0.kind == .demo && $0.phase == .running}) else {tab=0;selectSoftware("");folded.remove("体验");return}
        watches.removeAll{$0.kind == .demo}
        add(Watch(kind:.demo,name:"30 秒体验任务"))
    }
    func add(_ watch:Watch) {
        guard watch.kind == .manual || watch.kind == .demo else {return}
        watches.append(watch)
        programFilter=""
        if let name=watch.app {folded.remove(name)} else if watch.kind == .manual {folded.remove("手动")}
        if watch.kind == .demo {folded.remove("体验")}
        changed();tab=0;filter=0
    }
    func remove(_ id:String) { watches.removeAll{$0.id==id};changed() }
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
        changed()
    }
}
