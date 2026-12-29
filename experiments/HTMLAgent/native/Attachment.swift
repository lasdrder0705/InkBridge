import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WorkshopImage {
    // Only the sanitized, downsampled JPEG enters a vision request. Original
    // bytes belong solely to the courseware asset library.
    static func jpeg(_ data:Data, maxSide:Int=960, maxBytes:Int=220*1024)throws->Data {
        guard data.count<=32*1024*1024,
              let source=CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let original=CGImageSourceGetType(source) as String?,
              let type=UTType(original),type.conforms(to:.image),!type.conforms(to:.svg),
              let info=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w=info[kCGImagePropertyPixelWidth] as? Int,let h=info[kCGImagePropertyPixelHeight] as? Int,
              (1...100_000).contains(w),(1...100_000).contains(h),w*h<=100_000_000 else {
            throw LabError("无法解码这张图片。请使用不超过一亿像素的普通图片。")
        }
        var side=maxSide
        for _ in 0..<5 {
            let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,
              kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:side,
              kCGImageSourceShouldCacheImmediately:true]
            guard let image=CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
                  let canvas=CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,
                       bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
              else {throw LabError("图片缩放失败，请试试 PNG 或 JPEG。")}
            let bounds=CGRect(x:0,y:0,width:image.width,height:image.height)
            canvas.setFillColor(gray:1,alpha:1);canvas.fill(bounds)
            canvas.draw(image,in:bounds)
            let data=NSMutableData()
            guard let output=canvas.makeImage(),let writer=CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil)
              else {throw LabError("无法创建图片缩略图。")}
            CGImageDestinationAddImage(writer,output,[kCGImageDestinationLossyCompressionQuality:0.8] as CFDictionary)
            if CGImageDestinationFinalize(writer),data.length<=maxBytes {return data as Data}
            side=side*2/3
        }
        throw LabError("无法压缩这张图片，请选择尺寸较小的图。")
    }
}
