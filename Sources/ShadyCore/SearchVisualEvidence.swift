import Foundation

/// Pure geometry for Serato 4.0.0 library toolbar. It does not act on a
/// screenshot: the strict path requires all four localized controls.
/// The alternate History + All path is only a candidate until its scope,
/// actual magnifier and edit border are independently verified from pixels.
public enum SearchVisualEvidence {
    public struct Token: Equatable {
        public let text: String
        public let rect: CGRect  // top-origin image pixels
        public init(_ text: String, _ rect: CGRect) { self.text=text; self.rect=rect }
    }
    public struct Field: Equatable {
        public let all: CGRect
        public let input: CGRect
        /// Expected badge rectangle (not the OCR text ink). Used for scope
        /// evidence, never as a substitute for the recognized All label.
        public let badge: CGRect
        public let placeholder: CGRect?
        public let glyphHeight: Double
        public let icon: CGRect
        public let editBoundary: CGRect
        public let anchored: Bool
    }
    public enum Scope: Equatable { case outlined, selected, unknown }

    /// After the explicit, PID-targeted Serato Control-F shortcut, recognize
    /// the focused search widget by its long bright outline and filled All
    /// badge. Neither a title nor a translated toolbar word is required.
    /// Input is a crop of the right-side window region in top-origin pixels.
    public static func focusedField(width:Int,height:Int,rgba:[UInt8],
                                    origin:CGPoint,windowSize:CGSize)->Field? {
        guard width>=100,height>=60,width<=2000,height<=2200,
              rgba.count==width*height*4,windowSize.width>=500,windowSize.height>=300 else { return nil }
        func pixel(_ x:Int,_ y:Int)->(Int,Int,Int) {
            let i=(y*width+x)*4
            return (Int(rgba[i]),Int(rgba[i+1]),Int(rgba[i+2]))
        }
        func bright(_ x:Int,_ y:Int)->Bool {
            let (r,g,b)=pixel(x,y)
            return min(r,min(g,b))>=145 && max(r,max(g,b))-min(r,min(g,b))<=65
        }
        func fill(_ x:Int,_ y:Int)->Bool {
            let (r,g,b)=pixel(x,y)
            let high=max(r,max(g,b)),low=min(r,min(g,b))
            return high>=80 && (high-low>=32 || low>=125)
        }
        struct Line { var y:Int; var left:Int; var right:Int }
        var lines:[Line]=[]
        let minLength=max(50,Int(windowSize.width*0.07))
        let rightFloor=width-max(8,Int(windowSize.width*0.035))
        // Find the right-aligned continuous border, not bright text or
        // waveform detail. A candidate line needs a matching lower edge.
        for y in 1..<(height-1) {
            var x=width-2
            while x>=rightFloor && !bright(x,y) { x-=1 }
            guard x>=rightFloor else { continue }
            let end=x
            while x>0 && bright(x,y) { x-=1 }
            let start=x+1
            guard end-start+1>=minLength else { continue }
            if let last=lines.last,last.y==y-1,
               abs(last.left-start)<=3,abs(last.right-end)<=3 {
                continue
            }
            lines.append(.init(y:y,left:start,right:end))
        }
        // Convert absolute pixel locations to a verified field. One unique
        // rectangle with a filled compact badge at its left is required.
        var fields:[Field]=[]
        for first in lines {
            for second in lines {
                let boxH=second.y-first.y
                guard boxH>=max(15,Int(windowSize.height*0.012)),
                      boxH<=Int(windowSize.height*0.062),
                      abs(first.left-second.left)<=4,abs(first.right-second.right)<=4 else { continue }
                let l=max(first.left,second.left),r=min(first.right,second.right)
                let w=r-l+1
                guard w>=boxH*4,w<=Int(windowSize.width*0.32) else { continue }
                let rows=(first.y+2)..<(second.y-1)
                guard !rows.isEmpty else { continue }
                func edge(_ x:Int)->Bool {
                    let columns=[max(0,x-1),x,min(width-1,x+1)]
                    return Double(rows.filter { y in columns.contains { bright($0,y) } }.count)/Double(rows.count)>=0.67
                }
                guard edge(l),edge(r) else { continue }
                let midY=(first.y+second.y)/2
                let bx0=l+max(3,Int(Double(boxH)*0.18))
                let bx1=l+Int(Double(boxH)*0.83)
                let by0=midY-Int(Double(boxH)*0.29),by1=midY+Int(Double(boxH)*0.29)
                guard bx0<bx1,by0<by1,bx1<r,by0>=0,by1<height else { continue }
                var total=0,lit=0
                for y in by0...by1 { for x in bx0...bx1 {
                    total+=1;if fill(x,y) { lit+=1 }
                }}
                guard total>0,Double(lit)/Double(total)>=0.72 else { continue }
                let H=Double(boxH),left=Double(l)+origin.x,top=Double(first.y)+origin.y
                let mid=top+H/2
                let badge=CGRect(x:left+H*0.10,y:mid-H*0.38,width:H*0.85,height:H*0.76)
                let icon=CGRect(x:left+H*0.96,y:mid-H*0.35,width:H*0.60,height:H*0.70)
                // Exclude the clear button at the far right from input OCR.
                let input=CGRect(x:left+H*1.63,y:mid-H*0.36,
                                 width:Double(w)-H*2.15,height:H*0.72)
                guard input.width>H*2 else { continue }
                let field=Field(all:badge,input:input,badge:badge,placeholder:nil,glyphHeight:H*0.37,
                                icon:icon,editBoundary:CGRect(x:left,y:top,width:Double(w),height:H),anchored:false)
                if !fields.contains(where:{abs($0.editBoundary.midY-field.editBoundary.midY)<5 &&
                                             abs($0.editBoundary.minX-field.editBoundary.minX)<5}) { fields.append(field) }
            }
        }
        return fields.count==1 ? fields[0] : nil
    }

