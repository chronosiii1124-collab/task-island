// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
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
    private var key:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"local.taskisland.mac.pilot.bark",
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
            item[kSecAttrLabel as String]="任务岛预览版 · Bark"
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

// 推送码只在用户点保存或发送时使用。固定 HTTPS 地址，拒绝重定向。
private final class DirectPushSession:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,
                    completionHandler:@escaping (URLRequest?)->Void) {completionHandler(nil)}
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
    // 所有真实提醒都必须从这份固定文案中选择。任务名、项目路径和用户输入不进入请求。
    fileprivate struct Message {
        let title:String
        let body:String
        let isTest:Bool

        private init(title:String,body:String,isTest:Bool) {
            self.title=title
            self.body=body
            self.isTest=isTest
        }

        static func audition()->Message {
            Message(title:"铃声试听",body:"iPhone 提醒音",isTest:false)
        }

        static func test()->Message {
            let time=Date().formatted(date:.omitted,time:.standard)
            return Message(title:"模拟任务已完成",body:"锁屏测试 · "+time,isTest:true)
        }

        static func notification(_ note:Notice)->Message? {
            guard note.milestone==nil else {return nil}
            let job=note.job
            let app:String
            switch job.turnApp {
            case .codex:app="Codex"
            case .antigravity:app="反重力"
            case .dsh:app="DeepSeek"
            case nil:
                switch job.program {
                case "Codex":app="Codex"
                case "Antigravity","反重力":app="反重力"
                case "DeepSeek Harness","DeepSeek":app="DeepSeek"
                default:app="Mac"
                }
            }
            let state:String
            switch job.phase {
            case .done:state="已完成"
            case .failed:state="失败"
            case .stopped:state="已停止"
            case .waiting:
                state=job.needsInput ? (app=="Codex" ? "等你选择" : "等你确认") : "待处理"
            case .running,.unknown:return nil
            }
            return Message(title:app,body:state,isTest:false)
        }
    }

    fileprivate static func request(_ key:String,message:Message,sound:String)->URLRequest? {
        guard valid(key),BarkSounds.validName(sound)==sound else {return nil}
        var r=URLRequest(url:endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        r.httpMethod="POST"
        r.setValue("application/json; charset=utf-8",forHTTPHeaderField:"Content-Type")
        let payload=["title":message.title,"body":message.body,"device_key":key,
                     "group":"任务岛","level":"active","sound":sound]
        guard let data=try? JSONEncoder().encode(payload) else {return nil}
        r.httpBody=data
        return r
    }

    enum Reply:Equatable {case accepted,rejected,unconfirmed}
    static func response(_ data:Data?,http:Int)->Reply {
        struct Receipt:Decodable {let code:Int}
        if (400...499).contains(http) {return .rejected}
        guard http==200,let data,let receipt=try? JSONDecoder().decode(Receipt.self,from:data) else {return .unconfirmed}
        return receipt.code==200 ? .accepted : .rejected
    }

    private static let session=URLSession(configuration:.ephemeral,delegate:DirectPushSession(),delegateQueue:nil)
    static func post(_ request:URLRequest,expected:Int,done:@escaping (Reply)->Void) {
        guard expected==1,request.url==endpoint,request.httpMethod=="POST" else {done(.rejected);return}
        session.dataTask(with:request){data,result,error in
            let status=(result as? HTTPURLResponse)?.statusCode ?? 0
            let reply:Reply=error==nil ? response(data,http:status) : .unconfirmed
            DispatchQueue.main.async {done(reply)}
        }.resume()
    }
}

