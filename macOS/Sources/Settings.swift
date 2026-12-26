import SwiftUI
import AppKit
import ApplicationServices
import UniformTypeIdentifiers

private typealias ViewState<Value> = SwiftUI.State<Value>
struct AddWatch:View {
    @ObservedObject var store:Store
    @ViewState private var type=0
    @ViewState private var program=""
    @ViewState private var name=""
    @ViewState private var issue=""
    @ViewState private var candidate:URL?
    @ViewState private var confirmScope=false
    @ViewState private var editing:Watch?
    @ViewState private var installed=[URL]()
    @ViewState private var softwareQuery=""
    @ViewState private var projectQuery=""
    @ViewState private var projectResults=[URL]()
    @ViewState private var searched=false
    @ViewState private var copyStatus=""
    private func findProjects(){
        let root=store.workspace.resolvingSymlinksInPath()
        let term=projectQuery.trimmingCharacters(in:.whitespacesAndNewlines)
        let folders=(try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:.skipsHiddenFiles)) ?? []
        projectResults=folders.filter { folder in
            guard term.isEmpty || folder.lastPathComponent.localizedCaseInsensitiveContains(term),
                  let info=try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
                  info.isDirectory==true,info.isSymbolicLink==false else {return false}
            return FileManager.default.fileExists(atPath:folder.appendingPathComponent("STATUS.md").path)
        }.sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
        searched=true
    }
    private var projectSearch:some View {
        VStack(alignment:.leading) {
            HStack {
                TextField("按名称查找当前工作区的协作项目",text:$projectQuery).onSubmit(findProjects)
                Button("查找",action:findProjects)
            }
            if searched && projectResults.isEmpty {Text("未找到匹配的协作项目").hint()}
            ForEach(projectResults,id:\.self){folder in
                Button("添加 · "+folder.lastPathComponent){
                    guard folder.resolvingSymlinksInPath().deletingLastPathComponent().path==store.workspace.resolvingSymlinksInPath().path else {return}
                    store.add(Watch(kind:.project,name:folder.lastPathComponent))
                    projectResults=[];searched=false
                }.disabled(store.watches.contains{$0.kind == .project && $0.name==folder.lastPathComponent})
            }
        }.onChange(of:projectQuery){_,_ in projectResults=[];searched=false}
         .onChange(of:store.workspace){_,_ in projectResults=[];searched=false}
    }
    private var matchingApps:[URL] {
        installed.filter{TaskLookup.software($0.deletingPathExtension().lastPathComponent,softwareQuery)}
    }
    func discover() {
        let fm=FileManager.default
        let urls=[URL(fileURLWithPath:"/Applications"),fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
            .flatMap{(try? fm.contentsOfDirectory(at:$0,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []}
        let running=NSWorkspace.shared.runningApplications.filter{$0.activationPolicy == .regular}.compactMap(\.bundleURL)
        installed=Set(urls+running).filter { url in
            guard url.pathExtension=="app",let id=Bundle(url:url)?.bundleIdentifier,id != Bundle.main.bundleIdentifier,
                  AIProgram.identify(id)==nil else {return false}
            let name=url.deletingPathExtension().lastPathComponent
            return DetectionRules.shared.apps.contains{name.localizedCaseInsensitiveContains($0)}
        }.sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
    }
    func addSoftware(){
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[.applicationBundle];panel.directoryURL=URL(fileURLWithPath:"/Applications")
        panel.allowsMultipleSelection=true;panel.prompt="添加并检测"
        if panel.runModal() == .OK {
            for url in panel.urls where !store.addApplication(url) {issue="无法识别该应用，请选择有应用标识的 .app 文件。"}
        }
    }
    func pickRoot(){
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.directoryURL=store.workspace
        panel.message="选 AI 实际使用的工作目录。切换后暂停旧项目，不影响原文件。"
        if panel.runModal() == .OK,let folder=panel.url {candidate=folder}
    }
    var clean:String { String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(60)) }
    var remaining:[Watch] {
        store.watches.filter{$0.kind != .program}
    }
    func checkButton(_ name:String)->some View {
        Button(store.probes[name] == nil ? "自检" : "重测"){store.check(name)}
            .buttonStyle(.plain).foregroundStyle(accent).fixedSize().help("在这个软件里发一条消息，观察真实任务")
    }
    @ViewBuilder func checkLine(_ name:String)->some View {
        if !store.accessOK && store.watches.contains(where:{$0.enabled && $0.usesControls && $0.name==name}) {
            EmptyView()
        } else if let probe=store.probes[name] {
            HStack(alignment:.center,spacing:7) {
                Image(systemName:probe.outcome == .done && probe.sawRunning ? "checkmark.circle.fill" : "waveform.path.ecg")
                    .foregroundStyle(probe.outcome == .done && probe.sawRunning ? Color.mint : accent)
                Text(probe.summary(at:store.now)).font(.system(size:11,weight:.medium)).monospacedDigit()
                    .fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                Button{store.endCheck(name)}label:{Image(systemName:"xmark")}.buttonStyle(.plain).foregroundStyle(sub).help("关闭自检结果")
            }.padding(8).background(accent.opacity(0.09),in:RoundedRectangle(cornerRadius:9))
        }
    }
    func customRow(_ item:Watch)->some View {
        let status=store.programStates[item.id] ?? "正在检测…"
        let group=ProgramGroup(name:item.name,jobs:[],state:status,bundle:item.bundleID)
        return HStack(spacing:10) {
            ProgramIcon(group:group).scaleEffect(1.3).frame(width:28)
            VStack(alignment:.leading,spacing:3) {
                Text(item.name).fontWeight(.semibold)
                Text(item.enabled ? (item.usesControls && !store.accessOK ? "当前版本还未获得权限" : status) : "已暂停").hint()
            }
            Spacer()
            if item.enabled && (!item.usesControls || store.accessOK) {checkButton(item.name)}
            Button("校准"){editing=item}.foregroundStyle(accent).buttonStyle(.plain)
            Toggle("跟进"+item.name,isOn:Binding(get:{item.enabled},set:{value in
                if let i=store.watches.firstIndex(where:{$0.id==item.id}){
                    store.watches[i].enabled=value
                    if value {store.watches[i].scanNative=true;store.check(item.name)} else {store.changed()}
                }
            })).labelsHidden().toggleStyle(.switch).controlSize(.small)
            Button{store.remove(item.id)} label:{Image(systemName:"minus.circle")}.buttonStyle(.plain).help("停止跟进此应用")
        }.padding(.vertical,3)
    }
    func selectFolder(_ app:AIProgram) {
        let dialog=NSOpenPanel()
        dialog.canChooseFiles=false
        dialog.canChooseDirectories=true
        dialog.canCreateDirectories=false
        dialog.directoryURL=store.workspace
        dialog.message="选择 "+app.name+" 实际打开的项目目录。其他软件和协作项目保持不变。"
        dialog.prompt="使用并自检"
        if dialog.runModal() == .OK,let folder=dialog.url {store.useDirectory(folder,for:app)}
    }
    func aiRow(_ app:AIProgram)->some View {
        let source=store.sources(for:app).first(where:{$0.enabled})
        let byProject=app == .codex && store.sources(for:app).isEmpty && store.watches.contains{$0.enabled && $0.kind == .project}
        let on=source != nil || byProject
        let state=source.flatMap{store.programStates[$0.id]} ?? (byProject ? "跟进协作项目" : (on ? "正在连接…" : "未启用"))
        let group=ProgramGroup(name:app.name,jobs:[],state:state,bundle:app.rawValue)
        return VStack(alignment:.leading,spacing:5) {
            HStack(spacing:8) {
                ProgramIcon(group:group).scaleEffect(1.35).frame(width:28)
                VStack(alignment:.leading,spacing:4) {
                    Text(app == .antigravity ? "Antigravity · 反重力" : app.name).fontWeight(.semibold)
                    if let path=source?.workFolder, source?.usesControls != true {
                        Text("目录 · "+URL(fileURLWithPath:path).lastPathComponent).lineLimit(1).font(.caption).help(path)
                    }
                    Text(state).font(.system(size:11)).foregroundStyle(state.contains("不可读") ? amber : sub)
                        .fixedSize(horizontal:false,vertical:true)
                    if app == .orca && on {
                        Text(source?.usesControls == true ? "界面识别只能打开窗口" : "本机 Codex 对话 · 按会话编号跳转").hint()
                    }
                    if app == .dsh && on && !store.accessOK {
                        Text("仅能打开窗口，定位对话需授权。").hint().foregroundStyle(amber)
                    }
                }
                Spacer(minLength:0)
                if on {checkButton(app.name)}
                if let source=source {
                    if app != .codex && !source.usesControls {
                        Menu {
                            Button("选择 "+app.name+" 项目目录…"){selectFolder(app)}
                            if source.workFolder != nil {
                                Button(store.allProjects ? "恢复全部本地项目" : "恢复使用公共工作区"){store.useDirectory(nil,for:app)}
                            }
                        }label:{Image(systemName:"folder")}.menuStyle(.borderlessButton).menuIndicator(.hidden)
                            .fixedSize().foregroundStyle(accent).help("只更改这款 AI 的项目目录")
                    }
                    Button{editing=source}label:{Image(systemName:"slider.horizontal.3")}.buttonStyle(.plain).foregroundStyle(accent).help("识别方式与按钮校准")
                }
                if app == .codex {
                    Button("选择项目"){type=0}.foregroundStyle(accent).buttonStyle(.plain).fixedSize()
                }
                Toggle("跟进"+app.name,isOn:Binding(get:{on},set:{store.setFollow(app,enabled:$0)}))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            // 会话范围单独占一行，避免菜单的固有宽度把侧栏挤出窗口。
            if !store.allProjects,app == .codex,let source,!source.usesControls {
                Picker("会话范围",selection:Binding(get:{
                    source.includeRootThreads==false ? 0 : (source.includeNestedThreads==true ? 2 : 1)
                },set:{mode in
                    for i in store.watches.indices where AIProgram.identify(store.watches[i].bundleID) == .codex {
                        store.watches[i].includeRootThreads=mode>0
                        store.watches[i].includeNestedThreads=mode==2
                    }
                    store.changed()
                })) {
                    Text("整个工作区（含子目录）").tag(2)
                    Text("根目录与所选项目").tag(1)
                    Text("仅所选项目").tag(0)
                }.controlSize(.small).font(.caption).fixedSize().padding(.leading,36)
                 .help("按 Codex 本地会话记录匹配，不遍历项目文件。暂停的项目不自动加入。")
            }
        }.padding(.vertical,5)
    }
    func choose(){
        let panel=NSOpenPanel()
        panel.canChooseFiles=false
        panel.canChooseDirectories=true
        panel.canCreateDirectories=false
        panel.allowsMultipleSelection=true
        panel.directoryURL=store.workspace
        panel.message="选择工作区下有协作打卡的项目文件夹，可多选"
        panel.prompt="添加到任务岛"
        guard panel.runModal() == .OK else {return}
        let urls=panel.urls.map{$0.resolvingSymlinksInPath()}
        guard urls.allSatisfy({$0.deletingLastPathComponent().standardizedFileURL.path==store.workspace.resolvingSymlinksInPath().standardizedFileURL.path && FileManager.default.fileExists(atPath:$0.appendingPathComponent("STATUS.md").path)}) else{
            issue="请选择工作区下有 STATUS.md 的一级项目。其他项目可选「AI 软件」或「手动」。";return
        }
        for folder in urls {store.add(Watch(kind:.project,name:folder.lastPathComponent))}
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                VStack(alignment:.leading,spacing:9) {
                    Picker("来源",selection:$type){
                        Text("项目").tag(0);Text("AI 软件").tag(1);Text("手动").tag(2);Text("脚本").tag(3)
                    }.pickerStyle(.segmented).labelsHidden()
                    if type==0 || (type==1 && !store.allProjects) {
                        HStack {
                            Image(systemName:"folder").foregroundStyle(sub)
                            Text(store.workspace.lastPathComponent).lineLimit(1).help(store.workspace.path)
                            Spacer()
                            Button("更换工作区…",action:pickRoot).buttonStyle(.plain).foregroundStyle(accent)
                        }
                    }
                    if type==0 {
                        Text("跟进协作项目").font(.headline)
                        Text("选择项目文件夹后，自动跟进 Codex、DSH 等在该项目里的打卡任务。Mac 显示打卡任务简称，不读取对话。").hint()
                        projectSearch
                        Button("选择项目文件夹…",action:choose).buttonStyle(Primary())
                    } else if type==1 {
                        HStack {
                            Label(store.allProjects ? "全部本地项目" : "按工作区和所选项目跟进",systemImage:"square.stack.3d.up").fontWeight(.semibold)
                            Spacer()
                            Button(store.allProjects ? "按工作区跟进" : "全部项目"){confirmScope=true}.controlSize(.small)
                        }
                        Text(store.allProjects ? "开启 Orca、Codex、反重力或 DeepSeek 后可跟进各目录的近期会话。" : "切换到全部项目即可跟进分散在不同目录的近期会话。").hint()
                        TextField("搜索 AI 软件，如反重力、DSH、Codex",text:$softwareQuery)
                        HStack {
                            Button(action:addSoftware){Label("添加 AI 软件",systemImage:"plus")}.buttonStyle(Primary())
                            Menu("发现的 AI · \(matchingApps.count)") {
                                ForEach(matchingApps,id:\.self){ url in
                                    Button(url.deletingPathExtension().lastPathComponent){_ = store.addApplication(url)}
                                }
                            }.fixedSize().disabled(matchingApps.isEmpty)
                            Spacer()
                            Button(action:discover){Image(systemName:"arrow.clockwise")}.buttonStyle(.plain).help("重新扫描应用")
                        }
                        Text("添加后在 AI 里发一句话，任务岛会自检 60 秒。").hint()
                        Text("点文件夹选择项目，点滑杆调整识别范围。窗口识别可能包含其他项目。").hint()
                        if !store.accessOK && store.watches.contains(where:{$0.enabled && ($0.usesControls || $0.supplementsControls || AIProgram.identify($0.bundleID) == .dsh)}) {accessButton}
                        ForEach(store.watches.filter{$0.kind == .program && AIProgram.identify($0.bundleID)==nil && TaskLookup.software($0.name,softwareQuery)}){item in
                            customRow(item)
                            if item.enabled {checkLine(item.name)}
                            Divider()
                        }
                        ForEach(AIProgram.allCases.filter{TaskLookup.software($0.name,softwareQuery)},id:\.rawValue) { app in
                            if app != .antigravity {Divider()}
                            aiRow(app)
                            checkLine(app.name)
                        }
                        Text("反重力、Orca 和 DeepSeek 可单独指定目录。会话记录可能包含正文。").hint()
                    } else if type==2 {
                        Picker("所属软件",selection:$program) {
                            Text("独立任务").tag("")
                            ForEach(store.programs.filter{$0.name != "手动" && $0.name != "体验"}){g in
                                Text(g.name).tag(g.name)
                            }
                        }
                        TextField("输入任务名称",text:$name).textFieldStyle(.roundedBorder)
                        Text("从现在开始计时。在任务右侧的菜单里更新进度或标记结果。").hint()
                        Button("新建任务"){if !clean.isEmpty {store.add(Watch(kind:.manual,name:clean,app:program.isEmpty ? nil : program))}}.buttonStyle(Primary()).disabled(clean.isEmpty)
                    } else {
                        Toggle("接收 Skill 和脚本事件",isOn:Binding(get:{store.scripts},set:{store.scripts=$0;store.changed()}))
                        Text("支持 Skill 上报状态和真实百分比。安装包内的 Skills 文件夹附带接入说明与脚本。").hint()
                        if FileManager.default.isExecutableFile(atPath:Locations.root.appendingPathComponent("taskpet").path) {
                        Text("\""+Locations.root.appendingPathComponent("taskpet").path+"\" --app \"终端\" run \"示例\" -- sleep 10").font(.system(size:11,design:.monospaced)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                    if !issue.isEmpty {Text(issue).font(.caption).foregroundStyle(amber)}
                }.card(14)
                if store.watches.contains(where:{$0.kind == .app && $0.scanNative == nil}) {
                    Toggle("读取旧版单项任务进度",isOn:Binding(get:{store.access},set:{store.access=$0;store.changed()}))
                }
                if store.preferencesIssue {Text("来源偏好读写异常，请核对已选来源。").foregroundStyle(amber)}
                HStack {
                    Button("复制故障信息"){
                        let board=NSPasteboard.general
                        board.clearContents()
                        copyStatus=board.setString(store.diagnosticSummary(),forType:.string) ? "已复制，不含路径和标题":"复制失败"
                    }
                    Text(copyStatus.isEmpty ? "不含对话、标题和路径" : copyStatus).hint()
                }
                if !remaining.isEmpty {
                    Text("项目与其他来源 · \(remaining.count)").font(.system(size:13,weight:.semibold)).padding(.top,5)
                }
                ForEach(remaining) { w in
                    HStack(spacing:9) {
                        VStack(alignment:.leading,spacing:4){
                            Text(w.kind == .project && w.name=="任务桌宠" ? "任务岛" : w.name).fontWeight(.medium).help(w.name).lineLimit(1)
                            Text(w.enabled ? store.programStates[w.id] ?? w.detail : "已暂停").hint()
                        }
                        Spacer()
                        if w.kind == .manual && w.phase == .done {
                            Button("继续任务") {
                                store.adjust(w.id,phase:.running)
                                store.selectSoftware("");store.folded.remove(w.app ?? "手动");store.tab=0
                            }.buttonStyle(.plain).foregroundStyle(accent)
                        }
                        if w.kind == .project {
                            Toggle("启用",isOn:Binding(get:{w.enabled},set:{value in
                                if let i=store.watches.firstIndex(where:{$0.id==w.id}) {store.watches[i].enabled=value;store.changed()}
                            })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Button{ store.remove(w.id) } label:{Image(systemName:"minus.circle").foregroundStyle(sub)}
                            .buttonStyle(.plain).help("停止跟进，不影响原任务")
                    }.card()
                }
                if !remaining.isEmpty {Text("移除只会停止跟进，不会关闭软件或删除项目。").hint()}
            }.padding(.horizontal,11).padding(.bottom,12)
        }.onAppear{type=store.addMode;program=store.presetProgram;discover()}.onChange(of:type){_,_ in issue="";name=""}
         .sheet(item:$editing){ watch in Calibration(store:store,watch:watch) }
         .alert(store.allProjects ? "按工作区跟进？" : "跟进全部本地项目？",isPresented:$confirmScope) {
             Button("取消",role:.cancel){}
             Button("切换范围"){store.setAllProjects(!store.allProjects)}
         } message:{Text("将暂停 Orca、Codex、反重力和 DeepSeek 的直接跟进，清除单独目录限制。切换后请重新打开需要的软件开关。协作项目、Muse 和手机设置不变。")}
         .alert("使用新的工作区？",isPresented:Binding(get:{candidate != nil},set:{if !$0 {candidate=nil}})) {
             Button("取消",role:.cancel){}
             Button("切换"){if let url=candidate {store.changeWorkspace(url)}}
         } message:{Text("将暂停旧项目跟进。新工作区为 "+(candidate?.path ?? ""))}
    }
    var accessButton:some View {
        VStack(alignment:.leading,spacing:5) {
            Label("任务岛需要窗口读取权限",systemImage:"hand.raised").font(.system(size:12,weight:.medium)).foregroundStyle(amber)
            Text("在系统设置中允许任务岛读取窗口，即可识别 Muse 任务并定位 DeepSeek 对话。授权后自动重测。").hint()
                .fixedSize(horizontal:false,vertical:true)
            HStack(spacing:16) {
                Button("打开辅助功能设置…"){
                    let options=[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true]
                    if !AXIsProcessTrustedWithOptions(options as CFDictionary),
                       let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"){NSWorkspace.shared.open(url)}
                }
                Button("定位当前版本"){
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }.help("在访达中定位当前运行的任务岛")
            }.buttonStyle(.plain).font(.system(size:12)).foregroundStyle(accent)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(9).background(amber.opacity(0.08),in:RoundedRectangle(cornerRadius:9))
    }
}

private struct Calibration:View {
    @ObservedObject var store:Store
    @Environment(\.dismiss) var dismiss
    @ViewState var watch:Watch
    var body:some View {
        VStack(alignment:.leading,spacing:13){
            Text(watch.name+" · 识别方式").font(.headline)
                .onAppear {
                    if watch.bundleID==AIProgram.orca.rawValue && watch.fallbackControls==nil {
                        watch.customScan=false;watch.scanNative=false;watch.fallbackControls=false
                    }
                }
            if AIProgram.identify(watch.bundleID) != nil {
                if !watch.usesControls {
                    Toggle("没有活动记录时自动补检窗口",isOn:Binding(get:{watch.fallbackControls==true},set:{watch.fallbackControls=$0}))
                    Text("需辅助功能权限。只检测这个软件的按钮和进度条，可能包含其他项目窗口。").hint()
                }
                Toggle("使用界面识别，暂停该软件的本地会话读取",isOn:Binding(get:{watch.usesControls},set:{watch.customScan=$0;watch.scanNative=$0}))
            }
            Text("填入软件中实际出现的按钮文字，留空使用中英文默认规则。连续两次看到当前窗口恢复发送按钮后，才会提示本轮结束。").hint()
            TextField("生成时的按钮，如 停止生成",text:Binding(get:{watch.busyButton ?? ""},set:{watch.busyButton=String($0.prefix(60))}))
            TextField("空闲时的按钮，如 发送消息",text:Binding(get:{watch.readyButton ?? ""},set:{watch.readyButton=String($0.prefix(60))}))
            HStack{
                Spacer()
                Button("取消"){dismiss()}
                Button("保存并检测"){
                    if let i=store.watches.firstIndex(where:{$0.id==watch.id}) {
                        if AIProgram.identify(watch.bundleID)==nil {watch.scanNative=true}
                        store.watches[i]=watch
                        if watch.enabled {store.check(ProgramName.normalize(watch.name,bundle:watch.bundleID))} else {store.changed()}
                    }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:365).preferredColorScheme(.dark)
    }
}

struct CodeImage:View {
    let value:String
    @ViewState private var cached:NSImage?
    var body:some View {
        Group {
            if let cached {Image(nsImage:cached).interpolation(.none).resizable().scaledToFit()}
            else { Text("二维码不可用，\n请复制下方内容").font(.system(size:12)).foregroundStyle(islandBase) }
        }.frame(width:123,height:123).padding(8).background(.white,in:RoundedRectangle(cornerRadius:8))
         .onChange(of:value,initial:true){_,v in cached=qr(v)}
    }
}

enum PhoneStep:Int,CaseIterable {
    case install=1,subscribe,verify
    var title:String {
        switch self {
        case .install:return "安装 ntfy"
        case .subscribe:return "手机订阅"
        case .verify:return "锁屏测试"
        }
    }
}

private struct PhoneDeliveryStatus:View {
    @ObservedObject var channel:SystemDelivery
    @ObservedObject var iPhone:SystemDelivery
    let ntfy:Bool
    var body:some View {
        HStack(spacing:6) {
            Image(systemName:"bell").foregroundStyle(sub)
            let active=[iPhone.enabled ? "Bark" : nil,channel.enabled ? "WxPusher" : nil,ntfy ? "ntfy" : nil].compactMap{$0}
            Text(active.isEmpty ? "自动提醒已关闭" : "自动提醒已开 · "+active.joined(separator:"、"))
                .foregroundStyle(active.isEmpty ? sub : mint)
            Spacer(minLength:0)
            if active.count>1 {Text("可能重复提醒").foregroundStyle(amber)}
        }.font(.system(size:11.5,weight:.medium)).lineLimit(2).padding(.horizontal,6)
    }
}

struct PhoneView:View {
    @ObservedObject var store:Store
    @ViewState private var googlePlay=false
    @ViewState private var showBarkGuide=false
    @ViewState private var step:PhoneStep
    init(store:Store,initial:PhoneStep?=nil) {
        self.store=store
        _step=ViewState(initialValue:initial ?? (store.push ? .verify : .install))
    }
    var ios:Bool {store.phoneDevice == .ios}
    var useGooglePlay:Bool {store.phoneDevice == .android && googlePlay}
    var storeURL:String {
        ios ? "https://apps.apple.com/cn/app/ntfy/id1625396347" : (useGooglePlay ? "https://play.google.com/store/apps/details?id=io.heckel.ntfy" : "https://f-droid.org/packages/io.heckel.ntfy/")
    }
    var qrValue:String {step == .install ? storeURL : (ios ? store.topic : "ntfy://ntfy.sh/"+store.topic)}
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10){
                HStack(spacing:6) {
                    Picker("连接方式",selection:$store.phoneMode) {
                        Text("iPhone").tag(3);Text("系统推送").tag(2);Text("ntfy").tag(0);Text("实时看板").tag(1)
                    }.pickerStyle(.segmented).labelsHidden()
                    Spacer(minLength:0)
                    if store.phoneMode==3 {
                        Button {showBarkGuide=true} label:{
                            Label("使用教程",systemImage:"book").font(.system(size:12,weight:.medium))
                        }.buttonStyle(.plain).foregroundStyle(accent)
                         .accessibilityLabel("Bark 使用教程")
                         .sheet(isPresented:$showBarkGuide){BarkGuide()}
                    } else if store.phoneMode==0 {
                        Picker("手机系统",selection:$store.phoneDevice) {
                            ForEach(PhoneDevice.allCases,id:\.self) {Text($0.rawValue).tag($0)}
                        }.pickerStyle(.menu).fixedSize().labelsHidden().help("切换手机指引，保留当前订阅名")
                    }
                }.controlSize(.small)
                PhoneDeliveryStatus(channel:store.systemDelivery,iPhone:store.iPhoneDelivery,ntfy:store.push)
                if store.phoneMode==3 {
                    IPhoneSetup(channel:store.iPhoneDelivery,steps:$store.steps,showGuide:$showBarkGuide)
                } else if store.phoneMode==2 {
                    SystemPushSetup(channel:store.systemDelivery,steps:$store.steps,ntfyEnabled:store.push)
                } else if store.phoneMode==0 {
                    VStack(alignment:.leading,spacing:10) {
                        stepPicker
                        if step == .verify {
                            PhoneGuide(device:store.phoneDevice)
                        } else {
                            pairing
                        }
                        SubscriptionControls(store:store,step:$step)
                    }.card()
                    pushControls
                    Text("ntfy.sh 会接收任务编号、状态和用时。订阅名请保密，Mac 需联网且唤醒。").hint()
                } else {
                    VStack(alignment:.leading,spacing:10) {
                        Label("用浏览器看所有任务",systemImage:"safari").font(.system(size:12,weight:.semibold))
                        Text("连接同一 Wi-Fi 后扫码。点一项可单独跟进，每 3 秒更新。看板不发送锁屏提醒。").hint()
                        if let url=store.localURL {
                            CodeImage(value:url).frame(maxWidth:.infinity)
                            Toggle("在手机网页显示任务名和来源",isOn:$store.shareNames)
                            DisclosureGroup("无法扫码？复制当前链接") {
                                Text(url).font(.system(size:11,design:.monospaced)).textSelection(.enabled).padding(.top,6)
                            }.font(.caption)
                        }
                        Button(store.localURL != nil || store.asking ? "关闭看板" : "开启并显示二维码"){store.toggleBoard()}.buttonStyle(Primary())
                        if !store.localMessage.isEmpty {Text(store.localMessage).hint()}
                    }.card()
                    Text("仅在可信网络中开启。看板使用明文 HTTP，持有链接的人可以查看。关闭看板后，链接立即失效。").hint()
                }
            }.padding(.horizontal,11).padding(.bottom,12)
        }
    }
    private var stepPicker:some View {
        HStack(spacing:5) {
            ForEach(PhoneStep.allCases,id:\.self){item in
                let selected=step==item
                Button {step=item} label:{
                    HStack(spacing:5) {
                        Text(String(item.rawValue)).font(.system(size:10,weight:.bold,design:.rounded))
                            .foregroundStyle(selected ? islandBase : sub)
                            .frame(width:16,height:16).background(selected ? accent : controlFill,in:Circle())
                        Text(item.title).font(.system(size:12,weight:.semibold))
                            .foregroundStyle(selected ? ink : sub).lineLimit(1).minimumScaleFactor(0.85)
                    }.frame(maxWidth:.infinity).frame(height:29)
                     .background(accent.opacity(selected ? 0.13 : 0),in:RoundedRectangle(cornerRadius:8))
                     .contentShape(Rectangle())
                }.buttonStyle(IslandRowStyle(radius:8))
                 .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
    private var pairing:some View {
        HStack(spacing:13){
            CodeImage(value:qrValue).frame(width:139,height:139)
            VStack(alignment:.leading,spacing:8) {
                if step == .install {
                    if !ios && store.phoneDevice != .huawei {
                        Picker("安装方式",selection:$googlePlay) {
                            Text("F-Droid").tag(false);Text("Google Play").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    }
                    Text(ios ? "扫码从 App Store 安装 ntfy，首次打开时允许通知。"
                         : (useGooglePlay ? "扫码从 Google Play 安装 ntfy，打开后允许通知。"
                            : "支持安卓应用的手机可扫码打开 F-Droid，点 Download APK 安装 ntfy，打开后允许通知。")).hint()
                    Button("已安装，去订阅"){step = .subscribe}.buttonStyle(Primary())
                    Button("已订阅，直接测试"){step = .verify}.buttonStyle(.plain).foregroundStyle(accent)
                } else {
                    Text(ios ? "在 ntfy 点 ＋，填入下方订阅名，保留默认服务器 ntfy.sh，点订阅。左侧码可用来复制名称。"
                         : "用相机扫码打开 ntfy，确认订阅。也可在 ntfy 点 ＋，填入下方订阅名，服务器用 ntfy.sh。").hint()
                    Text("多台手机可用同一个订阅名。").hint()
                    Button("已订阅，去测试"){step = .verify}.buttonStyle(Primary())
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private var pushControls:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:8) {
                Toggle("ntfy 推送",isOn:$store.push).toggleStyle(.switch).controlSize(.small)
                    .font(.system(size:13,weight:.semibold))
                Spacer(minLength:0)
                Button(store.testingPhone ? "发送中…" : "发送一条测试"){
                    step = .verify
                    store.testPhone()
                }.buttonStyle(Primary()).disabled(store.testingPhone)
            }
            if !store.phoneMessage.isEmpty {
                Text(store.phoneMessage).font(.system(size:11,weight:.medium)).foregroundStyle(accent)
                    .fixedSize(horizontal:false,vertical:true)
            } else {
                Text(store.push ? "完成、失败、待处理用高优先级提醒。手机回到桌面并锁屏，再点「测试通知」。"
                                 : "手机订阅后，先锁屏再发一条测试。测试不会打开自动提醒。").hint()
            }
            if let receipt=store.acceptedPhoneTest {
                LockScreenCheck(wx:false,enabled:store.push).id(receipt)
            }
            Toggle("另提醒 25%、50%、75% 进度",isOn:$store.steps)
                .controlSize(.small).disabled(!store.push && !store.showPet)
        }.card()
    }
}

private struct PhoneGuide:View {
    let device:PhoneDevice
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            switch device {
            case .huawei:
                tip("bell.badge","只在 ntfy 里看得到","设置 → 通知和状态栏 → ntfy，打开允许通知、锁屏和横幅。也可长按 ntfy 图标，进入应用信息 → 通知管理。")
                tip("speaker.wave.2","没有声音","检查「高优先级」和「默认」通知类别，关闭静默、选择铃声。检查通知音量、免打扰和 ntfy 订阅页的铃铛。")
                tip("moon","只有打开应用才收到","在「应用启动管理」中允许 ntfy 后台活动。仍无通知时，可切到「系统推送」试用华为通道。")
            case .android:
                tip("bell.badge","允许锁屏通知","长按 ntfy 图标，打开应用信息 → 通知。允许通知及锁屏显示。")
                tip("speaker.wave.2","检查通知类别","在「高优先级」和「默认」中开启声音、弹出提醒。检查通知音量及勿扰模式。")
                tip("moon","打开应用才收到","请检查 ntfy 的后台运行和省电限制。")
            case .ios:
                tip("bell.badge","打开通知","设置 → 通知 → ntfy，打开「允许通知」，勾选锁定屏幕、通知中心和横幅，并开启声音。")
                tip("speaker.wave.2","检查静音与专注模式","检查静音开关和提醒音量。使用专注模式时，允许 ntfy 的通知。")
                tip("iphone","只有打开应用才看到","先确认手机已订阅当前名称。可在 ntfy 里重新订阅同名主题，或切到「系统推送」测试另一通道。")
            }
        }.padding(.horizontal,3)
    }
    private func tip(_ icon:String,_ title:String,_ detail:String)->some View {
        HStack(alignment:.top,spacing:8) {
            Image(systemName:icon).font(.system(size:12,weight:.medium)).foregroundStyle(accent).frame(width:17,height:16)
            VStack(alignment:.leading,spacing:3) {
                Text(title).font(.system(size:12,weight:.semibold))
                Text(detail).hint()
            }
        }
    }
}

struct SubscriptionControls:View {
    @ObservedObject var store:Store
    @Binding var step:PhoneStep
    @ViewState private var confirm=false
    @ViewState private var copied:Bool?
    @ViewState private var attempt=0

    // 两种手机都复制纯订阅名，安卓二维码使用的链接只用于扫码。
    static func copy(_ topic:String,to pasteboard:NSPasteboard = .general)->Bool {
        pasteboard.clearContents()
        return pasteboard.setString(topic,forType:.string)
    }

    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:10) {
                Text("订阅名").fontWeight(.medium)
                if step != .subscribe {
                    Button("查看"){step = .subscribe}.foregroundStyle(accent)
                }
                Spacer(minLength:0)
                Button {
                    copied=Self.copy(store.topic)
                    if copied==false {step = .subscribe}
                    attempt+=1
                } label:{
                    Label(copied==true ? "已复制" : "复制",systemImage:copied==true ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied==true ? mint : accent)
                }.help("复制订阅名到剪贴板")
                Divider().frame(height:13)
                Button {confirm=true} label:{
                    Label("更换",systemImage:"arrow.triangle.2.circlepath").foregroundStyle(accent)
                }.help("生成新的随机订阅名")
            }.buttonStyle(.plain).frame(height:20)
            if step == .subscribe {
                Text(store.topic).font(.system(size:12,design:.monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true)
            }
            if copied==false {Text("复制失败，请选中订阅名手动复制。").hint()}
        }.padding(.horizontal,10).padding(.vertical,7)
         .background(islandBase.opacity(0.46),in:RoundedRectangle(cornerRadius:9))
         .task(id:attempt) {
             guard copied==true else {return}
             do {try await Task.sleep(for:.seconds(2))} catch {return}
             copied=nil
         }
         .alert("更换订阅名？",isPresented:$confirm) {
             Button("取消",role:.cancel){}
             Button("确认更换",role:.destructive){
                 copied=nil
                 store.newTopic()
                 step = .subscribe
             }
         } message:{
             Text("将生成新的随机订阅名并暂停手机推送。请在手机上重新订阅，再开启提醒。")
         }
    }
}

// 接收端没有提供送达回执。这里只记录用户对本次测试的观察，不自动开启推送。
private struct LockScreenCheck:View {
    let wx:Bool
    let enabled:Bool
    enum Outcome:String,CaseIterable {
        case received="锁屏有声", silent="弹出无声", inApp="仅应用内", missing="消息列表也没有"
    }
    @ViewState private var result:Outcome?
    private var guidance:String {
        switch result {
        case .received:
            return enabled ? "本次锁屏验证通过，自动提醒已开启。" : "本次锁屏验证通过。需要接收真实任务时，请开启"+(wx ? "下方的「自动提醒」。" : "上方的「ntfy 推送」。")
        case .silent:
            return "检查手机响铃模式和通知音量。进入应用通知类别，关闭静默并选择有声铃声。"
        case .inApp:
            return (wx ? "华为安卓版在「我的 → 通知提醒 → 推送通道和铃声」查看生效通道。若已显示「华为系统推送」，请检查系统通知类别。" : "检查订阅铃铛与后台运行权限。") +
                "在手机系统中允许锁屏和横幅，关闭静默通知。"
        case .missing:
            return wx ? "请先下拉刷新消息列表，核对这次的测试时间。仍没有时检查手机账号和 Mac 绑定。「发送测试消息」会先打开引导页，请核对最后的发送结果。" : "核对 ntfy 服务器和完整订阅名，确认手机联网，回到订阅页刷新。"
        case nil:return "请选择本次实际结果。服务受理不能确认手机是否响铃。"
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text("手机实际表现").font(.system(size:12,weight:.semibold))
                Spacer()
                Menu(result?.rawValue ?? "选择结果") {
                    ForEach(Outcome.allCases,id:\.rawValue) {item in
                        Button(item.rawValue){result=item}
                    }
                }.fixedSize().controlSize(.small)
            }
            Text(guidance).hint().fixedSize(horizontal:false,vertical:true)
        }
    }
}

// 教程只展示静态示意，不接触剪贴板、绑定和发送接口。
struct BarkGuide:View {
    @Environment(\.dismiss) private var dismiss
    static let size=CGSize(width:432,height:464)
    private func step<Content:View>(_ number:Int,_ title:String,@ViewBuilder content:()->Content)->some View {
        HStack(alignment:.top,spacing:11) {
            Text(String(number)).font(.system(size:12,weight:.bold,design:.rounded))
                .foregroundStyle(accent).frame(width:23,height:23)
                .background(accent.opacity(0.13),in:Circle())
            VStack(alignment:.leading,spacing:5) {
                Text(title).font(.system(size:13,weight:.semibold)).foregroundStyle(ink)
                content()
            }.padding(.top,2).frame(maxWidth:.infinity,alignment:.leading)
        }.fixedSize(horizontal:false,vertical:true)
    }
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Text("Bark 使用教程").font(.system(size:17,weight:.semibold)).foregroundStyle(ink)
                Spacer()
                Button("关闭"){dismiss()}.keyboardShortcut(.cancelAction).controlSize(.small)
            }.padding(.horizontal,20).frame(height:51)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:15) {
                    step(1,"在 iPhone 上允许通知") {
                        Text("扫码安装 Bark。首页若显示「通知权限未开启」，点「去开启」。在 iPhone 设置 → 通知 → Bark 打开「允许通知」，勾选锁定屏幕和横幅，开启声音。")
                    }
                    step(2,"回到 Bark，复制设备码") {
                        Text("YOUR_KEY 是占位符。若一直显示，请检查网络和通知权限。").foregroundStyle(amber)
                        Text("设备码出现后，点「复制」右侧的下箭头，选「复制Key」。")
                        HStack(spacing:10) {
                            HStack(spacing:0) {
                                Text("复制").padding(.horizontal,14)
                                Image(systemName:"chevron.down").font(.system(size:12,weight:.bold))
                                    .frame(width:34,height:27).foregroundStyle(islandBase).background(accent)
                            }.background(controlFill).clipShape(RoundedRectangle(cornerRadius:7))
                            Image(systemName:"arrow.right").foregroundStyle(sub)
                            Label("复制Key",systemImage:"key").fontWeight(.medium).foregroundStyle(accent)
                        }.padding(.vertical,2).accessibilityElement(children:.ignore)
                         .accessibilityLabel("点复制右边的下箭头，选择复制 Key")
                    }
                    step(3,"在 Mac 上保存设备码") {
                        Text("点「粘贴」或手动输入设备码，再点「保存到本机」。不要粘贴整条示例命令，也不要分享设备码。")
                    }
                    step(4,"先锁屏测试，再开启自动提醒") {
                        Text("iPhone 锁屏后，在 Mac 点「发送一条锁屏测试」。收到后点「我在锁屏看到了这条测试」，再开「自动提醒」。")
                        Text("已绑定后，点「iPhone 铃声」可按任务状态选声音。点试听只发送一条试听通知，点保存才会生效。")
                        Text("在「锁屏显示」选择「软件和项目」，即可按软件区分不同项目的提醒。")
                        Text("「已受理」只说明服务收到了请求。没收到请查看排查说明。").foregroundStyle(accent)
                    }
                }.font(.system(size:12)).lineSpacing(2).foregroundStyle(sub)
                    .padding(.horizontal,19).padding(.vertical,15)
            }
        }.frame(width:Self.size.width,height:Self.size.height)
         .background(Color(red:0.115,green:0.116,blue:0.14)).preferredColorScheme(.dark)
    }
}

