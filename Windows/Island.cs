using System;
using System.Linq;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Input;
using System.Windows.Threading;

namespace TaskIsland;

static class StyleKit {
    public static StackPanel Wave(){
        var wave=new StackPanel{Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,7,0)};
        var colors=new[]{"#32C9FE","#70ACFF","#A79AFF","#C6A1F8","#E6AAEF"};int i=0;
        foreach(int height in new[]{5,11,16,10,5})wave.Children.Add(new Border{Height=height,Width=2.5,CornerRadius=new CornerRadius(2),Margin=new Thickness(0,0,2,0),Background=Color(colors[i++])});
        return wave;
    }
    public static Brush Status(Job row)=>row.Phase switch{"done"=>Mint,"waiting"=>Amber,"failed"=>Color("#FFFF9696"),"running"=>Lilac,_=>Muted};
    public static TextBlock Single(string label,double size=12,Brush? color=null,bool bold=false){
        var t=Text(label,size,color,bold);t.TextWrapping=TextWrapping.NoWrap;t.TextTrimming=TextTrimming.CharacterEllipsis;return t;
    }
    public static SolidColorBrush Color(string hex)=>(SolidColorBrush)new BrushConverter().ConvertFromString(hex)!;
    public static readonly Brush White=Color("#FFF9F9FE"),Muted=Color("#FFB9BBC8"),Amber=Color("#FFFFBE72"),Lilac=Color("#FFC1B9FF"),
                                  Mint=Color("#FF80E3C5"),Base=Color("#FF12131A"),Card=Color("#FF262733");
    public static TextBlock Text(string s,double size=12,Brush? color=null,bool bold=false)=>new() {
        Text=s,FontSize=size,Foreground=color??White,FontWeight=bold?FontWeights.SemiBold:FontWeights.Normal,
        TextWrapping=TextWrapping.Wrap,VerticalAlignment=VerticalAlignment.Center};
    public static Button Action(string text,Action run,bool primary=false) {
        var b=new Button{Content=text,Background=primary?Lilac:Card,Foreground=primary?Base:White,
            Padding=new Thickness(10,6,10,6),Margin=new Thickness(0,0,7,0),BorderThickness=new Thickness(0),
            HorizontalAlignment=HorizontalAlignment.Left,Cursor=Cursors.Hand,FontSize=12};
        var border=new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty,new CornerRadius(7));
        border.SetValue(Border.BackgroundProperty,new TemplateBindingExtension(Control.BackgroundProperty));
        border.SetValue(Border.PaddingProperty,new TemplateBindingExtension(Control.PaddingProperty));
        var content=new FrameworkElementFactory(typeof(ContentPresenter));
        border.AppendChild(content);
        b.Template=new ControlTemplate(typeof(Button)){VisualTree=border};
        b.IsEnabledChanged+=(_,_)=>b.Opacity=b.IsEnabled?1:.4;
        b.MouseEnter+=(_,_)=>b.Opacity=.8;b.MouseLeave+=(_,_)=>b.Opacity=1;
        b.Click+=(_,_)=>run();
        return b;
    }
    public static StackPanel Line(params UIElement[] children) {
        var row=new StackPanel{Orientation=Orientation.Horizontal,Margin=new Thickness(0,6,0,8)};
        foreach(var item in children)row.Children.Add(item);
        return row;
    }
    public static Border Box(UIElement content,Brush bg,double radius=12,double padding=10)=>new(){
        Background=bg,BorderBrush=Color("#24FFFFFF"),BorderThickness=new Thickness(1),CornerRadius=new CornerRadius(radius),
        Padding=new Thickness(padding),Child=content,SnapsToDevicePixels=true};
}

