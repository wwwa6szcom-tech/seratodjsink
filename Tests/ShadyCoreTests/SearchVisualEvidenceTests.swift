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
}
