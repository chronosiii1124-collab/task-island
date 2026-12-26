using System;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shell;
using System.Windows.Shapes;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows.Interop;

namespace TaskIsland;

// Styling for the settings surface. The floating island keeps its own hit testing and effects.
internal static class Skin {
    public static Brush Color(string hex){
        var brush=(SolidColorBrush)new BrushConverter().ConvertFromString(hex)!;
        brush.Freeze();return brush;
    }
    public static readonly Brush White=Color("#F5F5FB"),Muted=Color("#A9AAB9"),Lilac=Color("#BEB7FF"),
        Mint=Color("#84E6CC"),Amber=Color("#FFBA75"),Red=Color("#FF9EA8"),Base=Color("#14151C"),
        PanelColor=Color("#1D1E24"),Card=Color("#24252F"),Rule=Color("#12FFFFFF"),
        Soft=Color("#20B8B0FF"),Clear=Brushes.Transparent,Accent=Color("#B9B0FF"),Dark=Color("#181528");
    public static TextBlock Text(string text,double size=12,Brush? color=null,bool bold=false)=>
        StyleKit.Text(text,size,color??White,bold);
    public static TextBlock Single(string text,double size=12,Brush? color=null,bool bold=false)=>
        StyleKit.Single(text,size,color??White,bold);
    public static TextBlock Note(string s){
        var t=Text(s,12,Muted);t.Margin=new Thickness(0,4,0,6);t.LineHeight=19;return t;
    }
    public static Border Box(UIElement child,Brush color,double radius=11,double pad=0)=>
        new(){Child=child,Background=color,CornerRadius=new(radius),Padding=new(pad)};
    public static TextBlock Label(string text){
        var t=Text(text,13,White,true);t.Margin=new(0,10,0,5);return t;
    }
    public static void Name(DependencyObject c,string label)=>AutomationProperties.SetName(c,label);
    public static void Show(UIElement? c,bool yes){
        if(c!=null)c.Visibility=yes?Visibility.Visible:Visibility.Collapsed;
    }
    public static void Placeholder(TextBox box){
        void Refresh()=>box.Tag=box.Text.Length==0?"Placeholder":null;
        box.TextChanged+=(_,_)=>Refresh();Refresh();
    }
    public static Button Action(string label,Action run,bool primary=false){
        var b=new Button{Content=label,HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Center};
        if(label.Length>0)Name(b,label);
        if(primary){
            b.Background=Accent;b.Foreground=Dark;b.FontWeight=FontWeights.SemiBold;
            b.Padding=new(15,8,15,8);
        }
        b.Click+=(_,_)=>run();return b;
    }
    public static Button Flat(string label,Action run,Brush? color=null){
        var b=Action(label,run);
        b.Background=Clear;b.Foreground=color??Muted;b.Padding=new(9,5,9,5);return b;
    }
    public static Button Tile(string name,UIElement content,Action action){
        var b=Flat("",action);b.Content=content;b.HorizontalAlignment=HorizontalAlignment.Stretch;
        b.HorizontalContentAlignment=HorizontalAlignment.Stretch;b.Padding=new(0);Name(b,name);
        if(content is not TextBlock)TrackPointer(b);
        return b;
    }
    public static WrapPanel Line(params FrameworkElement[] children){
        var line=new WrapPanel{Margin=new(0,4,0,2)};
        foreach(var c in children){
            if(c.Margin==new Thickness(0))c.Margin=new Thickness(0,0,8,6);
            c.VerticalAlignment=VerticalAlignment.Center;line.Children.Add(c);
        }
        return line;
    }
    public static StackPanel Inline(params UIElement[] children){
        var line=new StackPanel{Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Center};
        foreach(var c in children)line.Children.Add(c);
        return line;
    }
    public static DockPanel Split(UIElement body,params UIElement[] right){
        var p=new DockPanel();
        foreach(var c in right.Reverse()){DockPanel.SetDock(c,Dock.Right);p.Children.Add(c);}
        p.Children.Add(body);return p;
    }
    public static DockPanel Lead(UIElement left,UIElement body){
        var p=new DockPanel();DockPanel.SetDock(left,Dock.Left);p.Children.Add(left);p.Children.Add(body);return p;
    }
    public static StackPanel Copy(string title,string desc,out TextBlock detail){
        var col=new StackPanel{VerticalAlignment=VerticalAlignment.Center};
        col.Children.Add(Single(title,14,White,true));
        detail=Text(desc,12,Muted);detail.Margin=new(0,5,0,0);col.Children.Add(detail);return col;
    }
    public static StackPanel Copy(string title,string desc)=>Copy(title,desc,out _);
    public static CheckBox Toggle(string? label,bool value,Action<bool> change){
        var c=new CheckBox{Content=label,IsChecked=value};
        if(!string.IsNullOrEmpty(label))Name(c,label);
        c.Click+=(_,_)=>change(c.IsChecked==true);return c;
    }
    public static CheckBox Setting(string title,string subtitle,bool value,Action<bool> change,UIElement? icon=null){
        var c=Toggle(null,value,change);
        var col=Copy(title,subtitle);
        c.Content=icon==null?(UIElement)col:Lead(icon,col);
        Name(c,title);c.MinHeight=68;c.Padding=new(11,10,11,10);TrackPointer(c);return c;
    }
    public static Border RuleRow(UIElement child,bool divider=true){
        var row=new Border{Child=child,BorderBrush=Rule,BorderThickness=new(0,0,0,divider?1:0)};
        return row;
    }
    public static Expander Fold(string name,UIElement content,bool open=false){
        var fold=new Expander{Header=name,Content=content,IsExpanded=open,Foreground=Lilac,FontSize=13};
        Name(fold,name);return fold;
    }
    public static Border Detail(UIElement child){
        var b=Box(child,Base,12,14);b.Margin=new(0,5,0,10);return b;
    }
    // Match the subtle moving highlight from the approved design, without continuously running timers.
    static void TrackPointer(Control row){
        RadialGradientBrush? brush=null;
        Border? overlay=null;
        row.MouseEnter+=(_,e)=>{
            if(!SystemParameters.ClientAreaAnimation||!row.IsEnabled)return;
            overlay=row.Template?.FindName("pointer",row) as Border;
            if(overlay==null)return;
            brush??=new RadialGradientBrush(System.Windows.Media.Color.FromArgb(32,186,176,255),
                System.Windows.Media.Color.FromArgb(0,186,176,255)){
                MappingMode=BrushMappingMode.Absolute,RadiusX=200,RadiusY=200
            };
            brush.Center=brush.GradientOrigin=e.GetPosition(row);
            overlay.Background=brush;
            overlay.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,TimeSpan.FromMilliseconds(160)));
        };
        row.MouseMove+=(_,e)=>{
            if(brush!=null&&SystemParameters.ClientAreaAnimation)brush.Center=brush.GradientOrigin=e.GetPosition(row);
        };
        row.MouseLeave+=(_,_)=>{
            if(overlay!=null)overlay.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(0,TimeSpan.FromMilliseconds(170)));
        };
    }
    public static void Enter(FrameworkElement element,bool enabled){
        if(!enabled||!SystemParameters.ClientAreaAnimation)return;
        var tween=new TranslateTransform();
        element.RenderTransform=tween;
        tween.BeginAnimation(TranslateTransform.YProperty,new DoubleAnimation(4,0,TimeSpan.FromSeconds(.22)){
            EasingFunction=new QuadraticEase{EasingMode=EasingMode.EaseOut},FillBehavior=FillBehavior.Stop});
    }

    static readonly Dictionary<string,string> Icons=new(){
        ["任务管理"]="M4 5h16v14H4z M8 10l2 2 5-5 M8 16h8",
        ["添加来源"]="M9 3h6v5H9z M12 8v5 M5 16v-3h14v3 M2 16h6v5H2z M16 16h6v5h-6z",
        ["用量中心"]="M4 20V10 M12 20V4 M20 20v-7",
        ["连接手机"]="M8 2h8q2 0 2 2v16q0 2-2 2H8q-2 0-2-2V4q0-2 2-2 M11 18h2",
        ["通用"]="M3 7h4m4 0h10M3 17h10m4 0h4 M7 7a2 2 0 1 0 4 0a2 2 0 1 0-4 0 M13 17a2 2 0 1 0 4 0a2 2 0 1 0-4 0",
        ["down"]="M6 9l6 6 6-6",["right"]="M9 6l6 6-6 6",["up"]="M6 15l6-6 6 6",
        ["open"]="M5 19L19 5M7 5h12v12",["min"]="M5 12h14",["max"]="M5 5h14v14H5z",
        ["restore"]="M8 8H4v12h12V8z M8 6V4h12v12h-2",["close"]="M6 6l12 12M6 18L18 6",
        ["find"]="M17 17l4 4 M18 10.5a7.5 7.5 0 1 0-15 0a7.5 7.5 0 1 0 15 0",
        ["add"]="M12 4v16M4 12h16",["back"]="M19 12H5m6-6-6 6 6 6",
        ["Codex"]="M5 7l5 5-5 5m8 0h6",
        ["Orca"]="M3 14Q8 3 15 6Q21 8 21 16Q16 10 11 14Q5 19 3 14Z M14 9h1",
        ["Antigravity"]="M4 18L12 5l8 13m-11-4h6",["DeepSeek Harness"]="M3 10q4 13 16 3l2-6-5 3Q8 5 3 10Z",
        ["Muse"]="M4 18V6l8 8 8-8v12",["体验"]="M8 5L19 12L8 19Z",["手动"]="M4 16L16 4L20 8L8 20H4Z M13 7L17 11"
    };
    public static Viewbox Icon(string key,double size=18,Brush? color=null){
        var line=new Path{Data=Geometry.Parse(Icons.GetValueOrDefault(key,Icons["任务管理"])),
            Stroke=color??Muted,StrokeThickness=1.8,StrokeStartLineCap=PenLineCap.Round,
            StrokeEndLineCap=PenLineCap.Round,StrokeLineJoin=PenLineJoin.Round};
        var canvas=new Canvas{Width=24,Height=24};canvas.Children.Add(line);
        return new Viewbox{Child=canvas,Width=size,Height=size,VerticalAlignment=VerticalAlignment.Center};
    }
    public static Border Mark(string key){
        var fg=key switch{"Orca"=>Color("#86D8FA"),"Antigravity"=>Color("#E2A4FF"),_=>Lilac};
        var bg=key switch{"Orca"=>Color("#1086D8FA"),"Antigravity"=>Color("#10E2A4FF"),_=>Color("#10B8B0FF")};
        var b=Box(Icon(key,21,fg),bg,11);b.Width=b.Height=36;b.Margin=new(0,0,14,0);
        b.BorderBrush=Color("#20FFFFFF");b.BorderThickness=new(1);b.VerticalAlignment=VerticalAlignment.Center;return b;
    }
    public static Border Logo(){
        var bars=Inline();bars.HorizontalAlignment=HorizontalAlignment.Center;
        var colors=new[]{"#54DEFF","#91B5FF","#B8B0FF","#D6B5FF","#EFCCFF"};
        int i=0;
        foreach(int h in new[]{8,17,23,14,7})
            bars.Children.Add(new Border{Width=3,Height=h,Background=Color(colors[i++]),CornerRadius=new(2),Margin=new(1.25,0,1.25,0)});
        var logo=Box(bars,new LinearGradientBrush(System.Windows.Media.Color.FromRgb(36,35,51),System.Windows.Media.Color.FromRgb(11,11,16),45),11);
        logo.Width=logo.Height=36;logo.BorderBrush=Color("#1AFFFFFF");logo.BorderThickness=new(1);return logo;
    }

    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr hwnd,int attr,ref int value,int size);
    public static void Frame(Window window,Island owner,UIElement main,double width,double height,double minWidth,double minHeight){
        window.Resources.MergedDictionaries.Add(new ResourceDictionary{
            Source=new Uri("/TaskIsland;component/SettingsTheme.xaml",UriKind.Relative)});
        var area=SystemParameters.WorkArea;
        window.Width=Math.Min(width,Math.Max(minWidth,area.Width-18));
        window.Height=Math.Min(height,Math.Max(minHeight,area.Height-18));
        window.MinWidth=minWidth;window.MinHeight=minHeight;
        window.WindowStartupLocation=WindowStartupLocation.CenterScreen;
        window.FontFamily=new FontFamily("Segoe UI, Microsoft YaHei UI, Microsoft YaHei, Noto Sans CJK SC, STHeiti");
        window.FontSize=13;window.Background=PanelColor;window.Foreground=White;
        window.UseLayoutRounding=true;window.SnapsToDevicePixels=true;
        window.WindowStyle=WindowStyle.None;window.ResizeMode=ResizeMode.CanResize;
        WindowChrome.SetWindowChrome(window,new WindowChrome{CaptionHeight=36,CornerRadius=new(0),
            ResizeBorderThickness=new(6),GlassFrameThickness=new(0),UseAeroCaptionButtons=false});
        window.SourceInitialized+=(_,_)=>{
            if(OperatingSystem.IsWindowsVersionAtLeast(10,0,17763)){
                int dark=1;
                try{DwmSetWindowAttribute(new WindowInteropHelper(window).Handle,20,ref dark,sizeof(int));}
                catch(EntryPointNotFoundException){}catch(DllNotFoundException){}
            }
        };
        var root=new Grid{Background=PanelColor};
        root.Children.Add(main);
        var top=Inline();top.VerticalAlignment=VerticalAlignment.Top;top.HorizontalAlignment=HorizontalAlignment.Right;
        top.Margin=new(0,3,7,0);
        Button WindowAction(string icon,string name,Action run){
            var button=Flat("",run);button.Content=Icon(icon,16,White);button.ToolTip=name;Name(button,name);
            button.Width=39;button.Height=31;button.Padding=new(0);
            WindowChrome.SetIsHitTestVisibleInChrome(button,true);top.Children.Add(button);
            return button;
        }
        WindowAction("min","最小化",()=>SystemCommands.MinimizeWindow(window));
        var maximize=WindowAction("max","最大化",()=>{
            if(window.WindowState==WindowState.Maximized)SystemCommands.RestoreWindow(window);
            else SystemCommands.MaximizeWindow(window);
        });
        var close=WindowAction("close","关闭",window.Close);
        close.MouseEnter+=(_,_)=>close.Background=Color("#B33345");
        close.MouseLeave+=(_,_)=>close.Background=Clear;
        root.Children.Add(top);
        var frame=new Border{Child=root,BorderThickness=new(1),BorderBrush=Color("#393945")};
        window.Content=frame;
        window.StateChanged+=(_,_)=>{
            bool zoom=window.WindowState==WindowState.Maximized;
            var name=zoom?"还原":"最大化";Name(maximize,name);maximize.ToolTip=name;
            maximize.Content=Icon(zoom?"restore":"max",16,White);
            frame.BorderThickness=new(zoom?0:1);
        };
        window.Loaded+=(_,_)=>Enter(main as FrameworkElement??root,!owner.IsChecking);
    }
}
