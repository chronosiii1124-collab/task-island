using System;
using System.IO;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;
using Microsoft.Win32;

namespace TaskIsland;

internal static class ClientApps {
    internal record State(bool Installed,bool Running);
    // Fixed products only. Never execute uninstall commands, shortcuts or paths from search results.
    internal static Dictionary<string,State> Discover(){
        var live=RunningFiles();
        var installed=new HashSet<string>(live.Keys);
        foreach(var hive in new[]{Registry.CurrentUser,Registry.LocalMachine})
        foreach(var branch in new[]{@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",@"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"}){
            try{
                using var keys=hive.OpenSubKey(branch);
                if(keys==null)continue;
                foreach(var key in keys.GetSubKeyNames()){
                    using var entry=keys.OpenSubKey(key);
                    if(entry?.GetValue("DisplayName") is string title)Detect(title);
                }
            }catch(Exception){}
        }
        foreach(var kind in new[]{Environment.SpecialFolder.Programs,Environment.SpecialFolder.CommonPrograms}){
            try{
                var path=Environment.GetFolderPath(kind);
                if(string.IsNullOrEmpty(path))continue;
                foreach(var file in Directory.EnumerateFiles(path,"*.lnk",new EnumerationOptions{
                    IgnoreInaccessible=true,AttributesToSkip=FileAttributes.ReparsePoint,RecurseSubdirectories=true,MaxRecursionDepth=3}).Take(3000))
                    Detect(Path.GetFileNameWithoutExtension(file));
            }catch(Exception){}
        }
        void Detect(string value){
            foreach(var app in Supported.Names)
                if(value.Equals(app,StringComparison.OrdinalIgnoreCase)||value.StartsWith(app+" ",StringComparison.OrdinalIgnoreCase)||
                    Supported.Product(value+".exe")==app)installed.Add(app);
        }
        foreach(var name in Supported.Names)if(Association(name,Executable) is {} path && Supported.Product(path)==name && File.Exists(path))installed.Add(name);
        return Supported.Names.ToDictionary(n=>n,n=>new State(installed.Contains(n),live.ContainsKey(n)));
    }

    static Dictionary<string,HashSet<string>> RunningFiles(string? packagedId=null){
        var live=new Dictionary<string,HashSet<string>>();
        using var self=Process.GetCurrentProcess();
        var session=self.SessionId;
        foreach(var p in Process.GetProcesses())using(p)try{
            if(Supported.Product(p.ProcessName+".exe") is not {} name || p.SessionId!=session ||
                p.MainModule?.FileName is not {} path || Supported.Product(path)!=name)continue;
            if(packagedId!=null&&!MatchesPackage(p.Id,packagedId))continue;
            if(!live.TryGetValue(name,out var files))live[name]=files=new(StringComparer.OrdinalIgnoreCase);
            files.Add(path);
        }catch(Exception){}
        return live;
    }

    [DllImport("shlwapi.dll",CharSet=CharSet.Unicode,ExactSpelling=true)]
    static extern int AssocQueryStringW(uint flags,uint what,string assoc,string? extra,StringBuilder value,ref uint length);
    [DllImport("kernel32.dll")]
    static extern SafeProcessHandle OpenProcess(uint access,bool inherit,int pid);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,ExactSpelling=true)]
    static extern int GetApplicationUserModelId(SafeProcessHandle process,ref uint length,StringBuilder id);
    static bool MatchesPackage(int pid,string expected){
        using var handle=OpenProcess(0x1000,false,pid); // PROCESS_QUERY_LIMITED_INFORMATION
        uint length=512;
        var id=new StringBuilder((int)length);
        return !handle.IsInvalid && GetApplicationUserModelId(handle,ref length,id)==0 &&
            string.Equals(id.ToString(),expected,StringComparison.OrdinalIgnoreCase);
    }
    const uint Executable=2,AppId=21,Protocol=0x1000,IncludePackaged=0x10000;
    static string? Association(string app,uint property){
        var scheme=app switch{"Codex"=>"codex","DeepSeek Harness"=>"dsh",_=>null};
        if(scheme==null)return null;
        uint length=4096;
        var path=new StringBuilder((int)length);
        if(AssocQueryStringW(Protocol|IncludePackaged,property,scheme,property==Executable?"open":null,path,ref length)==0 &&
            path.Length>0)return path.ToString();
        return null;
    }
    public static bool Route(Source source,Job row,string[] windows,Action<string> stage,CancellationToken stop){
        bool needWindow=windows.Length==0;
        var link=JumpPolicy.Link(row,needWindow);
        if(link==null||!source.Enabled||source.Name!=row.App)return false;
        try {
            // A desktop client can also ship a CLI with the same executable name.
            // Require a single matching GUI path, or one live path when the window is hidden.
            var handler=Association(source.Name,Executable);
            bool verified=handler!=null&&RunningFiles().TryGetValue(row.App,out var paths)&&
                JumpPolicy.RouteMatches(source,handler,windows,paths);
            if(!verified&&Association(source.Name,AppId) is {Length:>0} appId&&appId.Contains('!')&&
                RunningFiles(appId).TryGetValue(row.App,out var packaged)){
                verified=packaged.Count==1&&JumpPolicy.RouteMatches(source,packaged.Single(),windows,packaged);
                if(verified)stage("包应用标识已核对");
            }
            if(!verified){stage("未确认协议归属");return false;}
            if(stop.IsCancellationRequested)return false;
            using var process=Process.Start(new ProcessStartInfo(link){UseShellExecute=true});
            return true;
        }catch(Exception e){stage("协议不可用 "+SafeReport.Error(e));return false;}
    }
}
