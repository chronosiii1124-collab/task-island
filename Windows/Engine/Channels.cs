using System;
using System.Linq;
using System.Net.Http;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
namespace TaskIsland;
static class Channels {
    static readonly HttpClient http=new(new HttpClientHandler{AllowAutoRedirect=false,UseCookies=false}){Timeout=TimeSpan.FromSeconds(12),MaxResponseContentBufferSize=65536};
    public static bool Valid(bool wx,string key)=>Regex.IsMatch(key,wx?@"\ASPT_[a-zA-Z0-9_-]{8,160}\z":@"\A[a-zA-Z0-9_-]{12,64}\z");
    public static string? Notice(Job j)=>j.Local||!Supported.Names.Contains(j.App)||(!j.Result&&j.Phase!="waiting")?null:j.App+" · "+j.Label;
    public static async Task<bool> Send(bool wx,string key,string message,HttpClient? client=null){
        if(!Valid(wx,key))return false;
        try{
            using var r=wx?await (client??http).PostAsJsonAsync("https://wxpusher.zjiecode.com/api/send/message/simple-push",new{spt=key,summary="任务岛",content=message,contentType=1}):
                await (client??http).PostAsJsonAsync("https://ntfy.sh/",new{topic=key,title="任务岛",message,priority=4});
            if(!r.IsSuccessStatusCode)return false;
            using var doc=JsonDocument.Parse(await r.Content.ReadAsByteArrayAsync());
            var p=doc.RootElement;
            if(!wx)return p.GetProperty("event").GetString()=="message"&&p.GetProperty("topic").GetString()==key&&p.GetProperty("time").GetInt64()>0&&!string.IsNullOrEmpty(p.GetProperty("id").GetString());
            if(p.GetProperty("code").GetInt32()!=1000||p.TryGetProperty("success",out var ok)&&!ok.GetBoolean())return false;
            return !p.TryGetProperty("data",out var data)||data.ValueKind!=JsonValueKind.Array||data.GetArrayLength()>0&&data.EnumerateArray().All(d=>d.GetProperty("code").GetInt32()==1000);
        }catch(Exception){return false;}
    }
}
