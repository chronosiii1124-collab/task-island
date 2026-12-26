using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using TaskIsland;

internal static class SettingsChecks {
    static void Require(bool value,string name){if(!value)throw new InvalidDataException(name);}
    sealed class MemoryVault:IBarkVault {
        (Guid Binding,string Key)? stored;
        public void Put(Guid id,string key)=>stored=(id,key);
        public (Guid Binding,string Key)? Read()=>stored;
        public void Remove()=>stored=null;
    }
    public static void Verify(string dir){
        var prefs=new Preferences();
        Require(SettingsModel.Apps.Length==Supported.Names.Length&&SettingsModel.Apps.ToHashSet().SetEquals(Supported.Names),"supported apps");
        Require(SettingsModel.Home(prefs)==0,"empty profile opens sources");
        prefs.Manual("示例",1);
        Require(SettingsModel.Home(prefs)==1,"local tasks home");
        prefs.LocalTasks.Clear();prefs.Workspace=dir;
        Require(SettingsModel.Home(prefs)==1,"configured home");
        Console.WriteLine("PASS b56 · initial destination and supported source list");

        var file=Path.Combine(dir,"upgrade-55.json");
        File.WriteAllText(file,"""{"Sound":false,"UsageBadge":true,"Transparency":25,"SetupPending":false}""");
        var old=Preferences.Load(file);
        Require(!old.Sound&&old.UsageBadge&&old.Transparency==25&&old.ExpandOnCompletion,"prior preferences preserved");
        old.ExpandOnCompletion=false;old.Save(file);var loaded=Preferences.Load(file);
        Require(!loaded.ExpandOnCompletion&&!loaded.Sound&&loaded.UsageBadge,"explicit choice persists");
        Require(!SettingsModel.Expand(loaded,"done")&&SettingsModel.Expand(loaded,"waiting")&&
            SettingsModel.Expand(loaded,"failed")&&SettingsModel.Expand(loaded,"stopped"),"only hide success cards");
        Console.WriteLine("PASS b56 · upgrade without completion preference, round trip and attention cards");

        Job[] jobs=[new("a","Codex","一","running",30,32),new("b","Orca","二","waiting",10,31),
            new("c","Antigravity","三","done",20,26),new("d","Codex","四","failed",33,40),
            new("e","Orca","五","stopped",26,29),new("f","Muse","六","uncertain",18,26)];
        var display=SettingsModel.List(jobs.Append(jobs[1]),"",null,null);
        Require(display.Length==jobs.Length&&display[0]==jobs[1]&&display[1]==jobs[0],"prioritize decisions, deduplicate");
        Require(Enum.GetValues<TaskFilter>().Select(f=>display.Count(j=>SettingsModel.Includes(j,f))).SequenceEqual(new[]{6,1,1,1}),
            "failed and stopped never count as finished");
        Require(SettingsModel.List(jobs,"反重力",null,null).Single()==jobs[2]&&
            SettingsModel.List(jobs,"","Orca",null).Length==2,"query and software scope");
        Require(SettingsModel.Summary(display)=="1 项进行中，1 项需要你确认","header counts");
        Console.WriteLine("PASS b56 · task tabs, wait priority, failed and stopped semantics, search");

        Require(Enum.GetValues<PhoneRoute>().All(x=>!SettingsModel.Active(x,prefs,false)),"all off initially");
        prefs.BarkBinding=Guid.NewGuid();prefs.BarkEnabled=true;
        Require(!SettingsModel.Active(PhoneRoute.Bark,prefs,false),"unconfirmed Bark never shown as active");
        prefs.BarkConfirmed=true;
        Require(SettingsModel.Active(PhoneRoute.Bark,prefs,false)&&SettingsModel.Active(PhoneRoute.Board,prefs,true)
            &&!SettingsModel.Active(PhoneRoute.Board,prefs,false)&&!SettingsModel.Active(PhoneRoute.Ntfy,prefs,false),"independent state");
        Console.WriteLine("PASS b56 · mobile overview follows four independent actual activation states");
        Pairing(false).GetAwaiter().GetResult();Pairing(true).GetAwaiter().GetResult();

        var day=new DateTime(2026,12,26,0,0,0,DateTimeKind.Local);
        double Stamp(int days,int hour=0)=>new DateTimeOffset(day.AddDays(days).AddHours(hour)).ToUnixTimeSeconds();
        var thread=Guid.NewGuid();var id=Guid.NewGuid();
        var t=new MeterTurn(thread,id,"test",Stamp(-9),null,"进行中",new TokenUsage(200,100,50,20));
        var report=new MeterReport([t],[],0,false){
            Points=[new(thread,id,Stamp(-7,23),new TokenUsage(5,null,1,null),"a"),
                new(thread,id,Stamp(-6),new TokenUsage(38,20,2,1),"a"),
                new(thread,id,Stamp(0,22),new TokenUsage(12,8,3,1),"a"),
                new(thread,id,Stamp(1),new TokenUsage(10,0,5,0),"a"),
                new(Guid.NewGuid(),id,Stamp(0),new TokenUsage(20,0,7,0),"b")]
        };
        Require(SettingsModel.Week(report,day).SequenceEqual(new long[]{40,0,0,0,0,0,15}),"local dates and scoped increments");
        var fallback=report with{Turns=[t with{Start=Stamp(-2)}],Points=[]};
        Require(SettingsModel.Week(fallback,day)[4]==250&&SettingsModel.Week(MeterReport.Empty,day).Sum()==0,"historical fallback and empty state");
        Console.WriteLine("PASS b56 · real seven-day chart, date boundaries, project ownership and no invented values");
    }
    static async Task Pairing(bool wx){
        var config=new Preferences();var vault=new MemoryVault();
        var pair=new SubscriptionPairing(wx,vault,config);
        string key=(wx?"SPT_":"")+Guid.NewGuid().ToString("N");
        int saves=0,requests=0;
        Task<bool> Send(bool route,string value,string text){
            Require(route==wx&&value==key&&text.StartsWith("任务岛 · 锁屏测试 "),"fixed test payload");
            requests++;return Task.FromResult(true);
        }
        void Save()=>saves++;
        try{await pair.Test("",Save,Send);throw new InvalidDataException("empty input accepted");}
        catch(ArgumentException){}
        Require(!pair.Active&&!pair.CanConfirm&&!pair.Confirm()&&requests==0&&saves==0,"empty state");
        Require(await pair.Test(key,Save,Send)&&pair.CanConfirm&&!pair.Active&&saves==1&&requests==1,"explicit confirmation needed");
        Require(pair.Confirm()&&pair.Active&&!pair.Confirm(),"confirmation not reusable");
        Require(!await pair.Test("",Save,(_,_,_)=>Task.FromResult(false))&&!pair.Active&&!pair.CanConfirm,"failed test unbinds");
        Require(await pair.Test(key,Save,Send),"rebind");
        vault.Put(Guid.NewGuid(),key);
        Require(!pair.Confirm()&&!pair.Active,"replacement prevents stale confirmation");
        var gate=new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var request=pair.Test(key,Save,(_,_,_)=>gate.Task);
        Require(pair.Testing&&!pair.CanConfirm,"in flight");
        try{await pair.Test(key,Save,Send);throw new InvalidDataException("duplicate send");}
        catch(InvalidOperationException){}
        pair.Reset();gate.SetResult(true);
        Require(!await request&&!pair.Testing&&!pair.Confirm(),"leaving invalidates a late success");
        pair.Remove();Require(!pair.Stored()&&!pair.Active,"local removal");
        Console.WriteLine("PASS b56 · simulated "+(wx?"WxPusher":"ntfy")+" consent, stale replies, repeat clicks, failed sends and removal");
    }
}
