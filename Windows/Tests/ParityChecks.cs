using System;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
using TaskIsland;
sealed class ParityChecks:HttpMessageHandler {
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r,CancellationToken ct){
        var wx=r.RequestUri!.Host.StartsWith("wxpusher");
        return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK){Content=new StringContent(wx?
            """{"code":1000,"data":[{"code":1000}]}""":"""{"topic":"synthetic-123","event":"message","id":"abc","time":3}""")});
    }
    public static void Verify(){
        void Check(bool b){if(!b)throw new Exception("b52 parity regression");}
        var job=new Job("id","Orca","DO-NOT-EXPORT","done",100,130,Turn:true);
        Check(!Board.Page([job],135).Contains(job.Title)&&Channels.Notice(job)=="Orca · 本轮结束");
        using var client=new HttpClient(new ParityChecks());
        Check(Channels.Send(false,"synthetic-123","test",client).Result&&Channels.Send(true,"SPT_"+"mockonly","test",client).Result);
        Check(!Channels.Send(false,"synthetic-456","test",client).Result);
        using var qr=QRCoder.QRCodeGenerator.GenerateQrCode("synthetic-123",QRCoder.QRCodeGenerator.ECCLevel.M);
        Check(qr.ModuleMatrix.Count>20);
        Console.WriteLine("PASS b52 · mobile redaction, QR, mock receipts and mismatch");
        var q=new UsageWindowInfo(300,50,5000,1000,"plan");
        UsageWindowInfo[] history=[q with{Used=10,At=100},q with{Used=20,At=500},q];
        Check(Analytics.Forecast(q,history,1050)?.BeforeReset==true&&Analytics.Forecast(q,history,4000)==null&&Analytics.Forecast(q with{Reset=6000},history,1000)==null);
        var alerts=new UsageAlerts();
        var settings=new Preferences{TaskWan=1,BackgroundWan=1};
        var current=DateTimeOffset.UtcNow.ToUnixTimeSeconds()+1;
        var active=new MeterTurn(Guid.NewGuid(),Guid.NewGuid(),"",current-30,null,"进行中",new(12000,0,0,0));
        var sample=new MeterReport([active],[],0,false){Points=[new(active.Thread,active.Id,current,active.Count,"Orca")]};
        Check(alerts.Check(sample,settings,current,"other")!=null&&alerts.Log.Count==2);
        Check(alerts.Check(sample,settings,current+1,"other")==null);
        alerts.Clear();Check(alerts.Log.Count==0);
        Console.WriteLine("PASS b52 · alert thresholds, background, deduplication and reset");
        var parent=active with{Thread=Guid.NewGuid(),Count=new(6000,0,0,0)};
        var child=active with{Count=new(6000,0,0,0)};
        var linked=sample with{Turns=[parent,child],Parents=new(){[child.Thread]=parent.Thread},Points=[new(parent.Thread,parent.Id,current,parent.Count,"Orca"),new(child.Thread,child.Id,current,child.Count,"Orca")]};
        Check(Analytics.DropInherited(linked).Turns.Length==1);
        linked=linked with {Turns=[parent,child with{Start=child.Start+1}]};
        Check(Analytics.DropInherited(linked).Turns.Length==2);
        Check(alerts.Check(linked,settings,current,"Orca")!=null&&alerts.Log.Count==1);
        Check(Analytics.Forecast(q, [q with{At=100,Used=20},q with{At=920,Used=19},q],1000)!=null);
        Check(Analytics.Observed([q with{At=100,Used=20},q with{At=920,Used=19},q])==30);
        Check(Analytics.Forecast(q,[q with{At=100,Used=20},q with{At=500,Used=19},q],1000)==null);
        Check(Analytics.Merge(linked with{Turns=[parent,child with{Project="unrelated"}]}).Length==2);
        Console.WriteLine("PASS b53 · parent thresholds and transient quota drift");
        var a=new MeterTurn(Guid.NewGuid(),Guid.NewGuid(),"",1,10,"已完成",new(5,1,2,0));
        var b=a with{Thread=Guid.NewGuid(),Start=2};
        var c=b with{Thread=Guid.NewGuid(),Start=3};
        var rep=new MeterReport([c,b,a],[],0,false){Parents=new(){[b.Thread]=a.Thread,[c.Thread]=b.Thread}};
        Check(Analytics.Merge(rep).Single().Count.Total==21);
        rep.Parents[a.Thread]=c.Thread;
        Check(Analytics.Merge(rep).Sum(t=>t.Count.Total)==21);
        Console.WriteLine("PASS b52 · nested agents, conservation and forecast boundaries");
    }
}
