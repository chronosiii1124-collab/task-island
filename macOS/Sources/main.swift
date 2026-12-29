import AppKit
import SwiftUI

final class Delegate:NSObject,NSApplicationDelegate {
    var status:NSStatusItem!
    var window:DashboardWindow!
    private var usageWindow:UsageWindow?
    var pet:PetPanel!
    var peekPanel:IslandPanel!
    var closeRequest:DispatchWorkItem?
    private var navigation:Task<Void,Never>?
    private let localTest=CommandLine.arguments.contains("--test-island") ? "taskisland.test."+UUID().uuidString : nil
    private lazy var store=Store(readStorage:localTest.flatMap{UserDefaults(suiteName:$0)} ?? .standard)
    private var menuOpen=false
    private lazy var actions=IslandActions(settings:{ [weak self] in self?.openSettings() },
                                            quit:{NSApp.terminate(nil)},usage:{[weak self] in self?.openUsage(nil)})
    func applicationDidFinishLaunching(_ note:Notification){
        status=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        let image=NSImage(systemSymbolName:"waveform",accessibilityDescription:"任务岛")
        image?.isTemplate=true
        status.button?.image=image
        status.button?.imagePosition = .imageLeading
        status.button?.target=self
        status.button?.action=#selector(clickMenu)
        status.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
        store.usage.show={ [weak self] id in self?.openUsage(id) }
        window=DashboardWindow(store:store)
        window.center()
        pet=PetPanel(contentRect:NSRect(origin:.zero,size:StripGeometry.compact),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        pet.level = .floating
        pet.hidesOnDeactivate=false
        pet.isOpaque=false
        pet.hasShadow=true
        pet.backgroundColor = .clear
        pet.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let host=HoverHost(rootView:PetStrip(store:store))
        host.sizingOptions=[]
        pet.contentView=host
        pet.contextRequested={ [weak self] event in self?.showMenu(event) }
        host.hover={ [weak self] inside in self?.hover(inside,trigger:true) }
        pet.tapped={ [weak self] in self?.togglePeek() }
        pet.dragged={ [weak self] in self?.positionPeek() }
        pet.acceptsMouseMovedEvents=true
        peekPanel=IslandPanel(contentRect:NSRect(x:0,y:0,width:StripGeometry.width,height:67),
                          styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        peekPanel.level = .floating
        peekPanel.hidesOnDeactivate=false
        peekPanel.isOpaque=false
        peekPanel.backgroundColor = .clear
        peekPanel.hasShadow=true
        peekPanel.acceptsMouseMovedEvents=true
        peekPanel.collectionBehavior=pet.collectionBehavior
        peekPanel.contextRequested=pet.contextRequested
        let content=HoverHost(rootView:IslandSurface(store:store))
        content.sizingOptions=[]
        content.hover={ [weak self] inside in self?.hover(inside,trigger:false) }
        peekPanel.contentView=content
        store.jump={ [weak self] job,entry in self?.jump(job,entry:entry) }
        if let saved=UserDefaults.standard.string(forKey:"petOrigin") {pet.setFrameOrigin(NSPointFromString(saved))}
        else if let screen=NSScreen.main?.visibleFrame {
            pet.setFrameOrigin(NSPoint(x:screen.midX-StripGeometry.compact.width/2,y:screen.maxY-StripGeometry.compact.height-14))
        }
        pet.clamp()
        store.updatePet={ [weak self] in
            guard let self else {return}
            if store.showPet {
                if !pet.isVisible {pet.orderFrontRegardless()}
                positionPeek()
            } else {hidePeek();pet.orderOut(nil)}
        }
        store.updatePet?()
        store.redraw={ [weak self] in self?.redraw() }
        if let localTest {
            testIsland(suite:localTest)
            return
        }
        store.run()
        if !UserDefaults.standard.bool(forKey:"welcomedV2") {
            UserDefaults.standard.set(true,forKey:"welcomedV2")
            openSettings()
        }
        NotificationCenter.default.addObserver(self,selector:#selector(clamp),name:NSApplication.didChangeScreenParametersNotification,object:nil)
    }
    // 独立本机测试。只走状态变化、岛内显示和播放，不启动扫描与外部投递。
    private func testIsland(suite:String) {
        let start=Date().timeIntervalSince1970
        let choice=CommandLine.arguments.contains("--choice")
        var sample=Job(id:"island-test",source:"任务岛",title:choice ? "等待选择测试" : "本机提醒测试",phase:.running,start:start,updated:start)
        if UserDefaults.standard.object(forKey:"islandSoundEnabled") != nil {
            store.soundEnabled=UserDefaults.standard.bool(forKey:"islandSoundEnabled")
        }
        store.jobs=[sample]
        _=store.noticesForCurrentJobs()
        redraw()
        let motion=CommandLine.arguments.contains("--motion")
        if motion {
            store.soundEnabled=false
            let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
            let build=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? ""
            print("settingsVersion=\(window.title.contains(version+"（"+build+"）"))")
            // 模拟快速收起并再次固定，确认旧的关闭回调不会误关新面板。
            DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [self] in
                if !store.expanded {togglePeek()}
                print("expanded=\(peekPanel.isVisible && peekPanel.frame.contains(pet.frame))")
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.75) { [self] in hidePeek() }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.85) { [self] in togglePeek() }
            DispatchQueue.main.asyncAfter(deadline:.now()+1.35) { [self] in
                print("reopened=\(peekPanel.isVisible && !peekPanel.ignoresMouseEvents && store.expanded)")
                hidePeek()
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+(motion ? 1.95 : 1.1)) { [self] in
            if motion {print("collapsed=\(!peekPanel.isVisible && pet.alphaValue==1)")}
            sample.phase = choice ? .waiting : .done
            sample.updated=Date().timeIntervalSince1970
            if choice {sample.questionAt=sample.updated}
            store.now=sample.updated
            store.jobs=[sample]
            let events=store.noticesForCurrentJobs()
            let clock=ProcessInfo.processInfo.systemUptime
            store.enqueueIsland(events,at:clock)
            let shown=peekPanel.isVisible && store.islandAnnouncement?.openedKey==sample.openedKey
            let sound=store.soundEnabled && store.soundError.isEmpty && shown
            let repeated=store.noticesForCurrentJobs().count
            print("events=\(events.count) repeats=\(repeated) shown=\(shown) soundStarted=\(sound) key=\(peekPanel.isKeyWindow) accessibility=\(store.accessOK)")
            DispatchQueue.main.asyncAfter(deadline:.now()+(choice ? 6.1 : 7.1)) { [self] in
                store.advanceIsland(at:ProcessInfo.processInfo.systemUptime)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { [self] in
                    if choice {print("retained=\(store.decisions.count==1)")}
                    print("expired=\(store.islandAnnouncement==nil) hidden=\(!peekPanel.isVisible) unread=\(store.completed.count) settings=\(window.isVisible)")
                    UserDefaults.standard.removePersistentDomain(forName:suite)
                    fflush(stdout)
                    NSApp.terminate(nil)
                }
            }
        }
    }
    @objc func clamp(){
        pet.clamp()
        positionPeek()
    }
    private var pendingHide:DispatchWorkItem?
    func positionPeek(){
        guard store.showPet, store.expanded || store.islandAnnouncement != nil || store.usageNotice != nil,
              let screen=pet.screen ?? NSScreen.main else {
            pet.alphaValue=1
            pet.hasShadow=true
            guard peekPanel.isVisible, pendingHide == nil else {return}
            if !store.showPet || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                peekPanel.orderOut(nil)
                return
            }
            peekPanel.ignoresMouseEvents=true
            let hide=DispatchWorkItem { [weak self] in
                self?.peekPanel.orderOut(nil)
                self?.pendingHide=nil
            }
            pendingHide=hide
            DispatchQueue.main.asyncAfter(deadline:.now()+0.32,execute:hide)
            return
        }
        pendingHide?.cancel()
        pendingHide=nil
        peekPanel.ignoresMouseEvents=false
        let joined=store.expanded && store.islandAnnouncement==nil && store.usageNotice==nil
        let completed = !store.expanded && store.islandAnnouncement?.phase == .done
        var size=store.islandSize
        if completed {size.width=372}
        let placement=PopupPlacement(anchor:pet.frame,visible:screen.visibleFrame,
                                     size:size,gap:completed ? -pet.frame.height : 0)
        let frame=joined ? placement.frame.union(pet.frame) : placement.frame
        if peekPanel.frame != frame {
            peekPanel.setFrame(frame,display:true)
            peekPanel.invalidateShadow()
        }
        if !peekPanel.isVisible || store.peekOpening.upward != placement.upward {
            store.peekOpening.start(upward:placement.upward)
        }
        pet.hasShadow = !joined
        pet.alphaValue=completed ? 0 : 1
        if !peekPanel.isVisible {peekPanel.orderFrontRegardless()}
        if joined && pet.isVisible {peekPanel.order(.below,relativeTo:pet.windowNumber)}
    }
    func hidePeek(){
        closeRequest?.cancel()
        if store.expanded {store.peek = .closed}
        positionPeek()
    }
    func togglePeek(){
        closeRequest?.cancel()
        store.tapIsland()
    }
    func hover(_ inside:Bool,trigger:Bool){
        guard store.showPet,!menuOpen else {return}
        closeRequest?.cancel()
        if inside {
            if trigger && store.islandAnnouncement==nil {store.peek.enter();positionPeek()}
            return
        }
        guard store.peek == .hovering else {return}
        // 留出从悬浮窗跨到小条的时间；快速来回移动时以最终光标位置为准。
        let work=DispatchWorkItem { [weak self] in
            guard let self,store.peek == .hovering else {return}
            let point=NSEvent.mouseLocation
            if !pet.frame.contains(point) && !peekPanel.frame.contains(point) {
                store.peek.leave();positionPeek()
            }
        }
        closeRequest=work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.24,execute:work)
    }
    func jump(_ job:Job,entry:Store.JumpEntry){
        hidePeek()
        navigation?.cancel()
        store.navigationHint=nil
        let destination=store.target(job)
        if case .conversation=destination {window.orderOut(nil)}
        if case .deepSeek=destination {window.orderOut(nil)}
        navigation=Task { @MainActor [weak self] in
            guard !Task.isCancelled else {return}
            let result=await destination.open()
            guard !Task.isCancelled,let self else {return}
            switch store.route(job,result:result,fromIsland:entry == .island) {
            case .source:window.orderOut(nil)
            case .details:showWindow()
            case .hint:
                try? await Task.sleep(nanoseconds:2_500_000_000)
                if !Task.isCancelled {store.navigationHint=nil}
            }
        }
    }
    func openUsage(_ task:String?) {
        hidePeek()
        store.usage.dismissToast()
        if usageWindow==nil {usageWindow=UsageWindow(controller:store.usage)}
        store.usage.selected=task
        store.usage.page=task != nil ? .tasks:(store.usage.enabled ? .overview:.settings)
        usageWindow?.present()
    }
    func applicationWillTerminate(_ notification:Notification) {store.usage.stop()}
    func redraw(){
        if pet.frame.width != store.compactWidth && !pet.moved {
            var rect=pet.frame
            rect.origin.x+=(rect.width-store.compactWidth)/2
            rect.size.width=store.compactWidth
            pet.setFrame(rect,display:true)
            pet.clamp()
        }
        positionPeek()
        let running=store.active.count, waiting=store.waiting.count
        status.button?.title=waiting>0 ? " \(running) · !\(waiting)" : " \(running)"
        status.button?.toolTip="任务岛 · \(running) 项进行中 · \(waiting) 项待处理 · \(store.completed.count) 项已完成"
    }
    func showMenu(_ event:NSEvent) {
        guard !menuOpen else {return}
        // 在隐藏悬停列表前确定屏幕坐标，右键点列表也能在原处弹出菜单。
        let point=event.window?.convertPoint(toScreen:event.locationInWindow) ?? NSEvent.mouseLocation
        menuOpen=true
        defer {menuOpen=false}
        if store.peek == .hovering {hidePeek()}
        actions.menu.popUp(positioning:nil,at:point,in:nil)
    }
    @objc func clickMenu(){
        if let event=NSApp.currentEvent,event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showMenu(event)
            return
        }
        if window.isVisible && window.isKeyWindow {window.orderOut(nil)}
        else {openSettings()}
    }
    func openSettings() {
        navigation?.cancel()
        store.navigationHint=nil
        // 选择「设置」可反复唤回同一窗口，保留用户尚未填完的内容。
        if (!window.isVisible && !window.isMiniaturized) || store.tab==3 {
            store.openAdd()
        }
        showWindow()
    }
    func showWindow(){
        hidePeek()
        if window.isMiniaturized {window.deminiaturize(nil)}
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool{
        openSettings();return true
    }

}

