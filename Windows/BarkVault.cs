using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace TaskIsland;

// Current Windows user, this computer only. The credential blob holds a 16-byte
// random binding identifier followed by the validated ASCII device key.
sealed class BarkVault : IBarkVault {
    readonly string Target;
    public BarkVault(string channel="Bark"){Target="LWQ.TaskIsland.Windows.Pilot/"+channel;}
    const uint Generic = 1, LocalMachine = 2;
    const int NotFound = 1168;

    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    struct Credential {
        public uint Flags, Type;
        public string? TargetName, Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist, AttributeCount;
        public IntPtr Attributes;
        public string? TargetAlias, UserName;
    }

    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    static extern bool CredWriteW([In] ref Credential credential, uint flags);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    static extern bool CredReadW(string target, uint type, uint flags, out IntPtr credential);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    static extern bool CredDeleteW(string target, uint type, uint flags);
    [DllImport("advapi32.dll", ExactSpelling=true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    static extern void CredFree(IntPtr ptr);

    public void Put(Guid binding,string key) {
        var bytes = new byte[16+key.Length];
        binding.TryWriteBytes(bytes);
        Encoding.ASCII.GetBytes(key,bytes.AsSpan(16));
        var pinned = GCHandle.Alloc(bytes,GCHandleType.Pinned);
        try {
            var entry = new Credential {
                Type = Generic, TargetName = Target, UserName = "Bark", Persist = LocalMachine,
                CredentialBlobSize = (uint)bytes.Length, CredentialBlob = pinned.AddrOfPinnedObject()
            };
            if (!CredWriteW(ref entry,0)) throw new Win32Exception(Marshal.GetLastPInvokeError());
        } finally {
            CryptographicOperations.ZeroMemory(bytes);
            pinned.Free();
        }
    }

    public (Guid Binding,string Key)? Read() {
        if (!CredReadW(Target,Generic,0,out var ptr)) {
            int error=Marshal.GetLastPInvokeError();
            if (error==NotFound) return null;
            throw new Win32Exception(error);
        }
        try {
            var entry = Marshal.PtrToStructure<Credential>(ptr);
            if (entry.CredentialBlob==IntPtr.Zero || entry.CredentialBlobSize is < 28 or > 180)
                return null;
            var bytes=new byte[entry.CredentialBlobSize];
            try {
                Marshal.Copy(entry.CredentialBlob,bytes,0,bytes.Length);
                return (new Guid(bytes.AsSpan(0,16)), Encoding.ASCII.GetString(bytes.AsSpan(16)));
            } finally { CryptographicOperations.ZeroMemory(bytes); }
        } finally { CredFree(ptr); }
    }

    public void Remove() {
        if (!CredDeleteW(Target,Generic,0)) {
            int error=Marshal.GetLastPInvokeError();
            if (error!=NotFound) throw new Win32Exception(error);
        }
    }
}
