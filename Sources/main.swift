// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
// 任务岛 · 预览版 | Copyright © 2026 LWQ
import AppKit
import SwiftUI

final class Delegate:NSObject,NSApplicationDelegate {
    var status:NSStatusItem!
    var window:DashboardWindow!
    var pet:PetPanel!
    var peekPanel:IslandPanel!
    var closeRequest:DispatchWorkItem?
    private var navigation:Task<Void,Never>?
    private let localTest=CommandLine.arguments.contains("--test-island") ? "taskisland.test."+UUID().uuidString : nil
    private lazy var store=Store(readStorage:localTest.flatMap{UserDefaults(suiteName:$0)} ?? .standard)
    private var menuOpen=false
    private lazy var actions=IslandActions(visible:{ [weak self] in self?.store.showPet ?? false },
                                            toggle:{ [weak self] in self?.store.showPet.toggle() },
                                            settings:{ [weak self] in self?.openSettings() },
                                            quit:{NSApp.terminate(nil)})
    func applicationDidFinishLaunching(_ note:Notification){
        status=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        let image=NSImage(systemSymbolName:"waveform",accessibilityDescription:"任务岛")
        image?.isTemplate=true
        status.button?.image=image
        status.button?.imagePosition = .imageLeading
        status.button?.target=self
        status.button?.action=#selector(clickMenu)
        status.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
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
        DispatchQueue.main.asyncAfter(deadline:.now()+1.1) { [self] in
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
                if choice {print("retained=\(store.decisions.count==1)")}
                print("expired=\(store.islandAnnouncement==nil) hidden=\(!peekPanel.isVisible) unread=\(store.completed.count) settings=\(window.isVisible)")
                UserDefaults.standard.removePersistentDomain(forName:suite)
                fflush(stdout)
                NSApp.terminate(nil)
            }
        }
    }
    @objc func clamp(){
        pet.clamp()
        positionPeek()
    }
    func positionPeek(){
        guard store.showPet, store.expanded || store.islandAnnouncement != nil,
              let screen=pet.screen ?? NSScreen.main else {
            if peekPanel.isVisible {peekPanel.orderOut(nil)}
            return
        }
        let placement=PopupPlacement(anchor:pet.frame,visible:screen.visibleFrame,
                                     size:store.islandSize,gap:4)
        if peekPanel.frame != placement.frame {
            peekPanel.setFrame(placement.frame,display:true)
            peekPanel.invalidateShadow()
        }
        if !peekPanel.isVisible {
            store.peekOpening.start(upward:placement.upward)
            peekPanel.orderFrontRegardless()
        }
    }
    func hidePeek(){
        closeRequest?.cancel()
        if store.expanded {store.peek = .closed}
        peekPanel.orderOut(nil)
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
    func redraw(){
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
        actions.updateTitle()
        actions.menu.popUp(positioning:nil,at:point,in:nil)
    }
    @objc func clickMenu(){
        if let event=NSApp.currentEvent,event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showMenu(event)
            return
        }
        if !store.showPet {store.showPet=true;return}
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
        if !store.showPet {store.showPet=true}
        else {openSettings()}
        return false
    }

}

let app=NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate=Delegate()
app.delegate=delegate
app.run()
