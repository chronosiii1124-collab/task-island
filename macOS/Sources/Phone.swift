import Foundation
import AppKit
import Network
import CoreImage
import CryptoKit

func randomKey() -> String { UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased() }

func qr(_ text:String) -> NSImage? {
    if let code=PairCode.image(text) {return code}
    guard let filter=CIFilter(name:"CIQRCodeGenerator") else { return nil }
    filter.setValue(Data(text.utf8),forKey:"inputMessage")
    filter.setValue("M",forKey:"inputCorrectionLevel")
    guard let raw=filter.outputImage else { return nil }
    let code=raw.transformed(by:CGAffineTransform(scaleX:8,y:8))
    let context=CIContext(options:[.useSoftwareRenderer:true,.cacheIntermediates:false])
    guard let image=context.createCGImage(code,from:code.extent) else {return nil}
    return NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))
}

struct Push {
    enum Priority:Int {case normal=3, high=4, urgent=5}
    struct Receipt:Decodable {
        let id:String
        let topic:String
        let event:String
        let priority:Int?
        let time:Int
    }
    // 只有服务端回执匹配，才把请求计为已接收。不能用它推断手机已弹窗。
    static func receipt(_ data:Data?,status:Int,topic:String,priority:Priority)->Receipt? {
        guard status==200,let data,let value=try? JSONDecoder().decode(Receipt.self,from:data),
              value.topic==topic,value.event=="message",!value.id.isEmpty,value.time>0,
              (value.priority ?? 3)==priority.rawValue else {return nil}
        return value
    }
    static func request(topic:String,text:String,priority:Priority = .normal) -> URLRequest {
        var request=URLRequest(url:URL(string:"https://ntfy.sh/")!,timeoutInterval:12)
        request.httpMethod="POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.httpBody=try? JSONSerialization.data(withJSONObject:["topic":topic,"message":text,"title":"任务岛","priority":priority.rawValue] as [String:Any])
        return request
    }
    static let session = URLSession(configuration:.ephemeral)
    static func send(topic:String,text:String,priority:Priority,done:@escaping (Bool)->Void) {
        session.dataTask(with:request(topic:topic,text:text,priority:priority)) { data, response, error in
            let code=(response as? HTTPURLResponse)?.statusCode ?? 0
            let sent = error == nil && receipt(data,status:code,topic:topic,priority:priority) != nil
            DispatchQueue.main.async { done(sent) }
        }.resume()
    }

}

// Only the currently paired read-only board gets this opaque identifier.
// It cannot authorize a request and changes whenever the board is reopened.
struct BoardRoutes {
    private let key=SymmetricKey(size:.bits256)
    func id(for job:Job)->String {
        let mac=HMAC<SHA256>.authenticationCode(for:Data(job.runKey.utf8),using:key)
        return Data(mac.prefix(16)).base64EncodedString()
    }
}

struct PhoneRow: Codable {
    let route:String
    let needsInput:Bool
    var title:String
    var code:String
    var source:String
    var program:String?
    var phase:Phase
    var percent:Int?
    var start:Double
    var updated:Double
    init(_ job:Job, names:Bool,routes:BoardRoutes=BoardRoutes()) {
        route=routes.id(for:job)
        needsInput=job.needsInput
        title=names ? job.title : "Mac 任务"
        code=job.code
        source=names ? job.source : ""
        program=names ? job.program : nil
        phase=job.phase
        percent=job.percent
        start=job.start
        updated=job.updated
    }
}

struct BoardData: Codable {
    let jobs:[PhoneRow]
    let now:Double
    let unavailable:Bool
}

enum WebResponse {
    static func reply(_ header:String,key:String,page:Data,body:Data) -> Data {
        let parts = header.components(separatedBy:"\r\n")
        let first = parts[0].split(separator:" ")
        let auth=parts.dropFirst().contains { line in
            let kv = line.split(separator:":",maxSplits:1)
            return kv.count==2 && kv[0].lowercased()=="authorization" &&
                kv[1].trimmingCharacters(in:.whitespaces)=="Bearer "+key
        }
        var status="404 Not Found", type="text/plain", payload=Data()
        if first.count==3 && first[0]=="GET" {
            if first[1]=="/" {
                status="200 OK";type="text/html";payload=page
            } else if first[1]=="/jobs" {
                if auth && !key.isEmpty { status="200 OK";type="application/json";payload=body }
                else { status="401 Unauthorized" }
            }
        }
        let lines=["HTTP/1.1 "+status,"Connection: close","Cache-Control: no-store","Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff","X-Frame-Options: DENY",
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; img-src data:; frame-ancestors 'none'; base-uri 'none'",
            "Content-Type: "+type+"; charset=utf-8","Content-Length: \(payload.count)","",""]
        return Data(lines.joined(separator:"\r\n").utf8)+payload
    }
}

