import SwiftUI
import AppKit

// 两枚短音写成内存 WAV，通过应用的媒体输出播放。无需通知权限或外部音频文件。
enum IslandChime {
    static let wave=makeWave(question:false)
    static let questionWave=makeWave(question:true)
    private static func makeWave(question:Bool)->Data {
        let rate=44100,count=question ? rate*8/10 : rate*6/10
        var bytes=Data()
        bytes.reserveCapacity(44+2*count)
        func put<T:FixedWidthInteger>(_ n:T) {
            var value=n.littleEndian
            withUnsafeBytes(of:&value){bytes.append(contentsOf:$0)}
        }
        bytes.append(contentsOf:"RIFF".utf8);put(UInt32(36+2*count))
        bytes.append(contentsOf:"WAVEfmt ".utf8);put(UInt32(16))
        put(UInt16(1));put(UInt16(1));put(UInt32(rate));put(UInt32(rate*2))
        put(UInt16(2));put(UInt16(16))
        bytes.append(contentsOf:"data".utf8);put(UInt32(count*2))
        func bell(_ t:Double,_ hz:Double)->Double {
            guard t>0 else {return 0}
            let angle=t*hz*2*Double.pi
            let envelope=min(1,t/0.009)*exp(-8.5*t)
            return envelope*(sin(angle)+0.13*sin(2*angle)*exp(-12*t))
        }
        for i in 0..<count {
            let t=Double(i)/Double(rate)
            // A spaced, falling pair for input. Completion retains its brief rising interval.
            let tone=question ? 0.44*bell(t,880)+0.49*bell(t-0.235,659.255)
                              : 0.31*bell(t,659.255)+0.36*bell(t-0.115,987.767)
            let fade=min(1,Double(count-i-1)/1000)
            put(Int16(32767*tone*fade))
        }
        return bytes
    }
    private static let sound=NSSound(data:wave)
    private static let questionSound=NSSound(data:questionWave)
    static func playQuestion()->Bool {play(questionSound)}
    static func play()->Bool {play(sound)}
    private static func play(_ sound:NSSound?)->Bool {
        guard let sound else {return false}
        if sound.isPlaying {sound.stop()}
        sound.currentTime=0
        return sound.play()
    }
}

// 悬浮条、展开列表和主窗口共用一套颜色。只有窗口背景参与桌面混合。
let islandBase=Color(red:0.042,green:0.043,blue:0.062)
let ink=Color.white
let sub=Color.white.opacity(0.80)
let accent=Color(red:0.72,green:0.69,blue:1)
let mint=Color(red:0.52,green:0.90,blue:0.80)
let amber=Color(red:1,green:0.73,blue:0.46)
let controlFill=Color.white.opacity(0.09)

extension Phase {
    var tint:Color {
        switch self {
        case .running:return accent
        case .done:return mint
        case .stopped:return sub
        case .failed,.unknown,.waiting:return amber
        }
    }
}

