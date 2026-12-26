using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Collections.Generic;
using static TaskIsland.StyleKit;

namespace TaskIsland;

sealed partial class Options:Window {
    readonly Island host;
    readonly StackPanel page=new(),sources=new(),tasks=new(),nav=new();
    readonly ScrollViewer scroll=new(){VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
    readonly TextBlock workspace=Text("",12,Muted),receipt=Text("",12,Muted);
    readonly Dictionary<string,TextBlock> statuses=new();
    readonly Dictionary<string,Button> buttons=new();
    readonly CheckBox automatic=new(){Content="自动提醒",Foreground=White,VerticalAlignment=VerticalAlignment.Center};
    readonly PasswordBox input=new(){MaxLength=4096,Padding=new Thickness(8,6,8,6),Background=Base,Foreground=White,BorderBrush=Muted};
    CheckBox? visible;
    readonly TextBlock storageBadge=Note("");
    TextBlock? storageDetail;
    int index=-1;
    Preferences Config=>host.Prefs;
    BarkDelivery Phone=>host.Phone;
    static TextBlock Note(string s){var t=Text(s,12,Muted);t.Margin=new Thickness(0,5,0,8);t.LineHeight=19;return t;}
    static TextBlock Heading(string s){var t=Text(s,14,White,true);t.Margin=new Thickness(0,1,0,7);return t;}
    static StackPanel Section(StackPanel parent,string label) {
        var body=new StackPanel();
        if(label!="")body.Children.Add(Heading(label));
        var border=Box(body,Color("#FF1C1D25"),13,14);border.Margin=new Thickness(0,0,0,10);
        parent.Children.Add(border);return body;
    }
    static CheckBox Toggle(string s,bool value,Action<bool> change){
        var check=new CheckBox{Content=s,IsChecked=value,Foreground=White,VerticalAlignment=VerticalAlignment.Center,
            Margin=new Thickness(0,5,0,5),VerticalContentAlignment=VerticalAlignment.Center};
        check.Click+=(_,_)=>change(check.IsChecked==true);return check;
    }
    static void ShowExternal(string target){
        try{Process.Start(new ProcessStartInfo(target){UseShellExecute=true});}
        catch(Exception){MessageBox.Show("请在文件资源管理器或浏览器中手动打开。","任务岛");}
    }
    public Options(Island island,int initial) {
        host=island;Title="任务岛设置";FontFamily=host.FontFamily;Foreground=White;
        Background=Color("#FF18191F");Width=680;Height=Math.Min(564,SystemParameters.WorkArea.Height-20);
        MinHeight=358;MinWidth=634;WindowStartupLocation=WindowStartupLocation.CenterScreen;
        var root=new DockPanel();Content=root;
        var sidebar=new DockPanel{Width=150,Background=Base};DockPanel.SetDock(sidebar,Dock.Left);root.Children.Add(sidebar);
        nav.Margin=new Thickness(11,18,10,10);
        var badge=Line(Wave(),Text("任务岛",15,White,true));badge.Margin=new Thickness(10,3,0,21);nav.Children.Add(badge);
        string[] names={"添加来源","任务管理","连接手机","通用设置"};
        for(int i=0;i<names.Length;i++){
            int number=i;
            var link=Action(names[i],()=>Go(number));
            link.FontSize=13;link.HorizontalAlignment=HorizontalAlignment.Stretch;
            link.Padding=new Thickness(14,10,8,10);link.Margin=new Thickness(0,2,0,2);nav.Children.Add(link);
        }
        var bottom=new StackPanel{Margin=new Thickness(12,0,10,13)};
        storageBadge.Foreground=Amber;
        bottom.Children.Add(storageBadge);
        bottom.Children.Add(Action("使用说明",()=>{
            string path=Path.Combine(AppContext.BaseDirectory,"使用说明.txt");
            if(File.Exists(path))ShowExternal(path);else Go(3);
        }));
        bottom.Children.Add(Note("  2.6.2 (54) · LWQ"));
        DockPanel.SetDock(bottom,Dock.Bottom);sidebar.Children.Add(bottom);sidebar.Children.Add(nav);
        page.Margin=new Thickness(20,18,20,12);scroll.Content=page;root.Children.Add(scroll);
        automatic.Click+=(_,_)=>{Phone.SetEnabled(automatic.IsChecked==true);host.Save();RefreshStatus();};
        Closed+=(_,_)=>{disposed=true;StopSearch();input.Clear();};
        Go(initial);
    }
    public void Go(int next){
        if(index==next){RefreshStatus();return;}
        if(index==2){
            input.Clear();
            foreach(var element in new FrameworkElement[]{input,automatic,receipt})if(element.Parent is Border box)box.Child=null;
        }
        if(index==0&&workspace.Parent is Panel oldPanel)oldPanel.Children.Remove(workspace);
        StopSearch();matches=null;softwareSearch=folderSearch=taskSearch=null;projectChoice=null;jumpInfo=null;taskLabels.Clear();badges.Clear();
        index=next;
        for(int i=1;i<nav.Children.Count;i++)((Button)nav.Children[i]).Background=i==next+1?Color("#FF343146"):Base;
        page.Children.Clear();statuses.Clear();buttons.Clear();visible=null;storageDetail=null;
        var title=Text(new[]{"添加来源","任务管理","连接手机","通用设置"}[index],18,White,true);title.Margin=new Thickness(1,0,0,15);page.Children.Add(title);
        switch(next){
            case 0:Sources();break;
            case 1:Tasks();break;
            case 2:Mobile();break;
            case 3:General();break;
        }
        scroll.ScrollToTop();RefreshStatus();
    }
    void Sources(){
        var setup=Section(page,"项目与 AI 软件");
        if(!host.IsChecking&&Config.Apps.Count==0&&Config.Workspace=="")
            setup.Children.Add(Action("自动配置与试跑…",()=>{if(host.QuickSetup())Close();},true));
        ProjectPicker(setup);
        setup.Children.Add(Note(Config.Workspace==""?"先选择项目文件夹，再勾选软件。搜索不会授权读取。":"切换项目会暂停来源。启用后读取本机会话并按项目筛选。"));
        AppSearch(setup);
        page.Children.Add(sources);RenderSources();
    }
    void RenderSources(){
        sources.Children.Clear();statuses.Clear();badges.Clear();
        workspace.Text=Config.Workspace==""?"尚未选择项目文件夹":Config.Workspace;
        foreach(var name in Supported.Names.Where(x=>Lookup.Software(x,appKeyword))) {
            var old=Config.Apps.FirstOrDefault(a=>a.Name==name);
            var item=old??new Source(name+".exe",name,Enabled:false,Controls:name=="Muse");
            var block=Section(sources,"");
            void Update(Source choice){
                Config.Apps.RemoveAll(a=>a.Name==name);Config.Apps.Add(choice);
                host.Change();if(choice.Enabled)host.Check(choice);RenderSources();
            }
            var top=new DockPanel();
            var label=Toggle(name=="Antigravity"?"Antigravity · 反重力":name,item.Enabled,value=>Update(item with{Enabled=value}));
            label.FontWeight=FontWeights.SemiBold;label.FontSize=13;label.IsEnabled=Config.Workspace!="";
            var check=Action("自检",()=>{host.Check(item);RefreshStatus();});check.IsEnabled=item.Enabled;
            var details=new StackPanel{Visibility=Visibility.Collapsed};
            var settings=Action("选项",()=>details.Visibility=details.IsVisible?Visibility.Collapsed:Visibility.Visible);
            DockPanel.SetDock(settings,Dock.Right);top.Children.Add(settings);
            DockPanel.SetDock(check,Dock.Right);top.Children.Add(check);top.Children.Add(label);block.Children.Add(top);
            var badge=Note("");badges[name]=badge;block.Children.Add(badge);
            var state=Note(item.Enabled?"正在检测…":Config.Workspace==""?"请先选择项目文件夹":old!=null?"已暂停 · 重新勾选后继续检测":"未启用");state.Margin=new Thickness(0,5,0,0);
            if(old!=null)statuses[item.Path]=state;block.Children.Add(state);
            if(name=="Muse")block.Children.Add(Note("仅读取可见窗口控件，可能包含其他项目。请先关闭不相关窗口。"));else{
            details.Children.Add(Toggle("包含项目的子目录",item.IncludeChildren,b=>Update(item with{IncludeChildren=b})));
            details.Children.Add(Toggle("没有活动记录时，补检窗口",item.Fallback,b=>Update(item with{Fallback=b,Controls=false})));
            details.Children.Add(Toggle("仅通过窗口识别任务",item.Controls,b=>Update(item with{Controls=b,Fallback=false})));
            }
            details.Children.Add(Note("窗口识别会检查该软件的其他项目。定位原对话时，需要打开软件并展开会话列表。"));
            details.Children.Add(Note("窗口匹配  ·  "+(Path.IsPathFullyQualified(item.Path)?item.Path:"自动匹配已打开的软件")));
            var path=Action("选择程序…",()=>{
                var file=new Microsoft.Win32.OpenFileDialog{Filter="Windows 应用程序|*.exe"};
                if(file.ShowDialog()!=true)return;
                if(Supported.Product(file.FileName)!=name){state.Text="所选程序与这款软件不匹配。";return;}
                Update(item with{Path=file.FileName});
            });
            var buttons=Line(path,Action("恢复自动匹配",()=>Update(item with{Path=name+".exe"})));
            if(old!=null)buttons.Children.Add(Action("重置",()=>{Config.Apps.RemoveAll(a=>a.Name==name);host.Change();RenderSources();}));
            details.Children.Add(buttons);
            if(name=="Antigravity"){
                details.Children.Add(Note(item.SummaryDatabase==null?"默认读取当前用户的 .gemini / antigravity 摘要库。": "已选择本机摘要库，仍按项目过滤。"));
                details.Children.Add(Line(Action("指定摘要库…",()=>{
                    var file=new Microsoft.Win32.OpenFileDialog{Filter="反重力摘要库|conversation_summaries.db",Title="选择反重力的 conversation_summaries.db"};
                    if(file.ShowDialog(this)!=true)return;
                    if(!Supported.SummaryFile(file.FileName)){state.Text="请选择本机的 conversation_summaries.db，避开链接。";return;}
                    Update(item with{SummaryDatabase=file.FileName});
                }),Action("恢复默认位置",()=>Update(item with{SummaryDatabase=null}))));
            }
            block.Children.Add(details);
        }
        if(sources.Children.Count==0)sources.Children.Add(Note("未找到已支持的 AI 软件。请试试 Codex、Orca、反重力、DeepSeek。"));
        RefreshStatus();
    }
    void Tasks(){
        TaskLookup();
        var create=Section(page,"手动任务");
        var entry=new TextBox{MaxLength=40,Foreground=White,Background=Base,BorderBrush=Muted,Padding=new Thickness(8,6,8,6)};
        create.Children.Add(entry);
        var note=Note("输入一个简短名称。手动和体验任务只在本机提示。");
        create.Children.Add(Line(Action("新建任务",()=>{
            try{Config.Manual(entry.Text,Monitor.Clock());entry.Clear();host.LocalChanged();}
            catch(ArgumentException ex){note.Text=ex.Message;}
        },true),Action("试跑 30 秒",host.Demo)));
        create.Children.Add(note);page.Children.Add(tasks);RenderTasks();
    }
    public void RenderTasks() {
        if(index!=1)return;
        tasks.Children.Clear();taskLabels.Clear();
        foreach(var job in Config.LocalTasks.AsEnumerable().Reverse().ToArray()){
            var block=Section(tasks,job.DisplayName);
            var text=Note(LocalStatus(job));
            taskLabels[job.Id]=text;block.Children.Add(text);
            var controls=Line();
            if(job.App=="手动")controls.Children.Add(Action(job.Result?"重新开始":"标为完成",()=>{
                int i=Config.LocalTasks.FindIndex(j=>j.Id==job.Id);
                if(i<0)return;
                var now=Monitor.Clock();
                Config.LocalTasks[i]=job.Result?job with{Start=now,Updated=now,Phase="running"}:job with{Updated=now,Phase="done"};
                host.LocalChanged();
            },true));
            controls.Children.Add(Action("移除",()=>{Config.LocalTasks.RemoveAll(j=>j.Id==job.Id);host.LocalChanged();}));
            block.Children.Add(controls);

        }
    }
    void Mobile(){
        MoreChannels();
        var guide=Section(page,"iPhone  ·  Bark");
        guide.Children.Add(Note("1    在 iPhone 安装 Bark，允许通知，开启锁定屏幕和声音。"));
        guide.Children.Add(Action("在浏览器查看 App Store",()=>ShowExternal("https://apps.apple.com/cn/app/id1403753865")));
        guide.Children.Add(Note("2    在 Bark 首页点「复制」旁的下箭头，选「复制Key」。YOUR_KEY 是示例。请保密，勿发送到聊天或截图。"));
        var pair=Section(page,"3    保存到本机");
        var field=new Border{Child=input};pair.Children.Add(field);
        Button Btn(string label,Action task,bool primary=false)=>buttons[label]=Action(label,task,primary);
        pair.Children.Add(Line(Btn("保存设备码",()=>{if(Phone.Save(input.Password))input.Clear();host.Save();RefreshStatus();},true),
            Btn("恢复绑定",()=>{Phone.Restore();host.Save();RefreshStatus();}),
            Btn("移除绑定",()=>{if(Phone.Remove())input.Clear();host.Save();RefreshStatus();})));
        pair.Children.Add(Note("可粘贴设备码或官方推送地址。设备码仅保存在本机 Windows 凭据管理器中。重新绑定会暂停自动提醒。"));
        var verify=Section(page,"4    锁屏测试");
        verify.Children.Add(Note("锁定 iPhone 再点发送。锁屏收到后，回到这里确认并开启自动提醒。电脑需保持运行、唤醒并联网，手机可使用移动网络。"));
        verify.Children.Add(Line(Btn("发送一条锁屏测试",async()=>{
            var send=Phone.TestAsync();RefreshStatus();await send;host.Save();RefreshStatus();
        },true),Btn("我已在锁屏收到",()=>{Phone.Confirm();host.Save();RefreshStatus();})));
        verify.Children.Add(new Border{Child=automatic,Margin=new Thickness(0,6,0,8)});
        verify.Children.Add(new Border{Child=receipt});
        verify.Children.Add(Note("测试会向第三方 Bark 发送设备码、示例文字及时间。自动提醒只发设备码、软件名、状态与通知选项，不含项目名、任务标题或对话。"));
    }
    void General(){
        var look=Section(page,"悬浮条");
        visible=Toggle("显示任务岛",Config.ShowIsland,host.SetVisible);
        look.Children.Add(Line(visible,Action("找回悬浮条",host.FindIsland)));
        look.Children.Add(Note("找回后，悬浮条会回到主屏上方中央。单击托盘图标也能显示悬浮条，右键打开设置。"));
        var choice=Line();
        choice.Children.Add(Text("列表透明度    ",12,Muted));
        foreach(int n in new[]{25,40,55})choice.Children.Add(Action(n+"%",()=>{
            Config.Transparency=n;host.Save();host.Paint();index=-1;Go(3);
        },Config.Transparency==n));
        look.Children.Add(choice);
        if(!host.IsChecking) {
            var metering=Section(page,"本机用量监控");
            metering.Children.Add(Action("用量中心与采集设置  ↗",host.OpenUsage));
            metering.Children.Add(Note("默认自动发现本分区所有项目，也可以只统计一个目录。"));
        }
        var sound=Section(page,"岛内提醒");
        sound.Children.Add(Toggle("任务提示音",Config.Sound,b=>{Config.Sound=b;host.Save();}));
        sound.Children.Add(Note("完成提醒显示约 7 秒，等待选择显示约 6 秒。声音通过应用播放，受设备音量影响。"));
        sound.Children.Add(Line(Action("试听完成",()=>Chime.Play(false)),Action("试听等待选择",()=>Chime.Play(true))));
        var info=Section(page,"任务岛   ·   2.6.2   构建 54");
        info.Children.Add(Note("Windows x64     © 2026 LWQ"));
        storageDetail=Note("");info.Children.Add(storageDetail);
        if(!host.IsChecking){
            info.Children.Add(Line(Action("检查存储",host.ProbeStorage),Action("重试保存",host.RetrySave),Action("复制脱敏诊断",()=>{
                try{Clipboard.SetText(host.Report());storageDetail.Text="诊断已复制 · 不含路径、对话和设备码";}
                catch(Exception){storageDetail.Text="剪贴板暂不可用，请重试";}
            })));
            info.Children.Add(Note("本机自检使用模拟数据。存储检查会单独测试用户目录，不覆盖现有配置。"));
        }
        if(!host.IsChecking)info.Children.Add(Line(Action("本机自检",host.RunSmokeCheck,true),Action("打开程序目录",()=>ShowExternal(AppContext.BaseDirectory)),Action("退出任务岛",host.Close)));
    }
    public void RefreshStorage(){
        storageBadge.Text=host.Temporary?"仅本次有效":host.Backup?"使用备用目录":"";
        storageBadge.ToolTip=host.StorageStatus;
        storageBadge.Visibility=storageBadge.Text==""?Visibility.Collapsed:Visibility.Visible;
        if(storageDetail!=null){
            storageDetail.Text=host.StorageStatus+"\n"+host.ProbeStatus+"\n托盘 · "+host.TrayStatus;
            storageDetail.Foreground=host.Temporary?Amber:Muted;
        }
    }
    public void RefreshStatus(){
        RefreshStorage();
        if(index==0)RefreshBadges();
        if(jumpInfo!=null)jumpInfo.Text=host.JumpStatus;
        if(index==0)foreach(var a in Config.Apps)if(statuses.TryGetValue(a.Path,out var state))
            state.Text=!a.Enabled?"已暂停 · 需重新勾选":host.States.GetValueOrDefault(a.Path,"正在检测…")+
                (host.Probes.TryGetValue(a.Path,out var p)?"\n"+p.Text(Monitor.Clock())+"\n"+host.TraceText(a.Name):"")+(host.Temporary?"\n未能保存，请在通用设置中重试保存。":"");
        if(index==3&&visible!=null)visible.IsChecked=Config.ShowIsland;
        if(index!=2||buttons.Count!=5)return;
        buttons["保存设备码"].IsEnabled=!Phone.Testing;
        buttons["恢复绑定"].IsEnabled=!Phone.Bound&&!Phone.Testing;
        buttons["移除绑定"].IsEnabled=Phone.Bound;
        buttons["发送一条锁屏测试"].IsEnabled=Phone.Bound&&!Phone.Testing;
        buttons["我已在锁屏收到"].IsEnabled=Phone.CanConfirm;
        automatic.IsChecked=Phone.Enabled;automatic.IsEnabled=Phone.Confirmed&&!Phone.Testing;
        receipt.Foreground=Phone.Problem?Amber:Mint;
        receipt.Text=Phone.Testing?"正在发送测试…":!string.IsNullOrEmpty(Phone.Message)?Phone.Message:
            Phone.Enabled?"已开启自动提醒":Phone.Bound?"已保存在本机 · 自动提醒关闭":"尚未绑定";
    }
}
