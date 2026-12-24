import Foundation

/// Pure geometry for Serato 4.0.0 library toolbar. It does not act on a
/// screenshot: require all four localized controls in the expected order,
/// at the same baseline. The actual selected search field must be confirmed
/// separately by pixel evidence.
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
    }
    public enum Scope: Equatable { case outlined, selected, unknown }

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
        return horizontal(0..<dx) && horizontal((height-dy)..<height) &&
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
            guard left.allSatisfy({$0.count==1}) else { continue }
            let f=left[0][0].rect, p=left[1][0].rect, hist=left[2][0].rect
            guard f.midX<p.midX,p.midX<hist.midX,
                  (h*1.0...h*8.0).contains(a.midX-hist.midX),
                  (h*0.9...h*8.0).contains(hist.midX-p.midX),
                  (h*0.9...h*8.0).contains(p.midX-f.midX) else { continue }
            let gaps=[a.midX-hist.midX,hist.midX-p.midX,p.midX-f.midX].sorted()
            let spacing=gaps[1]
            let badgeWidth=max(a.width+h*0.9,spacing*0.54)
            let badgeHeight=max(h*1.7,spacing*0.44)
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
            let estimated=badge.maxX+max(h*1.5,spacing*0.45)
            let x=placeholder.map { $0.minX-max(2,h*0.17) } ?? estimated
            let end=width-max(h*0.7,spacing*0.18)
            guard x>=badge.maxX+h,end-x>=h*3.5 else { continue }
            possible.append(.init(all:a,input:CGRect(x:x,y:a.midY-h*0.82,width:end-x,height:h*1.64),
                                  badge:badge,placeholder:placeholder,glyphHeight:h))
        }
        return possible.count==1 ? possible[0] : nil
    }
}
