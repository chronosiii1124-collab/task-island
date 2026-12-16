// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import AppKit

enum Artwork {
    static func draw(res:Int) -> NSImage {
        let size=NSSize(width:res,height:res)
        let image=NSImage(size:size)
        image.lockFocus()
        defer {image.unlockFocus()}
        let ctx=NSGraphicsContext.current!.cgContext
        ctx.interpolationQuality = .high
        let k=CGFloat(res)/128.0
        ctx.scaleBy(x:k,y:k)
        let tile=NSBezierPath(roundedRect:NSRect(x:10,y:10,width:108,height:108),xRadius:25,yRadius:25)
        let gradient=NSGradient(starting:NSColor(srgbRed:0.18,green:0.18,blue:0.265,alpha:1),ending:NSColor(srgbRed:0.035,green:0.04,blue:0.067,alpha:1))!
        gradient.draw(in:tile,angle:-90)
        let colors=[0x91ddff,0x88a6ff,0xa893ff,0xdfabff,0xf6cbff]
        for i in 0..<5 {
            let h=CGFloat([20,44,63,37,19][i])
            let color=colors[i]
            NSColor(srgbRed:CGFloat(color>>16)/255,green:CGFloat(color>>8 & 255)/255,blue:CGFloat(color & 255)/255,alpha:1).setFill()
            NSBezierPath(roundedRect:NSRect(x:CGFloat(31+i*14),y:64-h/2,width:10,height:h),xRadius:5,yRadius:5).fill()
        }
        return image
    }
}
