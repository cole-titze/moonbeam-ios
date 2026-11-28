//
//  PyroWaveDecoder.mm
//  Moonbeam
//

#import "PyroWaveDecoder.h"
#import <Metal/Metal.h>
#include "../../third_party/pyrowave-metal/pyrowave_metal.h"

// Copies PyroWave's three planes (Y, Cb, Cr) into an NV12 pixel buffer's planes.
static NSString* const kPlanesToNV12Source = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"kernel void planes_to_nv12(texture2d<float, access::read> y [[texture(0)]],\n"
"                           texture2d<float, access::read> cb [[texture(1)]],\n"
"                           texture2d<float, access::read> cr [[texture(2)]],\n"
"                           texture2d<float, access::write> outY [[texture(3)]],\n"
"                           texture2d<float, access::write> outC [[texture(4)]],\n"
"                           uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x < outY.get_width() && gid.y < outY.get_height()) {\n"
"        outY.write(y.read(gid), gid);\n"
"    }\n"
"    if ((gid.x & 1) == 0 && (gid.y & 1) == 0) {\n"
"        uint2 c = gid / 2;\n"
"        if (c.x < outC.get_width() && c.y < outC.get_height()) {\n"
"            outC.write(float4(cb.read(c).r, cr.read(c).r, 0.0, 1.0), c);\n"
"        }\n"
"    }\n"
"}\n";

@implementation PyroWaveDecoder {
    int _width;
    int _height;
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    id<MTLComputePipelineState> _toNV12;
    id<MTLTexture> _planes[3];
    pyrowave_device _pwDevice;
    pyrowave_decoder _pwDecoder;
    CVPixelBufferPoolRef _pool;
    CVMetalTextureCacheRef _textureCache;
}

+ (BOOL)isSupported {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    return device != nil && pyrowave_device_is_supported((__bridge void*)device);
}

- (nullable instancetype)initWithWidth:(int)width height:(int)height fullRange:(BOOL)fullRange {
    self = [super init];
    if (!self) return nil;
    _width = width;
    _height = height;

    _device = MTLCreateSystemDefaultDevice();
    if (!_device || !pyrowave_device_is_supported((__bridge void*)_device)) {
        NSLog(@"[PyroWave] GPU not supported");
        return nil;
    }
    _queue = [_device newCommandQueue];

    pyrowave_device_create_info deviceInfo = {};
    deviceInfo.mtl_device = (__bridge void*)_device;
    pyrowave_result res = pyrowave_device_create(&deviceInfo, &_pwDevice);
    if (res != PYROWAVE_SUCCESS) {
        NSLog(@"[PyroWave] device create failed: %s", pyrowave_result_to_string(res));
        return nil;
    }
    pyrowave_decoder_create_info decoderInfo = {};
    decoderInfo.device = _pwDevice;
    decoderInfo.width = width;
    decoderInfo.height = height;
    decoderInfo.chroma = PYROWAVE_CHROMA_SUBSAMPLING_420;
    res = pyrowave_decoder_create(&decoderInfo, &_pwDecoder);
    if (res != PYROWAVE_SUCCESS) {
        NSLog(@"[PyroWave] decoder create failed: %s", pyrowave_result_to_string(res));
        return nil;
    }

    // Decoder output planes, private to the GPU.
    for (int i = 0; i < 3; i++) {
        int w = i == 0 ? width : width / 2;
        int h = i == 0 ? height : height / 2;
        MTLTextureDescriptor* desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                       width:w height:h mipmapped:NO];
        desc.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
        desc.storageMode = MTLStorageModePrivate;
        _planes[i] = [_device newTextureWithDescriptor:desc];
    }

    NSError* error = nil;
    id<MTLLibrary> library = [_device newLibraryWithSource:kPlanesToNV12Source options:nil error:&error];
    id<MTLFunction> function = [library newFunctionWithName:@"planes_to_nv12"];
    _toNV12 = function ? [_device newComputePipelineStateWithFunction:function error:&error] : nil;
    if (!_toNV12) {
        NSLog(@"[PyroWave] NV12 pipeline failed: %@", error);
        return nil;
    }

    // NV12 output buffers. The stream uses the default Moonlight colorspace
    // (Rec. 601), in the range requested at setup.
    NSDictionary* attrs = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                                                          : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
        (id)kCVPixelBufferWidthKey: @(width),
        (id)kCVPixelBufferHeightKey: @(height),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (id)kCVPixelBufferMetalCompatibilityKey: @YES,
    };
    if (CVPixelBufferPoolCreate(kCFAllocatorDefault, NULL, (__bridge CFDictionaryRef)attrs, &_pool) != kCVReturnSuccess
        || CVMetalTextureCacheCreate(kCFAllocatorDefault, NULL, _device, NULL, &_textureCache) != kCVReturnSuccess) {
        NSLog(@"[PyroWave] pixel buffer setup failed");
        return nil;
    }
    return self;
}