final class SystemDelivery:ObservableObject {
    typealias Transport=(URLRequest,Int,@escaping (BarkPush.Reply)->Void)->Void
    private let defaults:UserDefaults
    private let vault:ReceiverVault
    private let post:Transport
    private var generation=0
    @Published private(set) var sounds:BarkSounds
    @Published private(set) var auditioning=false
    @Published private(set) var auditionFeedback=""
    func saveSounds(_ selection:BarkSounds) {
        guard count==1 else {return}
        defaults.set(selection.choices,forKey:BarkSounds.key)
        sounds=selection
    }
    func clearAuditionFeedback() {
        if !auditioning {auditionFeedback=""}
    }
    // 试听单独收回执，不确认锁屏测试，也不触发自动提醒或任务去重。
    func audition(_ choice:String) {
        guard count==1,!testing,!auditioning else {return}
        guard let sound=BarkSounds.validName(choice) else {auditionFeedback="请检查铃声名称。";return}
        guard let codes=try? vault.read(),codes.count==1,
              let request=BarkPush.request(codes[0],message:.audition(),sound:sound) else {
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
    @Published private(set) var confirmed:Bool
    @Published private(set) var testing=false
    @Published private(set) var acceptedTest:UUID?
    @Published private(set) var message=""
    @Published private(set) var problem=false

    init(defaults:UserDefaults,vault:ReceiverVault=SystemReceiverVault(),post:@escaping Transport=BarkPush.post) {
        self.defaults=defaults
        self.vault=vault
        self.post=post
        sounds=BarkSounds(saved:defaults.dictionary(forKey:BarkSounds.key) as? [String:String] ?? [:])
        let bound=defaults.integer(forKey:"barkReceiverCount")==1
        let verified=bound && defaults.bool(forKey:"barkConfirmed")
        count=bound ? 1 : 0
        confirmed=verified
        enabled=verified && defaults.bool(forKey:"barkEnabled")
    }

    // HTTP 受理只给出一次确认机会。用户看到锁屏通知并确认后，还需手动开启自动提醒。
    func confirmLockScreen(_ receipt:UUID) {
        guard count==1,acceptedTest==receipt,!testing else {return}
        acceptedTest=nil
        confirmed=true
        defaults.set(true,forKey:"barkConfirmed")
        status("已确认锁屏收到测试。"+(enabled ? "自动提醒已开启。" : "可以开启自动提醒。"))
    }

    private func status(_ text:String,error:Bool=false) {problem=error;message=text}

    private func resetBinding(bound:Bool) {
        setEnabled(false)
        confirmed=false
        defaults.removeObject(forKey:"barkConfirmed")
        count=bound ? 1 : 0
        if bound {defaults.set(1,forKey:"barkReceiverCount")}
        else {defaults.removeObject(forKey:"barkReceiverCount")}
    }

    @discardableResult func restoreBinding()->Bool {
        guard count==0,!testing else {return false}
        do {
            let stored=try vault.read()
            guard stored.count==1,BarkPush.valid(stored[0]) else {
                status("未找到有效绑定。请重新粘贴 Bark 推送地址。",error:true)
                return false
            }
            resetBinding(bound:true)
            status("已恢复本机绑定。自动提醒保持关闭。请先做一次锁屏测试。")
            return true
        } catch {
            let e=error as NSError
            status(e.domain==NSOSStatusErrorDomain && e.code==Int(errSecItemNotFound)
                   ? "未找到预览版的绑定。请粘贴 Bark 设备码。"
                   : "钥匙串暂不可读，未更改绑定。请核对本机授权。",error:true)
            return false
        }
    }

    func setEnabled(_ on:Bool) {
        guard !on || (count==1 && confirmed && !testing) else {return}
        generation+=1
        auditioning=false
        auditionFeedback=""
        testing=false
        acceptedTest=nil
        enabled=on
        defaults.set(on,forKey:"barkEnabled")
        status(on ? "已开启。任务结束或需要处理时会自动发送。" : "自动提醒已关闭。")
    }

    @discardableResult func save(_ inputs:[String])->Bool {
        guard inputs.count==1,let key=BarkPush.parse(inputs[0]) else {
            status(BarkPush.invalidHint(inputs.first ?? ""),error:true)
            return false
        }
        do {try vault.put([key])} catch {status("未能写入本机钥匙串，原设置已保留。",error:true);return false}
        resetBinding(bound:true)
        status("已保存。先锁屏测试，收到后再打开自动提醒。")
        return true
    }

    func remove(){
        do {try vault.remove()} catch {status("未能从钥匙串移除，请重试。",error:true);return}
        resetBinding(bound:false)
        status("")
    }

    func test(){
        guard !testing,!auditioning,count==1 else {return}
        generation+=1
        acceptedTest=nil
        dispatch(.test(),cue:.complete)
    }

    func notify(_ note:Notice){
        guard enabled,confirmed,let message=BarkPush.Message.notification(note) else {return}
        dispatch(message,cue:BarkCue(note.job.phase))
    }

    private func dispatch(_ message:BarkPush.Message,cue:BarkCue){
        guard let codes=try? vault.read(),codes.count==1,
              let request=BarkPush.request(codes[0],message:message,sound:sounds.sound(cue)) else {
            status("无法读取推送码，请检查钥匙串或重新填写。",error:true)
            return
        }
        let version=generation
        if message.isTest {testing=true;status("正在发送测试…")}
        post(request,1) { [weak self] result in
            guard let self,self.generation==version else {return}
            if message.isTest {
                guard self.testing else {return}
                self.testing=false
            } else if self.testing {return}
            switch result {
            case .accepted:
                if message.isTest {
                    self.acceptedTest=UUID()
                    self.status("Bark 已受理「"+message.body+"」。请先看锁屏和通知栏，再打开应用核对时间。")
                } else if self.problem {
                    self.status("Bark 已受理最新一条提醒。")
                }
            case .rejected:self.status("Bark 未受理，请核对绑定的设备或稍后重试。",error:true)
            case .unconfirmed:self.status("没有获得有效回执。请检查网络及手机通知栏。",error:true)
            }
        }
    }
}
