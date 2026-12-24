import XCTest
@testable import ShadyCore

final class VisualSkinMaskTests:XCTestCase {
    private func set(_ rgba:inout [UInt8],width:Int,x:Int,y:Int,r:Int,g:Int,b:Int) {
        let i=(y*width+x)*4
        rgba[i]=UInt8(r);rgba[i+1]=UInt8(g);rgba[i+2]=UInt8(b);rgba[i+3]=255
    }
    func testFlatDarkBackgroundOnlyAndAdjacentTextProtected() {
        let w=40,h=40
        var pixels=[UInt8](repeating:20,count:w*h*4)
        XCTAssertTrue(VisualSkinMask.backgroundSafe(pixels,width:w,height:h,x:20,y:20))
        set(&pixels,width:w,x:22,y:20,r:242,g:242,b:242)
        XCTAssertFalse(VisualSkinMask.backgroundSafe(pixels,width:w,height:h,x:20,y:20))
        set(&pixels,width:w,x:15,y:15,r:6,g:90,b:184)
        XCTAssertFalse(VisualSkinMask.backgroundSafe(pixels,width:w,height:h,x:15,y:15))
        XCTAssertFalse(VisualSkinMask.backgroundSafe(pixels,width:w,height:h,x:0,y:0))
    }
    func testSyntheticDiscsLocateUniqueExtendedLayout() throws {
        let w=1000,h=600
        var pixels=[UInt8](repeating:40,count:w*h*4)
        for cx in [420,580] {
            for y in 49...149 { for x in (cx-50)...(cx+50) {
                let dx=Double(x-cx),dy=Double(y-99)
                let rad=sqrt(dx*dx+dy*dy)
                if rad<=43 { set(&pixels,width:w,x:x,y:y,r:230,g:230,b:230) }
                else if rad<=49 { set(&pixels,width:w,x:x,y:y,r:9,g:9,b:9) }
            }}
        }
        let geometry=try XCTUnwrap(VisualSkinMask.detectGeometry(pixels,width:w,height:h))
        XCTAssertEqual(geometry.layout,.extended)
        XCTAssertLessThanOrEqual(abs(geometry.left.x-420),12)
        XCTAssertLessThanOrEqual(abs(geometry.right.x-580),12)
        XCTAssertNil(VisualSkinMask.platterPoint(x:geometry.left.x,y:geometry.left.y,disc:geometry.left))
        XCTAssertNotNil(VisualSkinMask.platterPoint(x:geometry.left.x+Int(Double(geometry.left.radius)*0.85),y:geometry.left.y,disc:geometry.left))
        XCTAssertNil(VisualSkinMask.detectGeometry([UInt8](repeating:32,count:w*h*4),width:w,height:h))
    }
    func testSelectionBarAndThemeProtection() {
        let w=1000,h=600
        var pixels=[UInt8](repeating:15,count:w*h*4)
        for y in 440...460 { for x in 210...980 {
            set(&pixels,width:w,x:x,y:y,r:0,g:105,b:180)
        }}
        for y in 485...490 { for x in 710...726 {
            set(&pixels,width:w,x:x,y:y,r:0,g:105,b:180)
        }}
        let rows=VisualSkinMask.selectedRows(pixels,width:w,height:h,libraryStart:0.58)
        XCTAssertTrue(rows.contains(450))
        XCTAssertFalse(rows.contains(488))
        let g=VisualSkinMask.Geometry(layout:.extended,left:.init(x:420,y:99,radius:48),
                          right:.init(x:580,y:99,radius:48),libraryStart:0.58)
        XCTAssertTrue(VisualSkinMask.themeAllowed(x:500,y:450,width:w,height:h,geometry:g,selectedRows:rows))
        XCTAssertFalse(VisualSkinMask.themeAllowed(x:720,y:488,width:w,height:h,geometry:g,selectedRows:rows))
        XCTAssertFalse(VisualSkinMask.themeAllowed(x:200,y:220,width:w,height:h,geometry:g,selectedRows:rows))
        XCTAssertFalse(VisualSkinMask.themeAllowed(x:100,y:100,width:w,height:h,geometry:g,selectedRows:rows))
    }
    func testDynamicRegionOpacityBoundedAndLayoutUnknownLowIntensity() {
        let g=VisualSkinMask.Geometry(layout:.extended,left:.init(x:420,y:99,radius:48),
                          right:.init(x:580,y:99,radius:48),libraryStart:0.58)
        XCTAssertEqual(VisualSkinMask.strength(y:25,height:600,geometry:g,upper:1,lower:1),0)
        XCTAssertLessThanOrEqual(VisualSkinMask.strength(y:220,height:600,geometry:g,upper:1,lower:1),0.20)
        XCTAssertLessThanOrEqual(VisualSkinMask.strength(y:500,height:600,geometry:g,upper:1,lower:1),0.20)
        XCTAssertLessThanOrEqual(VisualSkinMask.strength(y:110,height:600,geometry:nil,upper:1,lower:1),0.12)
    }
}
