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
        let controls=aliases.map { names in tokens.filter { names.contains($0.text.lowercased()) } }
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
            let x=a.maxX+h*2.5, end=width-h*2.2
            guard end-x>=h*3.5 else { continue }
            possible.append(.init(all:a,input:CGRect(x:x,y:a.midY-h*0.82,width:end-x,height:h*1.64),glyphHeight:h))
        }
        return possible.count==1 ? possible[0] : nil
    }
}
