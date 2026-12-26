using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;
using Forms=System.Windows.Forms;

namespace TaskIsland;

sealed partial class Island {
    [DllImport("user32.dll",CharSet=CharSet.Unicode)]
    static extern uint RegisterWindowMessage(string name);
    [DllImport("advapi32.dll",SetLastError=true)]
    static extern bool IsTokenRestricted(IntPtr token);

    const string Build="2.8.0.56";
    static readonly string WakeName=@"Local\LWQ_TaskIsland_Show_b"+Build.Split('.')[^1];
    readonly Dictionary<string,SignalHistory> traces=new();
    readonly List<Job> catalog=new();
    internal IEnumerable<Job> Searchable=>Prefs.LocalTasks.Concat(input).Concat(catalog)
        .Where(j=>Lookup.Authorized(j,Prefs.Apps,Prefs.Workspace)).DistinctBy(j=>j.RunKey);
    double changedAt;
    internal string JumpStatus {get;private set;}="未收到点击";
    string trayStatus="未注册";
    uint taskbarCreated;
    Forms.ContextMenuStrip? trayMenu;
    HwndSource? trayWindow;
    internal string ProbeStatus=>profile?.ProbeStatus??"模拟模式";
    internal string TrayStatus=>trayStatus;
    string lastBanner="";
    internal IEnumerable<Job> LiveAI=>Jobs.Where(j=>!j.Local);
    internal bool SourceUnavailable=>States.Values.Any(s=>s.Contains("不可用")||s.Contains("不可读")||s.Contains("失败")||s.Contains("未找到")||s.Contains("不匹配"));
    double storageAt;
    string smokeResult="未运行";
    internal void RunSmokeCheck(){
        var detail=SmokeCheck(out int code,checkHandle:false);
        smokeResult=$"+{Math.Max(0,Ticks-startedAt):0}s · 返回 {code}";
        MessageBox.Show(detail,"任务岛 · 本机自检");
    }
    internal void ProbeStorage(){
        if(profile==null)return;
        profile.CheckStorage(all:true);
        storageAt=Ticks;
        settings?.RefreshStorage();
    }
    internal void RetrySave(){
        if(profile==null)return;
        Save();
        settings?.RefreshStatus();
    }
    static string IdentityReport(){
        string identity="令牌查询不可用";
        try{
            using var token=WindowsIdentity.GetCurrent();
            bool admin=new WindowsPrincipal(token).IsInRole(WindowsBuiltInRole.Administrator);
            identity=$"管理员 {admin} · 受限令牌 {IsTokenRestricted(token.Token)}";
        }catch(Exception e){identity=SafeReport.Error(e);}
        return identity+" · 用户目录与环境一致 "+ProfileStore.SameRoot(Environment.SpecialFolder.UserProfile,"USERPROFILE")+
                " · 本地应用数据与环境一致 "+ProfileStore.SameRoot(Environment.SpecialFolder.LocalApplicationData,"LOCALAPPDATA");
    }
    static int StorageTest(){
        var profile=new ProfileStore();
        var result=profile.CheckStorage(all:true);
        try{
            if(Console.IsOutputRedirected){
                Console.OutputEncoding=new System.Text.UTF8Encoding(false);
                Console.WriteLine($"{Build} {IdentityReport()} · {profile.ProbeStatus} · {result}");
            }
        }catch(Exception){ /* Returning the probe code does not depend on a console. */ }
        return result;
    }
    internal string Report(){
        var lines=new List<string>{
            $"任务岛 Windows {Build} · Windows {Environment.OSVersion.Version} · {RuntimeInformation.ProcessArchitecture}",
            IdentityReport(),
            "本机自检（模拟） "+smokeResult,
            "托盘 "+trayStatus+" · 悬浮条 "+IsVisible,
            "配置 "+profile?.Locations+" · "+StorageStatus,
            $"存储 +{Math.Max(0,storageAt-startedAt):0}s · 方式 CreateNew / Flush / Move 或 Replace · {profile?.LastSave} · {ProbeStatus}",
            "跳转 "+JumpStatus};
        foreach(string name in Supported.Names){
            var src=Prefs.Apps.FirstOrDefault(a=>a.Name==name);
            lines.Add(name+" · "+(src==null?"未选择":!src.Enabled?"暂停":(src.IncludeChildren?"包含子目录":"仅本目录")));
            if(src?.Enabled==true && traces.TryGetValue(name,out var log))lines.Add(log.Describe());
        }
        return string.Join(Environment.NewLine,lines);
    }
    readonly double startedAt=Ticks;
    SignalHistory Trace(string name){
        if(!traces.TryGetValue(name,out var trace))traces[name]=trace=new(Monitor.Clock());
        return trace;
    }
    internal string TraceText(string name)=>traces.TryGetValue(name,out var log)?log.Describe():"等待首次采样";
    internal bool Detected(string name)=>input.Any(x=>x.App==name);
    void TrackNotice(Job row,string note){
        if(!row.Local&&Supported.Names.Contains(row.App))Trace(row.App).Notice(row,note,Monitor.Clock());
    }
    void ConsumeReports(Monitor.Result result){
        catalog.Clear();
        double now=Monitor.Clock();
        foreach(var (app,r) in result.Reports) {
            catalog.AddRange(r.Matched);
            var log=Trace(app);
            log.Set("客户端",r.Windows>0?$"窗口 {r.Windows} · {r.Version}":"未见窗口",now);
            log.Set("来源",r.Access,now);
            log.Observe(r.Matched,r.Live,r.Stats,now);
        }
    }
    void InstallTray(){
        try{
            tray.Text="任务岛 · 单击显示，右键菜单";
            try{tray.Icon=System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!)??System.Drawing.SystemIcons.Application;}
            catch(Exception){tray.Icon=System.Drawing.SystemIcons.Application;}
            trayMenu=new Forms.ContextMenuStrip();
            void Add(string title,Action action)=>trayMenu.Items.Add(title,null,(_,_)=>Dispatcher.InvokeAsync(action));
            Add("找回悬浮条",FindIsland);Add("主屏顶部居中",()=>DockPrimary(false));Add("主屏右下角",()=>DockPrimary(true));Add("用量中心…",OpenUsage);Add("设置…",()=>Configure());Add("退出任务岛",Close);
            tray.ContextMenuStrip=trayMenu;
            tray.MouseClick+=(_,e)=>{if(e.Button==Forms.MouseButtons.Left)Dispatcher.InvokeAsync(()=>SetVisible(true));};
            RefreshTray();
            taskbarCreated=RegisterWindowMessage("TaskbarCreated");
            SourceInitialized+=(_,_)=>{
                trayWindow=HwndSource.FromHwnd(new WindowInteropHelper(this).Handle);
                trayWindow?.AddHook(TrayMessage);
            };
        }catch(Exception e){trayStatus="初始化失败 "+SafeReport.Error(e);}
    }
    void RefreshTray(){
        if(closing||checking)return;
        try{tray.Visible=false;tray.Visible=true;trayStatus="已请求显示（含隐藏区域）";}
        catch(Exception e){trayStatus="注册失败 "+SafeReport.Error(e);}
    }
    IntPtr TrayMessage(IntPtr hwnd,int msg,IntPtr w,IntPtr l,ref bool handled){
        if(taskbarCreated!=0&&msg==taskbarCreated)Dispatcher.InvokeAsync(RefreshTray,DispatcherPriority.Background);
        return IntPtr.Zero;
    }
    void DisposeTray(){
        trayWindow?.RemoveHook(TrayMessage);
        tray.Visible=false;
        tray.Icon?.Dispose();
        tray.Dispose();trayMenu?.Dispose();
    }
    internal void Wake(){
        if(closing)return;
        FindIsland();
        if(settings==null)Configure();
        else{
            if(settings.WindowState==WindowState.Minimized)settings.WindowState=WindowState.Normal;
            settings.Activate();
        }
    }
}