    /// Align the editable area to a separately measured focused rectangle.
    /// Keep the OCR All badge and toolbar identity; do not replace it with
    /// the keyboard-only candidate. On a real empty search the caret sits
    /// just after the magnifier, sometimes left of the OCR-estimated input.
    public static func alignFocusedInput(_ located:Field,_ outline:Field)->Field? {
        let h=located.glyphHeight
        guard h>=8,abs(located.all.midY-outline.all.midY)<=h,
              abs(located.input.minX-outline.input.minX)<=h*1.7,
              abs(located.input.midY-outline.input.midY)<=h,
              abs(located.input.maxX-outline.input.maxX)<=h*2.2,
              outline.input.minX>=located.badge.maxX+h*0.8,
              outline.input.width>=h*3.5 else { return nil }
        return .init(all:located.all,input:outline.input,badge:located.badge,
                     placeholder:located.placeholder,glyphHeight:located.glyphHeight,
                     icon:located.icon,editBoundary:located.editBoundary,anchored:located.anchored)
    }

    /// The stock All badge changes from a bright rectangular outline over
    /// a dark interior to a solid themed fill. Require both horizontal and
    /// vertical border evidence for an unselected badge, not just pale text.
    /// Unknown is intentionally not a click authorization.
    public static func scope(width:Int,height:Int,brightness:[UInt8])->Scope {
        guard width>=12,height>=10,width<=200,height<=200,brightness.count==width*height else { return .unknown }
        func lit(_ x:Int,_ y:Int)->Bool { brightness[y*width+x]>75 }
        let dx=max(2,width/6),dy=max(2,height/6)
        let innerX=dx..<(width-dx),innerY=dy..<(height-dy)
        guard !innerX.isEmpty,!innerY.isEmpty else { return .unknown }
        let innerCount=innerX.count*innerY.count
        let innerLit=innerY.reduce(0){ count,y in count+innerX.filter{lit($0,y)}.count }
        let filledRows=innerY.filter{ y in Double(innerX.filter{lit($0,y)}.count)/Double(innerX.count)>0.75 }.count
        let fraction=Double(innerLit)/Double(innerCount)
        if fraction>0.70 && Double(filledRows)/Double(innerY.count)>0.48 { return .selected }
        guard fraction<0.48 else { return .unknown }
        func horizontal(_ rows:Range<Int>)->Bool {
            rows.contains { y in Double(innerX.filter { lit($0,y) }.count)/Double(innerX.count)>0.70 }
        }
        func vertical(_ cols:Range<Int>)->Bool {
            cols.contains { x in Double(innerY.filter { lit(x,$0) }.count)/Double(innerY.count)>0.70 }
        }
        return horizontal(0..<dy) && horizontal((height-dy)..<height) &&
            vertical(0..<dx) && vertical((width-dx)..<width) ? .outlined : .unknown
    }
    /// Theme-independent badge evidence: derive a contrast mask relative to
    /// the local outer background. This catches a dark or bright custom
    /// accent without treating the white OCR letters themselves as a fill.
    /// Require a consistent surrounding margin; unsupported low-contrast
    /// themes remain unknown. The same rectangle/outline checks still apply.
    public static func scope(width:Int,height:Int,rgba:[UInt8])->Scope {
        guard width>=12,height>=10,width<=200,height<=200,rgba.count==width*height*4 else { return .unknown }
        var margin:[Int]=[]
        for y in 0..<height { for x in 0..<width where x==0 || y==0 || x==width-1 || y==height-1 {
            margin.append((y*width+x)*4)
        }}
        guard !margin.isEmpty else { return .unknown }
        let background=(0..<3).map { c -> Int in
            let values=margin.map { Int(rgba[$0+c]) }.sorted()
            return values[values.count/2]
        }
        func contrast(_ offset:Int)->Int {
            abs(Int(rgba[offset])-background[0])+abs(Int(rgba[offset+1])-background[1])+abs(Int(rgba[offset+2])-background[2])
        }
        let cleanMargin=margin.filter { contrast($0)<=30 }.count
        guard Double(cleanMargin)/Double(margin.count)>=0.72 else { return .unknown }
        let mask=(0..<(width*height)).map { index -> UInt8 in contrast(index*4)>=55 ? 255 : 0 }
        return scope(width:width,height:height,brightness:mask)
    }

