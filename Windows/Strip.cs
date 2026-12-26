using System.Collections.Generic;
using System;
using System.IO;
using System.Linq;
using System.Media;
using System.Windows;
using System.Windows.Media;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Runtime.InteropServices;
using static TaskIsland.StyleKit;

namespace TaskIsland;

static class Chime {
    static readonly SoundPlayer complete=new(Render(false)),choice=new(Render(true));
    static MemoryStream Render(bool question) {
        var bytes=new MemoryStream();
        using var w=new BinaryWriter(bytes,System.Text.Encoding.ASCII,true);
        const int rate=44100;int count=rate*(question?8:6)/10;
        w.Write("RIFF"u8);w.Write(36+2*count);w.Write("WAVEfmt "u8);w.Write(16);
        w.Write((short)1);w.Write((short)1);w.Write(rate);w.Write(2*rate);w.Write((short)2);w.Write((short)16);
        w.Write("data"u8);w.Write(2*count);
        double Bell(double t,double f) {
            var angle=t*f*2*Math.PI;
            return t<=0?0:Math.Min(1,t/.009)*Math.Exp(-8.5*t)*(Math.Sin(angle)+.13*Math.Sin(2*angle)*Math.Exp(-12*t));
        }
        for(int i=0;i<count;i++) {
            var t=i/(double)rate;
            var y=question?.44*Bell(t,880)+.49*Bell(t-.235,659.255):.31*Bell(t,659.255)+.36*Bell(t-.115,987.767);
            w.Write((short)(32767*y*Math.Min(1,(count-i-1)/1000d)));
        }
        bytes.Position=0;return bytes;
    }
    public static void Play(bool question) {
        try{(question?choice:complete).Play();}catch(Exception){ /* The island remains usable without an audio device. */ }
    }
}