struct BarkSoundEditor:View {
    @ObservedObject var channel:SystemDelivery
    @Environment(\.dismiss) private var dismiss
    @ViewState private var modes:[String:String]
    @ViewState private var names:[String:String]
    private static let custom="*"
    init(channel:SystemDelivery) {
        self.channel=channel
        let saved=channel.sounds.choices
        _names=SwiftUI.State(initialValue:saved.filter { pair in !BarkSounds.catalog.contains(where:{$0.id==pair.value}) })
        _modes=SwiftUI.State(initialValue:saved.mapValues { value in
            BarkSounds.catalog.contains(where:{$0.id==value}) ? value : Self.custom
        })
    }
    private func mode(_ cue:BarkCue)->String {
        modes[cue.rawValue] ?? (cue == .complete ? BarkSounds.fallback : "")
    }
    private func resolved(_ cue:BarkCue)->String? {
        let id=mode(cue)
        if id.isEmpty && cue != .complete {return resolved(.complete)}
        return BarkSounds.validName(id==Self.custom ? names[cue.rawValue] ?? "" : id)
    }
    private var usesCustom:Bool {modes.values.contains(Self.custom)}
    private func save() {
        var choices=[String:String]()
        for cue in BarkCue.allCases where !mode(cue).isEmpty {
            guard let value=resolved(cue) else {return}
            choices[cue.rawValue]=value
        }
        channel.saveSounds(BarkSounds(saved:choices))
        dismiss()
    }
    @ViewBuilder private func row(_ cue:BarkCue)->some View {
        HStack(spacing:10) {
            Text(cue.title).frame(width:72,alignment:.leading)
            Picker(cue.title,selection:Binding(get:{mode(cue)},set:{modes[cue.rawValue]=$0})) {
                if cue != .complete {Text("跟随完成铃声").tag("")}
                ForEach(BarkSounds.catalog.prefix(7),id:\.id) { item in Text(item.name).tag(item.id) }
                Divider()
                Text("自定义名称…").tag(Self.custom)
                Divider()
                ForEach(BarkSounds.catalog.dropFirst(7),id:\.id) { item in Text(item.name).tag(item.id) }
            }.labelsHidden().pickerStyle(.menu).frame(maxWidth:.infinity)
            Button {
                if let name=resolved(cue) {channel.audition(name)}
            } label:{
                Label("试听",systemImage:"play.fill").font(.system(size:12,weight:.medium)).foregroundStyle(accent)
            }.buttonStyle(.plain).accessibilityLabel("在 iPhone 试听"+cue.title+"铃声")
             .help("向已绑定的 iPhone 发送一条试听通知").disabled(resolved(cue)==nil || channel.testing || channel.auditioning)
        }
        if mode(cue)==Self.custom {
            TextField("Bark 里的铃声名",text:Binding(get:{names[cue.rawValue] ?? ""},set:{names[cue.rawValue]=$0}))
                .textFieldStyle(.roundedBorder).padding(.leading,82).accessibilityLabel(cue.title+"自定义铃声名称")
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Label("iPhone 铃声",systemImage:"speaker.wave.2.fill")
                .font(.system(size:16,weight:.semibold)).foregroundStyle(ink)
            Text("点「试听」会给已绑定的 iPhone 发一条通知。保存后，后续提醒才会使用新铃声。").hint()
            VStack(alignment:.leading,spacing:10) {
                ForEach(BarkCue.allCases,id:\.self) { cue in
                    if cue != .complete {Divider()}
                    row(cue)
                }
            }.font(.system(size:12)).card(13)
            if usesCustom {
                Text("先在 iPhone 的 Bark → 自定义铃声中导入音频，再填铃声名。名称会发给 Bark，请勿填设备码、路径或网址。").hint()
            }
            if BarkCue.allCases.contains(where:{resolved($0)==nil}) {
                Text("请填写有效的铃声名，可用中文、短英文名、数字和空格。").font(.system(size:11)).foregroundStyle(amber)
            } else if !channel.auditionFeedback.isEmpty {
                Text(channel.auditionFeedback).font(.system(size:11)).foregroundStyle(accent)
            } else {
                Text("锁屏测试使用完成铃声。试听和保存均不会开启自动提醒。").hint()
            }
            HStack(spacing:14) {
                Button("恢复默认"){modes=[:];names=[:]}.foregroundStyle(sub).buttonStyle(.plain)
                Spacer()
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction).buttonStyle(.plain)
                Button("保存"){save()}.buttonStyle(Primary()).keyboardShortcut(.defaultAction)
                    .disabled(channel.count != 1 || BarkCue.allCases.contains(where:{resolved($0)==nil}))
            }.font(.system(size:12))
        }
        .onAppear{channel.clearAuditionFeedback()}
        .onChange(of:modes){_,_ in channel.clearAuditionFeedback()}
        .onChange(of:names){_,_ in channel.clearAuditionFeedback()}
        .padding(18).frame(width:392).fixedSize(horizontal:false,vertical:true)
        .background(Color(red:0.115,green:0.116,blue:0.14)).preferredColorScheme(.dark)
    }
}

