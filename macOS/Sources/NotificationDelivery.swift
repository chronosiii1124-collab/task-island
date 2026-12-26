import Foundation
import Security
import Combine

protocol ReceiverVault {
    func put(_ codes:[String]) throws
    func read() throws -> [String]
    func remove() throws
}

// 使用本机钥匙串。偏好中只存开关和数量，界面不回显已存的推送码。
struct SystemReceiverVault:ReceiverVault {
    var channel:PushChannel = .wx
    private var key:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"local.taskisland.mac.pilot."+channel.rawValue.lowercased(),
         kSecAttrAccount as String:"receivers"]
    }
    private func check(_ status:OSStatus)throws {
        guard status==errSecSuccess else {throw NSError(domain:NSOSStatusErrorDomain,code:Int(status))}
    }
    func put(_ codes:[String])throws {
        let value=[kSecValueData as String:try JSONEncoder().encode(codes)]
        let status=SecItemUpdate(key as CFDictionary,value as CFDictionary)
        if status==errSecItemNotFound {
            var item=key
            item[kSecAttrLabel as String]="任务岛 · "+channel.rawValue
            item[kSecValueData as String]=value[kSecValueData as String]
            try check(SecItemAdd(item as CFDictionary,nil))
        } else {try check(status)}
    }
    func read()throws -> [String] {
        var query=key
        query[kSecReturnData as String]=true
        var raw:CFTypeRef?
        try check(SecItemCopyMatching(query as CFDictionary,&raw))
        return try JSONDecoder().decode([String].self,from:raw as? Data ?? Data())
    }
    func remove()throws {
        let status=SecItemDelete(key as CFDictionary)
        if status != errSecItemNotFound {try check(status)}
    }
}

enum PushChannel:String {
    case wx="WxPusher", bark="Bark"
    var prefix:String {self == .wx ? "wx" : "bark"}
    func valid(_ codes:[String])->Bool {
        if self == .bark {return codes.count==1 && BarkPush.valid(codes[0])}
        return (1...2).contains(codes.count) && Set(codes).count==codes.count && codes.allSatisfy(WxDelivery.valid)
    }
}

// 名称对应 Bark 自带的 .caf 文件。没有保存过设置时沿用旧版小步舞曲。
enum BarkCue:String,CaseIterable {
    case complete, waiting, failure
    init(_ phase:Phase) {
        switch phase {
        case .waiting:self = .waiting
        case .failed,.stopped:self = .failure
        default:self = .complete
        }
    }
    var title:String {
        switch self {
        case .complete:return "任务完成"
        case .waiting:return "等你处理"
        case .failure:return "失败或停止"
        }
    }
}

struct BarkSounds:Equatable {
    static let catalog:[(id:String,name:String)] = [
        ("glass","玻璃"),("chime","风铃"),("bell","铃铛"),("bloom","花开"),
        ("birdsong","鸟鸣"),("minuet","小步舞曲"),("silence","静音"),
        ("anticipate","期待"),("calypso","卡利普索"),("choo","汽笛"),
        ("descent","下降"),("electronic","电子音"),("fanfare","号角"),
        ("gotosleep","入睡"),("healthnotification","健康提示"),("horn","喇叭"),
        ("ladder","阶梯"),("mailsent","邮件发出"),("multiwayinvitation","群组邀请"),
        ("newmail","新邮件"),("newsflash","快讯"),("noir","黑色电影"),
        ("paymentsuccess","支付成功"),("shake","摇动"),("sherwoodforest","森林"),
        ("spell","魔法"),("suspense","悬念"),("telegraph","电报"),
        ("tiptoes","轻步"),("typewriters","打字机"),("update","更新"),("alarm","闹铃")
    ]
    static let key="barkSounds.v1"
    static let fallback="minuet"
    private(set) var choices=[String:String]()