    /// The OCR rectangle describes ink, not the actual All badge. Locate a
    /// solid rectangular fill around that ink in a wider ROI. Require the
    /// component to enclose the label with visible padding, rectangular
    /// coverage, and contrasting exterior strips. This is independent of hue
    /// and still distinguishes a plain/outlined label from a selected badge.
    public static func anchoredBadge(width:Int,height:Int,rgba:[UInt8],
                                     label:CGRect,glyphHeight:Double)->Scope {
        guard width>=20,height>=20,width<=200,height<=200,rgba.count==width*height*4,
              glyphHeight>=8,glyphHeight.isFinite,label.width>=5,label.height>=5,
              label.minX>=2,label.minY>=2,label.maxX<=Double(width-2),label.maxY<=Double(height-2)
        else { return .unknown }
        func rgb(_ index:Int)->(Int,Int,Int) {
            let i=index*4
            return (Int(rgba[i]),Int(rgba[i+1]),Int(rgba[i+2]))
        }
        func distance(_ a:(Int,Int,Int),_ b:(Int,Int,Int))->Int {
            abs(a.0-b.0)+abs(a.1-b.1)+abs(a.2-b.2)
        }
        let h=glyphHeight
        // Samples outside the OCR ink allow a colored text hole without
        // assuming the outer crop itself has a dark, uniform margin.
        let seedRect=label.insetBy(dx:-h*0.95,dy:-h*1.05)
        var seeds:[Int]=[]
        for y in stride(from:max(1,Int(seedRect.minY)),to:min(height-1,Int(seedRect.maxY)+1),by:2) {
            for x in stride(from:max(1,Int(seedRect.minX)),to:min(width-1,Int(seedRect.maxX)+1),by:2) {
                guard !label.insetBy(dx:-1,dy:-1).contains(CGPoint(x:x,y:y)) else { continue }
                let index=y*width+x,c=rgb(index)
                if !seeds.contains(where:{distance(rgb($0),c)<=30}) { seeds.append(index) }
            }
        }
        var found:[CGRect]=[]
        for seed in seeds.prefix(32) {
            let color=rgb(seed)
            func matches(_ index:Int)->Bool { distance(rgb(index),color)<=42 }
            var seen:Set<Int>=[seed],queue=[seed],cursor=0
            while cursor<queue.count {
                let p=queue[cursor];cursor+=1
                let x=p%width,y=p/width
                for (nx,ny) in [(x-1,y),(x+1,y),(x,y-1),(x,y+1)] where nx>=0 && nx<width && ny>=0 && ny<height {
                    let index=ny*width+nx
                    if matches(index),seen.insert(index).inserted { queue.append(index) }
                }
            }
            let xs=queue.map{$0%width},ys=queue.map{$0/width}
            guard let l=xs.min(),let r=xs.max(),let t=ys.min(),let b=ys.max() else { continue }
            let w=r-l+1,hh=b-t+1
            // No clipped candidate or surrounding toolbar-sized component.
            guard l>=2,r<=width-3,t>=2,b<=height-3,
                  Double(w)>=label.width+2,Double(hh)>=label.height+2,
                  Double(w)<=label.width+h*3,Double(hh)<=h*3.8,
                  Double(w)/Double(hh)>0.65,Double(w)/Double(hh)<2.7,
                  Double(l)<=label.minX+1,Double(r+1)>=label.maxX-1,
                  Double(t)<=label.minY+1,Double(b+1)>=label.maxY-1,
                  Double(queue.count)/Double(w*hh)>=0.65 else { continue }
            // Verify a solid perimeter and distinguish the surrounding
            // background with at least three independent contrasting strips.
            let xi=(l+max(1,w/7))...max(l+max(1,w/7),r-max(1,w/7))
            let yi=(t+max(1,hh/7))...max(t+max(1,hh/7),b-max(1,hh/7))
            func edgeX(_ x:Int)->Double { Double(yi.filter{seen.contains($0*width+x)}.count)/Double(yi.count) }
            func edgeY(_ y:Int)->Double { Double(xi.filter{seen.contains(y*width+$0)}.count)/Double(xi.count) }
            guard [edgeX(l+1),edgeX(r-1),edgeY(t+1),edgeY(b-1)].filter({$0>=0.70}).count>=3 else { continue }
            func outsideX(_ x:Int)->Double { Double(yi.filter{distance(rgb($0*width+x),color)>=45}.count)/Double(yi.count) }
            func outsideY(_ y:Int)->Double { Double(xi.filter{distance(rgb(y*width+$0),color)>=45}.count)/Double(xi.count) }
            guard [outsideX(l-2),outsideX(r+2),outsideY(t-2),outsideY(b+2)].filter({$0>=0.65}).count>=3 else { continue }
            // A border alone has a dark interior; the area criterion and
            // continuous interior rows prevent it from becoming a fill.
            let middleY=(t+max(2,hh/5))...max(t+max(2,hh/5),b-max(2,hh/5))
            let strongRows=middleY.filter { y in Double(xi.filter{matches(y*width+$0)}.count)/Double(xi.count)>=0.68 }.count
            // Dense localized lettering can occupy most central rows even
            // on a genuine solid badge (measured on a green custom theme).
            // Independently check the actual fill in the four padding bands
            // OUTSIDE the OCR ink, retaining full area/perimeter/exterior
            // proof above. A thin empty outline cannot satisfy these bands.
            func paintedBand(_ x0:Int,_ y0:Int,_ x1:Int,_ y1:Int)->Bool {
                guard x1-x0+1>=2,y1-y0+1>=2 else { return false }
                var count=0,total=0
                for y in y0...y1 { for x in x0...x1 {
                    total+=1
                    if matches(y*width+x) { count+=1 }
                }}
                return Double(count)/Double(total)>=0.70
            }
            let il=l+2,ir=r-2,it=t+2,ib=b-2
            let ax=Int(floor(label.minX)),ay=Int(floor(label.minY))
            let ex=Int(ceil(label.maxX))-1,ey=Int(ceil(label.maxY))-1
            let bands=[paintedBand(il,it,ax-2,ib),
                       paintedBand(ex+2,it,ir,ib),
                       paintedBand(il,it,ir,ay-2),
                       paintedBand(il,ey+2,ir,ib)]
            guard Double(strongRows)/Double(middleY.count)>=0.5 ||
                  bands.filter({$0}).count>=3 else { continue }
            let rect=CGRect(x:CGFloat(l),y:CGFloat(t),width:CGFloat(w),height:CGFloat(hh))
            if !found.contains(where:{abs($0.midX-rect.midX)<=2 && abs($0.midY-rect.midY)<=2 && abs($0.width-rect.width)<=3 && abs($0.height-rect.height)<=3}) {
                found.append(rect)
            }
        }
        return found.count==1 ? .selected : .unknown
    }

