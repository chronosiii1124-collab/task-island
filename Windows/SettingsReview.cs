using System;
using System.IO;
using System.Linq;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace TaskIsland;

// Opt-in only. Render WPF itself from a new, in-memory fixture. No profile, client discovery,
// notifications, credential APIs, network listeners, or screenshots of the user's desktop.
sealed partial class Island {
    internal static int ReviewSettings(){
        string output=Path.Combine(Environment.CurrentDirectory,"Settings-Review-"+Guid.NewGuid().ToString("N")[..10]);
        Application? app=null;
        Island? test=null;Options? setup=null;Welcome? welcome=null;
        var log=new List<string>();
        try{
            Directory.CreateDirectory(output);
            app=new Application{ShutdownMode=ShutdownMode.OnExplicitShutdown};
            test=new Island(true);
            test.Prefs.Workspace=@"C:\Demo\官网改版";
            test.Prefs.Apps=SettingsModel.Apps.Take(3).Select(n=>new Source(n+".exe",n)).ToList();
            test.Prefs.Sound=true;
            double now=Monitor.Clock();
            test.input=[
                new("sample-1","Orca","确认首页导航方案","waiting",now-136,now,Turn:true){Project=test.Prefs.Workspace},
                new("sample-2","Codex","整理本周用户反馈","running",now-522,now,Turn:true){Project=@"C:\Demo\产品调研"},
                new("sample-3","Antigravity","检查移动端页面布局","running",now-205,now,Turn:true){Project=test.Prefs.Workspace},
                new("sample-4","Codex","生成更新日志","done",now-640,now-522,Turn:true){Project=@"C:\Demo\任务岛"}
            ];
            test.activity.Update(test.Prefs,test.input,now);
            test.usage=DemoReport();
            setup=new Options(test,1);
            void Snap(Window window,string name,int width,int height,double scale){
                var content=(FrameworkElement)window.Content;
                var size=new Size(width,height);
                content.Measure(size);content.Arrange(new Rect(size));content.UpdateLayout();
                window.Dispatcher.Invoke(()=>{},DispatcherPriority.ApplicationIdle);
                content.Measure(size);content.Arrange(new Rect(size));content.UpdateLayout();
                var bitmap=new RenderTargetBitmap((int)Math.Ceiling(width*scale),(int)Math.Ceiling(height*scale),
                    96*scale,96*scale,PixelFormats.Pbgra32);
                bitmap.Render(content);
                var png=new PngBitmapEncoder();
                png.Frames.Add(BitmapFrame.Create(bitmap));
                using(var stream=new FileStream(Path.Combine(output,name+".png"),FileMode.CreateNew))png.Save(stream);
                log.Add($"{name} {width}x{height} DIP {scale:P0} {bitmap.PixelWidth}x{bitmap.PixelHeight} px");
            }
            setup.ReviewPages(Snap,log);
            setup.CheckMounted(log);
            welcome=new Welcome(test);welcome.DemoChoices();
            Snap(welcome,"welcome",488,558,1);
            Snap(welcome,"welcome-small",416,390,1.5);
            if(new System.Windows.Interop.WindowInteropHelper(welcome).EnsureHandle()==IntPtr.Zero)
                throw new InvalidDataException("welcome HWND");
            log.Add("PASS first-run window handle");
            using var fixture=new ReviewFixture();
            fixture.EmptyPages(Snap,log);
            log.Add("PASS native settings review");
            File.WriteAllLines(Path.Combine(output,"report.txt"),log);
            return 0;
        }catch(Exception ex){
            try{
                log.Add("FAIL "+ex.GetType().Name+" "+ex.Message);
                log.Add(ex.StackTrace??"");
                if(ex.InnerException!=null)log.Add(ex.InnerException.Message);
                File.WriteAllLines(Path.Combine(output,"report.txt"),log);
            }catch(Exception){}
            return 18;
        }finally{
            welcome?.Close();setup?.Close();
            if(test!=null){test.tray.Dispose();test.Close();}
            app?.Shutdown();
        }
    }
    sealed class ReviewFixture:IDisposable {
        readonly Island empty=new(true);
        public void EmptyPages(Action<Window,string,int,int,double> snap,List<string> log){
            empty.Prefs.UsageEnabled=false;
            var start=new Options(empty,SettingsModel.Home(empty.Prefs));
            try{
                if(start.PageIndex!=0)throw new InvalidDataException("unexpected fresh start destination");
                snap(start,"empty-sources",824,524,1);
                if(!start.Fits)throw new InvalidDataException("initial source list does not fit");
                log.Add("PASS fresh source list fits");
                start.Go(1);snap(start,"empty-tasks",824,524,1);
                start.Go(4);snap(start,"empty-usage",824,524,1);
                start.Go(2);start.Go(0);start.Go(1);
                if(empty.Prefs.UsageEnabled||empty.Prefs.Apps.Count>0||empty.board!=null)
                    throw new InvalidDataException("unexpected opt-in");
                log.Add("PASS empty pages stay unconfigured");
            }finally{start.Close();}
        }
        public void Dispose(){empty.tray.Dispose();empty.Close();}
    }
    static MeterReport DemoReport(){
        long[] counts=[11200,47600,28900,62400,41300,85760,51300];
        string[] names=["官网改版","产品调研","任务岛"];
        var turns=counts.Select((n,i)=>{
            var start=new DateTimeOffset(DateTime.Today.AddDays(i-6).AddHours(9)).ToUnixTimeSeconds();
            return new MeterTurn(Guid.NewGuid(),Guid.NewGuid(),"模拟任务 "+(i+1),start,start+72,"已完成",
                new TokenUsage(n-1200,300,1200,400),"示例模型",Project:names[i%3]);
        }).ToArray();
        return new MeterReport(turns,[],0,false,3){Names=names,
            Points=turns.Select(t=>new UsagePoint(t.Thread,t.Id,t.Start,t.Count,"demo")).ToArray()};
    }
}