sealed partial class Island {
    [DllImport("user32.dll",EntryPoint="GetWindowLongW")] static extern int GetStyle(IntPtr h,int index);
    [DllImport("user32.dll",EntryPoint="SetWindowLongW")] static extern int SetStyle(IntPtr h,int index,int flags);
    protected override void OnSourceInitialized(EventArgs e) {
        base.OnSourceInitialized(e);
        var handle=new System.Windows.Interop.WindowInteropHelper(this).Handle;
        SetStyle(handle,-20,GetStyle(handle,-20)|0x08000000|0x80);
    }
    readonly ProgressBar progress=new(){Height=2,Margin=new Thickness(19,0,19,3),VerticalAlignment=VerticalAlignment.Bottom,
        Foreground=Lilac,Background=StyleKit.Color("#30FFFFFF"),BorderThickness=new Thickness(0),Visibility=Visibility.Collapsed};
    void PositionPanel(){
        if(checking){panel.Measure(new Size(286,400));return;}
        panel.Measure(new Size(286,double.PositiveInfinity));
        var visual=System.Windows.PresentationSource.FromVisual(this);
        var bounds=System.Windows.Forms.Screen.FromHandle(new System.Windows.Interop.WindowInteropHelper(this).Handle).WorkingArea;
        var origin=PointToScreen(new Point(0,0));
        double scale=visual?.CompositionTarget?.TransformToDevice.M22??1;
        bool above=(origin.Y-bounds.Top)/scale>=panel.DesiredSize.Height+5;
        popup.Placement=above?PlacementMode.Top:PlacementMode.Bottom;
        popup.VerticalOffset=above?-4:4;popup.HorizontalOffset=(Width-panel.DesiredSize.Width)/2;
        arrow.Text="⌄";popup.IsOpen=true;
    }
    void ShowList(){
        if(IsMouseCaptured||ContextMenu?.IsOpen==true)return;
        autoCard=false;panel.Child=scroll;lastRender="";Render();PositionPanel();
    }
    void HideList(){
        pinned=autoCard=false;popup.IsOpen=false;arrow.Text="⌃";
    }
    void BindTask(FrameworkElement element,Job row){
        bool pressed=false;
        element.MouseLeftButtonDown+=(_,e)=>{pressed=element.CaptureMouse();e.Handled=true;};
        element.LostMouseCapture+=(_,_)=>pressed=false;
        element.MouseLeftButtonUp+=(_,e)=>{
            e.Handled=true;
            if(!pressed)return;
            bool hit=new Rect(element.RenderSize).Contains(e.GetPosition(element));
            pressed=false;element.ReleaseMouseCapture();if(hit)Open(row);
        };
    }
    readonly Dictionary<string,TextBlock> rowClocks=new();
    static string Info(Job row,double now,bool duplicate)=>(duplicate?row.StartedAt+" · ":"")+row.Clock(now)+
        (string.IsNullOrWhiteSpace(row.Model)?"":"  "+row.Model);
    void ShowCard(Job row){
        autoCard=true;
        var color=Status(row);
        var body=new StackPanel{Width=242,Margin=new Thickness(6,4,6,5),Cursor=Cursors.Hand,Background=Brushes.Transparent};
        var top=new DockPanel();
        var phase=Single(row.Label,12,color,true);
        DockPanel.SetDock(phase,Dock.Right);top.Children.Add(phase);
        top.Children.Add(Single(row.ShortName+(string.IsNullOrWhiteSpace(row.Model)?"":"  ·  "+row.Model),12,Muted,true));
        body.Children.Add(top);
        var name=Text(row.DisplayName,14,White,true);name.Margin=new Thickness(0,8,0,9);
        name.MaxHeight=42;name.TextTrimming=TextTrimming.CharacterEllipsis;body.Children.Add(name);
        var foot=new DockPanel();
        var span=Single("用时  "+row.Clock(Monitor.Clock()),11.5,Muted);
        DockPanel.SetDock(span,Dock.Right);foot.Children.Add(span);
        foot.Children.Add(Single("开始  "+row.StartedAt,11.5,Muted));body.Children.Add(foot);
        BindTask(body,row);
        panel.Child=body;PositionPanel();
    }
    void Render(){
        var now=Monitor.Clock();
        var current=activity.Queue.Current;
        var active=Jobs.Where(j=>j.Phase=="running").ToArray();
        var decisions=Jobs.Where(j=>j.Phase=="waiting").ToArray();
        var focus=active.FirstOrDefault();
        bool showTime=false;
        caption.Foreground=White;
        if(Ticks<hintUntil)caption.Text=hint;
        else if(current!=null){caption.Text=current.ShortName+" "+current.Label;caption.Foreground=Status(current);}
        else if(decisions.Length>0){
            caption.Text=decisions.Length==1?decisions[0].ShortName+" "+decisions[0].Label:$"{decisions.Length} 项等你确认";
            caption.Foreground=Amber;
        }else if(focus!=null){
            caption.Text=active.Length>1?$"{active.Length} 项进行中":focus.ShortName+(focus.Clock(now).Length>5?"":" 进行中");
            showTime=true;
        }else caption.Text=Jobs.Count==0?"暂无任务":$"{Jobs.Count} 项未读";
        if(showTime&&active.Length==1&&focus?.Percent is int percent){
            progress.Value=percent;progress.Visibility=Visibility.Visible;
        }else progress.Visibility=Visibility.Collapsed;
        var quota=Prefs.UsageEnabled ? usage.Lowest(now):null;
        if(Prefs.UsageEnabled && Prefs.UsageBadge)quota=Prefs.BadgeMode switch{
            1=>quota!=null&&100-quota.Used<=Prefs.UsageThreshold?quota:null,
            2=>usage.Windows.FirstOrDefault(w=>w.Minutes==10080&&w.Fresh(now)),
            3=>usage.Windows.Where(w=>w.Minutes<10080&&w.Fresh(now)).MinBy(w=>w.Minutes),
            _=>quota};
        if(Prefs.UsageBadge && quota!=null && !showTime && current==null && decisions.Length==0 && Ticks>=hintUntil){
            caption.Text=quota.Label+"余 "+quota.Remaining;caption.Foreground=Mint;
        }
        elapsed.Text=showTime?focus!.Clock(now):"";
        elapsed.Visibility=showTime?Visibility.Visible:Visibility.Collapsed;
        if(autoCard||panel.Child!=scroll||(!popup.IsOpen&&lastRender.Length>0))return;
        var apps=Prefs.Apps.Where(a=>a.Enabled).Select(a=>a.Name).Concat(Jobs.Select(j=>j.App)).Distinct()
            .OrderBy(app=>Jobs.Any(j=>j.App==app&&j.Phase=="waiting")?0:Jobs.Any(j=>j.App==app&&j.Phase=="running")?1:2).ToList();
        var signature="list/"+string.Join("|",apps.Select(app=>app+GroupState(app)+folded.Contains(app)))+
            string.Join("|",Jobs.Select(j=>j.EventKey+j.DisplayName+j.Label+j.Model));
        if(Prefs.UsageEnabled)signature+="|meter/"+quota?.Remaining+string.Join(",",Jobs.Select(j=>stripUsage.Find(j)?.Count.Total));
        if(lastRender==signature){
            foreach(var row in Jobs.Where(j=>j.Phase=="running"))
                if(rowClocks.TryGetValue(row.EventKey,out var text))text.Text=Info(row,now,(bool)text.Tag);
            return;
        }
        rowClocks.Clear();
        lastRender=signature;list.Children.Clear();
        var search=Action("搜索任务与对话  ↗",()=>{HideList();Configure(1);settings?.FocusSearch();});
        search.FontSize=11;search.Padding=new Thickness(7,3,7,3);search.Foreground=Lilac;
        search.Margin=new Thickness(4,0,0,4);list.Children.Add(search);
        if(Prefs.UsageEnabled){
            var button=Action((quota==null?"":quota.Label+"余 "+quota.Remaining+"    ")+"用量中心 ↗",OpenUsage);
            button.Foreground=Mint;button.FontSize=11;button.Padding=new Thickness(7,4,7,4);
            list.Children.Add(button);
        }
        if(apps.Count==0){var empty=Text("暂无任务",12,Muted);empty.Margin=new Thickness(8);list.Children.Add(empty);}
        foreach(var app in apps){
            var items=Jobs.Where(j=>j.App==app).ToList();
            var heading=new DockPanel{Margin=new Thickness(7,5,3,5),LastChildFill=true};
            if(items.Any(j=>j.Result)){
                var clear=Action("清理",()=>{
                    Prefs.ClearFinished(app,Jobs,Monitor.Clock());Save();RefreshJobs();Advance();Render();
                });
                clear.Padding=new Thickness(6,3,6,3);clear.FontSize=11;clear.Foreground=Lilac;
                clear.ToolTip="只隐藏本软件已结束的任务";DockPanel.SetDock(clear,Dock.Right);heading.Children.Add(clear);
            }
            var state=Single(GroupState(app),11,Muted);state.Margin=new Thickness(4,0,4,0);
            DockPanel.SetDock(state,Dock.Right);heading.Children.Add(state);
            var label=Single((items.Count==0?"":folded.Contains(app)?"›   ":"⌄  ")+app,12,White,true);label.MinHeight=23;
            if(items.Count>0){
                label.Cursor=Cursors.Hand;
                label.MouseLeftButtonUp+=(_,e)=>{e.Handled=true;if(!folded.Remove(app))folded.Add(app);Render();};
            }
            heading.Children.Add(label);list.Children.Add(heading);
            if(!folded.Contains(app))foreach(var row in items)list.Children.Add(TaskRow(row,now,items.Count(j=>j.DisplayName==row.DisplayName)>1));
        }
        if(popup.IsOpen)PositionPanel();
    }
    string GroupState(string app){
        var rows=Jobs.Where(j=>j.App==app).ToList();
        if(rows.Count==0){
            var src=Prefs.Apps.FirstOrDefault(a=>a.Name==app);
            var state=src!=null?States.GetValueOrDefault(src.Path,""):"";
            return state.Contains("不可读")||state.Contains("不可用")?"暂不可读":"空闲";
        }
        int waiting=rows.Count(j=>j.Phase=="waiting"),running=rows.Count(j=>j.Phase=="running");
        if(waiting>0)return $"{waiting} 待确认";
        if(running>0)return $"{running} 进行中";
        return $"{rows.Count} 未读";
    }
    Border TaskRow(Job row,double now,bool duplicate) {
        var container=new DockPanel();
        if(row.Phase is "waiting" or "uncertain" || row.Result) {
            var hide=Action("×",()=>Dismiss(row));hide.Padding=new Thickness(5,1,5,1);hide.Margin=new Thickness(5,0,0,0);
            hide.ToolTip="隐藏本轮提醒，不取消原任务";DockPanel.SetDock(hide,Dock.Right);container.Children.Add(hide);
        }
        var column=new StackPanel{Cursor=Cursors.Hand,Background=Brushes.Transparent};
        column.Children.Add(Single(row.DisplayName,12.5,White,true));
        if(duplicate&&row.Project!=null)column.Children.Add(Single(Projects.Short(row.Project),10.5,Muted));
        var line=new DockPanel{Margin=new Thickness(0,4,0,0)};
        var status=Single(row.Label,11,Status(row));DockPanel.SetDock(status,Dock.Right);line.Children.Add(status);
        var time=Single(Info(row,now,duplicate),11,Muted);time.Tag=duplicate;
        rowClocks[row.EventKey]=time;line.Children.Add(time);
        column.Children.Add(line);
        if(Prefs.UsageEnabled && stripUsage.Find(row) is MeterTurn meterRow)
        {
            var link=Single($"{meterRow.Count.Total:N0} Token  ↗",11,Mint);
            link.MouseLeftButtonDown+=(_,e)=>e.Handled=true;
            link.MouseLeftButtonUp+=(_,e)=>{e.Handled=true;OpenUsage();usageCenter?.FocusTurn(meterRow);};
            column.Children.Add(link);
        }
        if(row.Percent is int pct && row.Phase=="running")column.Children.Add(new ProgressBar{Value=pct,Height=3,Margin=new Thickness(0,5,0,0),Foreground=Lilac,Background=Card});
        column.ToolTip=row.DisplayName+"  ·  "+row.App+"  ·  "+Projects.Short(row.Project)+"  ·  "+row.StartedAt;
        BindTask(column,row);container.Children.Add(column);
        var bg=StyleKit.Color("#0FFFFFFF");
        var box=Box(container,bg,9,7);box.Margin=new Thickness(0,0,0,3);
        box.MouseEnter+=(_,_)=>box.Background=Card;box.MouseLeave+=(_,_)=>box.Background=bg;
        return box;
    }
}
