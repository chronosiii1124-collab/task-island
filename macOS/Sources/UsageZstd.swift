// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

// Local library only. No subprocess, shell PATH, sidecar extraction or uncompressed files.
// No link-time dependency on non-system libraries for Macs without Zstandard.
private final class UsageZstdLibrary {
    typealias Create = @convention(c) () -> OpaquePointer?
    typealias Operation = @convention(c) (OpaquePointer) -> Int
    typealias SetParameter = @convention(c) (OpaquePointer,Int32,Int32) -> Int
    typealias Read = @convention(c) (OpaquePointer,UnsafeMutableRawPointer,UnsafeMutableRawPointer) -> Int
    typealias IsError = @convention(c) (Int) -> UInt32
    let create:Create,release:Operation,start:Operation,limit:SetParameter,read:Read,failed:IsError
    private let handle:UnsafeMutableRawPointer
    static let shared:UsageZstdLibrary? = {
        #if arch(arm64)
        let roots=["/opt/homebrew","/usr/local"]
        #else
        let roots=["/usr/local","/opt/homebrew"]
        #endif
        for root in roots {
            for relative in ["/opt/zstd/lib/libzstd.1.dylib","/lib/libzstd.1.dylib"] {
                let file=URL(fileURLWithPath:root+relative).resolvingSymlinksInPath()
                guard file.path.hasPrefix(root+"/Cellar/zstd/") || file.path.hasPrefix(root+"/lib/libzstd.") else{continue}
                var st=stat()
                guard lstat(file.path,&st)==0,st.st_mode & S_IFMT==S_IFREG,st.st_mode & 0o002==0,
                      st.st_uid==0 || st.st_uid==getuid() else{continue}
                if let lib=UsageZstdLibrary(file.path){return lib}
            }
        }
        return nil
    }()
    private init?(_ path:String) {
        guard let library=dlopen(path,RTLD_LOCAL|RTLD_NOW) else{return nil}
        guard let a=dlsym(library,"ZSTD_createDStream"),let b=dlsym(library,"ZSTD_freeDStream"),
              let c=dlsym(library,"ZSTD_initDStream"),let d=dlsym(library,"ZSTD_DCtx_setParameter"),
              let e=dlsym(library,"ZSTD_decompressStream"),let f=dlsym(library,"ZSTD_isError") else{
            dlclose(library);return nil
        }
        handle=library
        create=unsafeBitCast(a,to:Create.self);release=unsafeBitCast(b,to:Operation.self)
        start=unsafeBitCast(c,to:Operation.self);limit=unsafeBitCast(d,to:SetParameter.self)
        read=unsafeBitCast(e,to:Read.self);failed=unsafeBitCast(f,to:IsError.self)
    }
    deinit {dlclose(handle)}
}

// At most one active decoder, with a 32 MiB window limit. Keep it between utility
// queue slices, and commit only validated complete archives to the usage database.
final class UsageArchive {
    static var supported:Bool {UsageZstdLibrary.shared != nil}
    let source:UsageSource, size:UInt64, inode:UInt64, modified:Double
    private let lib:UsageZstdLibrary, decoder:OpaquePointer
    private var buffer=Data(),position=0
    private var filePosition:UInt64=0
    private var last=1
    private(set) var done=false
    var cursor=UsageCursor(),batch=UsageBatch()
    var pending=Data(),logical:UInt64=0
    private var seen=Set<String>()
    func new(_ key:String)->Bool {seen.insert(key).inserted}

    init(_ source:UsageSource,size:UInt64,inode:UInt64,modified:Double)throws {
        guard size>0,let library=UsageZstdLibrary.shared,let stream=library.create() else{throw UsageError.invalidFile}
        // ZSTD_d_windowLogMax = 100 in zstd.h
        guard library.failed(library.start(stream))==0,library.failed(library.limit(stream,100,25))==0 else{
            _=library.release(stream);throw UsageError.invalidFile
        }
        self.source=source;self.size=size;self.inode=inode;self.modified=modified
        lib=library;decoder=stream
    }
    deinit {_=lib.release(decoder)}

    func read(_ file:FileHandle,maximum:Int,cancellation:()->Bool,consume:(Data)throws->Void)throws->Int {
        var produced=0
        try file.seek(toOffset:filePosition)
        while produced<maximum && !done {
            if cancellation(){throw UsageError.interrupted}
            if position==buffer.count && filePosition<size {
                guard let data=try file.read(upToCount:Int(min(size-filePosition,128*1024))),!data.isEmpty else{throw UsageError.invalidFile}
                buffer=data;position=0;filePosition+=UInt64(data.count)
            }
            let capacity=min(maximum-produced,128*1024)
            var out=Data(count:capacity)
            var consumed=position,written=0
            last=buffer.withUnsafeBytes { input in
                out.withUnsafeMutableBytes { output in
                    // The C ABI for both ZSTD buffers is three machine words (ptr, size, pos).
                    var src=(UInt(bitPattern:input.baseAddress),UInt(input.count),UInt(position))
                    var dst=(UInt(bitPattern:output.baseAddress),UInt(output.count),UInt(0))
                    let result=withUnsafeMutableBytes(of:&src){s in
                        withUnsafeMutableBytes(of:&dst){d in
                            lib.read(decoder,d.baseAddress!,s.baseAddress!)
                        }
                    }
                    consumed=Int(src.2);written=Int(dst.2)
                    return result
                }
            }
            guard lib.failed(last)==0,consumed>=position,consumed<=buffer.count,written<=capacity,
                  written>0 || consumed>position else {throw UsageError.invalidFile}
            position=consumed
            if written>0 {
                out.count=written
                try consume(out)
                produced+=written
            }
            done=last==0 && position==buffer.count && filePosition==size
        }
        return produced
    }
}
