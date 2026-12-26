import SwiftUI
import AppKit
import ApplicationServices

struct Primary:ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration:Configuration)->some View {
        configuration.label.font(.system(size:12,weight:.semibold)).foregroundStyle(islandBase)
            .padding(.horizontal,12).frame(height:29).background(accent,in:RoundedRectangle(cornerRadius:9))
            .opacity(!enabled ? 0.38 : configuration.isPressed ? 0.7 : 1)
    }
}
extension View {
    func card(_ inset:CGFloat=11) -> some View {
        padding(inset).frame(maxWidth:.infinity,alignment:.leading)
          .background(.black.opacity(0.15),in:RoundedRectangle(cornerRadius:11))
          .background(.white.opacity(0.04),in:RoundedRectangle(cornerRadius:11))
          .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(.white.opacity(0.065),lineWidth:0.7).allowsHitTesting(false))
    }
    func hint() -> some View {
        font(.system(size:11)).foregroundStyle(sub).lineSpacing(2).fixedSize(horizontal:false,vertical:true)
    }
}

struct ToolButton: View {
    let icon:String
    let help:String
    var bold=false
    let action:()->Void
    var body:some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:12,weight:.medium))
              .foregroundStyle(bold ? islandBase : ink).frame(width:24,height:24)
              .background(bold ? accent : controlFill,in:Circle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

// 标题与设置页始终取当前应用包的版本，避免升级后仍然显示上一版。
private enum AppRelease {
    static let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "开发版"
    static let build=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "测试"
}

// 设置窗口独立于悬浮条，位置和大小由用户调整。
final class DashboardWindow:NSWindow {
    static let size=CGSize(width:620,height:484)
    private weak var sourceStore:Store?
    init(store:Store) {
        let frame=NSRect(origin:.zero,size:Self.size)
        super.init(contentRect:frame,styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        sourceStore=store
        title="任务岛设置 · \(AppRelease.version)（\(AppRelease.build)）"
        appearance=NSAppearance(named:.darkAqua)
        backgroundColor=NSColor(calibratedWhite:0.10,alpha:1)
        isReleasedWhenClosed=false
        contentMinSize=CGSize(width:540,height:360)
        let host=NSHostingView(rootView:Dashboard(store:store))
        host.sizingOptions=[]
        contentView=host
    }
    override func orderOut(_ sender:Any?) {
        super.orderOut(sender)
        sourceStore?.leaveViewedDetail()
    }
    override func close() {
        super.close()
        sourceStore?.leaveViewedDetail()
    }
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        // The menu-bar app has no Edit menu. Let the active field editor enforce
        // secure-field restrictions and replace only the selected text.
        let modifiers=event.modifierFlags.intersection([.command,.shift,.option,.control])
        if modifiers == .command,let key=event.charactersIgnoringModifiers?.lowercased() {
            if key=="w" {performClose(nil);return true}
            if let editor=firstResponder as? NSTextView,editor.isEditable {
                switch key {
                case "v":editor.paste(nil);return true
                case "a":editor.selectAll(nil);return true
                default:break
                }
            }
        }
        return super.performKeyEquivalent(with:event)
    }
}

struct Dashboard:View {
    @ObservedObject var store:Store
    private let titles=["任务管理","添加来源","连接手机","任务详情","通用"]
    private let icons=["checklist","square.stack.3d.up","iphone","","gearshape"]
    private var active:Int {store.tab==3 ? 0 : store.tab}
    var body:some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:4) {
                ForEach([1,0,2,4],id:\.self) { tab in
                    Button {
                        if tab==1 {store.openAdd()} else {store.tab=tab}
                    } label:{
                        HStack(spacing:8) {
                            Image(systemName:icons[tab]).frame(width:17).foregroundStyle(active==tab ? accent : sub)
                            Text(titles[tab]).fontWeight(active==tab ? .semibold : .regular)
                            Spacer(minLength:0)
                        }.padding(.horizontal,10).frame(height:34)
                         .background(accent.opacity(active==tab ? 0.15 : 0),in:RoundedRectangle(cornerRadius:8))
                         .contentShape(Rectangle())
                    }.buttonStyle(IslandRowStyle(radius:8))
                }
                Button {store.usage.show?(nil)} label:{
                    Label("用量中心",systemImage:"chart.xyaxis.line").frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.horizontal,10).frame(height:34).contentShape(Rectangle())
                }.buttonStyle(IslandRowStyle(radius:8)).foregroundStyle(mint)
                Spacer()
                Button {
                    let docs=Bundle.main.url(forResource:"README",withExtension:"md") ?? Locations.root.appendingPathComponent("README.md")
                    NSWorkspace.shared.open(docs)
                } label:{
                    Label("使用说明",systemImage:"questionmark.circle")
                }.buttonStyle(.plain).foregroundStyle(sub).padding(.horizontal,10)
            }.font(.system(size:13)).padding(.horizontal,10).padding(.vertical,18)
             .frame(width:146).background(islandBase.opacity(0.5))
            Divider()
            VStack(spacing:0) {
                HStack(spacing:8) {
                    if store.tab==3 {
                        ToolButton(icon:"chevron.left",help:"返回任务管理"){store.tab=0}
                    }
                    Text(titles[store.tab]).font(.system(size:17,weight:.semibold))
                    Spacer()
                    if store.tab==0 {
                        if !store.programs.isEmpty {ProgramPicker(store:store)}
                        ToolButton(icon:"plus",help:"添加来源",bold:true){store.openAdd()}
                    }
                }.frame(height:56).padding(.horizontal,20)
                Group {
                    if store.tab==0 {TaskList(store:store)}
                    else if store.tab==1 {AddWatch(store:store)}
                    else if store.tab==2 {PhoneView(store:store)}
                    else if store.tab==3,let job=store.selected {JobDetail(store:store,initial:job).id(job.id)}
                    else {GeneralSettings(store:store)}
                }.padding(.horizontal,9)
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        }.font(.system(size:12.5)).foregroundStyle(ink)
         .background(Color(red:0.115,green:0.116,blue:0.14))
         .tint(accent).preferredColorScheme(.dark)
    }
}

