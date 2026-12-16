// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import AppKit
import CoreImage

func qr(_ text:String) -> NSImage? {
    // The packaged image contains only the public App Store URL. Use Core Image if it is missing.
    guard text==BarkPush.download else {return nil}
    if let path=Bundle.main.url(forResource:"BarkStore",withExtension:"png"),
       let image=NSImage(contentsOf:path) {return image}
    guard let filter=CIFilter(name:"CIQRCodeGenerator") else { return nil }
    filter.setValue(Data(text.utf8),forKey:"inputMessage")
    filter.setValue("M",forKey:"inputCorrectionLevel")
    guard let raw=filter.outputImage else { return nil }
    let code=raw.transformed(by:CGAffineTransform(scaleX:8,y:8))
    let context=CIContext(options:[.useSoftwareRenderer:true,.cacheIntermediates:false])
    guard let image=context.createCGImage(code,from:code.extent) else {return nil}
    return NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))
}