    /// A genuine selected-text background is a contiguous rectangular strip
    /// in the independently verified search edit, not bright glyph strokes.
    /// Relative contrast allows blue, red, neutral, and readable dark themes.
    public static func textSelection(width:Int,height:Int,rgba:[UInt8],glyphHeight:Double)->Bool {
        guard width>=20,height>=10,width<=2048,height<=180,rgba.count==width*height*4,
              glyphHeight>=8,glyphHeight.isFinite else { return false }
        func rgb(_ x:Int,_ y:Int)->(Int,Int,Int) {
            let i=(y*width+x)*4
            return (Int(rgba[i]),Int(rgba[i+1]),Int(rgba[i+2]))
        }
        func distance(_ a:(Int,Int,Int),_ b:(Int,Int,Int))->Int {
            abs(a.0-b.0)+abs(a.1-b.1)+abs(a.2-b.2)
        }
        // The edit is dark; use its exterior rows, rather than hue, to
        // determine what differs from the unused input background.
        let margins=(0..<width).flatMap { x in [rgb(x,0),rgb(x,height-1)] }
        let r=margins.map{$0.0}.sorted(),g=margins.map{$0.1}.sorted(),b=margins.map{$0.2}.sorted()
        let background=(r[r.count/2],g[g.count/2],b[b.count/2])
        let minW=max(10,Int(glyphHeight*0.9)),minH=max(5,Int(glyphHeight*0.40))
        // In the actual edit text begins near the left edge. Reject a
        // clear-button or unrelated far-right glyph as selection evidence.
        let leftLimit=max(5,Int(glyphHeight*1.5))
        for y in 1..<(height-1) {
            var x=1
            while x<min(width-1,leftLimit) {
                let color=rgb(x,y)
                guard distance(color,background)>=55 else { x+=1;continue }
                let start=x
                while x<width-1,distance(rgb(x,y),color)<=50 { x+=1 }
                let end=x-1
                if end-start+1>=minW {
                    let middle=(start+max(1,(end-start)/8))...max(start+1,end-max(1,(end-start)/8))
                    var consecutive=0,best=0
                    for yy in 1..<(height-1) {
                        let count=middle.filter{distance(rgb($0,yy),color)<=50}.count
                        if Double(count)/Double(middle.count)>=0.72 { consecutive+=1;best=max(best,consecutive) }
                        else { consecutive=0 }
                    }
                    if best>=minH { return true }
                }
                if x<=start {x=start+1}
            }
        }
        return false
    }