private struct GeneralSettings:View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject var store:Store
    private func setting(_ title:String,_ binding:Binding<Bool>)->some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title,isOn:binding).labelsHidden()
        }
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                VStack(alignment:.leading,spacing:12) {
                    Text("任务岛 \(AppRelease.version) · 构建 \(AppRelease.build) · 预览版").hint()
                    setting("显示灵动岛",$store.showPet)
                    Divider()
                    HStack {
                        Text("任务列表透明度")
                        Spacer()
                        Picker("任务列表透明度",selection:$store.transparency) {
                            ForEach(Store.transparencyOptions,id:\.self) {value in
                                Text("\(value)%").tag(value)
                            }
                        }.pickerStyle(.segmented).labelsHidden().frame(width:172).disabled(reduceTransparency)
                    }
                    if reduceTransparency {Text("系统已开启「降低透明度」。").hint()}
                    Text("悬停查看任务，单击固定，再点收起。右键可选择「设置」或「退出任务岛」。隐藏灵动岛后，可从菜单栏的波形图标回来。").hint()
                }.card(14)
                UsageQuickSettings(controller:store.usage).card(14)
                VStack(alignment:.leading,spacing:12) {
                    setting("任务提示音",$store.soundEnabled)
                    HStack(spacing:10) {
                        Text("等待选择时橙色提示停留约 6 秒，完成时绿色提示停留约 7 秒。点提示直接跳转。").hint()
                        Spacer(minLength:0)
                        Menu("试听") {
                            Button("等待选择"){store.previewQuestionSound()}
                            Button("任务完成"){store.previewSound()}
                        }.fixedSize()
                    }
                    if !store.soundError.isEmpty {Text(store.soundError).hint()}
                    Divider()
                    setting("接收脚本任务",Binding(get:{store.scripts},set:{store.scripts=$0;store.changed()}))
                }.card(14)
                HStack {
                    Button("试跑 30 秒"){store.demo()}
                    Spacer()
                    Button("退出任务岛"){NSApp.terminate(nil)}
                }
            }.padding(.horizontal,11).padding(.bottom,16)
        }.toggleStyle(.switch).controlSize(.small)
    }
}

struct ProgramPicker:View {
    @ObservedObject var store:Store
    var body:some View {
        Menu {
            Button("所有软件"){store.selectSoftware("")}
            Divider()
            ForEach(store.programs) { group in
                Button(group.name+"  ·  "+group.counts){store.selectSoftware(group.name)}
            }
        } label:{
            Text(store.chosenProgram.isEmpty ? "所有软件 · \(store.programs.count)" : store.chosenProgram)
                .font(.system(size:11.5,weight:.medium)).lineLimit(1)
        }.menuStyle(.borderlessButton).controlSize(.small)
         .frame(maxWidth:122,alignment:.leading).help("按软件查看任务")
    }
}