// The two repeating indicators animate on the compositor. No frame clock
// invalidates the task list, text or quota cards while a task is running.
private struct IslandMotion:NSViewRepresentable {
    let tint:Color?  // nil for the five-bar waveform
    final class Surface:NSView {
        private var segments=[CALayer]()
        private var tint:CGColor?
        private var previous=CGSize.zero
        override func hitTest(_ point:NSPoint)->NSView? {nil}
        override init(frame:NSRect) {
            super.init(frame:frame)
            wantsLayer=true
            setAccessibilityElement(false)
        }
        required init?(coder:NSCoder){nil}
        func configure(_ color:CGColor?) {
            if !segments.isEmpty && tint==color {return}
            tint=color;previous = .zero
            segments.forEach{$0.removeFromSuperlayer()};segments=[]
            let palette:[CGColor]
            if let color {palette=[color]} else {
                palette=[NSColor.systemCyan.cgColor,NSColor(calibratedRed:0.57,green:0.71,blue:1,alpha:1).cgColor,
                         NSColor(accent).cgColor,NSColor(calibratedRed:0.84,green:0.71,blue:1,alpha:1).cgColor,
                         NSColor(calibratedRed:0.94,green:0.8,blue:1,alpha:1).cgColor]
            }
            for c in palette {
                let part=CALayer()
                part.backgroundColor=c
                segments.append(part);layer?.addSublayer(part)
            }
            needsLayout=true
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            previous = .zero
            if window==nil {segments.forEach{$0.removeAllAnimations()}}
            else {needsLayout=true}
        }
        override func layout(){
            super.layout()
            guard bounds.size != previous,window != nil,bounds.width>0,bounds.height>0 else{return}
            previous=bounds.size
            let wave=tint==nil
            CATransaction.begin();CATransaction.setDisableActions(true)
            defer {CATransaction.commit()}
            for (index,part) in segments.enumerated() {
                let h=wave ? CGFloat([7,14,21,13,7][index])*bounds.height/22:bounds.height
                let width=bounds.width*(wave ? 3.0/25:0.28)
                let mid=wave ? bounds.midX+CGFloat(index-2)*5.2*bounds.width/25:bounds.midX
                part.bounds=CGRect(x:0,y:0,width:width,height:h)
                part.position=CGPoint(x:mid,y:bounds.midY)
                part.cornerRadius=min(width,h)/2
                let anim=CAKeyframeAnimation(keyPath:wave ? "transform.scale.y":"position.x")
                anim.duration=Double.pi*2/(wave ? 5:2.35)
                anim.values=(0...40).map { step -> NSNumber in
                    let phase=Double(step)*Double.pi/20+Double(index)*1.25
                    let value=wave ? 0.76+0.24*sin(phase):Double(self.bounds.midX)+0.36*Double(self.bounds.width)*sin(phase)
                    return NSNumber(value:value)
                }
                anim.repeatCount = .infinity
                part.add(anim,forKey:"island")
            }
        }
    }
    func makeNSView(context:Context)->Surface {Surface(frame:.zero)}
    func updateNSView(_ view:Surface,context:Context) {view.configure(tint.map{NSColor($0).cgColor})}
}

struct Wave:View {
    var active=true
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        Group {
            if active && !reduce {
                IslandMotion(tint:nil).allowsHitTesting(false).accessibilityHidden(true)
            } else {
                HStack(spacing:2.2) {
                    ForEach(0..<5,id:\.self){i in
                        let palette:[Color]=[.cyan,Color(red:0.57,green:0.71,blue:1),accent,Color(red:0.84,green:0.71,blue:1),Color(red:0.94,green:0.8,blue:1)]
                        Capsule().fill(palette[i]).frame(width:3,height:CGFloat([7,14,21,13,7][i]))
                    }
                }
            }
        }.frame(width:25,height:22)
    }
}