// 使用应用自身的工作区和选择结果检查可见状态，不启动推送、窗口或计时器。
if CommandLine.arguments.dropFirst().elementsEqual(["--check-dsh"]) {
    // 从 Launch Services 启动时检查实际应用的授权。只读侧栏，不打印会话信息。
    let trusted=AXIsProcessTrusted()
    let apps=NSRunningApplication.runningApplications(withBundleIdentifier:DeepSeekNavigation.bundle)
    let app=apps.count==1 ? apps.first : nil
    let selection=trusted ? app.flatMap{TaskSelection.read(pid:$0.processIdentifier,program:AIProgram.dsh.name)} : nil
    print("DeepSeek · 辅助功能",trusted ? "已授权" : "未授权","· 应用数",apps.count,
          "· 可读选中项",selection?.label != nil ? "是" : "未确认")
    exit(0)
}
if CommandLine.arguments.contains("--check-muse") {
    let prefs=UserDefaults.standard
    let watches=prefs.data(forKey:"watches").flatMap{try? JSONDecoder().decode([Watch].self,from:$0)} ?? []
    let live=NSRunningApplication.runningApplications(withBundleIdentifier:MuseSignals.bundle).filter{!$0.isTerminated}
    let access=AXIsProcessTrusted()
    if let w=watches.first(where:{$0.enabled && $0.kind == .program && $0.bundleID==MuseSignals.bundle}) {
        let reads=access ? live.map{ProcessRead(pid:$0.processIdentifier,launch:0,scan:ProgressReader.read($0.processIdentifier,watch:w))} : []
        let obs=ProgramObservation(watch:w,online:!live.isEmpty,authorized:access,reads:reads)
        print("Muse",obs.state,"活动信号",reads.reduce(0){$0+$1.scan.items.count},"空闲信号",reads.reduce(0){$0+$1.scan.ready.count})
    } else {print("Muse 未启用")}
    exit(0)
}
if CommandLine.arguments.contains("--check-ai") {
    let prefs=UserDefaults.standard
    let watches=prefs.data(forKey:"watches").flatMap{try? JSONDecoder().decode([Watch].self,from:$0)} ?? []
    let sources=watches.filter{$0.kind == .project || ($0.kind == .program && AIProgram.identify($0.bundleID) != nil)}
    let now=Date().timeIntervalSince1970
    let turns=LocalTurns(allProjects:prefs.bool(forKey:"allLocalProjects"))
    let sample=Scanner(turns:turns).scan(sources,scripts:false,access:false,now:now,running:[:])
    let read=prefs.dictionary(forKey:"islandViewedCompletions.v1") as? [String:Double] ?? [:]
    let superseded=Set(Job.supersededResults(in:sample.jobs).map(\.runKey))
    let rows=sample.jobs.filter{job in
        if job.readAtSource==true || superseded.contains(job.runKey) {return false}
        let key=job.phase == .done ? job.id : job.phase.rawValue+"/"+job.id
        return job.phase == .running || job.keepAfterRead || (read[job.openedKey]==nil && (!job.phase.result || read[key] != job.resultStamp))
    }
    for app in AIProgram.allCases {
        let items=rows.filter{$0.program==app.name}
        let source=sources.first{$0.enabled && AIProgram.identify($0.bundleID)==app}
        print(app.name,source.flatMap{sample.aiStates[$0.id]} ?? "未单独启用",
              "可见",items.count,"进行中",items.filter{$0.inProgress}.count,
              "待处理",items.filter{[Phase.waiting,.failed,.unknown].contains($0.phase)}.count,
              "待选择",items.filter(\.needsInput).count,
              "结束",items.filter{$0.phase == .done}.count)
    }
    exit(0)
}
if CommandLine.arguments.contains("--check-project") {
    do {
        let list=try Collaboration(file:Locations.database).read(project:"任务桌宠",now:Date().timeIntervalSince1970)
        print("Local Codex origins:",list.filter{$0.origin != nil}.count)
        if let codex=ProgramGroup.collect(jobs:list,watches:[],states:[:],includeIdle:false).first(where:{$0.name=="Codex"}) {
            print("Codex before read filtering:",codex.waiting,"pending,",codex.jobs.filter{$0.phase == .stopped}.count,"stopped")
        }
        print("Bundle v"+(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"),
              "· current project:",list.count,"records,",list.filter{$0.phase == .running}.count,"running")
    } catch {print("Project check failed");exit(1)}
    exit(0)
}
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate=Delegate()
app.delegate=delegate
app.run()