struct ProgramSection:View {
    @ObservedObject var store:Store
    let group:ProgramGroup
    var searching=false
    var body:some View {
        let collapsed = !searching && store.folded.contains(group.name)
        VStack(spacing:4) {
            HStack(spacing:6) {
                Button {
                    if collapsed {store.folded.remove(group.name)} else {store.folded.insert(group.name)}
                } label:{
                    HStack(spacing:5) {
                        Image(systemName:collapsed ? "chevron.right" : "chevron.down").font(.system(size:10,weight:.semibold)).frame(width:10)
                        ProgramIcon(group:group)
                        Text(group.name).font(.system(size:11.5,weight:.semibold)).lineLimit(1)
                        Spacer(minLength:0)
                        Text(group.counts).font(.system(size:10.5,weight:.regular)).foregroundStyle(sub).lineLimit(1).minimumScaleFactor(0.85)
                    }.frame(height:24).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(searching).help(collapsed ? "展开该软件的任务" : "收起该软件的任务")
                if !searching {CleanResults(store:store,name:group.name)}
                if !["体验","手动"].contains(group.name) {
                    Button{store.createInProgram(group.name)} label:{
                        Image(systemName:"plus").font(.system(size:10,weight:.semibold)).foregroundStyle(accent)
                            .frame(width:19,height:19).background(controlFill,in:Circle())
                    }.buttonStyle(.plain).help("给"+group.name+"添加任务")
                }
            }.padding(.horizontal,3)
            if !collapsed {
                if group.jobs.isEmpty,let state=group.state {
                    HStack {
                        Text(state).font(.system(size:12)).foregroundStyle(sub)
                        Spacer()
                        Button("管理"){store.openAdd()}.buttonStyle(.plain).foregroundStyle(accent)
                    }.card(9)
                }
                ForEach(group.jobs){job in
                    TaskRow(store:store,job:job)
                    if store.usage.enabled,let task=store.usage.task(job) {
                        UsageInline(controller:store.usage,task:task).padding(.horizontal,7)
                    }
                }
            }
        }
    }
}

struct TaskList:View {
    @ObservedObject var store:Store