private struct IPhoneSetup:View {
    @ViewState private var showSounds=false
    @ObservedObject var channel:SystemDelivery
    @Binding var steps:Bool
    @Binding var showGuide:Bool
    @ViewState private var input=""
    @ViewState private var editing=false
    @ViewState private var removing=false
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if channel.count==0 || editing {
                HStack(spacing:14) {
                    CodeImage(value:BarkPush.download)
                        .accessibilityLabel("扫码前往 App Store 安装 Bark")
                    VStack(alignment:.leading,spacing:7) {
                        Text("1   安装 Bark").font(.system(size:13,weight:.semibold))
                        Text("用 iPhone 扫码，打开 Bark，允许锁屏通知和声音。").hint()
                        Text("第三方开源应用，使用苹果推送。手机用流量时也可接收。").hint()
                        Link("前往 App Store ↗",destination:URL(string:BarkPush.download)!).foregroundStyle(accent)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.card()
                VStack(alignment:.leading,spacing:8) {
                    Text("2   绑定这台 iPhone").font(.system(size:13,weight:.semibold))
                    Text("点 Bark「复制」右侧的下箭头，选「复制Key」。").hint()
                    Button("还显示 YOUR_KEY？查看开启通知和取码步骤"){showGuide=true}
                        .buttonStyle(.plain).font(.system(size:11)).foregroundStyle(accent)
                    HStack {
                        SecureField("设备码或推送地址（⌘V 粘贴）",text:$input).textFieldStyle(.roundedBorder)
                        Button("粘贴"){
                            if let v=NSPasteboard.general.string(forType:.string) {input=v}
                        }.controlSize(.small)
                    }
                    HStack(spacing:12) {
                        Button(editing ? "更换并暂停提醒" : "保存到本机"){
                            if channel.save([input]) {reset()}
                        }.buttonStyle(Primary()).disabled(input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        if editing {
                            Button("取消"){reset()}.buttonStyle(.plain)
                        } else {
                            Button("恢复本机绑定"){if channel.restoreBinding(){reset()}}.buttonStyle(.plain)
                                .foregroundStyle(accent).help("只从本机钥匙串恢复，不发送通知")
                        }
                    }
                    if channel.problem {feedback}
                }.card()
            } else {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Label("已保存 Bark 设备码",systemImage:"iphone").font(.system(size:13,weight:.semibold))
                        Spacer()
                        Button("更换"){editing=true}.buttonStyle(.plain).foregroundStyle(accent)
                        Button("移除"){removing=true}.buttonStyle(.plain).foregroundStyle(sub)
                    }
                    Divider()
                    Button {showSounds=true} label:{
                        HStack {
                            Label("iPhone 铃声",systemImage:"speaker.wave.2").foregroundStyle(ink)
                            Spacer()
                            Text(channel.sounds.summary).foregroundStyle(accent)
                            Image(systemName:"chevron.right").foregroundStyle(sub)
                        }.frame(minHeight:20).contentShape(Rectangle())
                    }.buttonStyle(.plain).font(.system(size:12,weight:.medium))
                     .help("选择并试听不同状态的提醒音")
                     .sheet(isPresented:$showSounds){BarkSoundEditor(channel:channel)}
                    Divider()
                    Text("让 iPhone 回到桌面并锁屏。可关闭 Wi-Fi，用流量测试。先看锁屏和通知中心，再打开 Bark。").hint()
                    Button(channel.testing ? "正在发送…" : "发送一条锁屏测试"){channel.test()}
                        .buttonStyle(Primary()).disabled(channel.testing || channel.auditioning)
                    if !channel.message.isEmpty {feedback}
                    if let receipt=channel.acceptedTest {
                        Button("我在锁屏看到了这条测试"){channel.confirmLockScreen(receipt)}
                            .foregroundStyle(accent).buttonStyle(.plain)
                    }
                    DisclosureGroup("未弹出或没有声音") {
                        Text("在 iPhone 设置 → 通知 → Bark 中允许通知、锁定屏幕、横幅和声音。检查静音、专注模式和定时摘要。Bark 内也没有时，核对设备码和测试时间。").hint().padding(.top,5)
                    }
                }.card()
                VStack(alignment:.leading,spacing:8) {
                    Toggle("自动提醒",isOn:Binding(get:{channel.enabled},set:channel.setEnabled))
                        .toggleStyle(.switch).disabled(!channel.confirmed || channel.testing)
                    Text(channel.confirmed ? "任务结束或需要处理时提醒。Mac 需保持唤醒、联网并运行任务岛。" : "请先做一次锁屏测试，确认看到后再开启。").hint()
                    Divider()
                    Picker("锁屏显示",selection:$channel.barkDisplay) {
                        ForEach(BarkDisplay.allCases,id:\.self) { style in Text(style.name).tag(style) }
                    }.pickerStyle(.menu)
                    if channel.barkDisplay == .project {
                        Text("第一行显示软件名，第二行显示项目简称和状态。没有明确项目时只显示软件名和状态。").hint()
                    }
                    Toggle("各通道另提醒 25%、50%、75% 进度",isOn:$steps)
                }.controlSize(.small).card()
            }
            Text("设备码保存在本机钥匙串。Bark 会收到设备码和所选提醒内容。「软件名」和「软件和项目」不含编号、用时或对话正文。").hint()
        }.alert("移除这台 iPhone 的绑定？",isPresented:$removing) {
            Button("取消",role:.cancel){}
            Button("移除",role:.destructive){channel.remove()}
        } message:{Text("只停止这台 Mac 上的 Bark 提醒，保留其他通道。")}
        .onDisappear{reset()}
    }
    private var feedback:some View {
        Text(channel.message).font(.system(size:11,weight:.medium)).foregroundStyle(channel.problem ? amber : accent)
            .fixedSize(horizontal:false,vertical:true)
    }
    private func reset(){input="";editing=false}
}

