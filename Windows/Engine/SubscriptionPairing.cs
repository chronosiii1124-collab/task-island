using System;
using System.Threading.Tasks;

namespace TaskIsland;

// Each confirmation belongs to a single local credential and a single visible test.
internal sealed class SubscriptionPairing(bool wx,IBarkVault vault,Preferences config) {
    Guid? accepted;
    int revision;
    public bool Testing {get;private set;}
    public bool CanConfirm=>!Testing && accepted!=null;
    public bool Active=>(wx?config.WxBinding:config.NtfyBinding)!=null;
    public void Reset(){revision++;accepted=null;}
    public bool Stored()=>vault.Read()!=null;
    public string Existing()=>vault.Read()?.Key??"";
    void Set(Guid? value){
        if(wx)config.WxBinding=value;else config.NtfyBinding=value;
    }
    public void Remove(){
        Reset();Set(null);vault.Remove();
    }
    public bool Confirm(){
        var id=accepted;Reset();
        if(id==null||Testing||vault.Read()?.Binding!=id)return false;
        Set(id);return true;
    }
    public async Task<bool> Test(string key,Action save,Func<bool,string,string,Task<bool>> send){
        if(Testing)throw new InvalidOperationException();
        Reset();
        if(key.Length==0)key=Existing();
        if(!Channels.Valid(wx,key))throw new ArgumentException(nameof(key));
        Guid id=Guid.NewGuid();int token=revision;
        vault.Put(id,key);Set(null);save();
        Testing=true;
        try{
            bool sent=await send(wx,key,"任务岛 · 锁屏测试 "+DateTime.Now.ToString("HH:mm:ss"));
            if(token!=revision||!sent||vault.Read()?.Binding!=id)return false;
            accepted=id;return true;
        }finally{Testing=false;}
    }
}
