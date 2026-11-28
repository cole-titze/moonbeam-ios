//
//  PyroWaveDecoder.h
//  Moonbeam
//
//  Decodes PyroWave frames (Vibepollo hosts) on the GPU with the vendored
//  Metal port (third_party/pyrowave-metal) and returns NV12 pixel buffers for
//  the normal display path. 8-bit 4:2:0 with length-prefixed framing only.
//  iOS/iPadOS only.
//

#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

@interface PyroWaveDecoder : NSObject

/// True when this device's GPU can run the PyroWave decoder (Apple7 family and up).
+ (BOOL)isSupported;

- (nullable instancetype)initWithWidth:(int)width height:(int)height fullRange:(BOOL)fullRange;

/// Decodes one length-prefixed frame ([u32 LE count] then [u32 LE size][bytes]
/// per packet). Returns a retained NV12 pixel buffer, or NULL if the frame
/// couldn't be decoded.
- (nullable CVPixelBufferRef)copyDecodedFrame:(const uint8_t*)data length:(size_t)length CF_RETURNS_RETAINED;

@end

NS_ASSUME_NONNULL_END