    /// Input focus evidence for an empty edit: a new narrow high-contrast
    /// vertical line at the verified start, not the pre-existing magnifier,
    /// text or a printed border. The rest of the crop must remain dark.
    public static func newCaret(width:Int,height:Int,before:[UInt8],after:[UInt8],
                                glyphHeight:Double)->Bool {
        guard width>=20,height>=10,width<=2048,height<=180,
              before.count==width*height*4,after.count==before.count,
              glyphHeight>=8,glyphHeight.isFinite else { return false }
        let limit=min(width-3,max(3,Int(glyphHeight*1.25)))
        let minRun=max(8,Int(glyphHeight*0.72))
        var brightElsewhere=0,total=0
        if limit+4<width {
            for y in 0..<height { for x in (limit+4)..<width {
                let i=(y*width+x)*4
                total+=1
                if max(after[i],max(after[i+1],after[i+2]))>75 { brightElsewhere+=1 }
            }}
        }
        guard total>0,Double(brightElsewhere)/Double(total)<0.025 else { return false }
        func litNew(_ x:Int,_ y:Int)->Bool {
            let i=(y*width+x)*4
            let maxChannel=max(after[i],max(after[i+1],after[i+2]))
            let change=abs(Int(after[i])-Int(before[i]))+abs(Int(after[i+1])-Int(before[i+1]))+abs(Int(after[i+2])-Int(before[i+2]))
            return maxChannel>=95 && change>=95
        }
        var columns:[Int]=[]
        for x in 0...limit {
            var n=0,best=0
            for y in 0..<height {
                if litNew(x,y) { n+=1;best=max(best,n) } else { n=0 }
            }
            if best>=minRun { columns.append(x) }
        }
        guard let left=columns.first,let right=columns.last else { return false }
        // A new caret must occupy only one narrow vertical stroke.
        return columns.count==right-left+1 && columns.count<=max(3,Int(glyphHeight*0.25))
    }

    /// Independent-window filter geometry is in screen points. Permit
    /// same-size local-origin rectangles, or an unambiguously contained
    /// screen-point subrectangle; never map a stretched/ambiguous screenshot.
    public static func captureBounds(window:CGRect,content:CGRect)->CGRect? {
        guard window.width>=500,window.height>=300,content.width>=500,content.height>=300,
              [window.minX,window.minY,window.width,window.height,content.minX,content.minY,content.width,content.height].allSatisfy({$0.isFinite}) else { return nil }
        if abs(window.width-content.width)<2,abs(window.height-content.height)<2 {
            guard (abs(window.minX-content.minX)<2 && abs(window.minY-content.minY)<2) ||
                  (abs(content.minX)<2 && abs(content.minY)<2) else { return nil }
            return window
        }
        // A local subrect and a screen-point subrect could be confused when
        // clipped at (0,0); accept only clearly global, almost-full content.
        guard abs(content.minX-window.minX)<2,abs(content.minY-window.minY)<2,
              content.width<=window.width+1,content.height<=window.height+1,
              window.width-content.width<=12,window.height-content.height<=12 else { return nil }
        return content
    }

