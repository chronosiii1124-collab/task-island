using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace TaskIsland;

// Only per-user locations. Never put the profile beside the portable EXE or in %TEMP%.
internal sealed class ProfileStore {
    sealed record Location(string Dir,bool Backup) {
        public string Name=>Backup?"备用目录":"本地应用数据";
        public string FileName=>Path.Combine(Dir,"settings.json");
    }
    readonly List<Location> locations=new();
    Location? current;
    bool readFailed;
    string? firstIssue;
    public string ProbeStatus {get;private set;}="存储未单独检测";
    public string LastSave {get;private set;}="尚无保存尝试";
    public string Locations=>string.Join(" · ",locations.Select(loc=>loc.Name+(Directory.Exists(loc.Dir)?"已存在":"未发现")));
    public static string UserFolder(Environment.SpecialFolder kind){
        string path=Environment.GetFolderPath(kind,Environment.SpecialFolderOption.DoNotVerify);
        if(UsableRoot(path))return path;
        string fallback=Environment.GetEnvironmentVariable(kind==Environment.SpecialFolder.UserProfile?"USERPROFILE":"LOCALAPPDATA")??"";
        return UsableRoot(fallback)?fallback:"";
    }
    public static bool SameRoot(Environment.SpecialFolder kind,string envKey) =>
        Projects.Matches(Environment.GetFolderPath(kind,Environment.SpecialFolderOption.DoNotVerify),Environment.GetEnvironmentVariable(envKey)??"",false);

    public bool Temporary {get;private set;}
    public bool Backup=>current?.Backup==true;
    public string Status {get;private set;}="尚未写入配置";

    public ProfileStore():this(
        UserFolder(Environment.SpecialFolder.LocalApplicationData),
        UserFolder(Environment.SpecialFolder.UserProfile)) {}
    internal ProfileStore(string local,string home) {
        if(UsableRoot(local))locations.Add(new(Path.Combine(local,"TaskIsland","Pilot"),false));
        if(UsableRoot(home))locations.Add(new(Path.Combine(home,".task-island","Pilot"),true));
    }
    static bool UsableRoot(string path)=>!string.IsNullOrWhiteSpace(path)&&Path.IsPathFullyQualified(path)
        && !path.StartsWith(@"\\")&&Path.TrimEndingDirectorySeparator(path)!=Path.GetPathRoot(path);
    static bool StorageError(Exception e)=>e is IOException or UnauthorizedAccessException or System.Security.SecurityException;
    static string Describe(Exception e)=>SafeReport.Error(e);
    static void CheckDirectory(string dir) {
        // Neither of the two app-owned subdirectories may redirect to another location.
        var leaf=new DirectoryInfo(dir);
        foreach(var item in new[]{leaf.Parent,leaf})
            if(item!=null && item.Exists && item.Attributes.HasFlag(FileAttributes.ReparsePoint))
                throw new IOException("Unexpected linked profile directory");
    }

    public Preferences Load() {
        foreach(var loc in locations) {
            try {
                CheckDirectory(loc.Dir);
                if(!File.Exists(loc.FileName))continue;
                if(File.GetAttributes(loc.FileName).HasFlag(FileAttributes.ReparsePoint))
                    throw new IOException("Unexpected linked profile");
                var prefs=Preferences.Load(loc.FileName);
                current=loc;
                Status="配置已读取 · "+loc.Name;
                return prefs;
            } catch(Exception e) when(StorageError(e)||e is JsonException or InvalidDataException or ArgumentException) {
                // An existing unreadable file must never be overwritten with defaults.
                Temporary=readFailed=true;
                Status="仅本次有效 · "+loc.Name+"读取失败 · "+Describe(e)+"。原文件已保留。";
                return new(){UsageEnabled=false};
            }
        }
        return new(){SetupPending=true,UsageEnabled=false};
    }

