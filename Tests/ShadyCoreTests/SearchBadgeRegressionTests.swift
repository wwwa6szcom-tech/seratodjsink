import XCTest
@testable import ShadyCore

final class SearchBadgeRegressionTests: XCTestCase {
    // Measured real 2880×1714 toolbar: selected All rectangle approx
    // x2376–2424 y1010–1054, OCR ink only 28×18. No private screen pixels.
    private let width=86, height=82
    private let label=CGRect(x:28,y:33,width:30,height:18)
    private func badge(_ color:[UInt8], outlined:Bool=false, openSide:Bool=false)->[UInt8] {
        var pixels=[UInt8](repeating:255,count:width*height*4)
        for y in 0..<height { for x in 0..<width {
            var rgb:[UInt8]=[10,11,13]
            let inBadge=x>=19 && x<67 && y>=19 && y<63
            let roundedCorner=(x<22 || x>=64) && (y<22 || y>=60)
            if inBadge && !roundedCorner {
                if !outlined || x==19 || x==66 || y==19 || y==62 { rgb=color }
            }
            // Bright Chinese label strokes must not be mistaken for fill.
            if (28..<58).contains(x),(33..<51).contains(y),x%6==0 || y%7==0 {
                rgb=[242,242,242]
            }
            if openSide,x>=19,x<67,y<19 { rgb=color }
            let i=(y*width+x)*4
            for c in 0..<3 { pixels[i+c]=rgb[c] }
        }}
        return pixels
    }
    func testActualSolidBadgeWithSmallOCRInkAndRoundedEdges() {
        let colors:[[UInt8]]=[[14,120,207],[183,37,72],[45,55,70],[188,188,188]]
        for color in colors {
            XCTAssertEqual(SearchVisualEvidence.anchoredBadge(width:width,height:height,
                rgba:badge(color),label:label,glyphHeight:18),.selected)
        }
    }
    func testOutlineAndClippedShapeStayUnverified() {
        XCTAssertEqual(SearchVisualEvidence.anchoredBadge(width:width,height:height,
            rgba:badge([220,220,220],outlined:true),label:label,glyphHeight:18),.unknown)
        XCTAssertEqual(SearchVisualEvidence.anchoredBadge(width:width,height:height,
            rgba:badge([14,120,207],openSide:true),label:label,glyphHeight:18),.unknown)
        XCTAssertEqual(SearchVisualEvidence.anchoredBadge(width:width,height:height,
            rgba:badge([14,15,15]),label:label,glyphHeight:18),.unknown)
    }
    func testTextSelectionRequiresRectangularBackgroundNotGlyphsOrFarRightControl() {
        let w=320,h=35
        func input(_ mode:Int)->[UInt8] {
            var data=[UInt8](repeating:255,count:w*h*4)
            for y in 0..<h { for x in 0..<w {
                var rgb:[UInt8]=[7,7,8]
                if mode==1 && (5..<175).contains(x) && (8..<27).contains(y) {
                    rgb=[20,91,159]
                    if (10..<170).contains(x),(11..<24).contains(y),x%8==0 { rgb=[235,235,235] }
                }
                if mode==2 && (8..<170).contains(x) && (11..<24).contains(y),x%8==0 { rgb=[235,235,235] }
                if mode==3 && (280..<308).contains(x) && (8..<27).contains(y) { rgb=[20,91,159] }
                let i=(y*w+x)*4
                for c in 0..<3 { data[i+c]=rgb[c] }
            }}
            return data
        }
        XCTAssertTrue(SearchVisualEvidence.textSelection(width:w,height:h,rgba:input(1),glyphHeight:20))
        XCTAssertFalse(SearchVisualEvidence.textSelection(width:w,height:h,rgba:input(2),glyphHeight:20))
        XCTAssertFalse(SearchVisualEvidence.textSelection(width:w,height:h,rgba:input(3),glyphHeight:20))
        XCTAssertFalse(SearchVisualEvidence.textSelection(width:w,height:h,rgba:input(0),glyphHeight:20))
    }
    func testEmptyEditCaretCanBeProvenByFreshFramePair() {
        let w=300,h=34
        let dark=[UInt8](repeating:8,count:w*h*4)
        var on=dark
        for y in 6..<27 { for x in 4...5 {
            let i=(y*w+x)*4
            on[i]=225;on[i+1]=225;on[i+2]=225
        }}
        XCTAssertTrue(SearchVisualEvidence.newCaret(width:w,height:h,before:dark,after:on,glyphHeight:18))
        XCTAssertFalse(SearchVisualEvidence.newCaret(width:w,height:h,before:on,after:on,glyphHeight:18))
        XCTAssertTrue(SearchVisualEvidence.visibleCaret(width:w,height:h,rgba:on,glyphHeight:18))
        XCTAssertFalse(SearchVisualEvidence.visibleCaret(width:w,height:h,rgba:dark,glyphHeight:18))
    }
}
