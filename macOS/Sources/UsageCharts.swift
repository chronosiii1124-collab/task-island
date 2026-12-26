// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct UsagePlot:View {
    struct Sample:Identifiable {
        var time:Double,value:Double
        var cycle:String=""
        var id:Double {time}
    }
    let samples:[Sample]
    var color:Color=mint
    var percent=false
    var bars=false
    @MeterState private var hover:CGFloat?
    private func number(_ n:Double)->String {percent ? UsageText.percent(n):UsageText.short(Int(n))}
    var body:some View {
        if let first=samples.first,let last=samples.last {
            let span=max(1,last.time-first.time)
            let maxY=percent ? 100:max(1,(samples.map(\.value).max() ?? 0)*1.07)
            GeometryReader { box in
                let w=max(1,box.size.width-65),h=max(1,box.size.height-30)
                let margin:CGFloat=bars ? min(22,w/CGFloat(samples.count+1)/2):4
                let selected=hover.flatMap{pos in
                    let target=first.time+Double((pos-margin)/max(1,w-margin*2))*span
                    return samples.min{abs($0.time-target)<abs($1.time-target)}
                }
                ZStack(alignment:.topLeading) {
                    Canvas { ctx,_ in
                        func x(_ point:Sample)->CGFloat {
                            samples.count==1 ? w/2:margin+CGFloat((point.time-first.time)/span)*(w-2*margin)
                        }
                        func y(_ point:Sample)->CGFloat {h*(1-point.value/maxY)+4}
                        for i in 0...2 {
                            let ordinate=h*CGFloat(i)/2+4
                            var axis=Path();axis.move(to:CGPoint(x:0,y:ordinate));axis.addLine(to:CGPoint(x:w,y:ordinate))
                            ctx.stroke(axis,with:.color(.white.opacity(0.09)),style:StrokeStyle(lineWidth:1,dash:[3,4]))
                            let label=Text(number(maxY*Double(2-i)/2)).font(.system(size:10)).foregroundColor(meterMuted)
                            ctx.draw(label,at:CGPoint(x:w+8,y:ordinate),anchor:.leading)
                        }
                        if bars {
                            let spacing=zip(samples,samples.dropFirst()).map{x($1)-x($0)}.min() ?? 42
                            let width=max(1,min(34,spacing*0.68))
                            for p in samples {
                                let rect=CGRect(x:x(p)-width/2,y:y(p),width:width,height:max(1,h+4-y(p)))
                                ctx.fill(Path(roundedRect:rect,cornerRadius:min(4,width/2)),with:.color(color.opacity(selected==nil || p.time==selected?.time ? 0.98:0.45)))
                            }
                        } else {
                            var line=Path()
                            var prev:Sample?
                            for p in samples {
                                if let pre=prev,pre.cycle==p.cycle {
                                    line.addLine(to:CGPoint(x:x(p),y:y(pre)));line.addLine(to:CGPoint(x:x(p),y:y(p)))
                                } else {line.move(to:CGPoint(x:x(p),y:y(p)))}
                                prev=p
                            }
                            ctx.stroke(line,with:.color(color),style:StrokeStyle(lineWidth:2,lineCap:.round,lineJoin:.round))
                            for p in [first,last] {
                                ctx.fill(Path(ellipseIn:CGRect(x:x(p)-3,y:y(p)-3,width:6,height:6)),with:.color(color))
                            }
                        }
                        if let selected {
                            var guide=Path();guide.move(to:CGPoint(x:x(selected),y:0));guide.addLine(to:CGPoint(x:x(selected),y:h+5))
                            ctx.stroke(guide,with:.color(.white.opacity(0.45)),lineWidth:1)
                            ctx.fill(Path(ellipseIn:CGRect(x:x(selected)-3.5,y:y(selected)-3.5,width:7,height:7)),with:.color(.white))
                        }
                        for p in samples.count==1 ? [first]:[first,last] {
                            let label=Text(UsageText.date(p.time)).font(.system(size:10)).foregroundColor(meterMuted)
                            ctx.draw(label,at:CGPoint(x:p.time==first.time ? 0:w,y:h+20),anchor:p.time==first.time ? .leading:.trailing)
                        }
                    }
                    if let selected,let hover {
                        Text(UsageText.date(selected.time)+"   "+number(selected.value))
                            .font(.system(size:11,weight:.medium)).monospacedDigit()
                            .padding(.horizontal,9).padding(.vertical,5).background(islandBase,in:Capsule())
                            .offset(x:min(max(0,hover-90),max(0,w-205)),y:6).allowsHitTesting(false)
                    }
                }.contentShape(Rectangle()).onContinuousHover { phase in
                    switch phase {case .active(let p):hover=p.x;case .ended:hover=nil}
                }
            }.frame(height:125)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("从 "+number(first.value)+" 至 "+number(last.value)+"，共 \(samples.count) 个采样点")
        } else {
            Text("此时段暂无采样").meterLabel().frame(maxWidth:.infinity,minHeight:50)
        }
    }
}
struct UsageMetric:View {
    let label:String,number:String
    let color:Color
    var foot:String=""
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text(label).meterLabel()
            Text(number).font(.system(size:21,weight:.semibold,design:.rounded)).monospacedDigit()
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.65)
            if !foot.isEmpty {Text(foot).meterLabel()}
        }.meterCard(14)
    }
}
struct UsageSectionTitle:View {
    let name:String
    var note:String=""
    var body:some View {
        HStack(spacing:9) {
            Text(name).font(.system(size:14,weight:.semibold))
            Spacer()
            Text(note).meterLabel()
        }
    }
}
struct UsageRank:View {
    let name:String,count:Int,maxCount:Int
    var color:Color=accent
    var arrow=false
    var body:some View {
        HStack(spacing:12) {
            Text(name).lineLimit(1).truncationMode(.middle).frame(width:156,alignment:.leading)
            GeometryReader { box in
                ZStack(alignment:.leading) {
                    Capsule().fill(.white.opacity(0.07))
                    Capsule().fill(color).frame(width:box.size.width*Double(count)/Double(max(1,maxCount)))
                }
            }.frame(height:6)
            Text(UsageText.short(count)).monospacedDigit().frame(width:85,alignment:.trailing)
            if arrow {Image(systemName:"chevron.right").meterLabel()}
        }.frame(height:26).contentShape(Rectangle())
    }
}
struct UsageQuotaCard:View {
    let data:UsageSnapshot,q:UsageQuota,now:Double,range:Range<Double>
    let threshold:Int
    private func observed(_ period:UsagePeriod)->UsageMovement {
        let date=Date(timeIntervalSince1970:now)
        let start=period.interval(now:date,from:date,to:date).lowerBound
        return data.observedMovement(q,since:start)
    }
    private func movement(_ result:UsageMovement)->String {
        if let value=result.change {return String(format:"%.1f 个百分点",value)}
        return result.conflicted ? "待确认":"未知"
    }
    private func plot(_ samples:[UsageQuota])->[UsagePlot.Sample] {
        var anchor:UsageQuota?
        return samples.map { value in
            if anchor.map({!UsageQuotaTrend.compatible($0,value)}) ?? true {anchor=value}
            return UsagePlot.Sample(time:value.at,value:value.remaining,cycle:anchor?.cycle ?? value.cycle)
        }
    }
    var body:some View {
        let stale = !q.fresh(now)
        let expired=(q.reset ?? .infinity)<=now
        let color:Color=stale ? meterMuted:q.remaining<=Double(threshold) ? amber:mint
        let rows=data.snapshots(q,since:range.lowerBound).filter{range.contains($0.at)}
        let forecast=data.forecast(q,now:now)
        let today=observed(.today),week=observed(.week)
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:8) {
                Image(systemName:"gauge.with.dots.needle.50percent").meterIcon(color)
                Text("Codex · "+q.label).font(.system(size:15,weight:.semibold))
                Text(q.plan.uppercased()).meterLabel(accent).padding(.horizontal,7).padding(.vertical,3).background(accent.opacity(0.11),in:Capsule())
                if q.limit != "codex" {Text(q.limit).meterLabel()}
                Spacer()
                Text(stale ? "旧快照 · "+UsageText.date(q.at):"官方快照 · "+UsageText.time(q.at)).meterLabel(stale ? amber:meterMuted)
            }
            HStack(alignment:.firstTextBaseline,spacing:8) {
                Text(expired ? "—":UsageText.percent(q.remaining))
                    .font(.system(size:35,weight:.semibold,design:.rounded)).monospacedDigit().foregroundStyle(color)
                Text(expired ? "重置时间已过":stale ? "上次剩余":"剩余").foregroundStyle(sub)
                Spacer()
                Text((stale ? "上次已用 ":"已用 ")+UsageText.percent(q.used)).foregroundStyle(sub)
            }
            GeometryReader { box in
                ZStack(alignment:.leading){
                    Capsule().fill(.white.opacity(0.09))
                    Capsule().fill(LinearGradient(colors:[color.opacity(0.6),color],startPoint:.leading,endPoint:.trailing))
                        .frame(width:expired ? 0:box.size.width*q.remaining/100)
                }
            }.frame(height:8)
            HStack {
                if let reset=q.reset {
                    Text(UsageText.date(reset)+" 重置").meterLabel()
                    Spacer()
                    Text(expired ? "快照 "+UsageText.date(q.at):"距重置 "+UsageText.duration(reset-now)).meterLabel(sub)
                } else {Text("重置时间未知").meterLabel()}
            }
            HStack {
                Text("今日观测下降 "+movement(today)).meterLabel(sub)
                Spacer()
                Text("本周观测下降 "+movement(week)).meterLabel(sub)
            }.help("从日初或周一以来的首条可用快照起算。跨重置只累加各周期内的实测变化，缺失区间不外推。")
            if today.conflicted {
                Text("快照出现尚未确认的回落。保留原始余额，暂不累计有冲突的区间。").meterLabel(amber)
            } else if today.corrections>0 || today.drift {
                Text("原始余额按实显示。趋势按同周期起止差计算，今日已核实 \(today.corrections) 次短暂回落。").hint()
            }
            Divider()
            UsageSectionTitle(name:"剩余额度变化",note:"快照区间实测 · \(rows.count) 个采样点")
            UsagePlot(samples:plot(rows),color:mint,percent:true)
            if let f=forecast {
                HStack {
                    Text(String(format:"近 %.0f 分钟 · %.2f 个百分点 / 小时",f.coverage/60,f.rate)).meterLabel()
                    Spacer()
                    Text("预计可用 "+UsageText.duration(f.seconds)).meterLabel(f.shortfall>0 ? amber:mint)
                }
                if f.shortfall>0 {Label("按近期速度，预计提前 "+UsageText.duration(f.shortfall)+" 耗尽",systemImage:"clock.badge.exclamationmark").foregroundStyle(amber)}
            } else {Text("续航待确认。需在同一重置周期内至少 3 个快照覆盖 10 分钟，且有可信的净消耗。").hint()}
        }.meterCard(18)
    }
}