    /// Visible empty insertion caret. Callers must independently verify the
    /// focused edit outline; otherwise compare two real captures with newCaret.
    public static func visibleCaret(width:Int,height:Int,rgba:[UInt8],glyphHeight:Double)->Bool {
        guard width>=20,height>=10,width<=2048,height<=180,rgba.count==width*height*4 else { return false }
        return newCaret(width:width,height:height,before:[UInt8](repeating:0,count:rgba.count),
                        after:rgba,glyphHeight:glyphHeight)
    }

    /// Convert a verified point in window-local pixels to global CoreGraphics
    /// top-origin coordinates, refusing distorted/stale frame geometry.
    public static func screenPoint(_ point:CGPoint,imageWidth:Double,imageHeight:Double,window:CGRect)->CGPoint? {
        guard imageWidth>0,imageHeight>0,window.width>=500,window.height>=300,
              point.x>=0,point.y>=0,point.x<imageWidth,point.y<imageHeight,
              abs(imageWidth/imageHeight-window.width/window.height)<0.02 else { return nil }
        return CGPoint(x:window.minX+point.x/imageWidth*window.width,
                       y:window.minY+point.y/imageHeight*window.height)
    }

    public static func locate(_ tokens: [Token], width: Double, height: Double) -> Field? {
        locate(tokens,width:width,height:height,requireFour:true)
    }

    /// Candidate for the real 4.0 toolbar when dim Files/Prepare aren't read.
    /// Caller MUST require positive scope, magnifier and edit-border evidence.
    public static func locateAnchored(_ tokens:[Token],width:Double,height:Double)->Field? {
        locate(tokens,width:width,height:height,requireFour:false)
    }

    private static func locate(_ tokens:[Token],width:Double,height:Double,requireFour:Bool)->Field? {
        guard width>=950,height>=560 else { return nil }
        let aliases: [[String]]=[["files","文件"],["prepare","准备"],["history","历史"],["all","全部"]]
        func normalized(_ s:String)->String { s.lowercased().filter { !$0.isWhitespace } }
        let controls=aliases.map { names in tokens.filter { names.contains(normalized($0.text)) } }
        let search=tokens.filter { ["search","搜索"].contains(normalized($0.text)) }
        var possible: [Field]=[]
        for all in controls[3] {
            let a=all.rect, h=a.height
            guard h>=8,h<=height*0.04,a.midX>=width*0.69,a.midX<=width*0.92,
                  a.midY>=height*0.27,a.midY<=height*0.83 else { continue }
            let left=controls.prefix(3).map { candidates in candidates.filter {
                abs($0.rect.midY-a.midY)<=h*0.65 && $0.rect.midX<a.midX &&
                a.midX-$0.rect.midX<=h*21 && $0.rect.height>=h*0.55 && $0.rect.height<=h*1.8
            }}
            guard left[2].count==1 else { continue }
            let hist=left[2][0].rect
            var spacing=a.midX-hist.midX
            if requireFour {
                guard left.allSatisfy({$0.count==1}) else { continue }
                let f=left[0][0].rect,p=left[1][0].rect
                guard f.midX<p.midX,p.midX<hist.midX,
                      (h*1.0...h*8.0).contains(a.midX-hist.midX),
                      (h*0.9...h*8.0).contains(hist.midX-p.midX),
                      (h*0.9...h*8.0).contains(p.midX-f.midX) else { continue }
                let gaps=[a.midX-hist.midX,hist.midX-p.midX,p.midX-f.midX].sorted()
                spacing=gaps[1]
            } else {
                // Actual 2880×1714 toolbar: History≈2323, All≈2399.
                // Relative position and independent OCR labels are required;
                // no coordinate-only candidate can reach a click.
                guard a.midX>=width*0.76,a.midX<=width*0.89,
                      (h*1.8...h*5.8).contains(spacing),
                      (width*0.014...width*0.045).contains(spacing),
                      left[0].count<=1,left[1].count<=1,
                      left[1].first.map({$0.rect.midX<hist.midX}) ?? true,
                      left[0].first.map({$0.rect.midX<(left[1].first?.rect.midX ?? hist.midX)}) ?? true
                else { continue }
            }
            let badgeWidth=max(a.width+h*0.9,spacing*0.54)
            let badgeHeight=max(h*(requireFour ? 1.7 : 1.95),spacing*0.44)
            let badge=CGRect(x:a.midX-badgeWidth/2,y:a.midY-badgeHeight/2,width:badgeWidth,height:badgeHeight)
            // An empty Serato search field shows a localized placeholder
            // immediately after the magnifier. Anchor to that real glyph
            // start, not a fixed offset from All, which could miss the caret.
            let placeholders=search.filter {
                abs($0.rect.midY-a.midY)<=max(h,$0.rect.height)*0.55 &&
                $0.rect.minX>=badge.maxX+h*0.8 &&
                $0.rect.minX<=badge.maxX+max(h*4,spacing*0.8) &&
                $0.rect.height>=h*0.55 && $0.rect.height<=h*1.8
            }
            guard placeholders.count<=1 else { continue }
            let placeholder=placeholders.first?.rect
            let estimated=badge.maxX+max(h*(requireFour ? 1.5 : 1.9),spacing*(requireFour ? 0.45 : 0.55))
            let x=placeholder.map { $0.minX-max(2,h*0.17) } ?? estimated
            let end=width-max(h*0.7,spacing*0.18)
            guard x>=badge.maxX+h,end-x>=h*3.5 else { continue }
            let iconStart=badge.maxX+h*0.12
            let iconEnd=min(x+h*0.05,badge.maxX+h*2.8)
            guard iconEnd-iconStart>=h*0.8 else { continue }
            let icon=CGRect(x:iconStart,y:a.midY-h*1.05,width:iconEnd-iconStart,height:h*2.1)
            // Include the actual toolbar's top and bottom border rather than
            // just the text-height focus crop. It is checked over distant
            // right-hand input pixels, excluding the label/magnifier.
            let editX=x+h*2.5,editEnd=width-max(3,h*0.16)
            guard editEnd-editX>h*4 else { continue }
            let boundary=CGRect(x:editX,y:a.midY-h*1.75,width:editEnd-editX,height:h*3.5)
            possible.append(.init(all:a,input:CGRect(x:x,y:a.midY-h*0.82,width:end-x,height:h*1.64),
                                  badge:badge,placeholder:placeholder,glyphHeight:h,
                                  icon:icon,editBoundary:boundary,anchored:!requireFour))
        }
        return possible.count==1 ? possible[0] : nil
    }