    private typealias SearchValue<T> = SwiftUI.State<T>
    @SearchValue private var search=""
    var body:some View {
        let query=search.trimmingCharacters(in:.whitespacesAndNewlines)
        let groups=query.isEmpty ? store.programGroups : ProgramGroup.collect(jobs:store.filtered.filter{TaskLookup.matches($0,query)},watches:[],states:[:],includeIdle:false)

        let scope=store.scoped
        let counts=[scope.count,scope.filter{$0.phase == .running}.count,scope.filter{[Phase.failed,.waiting,.unknown].contains($0.phase)}.count,scope.filter{$0.phase == .done}.count]
        let allCollapsed=groups.allSatisfy{store.folded.contains($0.name)}
        VStack(spacing:0) {
            HStack(spacing:10) {
                ForEach(0..<4,id:\.self) { i in
                    let on=store.filter==i
                    let count=counts[i]
                    Button {store.filter=i} label:{
                        HStack(spacing:3) {
                            Text(["全部","进行中","待处理","已完成"][i])
                            if i>0 {Text("\(count)").monospacedDigit().foregroundStyle(i==2 && count>0 ? amber : (on ? accent : sub))}
                        }.font(.system(size:11.5,weight:on ? .semibold : .regular))
                         .foregroundStyle(on ? ink : sub).lineLimit(1).minimumScaleFactor(0.88).frame(height:26)
                         .overlay(alignment:.bottom){Capsule().fill(on ? accent : .clear).frame(height:2)}
                    }.buttonStyle(.plain)
                }
                Spacer(minLength:0)
                if query.isEmpty && groups.count>1 {
                    Button {
                        if allCollapsed {store.folded.removeAll()} else {store.folded=Set(groups.map(\.name))}
                    } label: {
                        Image(systemName:allCollapsed ? "arrow.up.and.down" : "arrow.down.and.line.horizontal.and.arrow.up")
                            .font(.system(size:10.5)).foregroundStyle(sub).frame(width:18,height:22).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(allCollapsed ? "展开全部" : "收起全部")
                     .accessibilityLabel(allCollapsed ? "展开全部" : "收起全部")
                }
                Button{store.refresh()}label:{
                    Image(systemName:"arrow.clockwise").font(.system(size:11)).foregroundStyle(sub)
                        .frame(width:18,height:22).contentShape(Rectangle())
                }.buttonStyle(.plain).help("刷新")
            }.padding(.horizontal,14).frame(height:36,alignment:.top)
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(sub)
                TextField("搜索当前列表的任务、对话、项目或软件",text:$search).textFieldStyle(.plain)
                if !search.isEmpty {Button("清空"){search=""}.buttonStyle(.plain).foregroundStyle(accent)}
            }.font(.system(size:12)).card(7).padding(.horizontal,12).padding(.bottom,7)
            ScrollView {
                LazyVStack(spacing:9) {
                    if !store.error.isEmpty {
                        Text(store.error).font(.caption).foregroundStyle(amber)
                    }
                    if groups.isEmpty {
                        VStack(spacing:9) {
                            if !query.isEmpty {Text("当前筛选下没有匹配任务").hint()}
                            else if store.filter==0 && (!store.jobs.isEmpty || store.watches.contains(where:{$0.enabled && ($0.kind == .project || $0.kind == .program)})) {
                                Text("暂无新任务").font(.system(size:12)).foregroundStyle(sub)
                            } else if store.filter==0 {
                                Text("开始跟进第一项任务").font(.system(size:13,weight:.semibold))
                                Text("选择协作项目，或加入本机 AI 软件。").hint()
                                Button("添加任务"){store.openAdd()}.buttonStyle(Primary())
                            } else {
                                HStack(spacing:12) {
                                    Text(["","暂无进行中的任务","暂无待处理任务","暂无已完成任务"][store.filter]).foregroundStyle(sub)
                                    Button("查看全部"){store.filter=0}.buttonStyle(.plain).foregroundStyle(accent)
                                }
                            }
                        }.frame(maxWidth:.infinity).padding(.vertical,15)
                    } else {
                        ForEach(groups) { group in ProgramSection(store:store,group:group,searching:!query.isEmpty) }
                    }
                }.padding(.horizontal,10).padding(.bottom,12)
            }
            .mask(LinearGradient(stops:[
                .init(color:.clear,location:0), .init(color:.white,location:0.023),
                .init(color:.white,location:0.96), .init(color:.clear,location:1)
            ],startPoint:.top,endPoint:.bottom))
        }
    }
}

extension Job {
    var statusSymbol:String {
        switch phase {
        case .done:return "checkmark.circle.fill"
        case .failed:return "xmark.octagon.fill"
        case .waiting,.unknown:return "exclamationmark.circle.fill"
        case .stopped:return "stop.circle"
        case .running:return "clock"
        }
    }
}

struct TaskRow:View {
    @ObservedObject var store:Store
    let job:Job
    var color:Color {job.phase.tint}
    var body:some View {
        Button {store.jump?(job,.settings)} label: {
            VStack(alignment:.leading,spacing:4){
                HStack(alignment:.top,spacing:5){
                    Image(systemName:job.statusSymbol).foregroundStyle(color).font(.system(size:12,weight:.medium))
                    Text(job.displayName).font(.system(size:12.5,weight:.semibold))
                        .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading).help(job.displayName)
                    Text(job.status).font(.system(size:11,weight:.semibold)).monospacedDigit().foregroundStyle(color).fixedSize()
                    Color.clear.frame(width:17,height:15)
                }
                HStack(spacing:5){
                    Text(job.sourceCaption).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:4)
                    if job.phase.result || job.phase == .waiting {
                        Text(Date(timeIntervalSince1970:job.updated),style:.time);Text("· 用时")
                    }
                    Text(job.clock(store.now)).monospacedDigit()
                }.font(.system(size:10.5)).foregroundStyle(sub).lineLimit(1)
                if job.phase == .running {
                    ThinBar(percent:job.percent,color:accent).padding(.top,2)
                }
            }
            .contentShape(Rectangle())
            .padding(.horizontal,2).card(8)
        }
        .buttonStyle(IslandRowStyle(radius:11))
        .help(store.jumpLabel(job))
        .overlay(alignment:.topTrailing){jobMenu.padding(.top,7).padding(.trailing,9)}
    }
    var jobMenu:some View {
        Menu {
            if job.canDismissPending {
                Button("移除此条提醒"){store.dismissPending(job)}
            }
            Button("任务详情与链接"){store.detail(job)}
            if let row=store.usage.task(job) {Button("本轮用量明细"){store.usage.show?(row.id)}}
            if job.phase.result {
                Button("标为已读并隐藏"){store.markViewed(job)}
            }
            if job.nativePID != nil && job.phase.active {
                Divider()
                Button("确认已完成"){store.adjust(job.id,phase:.done)}
                Button("标为失败"){store.adjust(job.id,phase:.failed)}
                Button("标为已停止"){store.adjust(job.id,phase:.stopped)}
            }
            if let watch=store.watches.first(where:{$0.id==job.id}) {
                Divider()
                if job.phase.active && watch.kind != .demo {
                    Button("标为已完成"){store.adjust(job.id,phase:.done)}
                    Button("标为失败"){store.adjust(job.id,phase:.failed)}
                    if watch.kind == .manual {
                        Menu("更新进度"){
                            ForEach([0,10,25,50,75,90,95],id:\.self){p in
                                Button("\(p)%"){store.adjust(job.id,phase:.running,percent:p)}
                            }
                        }
                    }
                    if job.phase == .waiting {Button("继续跟进"){store.adjust(job.id,phase:.running)}}
                    Divider()
                }
                Button("从看板移除"){store.remove(job.id)}
            }
        }label:{Image(systemName:"ellipsis.circle")}.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
}
