// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct UsageDetail:View {
    @ObservedObject var controller:UsageController
    let item:UsageTask
    private var points:[UsagePoint] {
        item.points.contains(where:{$0.observations != nil}) && !controller.exact.isEmpty ? controller.exact:item.points
    }
    var series:[UsagePlot.Sample] {
        var buckets=[Double:Int]()
        for row in controller.data.family(item.id) {
            for point in (row.id==item.id ? points:row.points) {buckets[floor(point.at/60)*60,default:0]+=point.count.total}
        }
        return buckets.map{.init(time:$0.key,value:Double($0.value))}.sorted{$0.time<$1.time}
    }
    func field(_ label:String,_ value:String,_ tint:Color=ink)->some View {
        HStack(spacing:12) {
            Text(label).foregroundStyle(meterMuted)
            Spacer(minLength:8)
            Text(value).monospacedDigit().foregroundStyle(tint).multilineTextAlignment(.trailing)
        }.frame(minHeight:19)
    }
    private func variants(_ path:KeyPath<UsagePoint,String>,fallback:String)->String {
        let values=Set(item.points.map{$0[keyPath:path]}.filter{!$0.isEmpty})
        return values.isEmpty ? (fallback.isEmpty ? "未知":fallback):values.sorted().joined(separator:" / ")
    }
    private var estimate:some View {
        VStack(alignment:.leading,spacing:7) {
            UsageSectionTitle(name:"订阅额度",note:"本机快照无法直接给出逐轮扣量")
            switch controller.data.estimate(item) {
            case .unknown(let why):
                field("本轮扣量","未知",amber)
                Text(why+"。不按 Token 比例分摊。").hint()
            case .observed(let before,let after):
                field(before.label+" · 低可信估算",String(format:"约 %.1f 个百分点",after.used-before.used),amber)
                Text("依据 "+UsageText.time(before.at)+" 至 "+UsageText.time(after.at)+" 的账户变化。当前采集范围内未发现并发，可能包含其他分区、设备或云端消耗。").hint()
            }
        }.meterCard()
    }
    private var header:some View {
        let t=item.turn
        return VStack(alignment:.leading,spacing:13) {
            HStack {
                Text(controller.name(item)).font(.system(size:17,weight:.semibold)).lineLimit(2)
                Spacer()
                Text(item.status(controller.now)).meterLabel(mint)
            }
            Text(item.project+"   /   "+item.provider+"   /   "+String(t.turn.prefix(8))).meterLabel()
            if let source=item.recovery {
                Label("已通过本地对账补回 · "+source.rawValue,systemImage:"checkmark.shield").meterLabel(mint)
            }
            Divider()
            HStack(alignment:.top,spacing:28) {
                VStack(spacing:7) {
                    field("开始",UsageText.date(t.start))
                    field("结束",t.end.map{UsageText.date($0)} ?? "—")
                    field("时长",t.end != nil || item.live(controller.now) ? UsageText.duration((t.end ?? controller.now)-t.start):"未知")
                }
                Divider()
                VStack(spacing:7) {
                    field("模型",variants(\.model,fallback:t.model))
                    field("推理",variants(\.effort,fallback:t.effort))
                    field("速度",variants(\.speed,fallback:t.speed))
                }
            }
        }.meterCard()
    }
    private var breakdown:some View {
        let c=item.family
        let cache=c.cached.flatMap{n in c.input>0 ? UsageText.percent(Double(n)*100/Double(c.input)):nil}
        return VStack(alignment:.leading,spacing:11) {
            UsageSectionTitle(name:"整轮 Token",note:item.partial ? "部分记录 · 可能缺失":item.children.isEmpty ? "本地日志实测":"含 \(item.children.count) 个已关联代理")
            Text(c.total>0 ? c.total.formatted():"暂无用量事件").font(.system(size:29,weight:.semibold,design:.rounded)).monospacedDigit().foregroundStyle(mint)
            if c.total>0 {
                GeometryReader { box in
                    HStack(spacing:0) {
                        Rectangle().fill(mint).frame(width:box.size.width*Double(c.cached ?? 0)/Double(c.total))
                        Rectangle().fill(accent).frame(width:box.size.width*Double(c.input-(c.cached ?? 0))/Double(c.total))
                        Rectangle().fill(meterBlue)
                    }.clipShape(Capsule())
                }.frame(height:8)
                HStack(alignment:.top,spacing:28) {
                    VStack(spacing:7) {
                        field("输入",c.input.formatted())
                        field("　缓存命中",c.cached?.formatted() ?? "未知",mint)
                        field("　非缓存",c.uncached?.formatted() ?? "未知",accent)
                    }
                    Divider()
                    VStack(spacing:7) {
                        field("输出",c.output.formatted(),meterBlue)
                        field("　其中推理",c.reasoning?.formatted() ?? "未知")
                        field("缓存命中率",cache ?? "未知")
                    }
                }
            }
            Text("总量按输入加输出计算。推理已包含在输出中，缓存命中已包含在输入中。").hint()
        }.meterCard()
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            header
            breakdown
            estimate
            if let root=item.link {
                Button("返回所属主任务"){controller.selected=root}.buttonStyle(.plain).foregroundStyle(mint)
            }
            if !item.children.isEmpty {
                VStack(alignment:.leading,spacing:9) {
                    UsageSectionTitle(name:"主任务与代理",note:"子代理按自身消耗列出，含下级代理")
                    UsageRank(name:"主任务自身",count:item.own.total,maxCount:item.family.total,color:mint)
                    ForEach(item.children,id:\.self){id in
                        if let child=controller.data.tasks[id] {
                            Button {controller.selected=id} label:{
                                UsageRank(name:"代理 "+String(child.turn.turn.prefix(6))+" · "+child.turn.model,count:child.own.total,maxCount:item.family.total,arrow:true)
                            }.buttonStyle(IslandRowStyle(radius:7))
                        }
                    }
                }.meterCard()
            }
            VStack(alignment:.leading,spacing:12) {
                UsageSectionTitle(name:"消耗时间线",note:"每分钟 Token")
                UsagePlot(samples:series,color:meterBlue,bars:true)
                Text("本线程 \(points.reduce(0){$0+$1.requests}) 条增量，直接带任务号 \(points.filter{$0.quality=="explicit"}.count) 条，按唯一任务区间关联 \(points.filter{$0.quality=="interval"}.count) 条。").hint()
            }.meterCard()
            if !points.isEmpty && !points.contains(where:{$0.observations != nil}) {
                DisclosureGroup("本线程逐次消耗 · 最近 100 条") {
                    LazyVStack(spacing:8) {
                        ForEach(Array(points.suffix(100).reversed()),id:\.fingerprint){p in
                            HStack {
                                Text(UsageText.time(p.at)).foregroundStyle(sub)
                                Text(p.model.isEmpty ? "未知模型":p.model).foregroundStyle(meterMuted)
                                Spacer()
                                Text("入 "+p.count.input.formatted()+"   出 "+p.count.output.formatted())
                                Text(p.count.total.formatted()).foregroundStyle(mint).frame(width:92,alignment:.trailing)
                            }.monospacedDigit()
                        }
                    }.padding(.top,9)
                }.meterCard()
            }
        }
    }
}