    /// Verify a ring with an open interior and an attached diagonal handle,
    /// in the independently localized icon crop. A filled button, ordinary
    /// straight input caret, isolated bright label or bare ring is rejected.
    public static func magnifier(width:Int,height:Int,rgba:[UInt8],glyphHeight:Double)->Bool {
        guard width>=12,height>=12,width<=180,height<=180,rgba.count==width*height*4,
              glyphHeight>=8,glyphHeight.isFinite else { return false }
        func luminance(_ x:Int,_ y:Int)->Int {
            let i=(y*width+x)*4
            return (Int(rgba[i])+Int(rgba[i+1])+Int(rgba[i+2]))/3
        }
        let values=(0..<height).flatMap { y in (0..<width).map { luminance($0,y) } }.sorted()
        let base=values[values.count/2]
        func lit(_ x:Int,_ y:Int)->Bool {
            x>=0 && x<width && y>=0 && y<height && luminance(x,y)>=max(75,base+40)
        }
        // Scan connected high-contrast components rather than a fixed icon
        // coordinate. Limit candidates by measured OCR glyph scale.
        var seen=Set<Int>(),hits=0
        for y in 0..<height { for x in 0..<width {
            let index=y*width+x
            guard lit(x,y),!seen.contains(index) else { continue }
            var queue=[index],cursor=0
            seen.insert(index)
            while cursor<queue.count {
                let p=queue[cursor];cursor+=1
                let px=p%width,py=p/width
                for dy in -1...1 { for dx in -1...1 {
                    let nx=px+dx,ny=py+dy
                    if lit(nx,ny) {
                        let n=ny*width+nx
                        if seen.insert(n).inserted { queue.append(n) }
                    }
                }}
            }
            let xs=queue.map{$0%width},ys=queue.map{$0/width}
            guard let minX=xs.min(),let maxX=xs.max(),let minY=ys.min(),let maxY=ys.max() else { continue }
            let w=maxX-minX+1,h=maxY-minY+1,diameter=Double(min(w,h))
            guard Double(w)>=glyphHeight*0.65,Double(h)>=glyphHeight*0.65,
                  Double(w)<=glyphHeight*2.0,Double(h)<=glyphHeight*2.0,
                  (0.65...1.55).contains(Double(w)/Double(h)),
                  Double(queue.count)/Double(w*h)<0.58 else { continue }
            let points=Set(queue)
            func component(_ x:Int,_ y:Int)->Bool { x>=0 && x<width && y>=0 && y<height && points.contains(y*width+x) }
            var matched=false
            // Screen pixel rows may be flipped by the CoreGraphics bitmap;
            // support both handle orientations while still requiring the
            // rightward diagonal extension.
            for sign in [-1.0,1.0] {
                for fx in [0.33,0.40,0.46,0.50] { for fy in [0.33,0.40,0.46,0.50] {
                    let cx=Double(minX)+Double(w-1)*fx
                    let cy=Double(minY)+Double(h-1)*(sign>0 ? fy : 1-fy)
                    for rf in [0.31,0.36,0.39,0.42,0.45] {
                        let r=diameter*rf
                        var ringHits=0
                        for k in 0..<16 {
                            let angle: Double = Double(k) * Double.pi / 8.0
                            let cosine: Double = cos(angle)
                            let sine: Double = sin(angle)
                            let offsets: [Double] = [-1.5, 0.0, 1.5]
                            var found = false
                            for dr in offsets {
                                let radialDistance: Double = r + dr
                                let dx: Double = cosine * radialDistance
                                let dy: Double = sine * radialDistance
                                let px: Int = Int((cx + dx).rounded())
                                let py: Int = Int((cy + dy).rounded())
                                if component(px, py) {
                                    found = true
                                    break
                                }
                            }
                            if found { ringHits += 1 }
                        }
                        guard ringHits>=13 else { continue }
                        var centerCount=0,centerLit=0
                        let inner=max(1,Int(r*0.44))
                        for dy in -inner...inner { for dx in -inner...inner where dx*dx+dy*dy<=inner*inner {
                            centerCount+=1
                            if lit(Int(cx.rounded())+dx,Int(cy.rounded())+dy) { centerLit+=1 }
                        }}
                        guard centerCount>0,Double(centerLit)/Double(centerCount)<0.25 else { continue }
                        // A genuine handle has radial outliers concentrated
                        // in one diagonal sector. A bare circle may match a
                        // slightly off-center template, but its outliers
                        // would be distributed around the rim, not a handle.
                        var farCount = 0
                        var handleCount = 0
                        var maximumHandleDistance: Double = 0
                        let farThreshold: Double = r * 1.28
                        for index in queue {
                            let dx: Double = Double(index % width) - cx
                            let dy: Double = Double(index / width) - cy
                            let distance: Double = hypot(dx, dy)
                            guard distance > farThreshold else { continue }
                            farCount += 1
                            let signedDY: Double = sign * dy
                            let directionalError: Double = abs(dx - signedDY)
                            let tolerance: Double = 0.42 * (abs(dx) + abs(dy))
                            if dx > 0 && signedDY > 0 && directionalError <= tolerance {
                                handleCount += 1
                                maximumHandleDistance = max(maximumHandleDistance, distance)
                            }
                        }
                        if handleCount >= 3, farCount > 0,
                           Double(handleCount) / Double(farCount) >= 0.83,
                           maximumHandleDistance >= r * 1.46 { matched = true }
                    }
                }}
            }
            if matched { hits+=1; if hits>1 { return false } }
        }}
        return hits==1
    }

