using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Collections.Generic;

namespace TaskIsland;

internal static class Projects {
    // Resolve local file URIs including file:///E%3a/... . Never dereference UNC or device paths.
    internal static string? Normalize(string? value) {
        if(string.IsNullOrWhiteSpace(value)||value.Contains('\0'))return null;
        try {
            string path=value;
            if(path.StartsWith("file:",StringComparison.OrdinalIgnoreCase)) {
                if(!Uri.TryCreate(path,UriKind.Absolute,out var u)||!u.IsFile||u.Host.Length>0||u.Query!=""||u.Fragment!="")return null;
                path=Uri.UnescapeDataString(u.AbsolutePath);
                if(path.Length>3&&path[0]=='/'&&path[2]==':')path=path[1..];
            }
            path=path.Replace('\\','/');
            if(path.StartsWith("//?/",StringComparison.Ordinal)){
                path=path[4..];
                if(path.Length<3||!char.IsAsciiLetter(path[0])||path[1]!=':'||path[2]!='/')return null;
            }
            bool drive=path.Length>=3&&char.IsAsciiLetter(path[0])&&path[1]==':'&&path[2]=='/';
            if(path.StartsWith("//") || (!drive&&(OperatingSystem.IsWindows()||!path.StartsWith('/'))) ||
               path[(drive?2:0)..].Contains(':')||path.Contains('\0')||
               path.Split('/').Any(c=>c==".."||c=="."||(drive&&(c.EndsWith(' ')||c.EndsWith('.')))))return null;
            path=path.TrimEnd('/');
            if(path.Length<=(drive?2:0))return null;
            return path.Replace('/',Path.DirectorySeparatorChar);
        } catch(ArgumentException){return null;}
    }
    internal static bool Matches(string? path,string folder,bool descendants) {
        var key=Normalize(path);var root=Normalize(folder);
        if(key==null||root==null)return false;
        if(key.Equals(root,StringComparison.OrdinalIgnoreCase))return true;
        if(!descendants||!key.StartsWith(root+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase))return false;
        return !key[(root.Length+1)..].Split(Path.DirectorySeparatorChar).Any(x=>x.Length==0||x.StartsWith('.'));
    }
    internal static string Short(string? path)=>path==null?"":Path.GetFileName(Path.TrimEndingDirectorySeparator(path));
    internal static string Input(string value)=>value.Trim().Trim('"');
    internal record Results(List<string> Items,bool Limited,bool Denied);
    internal static Results Search(string root,string query,CancellationToken cancel) {
        cancel.ThrowIfCancellationRequested();
        if(!Supported.DirectoryOK(root))return new(new(),false,true);
        var found=new List<string>();bool denied=false;
        var pending=new Queue<string>();pending.Enqueue(Path.GetFullPath(root));
        int total=0;
        while(pending.TryDequeue(out var dir)) {
            cancel.ThrowIfCancellationRequested();
            try {
                if(File.GetAttributes(dir).HasFlag(FileAttributes.ReparsePoint))continue;
                if(Short(dir).Contains(query.Trim(),StringComparison.OrdinalIgnoreCase))found.Add(dir);
                if(found.Count>=60)return new(found,true,denied);
                foreach(var sub in new DirectoryInfo(dir).EnumerateDirectories()) {
                    cancel.ThrowIfCancellationRequested();
                    if(++total>5000)return new(found,true,denied);
                    if(!sub.Name.StartsWith('.') && (sub.Attributes & (FileAttributes.Hidden|FileAttributes.System|FileAttributes.ReparsePoint))==0)
                        pending.Enqueue(sub.FullName);
                }
            }catch(Exception e) when(e is UnauthorizedAccessException or IOException or System.Security.SecurityException){denied=true;}
        }
        return new(found,false,denied);
    }
}

internal static class Lookup {
    static string Key(string text)=>string.Concat(text.Where(char.IsLetterOrDigit)).ToLowerInvariant();
    public static bool Software(string name,string query) {
        string q=Key(query);
        string aliases=name switch {
            "Antigravity"=>"反重力 谷歌反重力 Google Antigravity",
            "DeepSeek Harness"=>"深度求索 深度探索 深求 DSH DeepSeek",
            "Codex"=>"OpenAI Codex 编程助手", _=>""
        };
        return Key(name).Contains(q)||Key(aliases).Contains(q);
    }
    public static IEnumerable<Job> Tasks(IEnumerable<Job> rows,string query,string? app,string? folder) {
        string[] terms=query.Split(' ',StringSplitOptions.RemoveEmptyEntries|StringSplitOptions.TrimEntries);
        return rows.Where(j=>(app==null||app==j.App) && (folder==null||string.Equals(folder,j.Project??"",StringComparison.OrdinalIgnoreCase)) &&
            terms.All(t=>j.DisplayName.Contains(t,StringComparison.OrdinalIgnoreCase)||Software(j.App,t) && Key(t)!=""||
                Projects.Short(j.Project).Contains(t,StringComparison.OrdinalIgnoreCase)||
                j.Label.Contains(t,StringComparison.OrdinalIgnoreCase)))
            .DistinctBy(j=>j.RunKey).OrderByDescending(j=>j.Start);
    }
    internal static bool Authorized(Job job,IEnumerable<Source> enabled,string workspace) =>
        job.Local||enabled.Any(a=>a.Enabled&&a.Name==job.App&&
            (job.Window!=0 && (a.Controls||a.Fallback) ||
             !a.Controls&&Projects.Matches(job.Project,a.WorkFolder??workspace,a.IncludeChildren)));
}