sealed partial class Island:Window {
    public readonly Preferences Prefs;
    public readonly BarkDelivery Phone;
    public Dictionary<string,string> States=new();
    public readonly Dictionary<string,AppProbe> Probes=new(StringComparer.OrdinalIgnoreCase);
    readonly ProfileStore? profile;
    public string StorageStatus=>profile?.Status??"模拟配置";
    public bool Temporary=>profile?.Temporary==true;
    public bool Backup=>profile?.Backup==true;
    readonly Monitor monitor=new();
    readonly Activity activity=new(Monitor.Clock());
    readonly DispatcherTimer timer=new(){Interval=TimeSpan.FromMilliseconds(250)};
    readonly DispatcherTimer leave=new(){Interval=TimeSpan.FromMilliseconds(280)};
    readonly TextBlock caption=StyleKit.Single("暂无任务",12,StyleKit.White,true);
    readonly TextBlock elapsed=StyleKit.Single("",12,StyleKit.Lilac,true);
    readonly TextBlock arrow=StyleKit.Text("⌃",15,StyleKit.Lilac,true);
    readonly Popup popup=new(){AllowsTransparency=true,StaysOpen=true,PopupAnimation=PopupAnimation.None};
    readonly StackPanel list=new();
    readonly ScrollViewer scroll=new(){Width=382,MaxHeight=248,VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
    readonly Border panel;
    readonly DockPanel expandedBody=new();
    readonly DockPanel header=new(){Height=40,Background=Brushes.Transparent,LastChildFill=true};
    readonly TextBlock summary=StyleKit.Single("",12,StyleKit.Muted);
    readonly System.Windows.Forms.NotifyIcon tray=new();
    readonly HashSet<string> folded=new();
    List<Job> input=new();
    List<Job> Jobs=>activity.Visible;
    Options? settings;
    string lastRender="",hint="";
    bool pinned,scanning,dragged,jumping,autoCard,closing;
    double nextScan,hintUntil,ignoreFocusUntil;
    int revision;
    Point down;
    static double Ticks=>Environment.TickCount64/1000d;
    [STAThread] public static int Main(string[] args) {
        // A diagnostic must never wake the previous build or load a real profile.
        if(args is ["--settings-review"])return ReviewSettings();
        if(args is ["--startup-check"]) return CheckStartup();
        if(args is ["--storage-check"]) return StorageTest();
        try{return StartIsland();}
        catch(Exception e){
            MessageBox.Show("任务岛无法启动 · "+SafeReport.Error(e),"任务岛");
            return 1;
        }
    }
    static int StartIsland(){
        using var mutex=new Mutex(true,@"Local\LWQ_TaskIsland_Pilot",out var first);
        if(!first){
            for(int attempt=0;attempt<5;attempt++){
                if(EventWaitHandle.TryOpenExisting(WakeName,out var active)){
                    using(active)active.Set();
                    return 0;
                }
                Thread.Sleep(80);
            }
            MessageBox.Show("另一个版本的任务岛仍在运行。请右键单击旧版的托盘图标或悬浮条，选择「退出任务岛」，再打开构建 56。未替换或终止旧进程。","任务岛 · 版本冲突");
            return 30;
        }
        using var wake=new EventWaitHandle(false,EventResetMode.AutoReset,WakeName);
        var app=new Application{ShutdownMode=ShutdownMode.OnMainWindowClose};
        try {
            var island=new Island();
            var listener=ThreadPool.RegisterWaitForSingleObject(wake,(_,_)=>island.Dispatcher.InvokeAsync(island.Wake),null,Timeout.Infinite,false);
            try{app.Run(island);}finally{listener.Unregister(null);}
            return 0;
        } catch(Exception e){
            MessageBox.Show("任务岛无法启动。请记录错误类型和代码。\n"+e.GetType().Name+$" (0x{e.HResult:X8})","任务岛");
            return 1;
        }
    }
    readonly bool checking;
    public Island(bool selfCheck=false) {
        checking=selfCheck;
        profile=checking?null:new ProfileStore();
        Prefs=profile?.Load()??new Preferences();
        Phone=new(Prefs,new BarkVault());
        Title="任务岛";WindowStyle=WindowStyle.None;AllowsTransparency=true;Topmost=true;
        ShowInTaskbar=false;ShowActivated=false;ResizeMode=ResizeMode.NoResize;Background=Brushes.Transparent;
        FontFamily=new FontFamily("Segoe UI, Microsoft YaHei UI");Width=234;Height=40;
        PlaceIsland();
        var content=new DockPanel{Margin=new Thickness(17,0,16,0)};
        var wave=StyleKit.Wave();DockPanel.SetDock(wave,Dock.Left);DockPanel.SetDock(arrow,Dock.Right);
        DockPanel.SetDock(elapsed,Dock.Right);elapsed.Margin=new Thickness(4,0,6,0);
        content.Children.Add(wave);content.Children.Add(arrow);content.Children.Add(elapsed);content.Children.Add(caption);
        var face=new Grid();
        face.Children.Add(content);
        face.Children.Add(progress);
        AddPulse(face);
        Content=StyleKit.Box(face,StyleKit.Color("#FB0D0D13"),20,0);
        scroll.Content=list;
        var logo=StyleKit.Wave();
        DockPanel.SetDock(logo,Dock.Left);
        DockPanel.SetDock(summary,Dock.Right);
        header.Children.Add(logo);header.Children.Add(summary);
        header.Children.Add(StyleKit.Single("当前任务",15,StyleKit.White,true));
        expandedBody.Children.Add(header);expandedBody.Children.Add(scroll);
        panel=StyleKit.Box(expandedBody,Glass(),24,12);
        popup.PlacementTarget=this;popup.Child=panel;popup.Placement=PlacementMode.Top;
        panel.MouseEnter+=(_,_)=>leave.Stop();panel.MouseLeave+=(_,_)=>leave.Start();
        MouseEnter+=(_,_)=>{leave.Stop();if(!autoCard)ShowList();};MouseLeave+=(_,_)=>leave.Start();
        void AttachDrag(FrameworkElement grip){
        grip.MouseLeftButtonDown+=(_,e)=>{dragged=false;down=e.GetPosition(grip);grip.CaptureMouse();};
        grip.MouseMove+=(_,e)=>{
            if(!grip.IsMouseCaptured||e.LeftButton!=MouseButtonState.Pressed||(e.GetPosition(grip)-down).Length<5)return;
            dragged=true;grip.ReleaseMouseCapture();HideList();
            try{if(Mouse.LeftButton==MouseButtonState.Pressed)DragMove();}catch(InvalidOperationException){return;}
            Prefs.Left=Left;Prefs.Top=Top;Save();
        };
        grip.MouseLeftButtonUp+=(_,_)=>{
            grip.ReleaseMouseCapture();if(dragged)return;
            if(pinned)HideList(true);else{activity.Queue.Dismiss();pinned=true;ShowList();}
        };
        }
        AttachDrag(this);AttachDrag(header);
        leave.Tick+=(_,_)=>{leave.Stop();if(!autoCard&&!pinned&&!IsMouseOver&&!panel.IsMouseOver)HideList(true);};
        var menu=new ContextMenu();
        void Option(string name,Action action){var button=new MenuItem{Header=name};button.Click+=(_,_)=>action();menu.Items.Add(button);}
        Option("用量中心…",OpenUsage);Option("设置…",()=>Configure());Option("主屏顶部居中",()=>DockPrimary(false));Option("主屏右下角",()=>DockPrimary(true));Option("隐藏悬浮条",()=>SetVisible(false));menu.Items.Add(new Separator());Option("退出任务岛",Close);
        ContextMenu=menu;panel.ContextMenu=menu;
        if(checking)return;
        InstallTray();
        timer.Tick+=(_,_)=>Tick();
        bool initialized=false;
        Loaded+=(_,_)=>{
            if(initialized)return;
            initialized=true;
            if(!Prefs.ShowIsland&&tray.Visible)Hide();
            else Prefs.ShowIsland=true;
            if(Prefs.SetupPending&&Prefs.Apps.Count==0&&Prefs.Workspace==""){
                if(!QuickSetup())Configure();
            }else if(Prefs.Apps.Count==0&&Prefs.LocalTasks.Count==0)Configure();
            timer.Start();Tick();
        };
        Closed+=(_,_)=>{closing=true;StopBoard();settings?.Close();jumpSource?.Cancel();timer.Stop();leave.Stop();HideList();DisposeTray();};
    }
    Brush Glass()=>StyleKit.Color($"#{(int)(255*(1-Prefs.Transparency/100d)):X2}0B0B11");
    public void Paint(){panel.Background=Glass();lastRender="";Render();}
    void DockPrimary(bool bottom){
        if(closing||checking)return;
        HideList();
        var a=SystemParameters.WorkArea;
        (Prefs.Left,Prefs.Top)=IslandPlacement.Dock(a.Left,a.Top,a.Width,a.Height,Width,Height,bottom);
        SetVisible(true);
    }
    void PlaceIsland(){
        var area=SystemParameters.WorkArea;
        (Left,Top)=IslandPlacement.InWorkArea(area.Left,area.Top,area.Width,area.Height,Width,Height,Prefs.Left,Prefs.Top);
    }
    void Reveal(){
        Prefs.ShowIsland=true;
        WindowState=WindowState.Normal;
        PlaceIsland();
        if(!IsVisible)Show();
        // Raise only our own non-activating tool window without stealing keyboard focus.
        Topmost=false;Topmost=true;
    }
    public void FindIsland(){
        if(closing||checking)return;
        HideList();
        Prefs.Left=Prefs.Top=null;
        Reveal();Hint("任务岛在这里");Save();settings?.RefreshStatus();
    }
    public void SetVisible(bool show){
        if(closing)return;
        if(show)Reveal();else{Prefs.ShowIsland=false;HideList();Hide();}
        Save();settings?.RefreshStatus();
    }
    bool inSetup;
    public bool QuickSetup(){
        if(checking||closing||inSetup||Prefs.Apps.Count!=0||Prefs.Workspace!="")return false;
        inSetup=true;
        try{
            var dialog=new Welcome(this);
            if(dialog.ShowDialog()!=true){
                if(Prefs.SetupPending){Prefs.SetupPending=false;Save();}
                return false;
            }
            Change();
            foreach(var source in Prefs.Apps)Check(source);
            Demo();
            return true;
        }finally{inSetup=false;}
    }
    public void Configure(int page=-1){
        if(page<0)page=SettingsModel.Home(Prefs);
        HideList();
        if(settings==null){settings=new Options(this,page);settings.Closed+=(_,_)=>settings=null;settings.Show();}
        else settings.Go(page);
        if(settings.WindowState==WindowState.Minimized)settings.WindowState=WindowState.Normal;
        settings.Activate();
    }
    public void Save(){
        if(profile==null)return;
        profile.Save(Prefs);
        storageAt=Ticks;
        settings?.RefreshStorage();
    }
    public void Change(){
        jumpSource?.Cancel();
        revision++;
        changedAt=Monitor.Clock();
        foreach(var key in Probes.Keys.Where(k=>!Prefs.Apps.Any(a=>a.Enabled&&a.Path==k)).ToArray())Probes.Remove(key);
        foreach(var key in traces.Keys.Where(k=>!Prefs.Apps.Any(a=>a.Enabled&&a.Name==k)).ToArray())traces.Remove(key);
        catalog.Clear();
        JumpStatus="未收到点击";
        input.Clear();States.Clear();
        if(!scanning&&!Prefs.Apps.Any(a=>a.Enabled))_=Poll();
        Save();lastRender="";nextScan=0;RefreshJobs();Tick();
    }
    public void Check(Source item) {
        if(!item.Enabled)return;
        traces[item.Name]=new(Monitor.Clock());
        Probes[item.Path]=new AppProbe(Monitor.Clock());nextScan=0;Tick();
    }
    public void LocalChanged(){
        Save();RefreshJobs();settings?.RenderTasks();Tick();
    }
    public void Demo(){
        if(closing||checking)return;
        HideList();hintUntil=0;
        Prefs.Demo(Monitor.Clock());
        Reveal();LocalChanged();settings?.RefreshStatus();
    }
    void Tick(){
        if(closing)return;
        UsageTick();
        var now=Monitor.Clock();
        if(Prefs.LocalTasks.Any(t=>t.App=="体验"&&t.Phase=="running")) {
            var completed=Prefs.AdvanceDemo(now);
            RefreshJobs();
            if(completed){Save();settings?.RenderTasks();}
        }
        if(!scanning && Ticks>=nextScan && Prefs.Apps.Any(a=>a.Enabled)){
            nextScan=Ticks+(Probes.Values.Any(p=>p.Sampling(now))?.5:1.2);
            _=Poll();
        }
        Advance();Render();
        settings?.RefreshLive();
    }
    async Task Poll(){
        if(scanning)return;
        scanning=true;
        try {
            var gen=revision;var apps=Prefs.Apps.ToArray();var folder=Prefs.Workspace;
            var at=changedAt;
            var sample=await Task.Run(()=>monitor.Read(apps,folder,at));
            if(gen!=revision||closing)return;
            States=sample.State;input=sample.Jobs;ConsumeReports(sample);
            foreach(var a in apps.Where(a=>a.Enabled))
                if(Probes.TryGetValue(a.Path,out var probe))probe.Observe(input,a.Name,Monitor.Clock());
            RefreshJobs(jumping||Ticks<ignoreFocusUntil?null:sample.Selected);
            settings?.RefreshStatus();Advance();Render();
        } catch(Exception){Hint("来源暂不可读");}
        finally {scanning=false;}
    }
    void RefreshJobs(Job? selected=null){
        var notices=activity.Update(Prefs,input.Concat(Prefs.LocalTasks),Monitor.Clock(),selected,TrackNotice);
        if(activity.Dirty)Save();
        foreach(var row in notices){if(Phone.Enabled)_=Notify(row);ExtraNotify(row);}
    }
    async Task Notify(Job row){
        await Phone.NotifyAsync(row);
        if(closing)return;
        if(!Phone.Enabled)Save();
        settings?.RefreshStatus();
    }
    void Advance(){
        var prev=activity.Queue.Current?.EventKey;
        var fresh=activity.Queue.Advance(Jobs,Ticks);
        var current=activity.Queue.Current;
        if(autoCard && prev!=current?.EventKey)HideList(current==null);
        if(current==null){lastBanner="";return;}
        if(fresh&&Prefs.Sound && current.Phase is "done" or "waiting")Chime.Play(current.Phase=="waiting");
        if(lastBanner==current.EventKey)return;
        if(!SettingsModel.Expand(Prefs,current.Phase)){
            lastBanner=current.EventKey;TrackNotice(current,"已关闭完成卡片");return;
        }
        if(!Prefs.ShowIsland||!IsVisible){TrackNotice(current,"悬浮条隐藏");return;}
        if(pinned||popup.IsOpen||IsMouseOver||IsMouseCaptured||ContextMenu?.IsOpen==true){
            TrackNotice(current,"列表展开或鼠标悬停 · 仅更新状态");return;
        }
        ShowCard(current);lastBanner=current.EventKey;TrackNotice(current,"已弹出 "+SafeReport.Phase(current.Phase));
    }
    void Hint(string message){hint=message;hintUntil=Ticks+3;Render();}
    public void Dismiss(Job row){
        if(!Jobs.Any(j=>j.EventKey==row.EventKey))return;
        Prefs.MarkViewed(row,Monitor.Clock());Save();RefreshJobs();Advance();Render();
    }
    CancellationTokenSource? jumpSource;
    internal async void Open(Job row){
        if(jumping||closing||checking)return;
        var resolved=Searchable.FirstOrDefault(j=>j.EventKey==row.EventKey&&j.App==row.App&&j.Project==row.Project);
        if(resolved==null){Hint("任务已变化");return;}
        row=resolved;
        HideList();
        if(row.Local) {
            if(row.Result)Dismiss(row);
            else Configure(1);
            return;
        }
        var source=Prefs.Apps.FirstOrDefault(a=>a.Enabled&&a.Name==row.App);
        if(source==null){Hint("请打开原软件");return;}
        bool allowTitle=row.Project!=null&&Searchable.Count(j=>j.App==row.App&&j.DisplayName==row.DisplayName)==1;
        JumpStatus=row.App+" · 收到点击";
        var log=Trace(row.App);
        log.Set("跳转","收到点击",Monitor.Clock(),true);
        settings?.RefreshStatus();
        using var stop=new CancellationTokenSource(TimeSpan.FromSeconds(8));
        jumpSource=stop;
        jumping=true;int gen=revision;
        try {
            var stages=new List<string>{"收到点击"};
            var result=await Task.Run(()=>Jump.Open(source,row,allowTitle,stages.Add,stop.Token)).WaitAsync(stop.Token);
            if(gen!=revision||closing)return;
            stages.Add(JumpPolicy.ResultLabel(result));
            JumpStatus=row.App+" · "+string.Join(" → ",stages);
            log.Set("跳转",JumpPolicy.ResultLabel(result),Monitor.Clock());
            settings?.RefreshStatus();
            if(result==JumpResult.Exact){
                // Never consume a result or a new prompt that arrived during navigation.
                var same=Jobs.FirstOrDefault(x=>JumpPolicy.Acknowledges(row,x,result));
                if(same!=null)Dismiss(same);
            }
            else {
                caption.ToolTip=JumpStatus;
                Hint(result switch{
                    JumpResult.NoWindow=>"未找到窗口",JumpResult.WindowOnly=>"请展开会话列表",JumpResult.Ambiguous=>"匹配不唯一",
                    JumpResult.LinkSent=>"已请求打开",JumpResult.ForegroundDenied=>"未能置前",_=>"未确认原对话"});
            }
        } catch(OperationCanceledException){
            if(gen==revision&&!closing){
                JumpStatus=row.App+" · "+JumpPolicy.ResultLabel(JumpResult.TimedOut);
                log.Set("跳转","超时",Monitor.Clock());
                Hint("定位超时");settings?.RefreshStatus();
            }
        } finally {jumpSource=null;jumping=false;ignoreFocusUntil=Ticks+2;}
    }
}