sealed partial class Welcome {
    internal void DemoChoices(){
        if(!host.IsChecking)throw new InvalidOperationException();
        foreach(var name in SettingsModel.Apps.Take(3))found[name]=new ClientApps.State(true,name!="Antigravity");
        foreach(var name in SettingsModel.Apps.Take(3))recent.Add(new(host.Prefs.Workspace,name,0));
        project.Items.Add(new Candidate(host.Prefs.Workspace));project.SelectedIndex=0;
    }
}

sealed partial class Options {
    internal bool Fits=>scroll.ScrollableHeight<1;
    static IEnumerable<FrameworkElement> VisibleContents(DependencyObject root){
        if(root is FrameworkElement node){
            if(node.Visibility!=Visibility.Visible)yield break;
            yield return node;
        }
        for(int i=0;i<VisualTreeHelper.GetChildrenCount(root);i++){
            var child=VisualTreeHelper.GetChild(root,i);
            foreach(var item in VisibleContents(child))yield return item;
        }
    }
    internal void ReviewPages(Action<Window,string,int,int,double> snap,List<string> log){
        if(!host.IsChecking)throw new InvalidOperationException();
        var root=(FrameworkElement)Content;
        void Require(bool test,string title){
            if(!test)throw new InvalidDataException(title);
            log.Add("PASS "+title);
        }
        void Shot(string name,int w=824,int h=524,double scale=1){
            snap(this,name,w,h,scale);
            log.Add($"  viewport={scroll.ViewportWidth:F0}x{scroll.ViewportHeight:F0} extent={scroll.ExtentHeight:F0} page={page.ActualWidth:F0}");
        }
        void Click(Button b)=>b.RaiseEvent(new RoutedEventArgs(Button.ClickEvent,b));
        discovery["Codex"]=new(true,true);discovery["Orca"]=new(true,true);discovery["Antigravity"]=new(true,false);
        Shot("tasks");
        Require(scroll.ScrollableHeight<1,"four sample tasks fit");
        Require(links.Count==5&&searchLabels.Count==4,"five navigation entries and four synthetic tasks");
        foreach(var tab in new[]{1,2,3,0}){
            Click(filters[tab]);Require(searchLabels.Count==new[]{4,2,1,1}[tab],"filter "+tab);
        }
        Click(links[0].button);
        Shot("sources");
        Require(badges.Count==5&&scroll.ScrollableHeight<1,"all five sources fit");
        ToggleSourceSearch(true);softwareSearch!.Text="反重力";Shot("source-search");
        Require(badges.Count==1&&badges.ContainsKey("Antigravity"),"source aliases in live controls");
        ToggleSourceSearch();
        Click(sourceDetails["Antigravity"]);Shot("source-options",700,630);
        Click(links[2].button);
        Shot("phone");
        Require(phoneSwitches.Count==4&&phoneSwitches.Values.All(b=>b.IsChecked==false),"four disabled mobile routes");
        Require(!VisibleContents(root).Any(x=>x is PasswordBox or ComboBox),"no secrets or IP on phone overview");
        Require(scroll.ScrollableHeight<1,"all four phone rows fit without scrolling");
        Shot("phone-125",824,524,1.25);Shot("phone-150",824,524,1.5);
        Shot("phone-compact",634,390,1.25);
        Require(scroll.ScrollableHeight<1,"no unnecessary scrolling on compact phone page");
        Shot("phone-small",552,364,1.5);
        Require(scroll.ScrollableHeight<1,"all mobile choices reachable at minimum size");
        foreach(var kind in Enum.GetValues<PhoneRoute>()){
            var toggle=phoneSwitches[kind];
            toggle.IsChecked=true;
            toggle.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent,toggle));
            Require(route==kind&&!Active(kind),"setup alone never enables "+kind);
            Shot(kind.ToString().ToLowerInvariant()+"-setup");
            Require(!VisibleContents(root).OfType<Button>().Any(b=>b.Content?.ToString() is "停用并移除" or "关闭看板" or "收起二维码" or "移除绑定"),"no inapplicable actions "+kind);
            if(kind==PhoneRoute.Bark){
                Config.BarkBinding=Guid.NewGuid();RefreshMobile();
                bool CanTest()=>VisibleContents(root).OfType<Button>().Any(b=>b.Content?.ToString()=="发送锁屏测试");
                Require(CanTest(),"existing Bark binding has a test action");
                phoneField!.Password="new-unsaved-key";
                Require(!CanTest(),"unsaved key cannot accidentally test previous binding");
                phoneField.Clear();Config.BarkBinding=null;RefreshMobile();
            }
            if(kind==PhoneRoute.Ntfy){
                var toggleManual=VisibleContents(root).OfType<Expander>().Single();
                toggleManual.IsExpanded=true;
                phoneField!.Password="synthetic-sample";
                Shot("ntfy-manual");
                Require(VisibleContents(root).OfType<PasswordBox>().Count()==1,"one masked subscription field");
                if(phoneQr==null)throw new InvalidDataException("missing QR target");
                Draw(phoneQr,"任务岛 · 本地二维码显示测试");
                Require(phoneQr.Source is BitmapSource img&&img.PixelWidth>100,"synthetic QR rendered locally");
            }
            if(phoneField!=null)phoneField.Password="synthetic";
            var old=phoneField;
            HidePhone();
            Require(phoneDetail==null&&(old==null||old.Password.Length==0),"cancel clears uncommitted input "+kind);
        }
        Click(links[3].button);Shot("general");
        var checks=VisibleContents(page).OfType<CheckBox>().ToArray();
        Require(checks.Length==4,"four general switches");
        checks[2].IsChecked=false;checks[2].RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
        Require(!Config.ExpandOnCompletion&&Config.Sound,"completion switch leaves sound enabled");
        var groups=VisibleContents(page).OfType<Expander>().ToArray();
        foreach(var fold in groups)fold.IsExpanded=true;
        Shot("general-details",824,850);
        Click(links[4].button);Shot("usage");
        Require(MeterPage!=null,"usage is embedded");
        var chooser=VisibleContents(pageHeading).OfType<ComboBox>().Single();
        chooser.SelectedIndex=0;Shot("usage-detail",840,640);
        chooser.SelectedIndex=1;Shot("usage-ranking",840,640);
        chooser.SelectedIndex=4;Shot("usage-alerts",840,780);
        MeterPage!.VerifyViews();
        Click(links[1].button);Shot("tasks-compact",552,364,1.5);
        FocusSearch();Shot("search",700,560);
        Click(links[2].button);Shot("phone-return");
        Require(route==null&&scroll.VerticalOffset==0&&host.board==null,"return resets mobile state without opening network");
    }
    internal void CheckMounted(List<string> log){
        if(!host.IsChecking)throw new InvalidOperationException();
        // Create a real non-activating HWND off screen. Do not capture or interact with the desktop.
        WindowStartupLocation=WindowStartupLocation.Manual;
        Left=-24000;Top=-24000;ShowActivated=false;ShowInTaskbar=false;Opacity=0;
        Show();
        void Layout(){
            Dispatcher.Invoke(()=>{},DispatcherPriority.ApplicationIdle);
            UpdateLayout();
        }
        Layout();
        var handle=new System.Windows.Interop.WindowInteropHelper(this).Handle;
        if(handle==IntPtr.Zero||!IsLoaded||!IsVisible||System.Windows.Shell.WindowChrome.GetWindowChrome(this)==null)
            throw new InvalidDataException("settings window not mounted");
        log.Add($"PASS settings HWND and dark title bar mounted at {VisualTreeHelper.GetDpi(this).PixelsPerInchX:F0} DPI");
        foreach(var (w,h) in new[]{(824,524),(634,390),(552,364),(940,620)}){
            Width=w;Height=h;Layout();
            foreach(var (button,_,_) in links){
                if(!button.IsVisible||button.ActualWidth<30||button.ActualHeight<28)throw new InvalidDataException("collapsed navigation");
                var point=button.TranslatePoint(new Point(button.ActualWidth/2,button.ActualHeight/2),this);
                if(InputHitTest(point) is not DependencyObject node||node!=button&&!button.IsAncestorOf(node))
                    throw new InvalidDataException("navigation hit testing");
                button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent,button));Layout();
                if(index!=links.FindIndex(item=>item.button==button))throw new InvalidDataException("navigation mismatch");
                if(index==2&&scroll.ScrollableHeight>0.5)throw new InvalidDataException("unexpected mobile scroll at "+w);
            }
            log.Add($"PASS hit test all five pages and mobile fit at {w}x{h}");
        }
        Go(2);OpenPhone(PhoneRoute.Board);Layout();
        var choice=VisibleContents(page).OfType<ComboBox>().Single();
        if(choice.Template==null||choice.SelectedIndex!=0||choice.ActualHeight<28)throw new InvalidDataException("board address picker");
        HidePhone();Go(1);FocusSearch();Layout();
        if(taskSearch==null||!taskSearch.IsVisible)throw new InvalidDataException("search missing");
        taskSearch.Text="首页";Layout();
        if(searchLabels.Count!=1)throw new InvalidDataException("search active conversations");
        log.Add("PASS mounted board control and filtered search");
        Hide();
    }
}