extension Job {
    func clock(_ now:Double)->String{
        let s=max(0,Int((inProgress ? now : updated)-start))
        if s>=3600 {return String(format:"%d:%02d:%02d",s/3600,s/60%60,s%60)}
        return String(format:"%02d:%02d",s/60,s%60)
    }
}
struct ThinBar:View {
    var percent:Int?
    var color:Color
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        GeometryReader { geo in
            let width=geo.size.width
            ZStack(alignment:.leading) {
                Capsule().fill(Color.white.opacity(0.155))
                if let p=percent {
                    Capsule().fill(color).frame(width:width*CGFloat(p)/100)
                } else {
                    if reduce {
                        Capsule().fill(color).frame(width:width*0.28).offset(x:width*0.35)
                    } else {
                        IslandMotion(tint:color).frame(width:width,height:3).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
        }.frame(height:3)
    }
}

struct PetStrip:View {
    @ObservedObject var store:Store
    var focus:Job? {store.focus}
    var attention:Bool { !store.waiting.isEmpty }
    var decision:Job? {
        if let item=store.transient?.job,item.needsInput {return item}
        return store.decisions.first
    }
    // 窄条只显示状态，不把任务名称片段当成状态。任务名在展开列表和辅助功能中可读。
    var label:String {
        if let hint=store.navigationHint {return hint}
        func count(_ value:Int,_ state:String)->String {
            (value>99 ? "99+" : String(value))+" 项"+state
        }
        if store.visibleJobs.contains(where:{$0.runningWithQuestion}),store.transient?.job.phase.result != true {
            let pending=store.visibleJobs.filter(\.needsInput).count
            return "\(store.active.count) 进行中 · \(pending) 待确认"
        }
        if let choice=decision {
            if store.decisions.count>1 {return count(store.decisions.count,"等你确认")}
            let program=choice.turnApp?.shortName ?? choice.program
            return (program.count>9 ? "" : program+" ")+choice.phaseLabel
        }
        if let note=store.transient {
            if let step=note.milegroupa {return "进度 \(step)%"}
            if let app=note.job.turnApp {return app.shortName+" "+note.label}
            if note.job.program=="Muse" && note.job.phase == .done {
                return note.job.displayName.count<=8 ? note.job.displayName : "Muse 本轮结束"
            }
            if note.job.isConversation && note.job.phase == .done {return "1 项本轮结束"}
            return "1 项"+note.job.phase.text
        }
        if let job=focus,store.active.count==1,let app=job.turnApp {
            return job.clock(store.now).count>5 ? app.shortName : app.shortName+" 进行中"
        }
        if focus != nil {return count(store.active.count,"进行中")}
        if store.waiting.contains(where:{$0.phase == .unknown && ($0.turnApp == .codex || $0.turnApp == .orca)}) {return "状态待确认"}
        if attention {return count(store.waiting.count,"待处理")}
        let unread=store.visibleJobs.filter{$0.phase.result}.count
        if unread>0 {return count(unread,"未读")}
        return store.emptyText
    }
    var chevron:String { store.expanded ? "chevron.down" : "chevron.up" }
    var accessibleName:String {
        if let hint=store.navigationHint {return hint}
        let task=decision ?? store.transient?.job ?? store.compactCompletion ?? focus
        return [label,task?.islandTitle,task?.percent.map{"\($0)%"},store.usage.quota.map{$0.label+"剩余 "+UsageText.percent($0.remaining)}].compactMap{$0}.joined(separator:"，")
    }
    var body:some View {
        let joined=store.expanded && store.islandAnnouncement==nil && store.usageNotice==nil
        HStack(spacing:7) {
            if store.navigationHint != nil {
                Image(systemName:"macwindow").font(.system(size:13)).foregroundStyle(amber)
            } else if decision != nil {
                Image(systemName:"questionmark.circle.fill").font(.system(size:15)).foregroundStyle(amber)
            } else if store.compactCompletion != nil {
                Image(systemName:"checkmark.circle.fill").font(.system(size:14)).foregroundStyle(mint)
            } else if focus==nil && attention {
                Image(systemName:attention ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size:14)).foregroundStyle(attention ? amber : mint)
            } else {Wave(active:focus != nil).scaleEffect(0.9).frame(width:24,height:21)}
            VStack(spacing:3) {
                HStack(spacing:4) {
                    Text(label).font(.system(size:12,weight:.semibold)).foregroundStyle(decision==nil ? ink : amber)
                        .lineLimit(1).minimumScaleFactor(0.82).allowsTightening(true)
                    Spacer(minLength:0)
                    if store.navigationHint==nil,store.transient==nil,decision==nil,let j=focus {
                        Text(j.percent.map{"\($0)%"} ?? j.clock(store.now))
                            .font(.system(size:12,weight:.semibold,design:.rounded)).monospacedDigit().foregroundStyle(accent).fixedSize()
                    }
                    if let q=store.usage.quota {
                        HStack(spacing:3) {
                            Circle().fill(q.remaining<=Double(store.usage.settings.alerts.percent) ? amber:mint).frame(width:5,height:5)
                            Text(UsageText.percent(q.remaining)).monospacedDigit()
                        }.font(.system(size:11,weight:.semibold)).foregroundStyle(ink)
                         .frame(width:50,height:18).background(controlFill,in:Capsule())
                         .help(q.label+"剩余 · "+q.plan)
                    }
                    Image(systemName:chevron)
                        .font(.system(size:10,weight:.semibold)).foregroundStyle(accent)
                        .frame(width:11).accessibilityHidden(true)
                }
                if let job=focus,store.navigationHint==nil,store.transient==nil,decision==nil {
                    ThinBar(percent:job.percent,color:accent)
                }
            }
        }.padding(.horizontal,17)
         .frame(width:store.compactWidth,height:StripGeometry.compact.height)
         .background(islandBase.opacity(joined ? 0 : 1),in:Capsule())
         .overlay(Capsule().strokeBorder(.white.opacity(joined ? 0 : 0.14),lineWidth:0.8))
         .contentShape(Rectangle()).preferredColorScheme(.dark)
         .accessibilityLabel("任务岛，"+accessibleName)
         .accessibilityValue(store.expanded ? "已展开" : "已收起")
         .accessibilityHint("点击固定或收起任务，右键可选择设置或退出")
    }
}
