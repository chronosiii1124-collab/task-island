// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit
import ApplicationServices
import UniformTypeIdentifiers

private typealias ViewState<Value> = SwiftUI.State<Value>
struct AddWatch:View {
    @ObservedObject var store:Store
    @ViewState private var type=1
    @ViewState private var program=""
    @ViewState private var name=""
    @ViewState private var issue=""
    @ViewState private var softwareQuery=""
    @ViewState private var copied=""
    @ViewState private var candidate:URL?
    @ViewState private var confirmAll=false
    @ViewState private var editing:Watch?
    func pickRoot(){
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.directoryURL=store.workspace
        panel.message="选择要跟进的项目目录。切换后需重新开启软件。"
        if panel.runModal() == .OK,let folder=panel.url {
            guard Store.validWorkspace(folder) else {issue="请选择具体的项目目录，避免使用整个用户目录。";return}
            candidate=folder
        }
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
    func selectFolder(_ app:AIProgram) {
        let dialog=NSOpenPanel()
        dialog.canChooseFiles=false
        dialog.canChooseDirectories=true
        dialog.canCreateDirectories=false
        dialog.directoryURL=store.workspace
        dialog.message="选择 "+app.name+" 实际打开的项目目录。其他软件保持不变。"
        dialog.prompt="使用并自检"
        if dialog.runModal() == .OK,let folder=dialog.url {
            guard Store.validWorkspace(folder) else {issue="请选择一个具体项目目录。";return}
            issue="";store.useDirectory(folder,for:app)
        }
    }
    func aiRow(_ app:AIProgram)->some View {
        let source=store.sources(for:app).first(where:{$0.enabled})
        let on=source != nil
        let state=source.flatMap{store.programStates[$0.id]} ?? (on ? "正在连接…" : "未启用")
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
                Toggle("跟进"+app.name,isOn:Binding(get:{on},set:{store.setFollow(app,enabled:$0)}))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!store.readyForAI)
            }
            if !store.allProjects,app == .codex,let source,!source.usesControls {
                Toggle("包含工作区子目录",isOn:Binding(get:{source.includeNestedThreads==true},set:{value in
                    for i in store.watches.indices where AIProgram.identify(store.watches[i].bundleID) == .codex {
                        store.watches[i].includeNestedThreads=value
                    }
                    store.changed()
                })).controlSize(.small).font(.caption).padding(.leading,36)
            }
        }.padding(.vertical,5)
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                VStack(alignment:.leading,spacing:9) {
                    Picker("来源",selection:$type){
                        Text("AI 软件").tag(1);Text("手动").tag(2)
                    }.pickerStyle(.segmented).labelsHidden()
                    if type==1 {
                        HStack(spacing:8) {
                            Label(store.allProjects ? "全部本地项目" : (store.readyForAI ? store.workspace.lastPathComponent : "请选择项目目录"),
                                  systemImage:store.allProjects ? "square.stack.3d.up" : "folder")
                                .font(.system(size:13,weight:.semibold)).lineLimit(1)
                                .help(store.allProjects ? "自动跟进已开启软件的近期本机会话" : store.workspace.path)
                            Spacer(minLength:0)
                            if !store.allProjects {
                                Button("全部项目"){confirmAll=true}.controlSize(.small)
                            }
                            Button(store.allProjects ? "仅跟进指定目录…" : "更换目录…",action:pickRoot).controlSize(.small)
                        }
                        Text(store.allProjects ? "打开下方软件开关即可跟进各目录的近期会话，无需添加文件夹。只读取已开启软件的本机记录，记录可能含正文。" : "按目录筛选近期会话。读取本机记录时可能接触其他项目及对话正文。").hint()
                        if !store.accessOK && store.watches.contains(where:{$0.enabled && ($0.usesControls || $0.supplementsControls || AIProgram.identify($0.bundleID) == .dsh || AIProgram.identify($0.bundleID) == .antigravity)}) {accessButton}
                        TextField("搜索 AI 软件，例如反重力、DSH",text:$softwareQuery).textFieldStyle(.roundedBorder)
                        let matches=AIProgram.allCases.filter{TaskLookup.software($0.name,softwareQuery.trimmingCharacters(in:.whitespacesAndNewlines))}
                        if matches.isEmpty {Text("没有匹配的软件").hint()}
                        ForEach(matches,id:\.rawValue) { app in
                            if app != .antigravity {Divider()}
                            aiRow(app)
                            checkLine(app.name)
                        }
                        Divider()
                        HStack {
                            Text("想先看看提醒效果？").hint()
                            Spacer()
                            Button("试跑 30 秒"){store.demo()}.controlSize(.small)
                        }
                        Text("试跑无需连接 AI 或手机。打开软件开关后，发起新对话即可自检。").hint()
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
                    }
                    if !issue.isEmpty {Text(issue).font(.caption).foregroundStyle(amber)}
                }.card(14)
                if !remaining.isEmpty {
                    Text("手动与体验任务 · \(remaining.count)").font(.system(size:13,weight:.semibold)).padding(.top,5)
                }
                if store.preferencesIssue {Text("来源设置读写异常，已保留原记录。").foregroundStyle(amber)}
                HStack {
                    Button("复制故障信息"){
                        let board=NSPasteboard.general
                        board.clearContents()
                        copied=board.setString(store.diagnosticSummary(),forType:.string) ? "已复制，不含路径和标题":"复制失败"
                    }
                    Text(copied.isEmpty ? "不含对话、标题和路径" : copied).hint()
                }
                ForEach(remaining) { w in
                    HStack(spacing:9) {
                        VStack(alignment:.leading,spacing:4){
                            Text(w.name).fontWeight(.medium).help(w.name).lineLimit(1)
                            Text(w.enabled ? store.programStates[w.id] ?? w.detail : "已暂停").hint()
                        }
                        Spacer()
                        if w.kind == .manual && w.phase == .done {
                            Button("继续任务") {
                                store.adjust(w.id,phase:.running)
                                store.selectSoftware("");store.folded.remove(w.app ?? "手动");store.tab=0
                            }.buttonStyle(.plain).foregroundStyle(accent)
                        }
                        Button{ store.remove(w.id) } label:{Image(systemName:"minus.circle").foregroundStyle(sub)}
                            .buttonStyle(.plain).help("停止跟进，不影响原任务")
                    }.card()
                }
                if !remaining.isEmpty {Text("移除只会停止跟进，不会关闭软件或删除项目。").hint()}
            }.padding(.horizontal,11).padding(.bottom,12)
        }.onAppear{type=store.addMode;program=store.presetProgram}.onChange(of:type){_,_ in issue="";name=""}
         .sheet(item:$editing){ watch in Calibration(store:store,watch:watch) }
         .alert("跟进全部本地项目？",isPresented:$confirmAll) {
             Button("取消",role:.cancel){}
             Button("切换范围"){store.useAllProjects()}
         } message:{Text("切换将清除各软件的单独目录限制并暂停跟进。重新开启的软件会显示各项目的近期会话。")}
         .alert("使用新的工作区？",isPresented:Binding(get:{candidate != nil},set:{if !$0 {candidate=nil}})) {
             Button("取消",role:.cancel){}
             Button("使用此目录"){if let url=candidate {issue="";store.changeWorkspace(url)}}
         } message:{Text("请确认目录，切换后需重新打开软件开关。\n"+(candidate?.path ?? ""))}
    }
    var accessButton:some View {
        VStack(alignment:.leading,spacing:5) {
            Label("可选的辅助功能权限",systemImage:"hand.raised").font(.system(size:12,weight:.medium)).foregroundStyle(amber)
            Text("基础检测可跳过。授权允许读取和操作界面，用于判断已读、定位原对话。主动开启窗口识别可能包含其他项目。").hint()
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
            if AIProgram.identify(watch.bundleID) != nil {
                if !watch.usesControls {
                    Toggle("没有活动记录时自动补检窗口",isOn:Binding(get:{watch.fallbackControls==true},set:{watch.fallbackControls=$0}))
                    Text("需辅助功能权限。两种窗口识别方式都可能读到该软件其他项目的窗口、标题和按钮。").hint()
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
            else { Text("二维码不可用\n请点右侧链接").font(.system(size:12)).foregroundStyle(islandBase) }
        }.frame(width:123,height:123).padding(8).background(.white,in:RoundedRectangle(cornerRadius:8))
         .onChange(of:value,initial:true){_,v in cached=qr(v)}
    }
}

struct PhoneView:View {
    @ObservedObject var store:Store
    @ViewState private var showGuide=false
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text("iPhone · Bark").font(.headline)
                    Spacer()
                    Button("使用教程"){showGuide=true}.foregroundStyle(accent).buttonStyle(.plain)
                        .sheet(isPresented:$showGuide){BarkGuide()}
                }
                Text("这一步可以跳过。发送测试或开启自动提醒后，第三方 Bark 会收到设备码和提醒。真实提醒只显示软件名和状态。").hint()
                IPhoneSetup(channel:store.iPhoneDelivery,showGuide:$showGuide)
            }.padding(.horizontal,11).padding(.bottom,12)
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
                        Text("预览版仅提示软件和状态，例如「Codex · 已完成」。")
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
                }.controlSize(.small).card()
            }
            Text("设备码保存在本机钥匙串。真实提醒不含项目名、任务标题、编号、用时或对话正文。").hint()
        }.alert("移除这台 iPhone 的绑定？",isPresented:$removing) {
            Button("取消",role:.cancel){}
            Button("移除",role:.destructive){channel.remove()}
        } message:{Text("将删除预览版保存的设备码并停止后续推送。")}
        .onDisappear{reset()}
    }
    private var feedback:some View {
        Text(channel.message).font(.system(size:11,weight:.medium)).foregroundStyle(channel.problem ? amber : accent)
            .fixedSize(horizontal:false,vertical:true)
    }
    private func reset(){input="";editing=false}
}