// 仅监听本机局域网 IPv4。访问口令每次启动重新生成，不出现在 HTTP 路径中。
final class LocalBoard {
    static func address() -> String? {
        #if BOARD_TEST
        return "127.0.0.1"
        #else
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head)==0, let head else { return nil }
        defer { freeifaddrs(head) }
        var current:UnsafeMutablePointer<ifaddrs>?=head
        while let item=current?.pointee {
            current=item.ifa_next
            guard String(cString:item.ifa_name).hasPrefix("en"),
                  let addr=item.ifa_addr, addr.pointee.sa_family==AF_INET else { continue }
            var host=[CChar](repeating:0,count:Int(NI_MAXHOST))
            guard getnameinfo(addr,socklen_t(addr.pointee.sa_len),&host,socklen_t(host.count),nil,0,NI_NUMERICHOST)==0 else {continue}
            let value=String(cString:host)
            let parts=value.split(separator:".").compactMap { Int($0) }
            if parts.count==4 && (parts[0]==10 || (parts[0]==192 && parts[1]==168) ||
                  (parts[0]==172 && (16...31).contains(parts[1]))) { return value }
        }
        return nil
        #endif
    }
    private let queue=DispatchQueue(label:"local.taskpet.lan")
    private var listener:NWListener?
    private var peers=[ObjectIdentifier:NWConnection]()
    private var secret=""
    private var data=Data()
    private let page:Data
    init() {
        #if BOARD_TEST
        let root=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
        #else
        let root=Bundle.main.resourceURL!
        #endif
        let html=(try? String(contentsOf:root.appendingPathComponent("phone.html"),encoding:.utf8)) ?? ""
        page=Data(html.utf8)
    }
    func publish(_ snapshot:BoardData) {
        queue.async { self.data=(try? JSONEncoder().encode(snapshot)) ?? Data() }
    }
    func start(ready:@escaping (String?,String?)->Void) {
        queue.async { [self] in
            self.close()
            guard let ip=Self.address() else {
                DispatchQueue.main.async { ready(nil,"请先连接家庭或办公 Wi-Fi，再重试。") }
                return
            }
            do {
                let params=NWParameters.tcp
                params.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(ip),port:.any)
                let l=try NWListener(using:params)
                self.listener=l
                self.secret=randomKey()
                l.stateUpdateHandler={ [weak self,weak l] state in
                    guard let self,let l,self.listener===l else { return }
                    switch state {
                    case .ready:
                        guard let port=l.port else { return }
                        let url="http://\(ip):\(port.rawValue)/#\(self.secret)"
                        DispatchQueue.main.async { ready(url,nil) }
                    case .failed(_),.waiting(_):
                        self.close()
                        DispatchQueue.main.async { ready(nil,"无法开启看板，请检查本地网络权限。") }
                    default:break
                    }
                }
                l.newConnectionHandler={ [weak self,weak l] conn in
                    guard let self,let l,self.listener===l,self.peers.count<16 else { conn.cancel();return }
                    self.accept(conn)
                }
                l.start(queue:self.queue)
            } catch { DispatchQueue.main.async { ready(nil,"无法启动，请检查本地网络设置。") } }
        }
    }
    private func accept(_ c:NWConnection) {
        let id=ObjectIdentifier(c)
        peers[id]=c
        c.start(queue:queue)
        queue.asyncAfter(deadline:.now()+5) { [weak self,weak c] in
            if let c { c.cancel();self?.peers[id]=nil }
        }
        read(c,Data())
    }
    private func read(_ c:NWConnection,_ buffer:Data) {
        c.receive(minimumIncompleteLength:1,maximumLength:8192) { [weak self] bytes,_,end,error in
            guard let self,self.peers[ObjectIdentifier(c)] != nil else {return}
            let all=buffer+(bytes ?? Data())
            if all.count<=8192, let head=String(data:all,encoding:.utf8), let boundary=head.range(of:"\r\n\r\n") {
                let data=WebResponse.reply(String(head[..<boundary.lowerBound]),key:self.secret,page:self.page,body:self.data)
                c.send(content:data,completion:.contentProcessed { _ in c.cancel();self.peers[ObjectIdentifier(c)]=nil })
            } else if all.count<8192 && !end && error==nil { self.read(c,all) }
            else { c.cancel();self.peers[ObjectIdentifier(c)]=nil }
        }
    }
    func stop() { queue.async { self.close() } }
    private func close() {
        listener?.cancel()
        listener=nil
        secret=""
        for conn in peers.values { conn.cancel() }
        peers.removeAll()
    }
}
