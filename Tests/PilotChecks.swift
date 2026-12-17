// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

private final class FakeVault:ReceiverVault {
    var saved=[String]()
    func put(_ codes:[String]) throws {saved=codes}
    func read() throws -> [String] {saved}
    func remove() throws {saved=[]}
}

// Exercise shortcut dispatch without touching the user's clipboard.
private final class PasteProbe:NSTextView {
    override func paste(_ sender:Any?) {insertText("sample",replacementRange:selectedRange())}
}

@main struct PilotChecks {
    @MainActor static func main() throws {
        _=NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let suite="local.taskisland.pilottest."+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer {defaults.removePersistentDomain(forName:suite)}
        let fake=FakeVault()
        var sent=[[String:String]]()
        let key=UUID().uuidString
        let deliver=SystemDelivery(defaults:defaults,vault:fake) {request,count,callback in
            precondition(count==1 && request.url==BarkPush.endpoint && request.httpMethod=="POST")
            let body=try! JSONDecoder().decode([String:String].self, from:request.httpBody!)
            precondition(Set(body.keys)==Set(["title","body","device_key","group","level","sound"]))
            precondition(body["device_key"]==key && body["group"]=="任务岛")
            sent.append(body)
            callback(.accepted)
        }
        let store=Store(readStorage:defaults,iPhone:deliver)
        precondition(store.watches.isEmpty && store.showPet && store.readyForAI && store.allProjects && !deliver.enabled && deliver.count==0)
        precondition(!Store.validWorkspace(URL(fileURLWithPath:"/")))
        do {
            let name=suite+".scope"
            let storage=UserDefaults(suiteName:name)!
            defer {storage.removePersistentDomain(forName:name)}
            let fresh=Store(readStorage:storage)
            for app in AIProgram.allCases {fresh.setFollow(app,enabled:true)}
            precondition(storage.object(forKey:"workspaceFolder")==nil)
            let reopened=Store(readStorage:storage)
            precondition(reopened.allProjects && reopened.watches.filter{$0.enabled}.count==3)
            let fixed=URL(fileURLWithPath:"/Volumes/Example/Project",isDirectory:true)
            reopened.changeWorkspace(fixed)
            precondition(!reopened.allProjects && reopened.watches.allSatisfy{!$0.enabled})
            reopened.setFollow(.codex,enabled:true)
            storage.removeObject(forKey:"allLocalProjects")
            let legacy=Store(readStorage:storage)
            precondition(!legacy.allProjects && legacy.workspace.path==fixed.path && legacy.sources(for:.codex).first?.enabled==true)
            legacy.useAllProjects()
            precondition(legacy.allProjects && legacy.watches.allSatisfy{!$0.enabled})
            legacy.setFollow(.dsh,enabled:true)
            let after=Store(readStorage:storage)
            precondition(after.allProjects && after.watches.filter{$0.enabled}.map(\.name)==[AIProgram.dsh.name])
            storage.removeObject(forKey:"workspaceFolder")
            storage.removeObject(forKey:"allLocalProjects")
            precondition(Store(readStorage:storage).watches.isEmpty)
            print("PASS · no-folder first run, opt-in persistence, scoped upgrade and switch back")
        }
        precondition(!Store.validWorkspace(FileManager.default.homeDirectoryForCurrentUser))
        do {
            let window=DashboardWindow(store:store)
            let editor=PasteProbe(frame:NSRect(x:0,y:0,width:200,height:30))
            editor.isFieldEditor=true
            window.contentView=editor
            precondition(window.makeFirstResponder(editor))
            func command(_ key:String,_ code:UInt16,_ flags:NSEvent.ModifierFlags=[.command])->Bool {
                let e=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,
                    windowNumber:window.windowNumber,context:nil,characters:key,
                    charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!
                return window.performKeyEquivalent(with:e)
            }
            editor.string="previous"
            precondition(command("a",0) && command("v",9) && editor.string=="sample")
            editor.setSelectedRange(NSRange(location:0,length:0))
            _=command("v",9,[.command,.option])
            precondition(editor.string=="sample")
            precondition(command("V",9,[.command,.capsLock]) && editor.string=="samplesample")
            window.close()
            print("PASS · dashboard Cmd+A and Cmd+V only target editable field, including caps lock")
        }
        let now=Date().timeIntervalSince1970
        let fakeHome=URL(fileURLWithPath:".build",isDirectory:true).absoluteURL.resolvingSymlinksInPath()
            .appendingPathComponent("synthetic."+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:fakeHome,withIntermediateDirectories:false)
        defer {try? FileManager.default.removeItem(at:fakeHome)}
        let scanner=Scanner(turns:LocalTurns(workspace:fakeHome.appendingPathComponent("workspace"),home:fakeHome))
        let excluded=[Watch(kind:.program,name:"Muse",bundleID:"com.meta.endo",scanNative:true),Watch(kind:.program,name:"custom",bundleID:"example.none",scanNative:true),Watch(kind:.app,name:"legacy"),Watch(kind:.project,name:"none")]
        let empty=scanner.scan(excluded,scripts:true,access:true,now:now,running:[:])
        precondition(empty.jobs.isEmpty && empty.observations.isEmpty && empty.aiStates.isEmpty)
        print("PASS · empty start, home rejected, ignored legacy apps, Muse, other programs and projects")
        var demo=Watch(kind:.demo,name:"30 秒体验任务")
        demo.start=now-15
        let middle=scanner.scan([demo],access:false,now:now,running:[:])
        let end=scanner.scan([demo],access:false,now:now+15,running:[:])
        precondition(middle.jobs.count==1 && middle.jobs[0].percent==50 && end.jobs[0].phase == .done)
        store.jobs=middle.jobs
        _=store.noticesForCurrentJobs()
        store.markViewed(middle.jobs[0])
        precondition(!store.hasViewed(middle.jobs[0]))
        store.jobs=end.jobs
        let events=store.noticesForCurrentJobs()
        precondition(events.count==1 && store.noticesForCurrentJobs().isEmpty)
        store.playChime={true}
        store.enqueueIsland(events,at:10)
        precondition(store.islandAnnouncement?.id==demo.id)
        store.advanceIsland(at:18)
        precondition(store.islandAnnouncement==nil)
        store.deliverToPhones(events)
        precondition(sent.isEmpty)
        print("PASS · demo → 50%, one completion, timeout and no automatic network request")
        store.jobs=[]
        var quits=0,settings=0
        let actions=IslandActions(visible:{store.showPet},toggle:{store.showPet.toggle()},settings:{settings+=1},quit:{quits+=1})
        precondition(actions.menu.items.map(\.title)==["隐藏悬浮条","设置…","","退出任务岛"])
        actions.menu.performActionForItem(at:0)
        precondition(!store.showPet && actions.menu.items[0].title=="显示悬浮条" && quits==0)
        let restarted=Store(readStorage:defaults,iPhone:deliver)
        precondition(restarted.showPet)
        actions.menu.performActionForItem(at:0)
        actions.menu.performActionForItem(at:1)
        precondition(store.showPet && settings==1 && quits==0)
        actions.menu.performActionForItem(at:3)
        precondition(quits==1)
        print("PASS · hide, show, reopen hidden session, settings and quit use separate actions")
        func capture(_ tab:Int, _ w:Int, _ h:Int) throws {
            store.tab=tab
            let view=NSHostingView(rootView:Dashboard(store:store))
            let rect=CGRect(x:0,y:0,width:w,height:h)
            let window=NSWindow(contentRect:rect,styleMask:.borderless,backing:.buffered,defer:false)
            view.sizingOptions=[]
            window.contentView=view;view.frame=rect
            view.layoutSubtreeIfNeeded();view.displayIfNeeded()
            RunLoop.main.run(until:Date().addingTimeInterval(0.12))
            let rep=view.bitmapImageRepForCachingDisplay(in:rect)!
            view.cacheDisplay(in:rect,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/view-\(tab)-\(w).png"))
        }
        precondition(qr(BarkPush.download) != nil && qr("https://example.invalid") == nil)
        print("PASS · offline QR resource only accepts the public App Store link")
        try capture(1,620,484)
        try capture(1,540,360)
        try capture(4,620,484)
        try capture(2,620,484)
        precondition(sent.isEmpty)
        print("PASS · offscreen settings, small screen, about and phone")
        let demoRoot=fakeHome.appendingPathComponent("workspace")
        store.changeWorkspace(demoRoot)
        for ai in AIProgram.allCases {store.setFollow(ai,enabled:true)}
        precondition(store.watches.count==3 && store.watches.allSatisfy{!$0.usesControls && !$0.supplementsControls && $0.includeNestedThreads != true})
        store.changeWorkspace(fakeHome.appendingPathComponent("other"))
        precondition(store.watches.allSatisfy{!$0.enabled})
        print("PASS · three AI sources, narrow defaults, switching workspaces pauses all")
        let id=UUID()
        var job=Job(id:"codex-turn-"+id.uuidString,source:"LocalOnly",title:"PrivateTitle",phase:.done,start:now-3,updated:now,origin:id,localName:"LocalOnly",nativeProject:"SecretProject")
        if case .codex(let actual)=store.target(job) {precondition(actual==id)} else {fatalError()}
        let origin="https://127.0.0.1:45678"
        let path="/c/"+id.uuidString
        precondition(ConversationNavigation.agID(origin+path+"?project="+UUID().uuidString)==id)
        for bad in [origin+"/?project="+id.uuidString,origin+path+"/extra","https://example.org"+path,"https://localhost@example.org"+path] {
            precondition(ConversationNavigation.agID(bad)==nil)
        }
        precondition(TaskLookup.matches(job,"localonly secretproject") && !TaskLookup.matches(job,"other"))
        precondition(TaskLookup.software(AIProgram.antigravity.name,"反重力") && TaskLookup.software(AIProgram.dsh.name,"dsh"))
        precondition(TaskSelection(program:"Codex",links:[id.uuidString],label:nil).confirmsCodex(id))
        precondition(!TaskSelection(program:"Codex",links:[id.uuidString,UUID().uuidString],label:nil).confirmsCodex(id))
        store.jobs=[job]
        precondition(store.route(job,result:.requested,fromIsland:true) == .hint && !store.hasViewed(job))
        let summary=store.diagnosticSummary()
        precondition(!["PrivateTitle","LocalOnly","SecretProject",id.uuidString].contains(where:summary.contains))
        print("PASS · precise routes, pending navigation, local search, diagnostic redaction")
        precondition(store.route(job,result:.windowOnly,fromIsland:true) == .hint && !store.hasViewed(job))
        precondition(store.route(job,result:.located,fromIsland:true) == .source && store.hasViewed(job))
        print("PASS · Codex target, successful jump hides, window-only preserves unread")
        precondition(!deliver.save(["YOUR_KEY"]) && !deliver.save(["https://example.invalid/"+key]))
        precondition(deliver.save([key]) && !deliver.enabled)
        deliver.setEnabled(true)
        precondition(!deliver.enabled && sent.isEmpty)
        deliver.test()
        precondition(sent.count==1 && deliver.acceptedTest != nil && !deliver.enabled)
        deliver.confirmLockScreen(UUID())
        precondition(!deliver.confirmed)
        deliver.confirmLockScreen(deliver.acceptedTest!)
        precondition(deliver.confirmed && !deliver.enabled)
        deliver.setEnabled(true)
        precondition(deliver.enabled)
        for (prefix,title) in [("codex-turn-","Codex"),("agi-","反重力"),("dsh-","DeepSeek"),("unknown-","Mac")] {
            for (phase,body) in [(Phase.done,"已完成"),(.waiting,title=="Codex" ? "等你选择" : "等你确认"),(.failed,"失败"),(.stopped,"已停止")] {
                let item=Job(id:prefix+UUID().uuidString,source:"UntrustedSource",title:"PrivateTitle",phase:phase,start:now-99,updated:now,localName:"TestTitle",programName:"LocalOnly",modelName:"PrivateModel",questionAt:now,nativeProject:"SecretProject")
                let before=sent.count
                store.deliverToPhones([Notice(job:item,milestone:nil)])
                precondition(sent.count==before+1 && sent.last?["title"]==title && sent.last?["body"]==body)
            }
        }
        job.phase = .running
        store.deliverToPhones([Notice(job:job,milestone:nil),Notice(job:job,milestone:25)])
        deliver.remove()
        store.deliverToPhones(events)
        precondition(!deliver.enabled && fake.saved.isEmpty && sent.count==17)
        print("PASS · Bark disabled by default, lock confirmation, 16 allowlisted messages, no progress, removal (mock only)")
        // 模拟手机，任何网络请求都必须经过下面的本地接收端。
        do {
            let scope=suite+".sounds"
            let prefs=UserDefaults(suiteName:scope)!
            defer {prefs.removePersistentDomain(forName:scope)}
            let vault=FakeVault()
            var sent=[[String:String]]()
            var receipt:((BarkPush.Reply)->Void)?
            func makeChannel()->SystemDelivery {
                SystemDelivery(defaults:prefs,vault:vault) { request,n,complete in
                    precondition(n==1 && request.httpMethod=="POST" && request.url==BarkPush.endpoint)
                    let payload=try! JSONDecoder().decode([String:String].self,from:request.httpBody!)
                    precondition(Set(payload.keys)==Set(["title","body","level","device_key","sound","group"]))
                    precondition(payload["level"]=="active" && payload["group"]=="任务岛")
                    sent.append(payload)
                    receipt=complete
                }
            }
            let delivery=makeChannel()
            let key=UUID().uuidString
            delivery.audition("chime")
            precondition(sent.isEmpty && delivery.save([key]) && !delivery.confirmed)
            precondition(Set(BarkSounds.catalog.map(\.id)).count==32)
            for tone in BarkSounds.catalog {
                delivery.audition(tone.id)
                precondition(delivery.auditioning && sent.last?["sound"]==tone.id && sent.last?["title"]=="铃声试听")
                delivery.audition(tone.id)
                delivery.test()
                receipt?(.accepted)
                precondition(!delivery.auditioning && !delivery.confirmed && !delivery.enabled && delivery.acceptedTest==nil)
            }
            for bad in ["","../file","file:///tmp/a","x?y","a\nb",key,"YOUR_KEY","test.wav","https://example.invalid"] {
                delivery.audition(bad)
                precondition(BarkSounds.validName(bad)==nil)
            }
            precondition(sent.count==32 && delivery.sounds.sound(.complete)=="minuet")
            delivery.test()
            precondition(sent.last?["sound"]=="minuet")
            delivery.audition("glass")
            precondition(sent.count==33)
            receipt?(.accepted)
            let lock=delivery.acceptedTest!
            delivery.audition("夜色.caf")
            receipt?(.rejected)
            precondition(delivery.acceptedTest==lock && sent.last?["sound"]=="夜色" && !delivery.confirmed)
            delivery.confirmLockScreen(lock)
            delivery.setEnabled(true)
            let before=sent.count
            let tones=BarkSounds(saved:["complete":"glass","waiting":"chime","failure":"bell"])
            delivery.saveSounds(tones)
            let restarted=makeChannel()
            precondition(sent.count==before && restarted.enabled && restarted.confirmed && restarted.sounds==tones)
            let editor=NSHostingView(rootView:BarkSoundEditor(channel:restarted))
            let size=editor.fittingSize
            precondition(size.width>=392 && size.height>180)
            let panel=NSWindow(contentRect:CGRect(origin:.zero,size:size),styleMask:.borderless,backing:.buffered,defer:false)
            panel.contentView=editor
            editor.layoutSubtreeIfNeeded()
            RunLoop.main.run(until:Date().addingTimeInterval(0.12))
            let viewImage=editor.bitmapImageRepForCachingDisplay(in:editor.bounds)!
            editor.cacheDisplay(in:editor.bounds,to:viewImage)
            try viewImage.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/iphone-sounds.png"))
            precondition(sent.count==before)
            print("PASS · render saved iPhone sound editor without sending")
            var item=Job(id:"demo-sounds",source:"示例",title:"勿发送标题",phase:.done,start:now-8,updated:now)
            for (phase,expected) in [(Phase.done,"glass"),(.waiting,"chime"),(.failed,"bell"),(.stopped,"bell")] {
                item.phase=phase
                let old=sent.count
                restarted.notify(Notice(job:item,milestone:nil))
                precondition(sent.count==old+1 && sent.last?["sound"]==expected && sent.last?["device_key"]==key)
                precondition(!(sent.last?["body"] ?? "").contains(item.title))
                receipt?(.accepted)
            }
            restarted.saveSounds(BarkSounds(saved:["complete":"silence","waiting":"../no"]))
            precondition(makeChannel().sounds.sound(.waiting)=="silence" && makeChannel().sounds.sound(.failure)=="silence")
            restarted.saveSounds(BarkSounds(saved:["complete":"小风铃.caf"]))
            restarted.test()
            precondition(sent.last?["sound"]=="小风铃")
            receipt?(.accepted)
            restarted.audition("bell")
            restarted.remove()
            receipt?(.accepted)
            precondition(!restarted.enabled && restarted.acceptedTest==nil && !restarted.auditioning && restarted.auditionFeedback.isEmpty)
            print("PASS · Bark 32 sounds, custom CAF, independent preview, lock confirmation, all phases, restart and binding removal")
        }
        try CodexChecks.verify(home:fakeHome)
        try AntigravityChecks.verify(home:fakeHome)
        let damaged=Data([0,1,2])
        defaults.set(damaged,forKey:"watches")
        let recovered=Store(readStorage:defaults,iPhone:deliver)
        precondition(recovered.preferencesIssue)
        recovered.watches=[]
        precondition(defaults.data(forKey:"watches")==damaged)
        print("PASS · unreadable sources preserved")
        NativeChecks.verify()
        print("PILOT CHECKS COMPLETE")
    }
}
