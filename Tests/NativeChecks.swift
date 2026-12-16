// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum NativeChecks {
    static func verify() {
        var muse=ProgramTracker()
        let watchedMuse=Watch(kind:.program,name:"Muse",bundleID:"com.meta.endo",scanNative:true,customScan:true)
        var named=ProgressScan(complete:true,items:[])
        named.chatNames=["win":"测试旁聊"]
        func chat(_ scan:ProgressScan)->TaskSelection? {
            TaskSelection.composer(pid:72,observations:[ProgramObservation(watch:watchedMuse,online:true,authorized:true,reads:[
                ProcessRead(pid:72,launch:1,scan:scan)])])
        }
        precondition(chat(named)==nil)
        named.ready.insert("win")
        precondition(chat(named)?.label=="测试旁聊")
        named.chatNames["other"]="同名"
        precondition(chat(named)==nil)
        func inspect(_ buttons:Set<String>,at time:Double,authorized:Bool=true)->[Job] {
            var scan=ProgressScan(complete:true,items:[])
            ControlSnapshot(window:"mw",buttons:buttons).classify(watchedMuse,scan:&scan)
            return muse.update([ProgramObservation(watch:watchedMuse,online:true,authorized:authorized,reads:[
                ProcessRead(pid:72,launch:1,scan:scan)])],now:time)
        }
        precondition(inspect(["历史任务。已完成。","Stop recording","停止分享"],at:1).isEmpty)
        let firstTasks=inspect(["停止任务：制作海报","制作海报。正在工作。","Draft. Working."],at:2)
        precondition(firstTasks.count==2 && firstTasks.allSatisfy{$0.phase == .running})
        precondition(firstTasks.allSatisfy{$0.nativeWindow=="mw"})
        precondition(ConversationNavigation.preferredWindow(["a","mw"],original:"mw")==1)
        precondition(ConversationNavigation.preferredWindow(["a","b"],original:"mw")==nil)
        precondition(ConversationNavigation.preferredWindow(["a","a"],original:"a")==nil)
        precondition(ConversationNavigation.preferredWindow(["a"],original:nil)==0)
        precondition(ConversationNavigation.preferredWindow([],original:nil)==nil)
        let secondTasks=inspect(["制作海报。等你处理。","Draft. Failed."],at:3)
        precondition(secondTasks.filter(\.needsInput).count==1)
        precondition(secondTasks.filter{$0.phase == .waiting}.count==1 && secondTasks.filter{$0.phase == .failed}.count==1)
        let endTasks=inspect(["制作海报。已完成。","Draft. Failed."],at:4)
        precondition(endTasks.count==2 && endTasks.filter{$0.phase == .done}.count==1)
        let nextTasks=inspect(["Stop task: Draft","制作海报。已完成。"],at:5)
        precondition(nextTasks.count==3 && nextTasks.filter{$0.phase == .running}.count==1)
        precondition(inspect(["Draft. Stopped."],at:6).filter{$0.phase == .stopped}.count==1)
        precondition(inspect(["Stop task"],at:7).contains{$0.phase == .running})
        _=inspect(["发消息给Muse"],at:8)
        precondition(inspect(["Send message to Muse"],at:9).filter{$0.phase == .done}.count==2)
        precondition(inspect(["Stop task"],at:10,authorized:false).isEmpty)
        precondition(muse.states[watchedMuse.id]?.contains("辅助功能")==true)
        print("PASS · Muse, EN/ZH, mixed controls, historical results, simultaneous runs, approval, failed, canceled, continued and permissions")
        do {
            var monitor=ProgramTracker(),events=Changes(now:0)
            func sample(_ time:Double,_ buttons:Set<String> = [],_ name:String?=nil,
                        complete:Bool=true,online:Bool=true,window:String="m")->[Job] {
                var controls=ControlSnapshot(window:window,buttons:buttons)
                controls.museChatName=name
                var scan=ProgressScan(complete:complete,items:[])
                controls.classify(watchedMuse,scan:&scan)
                let read=ProcessRead(pid:77,launch:1,scan:scan)
                return monitor.update([ProgramObservation(watch:watchedMuse,online:online,authorized:true,
                                                        reads:online ? [read] : [])],now:time)
            }
            let initial=sample(1,["Assistant 正在输入"])
            precondition(initial.count==1 && initial[0].phase == .running && events.poll(initial,milestones:false).isEmpty)
            for i in 2...4 {precondition(sample(Double(i),complete:false).first?.phase == .running)}
            for i in 5...6 {precondition(sample(Double(i)).first?.id==initial[0].id)}
            let lost=sample(7)
            precondition(lost.isEmpty && events.poll(lost,milestones:false).isEmpty)
            precondition(monitor.states[watchedMuse.id]?.contains("暂不可读")==true)
            precondition(sample(8,["发消息给Muse"],window:"other").isEmpty)
            precondition(sample(9,["发消息给Muse"]).isEmpty)
            precondition(sample(10,complete:false).isEmpty)
            precondition(sample(11,["发消息给Muse"]).isEmpty)
            let recovered=sample(12,["发消息给Muse"])
            precondition(recovered.count==1 && recovered[0].phase == .done && recovered[0].id==initial[0].id)
            precondition(events.poll(recovered,milestones:false).count==1)
            precondition(events.poll(sample(13,["发消息给Muse"]),milestones:false).isEmpty)
            monitor=ProgramTracker()
            let realApproval=sample(14,["正在等待批准"],"任务甲")
            precondition(realApproval.first?.phase == .waiting)
            precondition(sample(15,["正在等待批准"],"任务甲").first?.phase == .waiting)
            precondition(sample(16,["发消息给Muse"],"任务甲").first?.phase == .waiting)
            precondition(sample(17,["发消息给Muse"],"任务甲").first?.phase == .done)
            precondition(sample(18,["停止任务"],"任务甲").contains{$0.phase == .running && $0.id != realApproval[0].id})
            monitor=ProgramTracker()
            let original=sample(20,["停止任务"],"任务甲")[0]
            for t in 21...23 {_=sample(Double(t))}
            precondition(sample(24,["发消息给Muse"],"任务乙").isEmpty)
            precondition(sample(25,["发消息给Muse"],"任务乙").isEmpty)
            let other=sample(26,["停止任务"],"任务乙")
            precondition(other.count==1 && other[0].id != original.id && other[0].phase == .running)
            precondition(sample(27,online:false).isEmpty)
            monitor=ProgramTracker()
            let stopped=sample(31,["停止任务"])[0]
            for t in 32...34 {_=sample(Double(t))}
            precondition(sample(65,["发消息给Muse"]).isEmpty && sample(66,["发消息给Muse"]).isEmpty)
            let fresh=sample(67,["停止任务"])
            precondition(fresh.count==1 && fresh[0].id != stopped.id)
            monitor.resolve(fresh[0].id,phase:.done,now:68)
            _=sample(69,["发消息给Muse"])
            _=sample(70,["发消息给Muse"])
            let restart=sample(71,["停止任务"])
            precondition(restart.count==2 && restart.contains{$0.id != fresh[0].id && $0.phase == .running})
            print("PASS · Muse lost signals stay silent, real approvals resolve, delayed same-window recovery once, no stale cross-chat results")
        }
        do {
            var turns=ProgramTracker(),test=AppProbe(since:11)
            func frame(_ attrs:[String],typing:Bool=false,complete:Bool=true,at now:Double)->[Job] {
                var view=ControlSnapshot(window:"side")
                view.recordMuseButton(attrs)
                if typing {view.museTyping=MuseSignals.isTyping("Assistant 正在输入")}
                var scan=ProgressScan(complete:complete,items:[])
                view.classify(watchedMuse,scan:&scan)
                precondition(scan.items.allSatisfy{$0.title=="Muse 对话"})
                let read=ProcessRead(pid:77,launch:1,scan:scan)
                let jobs=turns.update([ProgramObservation(watch:watchedMuse,online:true,authorized:true,reads:[read])],now:now)
                test.observe(jobs,program:"Muse",now:now)
                return jobs
            }
            let idle=["Message in 生成数字 附加文件"]
            precondition(frame(["消息 附加文件"],at:11).isEmpty)
            precondition(turns.states[watchedMuse.id]?.contains("已连接")==true)
            let first=frame(["Message in 测试用例 附加文件 语音输入一条消息\n停止"],at:12)
            precondition(first.count==1 && first[0].phase == .running && test.sawRunning)
            precondition(first[0].displayName=="测试用例" && first[0].title=="Muse 对话")
            precondition(first[0].nativeWindow=="side")
            let active=frame(["Message in 标题已变 附加文件\n停止"],typing:true,at:13)
            precondition(active.count==1 && active[0].id==first[0].id)
            precondition(frame(idle,typing:true,at:14)[0].phase == .running)
            precondition(frame(idle,complete:false,at:15)[0].phase == .running)
            precondition(frame(idle,at:16)[0].phase == .running)
            let finished=frame(idle,at:17)[0]
            precondition(finished.phase == .done && test.outcome == .done && finished.displayName=="生成数字")
            precondition(MuseSignals.chatName(["消息 附加文件"])=="主聊天")
            precondition(MuseSignals.chatName(["Message in #ABCD 附加文件"])==nil)
            precondition(MuseSignals.chatName(["Message in 密码测试 附加文件"])==nil)
            precondition(frame(["Message in demo Attach files","Stop"],at:18).filter{$0.phase == .running}.count==1)
            precondition(MuseSignals.composerRunning(["消息 附加文件\n停止"])==true)
            precondition(MuseSignals.composerRunning(["停止分享","停止"])==nil)
            precondition(MuseSignals.composerRunning(["Message in 停止 附加文件"])==false)
            precondition(MuseSignals.composerRunning(["消息 附加文件\n停止录音"])==false)
            precondition(MuseSignals.composerRunning(["Message in "+String(repeating:"字",count:300)+" 附加文件\n停止"])==true)
            precondition(!MuseSignals.isTyping("这里是 Assistant 正在输入") && MuseSignals.isTyping("Assistant is typing"))
            print("PASS · Muse real control replay, typing, inline stop, separate stop, title change, incomplete reads, probe and resume")
        }
        do {
            let uuid=UUID()
            var item=Job(id:"agi-0-123-"+uuid.uuidString,source:"Antigravity",title:"项目任务",phase:.running,start:1,updated:1)
            func result(_ role:String,_ sidebar:Bool,_ label:String,_ id:String="")->Int {
                ConversationNavigation.rank(item,role:role,sidebar:sidebar,links:[id],labels:[label])
            }
            precondition(result("AXLink",false,"其他","chat/"+uuid.uuidString)==0)
            precondition(result("AXLink",true,"其他","chat/"+uuid.uuidString)==2)
            precondition(result("AXButton",true,"项目任务")==1 && result("AXButton",false,"项目任务")==0)
            precondition(result("AXTextField",true,"项目任务")==0)
            item.phase = .done
            item.navigationHash=Job.titleHash("项目任务需要完整匹配")
            precondition(result("AXRow",true,"项目任务")==0 && result("AXRow",true,"项目任务需要完整匹配")==1)
            print("PASS · running and done source route, stable ID, full title only, no editor or unrelated button")
        }
        do {
            let dsh=AIProgram.dsh.name
            let name="列出1到40的整数"
            let job=Job(id:"dsh-1-"+UUID().uuidString,source:dsh,title:name,phase:.done,start:1,updated:2,navigationHash:Job.titleHash(name))
            precondition(DeepSeekNavigation.accepts(job) && DeepSeekNavigation.link.absoluteString=="dsh://open")
            precondition(!DeepSeekNavigation.accepts(Job(id:"manual",source:"手动",title:dsh,phase:.done,start:1,updated:2)))
            var window:[String:Any]=["kCGWindowOwnerPID":Int32(47),"kCGWindowLayer":0,
                "kCGWindowBounds":CGRect(x:0,y:0,width:600,height:440).dictionaryRepresentation]
            precondition(DeepSeekNavigation.usable(window,pid:47) && !DeepSeekNavigation.usable(window,pid:48))
            window["kCGWindowAlpha"]=0.0
            precondition(!DeepSeekNavigation.usable(window,pid:47))
            window["kCGWindowAlpha"]=1.0;window["kCGWindowLayer"]=3
            precondition(!DeepSeekNavigation.usable(window,pid:47))
            print("PASS · DSH explicit reopen URL, visible standard window required; exclude overlays and other processes")
            let rows=[" 刚刚"," 1分钟"," 18分钟"," 2小时前"," 1天"," 09:50"," 昨天"]
            for suffix in rows {
                let row=name+suffix
                precondition(ConversationNavigation.rank(job,role:"AXRow",sidebar:true,links:[],labels:[row])==1)
                let selection=TaskSelection(program:dsh,links:[],label:row)
                precondition(selection.match([job])==job && selection.match([job,job])==nil)
                precondition(selection.fingerprint==TaskSelection(program:dsh,links:[],label:name).fingerprint)
            }
            precondition(!ConversationNavigation.namesMatch(job,name+" 第2版"))
            precondition(ConversationNavigation.rank(job,role:"AXRow",sidebar:true,links:[UUID().uuidString],labels:[name])==0)
            var tracker=ProgramTracker()
            func observe(_ name:String,_ time:Double,running:Bool=false)->Job {
                var view=ControlSnapshot(window:"m")
                view.recordMuseButton(["Message in "+name+" 附加文件"+(running ? "\n停止" : "")])
                var scan=ProgressScan(complete:true,items:[])
                view.classify(watchedMuse,scan:&scan)
                return tracker.update([ProgramObservation(watch:watchedMuse,online:true,authorized:true,
                       reads:[ProcessRead(pid:72,launch:1,scan:scan)])],now:time)[0]
            }
            let old="只列出 1 到 40 的整数",final="列出 1 到 40 的整数"
            let first=observe(old,10,running:true)
            _=observe(old,11)
            let completed=observe(old,12)
            let renamed=observe(final,14)
            precondition(first.id==completed.id && completed.phase == .done && renamed.displayName==final)
            precondition(renamed.runKey==completed.runKey && renamed.updated==completed.updated)
            precondition(observe("列出 1 到 41 的整数",15)==renamed)
            precondition(TaskSelection(program:"Muse",links:[],label:final).match([renamed])==renamed)
            precondition(ConversationNavigation.rank(renamed,role:"AXButton",sidebar:true,links:[],labels:[final])==1)
            precondition(!MuseSignals.refinedTitle("只生成报告","生成报告"))
            print("PASS · DSH time labels, conflicting UUID and ambiguous items, Muse delayed rename without a second result")
        }
        var probe=AppProbe(since:100)
        var signal=Job(id:"agi-new",source:"Antigravity",title:"测试",phase:.running,start:101,updated:102)
        let old=Job(id:"agi-old",source:signal.source,title:"历史",phase:.done,start:15,updated:105)
        probe.observe([old],program:"Antigravity",now:106)
        precondition(probe.outcome==nil && !probe.sawRunning)
        probe.observe([signal],program:"Antigravity",now:107)
        precondition(probe.sawRunning && probe.outcome==nil)
        let other=Job(id:"agi-other",source:signal.source,title:"第二个",phase:.done,start:102,updated:108)
        probe.observe([other,signal],program:"Antigravity",now:108)
        precondition(probe.outcome==nil)
        signal.phase = .stopped
        probe.observe([signal],program:"Antigravity",now:109)
        precondition(probe.outcome == .stopped && !probe.sampling(109))
        var instant=AppProbe(since:99)
        instant.observe([other],program:"Antigravity",now:108)
        precondition(!instant.sawRunning && instant.summary(at:104).contains("仅捕捉到结束"))
        var expired=AppProbe(since:40)
        expired.observe([other],program:"Antigravity",now:102)
        precondition(expired.outcome==nil && expired.summary(at:102).contains("未检测到"))
        precondition(!Recognition.primaryActive("Antigravity",rows:[old],now:111))
        precondition(Recognition.primaryActive("Antigravity",rows:[old],now:106))
        print("PASS · probe: stale, parallel session, cancellation, quick turn, timeout, fallback cooldown")
        var controls=ProgramTracker()
        var app=Watch(kind:.program,name:"Example",bundleID:"test.ai",scanNative:true,customScan:true)
        func sampleControls(_ label:String,_ n:Double,win:String="a",complete:Bool=true,bar:Int?=nil)->[Job] {
            var scan=ProgressScan(complete:complete,items:[])
            let snapshot=ControlSnapshot(window:win,buttons:[label],bars:bar.map{[ProgressItem(key:"p",title:"草稿",percent:$0)]} ?? [])
            snapshot.classify(app,scan:&scan)
            return controls.update([ProgramObservation(watch:app,online:true,authorized:true,
                reads:[ProcessRead(pid:18,launch:199,scan:scan)])],now:n)
        }
        precondition(sampleControls("Stop",190).isEmpty)
        precondition(sampleControls("Send",191).isEmpty)
        precondition(sampleControls("Stop",192,win:"other").isEmpty)
        precondition(sampleControls("Stop",193,complete:false).isEmpty)
        precondition(sampleControls("停止 (Esc)",194).first?.phase == .running)
        precondition(sampleControls("停止",195).first?.phase == .running)
        _=sampleControls("发送",196)
        precondition(sampleControls("发送",197).first?.phase == .done)
        controls=ProgramTracker()
        precondition(sampleControls("发送",201).isEmpty)
        let turn=sampleControls("Stop generating (Esc)",202)
        precondition(turn.count==1 && turn.first?.percent==nil)
        precondition(sampleControls("允许一次",202.5)[0].phase == .waiting)
        precondition(sampleControls("停止生成",203)[0].id == turn[0].id)
        let input=sampleControls("提交选择",203.2)[0]
        precondition(input.needsInput && input.phaseLabel=="等你确认")
        precondition(sampleControls("Submit answers",203.3)[0].openedKey==input.openedKey)
        precondition(!sampleControls("停止生成",203.4)[0].needsInput)
        print("PASS · explicit selection buttons in an active AI window make one confirmation, then resume")
        _=sampleControls("发送",204)
        _=sampleControls("发送",206,complete:false)
        precondition(sampleControls("Send",208)[0].phase == .running)
        precondition(sampleControls("发送",210)[0].phaseLabel=="本轮结束")
        precondition(sampleControls("停止生成",212).count==2)
        for i in 1...3 {_=sampleControls("发送",212+Double(i),win:"other")}
        precondition(sampleControls("发送",218).contains{$0.phase == .waiting})
        app.busyButton="写作中";app.readyButton="继续写"
        precondition(sampleControls("写作中",220,bar:37).contains{$0.percent==37})
        _=sampleControls("继续写",222)
        precondition(sampleControls("继续写",224).filter{$0.phase == .done}.count==2)
        print("PASS Mac · Chinese/English controls, same window, incomplete scan, custom buttons, numeric progress")
        var tracker=ProgramTracker()
        let w=Watch(kind:.program,name:"示例软件",bundleID:"test.desktop",scanNative:true)
        let first=ProgressItem(key:"render",title:"渲染产品演示",percent:68)
        let second=ProgressItem(key:"export",title:"导出预览",percent:24)
        func sample(_ bars:[ProgressItem],complete:Bool=true,online:Bool=true,auth:Bool=true)->[ProgramObservation]{
            [ProgramObservation(watch:w,online:online,authorized:auth,reads:online ? [
                ProcessRead(pid:43,launch:800,scan:ProgressScan(complete:complete,items:bars))
            ] : [])]
        }
        let empty=tracker.update(sample([]),now:900)
        precondition(empty.isEmpty && tracker.states[w.id]!.contains("暂无"))
        let group=ProgramGroup.collect(jobs:[],watches:[w],states:tracker.states,includeIdle:true)
        precondition(group.count==1 && group.first?.running==0)
        let items=tracker.update(sample([first,second]),now:901)
        let render=items.first{$0.title=="渲染产品演示"}!
        let export=items.first{$0.title=="导出预览"}!
        precondition(items.count==2 && render.program==w.name && render.id != export.id)
        let later=tracker.update(sample([second,first]),now:905)
        precondition(later.first(where:{$0.id==render.id})?.percent==68)
        for t in 906...909 {
            let missing=tracker.update(sample([second],complete:false),now:Double(t))
            precondition(missing.allSatisfy{$0.phase == .running})
        }
        for t in 910...912 {_=tracker.update(sample([second]),now:Double(t))}
        let paused=tracker.update(sample([second]),now:913)
        precondition(paused.first(where:{$0.id==render.id})?.phase == .waiting)
        precondition(paused.first(where:{$0.id==export.id})?.phase == .running)
        tracker.resolve(render.id,phase:.done,now:914)
        let next=tracker.update(sample([first,second]),now:915)
        precondition(next.count==3 && next.filter{$0.phase == .done}.count==1)
        tracker.resolve(export.id,phase:.done,now:916)
        let unchanged=tracker.update(sample([first,second]),now:917)
        precondition(unchanged.first(where:{$0.id==export.id})?.phase == .done)
        let progress=ProgressItem(key:"export",title:"导出预览",percent:42)
        let resumed=tracker.update(sample([first,progress]),now:918)
        precondition(resumed.contains{$0.id != export.id && $0.phase == .running && $0.percent==42})
        let ended=tracker.update(sample([],online:false),now:920)
        precondition(ended.filter{$0.phase == .waiting}.count==2)
        precondition(tracker.update(sample([first],auth:false),now:925).isEmpty)
        precondition(ProgramName.normalize("ChatGPT",bundle:"com.openai.codex")=="Codex")
        precondition(ProgramName.normalize("DSH")=="DeepSeek Harness")
        print("PASS · multiple tasks, group membership, stable row identity, idle, partial reads, exit, permission off, and manual confirmation")
    }
}