    /// A search edit is an elongated dark rectangle surrounded by a toolbar.
    /// Require dark interior and two parallel contrasting edges over most of
    /// its real width. This is shape evidence, not a fixed coordinate click.
    public static func editBorder(width:Int,height:Int,rgba:[UInt8])->Bool {
        guard width>=80,height>=24,width<=2048,height<=250,rgba.count==width*height*4 else { return false }
        let dx=max(2,width/12),xs=dx..<(width-dx)
        func lum(_ x:Int,_ y:Int)->Int {
            let i=(y*width+x)*4
            return max(Int(rgba[i]),max(Int(rgba[i+1]),Int(rgba[i+2])))
        }
        let innerY=(height*3/8)..<(height*5/8)
        let inner=innerY.reduce(0){ n,y in n+xs.filter{lum($0,y)<75}.count }
        guard Double(inner)/Double(innerY.count*xs.count)>0.72 else { return false }
        let center=xs.map{lum($0,height/2)}.sorted()
        let base=center[center.count/2]
        func edge(_ rows:Range<Int>)->Bool {
            rows.contains { y in
                Double(xs.filter{abs(lum($0,y)-base)>=10}.count)/Double(xs.count)>=0.70
            }
        }
        return edge(0..<max(1,height/3)) && edge((height*2/3)..<height)
    }
}
