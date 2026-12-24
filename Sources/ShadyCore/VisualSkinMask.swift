import Foundation

/// Pure, fail-closed overlay geometry and pixel protection. The source window
/// itself is never changed. Coordinates use top-origin captured pixels.
public enum VisualSkinMask {
    public struct RGB: Equatable, Sendable {
        public let r:Int,g:Int,b:Int
        public init(_ r:Int,_ g:Int,_ b:Int) { self.r=r;self.g=g;self.b=b }
        public var high:Int { max(r,max(g,b)) }
        public var low:Int { min(r,min(g,b)) }
        public var light:Int { (r+g+b)/3 }
        public var isNativeBlue:Bool { r<=75 && g>=65 && b>=95 && g-r>=30 && b-g>=8 }
        public var isDarkNeutral:Bool { high<=65 && high-low<=20 }
    }
    public struct Disc: Equatable, Sendable {
        public let x:Int,y:Int,radius:Int
        public init(x:Int,y:Int,radius:Int) { self.x=x;self.y=y;self.radius=radius }
    }
    public struct Geometry: Equatable, Sendable {
        public let layout:LiveVisualLayout
        public let left:Disc,right:Disc
        public let libraryStart:Double
        public init(layout:LiveVisualLayout,left:Disc,right:Disc,libraryStart:Double) {
            self.layout=layout;self.left=left;self.right=right;self.libraryStart=libraryStart
        }
    }
    public static func pixel(_ rgba:[UInt8],width:Int,x:Int,y:Int)->RGB {
        let i=(y*width+x)*4
        return RGB(Int(rgba[i]),Int(rgba[i+1]),Int(rgba[i+2]))
    }
    /// Only flat, near-neutral, dark neighborhoods may show opaque artwork.
    /// This protects text strokes, waveform peaks, gridlines, pad colors and
    /// their antialiased boundary. Never infer a text label from its language.
    public static func backgroundSafe(_ rgba:[UInt8],width:Int,height:Int,x:Int,y:Int)->Bool {
        guard width>=5,height>=5,x>=2,y>=2,x<width-2,y<height-2,rgba.count==width*height*4 else { return false }
        let center=pixel(rgba,width:width,x:x,y:y)
        guard center.isDarkNeutral else { return false }
        for dy in [-2,0,2] { for dx in [-2,0,2] {
            let p=pixel(rgba,width:width,x:x+dx,y:y+dy)
            guard p.isDarkNeutral,abs(p.light-center.light)<=12 else { return false }
        }}
        // Adjacent pixels catch narrow label strokes that fall between
        // two-pixel probes (retina UI is sampled at a bounded scale).
        for (dx,dy) in [(-1,0),(1,0),(0,-1),(0,1)] {
            let p=pixel(rgba,width:width,x:x+dx,y:y+dy)
            guard p.isDarkNeutral,abs(p.light-center.light)<=12 else { return false }
        }
        return true
    }
    /// Match two inward-facing, independently visible disc outlines. Estimated
    /// positions are only candidates. Both must have a dark circular edge
    /// contrasted against an inner or outer field; best layout must be unique.
    public static func detectGeometry(_ rgba:[UInt8],width:Int,height:Int)->Geometry? {
        guard width>=640,height>=360,rgba.count==width*height*4 else { return nil }
        func p(_ x:Int,_ y:Int)->RGB? {
            guard x>=0,x<width,y>=0,y<height else { return nil }
            return pixel(rgba,width:width,x:x,y:y)
        }
        func ringScore(_ disc:Disc)->Int {
            var hits=0
            for i in 0..<24 {
                let angle=Double(i)*Double.pi/12
                func at(_ multiplier:Double)->RGB? {
                    let dx=Int((cos(angle)*Double(disc.radius)*multiplier).rounded())
                    let dy=Int((sin(angle)*Double(disc.radius)*multiplier).rounded())
                    return p(disc.x+dx,disc.y+dy)
                }
                guard let edge=at(0.94),let outside=at(1.12),let inside=at(0.72) else { continue }
                if edge.high<=80 && (outside.light>=edge.light+8 || inside.light>=edge.light+24) { hits+=1 }
            }
            return hits
        }
        var matches:[(Geometry,Int)]=[]
        for layout in LiveVisualLayout.allCases {
            let centerX:Double
            let centerY:Double
            let radius:Double
            let library:Double
            switch layout {
            case .extended: centerX=0.420;centerY=0.165;radius=0.048;library=0.58
            case .vertical: centerX=0.316;centerY=0.278;radius=0.052;library=0.47
            case .horizontal: centerX=0.250;centerY=0.278;radius=0.052;library=0.47
            }
            var best:(Geometry,Int)?
            for xo in [-0.008,0.0,0.008] {
                for yo in [-0.020,-0.010,0.0,0.010,0.020] {
                    for scale in [0.92,1.0,1.08] {
                        let leftX=Int((centerX+xo)*Double(width))
                        let rightX=width-leftX
                        let y=Int((centerY+yo)*Double(height))
                        let r=Int(radius*scale*Double(width))
                        guard r>=18 else { continue }
                        let a=Disc(x:leftX,y:y,radius:r)
                        let b=Disc(x:rightX,y:y,radius:r)
                        let l=ringScore(a),rr=ringScore(b)
                        guard l>=13,rr>=13 else { continue }
                        let score=l+rr
                        if best==nil || score>(best?.1 ?? 0) {
                            best=(Geometry(layout:layout,left:a,right:b,libraryStart:library),score)
                        }
                    }
                }
            }
            if let best { matches.append(best) }
        }
        let sorted=matches.sorted{$0.1>$1.1}
        guard let first=sorted.first,sorted.count==1 || first.1-sorted[1].1>=5 else { return nil }
        return first.0
    }
    /// A broad horizontal row of stock blue is a selection bar, not a blue
    /// key label or one DJ's cue marker. Foreground white text stays unchanged.
    public static func selectedRows(_ rgba:[UInt8],width:Int,height:Int,libraryStart:Double)->Set<Int> {
        guard width>=640,height>=360,rgba.count==width*height*4,
              libraryStart>=0.35,libraryStart<=0.80 else { return [] }
        let start=Int(Double(height)*libraryStart)
        let x0=Int(Double(width)*0.22),x1=Int(Double(width)*0.97)
        var rows=Set<Int>()
        for y in start..<(height-12) {
            var total=0,blue=0
            for x in stride(from:x0,to:x1,by:5) {
                total+=1
                if pixel(rgba,width:width,x:x,y:y).isNativeBlue { blue+=1 }
            }
            if total>0,Double(blue)/Double(total)>=0.60 { rows.insert(y) }
        }
        // One isolated scanline cannot authorize a row. Require neighbors.
        return Set(rows.filter{rows.contains($0-1) && rows.contains($0+1)})
    }
    /// Recolor only recognized *stock* blue in verified deck outline/toolbar
    /// and transport regions or a broad library selection row. Never recolor
    /// a waveform, key cell, hot cue pad, artwork, or arbitrary blue text.
    public static func themeAllowed(x:Int,y:Int,width:Int,height:Int,geometry:Geometry?,selectedRows:Set<Int>)->Bool {
        let nx=Double(x)/Double(width),ny=Double(y)/Double(height)
        if selectedRows.contains(y) { return nx>=0.18 && nx<=0.99 }
        // Toolbar buttons, not the Serato logo.
        guard let geometry else { return false }
        if (0.045...0.075).contains(ny) { return nx<0.245 }
        let disc=nx<0.5 ? geometry.left : geometry.right
        let r=Double(disc.radius)/Double(height)
        let midY=Double(disc.y)/Double(height)
        let top=max(0.075,midY-r*1.07),bottom=midY+r*1.13
        guard ny>=top-0.006,ny<=bottom+0.006 else { return false }
        if abs(ny-top)<=0.006 || abs(ny-bottom)<=0.006 { return true }
        if nx<0.035 || nx>0.965 || abs(nx-0.5)<=0.004 { return true }
        let centers=geometry.layout.syncCenters
        let sync=nx<0.5 ? centers.left:centers.right
        let play=sync+geometry.layout.playOffset
        return abs(nx-play)<=0.026 && abs(ny-(1.0-0.842))<=0.024 && geometry.layout == .extended
    }
    /// Bounds artwork to the platter's outer annulus. The live center display
    /// and pointer are always exposed. Artwork never extends onto controls.
    public static func platterPoint(x:Int,y:Int,disc:Disc)->(u:Double,v:Double)? {
        guard disc.radius>0 else { return nil }
        let dx=Double(x-disc.x)/Double(disc.radius),dy=Double(y-disc.y)/Double(disc.radius)
        let r2=dx*dx+dy*dy
        guard r2>=0.73*0.73,r2<=1 else { return nil }
        return ((dx+1)/2,(dy+1)/2)
    }
    /// Separate ceiling for changing waveforms/scrolling lists. Even a stale
    /// mask for a fraction of a second cannot hide incoming content.
    public static func strength(y:Int,height:Int,geometry:Geometry?,upper:Double,lower:Double)->Double {
        let ny=Double(y)/Double(max(1,height))
        guard ny>=0.078,ny<=0.970 else { return 0 }
        guard let geometry else { return min(0.12,max(0,ny<0.55 ? upper:lower)) }
        if ny>=geometry.libraryStart { return min(0.20,max(0,lower)) }
        let edge=Double(geometry.left.y+geometry.left.radius)/Double(height)
        if ny>edge+0.01 { return min(0.20,max(0,upper)) }
        return min(0.50,max(0,upper))
    }
}
