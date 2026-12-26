using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using TaskIsland;

public static class CodexChecks {
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)]string filename,out IntPtr db,int flags,IntPtr vfs);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_exec(IntPtr db,[MarshalAs(UnmanagedType.LPUTF8Str)]string sql,IntPtr cb,IntPtr ctx,IntPtr err);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);

    static void Require(bool condition,string label) {
        if(!condition)throw new Exception("Codex: "+label);
    }

    public static void Verify() {
        var home=Directory.CreateTempSubdirectory("island-codex-");
        IntPtr db=0;
        try {
            const long epoch=1750000000;
            var root=home.CreateSubdirectory("A's 项目").FullName;
            var sub=Directory.CreateDirectory(Path.Combine(root,"子目录")).FullName;
            var logs=home.CreateSubdirectory(Path.Combine(".codex","sessions")).FullName;
            var index=Path.Combine(home.FullName,".codex","state_5.sqlite");
            var reader=new CodexReader();
            bool missing=false;
            try {reader.Read(home.FullName,root,false,epoch,epoch);}
            catch(FileNotFoundException){missing=true;}
            Require(missing && !File.Exists(index),"missing index is reported and never created");
            Require(sqlite3_open_v2(index,out db,6,0)==0,"create synthetic index");
            void Sql(string text)=>Require(sqlite3_exec(db,text,0,0,0)==0,"fixture SQL");
            Sql("""
                PRAGMA journal_mode=WAL;
                CREATE TABLE threads(id TEXT,rollout_path TEXT,name TEXT,cwd TEXT,archived INTEGER,
                    originator TEXT,thread_source TEXT,updated_at INTEGER);
                """);
            string Log(Guid id)=>Path.Combine(logs,$"rollout-test-{id:D}.jsonl");
            string Event(int n,string type,object payload)=>
                JsonSerializer.Serialize(new {timestamp=DateTimeOffset.FromUnixTimeSeconds(epoch+n),ordinal=12,type,payload})+"\n";
            string Begin(Guid turn,int n)=>Event(n,"event_msg",new {type="task_started",turn_attribution=new {turn_id=turn,turn_trigger="composer"},root_turn_id=turn,turn_id=turn});
            string End(Guid turn,int n,string kind="task_complete")=>Event(n,"event_msg",new {type=kind,turn_id=turn});
            void Add(Guid id,string dir,Guid turn,string source="user",int archived=0,int age=0,string? overridePath=null) {
                var path=overridePath??Log(id);
                File.WriteAllText(path,Begin(turn,1));
                static string Quote(string s)=>s.Replace("'","''");
                Sql($"INSERT INTO threads(id,rollout_path,name,cwd,archived,originator,thread_source,updated_at) VALUES ('{id:D}','{Quote(path)}','同名任务','{Quote(dir)}',{archived},'Codex Desktop','{source}',{epoch-age})");
            }
            var usageScope=home.CreateSubdirectory("Usage").FullName;
            var usageId=Guid.NewGuid();
            Add(usageId,usageScope,Guid.NewGuid(),age:86401);
            using(var stream=typeof(CodexChecks).Assembly.GetManifestResourceStream("usage.jsonl")!)
            using(var sr=new StreamReader(stream)){
                var sample=sr.ReadToEnd();
                File.WriteAllText(Log(usageId),sample);
                var m=new CodexReader();
                MeterReport ReadMeter()=>m.ReadUsage(home.FullName,usageScope,epoch);
                var report=ReadMeter();
                Require(report.Turns.Length==2 && report.Turns[1].Count==new TokenUsage(130,70,50,11) &&
                    report.Turns[0].Count.Total==100 && report.Turns[0].Phase=="已中止","shared usage fixture");
                Require(report.Windows.Length==2 && report.Windows[0].Minutes==300 && report.Windows[1].Used==22,"actual limit windows");
                Require(report.Find(new Job("codex-turn-"+report.Turns[0].Id,"Codex","Demo","running",1,2,ConversationId:usageId.ToString()))!=null,"join by thread and turn");
                using(var encoder=new ZstdSharp.Compressor()){
                    File.WriteAllBytes(Log(usageId)+".zst",encoder.Wrap(System.Text.Encoding.UTF8.GetBytes(sample)).ToArray());
                }
                File.Delete(Log(usageId));m.ClearUsage();
                Require(ReadMeter().Turns.Sum(t=>t.Count.Total)==280,"compressed fallback");
                Sql($"UPDATE threads SET rollout_path=rollout_path||'.zst' WHERE id='{usageId}'");
                Require(ReadMeter().Turns.Sum(t=>t.Count.Total)==280,"indexed compressed history");
                File.WriteAllText(Log(usageId)+".zst","damaged");
                Require(ReadMeter().Partial,"bad zstd marked partial");
                Sql($"UPDATE threads SET rollout_path=substr(rollout_path,1,length(rollout_path)-4) WHERE id='{usageId}'");
                File.WriteAllText(Log(usageId),sample);
                Console.WriteLine("PASS b52 · compressed historical fallback, explicit and damaged");
                File.AppendAllText(Log(usageId),sample);
                Require(ReadMeter().Turns.Sum(t=>t.Count.Total)==280,"ignore replay");
                m.ClearUsage();
                Require(ReadMeter().Turns.Sum(t=>t.Count.Total)==280,"restore from logs");
                File.WriteAllText(Log(usageId),sample.Split('\n')[0]);
                Require(ReadMeter().Turns.Length==0,"partial line");
                File.AppendAllText(Log(usageId),"\n");
                Require(ReadMeter().Turns.Length==1,"partial line recovery");
                string Count(string time,int value,int added,string id="") =>
                    "{\"timestamp\":\"2026-12-20T00:00:"+time+".000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\","+id+
                    "\"info\":{\"total_token_usage\":{\"input_tokens\":"+value+",\"output_tokens\":0,\"total_tokens\":"+value+"},"+
                    "\"last_token_usage\":{\"input_tokens\":"+added+",\"output_tokens\":0,\"total_tokens\":"+added+"}}}}\n";
                File.AppendAllText(Log(usageId),Count("03",50000,50000)+Count("04",50000,30376)+Count("05",50060,60,"\"turn_id\":\"invalid\",")+Count("04",50040,40)+Count("06",50100,40));
                var exact=ReadMeter();
                Require(exact.Turns.Single().Count.Total==50040 && exact.Unknown==60,"counter evidence wins over last on compaction, stale and malformed direct id");
                Console.WriteLine("PASS · Windows compaction, late events and invalid reference");
                var options=new Preferences();
                Require(options.UsageEnabled&&options.UsageAllProjects&&options.UsageArea==UsagePartition.General,"new usage settings default to all in the current partition");
                var alternate=Guid.NewGuid();var private1=Guid.NewGuid();var private2=Guid.NewGuid();var conflict=Guid.NewGuid();
                Add(alternate,home.CreateSubdirectory("Other Project").FullName,Guid.NewGuid());
                Add(private1,home.CreateSubdirectory("分区A-synthetic").FullName,Guid.NewGuid());
                Add(private2,home.CreateSubdirectory("分区B-synthetic").FullName,Guid.NewGuid());
                Add(conflict,home.CreateSubdirectory("分区A-分区B-synthetic").FullName,Guid.NewGuid());
                MeterReport All(UsagePartition zone,double now)=>m.ReadUsage(home.FullName,"",now,zone);
                var initial=All(UsagePartition.General,epoch);
                Require(initial.Projects==2&&initial.Turns.Length==2&&initial.Turns.Any(x=>x.Thread==alternate),"auto projects and isolated roots");
                string secondFolder=Path.Combine(home.FullName,"Other Project");
                Require(m.ReadUsage(home.FullName,usageScope,epoch,null,[secondFolder]).Projects==2,"manual multi");
                Require(m.ReadUsage(home.FullName,usageScope,epoch,null,[],[secondFolder]).Projects==1,"linked alias");
                Require(!CodexReader.SameArea("groupa","groupb")&&!CodexReader.SameArea("mixed-groupa-groupb","mixed-groupa-groupb"),"partition guard");
                Console.WriteLine("PASS b52 · manual projects, aliases and mixed scope denial");
                var another=Guid.NewGuid();
                Add(another,home.CreateSubdirectory("Later Project").FullName,Guid.NewGuid());
                Require(All(UsagePartition.General,epoch+14).Projects==3,"new project index refresh");
                Require(All(UsagePartition.GroupA,epoch+15).Turns.Single().Thread==private1,"groupa only synthetic");
                Require(All(UsagePartition.GroupB,epoch+16).Turns.Single().Thread==private2,"groupb only synthetic");
                Require(ReadMeter().Turns.Single().Thread==usageId,"manual override");
                foreach(var key in new[]{alternate,private1,private2,conflict,another})Sql($"DELETE FROM threads WHERE id='{key:D}'");
                Console.WriteLine("PASS · Windows defaults, automatic discovery, later project, isolated scopes, manual mode");
                Console.WriteLine("PASS · scoped Windows usage, two turns, cache, abort, replay, limits, restore, partial line");
            }
            Sql($"DELETE FROM threads WHERE id='{usageId:D}'");
            var a=Guid.NewGuid();var b=Guid.NewGuid();
            var first=Guid.NewGuid();var second=Guid.NewGuid();
            var orcaId=Guid.NewGuid();var childId=Guid.NewGuid();
            Add(orcaId,root,first);Add(childId,root,second,"subagent");
            Sql($"UPDATE threads SET originator='orca_desktop' WHERE id='{orcaId}'");
            Sql($"CREATE TABLE thread_spawn_edges(parent_thread_id TEXT,child_thread_id TEXT); INSERT INTO thread_spawn_edges VALUES ('{orcaId}','{childId}')");
            var probe=new CodexReader();
            Require(probe.Read(home.FullName,root,false,epoch+3,epoch,true).Single().App=="Orca" &&
                probe.Read(home.FullName,root,false,epoch+3,epoch).Count==0,"independent Orca");
            var setupStore=new ProfileStore(home.CreateSubdirectory("setup54").FullName,home.CreateSubdirectory("backup54").FullName);
            var prefs=setupStore.Load();
            Require(prefs.SetupPending&&!prefs.UsageEnabled,"fresh install waits");
            Require(CodexReader.Suggestions(sub,UsagePartition.General,epoch).Count==0,"no metadata fallback");
            Require(setupStore.Save(prefs)&&setupStore.Load() is {SetupPending:true,UsageEnabled:false},"skip without enabling");
            var suggested=CodexReader.Suggestions(home.FullName,UsagePartition.General,epoch+3);
            Require(suggested.Any(r=>r.App=="Orca"&&r.Folder==root)&&!suggested.Any(r=>r.App=="Codex"&&r.Folder==root),"recent matching project only");
            try{FirstSetup.Apply(prefs,root,[],true);throw new Exception("empty selection");}catch(ArgumentException){}
            Require(prefs.Workspace==""&&prefs.Apps.Count==0,"no changes on invalid selection");
            FirstSetup.Apply(prefs,root,["Orca","Orca"],true);
            Require(!prefs.SetupPending&&prefs.UsageEnabled&&!prefs.UsageAllProjects&&prefs.UsageFolder==root&&prefs.Apps.Single().Name=="Orca","only approved scope");
            Require(setupStore.Save(prefs)&&!setupStore.Load().SetupPending,"settled setup persists");
            try{FirstSetup.Apply(prefs,sub,["Codex"],false);throw new Exception("overwrite");}catch(InvalidOperationException){}
            Require(prefs.Workspace==root&&prefs.Apps.Single().Name=="Orca","old config retained");
            Console.WriteLine("PASS b54 · first install, suggestions, approval, duplicate choice, persistence and upgrade guard");
            var family=probe.ReadUsage(home.FullName,root,epoch+3);
            Require(family.Turns.Length==2 && Analytics.Merge(family).Single().Thread==orcaId,"verified child");
            Sql($"DELETE FROM threads WHERE id IN ('{orcaId}','{childId}'); DROP TABLE thread_spawn_edges");
            Console.WriteLine("PASS b52 · independent Orca and linked child");
            Add(a,root,first);
            Add(b,sub,second);
            Add(Guid.NewGuid(),root,Guid.NewGuid(),source:"subagent");
            Add(Guid.NewGuid(),root,Guid.NewGuid(),archived:1);
            Add(Guid.NewGuid(),root,Guid.NewGuid(),age:86401);
            Add(Guid.NewGuid(),Directory.CreateDirectory(root+"-other").FullName,Guid.NewGuid());
            Add(Guid.NewGuid(),Directory.CreateDirectory(Path.Combine(root,".hidden")).FullName,Guid.NewGuid());
            if(!OperatingSystem.IsWindows()) {
                var link=Path.Combine(root,"link");
                Directory.CreateSymbolicLink(link,root+"-other");
                Add(Guid.NewGuid(),link,Guid.NewGuid());
            } else {
                Sql($"UPDATE threads SET cwd='\\\\?\\'||cwd WHERE id='{a:D}'");
            }
            Job[] Read(int n,bool tree=true,long since=epoch)=>
                reader.Read(home.FullName,root,tree,epoch+n,since).ToArray();
            Job Current(int n)=>Read(n,false).Single();
            Require(Current(2) is {Phase:"running",Model:null} && !reader.HasReceipts,"single root legacy schema");
            var both=Read(2);
            Require(both.Length==2 && both.Select(j=>j.Id).Distinct().Count()==2 && both.All(j=>j.Title=="同名任务"),"exact concurrent conversations, hidden/sibling/archived/child excluded");
            var escaped=Guid.NewGuid();
            Add(escaped,root,Guid.NewGuid(),overridePath:Path.Combine(home.FullName,$"rollout-test-{escaped:D}.jsonl"));
            Require(Read(3).Length==2 && reader.Partial,"reject rollout outside sessions");
            Sql($"DELETE FROM threads WHERE id='{escaped:D}'");
            Sql($"""
                ALTER TABLE threads ADD COLUMN model TEXT;
                UPDATE threads SET model='gpt-5';
                UPDATE threads SET model='secret-test' WHERE id='{b:D}';
                CREATE TABLE thread_read_receipts(thread_id TEXT,last_published_turn TEXT,first_unread_turn TEXT);
                """);
            var model=Read(3);
            Require(model.Single(j=>j.ConversationId==a.ToString("D")).Model=="gpt-5" &&
                    model.Single(j=>j.ConversationId==b.ToString("D")).Model==null && !reader.Partial,"model and conversation identity");
            File.AppendAllText(Log(a),End(second,3));
            Require(Current(3).Phase=="running","wrong turn ignored");
            File.AppendAllText(Log(a),End(first,4).TrimEnd());
            Require(Current(4).Phase=="running","unfinished end ignored");
            File.AppendAllText(Log(a),"\n");
            Sql($"INSERT INTO thread_read_receipts VALUES ('{a:D}','{first:D}','{first:D}')");
            Require(Current(5) is {Phase:"done",ReadAtSource:false},"completed but unread");
            Sql("UPDATE thread_read_receipts SET first_unread_turn=NULL");
            Require(Current(6).ReadAtSource && Read(6,true,epoch+5).Single().Phase=="running","read receipt and history cutoff");
            Console.WriteLine("PASS · Codex scoped parallel turns, schema changes, read receipts, partial writes and path guards");

            var third=Guid.NewGuid();
            string Ask(int n,string call,bool async=true)=>Event(n,"response_item",new {
                type="function_call",name=async?"request_user_input_async":"request_user_input",arguments=new string('a',300000),call_id=call});
            string Ack(int n,string call)=>Event(n,"response_item",new {type="function_call_output",call_id=call,output="accepted"});
            string Reply(int n,string call)=>
                "{\"timestamp\":\""+DateTimeOffset.FromUnixTimeSeconds(epoch+n).ToString("O")+"\",\"type\":\"response_item\",\"payload\":"+
                """{"type":"message","role":"user","content":[{"type":"input_text","text":"<send_user_message_question_reply>\n[{\"questionItemId\":\"[\\\"request_user_input_async\\\",\\\"call_fixture_1\\\",0]\",\"answer\":\"yes\"}]\n</send_user_message_question_reply>"}]}}""".Replace("call_fixture_1",call)+"\n";
            File.AppendAllText(Log(a),Begin(third,7)+new string('A',5*1024*1024)+"\n"+Ask(8,"call_fixture_1")+Ack(9,"call_fixture_1"));
            Require(Current(9) is {Phase:"waiting",ReadAtSource:false},"async waits past acceptance; old receipt ignored");
            reader.Reset();
            Require(Current(9).Phase=="waiting","cold restart after large output");
            File.AppendAllText(Log(a),Reply(10,"call_other_1")+Reply(11,"call_fixture_1").TrimEnd());
            Require(Current(11).Phase=="waiting","unrelated and incomplete replies ignored");
            File.AppendAllText(Log(a),"\n");
            Require(Current(12).Phase=="running","matching reply resumes");
            File.AppendAllText(Log(a),Ask(13,"call_fixture_2",false)+Ack(14,"call_other_2"));
            Require(Current(14) is {Phase:"waiting",Updated:epoch+13},"repeat question has a new timestamp");
            File.AppendAllText(Log(a),Ack(15,"call_fixture_2"));
            Require(Current(15).Phase=="running","synchronous tool output resumes");
            File.AppendAllText(Log(a),End(third,16,"turn_aborted"));
            Require(Current(16) is {Phase:"stopped", ReadAtSource:false},"interruption");
            var isolated=home.CreateSubdirectory("Synthetic53").FullName;
            var tid=Guid.NewGuid();var sid=Guid.NewGuid();
            Sql("CREATE TABLE agent_session_records(session_id TEXT,record_json TEXT)");
            var record=JsonSerializer.Serialize(new{provider="codex",location=new{executionHostId="local"},providerHandleChain=new[]{new{handle=new{threadId=tid,provider="codex"}}},conversationName="模拟窗口"});
            Sql($"INSERT INTO agent_session_records VALUES ('{sid}','{record}')");
            var orcaLinks=CodexReader.OrcaMap(index,[tid]);
            Require(orcaLinks[tid].Id==sid&&JumpPolicy.Rank(new Job("example","Orca","模拟窗口","done",0,1,Turn:true,ConversationId:tid.ToString()){OrcaSession=sid},"session-"+sid,null,false)==2,"orca exact route");
            Sql($"INSERT INTO agent_session_records VALUES ('{Guid.NewGuid()}','{record}')");
            Require(CodexReader.OrcaMap(index,[tid]).Count==0,"orca ambiguous route");
            Console.WriteLine("PASS b53 · Orca session resolution and ambiguous mapping");
            Add(tid,isolated,first);
            Sql($"ALTER TABLE threads ADD COLUMN creator_account_id TEXT; ALTER TABLE threads ADD COLUMN tokens_used INTEGER; UPDATE threads SET creator_account_id='fixture',tokens_used=30 WHERE id='{tid}'");
            string Row(int ordinal,string type,object payload)=>JsonSerializer.Serialize(new {timestamp=DateTimeOffset.FromUnixTimeSeconds(epoch+ordinal),ordinal,type,payload})+"\n";
            string Header(int n,long bytes)=>Row(n,"session_meta",new{id=tid,cwd=isolated,creator_account_id="fixture",thread_source="user",history_base=n==0?null:new{thread_id=tid,end_ordinal_exclusive=n,end_byte_offset=bytes}});
            object Tokens(int n)=>new{input_tokens=n,output_tokens=0,total_tokens=n};
            string Round(int n,Guid turn,int count,int total)=>Row(n,"event_msg",new{type="task_started",turn_id=turn})+
                Row(n+1,"event_msg",new{type="token_count",info=new{total_token_usage=Tokens(total),last_token_usage=Tokens(count)}})+Row(n+2,"event_msg",new{type="task_complete",turn_id=turn});
            var prefix=Header(0,0)+Round(1,first,10,10);
            var cut=System.Text.Encoding.UTF8.GetByteCount(prefix);
            var archive=Directory.CreateDirectory(Path.Combine(home.FullName,".codex","archived_sessions")).FullName;
            File.WriteAllText(Path.Combine(archive,$"rollout-before-{tid}.jsonl"),prefix);
            File.WriteAllText(Log(tid),Header(4,cut)+Round(5,second,20,30));
            var cacheDir=home.CreateSubdirectory("db53").FullName;
            var ready=new CodexReader().Persistent(cacheDir,home.FullName,isolated,epoch,null,null,null);
            Require(ready.Recovered==1&&ready.Compared==1&&ready.Conflicts==0&&ready.Points.Sum(p=>p.Count.Total)==30,"prefix totals");
            File.WriteAllText(Log(tid),Header(4,cut+1)+Round(5,second,20,30));
            var broken=new CodexReader().ReadUsage(home.FullName,isolated,epoch);
            Require(broken.Issues==1&&broken.Recovered==0&&broken.Turns.Length==1,"invalid offset");
            Console.WriteLine("PASS b53 · segmented usage and byte boundary reconciliation");
            File.Delete(Log(tid));
            var after=new CodexReader().Persistent(cacheDir,home.FullName,isolated,epoch,null,null,null);
            Require(after.Restored&&after.Turns.Length==2&&after.Turns.All(t=>!t.Name.Contains("同名任务")&&!t.Project.Contains("Synthetic53")),"restart redaction");
            Require(new CodexReader.UsageStore(cacheDir,"unrelated").Load()==null,"separate scope");
            var store=new CodexReader.UsageStore(cacheDir,CodexReader.CacheScope(null,isolated,null,null));
            store.Clear();Require(store.Load()==null,"purge");
            var missingParent=Guid.NewGuid();
            Sql($"CREATE TABLE thread_spawn_edges(parent_thread_id TEXT,child_thread_id TEXT); INSERT INTO thread_spawn_edges VALUES ('{missingParent}','{tid}')");
            var parentHeader=Row(0,"session_meta",new{id=missingParent,cwd=isolated,creator_account_id="fixture",thread_source="user"});
            var childHeader=Row(0,"session_meta",new{id=tid,cwd=isolated,creator_account_id="fixture",thread_source="subagent",parent_thread_id=missingParent});
            File.WriteAllText(Log(missingParent),parentHeader+Round(1,first,10,10));
            File.WriteAllText(Log(tid),childHeader+Row(2,"event_msg",new{type="task_started",turn_id=second,root_turn_id=first}));
            var restored=new CodexReader().ReadUsage(home.FullName,isolated,epoch);
            Require(restored.Recovered==1&&Analytics.Merge(restored).Single().Thread==missingParent,"verified unindexed parent");
            File.WriteAllText(Log(missingParent),parentHeader.Replace("fixture","other")+Round(1,first,10,10));
            Require(new CodexReader().ReadUsage(home.FullName,isolated,epoch).Recovered==0,"reject account mismatch");
            Console.WriteLine("PASS b53 · archive scope and missing parent identity");
            Console.WriteLine("PASS b53 · SQLite restart, metadata minimization, isolation and purge");
            Console.WriteLine("PASS · Codex long turns, asynchronous choice, matched replies, repeated prompts and cancellation");
        } finally {
            if(db!=0)sqlite3_close(db);
            home.Delete(true);
        }
    }
}
