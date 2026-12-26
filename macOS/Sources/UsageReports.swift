// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct UsageOverview:View {
    @ObservedObject var controller:UsageController
    private var data:UsageSnapshot {controller.data}
    var body:some View {
        let now=controller.now,date=Date(timeIntervalSince1970:now)
        let totals=controller.aggregate()
        let day=UsagePeriod.today.interval(now:date,from:date,to:date)
        let week=UsagePeriod.week.interval(now:date,from:date,to:date)
        let hourly=data.tasks.values.reduce(0){sum,row in sum+row.points.lazy.filter{$0.at>now-3600 && $0.at<=now}.reduce(0){$0+$1.count.total}}
        let windows=data.windows(now:now)
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:11) {
                UsageMetric(label:"今日 Token",number:UsageText.short(data.amount(day)),color:mint)
                UsageMetric(label:"本周 Token",number:UsageText.short(data.amount(week)),color:accent)
                UsageMetric(label:"近一小时 Token",number:UsageText.short(hourly),color:meterBlue)
            }
            UsageAuditCard(controller:controller)
            if windows.isEmpty {
                Label("暂无有效额度窗口。等待当前项目下次写入 Codex 快照。",systemImage:"clock").foregroundStyle(sub).meterCard()
            }
            ForEach(windows) {q in UsageQuotaCard(data:data,q:q,now:now,range:controller.range,threshold:controller.settings.alerts.percent)}
            UsageTrend(aggregate:totals,period:controller.period.rawValue)
            VStack(alignment:.leading,spacing:8) {
                UsageSectionTitle(name:"消耗较高的任务",note:"范围内 Token · 包含已关联代理")
                UsageRows(controller:controller,aggregate:totals,limit:5,sort:true)
                Button("查看全部任务  ↗"){controller.restoredOnly=false;controller.page = .tasks}.foregroundStyle(accent).buttonStyle(.plain)
            }.meterCard()
        }
    }
}
extension UsageSnapshot {
    func amount(_ range:Range<Double>)->Int {
        tasks.values.reduce(0){sum,row in sum+row.points.lazy.filter{range.contains($0.at)}.reduce(0){$0+$1.count.total}}
    }
}
struct UsageTrend:View {
    let aggregate:UsageAggregate,period:String
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            UsageSectionTitle(name:period+" · 消耗趋势",note:UsageText.short(aggregate.total.total)+" Token · \(aggregate.requests) 次记录")
            UsagePlot(samples:aggregate.trend.map{UsagePlot.Sample(time:$0.key,value:Double($0.value))}.sorted{$0.time<$1.time},color:accent,bars:true)
        }.meterCard()
    }
}
struct UsageRows:View {
    @ObservedObject var controller:UsageController
    let aggregate:UsageAggregate
    var limit:Int=100
    var sort=false
    var search=""
    var restoredOnly=false
    var keys:[String] {
        let tasks=controller.data.tasks
        return aggregate.byTask.keys.filter{key in
            guard let row=tasks[key],!restoredOnly || row.recovery != nil else{return false}
            return search.isEmpty || [controller.name(row),row.project,row.provider,row.turn.model].joined(separator:" ").localizedCaseInsensitiveContains(search)
        }.sorted{a,b in
            let v=aggregate.byTask[a] ?? 0,w=aggregate.byTask[b] ?? 0
            if sort && v != w {return v>w}
            return (tasks[a]?.turn.start ?? 0)>(tasks[b]?.turn.start ?? 0)
        }
    }
    var body:some View {
        let ids=keys
        LazyVStack(spacing:1) {
            if ids.isEmpty {Text("当前范围暂无任务").foregroundStyle(meterMuted).padding(.vertical,20)}
            ForEach(Array(ids.prefix(limit)),id:\.self){id in
                if let row=controller.data.tasks[id] {
                    Button {controller.selected=id} label:{
                        HStack(spacing:10) {
                            Image(systemName:row.live(controller.now) ? "waveform":row.turn.state=="done" ? "checkmark.circle":"pause.circle")
                                .meterIcon(row.live(controller.now) ? accent:row.turn.state=="done" ? mint:amber)
                            VStack(alignment:.leading,spacing:5) {
                                Text(controller.name(row)).font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.middle)
                                Text([row.project,row.provider,row.recovery?.rawValue ?? "",UsageText.date(row.turn.start),row.children.isEmpty ? "":"含 \(row.children.count) 个代理"].filter{!$0.isEmpty}.joined(separator:"  ·  ")).meterLabel()
                            }
                            Spacer(minLength:5)
                            VStack(alignment:.trailing,spacing:5) {
                                Text((aggregate.byTask[id] ?? 0).formatted()).font(.system(size:13,weight:.semibold,design:.rounded)).monospacedDigit()
                                Text(row.status(controller.now)+(row.partial ? " · 部分记录":"")).meterLabel(row.live(controller.now) ? mint:meterMuted)
                            }
                            Image(systemName:"chevron.right").meterLabel()
                        }.padding(.horizontal,6).frame(height:53).contentShape(Rectangle())
                    }.buttonStyle(IslandRowStyle(radius:9))
                }
            }
            if ids.count>limit && limit>5 {Text("共 \(ids.count) 项，请缩小日期范围或搜索").meterLabel()}
        }
    }
}
extension UsageTask {
    func status(_ now:Double)->String {
        if live(now) {return "进行中"}
        switch turn.state {case "done":return "已完成";case "stopped":return "已停止";default:return "结束未知"}
    }
}
struct UsageTaskBrowser:View {
    @ObservedObject var controller:UsageController
    @MeterState private var search=""
    @MeterState private var ranked=false
    @MeterState private var limit=100
    var body:some View {
        let a=controller.aggregate()
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(meterMuted)
                TextField("搜索任务、项目或模型",text:$search).textFieldStyle(.plain)
                Picker("排序",selection:$ranked){Text("最近").tag(false);Text("用量").tag(true)}.pickerStyle(.segmented).labelsHidden().frame(width:122)
            }
            Divider()
            let rows=UsageRows(controller:controller,aggregate:a,limit:limit,sort:ranked,search:search,restoredOnly:controller.restoredOnly)
            if controller.restoredOnly {
                HStack {
                    Text("历史补回 · \(rows.keys.count) 项任务").fontWeight(.semibold)
                    Spacer()
                    Button("显示全部任务"){controller.restoredOnly=false}.buttonStyle(.plain).foregroundStyle(mint)
                }
                Text("此处按任务整组展示，含已关联的代理。自动对账仅列出新找回的增量。").hint()
            } else {
                UsageSectionTitle(name:"\(a.byTask.count) 项任务",note:"时段内 "+UsageText.short(a.total.total)+" Token · 明细展示整轮")
            }
            rows
            if rows.keys.count>limit {Button("再显示 100 项"){limit+=100}}
        }.meterCard()
    }
}
struct UsageProjects:View {
    @ObservedObject var controller:UsageController
    @MeterState private var search=""
    var body:some View {
        let all=controller.aggregate()
        let focus=controller.selectedProject
        let a=focus==nil ? all:controller.aggregate(project:focus)
        VStack(alignment:.leading,spacing:14) {
            if focus==nil {
                let names=all.rankedProjects(controller.data.projectNames,search:search)
                VStack(alignment:.leading,spacing:10) {
                    UsageSectionTitle(name:"项目排行",note:"已发现 \(controller.data.projectCount) 个 · 时段内有用量 \(all.projects.values.filter{$0>0}.count) 个 · Token")
                    HStack(spacing:9) {
                        Image(systemName:"magnifyingglass").foregroundStyle(meterMuted)
                        TextField("搜索全部已发现项目",text:$search).textFieldStyle(.plain)
                        if !search.isEmpty {
                            Button {search=""} label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain).foregroundStyle(meterMuted)
                        }
                    }
                    Divider()
                    if names.isEmpty {
                        Text(search.isEmpty ? "等待本分区出现项目会话":"没有匹配的项目").meterLabel()
                    }
                    LazyVStack(spacing:5) {
                        ForEach(names,id:\.self){key in
                            Button {controller.selectedProject=key} label:{
                                if let amount=all.projects[key],amount>0 {
                                    UsageRank(name:key,count:amount,maxCount:all.total.total,arrow:true)
                                } else {
                                    HStack(spacing:12) {
                                        Text(key).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text("此时段暂无可归属用量").meterLabel()
                                        Image(systemName:"chevron.right").meterLabel()
                                    }.frame(height:26).contentShape(Rectangle())
                                }
                            }.buttonStyle(IslandRowStyle(radius:7)).help(key)
                        }
                    }
                }.meterCard()
            }
            HStack {
                if focus != nil {
                    Button("‹ 返回项目排行"){controller.selectedProject=nil}.buttonStyle(.plain).foregroundStyle(mint)
                    Divider().frame(height:14)
                }
                Text(focus ?? "全部项目").font(.system(size:15,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
            }
            UsageTrend(aggregate:a,period:controller.period.rawValue)
            VStack(alignment:.leading,spacing:10) {
                UsageSectionTitle(name:"任务明细",note:"\(a.byTask.count) 项 · 按消耗排序")
                UsageRows(controller:controller,aggregate:a,limit:Int.max,sort:true)
            }.meterCard()
        }
    }
}
struct UsageModels:View {
    @ObservedObject var controller:UsageController
    var body:some View {
        let a=controller.aggregate()
        let rows=a.byTask.keys.compactMap{controller.data.tasks[$0]}
        let singles=rows.filter{!$0.child && $0.children.isEmpty}.count
        let groups=rows.filter{!$0.children.isEmpty}.count
        VStack(alignment:.leading,spacing:14) {
            VStack(alignment:.leading,spacing:10) {
                UsageSectionTitle(name:"模型排行",note:"按请求记录 · Token")
                ForEach(a.models.keys.sorted{a.models[$0]!>a.models[$1]!},id:\.self){name in
                    UsageRank(name:name,count:a.models[name] ?? 0,maxCount:a.total.total,color:meterBlue)
                }
                if a.models.isEmpty {Text("暂无模型记录").meterLabel()}
                Text("模型切换按各次请求计入。缓存命中和推理分别包含在输入和输出中。").hint()
            }.meterCard()
            HStack(spacing:12) {
                UsageMetric(label:"单代理 · \(singles) 项",number:UsageText.short(a.standalone),color:mint,foot:singles>0 ? "每项平均 "+UsageText.short(a.standalone/singles):"暂无样本")
                UsageMetric(label:"多代理 · \(groups) 项",number:UsageText.short(a.multi),color:accent,foot:groups>0 ? "每项平均 "+UsageText.short(a.multi/groups):"暂无样本")
                UsageMetric(label:"其中已关联子代理",number:UsageText.short(a.agent-a.orphan),color:meterBlue,foot:"未关联 "+UsageText.short(a.orphan))
            }
            VStack(alignment:.leading,spacing:9) {
                UsageSectionTitle(name:"多代理任务",note:"展开查看主任务与每个子代理")
                ForEach(rows.filter{!$0.children.isEmpty}.sorted{$0.turn.start>$1.turn.start}){row in
                    Button {controller.selected=row.id} label:{
                        UsageRank(name:controller.name(row),count:a.byTask[row.id] ?? 0,maxCount:a.multi,arrow:true)
                    }.buttonStyle(IslandRowStyle(radius:7))
                }
                if groups==0 {Text("此时段尚未发现可确认关联的多代理任务。").foregroundStyle(meterMuted)}
                Text("跨任务的工作量可能不同。此处比较已记录的消耗，不代表效率或订阅扣量。").hint()
            }.meterCard()
        }
    }
}
