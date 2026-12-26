using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using static TaskIsland.Skin;
namespace TaskIsland;

sealed partial class Options {
    public int PageIndex=>index;
    readonly Dictionary<string,ClientApps.State> discovery=new();
    readonly Dictionary<string,TextBlock> badges=new();
    bool discovering,disposed;
    string appKeyword="",keyword="",recentText="";
    string? appFilter,projectFilter;
    TextBox? taskSearch;
    TextBlock? jumpInfo;
    ComboBox? projectChoice;
    StackPanel? matches;
    bool includeRecent,updatingFilters;
    string[] projectKeys=Array.Empty<string>();
    string resultStamp="";
    readonly Dictionary<string,TextBlock> taskLabels=new();
    readonly Dictionary<string,TextBlock> searchLabels=new();
    TextBox? softwareSearch,folderSearch;
    CancellationTokenSource? searchSource;
    static TextBox Field(string value,string help) {
        var box=new TextBox{Text=value,ToolTip=help,MaxLength=1024};
        Placeholder(box);
        System.Windows.Automation.AutomationProperties.SetName(box,help);
        return box;
    }
    static DockPanel WithAction(FrameworkElement field,params Button[] right){
        var line=new DockPanel{Margin=new Thickness(0,3,0,5)};
        foreach(var b in right.Reverse()){
            DockPanel.SetDock(b,Dock.Right);b.Margin=new Thickness(6,0,0,0);line.Children.Add(b);
        }
        line.Children.Add(field);return line;
    }
    void StopSearch(){searchSource?.Cancel();searchSource?.Dispose();searchSource=null;}
    void BindFolder(string path,TextBlock info){
        path=Projects.Input(path);
        if(!Supported.DirectoryOK(path)){info.Text="请选择存在的本机项目文件夹，避开磁盘根目录、用户主目录和链接。";return;}
        if(Projects.Matches(path,Config.Workspace,false)){info.Text="已经在这个项目中";return;}
        string active=string.Join("、",Config.Apps.Where(a=>a.Enabled).Select(a=>a.Name));
        if(active!=""&&MessageBox.Show(this,"切换后将暂停 "+active+"，需要为新项目重新勾选。继续切换？","切换项目",MessageBoxButton.OKCancel,
            MessageBoxImage.Question,MessageBoxResult.Cancel)!=MessageBoxResult.OK)return;
        try{Config.ChangeWorkspace(path);Config.SetupPending=false;}catch(ArgumentException){info.Text="项目已不可用";return;}
        StopSearch();projectFilter=null;appKeyword="";host.Change();index=-1;
        openSource=null;
        Go(0);
    }
    void ProjectPicker(StackPanel parent){
        var body=new StackPanel{Visibility=Visibility.Collapsed};
        var hint=Note("粘贴完整路径后点「选用」，或输入文件夹名，在最近项目中筛选。");
        var field=folderSearch=Field(recentText,"项目路径或文件夹名");
        var results=new StackPanel();
        var status=Note("");
        void Results(IEnumerable<string> paths){
            results.Children.Clear();
            foreach(string path in paths){
                var button=Action("",()=>BindFolder(path,status));
                button.HorizontalAlignment=HorizontalAlignment.Stretch;
                button.Content=Single(path,11,White);button.ToolTip=path;
                button.Margin=new Thickness(0,2,0,1);results.Children.Add(button);
            }
        }
        void Recent(){
            StopSearch();
            var items=Config.RecentProjects.Where(x=>x.Contains(recentText,StringComparison.OrdinalIgnoreCase)).ToList();
            status.Text=items.Count==0?"没有匹配的最近项目":"最近项目";Results(items);
        }
        field.TextChanged+=(_,_)=>{recentText=field.Text;Recent();};
        field.KeyDown+=(_,e)=>{if(e.Key==Key.Enter){e.Handled=true;BindFolder(field.Text,status);}};
        var search=Action("选范围查找",async()=>{
            var dialog=new Microsoft.Win32.OpenFolderDialog{Title="只查找此文件夹内的项目，不会切换当前项目"};
            if(dialog.ShowDialog(this)!=true)return;
            StopSearch();searchSource=new();
            var token=searchSource.Token;
            var query=field.Text;var root=dialog.FolderName;
            status.Text="正在查找…";results.Children.Clear();
            try{
                var r=await Task.Run(()=>Projects.Search(root,query,token),token);
                if(token.IsCancellationRequested||disposed||index!=0)return;
                Results(r.Items);
                status.Text=(r.Items.Count==0?"未找到文件夹":"找到 "+r.Items.Count+" 项 · 点击选用")+
                    (r.Limited?" · 已达上限，请缩小范围":"")+(r.Denied?" · 范围受限或目录不可用":"");
            }catch(OperationCanceledException){}catch(Exception){if(!token.IsCancellationRequested)status.Text="目录不可用";}
        });
        body.Children.Add(hint);
        body.Children.Add(WithAction(field,Action("选用",()=>BindFolder(field.Text,status),true),search));
        body.Children.Add(WithAction(status,Action("取消",()=>{StopSearch();body.Visibility=Visibility.Collapsed;})));
        body.Children.Add(new ScrollViewer{Content=results,MaxHeight=135,VerticalScrollBarVisibility=ScrollBarVisibility.Auto});
        bool empty=Config.Workspace=="";
        var choose=Action(empty?"选择目录…":"更改项目",()=>{
            var dialog=new Microsoft.Win32.OpenFolderDialog{Title="选择 AI 实际使用的项目文件夹"};
            if(dialog.ShowDialog(this)==true){body.Visibility=Visibility.Visible;BindFolder(dialog.FolderName,status);}
        },empty&&Config.Apps.Count!=0);
        var current=Single(empty?"尚未选择项目":Projects.Short(Config.Workspace),14,White,true);
        current.ToolTip=empty?"选择 AI 实际使用的项目文件夹":Config.Workspace;
        var find=Flat("搜索项目",()=>{
            if(body.Visibility==Visibility.Visible){body.Visibility=Visibility.Collapsed;StopSearch();return;}
            body.Visibility=Visibility.Visible;Recent();field.Focus();
        });
        FrameworkElement leading=current;
        if(empty&&Config.Apps.Count==0){
            leading=Action("自动配置与试跑",()=>{if(host.QuickSetup())Close();},true);
        }
        var header=Split(leading,choose,find);header.Margin=new(0,0,0,6);
        parent.Children.Add(header);
        summary!.Text=empty?"先选择项目，再打开要跟进的软件。":"只跟进当前项目。切换项目会暂停来源。";
        parent.Children.Add(body);
    }
    async void Discover(){
        if(discovering||host.IsChecking||disposed)return;
        discovering=true;
        try{
            var result=await Task.Run(ClientApps.Discover);
            if(disposed)return;
            discovery.Clear();foreach(var pair in result)discovery.Add(pair.Key,pair.Value);
        }catch(Exception){discovery.Clear();}
        finally{discovering=false;if(!disposed&&index==0)RefreshBadges();}
    }
    void RefreshBadges(){
        foreach(var (name,label) in badges){
            var source=Config.Apps.FirstOrDefault(s=>s.Name==name);
            discovery.TryGetValue(name,out var d);
            string status=d?.Running==true?"运行中":d?.Installed==true?"已安装":
                source!=null&&Path.IsPathFullyQualified(source.Path)?"已手动指定":discovering?"查找中…":"未发现安装 · 可手动定位";
            label.Text=name=="Muse"?"仅识别窗口，可能包含其他项目":status+
                (source?.Enabled==true?(host.Detected(name)?" · 已检测到任务":" · 正在跟进"):source!=null?" · 已暂停":"");
            if(source?.Enabled==true&&host.States.TryGetValue(source.Path,out var state)
               &&new[]{"不可用","不可读","失败","未找到","不匹配"}.Any(state.Contains)){
                label.Text=state;label.Foreground=Amber;
            }else label.Foreground=Muted;
            label.ToolTip=label.Text;
        }
    }
    void AppSearch(StackPanel parent){
        var search=softwareSearch=Field(appKeyword,"搜索 AI 软件");
        search.TextChanged+=(_,_)=>{appKeyword=search.Text;RenderSources();};
        sourceSearchPanel=WithAction(search,Action("刷新",()=>{Discover();RefreshBadges();}),Flat("收起",()=>ToggleSourceSearch()));
        ShowElement(sourceSearchPanel,appKeyword!="");
        parent.Children.Add(sourceSearchPanel);
        Discover();
    }
    long lastSecond=-1;
    public void RefreshLive(){
        long second=Environment.TickCount64/1000;
        if(second==lastSecond)return;
        lastSecond=second;
        if(index is 0 or 2){RefreshStatus();return;}
        RefreshSidebar();
        if(index!=1)return;
        RefreshProgress();
        RenderResults();
    }
    // Keep focus, the manual-task input and scroll position while progress advances.
    void RefreshProgress(){
        foreach(var row in Config.LocalTasks)
            if(taskLabels.TryGetValue(row.Id,out var label))label.Text=LocalStatus(row);
    }
    internal void CheckProgress(double now){
        if(!host.IsChecking)throw new InvalidOperationException();
        Config.Demo(now);
        Go(1);RenderTasks();
        var id=Config.LocalTasks.Single().Id;
        var original=taskLabels[id];
        foreach(var (seconds,expected) in new[]{(5,"16%"),(15,"50%"),(25,"83%")}){
            Config.AdvanceDemo(now+seconds);RefreshProgress();
            if(taskLabels[id]!=original||!original.Text.StartsWith(expected,StringComparison.Ordinal))
                throw new InvalidDataException();
        }
        Go(3);Go(1);
        if(!taskLabels[id].Text.StartsWith("83%",StringComparison.Ordinal))throw new InvalidDataException();
        Config.AdvanceDemo(now+30);RefreshProgress();
        if(!taskLabels[id].Text.StartsWith("已完成",StringComparison.Ordinal))throw new InvalidDataException();
        Config.LocalTasks.Clear();
    }
    internal void CheckSearch(){
        if(!host.IsChecking)throw new InvalidOperationException();
        Go(0);
        var original=Config.Workspace;
        folderSearch!.Text="示例项目";
        softwareSearch!.Text="反重力";
        if(badges.Count!=1||!badges.ContainsKey("Antigravity")||Config.Workspace!=original||Config.Apps.Count!=0)
            throw new InvalidDataException();
        Config.Manual("示例任务",Monitor.Clock());
        Go(1);
        taskSearch!.Text="示例";
        if(searchLabels.Count!=1)throw new InvalidDataException();
        taskSearch.Text="无此任务";
        if(searchLabels.Count!=0)throw new InvalidDataException();
        Config.LocalTasks.Clear();
    }
    static string LocalStatus(Job job)=>job.Label+"   ·   开始 "+job.StartedAt+"   ·   用时 "+job.Clock(Monitor.Clock());
}
