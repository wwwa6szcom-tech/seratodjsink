import XCTest
@testable import ShadyCore

final class SearchVisualEvidenceTests: XCTestCase {
    private func toolbar(_ labels:[String]=["文件","准备","历史","全部"], y:Double=1023)->[SearchVisualEvidence.Token] {
        zip(labels,[2110.0,2200.0,2290.0,2398.0]).map {
            .init($0.0,CGRect(x:$0.1-17,y:y,width:34,height:20))
        }
    }
    func testKeyboardFocusedSearchUsesShapeNotLanguage() throws {
        // Synthetic rectangle at the observed relative size and location,
        // no real screenshot, translated labels or private song text.
        let w=1065,h=1130
        let origin=CGPoint(x:1815,y:377)
        let window=CGSize(width:2880,height:1714)
        func fixture(filled:Bool,duplicate:Bool=false)->[UInt8] {
            var rgba=[UInt8](repeating:12,count:w*h*4)
            func set(_ x:Int,_ y:Int,_ color:[UInt8]) {
                let offset=(y*w+x)*4
                for c in 0..<3 { rgba[offset+c]=color[c] }
                rgba[offset+3]=255
            }
            for top in (duplicate ? [622,800] : [622]) {
                let l=550,r=1050,bottom=top+64
                for y in top...bottom { for x in l...r {
                    if x==l || x==r || y==top || y==bottom { set(x,y,[232,232,232]) }
                    else if filled,(l+10...l+57).contains(x),(top+10...bottom-10).contains(y) { set(x,y,[8,111,184]) }
                }}
            }
            return rgba
        }
        let result=try XCTUnwrap(SearchVisualEvidence.focusedField(width:w,height:h,rgba:fixture(filled:true),origin:origin,windowSize:window))
        XCTAssertTrue(result.input.contains(CGPoint(x:2530,y:1031)))
        XCTAssertFalse(result.input.contains(CGPoint(x:2399,y:1031)))
        XCTAssertNil(SearchVisualEvidence.focusedField(width:w,height:h,rgba:fixture(filled:false),origin:origin,windowSize:window))
        XCTAssertNil(SearchVisualEvidence.focusedField(width:w,height:h,rgba:fixture(filled:true,duplicate:true),origin:origin,windowSize:window))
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
    func testDenseLocalizedBadgeInkDoesNotHideSolidGreenScope() {
        let w=108,h=84
        let label=CGRect(x:38,y:37,width:32,height:19)
        func fixture(selected:Bool)->[UInt8] {
            var rgba=[UInt8](repeating:10,count:w*h*4)
            for i in 0..<w*h { rgba[i*4+3]=255 }
            func paint(_ x:Int,_ y:Int,_ rgb:[UInt8]) {
                for c in 0..<3 { rgba[(y*w+x)*4+c]=rgb[c] }
            }
            for y in 25...68 { for x in 30...77 {
                if selected { paint(x,y,[85,156,129]) }
                else if x<=31 || x>=76 || y<=26 || y>=67 { paint(x,y,[216,216,216]) }
            }}
            // Intentionally dense white localized lettering. A plain label
            // or outlined rectangle never becomes a selected scope.
            for y in 37..<56 { for x in 38..<70 { paint(x,y,[238,238,238]) } }
            return rgba
        }
        XCTAssertEqual(SearchVisualEvidence.anchoredBadge(width:w,height:h,rgba:fixture(selected:true),
                           label:label,glyphHeight:19),.selected)
        XCTAssertNotEqual(SearchVisualEvidence.anchoredBadge(width:w,height:h,rgba:fixture(selected:false),
                           label:label,glyphHeight:19),.selected)
    }

    func testVerifiedOutlineRealignsInputForLeadingCaret() throws {
        let row:[SearchVisualEvidence.Token]=[
            .init("历史",CGRect(x:2303,y:1022,width:40,height:19)),
            .init("全部",CGRect(x:2384,y:1022,width:32,height:19))
        ]
        let located=try XCTUnwrap(SearchVisualEvidence.locateAnchored(row,width:2880,height:1714))
        let focus=SearchVisualEvidence.Field(all:CGRect(x:2374,y:1010,width:54,height:48),
            input:CGRect(x:2468,y:1010,width:365,height:44),
            badge:CGRect(x:2374,y:1010,width:54,height:48),placeholder:nil,glyphHeight:23,
            icon:CGRect(x:2426,y:1010,width:40,height:44),
            editBoundary:CGRect(x:2366,y:1000,width:500,height:64),anchored:false)
        let aligned=try XCTUnwrap(SearchVisualEvidence.alignFocusedInput(located,focus))
        XCTAssertEqual(aligned.all,located.all)
        XCTAssertTrue(aligned.input.contains(CGPoint(x:2473,y:1031)))
        XCTAssertFalse(aligned.input.contains(CGPoint(x:2399,y:1031)))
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
    func testReportedExtendedToolbarAt2880x1714() throws {
        // Synthetic fixture from observed toolbar measurements; no user
        // screenshot, artist names or other private image data are stored.
        let row:[SearchVisualEvidence.Token]=[
            .init("文件",CGRect(x:2109,y:1020,width:42,height:22)),
            .init("准备",CGRect(x:2208,y:1020,width:40,height:22)),
            .init("历史",CGRect(x:2300,y:1020,width:40,height:22)),
            .init("全 部",CGRect(x:2381,y:1021,width:35,height:21)),
            .init("搜索",CGRect(x:2470,y:1019,width:56,height:23))
        ]
        let empty=try XCTUnwrap(SearchVisualEvidence.locate(row,width:2880,height:1714))
        XCTAssertEqual(empty.placeholder?.minX,2470)
        XCTAssertLessThan(empty.input.minX,2470)
        XCTAssertGreaterThan(empty.input.minX,2464)
        XCTAssertGreaterThan(empty.input.maxX,2850)
        XCTAssertTrue(empty.badge.contains(CGPoint(x:2398,y:1031)))
        let focused=try XCTUnwrap(SearchVisualEvidence.locate(Array(row.dropLast()),width:2880,height:1714))
        XCTAssertLessThan(abs(focused.input.minX-empty.input.minX),empty.glyphHeight*1.35)
        XCTAssertNil(focused.placeholder)
        // A duplicated apparent Search glyph in the same toolbar is not a
        // unique placeholder anchor.
        let duplicate=row+[.init("Search",CGRect(x:2490,y:1020,width:50,height:22))]
        XCTAssertNil(SearchVisualEvidence.locate(duplicate,width:2880,height:1714))
    }

    func testAdaptiveScopeForBlueRedDarkAccentAndPlainLabel() {
        let w=58,h=48
        func pixels(fill:[UInt8]?,outline:Bool=false)->[UInt8] {
            var rgba=[UInt8](repeating:255,count:w*h*4)
            func set(_ x:Int,_ y:Int,_ color:[UInt8]) {
                let i=(y*w+x)*4
                for c in 0..<3 { rgba[i+c]=color[c] }
            }
            for y in 0..<h { for x in 0..<w {
                set(x,y,[13,13,14])
                if x>=4,x<w-4,y>=3,y<h-3 {
                    if let fill { set(x,y,fill) }
                    if outline && (x==4 || x==w-5 || y==3 || y==h-4) { set(x,y,[220,220,220]) }
                }
            }}
            // Simulated bright Chinese label strokes.
            for y in 15..<33 { for x in 16..<42 where x%5==0 || y%7==0 { set(x,y,[240,240,240]) } }
            return rgba
        }
        let colors:[[UInt8]]=[[12,108,206],[217,35,72],[42,58,64],[225,225,225]]
        for color in colors {
            XCTAssertEqual(SearchVisualEvidence.scope(width:w,height:h,rgba:pixels(fill:color)),.selected)
        }
        XCTAssertEqual(SearchVisualEvidence.scope(width:w,height:h,rgba:pixels(fill:nil,outline:true)),.outlined)
        XCTAssertEqual(SearchVisualEvidence.scope(width:w,height:h,rgba:pixels(fill:nil)),.unknown)
        XCTAssertEqual(SearchVisualEvidence.scope(width:w,height:h,rgba:pixels(fill:[18,17,18])),.unknown)
    }

    func testLocalizedInputCaretMustBeNewNarrowAndInterior() {
        let w=400,h=35,glyph=21.0
        let empty=[UInt8](repeating:10,count:w*h*4)
        var caret=empty
        for y in 7..<29 { for x in 4...5 {
            let i=(y*w+x)*4
            caret[i]=225;caret[i+1]=225;caret[i+2]=225
        }}
        XCTAssertTrue(SearchVisualEvidence.newCaret(width:w,height:h,before:empty,after:caret,glyphHeight:glyph))
        XCTAssertFalse(SearchVisualEvidence.newCaret(width:w,height:h,before:caret,after:caret,glyphHeight:glyph))
        var wide=empty
        for y in 7..<29 { for x in 4..<16 {
            let i=(y*w+x)*4
            wide[i]=255;wide[i+1]=255;wide[i+2]=255
        }}
        XCTAssertFalse(SearchVisualEvidence.newCaret(width:w,height:h,before:empty,after:wide,glyphHeight:glyph))
        var distant=empty
        for y in 7..<29 { for x in 48...49 {
            let i=(y*w+x)*4
            distant[i]=255;distant[i+1]=255;distant[i+2]=255
        }}
        XCTAssertFalse(SearchVisualEvidence.newCaret(width:w,height:h,before:empty,after:distant,glyphHeight:glyph))
    }
    func testReportedHistoryAllFallbackRequiresIndependentShapeProof() throws {
        let anchors:[SearchVisualEvidence.Token]=[
            .init("历史",CGRect(x:2306,y:1021,width:34,height:21)),
            .init("全部",CGRect(x:2383,y:1021,width:32,height:21)),
            .init("搜索",CGRect(x:2474,y:1021,width:52,height:21))
        ]
        XCTAssertNil(SearchVisualEvidence.locate(anchors,width:2880,height:1714))
        let field=try XCTUnwrap(SearchVisualEvidence.locateAnchored(anchors,width:2880,height:1714))
        XCTAssertTrue(field.anchored)
        XCTAssertTrue(field.badge.contains(CGPoint(x:2399,y:1031)))
        XCTAssertTrue(field.icon.contains(CGPoint(x:2447,y:1030)))
        XCTAssertTrue(field.editBoundary.contains(CGPoint(x:2750,y:1061)))
        XCTAssertLessThan(field.input.minX,2474)
        XCTAssertNil(SearchVisualEvidence.locateAnchored(Array(anchors.dropFirst()),width:2880,height:1714))
        XCTAssertNil(SearchVisualEvidence.locateAnchored(anchors+[.init("全部",CGRect(x:2381,y:1110,width:32,height:21)),.init("历史",CGRect(x:2307,y:1110,width:34,height:21))],width:2880,height:1714))
        let focused=try XCTUnwrap(SearchVisualEvidence.locateAnchored(Array(anchors.dropLast()),width:2880,height:1714))
        XCTAssertLessThan(abs(focused.input.minX-field.input.minX),field.glyphHeight)
    }

    func testActualMagnifierShapeRejectsRingAndPrintedBlock() {
        let w=42,h=44
        func image(handle:Bool,block:Bool=false)->[UInt8] {
            var rgba=[UInt8](repeating:255,count:w*h*4)
            for y in 0..<h { for x in 0..<w {
                let dx=Double(x-17),dy=Double(y-18)
                let ring=abs(hypot(dx,dy)-10)<=1.25
                let stem=handle && (7...14).contains(dx) && abs(dx-dy)<=1.4
                let solid=block && (6...32).contains(x) && (7...34).contains(y)
                let value:UInt8=(ring || stem || solid) ? 230 : 10
                let i=(y*w+x)*4
                rgba[i]=value;rgba[i+1]=value;rgba[i+2]=value
            }}
            return rgba
        }
        XCTAssertTrue(SearchVisualEvidence.magnifier(width:w,height:h,rgba:image(handle:true),glyphHeight:21))
        XCTAssertFalse(SearchVisualEvidence.magnifier(width:w,height:h,rgba:image(handle:false),glyphHeight:21))
        XCTAssertFalse(SearchVisualEvidence.magnifier(width:w,height:h,rgba:image(handle:false,block:true),glyphHeight:21))
    }

    func testDarkEditNeedsTwoEdgesAndClearInterior() {
        let w=320,h=73
        func image(top:Bool,bottom:Bool,lightInterior:Bool=false)->[UInt8] {
            var rgba=[UInt8](repeating:255,count:w*h*4)
            for y in 0..<h { for x in 0..<w {
                let value:UInt8=(top && y<6 || bottom && y>=h-7) ? 44 : (lightInterior ? 130 : 7)
                let i=(y*w+x)*4
                rgba[i]=value;rgba[i+1]=value;rgba[i+2]=value
            }}
            return rgba
        }
        XCTAssertTrue(SearchVisualEvidence.editBorder(width:w,height:h,rgba:image(top:true,bottom:true)))
        XCTAssertFalse(SearchVisualEvidence.editBorder(width:w,height:h,rgba:image(top:false,bottom:true)))
        XCTAssertFalse(SearchVisualEvidence.editBorder(width:w,height:h,rgba:image(top:true,bottom:true,lightInterior:true)))
    }

    func testCaptureContentGeometryCannotStretchOrMoveWindow() {
        let window=CGRect(x:20,y:25,width:1440,height:857)
        XCTAssertEqual(SearchVisualEvidence.captureBounds(window:window,content:CGRect(x:0,y:0,width:1440,height:857)),window)
        XCTAssertEqual(SearchVisualEvidence.captureBounds(window:window,content:window),window)
        XCTAssertNil(SearchVisualEvidence.captureBounds(window:window,content:CGRect(x:0,y:0,width:1440,height:800)))
        XCTAssertNil(SearchVisualEvidence.captureBounds(window:window,content:CGRect(x:50,y:50,width:1440,height:857)))
        XCTAssertEqual(SearchVisualEvidence.screenPoint(CGPoint(x:2474,y:1031),imageWidth:2880,imageHeight:1714,window:window),CGPoint(x:1257,y:540.5))
    }
}