- (void)dealloc {
    if (_pwDecoder) pyrowave_decoder_destroy(_pwDecoder);
    if (_pwDevice) pyrowave_device_destroy(_pwDevice);
    if (_pool) CVPixelBufferPoolRelease(_pool);
    if (_textureCache) CFRelease(_textureCache);
}

static uint32_t ReadLE32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

- (nullable CVPixelBufferRef)copyDecodedFrame:(const uint8_t*)data length:(size_t)length {
    if (length < 4) return NULL;
    uint32_t count = ReadLE32(data);
    size_t offset = 4;
    pyrowave_decoder_clear(_pwDecoder);
    for (uint32_t i = 0; i < count; i++) {
        if (offset + 4 > length) return NULL;
        uint32_t size = ReadLE32(data + offset);
        offset += 4;
        if (size > length - offset) return NULL;
        if (pyrowave_decoder_push_packet(_pwDecoder, data + offset, size) != PYROWAVE_SUCCESS) {
            NSLog(@"[PyroWave] corrupt packet %u of %u", i, count);
            return NULL;
        }
        offset += size;
    }
    // Length-prefixed frames arrive whole (any loss drops the frame upstream).
    if (!pyrowave_decoder_decode_is_ready(_pwDecoder, false)) return NULL;

    CVPixelBufferRef pixelBuffer = NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pool, &pixelBuffer) != kCVReturnSuccess) return NULL;
    // Rec. 601 matrix; the stream doesn't request another colorspace.
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_SMPTE_C, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);

    CVMetalTextureRef yRef = NULL, cRef = NULL;
    CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _textureCache, pixelBuffer, NULL,
                                              MTLPixelFormatR8Unorm, _width, _height, 0, &yRef);
    CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _textureCache, pixelBuffer, NULL,
                                              MTLPixelFormatRG8Unorm, _width / 2, _height / 2, 1, &cRef);
    id<MTLTexture> outY = yRef ? CVMetalTextureGetTexture(yRef) : nil;
    id<MTLTexture> outC = cRef ? CVMetalTextureGetTexture(cRef) : nil;
    BOOL ok = outY != nil && outC != nil;

    if (ok) {
        id<MTLCommandBuffer> commandBuffer = [_queue commandBuffer];
        pyrowave_gpu_buffers buffers = {};
        for (int i = 0; i < 3; i++) buffers.planes[i] = (__bridge void*)_planes[i];
        ok = pyrowave_decoder_decode_gpu_buffer(_pwDecoder, (__bridge void*)commandBuffer, &buffers) == PYROWAVE_SUCCESS;
        if (ok) {
            id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
            [encoder setComputePipelineState:_toNV12];
            [encoder setTexture:_planes[0] atIndex:0];
            [encoder setTexture:_planes[1] atIndex:1];
            [encoder setTexture:_planes[2] atIndex:2];
            [encoder setTexture:outY atIndex:3];
            [encoder setTexture:outC atIndex:4];
            MTLSize threadsPerGroup = MTLSizeMake(16, 16, 1);
            MTLSize groups = MTLSizeMake((_width + 15) / 16, (_height + 15) / 16, 1);
            [encoder dispatchThreadgroups:groups threadsPerThreadgroup:threadsPerGroup];
            [encoder endEncoding];
            [commandBuffer commit];
            [commandBuffer waitUntilCompleted];
            ok = commandBuffer.status == MTLCommandBufferStatusCompleted;
        }
    }

    if (yRef) CFRelease(yRef);
    if (cRef) CFRelease(cRef);
    if (!ok) {
        CVPixelBufferRelease(pixelBuffer);
        return NULL;
    }
    return pixelBuffer;
}

@end