    // Bind to the first existing or successfully created profile for this session.
    // Never fork an existing profile if an update temporarily fails.
    public bool Save(Preferences prefs) {
        if(readFailed)return false;
        var issues=new List<string>();
        foreach(var loc in locations) {
            if(current!=null && loc!=current)continue;
            string step="检查目录";
            bool exists=Directory.Exists(loc.Dir);
            string label=loc.Name+(exists?"（已有）":"（未发现）");
            try {
                CheckDirectory(loc.Dir);
                if(current==null&&File.Exists(loc.FileName))
                    throw new IOException("Profile appeared after startup");
                Write(loc.FileName,prefs,s=>step=s,overwrite:current!=null);
                LastSave=label+" · 已提交";
                current=loc;
                Temporary=false;
                if(!loc.Backup)firstIssue=null;
                Status="配置已保存 · "+loc.Name+(firstIssue==null?"":"。"+firstIssue);
                return true;
            } catch(Exception e) when(StorageError(e)||e is JsonException or ArgumentException or NotSupportedException) {
                var issue=label+" · "+step+"失败 · "+Describe(e);
                issues.Add(issue);
                if(!loc.Backup)firstIssue=issue;
                if(!StorageError(e))break;
            }
        }
        Temporary=true;
        LastSave=string.Join(" / ",issues);
        Status="仅本次有效 · "+(issues.Count==0?"找不到可用的用户目录":string.Join("。",issues));
        return false;
    }

    internal static void Write(string path,Preferences prefs,Action<string>? stage=null,bool overwrite=true) {
        stage?.Invoke("序列化");
        var bytes=JsonSerializer.SerializeToUtf8Bytes(prefs);
        stage?.Invoke("创建目录");
        var dir=Path.GetDirectoryName(path)!;
        if(!Directory.Exists(dir))Directory.CreateDirectory(dir);
        stage?.Invoke("复核目录");
        CheckDirectory(dir);
        var temp=Path.Combine(dir,"island-"+Guid.NewGuid().ToString("N")+".tmp");
        bool created=false;
        try {
            stage?.Invoke("创建临时文件");
            using(var stream=new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {
                created=true;
                stage?.Invoke("写入数据");
                stream.Write(bytes);
                stage?.Invoke("刷新文件");
                stream.Flush(true);
            }
            stage?.Invoke("提交配置（移动）");
            if(overwrite && File.Exists(path)){
                stage?.Invoke("提交配置（替换）");
                if((File.GetAttributes(path)&FileAttributes.ReparsePoint)!=0)throw new IOException();
                if(OperatingSystem.IsWindows())File.Replace(temp,path,null);
                else File.Move(temp,path,true);
            } else File.Move(temp,path,false);
            created=false;
        } finally {
            if(created)try{File.Delete(temp);}catch(Exception e) when(StorageError(e)){}
        }
    }

    // Probe only our own random file. No access to real settings or credentials.
    public int CheckStorage(bool all=false) {
        var notes=new List<string>();
        int code=21;
        foreach(var loc in locations) {
            string path=Path.Combine(loc.Dir,"probe-"+Guid.NewGuid().ToString("N")+".json");
            string stage="检查目录";
            var label=loc.Name+(Directory.Exists(loc.Dir)?"（已有）":"（未发现）");
            bool created=false;
            try {
                CheckDirectory(loc.Dir);
                try {
                    var prefs=new Preferences();
                    prefs.Demo(100);
                    Write(path,prefs,s=>stage=s,overwrite:false);
                    created=true;
                    stage="首次读回";
                    if(Preferences.Load(path).LocalTasks.SingleOrDefault() is not {Start:100,Phase:"running"})
                        throw new InvalidDataException();
                    // The probe directory stands in for a project. No monitor is started.
                    stage="模拟项目与来源";
                    prefs.ChangeWorkspace(loc.Dir);
                    prefs.Apps.Add(new("Antigravity.exe","Antigravity",IncludeChildren:true));
                    prefs.AdvanceDemo(130);
                    Write(path,prefs,s=>stage=s);
                    stage="读回校验";
                    var loaded=Preferences.Load(path);
                    if(loaded.LocalTasks.SingleOrDefault() is not {Start:100,Phase:"done",Percent:100} ||
                       !Projects.Matches(loaded.Workspace,loc.Dir,false)||
                       loaded.Apps.SingleOrDefault() is not {Enabled:true,Name:"Antigravity",IncludeChildren:true})
                        throw new InvalidDataException();
                } finally {
                    if(created)try{File.Delete(path);}
                    catch(Exception){stage="清理探测文件";throw;}
                }
                notes.Add(label+" · 创建、替换、两次读回通过");
                if(code==21)code=loc.Backup?20:0;
                if(!all)break;
            } catch(Exception e) {
                notes.Add(label+" · "+stage+"失败 · "+Describe(e));
                if(stage=="清理探测文件"){code=23;break;}
                if(!StorageError(e)){code=22;break;}
            }
        }
        ProbeStatus=notes.Count==0?"没有有效用户目录":string.Join("。",notes);
        return code;
    }
}