    init(saved:[String:String]=[:]) {
        for cue in BarkCue.allCases {
            if let raw=saved[cue.rawValue],let name=Self.validName(raw) {choices[cue.rawValue]=name}
        }
    }
    // 只接受铃声名称。拒绝网址、路径、命令、疑似设备码和控制字符。
    static func validName(_ input:String)->String? {
        guard input.utf8.count<=128 else {return nil}
        var name=input.trimmingCharacters(in:.whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".caf") {name.removeLast(4)}
        guard name.count<=32,name==name.trimmingCharacters(in:.whitespaces),
              name.range(of:#"\A[\p{L}\p{N}][\p{L}\p{M}\p{N} _()-]*\z"#,options:.regularExpression) != nil,
              !["your_key","spt_","uid_","sk-","ghp_","github_pat_"].contains(where:name.lowercased().hasPrefix),
              catalog.contains(where:{$0.id==name}) || name.range(of:#"[A-Za-z0-9_-]{20,}"#,options:.regularExpression)==nil
        else {return nil}
        return name
    }
    func sound(_ cue:BarkCue)->String {
        choices[cue.rawValue] ?? choices[BarkCue.complete.rawValue] ?? Self.fallback
    }
    var summary:String {
        let name=sound(.complete)
        if sound(.waiting) != name || sound(.failure) != name {return "按状态设置"}
        return Self.catalog.first(where:{$0.id==name})?.name ?? "自定义"
    }
}

enum BarkPush {
    static let download="https://apps.apple.com/cn/app/id1403753865"
    static let endpoint=URL(string:"https://api.day.app/push")!
    static func valid(_ key:String)->Bool {
        key.range(of:#"\A[A-Za-z0-9_-]{12,128}\z"#,options:.regularExpression) != nil &&
            !key.hasPrefix("SPT_") && !key.hasPrefix("UID_") && !key.hasPrefix("pet-")
    }
    // Bark 的复制按钮可能给出带示例标题、正文或参数的地址。只提取第一段，绝不请求粘贴的地址。
    static func parse(_ input:String)->String? {
        let value=input.trimmingCharacters(in:.whitespacesAndNewlines)
        if valid(value) {return value}
        let prefix="https://api.day.app/"
        guard value.utf8.count<=4096,value.hasPrefix(prefix),
              !value.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {return nil}
        let key=String(value.dropFirst(prefix.count).prefix{!"/?#".contains($0)})
        return valid(key) ? key : nil
    }
    // 只返回固定文案，不能把包含设备码的输入拼进提示。
    static func invalidHint(_ input:String)->String {
        let prefix=input.prefix(4096).lowercased()
        if prefix.contains("your_key") {
            return "YOUR_KEY 是示例占位符。请在 Bark 点「去开启」，允许通知。等设备注册后，在「复制」右侧菜单选「复制Key」。"
        }
        if prefix.hasPrefix("curl ") {
            return "你复制了示例命令。请点 Bark「复制」右侧的下箭头，选择「复制Key」，再粘贴。"
        }
        return "请粘贴 Bark 的设备码或官方推送地址。点「使用教程」查看取码步骤。"
    }
    static func request(_ key:String,summary:String,body:String,sound:String)->URLRequest? {
        guard valid(key),BarkSounds.validName(sound)==sound else {return nil}
        var r=URLRequest(url:endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        r.httpMethod="POST"
        r.setValue("application/json; charset=utf-8",forHTTPHeaderField:"Content-Type")
        let payload=["title":summary,"body":body,"device_key":key,"group":"任务岛","level":"active","sound":sound]
        guard let data=try? JSONEncoder().encode(payload) else {return nil}
        r.httpBody=data
        return r
    }
    static func response(_ data:Data?,http:Int)->WxDelivery.Reply {
        struct Reply:Decodable {let code:Int}
        if (400...499).contains(http) {return .rejected}
        guard http==200,let data,let reply=try? JSONDecoder().decode(Reply.self,from:data) else {return .unconfirmed}
        return reply.code==200 ? .accepted : .rejected
    }
}

// 推送码只在用户点保存或发送时使用。固定 HTTPS 地址，拒绝重定向。
private final class DirectPushSession:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,
                    completionHandler:@escaping (URLRequest?)->Void) {completionHandler(nil)}
}

enum WxDelivery {
    static let download="https://wxpusher.zjiecode.com/download/"
    static let instructions=URL(string:"https://wxpusher.zjiecode.com/docs/spt.html")!
    // 服务方公开的固定取码入口。按用户点击才在浏览器打开。
    private static let session=URLSession(configuration:.ephemeral,delegate:DirectPushSession(),delegateQueue:nil)
    enum Reply:Equatable {case accepted,partial,rejected,unconfirmed}
    static func valid(_ code:String)->Bool {
        code.range(of:"^SPT_[a-zA-Z0-9_-]{8,160}$",options:.regularExpression) != nil
    }
    static func request(_ codes:[String],summary:String,body:String)->URLRequest? {
        guard (1...2).contains(codes.count),codes.allSatisfy(valid) else {return nil}
        var payload:[String:Any]=["contentType":1,"summary":String(summary.prefix(80)),"content":body]
        if codes.count==1 {payload["spt"]=codes[0]} else {payload["sptList"]=codes}
        var request=URLRequest(url:URL(string:"https://wxpusher.zjiecode.com/api/send/message/simple-push")!,timeoutInterval:15)
        request.httpMethod="POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        guard let data=try? JSONSerialization.data(withJSONObject:payload) else {return nil}
        request.httpBody=data
        return request
    }
    static func response(_ data:Data?,http:Int,expected:Int)->Reply {
        guard (200..<300).contains(http),let data,
              let root=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let code=root["code"] as? Int else {return .unconfirmed}
        guard code==1000,root["success"] as? Bool != false else {return .rejected}
        if let destinations=root["data"] as? [[String:Any]] {
            let successes=destinations.filter{($0["code"] as? Int)==1000}.count
            if successes==0 {return .rejected}
            if successes<expected || successes != destinations.count {return .partial}
        }
        return .accepted
    }
    static func post(_ request:URLRequest,expected:Int,done:@escaping (Reply)->Void) {
        session.dataTask(with:request){data,response,error in
            let status=(response as? HTTPURLResponse)?.statusCode ?? 0
            let result:Reply
            if error != nil {result = .unconfirmed}
            else if request.url == BarkPush.endpoint {result=BarkPush.response(data,http:status)}
            else {result=Self.response(data,http:status,expected:expected)}
            DispatchQueue.main.async {done(result)}
        }.resume()
    }
}

enum BarkDisplay:String,CaseIterable {
    case number, app, project, task
    var name:String {
        switch self {
        case .number:return "仅编号"
        case .app:return "软件名"
        case .project:return "软件和项目"
        case .task:return "任务简称"
        }
    }
}

final class SystemDelivery:ObservableObject {
    typealias Transport=(URLRequest,Int,@escaping (WxDelivery.Reply)->Void)->Void
    private let defaults:UserDefaults
    private let vault:ReceiverVault
    private let post:Transport
    let channel:PushChannel
    private var generation=0
    @Published private(set) var sounds:BarkSounds
    @Published private(set) var auditioning=false
    @Published private(set) var auditionFeedback=""
    func saveSounds(_ selection:BarkSounds) {
        guard channel == .bark,count==1 else {return}
        defaults.set(selection.choices,forKey:BarkSounds.key)
        sounds=selection
    }
    func clearAuditionFeedback() {
        if !auditioning {auditionFeedback=""}
    }
    // 试听单独收回执，不确认锁屏测试，也不触发自动提醒或任务去重。
    func audition(_ choice:String) {
        guard channel == .bark,count==1,!testing,!auditioning else {return}
        guard let sound=BarkSounds.validName(choice) else {auditionFeedback="请检查铃声名称。";return}
        guard let codes=try? vault.read(),codes.count==1,
              let request=BarkPush.request(codes[0],summary:"铃声试听",body:"iPhone 提醒音",sound:sound) else {
            auditionFeedback="无法读取设备码，请检查钥匙串。";return
        }
        let version=generation
        auditioning=true
        auditionFeedback="正在发送试听…"
        post(request,1) { [weak self] reply in
            guard let self,self.generation==version,self.auditioning else {return}
            self.auditioning=false
            if case .accepted=reply {
                self.auditionFeedback=sound=="silence" ? "Bark 已受理，静音只显示通知。" : "Bark 已受理，请在 iPhone 上听一下。"
            } else {
                self.auditionFeedback="未确认送达，请检查网络、设备码和手机通知。"
            }
        }
    }

    @Published private(set) var count:Int
    @Published private(set) var enabled:Bool
    @Published private(set) var testing=false
    @Published private(set) var acceptedTest:UUID?
    @Published private(set) var message=""
    @Published private(set) var problem=false
    @Published var includeNames:Bool {didSet {defaults.set(includeNames,forKey:channel.prefix+"IncludeNames")}}
    @Published var barkDisplay:BarkDisplay {
        didSet {
            guard channel == .bark else {return}
            defaults.set(barkDisplay.rawValue,forKey:"barkDisplay")
            // Older builds must not fall back to sending a task name in app/project mode.
            includeNames=barkDisplay == .task
        }
    }
    @Published private(set) var confirmed:Bool
    init(defaults:UserDefaults,channel:PushChannel = .wx,vault:ReceiverVault?=nil,post:@escaping Transport=WxDelivery.post) {
        self.defaults=defaults
        self.channel=channel
        self.vault=vault ?? SystemReceiverVault(channel:channel)
        self.post=post
        sounds=BarkSounds(saved:defaults.dictionary(forKey:BarkSounds.key) as? [String:String] ?? [:])
        let saved=defaults.integer(forKey:channel.prefix+"ReceiverCount")
        let verified=channel == .wx || (saved==1 && defaults.bool(forKey:"barkConfirmed"))
        count=saved
        confirmed=verified
        enabled=defaults.bool(forKey:channel.prefix+"Enabled") && saved>0 && verified
        let legacyNames=defaults.bool(forKey:channel.prefix+"IncludeNames")
        includeNames=legacyNames
        barkDisplay=BarkDisplay(rawValue:defaults.string(forKey:"barkDisplay") ?? "") ?? (legacyNames ? .task : .number)
    }
    // 只有用户在手机上看到这一次测试后才能确认。HTTP 受理不会开启自动提醒。
    func confirmLockScreen(_ receipt:UUID) {
        guard channel == .bark,count==1,acceptedTest==receipt,!testing else {return}
        confirmed=true
        defaults.set(true,forKey:"barkConfirmed")
        acceptedTest=nil
        status("已确认锁屏收到测试。"+(enabled ? "自动提醒已开启。" : "可以开启自动提醒。"))
    }
    private func resetConfirmation(){
        guard channel == .bark else {return}
        confirmed=false
        barkDisplay = .number
        defaults.removeObject(forKey:"barkConfirmed")
    }
    private func status(_ text:String,error:Bool=false) {problem=error;message=text}
    // 只在用户点击时查找本机已有记录。恢复数量不写入推送码、不发送、不自动开启。
    @discardableResult func restoreBinding()->Bool {
        guard count==0,!testing else {return false}
        do {
            let stored=try vault.read()
            guard channel.valid(stored) else {
                status("未找到有效绑定。请重新粘贴"+(channel == .bark ? " Bark 推送地址。" : "个人推送码。"),error:true)
                return false
            }
            setEnabled(false)
            resetConfirmation()
            includeNames=false
            count=stored.count
            defaults.set(count,forKey:channel.prefix+"ReceiverCount")
            status("已恢复本机绑定。自动提醒保持关闭。请先做一次锁屏测试。")
            return true
        } catch {
            let e=error as NSError
            status(e.domain==NSOSStatusErrorDomain && e.code==Int(errSecItemNotFound)
                   ? "本机未找到旧绑定。请从手机「我的 → SPT」重新配对。"
                   : "钥匙串暂不可读，未更改绑定。请核对本机授权。",error:true)
            return false
        }
    }
    func setEnabled(_ on:Bool) {
        guard !on || (count>0 && confirmed) else {return}
        generation+=1
        auditioning=false
        auditionFeedback=""
        testing=false
        acceptedTest=nil
        enabled=on
        defaults.set(on,forKey:channel.prefix+"Enabled")
        status(on ? "已开启。任务完成、失败或需要处理时会自动发送。" : "自动提醒已关闭。")
    }
    @discardableResult func save(_ inputs:[String])->Bool {
        var codes=inputs.map{$0.trimmingCharacters(in:.whitespacesAndNewlines)}.filter{!$0.isEmpty}
        if channel == .bark {
            guard codes.count==1,let key=BarkPush.parse(codes[0]) else {
                status(BarkPush.invalidHint(codes.first ?? ""),error:true);return false
            }
            codes=[key]
        }
        guard channel.valid(codes) else {status("请填写完整且不同的 SPT_ 推送码。",error:true);return false}
        do {try vault.put(codes)} catch {status("未能写入本机钥匙串，原设置已保留。",error:true);return false}
        setEnabled(false)
        resetConfirmation()
        includeNames=false
        count=codes.count
        defaults.set(count,forKey:channel.prefix+"ReceiverCount")
        status("已保存。先锁屏测试，收到后再打开自动提醒。")
        return true
    }
    func remove(){
        do {try vault.remove()} catch {status("未能从钥匙串移除，请重试。",error:true);return}
        setEnabled(false)
        resetConfirmation()
        includeNames=false
        count=0
        defaults.removeObject(forKey:channel.prefix+"ReceiverCount")
        status("")
    }
    func test(){
        guard !testing,!auditioning,count>0 else {return}
        acceptedTest=nil
        let stamp=Date().formatted(date:.omitted,time:.standard)
        let compact = channel == .bark && (barkDisplay == .app || barkDisplay == .project)
        dispatch(summary:compact ? "模拟任务已完成" : "任务岛 · 模拟任务已完成 · "+stamp,body:"锁屏测试 · "+stamp,test:true)
    }
    func notify(_ note:Notice){
        guard enabled else {return}
        if channel == .bark {
            switch barkDisplay {
            case .project,.app:
                let job=note.job
                let app=job.phoneApp ?? "Mac"
                let state=note.milegroupa==nil && job.phase == .done ? "已完成" : note.label
                let project=barkDisplay == .project ? job.phoneProject : nil
                let context=project.flatMap { name -> String? in
                    guard name != "任务岛",name != app else {return nil}
                    return String(name.prefix(16))+" · "
                } ?? ""
                dispatch(summary:app,body:context+state,test:false,cue:BarkCue(job.phase))
            case .number,.task:
                let name=barkDisplay == .task ? Job.brief(note.job.displayName) : nil
                dispatch(summary:"任务岛 · "+note.label,body:name.map{$0+"\n"+note.publicText} ?? note.publicText,test:false,cue:BarkCue(note.job.phase))
            }
            return
        }
        let label=includeNames ? Job.brief(note.job.displayName) : nil
        let summary=note.label+" · "+(label ?? "Mac 任务 "+note.job.code)
        dispatch(summary:summary,body:label.map{$0+"\n"+note.publicText} ?? note.publicText,test:false)
    }
    private func dispatch(summary:String,body:String,test:Bool,cue:BarkCue = .complete){
        guard let codes=try? vault.read(),codes.count==count,channel.valid(codes),
              let request=channel == .bark ? BarkPush.request(codes[0],summary:summary,body:body,sound:sounds.sound(cue)) :
                WxDelivery.request(codes,summary:summary,body:body) else {
            status("无法读取推送码，请检查钥匙串或重新填写。",error:true);return
        }
        let version=generation
        if test {testing=true;status("正在发送测试…")}
        post(request,count) { [weak self] result in
            guard let self,self.generation==version else {return}
            if test {self.testing=false}
            else if self.testing {return}
            switch result {
            case .accepted:
                if test {
                    self.acceptedTest=UUID()
                    self.status(self.channel.rawValue+" 已受理「"+body+"」。请先看锁屏和通知栏，再打开应用核对时间。")
                } else if self.problem {
                    self.status(self.channel.rawValue+" 已受理最新一条提醒。")
                }
            case .partial:self.status("只有部分接收端通过验证，请逐一核对推送码。",error:true)
            case .rejected:self.status(self.channel.rawValue+" 未受理，请核对绑定的设备或稍后重试。",error:true)
            case .unconfirmed:self.status("没有获得有效回执。请检查网络及手机通知栏。",error:true)
            }
        }
    }
}
