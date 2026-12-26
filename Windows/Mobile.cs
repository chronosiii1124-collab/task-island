using System;
using System.Linq;
using System.IO;
using System.Net;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using QRCoder;
using static TaskIsland.StyleKit;
namespace TaskIsland;
sealed partial class Island {
    internal Board? board;
    internal void StopBoard(){board?.Dispose();board=null;}
    internal string BoardPage()=>Board.Page(Jobs.ToArray(),Monitor.Clock());
    internal static BarkVault StoreFor(bool wx)=>new(wx?"WxPusher":"ntfy");
    async void ExtraNotify(Job row){
        if(Prefs.Opened(row)||Channels.Notice(row) is not string text)return;
        foreach(bool wx in new[]{false,true}){
            if((wx?Prefs.WxBinding:Prefs.NtfyBinding) is not Guid id)continue;
            try{
                if(StoreFor(wx).Read() is {} saved && saved.Binding==id && !await Channels.Send(wx,saved.Key,text))Hint((wx?"WxPusher":"ntfy")+" 未确认送达");
            }catch(Exception){Hint("手机凭据不可读");}
        }
    }
}
sealed partial class Options {
    static void Draw(Image image,string value){
        using var qr=QRCodeGenerator.GenerateQrCode(value,QRCodeGenerator.ECCLevel.M);
        using var png=new PngByteQRCode(qr);
        using var bytes=new MemoryStream(png.GetGraphic(6));
        var bitmap=new BitmapImage();bitmap.BeginInit();bitmap.CacheOption=BitmapCacheOption.OnLoad;bitmap.StreamSource=bytes;bitmap.EndInit();bitmap.Freeze();
        image.Source=bitmap;
    }
    void MoreChannels(){
        var lan=Section(page,"局域网 · 只读看板");
        lan.Children.Add(Note("仅在可信 Wi-Fi 开启。扫码查看软件名、开始时间和状态，可点选跟进。局域网 HTTP 未加密，链接持有者可看，30 分钟失效。"));
        var qr=new Image{MaxHeight=210};
        var net=Board.Addresses();
        var list=new ComboBox{Width=145,ItemsSource=net,SelectedIndex=0};
        var state=Note(host.board?.Active==true?"已开启，重新生成会使旧链接失效":"未开启");
        lan.Children.Add(Line(list,Action("启动并扫码",()=>{
            host.StopBoard();qr.Source=null;
            if(list.SelectedItem is not IPAddress ip){state.Text="未找到可用的局域网 IPv4";return;}
            try{
                host.board=new Board(ip,()=>host.Dispatcher.InvokeAsync(host.BoardPage).Task);
                Draw(qr,host.board.Url);state.Text="有效至 "+DateTime.Now.AddMinutes(30).ToString("HH:mm");
            }catch(Exception){host.StopBoard();state.Text="无法启动，请检查网络与防火墙";}
        }),Action("关闭看板",()=>{host.StopBoard();state.Text="已关闭";qr.Source=null;})));
        lan.Children.Add(state);lan.Children.Add(qr);
        Channel(false);Channel(true);
    }
    void Channel(bool wx){
        var box=Section(page,wx?"WxPusher · 微信 / 客户端":"ntfy · Android / iPhone");
        var vault=Island.StoreFor(wx);
        Guid? Binding()=>wx?Config.WxBinding:Config.NtfyBinding;
        void Enable(Guid? id){if(wx)Config.WxBinding=id;else Config.NtfyBinding=id;host.Save();}
        var status=Note(Binding()!=null?"自动提醒已开启":"未开启");
        var key=new PasswordBox{MaxLength=wx?164:64,Padding=new Thickness(5)};
        var qr=new Image{MaxHeight=205};
        var confirm=Action("锁屏收到后开启",()=>{});
        Guid? accepted=null;
        confirm.IsEnabled=false;
        confirm.Click+=(_,_)=>{
            try{if(accepted!=null&&vault.Read()?.Binding==accepted){Enable(accepted);status.Text="自动提醒已开启";confirm.IsEnabled=false;qr.Source=null;}}
            catch(Exception){status.Text="无法验证绑定";}
        };
        box.Children.Add(Note(wx?"在 WxPusher 获取 SPT 码后粘贴。":"生成随机订阅名，Android 扫码订阅，iPhone 扫码复制文字后在 ntfy 中订阅。也可输入已有订阅名（12–64 位）。请保密。"));
        box.Children.Add(Note("测试及开启后向对应第三方服务发送订阅凭据和固定状态文字，不含项目名或对话。凭据保存在 Windows 凭据管理器。"));
        box.Children.Add(key);
        void Reset(){accepted=null;confirm.IsEnabled=false;qr.Source=null;}
        key.PasswordChanged+=(_,_)=>Reset();
        if(wx)box.Children.Add(Action("获取 SPT 说明",()=>ShowExternal("https://wxpusher.zjiecode.com/docs/spt.html")));
        else{
            void Code(bool ios){
                try{
                    if(key.Password.Length==0)key.Password=vault.Read()?.Key??Guid.NewGuid().ToString("N");
                    if(!Channels.Valid(false,key.Password)){status.Text="订阅名格式不正确";return;}
                    Draw(qr,(ios?"":"ntfy://ntfy.sh/")+key.Password);
                }catch(Exception){status.Text="生成失败";}
            }
            box.Children.Add(Line(Action("Android 扫码",()=>Code(false)),Action("iPhone 扫码",()=>Code(true)),Action("新订阅名",()=>key.Password=Guid.NewGuid().ToString("N")),Action("收起",()=>qr.Source=null)));
        }
        box.Children.Add(qr);
        box.Children.Add(Line(Action("保存并测试",async()=>{
            Reset();
            try{
                var secret=key.Password.Length>0?key.Password:vault.Read()?.Key??"";
                if(!Channels.Valid(wx,secret)){status.Text="请输入有效绑定码";return;}
                var id=Guid.NewGuid();vault.Put(id,secret);Enable(null);key.Clear();status.Text="正在测试，自动提醒暂停";
                bool sent=await Channels.Send(wx,secret,"任务岛 · 锁屏测试 "+DateTime.Now.ToString("HH:mm:ss"));
                if(vault.Read()?.Binding!=id||key.Password.Length>0)return;
                status.Text=sent?"服务已受理，请核对锁屏":"服务未确认，请检查网络和绑定";
                if(sent){accepted=id;confirm.IsEnabled=true;}
            }catch(Exception){status.Text="请检查 Windows 凭据管理器";}
        }),confirm,Action("停用并移除",()=>{
            Enable(null);Reset();key.Clear();
            try{vault.Remove();status.Text="已移除";}catch(Exception){status.Text="已停用，凭据移除失败";}
        })));box.Children.Add(status);
    }
}
