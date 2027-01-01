import Testing
@testable import TotalityPhotos

@Suite struct VideoInfoTests {
    @Test func aVideosPlaceAndCameraAreRead() {
        let info = PhotoImport.Info.video(location: "+40.7608-111.8910+1288.000/", camera: " iPhone ")
        #expect(info.latitude == 40.7608)
        #expect(info.longitude == -111.891)
        #expect(info.camera == "iPhone")
    }

    @Test func nothingIsInventedFromAMissingOrBadPlace() {
        #expect(PhotoImport.Info.video(location: nil, camera: "").place == nil)
        #expect(PhotoImport.Info.video(location: "somewhere", camera: nil).place == nil)
        #expect(PhotoImport.Info.video(location: "+99.0+10.0/", camera: nil).latitude == nil)
    }
}
