using System;
using System.IO;
using System.Linq;
using TaskIsland;

static class StorageChecks {
    static void Expect(bool value,string label) {if(!value)throw new Exception(label);}
    // Called in three independent processes. A file blocking a directory simulates
    // unavailability without changing an ACL or touching a real profile.
    public static void RoundTrip(string root,string step){
        const double start=1770000000;
        string project=Path.Combine(root,"项目 A");
        if(step=="begin")Directory.CreateDirectory(project);
        foreach(string mode in new[]{"new","existing","fallback","memory"}){
            string folder=Path.Combine(root,"test-"+mode);
            string local=Path.Combine(folder,"local"),home=Path.Combine(folder,"home");
            if(step=="begin"){
                Directory.CreateDirectory(folder);
                if(mode=="existing")Directory.CreateDirectory(Path.Combine(local,"TaskIsland","Pilot"));
                if(mode is "fallback" or "memory")File.WriteAllText(local,"blocked");
                if(mode=="memory")File.WriteAllText(home,"blocked");
            }
            var profile=new ProfileStore(local,home);
            var p=profile.Load();
            bool memory=mode=="memory";
            if(step=="begin"){
                p.ChangeWorkspace(project);
                p.Apps.Add(new("Codex.exe","Codex",IncludeChildren:true));
                p.Demo(start);
                Expect(profile.Save(p)!=memory&&profile.Temporary==memory,"initial save");
                if(memory){
                    var a=new Activity(start);
                    a.Update(p,p.LocalTasks,start);
                    Expect(p.AdvanceDemo(start+30)&&a.Update(p,p.LocalTasks,start+30).Count==0&&
                        a.Queue.Advance(a.Visible,30)&&a.Queue.Current?.Phase=="done","memory demo");
                }
            }else if(memory){
                Expect(p.LocalTasks.Count==0&&p.Apps.Count==0&&File.ReadAllText(home)=="blocked"&&
                    File.ReadAllText(local)=="blocked","memory mode preserved unrelated files");
            }else{
                var job=p.LocalTasks.Single();
                Expect(p.Workspace==project&&p.Apps.Single() is {Name:"Codex",Enabled:true,IncludeChildren:true}&&
                    job.Start==start,"read selections, project and original start time");
                if(step=="finish"){
                    Expect(job.Phase=="running"&&p.AdvanceDemo(start+30)&&profile.Save(p),"replace after reopening");
                }else{
                    Expect(job.Phase=="done"&&job.Percent==100,"read completion");
                    var a=new Activity(start+60);
                    Expect(a.Update(p,p.LocalTasks,start+60).Count==0&&!a.Queue.Advance(a.Visible,60),"no repeated alert");
                }
            }
            Expect(profile.Backup==(mode=="fallback"),"stable location");
            if(step=="verify")Console.WriteLine("PASS b38 · three-process storage round trip · "+mode);
        }
    }
    public static void Verify(string sandbox) {
        string dir=Path.Combine(sandbox,"配置 测试");
        string local=Path.Combine(dir,"local"),home=Path.Combine(dir,"home");
        string primary=Path.Combine(local,"TaskIsland","Pilot","settings.json");
        string backup=Path.Combine(home,".task-island","Pilot","settings.json");
        var store=new ProfileStore(local,home);
        var prefs=store.Load();
        Expect(!Directory.Exists(dir),"load must not create files");
        Expect(store.CheckStorage()==0&&!Directory.EnumerateFiles(dir,"*",SearchOption.AllDirectories).Any(),"probe cleanup");
        prefs.Demo(100);
        Expect(store.Save(prefs)&&File.Exists(primary)&&!store.Backup,"first save with real demo");
        prefs.AdvanceDemo(130);
        Expect(store.Save(prefs)&&new ProfileStore(local,home).Load().LocalTasks.Single().Phase=="done","replace + reload");
        string data=File.ReadAllText(primary);
        Expect(new ProfileStore(local,home).CheckStorage()==0&&File.ReadAllText(primary)==data,"probe isolation");
        // A held destination can fail even with working directory creation.
        File.Move(primary,primary+".original");
        Directory.CreateDirectory(primary);
        Expect(!store.Save(prefs)&&store.Temporary&&store.Status.Contains("提交配置")&&
            !File.Exists(backup)&&!Directory.EnumerateFiles(Path.GetDirectoryName(primary)!,"*.tmp").Any(),"failed replace cleanup and no fork");
        Directory.Delete(primary);
        File.Move(primary+".original",primary);
        Expect(store.Save(prefs)&&!store.Temporary,"retry after transient error");
        File.WriteAllText(primary,"{");
        var fault=new ProfileStore(local,home);
        Expect(!fault.Save(fault.Load())&&File.ReadAllText(primary)=="{"&&!File.Exists(backup),"do not overwrite broken config");
        Console.WriteLine("PASS Windows profile · real demo save/replace/read, isolation, failed commit, cleanup, retry and corrupt config");

        string blocked=Path.Combine(dir,"unavailable");
        File.WriteAllText(blocked,"unavailable");
        var second=new ProfileStore(blocked,home);
        Expect(second.CheckStorage()==20&&!File.Exists(backup),"fallback probe");
        var other=second.Load();
        other.Demo(100);
        Expect(second.Save(other)&&second.Backup&&File.Exists(backup)&&second.Status.Contains("创建目录"),"fallback save with diagnostic");
        var reopen=new ProfileStore(Path.Combine(dir,"now-writable"),home);
        Expect(reopen.Load().LocalTasks.Single().Phase=="running"&&reopen.Backup,"preserve backup across restarts");
        var memory=new ProfileStore(blocked,blocked);
        var sample=memory.Load();
        sample.Demo(100);
        var activity=new Activity(100);
        activity.Update(sample,sample.LocalTasks,100);
        Expect(memory.CheckStorage()==21&&!memory.Save(sample)&&memory.Temporary&&memory.Status.Contains("0x"),"session mode");
        Expect(sample.AdvanceDemo(130)&&activity.Update(sample,sample.LocalTasks,130).Count==0&&
            activity.Queue.Advance(activity.Visible,130)&&activity.Queue.Current?.Phase=="done","offline demo card");
        Expect(!activity.Queue.Advance(activity.Visible,137)&&activity.Queue.Current==null,"offline card expiration");
        Expect(new ProfileStore("","relative").CheckStorage()==21,"never save to working directory");
        Expect(File.ReadAllText(blocked)=="unavailable","never replace unrelated file");
        Console.WriteLine("PASS Windows profile · backup, restart, no writable storage, 30s demo and 7s island result without persistence");
    }
}
