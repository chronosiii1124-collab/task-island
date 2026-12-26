using System;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using TaskIsland;

public static class BarkChecks {
    static void Check(bool value,string label) {
        if (!value) throw new InvalidOperationException("Bark test failed: " + label);
    }

    sealed class MemoryVault : IBarkVault {
        public (Guid Binding, string Key)? Value;
        public bool Fail;
        void Guard() { if (Fail) throw new InvalidOperationException("mock vault unavailable"); }
        public void Put(Guid id,string key) { Guard(); Value=(id,key); }
        public (Guid Binding,string Key)? Read() { Guard(); return Value; }
        public void Remove() { Guard(); Value=null; }
    }

    sealed class Capture : HttpMessageHandler {
        public readonly List<Dictionary<string,string>> Sent = new();
        public TaskCompletionSource<HttpResponseMessage>? Pending;
        public HttpStatusCode Status = HttpStatusCode.OK;
        public string Receipt = """{"code":200}""";
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request,CancellationToken token) {
            Check(request.RequestUri?.AbsoluteUri=="https://api.day.app/push" && request.Method==HttpMethod.Post,"fixed endpoint");
            Check(request.Content?.Headers.ContentType?.MediaType=="application/json","content type");
            var data=JsonSerializer.Deserialize<Dictionary<string,string>>(await request.Content!.ReadAsByteArrayAsync(token))!;
            Check(data.Keys.ToHashSet().SetEquals(["device_key","title","body","group","level","sound"])
                && data["group"]=="任务岛" && data["level"]=="active" && data["sound"]=="minuet","payload allowlist");
            Sent.Add(data);
            if (Pending!=null) return await Pending.Task;
            return new HttpResponseMessage(Status){Content=new StringContent(Receipt)};
        }
    }

    public static void Verify() => Run().GetAwaiter().GetResult();

    static async Task Run() {
        var key=Guid.NewGuid().ToString("N");
        var address="https://api.day.app/"+key;
        var prefs=new Preferences();
        var vault=new MemoryVault();
        var capture=new Capture();
        using var http=new HttpClient(capture);
        var bark=new BarkDelivery(prefs,vault,http);
        var example=new Job("sample-job","Codex","private title","done",1,100);
        await bark.TestAsync();
        await bark.NotifyAsync(example);
        Check(!bark.Bound && !bark.Enabled && !bark.Confirmed && capture.Sent.Count==0,"off by default");
        foreach (var invalid in new[] {
            "YOUR_KEY","https://api.day.app/YOUR_KEY/title/body","curl -X GET '"+address+"'",
            "https://example.invalid/"+key,"https://api.day.app.evil.invalid/"+key,
            "https://api.day.app@evil.invalid/"+key,"http://api.day.app/"+key,
            "https://api.day.app//"+key,address+"%2Fexample",address+"\n/extra",
            "SPT_"+key,"UID_"+key,"pet-"+key,"",new string('A',129)
        }) Check(!bark.Save(invalid) && !bark.Message.Contains(key) && vault.Value==null,"invalid input");
        Check(bark.Save(" "+address+"/示例/标题?url=https://example.invalid#abc ") && vault.Value?.Key==key,
              "only the official device key was retained");
        Check(!JsonSerializer.Serialize(prefs).Contains(key) && !bark.Message.Contains(key),"no key in preferences or UI");
        Check(!bark.SetEnabled(true) && !bark.Confirm(),"must test before confirming");
        await bark.NotifyAsync(example);
        Check(capture.Sent.Count==0,"save alone cannot notify");
        foreach (var (status,body) in new[] {
            (400,"{}"),(200,"not JSON"),(200,"""{"code":"200"}"""),(200,"""{"code":400}"""),
            (500,"""{"code":200}"""),(302,"""{"code":200}""")
        }) {
            capture.Status=(HttpStatusCode)status;
            capture.Receipt=body;
            await bark.TestAsync();
            Check(bark.Problem && !bark.Testing && !bark.CanConfirm && !bark.Confirm(),"rejected or unconfirmed");
        }
        capture.Status=HttpStatusCode.OK;
        capture.Receipt="""{"code":200}""";
        await bark.TestAsync();
        var test=capture.Sent.Last();
        Check(test["device_key"]==key && test["title"]=="模拟任务已完成" && test["body"].StartsWith("锁屏测试 · "),"test labels");
        Check(bark.CanConfirm && !bark.Confirmed && !bark.Enabled && bark.Confirm()
            && !bark.Confirm() && !bark.Enabled && bark.SetEnabled(true),"explicit lock-screen confirmation and switch");
        var loaded=JsonSerializer.Deserialize<Preferences>(JsonSerializer.Serialize(prefs))!;
        bark=new BarkDelivery(loaded,vault,http);
        Check(bark.Enabled && bark.Confirmed && !bark.CanConfirm,"restart");
        Console.WriteLine("PASS Bark · strict input, fixed HTTPS, accepted test, explicit confirmation, persistence");

        capture.Sent.Clear();
        foreach (var (source,title) in new[] {
            ("Codex","Codex"),("Antigravity","反重力"),("DeepSeek Harness","DeepSeek"),("private program","Windows")
        }) foreach (var (phase,body) in new[] {
            ("done","已完成"),("stopped","已停止"),("failed","失败"),("waiting",title=="Codex"?"等你选择":"等你确认")
        }) {
            await bark.NotifyAsync(example with {App=source,Phase=phase});
            var sent=capture.Sent.Last();
            Check(sent["title"]==title && sent["body"]==body && sent["device_key"]==key,"fixed labels");
        }
        await bark.NotifyAsync(example with { Phase="running", Percent=100 });
        await bark.NotifyAsync(example with { Phase="unknown" });
        await bark.NotifyAsync(example with { Id="demo-30" });
        await bark.NotifyAsync(example with { Id="manual-custom" });
        await bark.NotifyAsync(example with { ReadAtSource=true });
        Check(capture.Sent.Count==16,"no running, unknown, local or read pushes");
        Console.WriteLine("PASS Bark · 16 fixed title and status pairs, no project, title, duration, progress or demo");

        vault.Fail=true;
        Check(!bark.Save(Guid.NewGuid().ToString("N")) && bark.Enabled,"preserve binding on save failure");
        await bark.NotifyAsync(example);
        Check(bark.Problem && capture.Sent.Count==16 && !bark.Message.Contains(key),"missing credential");
        vault.Fail=false;
        Check(bark.SetEnabled(false) && !bark.Enabled,"disable");
        await bark.NotifyAsync(example);
        Check(capture.Sent.Count==16,"disabled");
        var restored=new BarkDelivery(new Preferences(),vault,http);
        Check(restored.Restore() && restored.Bound && !restored.Confirmed && !restored.Enabled,"credential recovery");
        Check(bark.SetEnabled(true) && restored.Save(Guid.NewGuid().ToString("N")),"simulated external rebind");
        await bark.NotifyAsync(example);
        Check(capture.Sent.Count==16 && bark.Problem,"old settings cannot send to a replacement key");

        capture.Pending=new(TaskCreationOptions.RunContinuationsAsynchronously);
        var first=restored.TestAsync();
        await restored.TestAsync();
        Check(restored.Testing && !restored.Confirm() && capture.Sent.Count==17,"no duplicate in-flight test");
        Check(restored.Save(key) && !restored.Testing,"rebind during request");
        capture.Pending.SetResult(new HttpResponseMessage(HttpStatusCode.OK){Content=new StringContent(capture.Receipt)});
        await first;
        Check(!restored.CanConfirm && !restored.Confirm() && !restored.Enabled,"reject stale test callback");
        Check(restored.Remove() && !restored.Bound && !restored.Enabled && vault.Value==null,"remove");
        Console.WriteLine("PASS Bark · vault failures, recovery, disable, rebind, stale test, removal (simulated transport only)");

        capture.Pending=null;
        capture.Sent.Clear();
        var fresh=new Preferences();
        var live=new BarkDelivery(fresh,vault,http);
        Check(live.Save(key),"start paired session");
        await live.TestAsync();
        Check(live.Confirm() && live.SetEnabled(true),"enable after test");
        var activity=new Activity(100);
        var task=example with {Start=101,Updated=101,Phase="running"};
        async Task Poll(Job row) {
            foreach(var item in activity.Update(fresh,[row],row.Updated)) await live.NotifyAsync(item);
        }
        await Poll(task);
        await Poll(task with {Phase="waiting",Updated=102});
        await Poll(task with {Phase="waiting",Updated=102});
        await Poll(task with {Updated=103});
        await Poll(task with {Phase="done",Updated=104});
        await Poll(task with {Phase="done",Updated=104});
        await Poll(task with {Phase="done",Start=105,Updated=106,ReadAtSource=true});
        Check(capture.Sent.Count==3 && capture.Sent[1]["body"]=="等你选择" &&
              capture.Sent[2]["body"]=="已完成","test plus two distinct observed events exactly once");
        Console.WriteLine("PASS Bark · simulated event loop from test through waiting, resume, completion and read suppression");
    }
}
