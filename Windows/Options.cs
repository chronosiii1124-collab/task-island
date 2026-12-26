using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Collections.Generic;
using static TaskIsland.Skin;

namespace TaskIsland;

sealed partial class Options:Window {
    readonly Island host;
    readonly StackPanel page=new(),sources=new();
    readonly ScrollViewer scroll=new(){VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
    readonly Dictionary<string,TextBlock> statuses=new();
    readonly TextBlock storageBadge=Note("");
    readonly TextBlock monitorLabel=Single("",11,Muted),counter=Single("",11,Lilac,true);
    readonly Border monitorDot=Box(new Grid(),Mint,4);
    TextBlock? storageDetail;
    CheckBox? visible,quotaBadge;
    int index=-1;
    Preferences Config=>host.Prefs;
    BarkDelivery Phone=>host.Phone;
    static readonly string[] Pages=["添加来源","任务管理","连接手机","通用","用量中心"];
    static readonly string[] Descriptions=[
        "选择要跟进的软件，随时可以暂停。",
        "暂无任务",
        "选择一个通道，接收任务进展。",
        "调整任务岛在桌面上的显示与提醒。",
        "最近 7 天  ·  本机用量"
    ];
    readonly List<(Button button,Viewbox icon,TextBlock name)> links=new();
    readonly Border pageHeading=new();
    bool shortLayout;
    TextBlock? summary;
    internal UsageCenter? MeterPage{get;private set;}
    static void ShowExternal(string target){
        try{Process.Start(new ProcessStartInfo(target){UseShellExecute=true});}
        catch(Exception){MessageBox.Show("请在文件资源管理器或浏览器中手动打开。","任务岛");}
    }
    void Help(){
        string path=Path.Combine(AppContext.BaseDirectory,"使用说明.txt");
        if(File.Exists(path))ShowExternal(path);
        else MessageBox.Show(this,"未找到使用说明，请将运行包完整解压后再试。","任务岛");
    }

    public Options(Island island,int initial) {
        host=island;Title="任务岛设置";
        var layout=new Grid();
        var left=new ColumnDefinition{Width=new GridLength(178)};
        layout.ColumnDefinitions.Add(left);layout.ColumnDefinitions.Add(new ColumnDefinition());
        var sidebar=new DockPanel{Margin=new(12,0,12,0)};
        var side=new Border{Background=Base,Child=sidebar,BorderBrush=Rule,BorderThickness=new(0,0,1,0)};
        layout.Children.Add(side);
        var nav=new StackPanel();
        var logo=Logo();
        var product=Text("任务岛",17,White,true);product.Margin=new(11,0,0,0);
        var brand=Inline(logo,product);brand.Margin=new(9,38,0,27);
        nav.Children.Add(brand);
        for(int i=0;i<Pages.Length;i++){
            int number=i;
            string title=Pages[i];
            var icon=Icon(title,18);var name=Single(title,13);
            name.Margin=new(12,0,0,0);
            var label=Lead(icon,name);
            var link=Tile(title,i==1?Split(label,counter):label,()=>Go(number));
            link.ToolTip=title;link.Height=37;link.Padding=new(11,0,11,0);
            link.Margin=new(0,i==4?19:0,0,4);
            if(i==4)link.BorderBrush=Color("#36B8B0FF");
            links.Add((link,icon,name));nav.Children.Add(link);
        }
        var bottom=new StackPanel{Margin=new(10,0,4,21)};
        DockPanel.SetDock(bottom,Dock.Bottom);sidebar.Children.Add(bottom);
        storageBadge.Foreground=Amber;bottom.Children.Add(storageBadge);
        monitorDot.Width=monitorDot.Height=7;monitorDot.Margin=new(0,0,7,0);
        monitorDot.VerticalAlignment=VerticalAlignment.Center;
        var status=Lead(monitorDot,monitorLabel);bottom.Children.Add(status);
        sidebar.Children.Add(nav);
        var main=new DockPanel{Margin=new(0,38,0,0)};
        Grid.SetColumn(main,1);scroll.Content=page;
        DockPanel.SetDock(pageHeading,Dock.Top);main.Children.Add(pageHeading);main.Children.Add(scroll);
        layout.Children.Add(main);
        Frame(this,host,layout,824,524,552,364);
        void ArrangeWindow(double w,double h){
            bool small=w<770,shortWindow=h<450;
            left.Width=new(small?66:178);
            sidebar.Margin=new(small?7:12,0,small?7:12,0);
            brand.Margin=new(small?7:9,shortWindow?36:38,0,shortWindow?10:27);
            ShowElement(product,!small);
            foreach(var (link,_,name) in links){
                ShowElement(name,!small);link.Padding=new(small?15:11,0,small?15:11,0);
            }
            ShowElement(counter,!small);
            bottom.Margin=new(small?14:10,0,2,shortWindow?9:21);
            ShowElement(monitorLabel,!small);ShowElement(storageBadge,!small&&!shortWindow&&storageBadge.Text!="");
            double inset=small?16:28;
            shortLayout=shortWindow;
            pageHeading.Margin=new(inset,0,inset,shortWindow?10:22);
            page.Margin=new(inset,0,inset,shortWindow?6:20);
            ResizePhone();
        }
        layout.SizeChanged+=(_,e)=>ArrangeWindow(e.NewSize.Width,e.NewSize.Height);
        ArrangeWindow(Width,Height);
        Closed+=(_,_)=>{disposed=true;StopSearch();ClearPhone();};
        PreviewKeyDown+=(_,e)=>{
            if(e.Key==Key.F1){Help();e.Handled=true;}
            if(e.Key==Key.Escape&&index==2&&phoneDetail!=null){HidePhone();e.Handled=true;}
            if(index is 0 or 1&&e.Key==Key.F&&Keyboard.Modifiers==ModifierKeys.Control){
                if(index==0){ToggleSourceSearch(true);}
                else FocusSearch();
                e.Handled=true;
            }
        };
        Go(initial);
    }

    static void ShowElement(UIElement element,bool yes)=>Skin.Show(element,yes);
    public void Go(int next){
        if(next==index){if(index==2)HidePhone();scroll.ScrollToTop();RefreshStatus();return;}
        if(next<0||next>=Pages.Length)return;
        if(index==2)ClearPhone();
        StopSearch();matches=null;softwareSearch=folderSearch=taskSearch=null;projectChoice=null;jumpInfo=null;
        taskLabels.Clear();searchLabels.Clear();badges.Clear();statuses.Clear();sourceDetails.Clear();
        manualPanel=searchPanel=null;sourceSearchPanel=null;
        sources.Children.Clear();filters.Clear();clocks.Clear();
        page.Children.Clear();visible=quotaBadge=null;storageDetail=null;MeterPage=null;
        index=next;
        for(int i=0;i<links.Count;i++){
            var (link,icon,name)=links[i];
            bool active=i==index;
            var tone=active||i==4?Lilac:Color("#D3D3DE");
            link.Background=active?Soft:Clear;
            name.Foreground=active?Color("#E4E1FF"):tone;
            name.FontWeight=active?FontWeights.SemiBold:FontWeights.Medium;
            if(icon.Child is Canvas canvas&&canvas.Children[0] is System.Windows.Shapes.Path path)path.Stroke=tone;
            System.Windows.Automation.AutomationProperties.SetItemStatus(link,active?"当前页面":"");
        }
        var title=Text(Pages[index],22,White,true);title.Margin=new(0,3,0,7);
        summary=Text(Descriptions[index],12,Muted);
        var lead=new StackPanel();
        lead.Children.Add(title);lead.Children.Add(summary);
        var toolbar=Inline();
        pageHeading.Child=Split(lead,toolbar);
        switch(next){
            case 0:Sources(toolbar);break;
            case 1:Tasks(toolbar);break;
            case 2:Mobile();break;
            case 3:General();break;
            case 4:
                MeterPage=new UsageCenter(host,summary,toolbar);
                page.Children.Add(MeterPage);
                host.RefreshMeter(MeterPage);
                break;
        }
        scroll.ScrollToTop();RefreshStatus();
        Enter(page,!host.IsChecking&&IsLoaded);
        Enter(pageHeading,!host.IsChecking&&IsLoaded);
    }

    void General(){
        visible=Setting("显示悬浮条","置于桌面上方",Config.ShowIsland,host.SetVisible);
        page.Children.Add(RuleRow(visible));
        page.Children.Add(RuleRow(Setting("任务提示音","任务完成或等待确认时播放",Config.Sound,b=>{Config.Sound=b;host.Save();})));
        page.Children.Add(RuleRow(Setting("完成时展开卡片","短暂显示任务名称和用时",Config.ExpandOnCompletion,b=>{Config.ExpandOnCompletion=b;host.Save();})));
        quotaBadge=Setting("收起时显示额度","有近期额度时显示，待处理任务优先",Config.UsageBadge,b=>{Config.UsageBadge=b;host.Save();host.Paint();});
        page.Children.Add(RuleRow(quotaBadge));
        var advanced=new StackPanel();
        var choices=Line();
        void PaintChoices(){
            choices.Children.Clear();
            foreach(int n in new[]{25,40,55}){
                var button=Action(n+"%",()=>{
                    Config.Transparency=n;host.Save();host.Paint();PaintChoices();
                },Config.Transparency==n);
                button.Margin=new(5,0,0,0);choices.Children.Add(button);
            }
        }
        PaintChoices();
        advanced.Children.Add(Split(Text("列表透明度",13),choices));
        advanced.Children.Add(Line(Action("找回悬浮条",host.FindIsland),Action("试听完成",()=>Chime.Play(false)),Action("试听等待确认",()=>Chime.Play(true))));
        advanced.Children.Add(Note("单击托盘图标也可恢复悬浮条。找回后，悬浮条会回到主屏上方中央。"));
        var tools=new StackPanel();
        storageDetail=Note("");tools.Children.Add(storageDetail);
        tools.Children.Add(Line(Action("本机自检",host.RunSmokeCheck,true),Action("检查存储",host.ProbeStorage),Action("重试保存",host.RetrySave),
            Action("复制脱敏诊断",()=>{
                try{Clipboard.SetText(host.Report());storageDetail.Text="已复制诊断，不含路径、对话和设备码。";}
                catch(Exception){storageDetail.Text="剪贴板暂不可用，请重试。";}
            })));
        tools.Children.Add(Note("本机自检使用模拟数据。存储检查不会覆盖已有配置。"));
        tools.Children.Add(Line(Action("使用说明",Help),Action("打开程序目录",()=>ShowExternal(AppContext.BaseDirectory)),Action("退出任务岛",host.Close)));
        tools.Children.Add(Note("任务岛  2.8.0 (56) · Windows x64 · © 2026 LWQ"));
        var group=new StackPanel{Margin=new(12,12,12,0)};
        group.Children.Add(Fold("显示与声音",advanced));
        group.Children.Add(Fold("帮助与诊断",tools,host.Temporary));
        page.Children.Add(group);
    }
    public void RefreshStorage(){
        storageBadge.Text=host.Backup&&!host.Temporary?"使用备用目录":"";
        storageBadge.ToolTip=host.StorageStatus;
        ShowElement(storageBadge,storageBadge.Text!=""&&ActualWidth>=770&&ActualHeight>=450);
        if(storageDetail!=null){
            storageDetail.Text=host.StorageStatus+"\n"+host.ProbeStatus+"\n托盘 · "+host.TrayStatus;
            storageDetail.Foreground=host.Temporary?Amber:Muted;
        }
    }
    void RefreshSidebar(){
        bool monitoring=Config.Apps.Any(a=>a.Enabled);
        monitorLabel.Text=host.Temporary?"仅本次有效":monitoring?"本机监控中":"未启用来源";
        monitorDot.Background=host.Temporary?Amber:monitoring?Mint:Muted;
        monitorDot.ToolTip=monitorLabel.Text;
        int count=host.LiveAI.Count()+Config.LocalTasks.Count;
        counter.Text=count==0?"":count.ToString();
    }
    public void RefreshStatus(){
        if(disposed)return;
        RefreshStorage();RefreshSidebar();
        if(index==0){RefreshBadges();RefreshSources();}
        if(jumpInfo!=null){
            jumpInfo.Text=host.JumpStatus;ShowElement(jumpInfo,host.JumpStatus!="未收到点击");
        }
        if(index==3&&visible!=null)visible.IsChecked=Config.ShowIsland;
        if(index==3&&quotaBadge!=null)quotaBadge.IsChecked=Config.UsageBadge;
        if(index==2)RefreshMobile();
    }
}
