import Foundation
import AppKit

// 任务岛配对串均为短 ASCII。QR version 4-L，单个 RS 块，掩码 0。
enum PairCode {
    static func multiply(_ value:Int,_ other:Int)->Int{
        var x=value,y=other,z=0
        while y>0{
            if y&1==1 { z ^= x }
            x <<= 1
            if x>=256 { x ^= 0x11d }
            y >>= 1
        }
        return z
    }
    static func payload(_ text:String)->[Int]? {
        let bytes=Array(text.utf8)
        guard bytes.count<=78,bytes.allSatisfy({$0<128}) else {return nil}
        var words=[0x40 | bytes.count>>4]
        var previous=(bytes.count&15)<<4
        for b in bytes {
            words.append(previous | Int(b>>4))
            previous=Int(b&15)<<4
        }
        words.append(previous)
        var pad=236
        while words.count<80 { words.append(pad);pad ^= 236 ^ 17 }
        var poly=[1], exp=1
        for _ in 0..<20 {
            var next=[Int](repeating:0,count:poly.count+1)
            for (i,a) in poly.enumerated() {
                next[i] ^= a;next[i+1] ^= multiply(a,exp)
            }
            poly=next
            exp=multiply(exp,2)
        }
        var parity=[Int](repeating:0,count:20)
        for v in words {
            let multiplier=v ^ parity.removeFirst()
            parity.append(0)
            for j in 0..<20 {parity[j] ^= multiply(poly[j+1],multiplier)}
        }
        return words+parity
    }
    static func modules(_ text:String)->[[Bool]]? {
        guard let bytes=payload(text) else {return nil}
        let n=33
        var m=[[Int]](repeating:[Int](repeating:-1,count:n),count:n)
        func paint(_ x:Int,_ y:Int,_ dark:Bool){
            if x>=0 && x<n && y>=0 && y<n {m[y][x]=dark ? 1 : 0}
        }
        for i in 0..<n {paint(i,6,i%2==0);paint(6,i,i%2==0)}
        for (cx,cy) in [(3,3),(29,3),(3,29),(26,26)] {
            for x in -4...4 {for y in -4...4 {
                let r=max(abs(x),abs(y))
                if cx != 26 {paint(cx+x,cy+y,r<2 || r==3)}
                else if r<=2 {paint(cx+x,cy+y,r != 1)}
            }}
        }
        let format=0x77c4
        for i in 0..<15 {
            let dark=(format>>i)&1==1
            paint(8,i<6 ? i : (i<8 ? i+1 : n-15+i),dark)
            paint(i<8 ? n-1-i : (i==8 ? 7 : 14-i),8,dark)
        }
        paint(8,n-8,true)
        var col=n-1,up=true,bit=0
        while col>0 {
            if col==6 {col-=1}
            for row in 0..<n {
                let y=up ? n-1-row : row
                for x in [col,col-1] where m[y][x]<0 {
                    let one=bit<800 && (bytes[bit/8]>>(7-bit%8))&1==1
                    paint(x,y,one != ((x+y)%2==0))
                    bit+=1
                }
            }
            col-=2;up.toggle()
        }
        guard bit==807 else {return nil}
        return m.map{$0.map{$0==1}}
    }
    static func image(_ text:String)->NSImage? {
        guard let cells=modules(text) else {return nil}
        let size=NSSize(width:246,height:246)
        let image=NSImage(size:size)
        image.lockFocus()
        defer {image.unlockFocus()}
        NSColor.white.setFill();NSRect(origin:.zero,size:size).fill()
        NSColor.black.setFill()
        for (y,line) in cells.enumerated() {
            for (x,dark) in line.enumerated() where dark {
                NSRect(x:6*(4+x),y:6*(36-y),width:6,height:6).fill()
            }
        }
        return image
    }
}
