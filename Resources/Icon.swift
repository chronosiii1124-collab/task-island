// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
@main struct Icon {
    static func main() throws {
        let folder=URL(fileURLWithPath:CommandLine.arguments[1])
        func png(_ image:NSImage, _ file:URL) throws {
            let rep=NSBitmapImageRep(data:image.tiffRepresentation!)!
            try rep.representation(using:.png,properties:[:])!.write(to:file)
        }
        let icon=folder.appendingPathComponent("TaskPet.iconset")
        try FileManager.default.createDirectory(at:icon,withIntermediateDirectories:true)
        func chunk(_ type:String,_ data:Data) -> Data {
            var length=UInt32(data.count+8).bigEndian
            return Data(type.utf8)+withUnsafeBytes(of:&length){Data($0)}+data
        }
        var container=Data()
        let codes=["icp4","ic11","icp5","ic12","ic07","ic13","ic08","ic14","ic09","ic10"]
        var n=0
        for size in [16,32,128,256,512] {
            for scale in [1,2] {
                let file="icon_\(size)x\(size)"+(scale==1 ? "" : "@2x")+".png"
                try png(Artwork.draw(res:size*scale),icon.appendingPathComponent(file))
                container.append(chunk(codes[n],try Data(contentsOf:icon.appendingPathComponent(file))))
                n+=1
            }
        }
        try chunk("icns",container).write(to:folder.appendingPathComponent("TaskPet.icns"))
    }
}
