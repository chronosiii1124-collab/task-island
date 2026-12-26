using System;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Net.NetworkInformation;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
namespace TaskIsland;
sealed class Board:IDisposable {
    readonly CancellationTokenSource stop=new(TimeSpan.FromMinutes(30));
    readonly TcpListener server;
    readonly string path="/"+Guid.NewGuid().ToString("N");
    public DateTime Expires {get;}=DateTime.Now.AddMinutes(30);
    public bool Active=>!stop.IsCancellationRequested;
    public string Url=>"http://"+server.LocalEndpoint+path;
    static bool Private(IPAddress ip)=>ip.GetAddressBytes() is [10,_,_,_] or [192,168,_,_] or [172,>=16 and <=31,_,_];
    public static IPAddress[] Addresses(){
        try{return NetworkInterface.GetAllNetworkInterfaces().Where(n=>n.OperationalStatus==OperationalStatus.Up)
            .SelectMany(n=>n.GetIPProperties().UnicastAddresses).Select(u=>u.Address).Where(Private).Distinct().ToArray();}
        catch(Exception){return [];}
    }
    public Board(IPAddress ip,Func<Task<string>> snapshot){
        if(!Private(ip))throw new ArgumentException();
        server=new(ip,0);server.Start(8);stop.Token.Register(server.Stop);
        _=Loop(snapshot);
    }
    public void Dispose()=>stop.Cancel();
    async Task Loop(Func<Task<string>> snapshot){
        while(Active){
            try{
                using var client=await server.AcceptTcpClientAsync(stop.Token);
                if(client.Client.RemoteEndPoint is not IPEndPoint peer||!Private(peer.Address))continue;
                using var timeout=CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
                timeout.CancelAfter(3000);
                var token=timeout.Token;var stream=client.GetStream();
                byte[] buf=new byte[8192];int n=0;
                while(n<buf.Length){
                    int count=await stream.ReadAsync(buf.AsMemory(n),token);
                    if(count==0)break;
                    n+=count;
                    if(Encoding.ASCII.GetString(buf,0,n).Contains("\r\n\r\n"))break;
                }
                var headers=Encoding.ASCII.GetString(buf,0,n).Split("\r\n");
                if(headers[0]!=$"GET {path} HTTP/1.1"||!headers.Any(h=>h.Equals("Host: "+server.LocalEndpoint,StringComparison.OrdinalIgnoreCase)))continue;
                var page=await snapshot().WaitAsync(token);
                await stream.WriteAsync(Encoding.UTF8.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nReferrer-Policy: no-referrer\r\nCache-Control: no-store\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'\r\nConnection: close\r\n\r\n"+page),token);
            }catch(Exception){if(Active)await Task.Delay(100);}
        }
    }
    public static string Page(Job[] jobs,double now){
        var html=new StringBuilder("""
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="refresh" content="5"><title>任务岛</title>
        <style>body{background:#11121a;color:white;font:16px system-ui;margin:7%}a{color:#87efca;text-decoration:none}article{padding:18px;margin:12px 0;background:#232537;border-radius:16px}article:target{outline:2px solid #87efca}main:has(:target) article:not(:target){display:none}body:has(article:target) h2{color:#87efca}small{color:#abaecd}</style>
        <h2>任务岛　<a href="#">全部任务</a></h2><small>只读 · 每 5 秒更新 · 点击跟进单轮</small><main>
        """);
        foreach(var j in jobs){
            var id=Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(j.RunKey)));
            var app=Supported.Names.Contains(j.App)?j.App:"本地任务";
            html.Append($"<article id='{id}'><a href='#{id}'>{app} · {WebUtility.HtmlEncode(j.Label)}</a><p>{WebUtility.HtmlEncode(j.Clock(now))}</p><small>{WebUtility.HtmlEncode(j.StartedAt)}</small></article>");
        }
        return html.Append("</main><small>最近更新 "+DateTime.Now.ToString("HH:mm:ss")+"</small>").ToString();
    }
}
