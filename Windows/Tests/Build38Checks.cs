using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using TaskIsland;

static class Build38Checks {
    static void Test(bool ok,string name){if(!ok)throw new Exception("b38: "+name);}
    public static void Verify(string dir) {
        const double at=1770000000;
        const string folder=@"E:\资料 仓\任务岛";
        Test(Projects.Matches("file:///e%3A/%E8%B5%84%E6%96%99%20%E4%BB%93/任务岛/",folder,false),"escaped drive");
        Test(Projects.Matches(@"\\?\e:\资料 仓\任务岛\",folder,false),"extended drive");
        Test(Projects.Matches("E:/资料 仓/任务岛/子目录",folder,true),"child allowed");
        foreach(string path in new[]{@"E:\资料 仓\任务岛2",@"\\server\资料 仓\任务岛","file://remote/e:/资料 仓/任务岛",
            @"E:\资料 仓\任务岛\..\other",@"E:\资料 仓\任务岛\file:stream",@"E:\资料 仓\任务岛\.private"})
            Test(!Projects.Matches(path,folder,true),"escaped root");
        Test(!Projects.Matches("E:/资料 仓/任务岛/子目录",folder,false),"child denied");
        Console.WriteLine("PASS b38 · Windows drive URI, extended path, spaces, Unicode, descendants, sibling and UNC rejection");

        var source=Path.Combine(dir,"app38.db");
        var stats=new ScanStats();
        var jobs=SessionReader.Antigravity(source,folder,at+10,at-60,false,stats);
        Test(jobs.Count==1&&jobs.Single().Phase=="running"&&stats.Outside==4&&stats.Invalid>=2,"AG strict project");
        var all=SessionReader.Antigravity(source,folder,at+10,at-60,true);
        Test(all.Count==4&&new[]{"running","waiting","failed","done"}.All(p=>all.Any(j=>j.Phase==p)),"AG states");
        Test(all.All(j=>j.ConversationId!=null&&j.Project!=null&&j.Start==at),"seconds and milliseconds");
        var step=new Activity(at-1);
        var cfg=new Preferences();
        var running=jobs.Single();
        var done=running with{Phase="done",Updated=at+5};
        var busy=new HashSet<string>{done.Id};
        Test(step.Update(cfg,[running],at).Count==0,"AG start");
        Test(step.Update(cfg,[DetectionPolicy.Stabilize(done,busy,at+6)],at+6).Count==0,"AG idle grace");
        Test(step.Update(cfg,[DetectionPolicy.Stabilize(done,busy,at+8)],at+8).Count==1,"AG result");
        Test(step.Update(cfg,[done],at+9).Count==0&&step.Queue.Advance(step.Visible,0)&&
            !step.Queue.Advance(step.Visible,1)&&!step.Queue.Advance(step.Visible,7)&&step.Queue.Current==null,"one card only");
        Console.WriteLine("PASS b38 · Antigravity SQLite timestamps, scope counters, approval, failure, run, idle grace and one completion");

        var viewed=new Preferences();
        var flow=new Activity(at-1);
        flow.Update(viewed,[running],at);
        // Same operation as a successful jump from a running task. The result does not yet exist.
        viewed.MarkViewed(running,at+1);
        Test(flow.Update(viewed,[done],at+5).SequenceEqual([done]),"running click suppressed the later completion");
        Test(flow.Update(viewed,[done],at+6).Count==0,"no replay after clicking a running task");
        Test(!JumpPolicy.Acknowledges(running,done,JumpResult.Exact)&&
            !JumpPolicy.Acknowledges(done,done,JumpResult.WindowOnly)&&
            !JumpPolicy.Acknowledges(done,done with{Project="other"},JumpResult.Exact)&&
            JumpPolicy.Acknowledges(done,done,JumpResult.Exact),"asynchronous navigation read race");
        Console.WriteLine("PASS b38 · opening a live AI conversation still allows one later completion");

        var dshDir=Directory.CreateDirectory(Path.Combine(dir,"dsh38")).FullName;
        var id=Guid.NewGuid();
        var filename=Path.Combine(dshDir,"session-"+id+".json");
        var other=Path.Combine(dir,"子项目");
        Directory.CreateDirectory(other);
        var cache=new Dictionary<string,SessionReader.DshEntry>();
        void FileAt(string json){File.WriteAllText(filename,json);File.SetLastWriteTimeUtc(filename,DateTimeOffset.FromUnixTimeSeconds((long)at+2).UtcDateTime);}
        FileAt("{");
        Test(SessionReader.Dsh(dshDir,dir,at+5,at,cache,true).Count==0,"partial skipped");
        FileAt(JsonSerializer.Serialize(new{record=new{identity=new{cwd=other},rows=new{
            title=new{val="同名测试"},sessionListMetadata=new{val=new{blank=false,lastPromptAt=(long)at*1000}},
            turnBoundary=new{val=new{lastTurn=1,lastStepBoundary=new{kind="end"}}}}}}));
        Test(!SessionReader.Dsh(dshDir,dir,at+5,at,cache,false).Any(),"DSH child off");
        Job dsh;
        using(var held=new FileStream(filename,FileMode.Open,FileAccess.ReadWrite,FileShare.ReadWrite|FileShare.Delete))
            dsh=SessionReader.Dsh(dshDir,dir,at+5,at,cache,true).Single();
        Test(dsh.Project==other&&dsh.ConversationId==id.ToString("D"),"DSH scope cache");
        Test(!SessionReader.Dsh(dshDir,dir,at+5,at,cache,false).Any(),"DSH re-filter cached positive");
        Console.WriteLine("PASS b38 · DSH incomplete then shared projection, child scope change, cache and identity");

        var codex=dsh with{App="Codex",Id="codex-turn-"+Guid.NewGuid(),Project=dir};
        var same=running with{Title=dsh.Title};
        var three=new[]{dsh,codex,same};
        Test(Lookup.Tasks(three,"同名",null,null).Count()==3,"three clients");
        Test(Lookup.Tasks(three,"同名",null,other).Single()==dsh,"project filter");
        Test(Lookup.Tasks(three,"同名","Codex",null).Single()==codex,"app filter");
        Test(!Lookup.Tasks(three,"not a title",null,null).Any(),"empty results");
        Test(!Lookup.Authorized(dsh,[],dir)&&!Lookup.Authorized(dsh,[new("dsh.exe",dsh.App)],dir)&&
            Lookup.Authorized(dsh,[new("dsh.exe",dsh.App,IncludeChildren:true)],dir),"authorized records only");
        foreach(var q in new[]{"反重力","ANTIGRAVITY","Codex","DeepSeek","DSH","深度求索"})
            Test(Supported.Names.Count(n=>Lookup.Software(n,q))==1,"app alias");
        Console.WriteLine("PASS b38 · software aliases, same-title across apps, task keywords, project filters, no results, authorization");

        string root=Directory.CreateDirectory(Path.Combine(dir,"search")).FullName;
        foreach(var name in new[]{"甲","乙",".secret"})Directory.CreateDirectory(Path.Combine(root,name,"同名 文件夹"));
        var projects=Projects.Search(root,"同名 文",CancellationToken.None);
        Test(projects.Items.Count==2&&projects.Items.Distinct().Count()==2,"same-name paths");
        Test(Projects.Search(Path.GetPathRoot(root)!,"",CancellationToken.None).Denied,"reject disk root");
        try{Projects.Search(root,"",new CancellationToken(true));throw new Exception("cancel ignored");}catch(OperationCanceledException){}
        cfg=new Preferences();cfg.ChangeWorkspace(root);cfg.Apps.Add(new("Codex.exe","Codex"));
        cfg.ChangeWorkspace(root+Path.DirectorySeparatorChar);
        Test(cfg.Apps[0].Enabled,"same project no pause");
        cfg.ChangeWorkspace(other);
        Test(!cfg.Apps[0].Enabled&&cfg.RecentProjects.Contains(root),"switch pauses");
        Console.WriteLine("PASS b38 · bounded project lookup, hidden folders, cancellation, recent projects and pause on switch");

        Test(JumpPolicy.Link(codex,false)=="codex://threads/"+id.ToString("D"),"codex typed link");
        Test(JumpPolicy.Link(dsh,true)=="dsh://open"&&JumpPolicy.Link(dsh,false)==null,"restore DSH only");
        Test(JumpPolicy.Link(codex with{ConversationId="https://invalid/"},true)==null,"never launch job input");
        Test(JumpPolicy.LinkItem("session-item-"+id,dsh)&&!JumpPolicy.LinkItem("delete-session-"+id,dsh)
            &&!JumpPolicy.LinkItem("session-"+Guid.NewGuid(),dsh),"strict navigation");
        Test(JumpPolicy.UniqueBest([2,2])<0,"ambiguous IDs");
        Test(JumpPolicy.ResultLabel(JumpResult.WindowOnly)!=JumpPolicy.ResultLabel(JumpResult.Exact),"window is not selection");
        Console.WriteLine("PASS b38 · exact UUID routing, DSH window only, deny unrelated actions, conflicting identities");

        var gui=Path.Combine(dir,"app","Codex.exe");
        var cli=Path.Combine(dir,"cli","codex.exe");
        var desktop=new Source("Codex.exe","Codex");
        Test(JumpPolicy.RouteMatches(desktop,gui,[gui,gui],[cli,gui]),"desktop plus same-named CLI");
        Test(!JumpPolicy.RouteMatches(desktop,cli,[gui],[cli,gui])&&
             !JumpPolicy.RouteMatches(desktop,gui,[cli,gui],[cli,gui])&&
             !JumpPolicy.RouteMatches(desktop,gui,[],[cli,gui])&&
             !JumpPolicy.RouteMatches(desktop with{Path=cli},gui,[gui],[gui])&&
             !JumpPolicy.RouteMatches(desktop,gui,[gui],[]),"ambiguous, wrong handler or stopped");
        Console.WriteLine("PASS b38 · verified route owner amid duplicate background executables and fail-closed conflicts");

        var log=new SignalHistory(at);
        log.Observe(all,all,stats,at+6);
        log.Notice(done,"已弹出",at+7);
        log.Notice(done with{Updated=at+1},"已处理",at+8);
        Test(log.Describe().Contains("已弹出"),"old job must not hide current notification status");
        var excluded=new SignalHistory(at);
        var outside=new ScanStats();
        outside.Reject(at+1);excluded.Observe([],[],outside,at+2);
        Test(excluded.Describe().Contains("近期记录在范围外"),"out-of-project diagnostics");
        var unknown=new SignalHistory(at);
        var broken=new ScanStats{Invalid=1};
        broken.Accept(at+1);unknown.Observe([],[],broken,at+3);
        Test(unknown.Describe().Contains("状态未识别"),"unknown state diagnostics");
        Console.WriteLine("PASS b38 · mismatched project vs unknown state and live notification diagnostics");
        var text=log.Describe()+SafeReport.Error(new IOException(dir,new UnauthorizedAccessException("untrusted data")));
        Test(!text.Contains(dir)&&!text.Contains("untrusted data")&&!text.Contains("同名测试")&&!text.Contains("资料 仓")&&
            text.Contains("UnauthorizedAccessException")&&text.Contains("0x80070005"),"redaction");
        var store=new ProfileStore(Path.Combine(dir,"normal"),Path.Combine(dir,"spare"));
        Test(store.CheckStorage(true)==0&&store.ProbeStatus.Contains("备用目录")&&store.ProbeStatus.Contains("本地应用数据"),"two separate probe locations");
        var prefs=store.Load();prefs.ChangeWorkspace(root);
        prefs.Apps.Add(new("Antigravity.exe","Antigravity",IncludeChildren:true));
        prefs.Demo(at);Test(store.Save(prefs),"save");
        var pcts=new[]{5,15,25}.Select(i=>{prefs.AdvanceDemo(at+i);return prefs.LocalTasks.Single().Percent;}).ToArray();
        Test(pcts.SequenceEqual(new int?[]{16,50,83}),"sample 5/15/25");
        prefs.AdvanceDemo(at+30);
        Test(store.Save(prefs),"replace");
        var loaded=new ProfileStore(Path.Combine(dir,"normal"),Path.Combine(dir,"spare")).Load();
        Test(loaded.Apps.Single() is {Enabled:true,IncludeChildren:true} && loaded.Workspace==root
            && loaded.LocalTasks.Single() is {Start:at,Phase:"done"},"saved choices survive reload");
        Console.WriteLine("PASS b38 · redacted diagnostics, two probes, live samples 16/50/83 and saved choices/demo reload");
    }
}