private struct SystemPushSetup:View {
    @ObservedObject var channel:SystemDelivery
    @Binding var steps:Bool
    let ntfyEnabled:Bool
    @ViewState private var code=""
    @ViewState private var secondCode=""
    @ViewState private var two=false
    @ViewState private var editing=false
    @ViewState private var confirmRemoval=false
    private var entering:Bool {channel.count==0 || editing}

    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if entering {
                if channel.count==0 {
                    HStack(spacing:10) {
                        Text("配对过这台 Mac？可从本机钥匙串恢复，不会发送消息。").hint()
                        Spacer(minLength:0)
                        Button("恢复本机绑定"){if channel.restoreBinding(){reset()}}.fixedSize()
                    }
                    if channel.problem {feedback}
                }
                HStack(spacing:14) {
                    CodeImage(value:WxDelivery.download)
                    VStack(alignment:.leading,spacing:7) {
                        Text("1   安装 WxPusher").font(.system(size:13,weight:.semibold))
                        Text("扫码安装并登录，允许锁屏、横幅和声音。支持华为推送、鸿蒙 Push Kit 和苹果 APNs。").hint()
                        Text("2   获取个人推送码").font(.system(size:13,weight:.semibold)).padding(.top,3)
                        Text("手机打开 WxPusher → 我的 → SPT。请勿分享截图或推送码。").hint()
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.card()
                VStack(alignment:.leading,spacing:9) {
                    HStack {
                        Text(channel.count==0 ? "3   保存推送码" : "替换全部推送码").font(.system(size:13,weight:.semibold))
                        Spacer()
                        if !two {
                            Button("＋ 另一个推送码"){two=true}.buttonStyle(.plain).foregroundStyle(accent)
                        }
                    }
                    field("SPT_ 开头的个人推送码",value:$code)
                    if two {
                        HStack(spacing:6) {
                            field("第二个不同的推送码",value:$secondCode)
                            Button{secondCode="";two=false}label:{Image(systemName:"minus.circle")}
                                .buttonStyle(.plain).help("移除第二个输入框")
                        }
                    }
                    HStack(spacing:9) {
                        Button(editing ? "替换并暂停提醒" : "保存到本机"){
                            if channel.save([code,secondCode]) {reset()}
                        }.buttonStyle(Primary()).disabled(code.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        if editing {
                            Button("取消"){reset()}.buttonStyle(.plain)
                        } else {
                            Text("只存入钥匙串。保存后再锁屏测试。").hint()
                        }
                    }
                    if editing && channel.problem {feedback}
                }.card()
            } else {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Label("已保存 \(channel.count) 个推送码",systemImage:"key.fill")
                            .font(.system(size:13,weight:.semibold))
                        Spacer()
                        Button("更换"){editing=true;two=channel.count>1}.buttonStyle(.plain).foregroundStyle(accent)
                        Button("移除"){confirmRemoval=true}.buttonStyle(.plain).foregroundStyle(sub)
                    }
                    Divider()
                    Text("手机回到桌面并锁屏。点下方按钮，检查有没有弹出「模拟任务已完成」并响铃。").hint()
                    HStack(spacing:12) {
                        Button(channel.testing ? "正在发送…" : "发送锁屏测试"){
                            channel.test()
                        }.buttonStyle(Primary()).disabled(channel.testing)
                        Link("收不到提醒？",destination:URL(string:"https://wxpusher.zjiecode.com/docs/open-app-note/")!)
                            .foregroundStyle(accent)
                    }
                    if !channel.message.isEmpty {feedback}
                    if let receipt=channel.acceptedTest {
                        LockScreenCheck(wx:true,enabled:channel.enabled).id(receipt)
                    }
                }.card(13)
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Text("自动提醒").font(.system(size:13,weight:.semibold))
                        Spacer()
                        Toggle("自动提醒",isOn:Binding(get:{channel.enabled},set:channel.setEnabled))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    Text("确认锁屏收到测试后开启。任务完成、失败或需要处理时会自动发送。").hint()
                    Divider()
                    Toggle("显示任务简称",isOn:$channel.includeNames)
                        .help("允许将任务简称随推送发给 WxPusher")
                    Toggle("另提醒 25%、50%、75% 进度",isOn:$steps)
                        .help("各个已开启的提醒通道共用此设置")
                    if ntfyEnabled {
                        Text("ntfy 推送仍开启。两边都收到时，可在 ntfy 页关闭重复提醒。").hint()
                    }
                }.controlSize(.small).card(13)
            }
            HStack(alignment:.top,spacing:10) {
                Text("WxPusher 会收到推送码、任务编号、状态和用时。仅在你勾选后发送任务简称。").hint()
                Spacer(minLength:0)
                Link("使用说明 ↗",destination:WxDelivery.instructions).font(.system(size:11)).foregroundStyle(accent).fixedSize()
            }
        }.alert("移除这台 Mac 保存的推送码？",isPresented:$confirmRemoval){
            Button("取消",role:.cancel){}
            Button("移除",role:.destructive){channel.remove()}
        } message:{Text("将停止 WxPusher 自动提醒，保留原来的 ntfy 订阅。")}
    }
    private var feedback:some View {
        Text(channel.message).font(.system(size:11,weight:.medium)).foregroundStyle(channel.problem ? amber : accent)
            .fixedSize(horizontal:false,vertical:true)
    }
    private func field(_ title:String,value:Binding<String>)->some View {
        HStack(spacing:8){
            SecureField(title,text:value).textFieldStyle(.roundedBorder)
            Button("粘贴"){
                if let v=NSPasteboard.general.string(forType:.string) {value.wrappedValue=v.trimmingCharacters(in:.whitespacesAndNewlines)}
            }.controlSize(.small)
        }
    }
    private func reset(){code="";secondCode="";two=false;editing=false}
}
