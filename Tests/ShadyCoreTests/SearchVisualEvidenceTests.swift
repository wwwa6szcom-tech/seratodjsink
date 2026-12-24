import XCTest
@testable import ShadyCore

final class SearchVisualEvidenceTests: XCTestCase {
    private func toolbar(_ labels:[String]=["文件","准备","历史","全部"], y:Double=1023)->[SearchVisualEvidence.Token] {
        zip(labels,[2110.0,2200.0,2290.0,2398.0]).map {
            .init($0.0,CGRect(x:$0.1-17,y:y,width:34,height:20))
        }
    }
    func testChineseAndEnglishToolbar() {
        for labels in [["文件","准备","历史","全部"],["Files","Prepare","History","All"]] {
            let field=SearchVisualEvidence.locate(toolbar(labels),width:2880,height:1714)
            XCTAssertNotNil(field)
            XCTAssertGreaterThan(field?.input.minX ?? 0,2460)
        }
    }
    func testMissingDuplicateOrMisorderedControlsFailClosed() {
        let row=toolbar()
        XCTAssertNil(SearchVisualEvidence.locate(Array(row.dropFirst()),width:2880,height:1714))
        XCTAssertNil(SearchVisualEvidence.locate(row+toolbar(y:1150),width:2880,height:1714))
        XCTAssertNil(SearchVisualEvidence.locate(toolbar(["历史","准备","文件","全部"]),width:2880,height:1714))
        XCTAssertNil(SearchVisualEvidence.locate(toolbar(y:120),width:2880,height:1714))
    }
    func testScopeMustDistinguishOutlineFromSolidFillAndPlainText() {
        let w=32,h=24
        var outline=[UInt8](repeating:12,count:w*h)
        for y in 1..<(h-1) {
            for x in 1..<(w-1) where x==1 || x==w-2 || y==1 || y==h-2 {
                outline[y*w+x]=210
            }
        }
        // A bright label inside the white outline is insufficient to make
        // the unselected button a positive selected-scope observation.
        for y in 8..<16 { for x in 13..<18 { outline[y*w+x]=240 } }
        XCTAssertEqual(SearchVisualEvidence.scope(width:w,height:h,brightness:outline),.outlined)
        var filled=[UInt8](repeating:12,count:w*h)
        for y in 2..<(h-2) { for x in 2..<(w-2) { filled[y*w+x]=160 } }
        XCTAssertEqual(SearchVisualEvidence.scope(width:w,height:h,brightness:filled),.selected)
        var text=[UInt8](repeating:12,count:w*h)
        for y in 7..<16 { for x in 10..<20 where x%3==0 { text[y*w+x]=250 } }
        XCTAssertEqual(SearchVisualEvidence.scope(width:w,height:h,brightness:text),.unknown)
    }
    func testScreenCoordinatesVerifyRetinaScaleAndGeometry() {
        let frame=CGRect(x:0,y:25,width:1440,height:857)
        XCTAssertEqual(SearchVisualEvidence.screenPoint(CGPoint(x:2400,y:1032),
            imageWidth:2880,imageHeight:1714,window:frame),CGPoint(x:1200,y:541))
        XCTAssertNil(SearchVisualEvidence.screenPoint(CGPoint(x:2400,y:1032),
            imageWidth:2880,imageHeight:1600,window:frame))
        XCTAssertNil(SearchVisualEvidence.screenPoint(CGPoint(x:-1,y:1032),
            imageWidth:2880,imageHeight:1714,window:frame))
    }
}
