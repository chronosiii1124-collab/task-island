using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;

namespace TaskIsland;

sealed partial class Island {
    public bool IsChecking=>checking;
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)]
    static extern int sqlite3_libversion_number();

    // Never use a live profile or read an AI window during the on-device smoke test.
    internal static int CheckStartup(){
        try {
            var app=new Application{ShutdownMode=ShutdownMode.OnExplicitShutdown};
            try {
                SmokeCheck(out int code,checkHandle:true);
                return code;
            } finally {app.Shutdown();}
        } catch (Exception) {return 10;}
    }

    static string SmokeCheck(out int code,bool checkHandle){
        code=11;
        string stage="Windows 运行库";
        Island? test=null;
        Options? setup=null;
        try{
            if(!Environment.Is64BitProcess||sqlite3_libversion_number()<3000000)throw new InvalidDataException();
            code=12;stage="内置识别规则";
            if(!Supported.ValidRules(Rules.Default))throw new InvalidDataException();
            code=13;stage="悬浮条";
            test=new Island(true);
            if(test.Phone.Enabled || test.Prefs.Apps.Count!=0)throw new InvalidDataException();
            test.Prefs.Sound=false;
            // In standalone diagnostics also create an invisible native WPF window.
            if(checkHandle && new System.Windows.Interop.WindowInteropHelper(test).EnsureHandle()==IntPtr.Zero)
                throw new InvalidOperationException();
            code=14;stage="首次配置";
            var welcome=new Welcome(test);
            try{welcome.VerifyLayout();}finally{welcome.Close();}
            stage="四个设置页";
            setup=new Options(test,0);
            foreach(var tab in new[]{0,1,2,3,2,0,3,1}){
                setup.Go(tab);
                var root=(FrameworkElement)setup.Content;
                root.Measure(new Size(634,390));root.Arrange(new Rect(0,0,634,390));root.UpdateLayout();
            }
            stage="用量中心";
            var reports=new UsageCenter(test);
            try{reports.VerifyViews();}finally{reports.Close();}
            code=15;stage="模拟任务与超时";
            double now=Monitor.Clock()+1;
            var a=new Job("local-1","Codex","示例对话","running",now,now,Turn:true);
            var b=new Job("local-2","DeepSeek Harness","示例对话","running",now,now,Turn:true);
            test.activity.Update(test.Prefs,[a,b],now);
            test.ShowList();
            if(test.Jobs.Count!=2 || test.list.Children.Count<4)throw new InvalidDataException();
            if(test.Width!=234 || test.Height!=40 || test.panel.DesiredSize.Width!=408 ||
               test.panel.DesiredSize.Height<=test.Height || test.panel.Child!=test.expandedBody ||
               !WakeName.EndsWith("_b"+Build.Split('.')[^1],StringComparison.Ordinal))throw new InvalidDataException();
            test.HideList();
            test.ShowList();
            if(test.panel.Child!=test.expandedBody || test.list.Children.Count<4)throw new InvalidDataException();
            var done=a with {Phase="done",Updated=now+1};
            var pending=b with {Phase="waiting",Updated=now+2};
            var events=test.activity.Update(test.Prefs,[done,pending],now+2);
            if(events.Count!=2)throw new InvalidDataException();
            foreach(var t in new[]{0,7}){
                if(!test.activity.Queue.Advance(test.Jobs,t))throw new InvalidDataException();
                var current=test.activity.Queue.Current!;
                test.ShowCard(current);
                if(!test.autoCard || test.panel.Child is not StackPanel card ||
                    (card.Orientation==Orientation.Horizontal)!=(current.Phase=="done"))throw new InvalidDataException();
            }
            test.activity.Queue.Advance(test.Jobs,15);
            if(test.activity.Queue.Current!=null)throw new InvalidDataException();
            code=16;stage="进度文字与切页";
            setup.CheckProgress(now);
            code=17;stage="三类搜索入口";
            setup.CheckSearch();
            code=0;
            return "自检通过。已检查 SQLite、规则、四个设置页、三类搜索入口、进度文字与两条模拟提醒。配置读写请使用「检查存储」。\n\n未读取真实对话、操作其他软件或发送手机消息。实际跳转和锁屏送达需单独试用。";
        } catch(Exception ex) {
            return $"自检未通过 · {stage}\n{ex.GetType().Name}\n请记录此步骤与 Windows 版本，不需要提供会话或设备码。";
        } finally {
            setup?.Close();
            if(test!=null){test.tray.Dispose();test.Close();}
        }
    }
}
