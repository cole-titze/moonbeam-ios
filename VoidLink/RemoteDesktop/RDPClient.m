//
//  RDPClient.m
//  Moonbeam
//

#import "RDPClient.h"

#include <stdatomic.h>
#include <freerdp/freerdp.h>
#include <freerdp/client.h>
#include <freerdp/addin.h>
#include <freerdp/client/channels.h>
#include <freerdp/client/cliprdr.h>
#include <freerdp/client/cmdline.h>
#include <freerdp/event.h>
#include <winpr/user.h>
#include <freerdp/codec/color.h>
#include <freerdp/error.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/graphics.h>
#include <freerdp/input.h>
#include <freerdp/scancode.h>
#include <freerdp/settings.h>
#include <winpr/synch.h>

NSErrorDomain const RDPClientErrorDomain = @"RDPClientErrorDomain";

// Same limits as the VNC client: refuse desktops that would need huge buffers.
static const UINT32 kMinWidth = 640, kMinHeight = 480;
static const UINT32 kMaxWidth = 8192, kMaxHeight = 4608;
static const UINT32 kMaxCursorSize = 384;

typedef struct {
    rdpContext common;
    void *client; // RDPClient, not retained: the client outlives its FreeRDP thread.
} MBContext;

typedef struct {
    rdpPointer pointer;
    CGImageRef image;
} MBPointer;

@interface RDPClient ()
- (void)deliverFrame;
- (void)cursorChanged:(nullable CGImageRef)image hotspot:(CGPoint)hotspot hidden:(BOOL)hidden;
- (BOOL)verifyCertificateWithFingerprint:(const char *)fingerprint subject:(const char *)subject issuer:(const char *)issuer;
- (void)clipboardConnected:(nullable CliprdrClientContext *)cliprdr;
- (nullable NSData *)clipboardTextAsUnicode;
- (void)receivedClipboardText:(NSString *)text;
@end

static RDPClient *ClientFor(rdpContext *context) {
    return (__bridge RDPClient *)((MBContext *)context)->client;
}

static CGImageRef CreateImage(const BYTE *data, size_t width, size_t height, size_t stride, CGBitmapInfo info) {
    CFDataRef bytes = CFDataCreate(NULL, data, (CFIndex)(stride * height));
    if (!bytes) {
        return NULL;
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(bytes);
    CFRelease(bytes);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(width, height, 8, 32, stride, colorSpace, info, provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    return image;
}

#pragma mark - FreeRDP callbacks (FreeRDP thread)

static BOOL BeginPaint(rdpContext *context) {
    HGDI_WND hwnd = context->gdi->primary->hdc->hwnd;
    hwnd->invalid->null = TRUE;
    hwnd->ninvalid = 0;
    return TRUE;
}

static BOOL EndPaint(rdpContext *context) {
    if (!context->gdi->primary->hdc->hwnd->invalid->null) {
        [ClientFor(context) deliverFrame];
    }
    return TRUE;
}

static BOOL DesktopSizeIsAllowed(rdpSettings *settings) {
    UINT32 width = freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth);
    UINT32 height = freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight);
    return width > 0 && height > 0 && width <= kMaxWidth && height <= kMaxHeight;
}

static BOOL DesktopResize(rdpContext *context) {
    rdpSettings *settings = context->settings;
    if (!DesktopSizeIsAllowed(settings) ||
        !gdi_resize(context->gdi, freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth),
                    freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight))) {
        return FALSE;
    }
    [ClientFor(context) deliverFrame];
    return TRUE;
}

static BOOL PointerNew(rdpContext *context, rdpPointer *pointer) {
    MBPointer *mbPointer = (MBPointer *)pointer;
    mbPointer->image = NULL;
    UINT32 width = pointer->width, height = pointer->height;
    if (width == 0 || height == 0 || width > kMaxCursorSize || height > kMaxCursorSize) {
        return TRUE; // Shown as the default arrow.
    }
    size_t stride = (size_t)width * 4;
    BYTE *pixels = calloc(height, stride);
    if (!pixels) {
        return FALSE;
    }
    if (freerdp_image_copy_from_pointer_data(pixels, PIXEL_FORMAT_BGRA32, (UINT32)stride, 0, 0, width, height,
                                             pointer->xorMaskData, pointer->lengthXorMask,
                                             pointer->andMaskData, pointer->lengthAndMask,
                                             pointer->xorBpp, &context->gdi->palette)) {
        mbPointer->image = CreateImage(pixels, width, height, stride,
                                       (CGBitmapInfo)kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaFirst);
    }
    free(pixels);
    return TRUE;
}

static void PointerFree(rdpContext *context, rdpPointer *pointer) {
    MBPointer *mbPointer = (MBPointer *)pointer;
    CGImageRelease(mbPointer->image);
    mbPointer->image = NULL;
}

static BOOL PointerSet(rdpContext *context, rdpPointer *pointer) {
    MBPointer *mbPointer = (MBPointer *)pointer;
    [ClientFor(context) cursorChanged:mbPointer->image hotspot:CGPointMake(pointer->xPos, pointer->yPos) hidden:NO];
    return TRUE;
}

static BOOL PointerSetNull(rdpContext *context) {
    [ClientFor(context) cursorChanged:NULL hotspot:CGPointZero hidden:YES];
    return TRUE;
}

static BOOL PointerSetDefault(rdpContext *context) {
    [ClientFor(context) cursorChanged:NULL hotspot:CGPointZero hidden:NO];
    return TRUE;
}

static BOOL PointerSetPosition(rdpContext *context, UINT32 x, UINT32 y) {
    return TRUE;
}

#pragma mark - Clipboard (CF_UNICODETEXT only)

static UINT CliprdrSendFormatList(CliprdrClientContext *cliprdr, BOOL hasText) {
    CLIPRDR_FORMAT format = {.formatId = CF_UNICODETEXT, .formatName = NULL};
    CLIPRDR_FORMAT_LIST list = {0};
    list.common.msgType = CB_FORMAT_LIST;
    list.numFormats = hasText ? 1 : 0;
    list.formats = hasText ? &format : NULL;
    return cliprdr->ClientFormatList(cliprdr, &list);
}

static UINT CliprdrMonitorReady(CliprdrClientContext *cliprdr, const CLIPRDR_MONITOR_READY *monitorReady) {
    CLIPRDR_GENERAL_CAPABILITY_SET general = {0};
    general.capabilitySetType = CB_CAPSTYPE_GENERAL;
    general.capabilitySetLength = CB_CAPSTYPE_GENERAL_LEN;
    general.version = CB_CAPS_VERSION_2;
    general.generalFlags = CB_USE_LONG_FORMAT_NAMES;
    CLIPRDR_CAPABILITIES capabilities = {0};
    capabilities.cCapabilitiesSets = 1;
    capabilities.capabilitySets = (CLIPRDR_CAPABILITY_SET *)&general;
    UINT status = cliprdr->ClientCapabilities(cliprdr, &capabilities);
    if (status != CHANNEL_RC_OK) {
        return status;
    }
    RDPClient *client = (__bridge RDPClient *)cliprdr->custom;
    return CliprdrSendFormatList(cliprdr, [client clipboardTextAsUnicode] != nil);
}

static UINT CliprdrServerCapabilities(CliprdrClientContext *cliprdr, const CLIPRDR_CAPABILITIES *capabilities) {
    return CHANNEL_RC_OK;
}

/// The PC's clipboard changed: fetch its text.
static UINT CliprdrServerFormatList(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_LIST *formatList) {
    CLIPRDR_FORMAT_LIST_RESPONSE response = {0};
    response.common.msgType = CB_FORMAT_LIST_RESPONSE;
    response.common.msgFlags = CB_RESPONSE_OK;
    UINT status = cliprdr->ClientFormatListResponse(cliprdr, &response);
    if (status != CHANNEL_RC_OK) {
        return status;
    }
    for (UINT32 i = 0; i < formatList->numFormats; i++) {
        if (formatList->formats[i].formatId == CF_UNICODETEXT) {
            CLIPRDR_FORMAT_DATA_REQUEST request = {0};
            request.common.msgType = CB_FORMAT_DATA_REQUEST;
            request.requestedFormatId = CF_UNICODETEXT;
            return cliprdr->ClientFormatDataRequest(cliprdr, &request);
        }
    }
    return CHANNEL_RC_OK;
}

static UINT CliprdrServerFormatListResponse(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_LIST_RESPONSE *response) {
    return CHANNEL_RC_OK;
}

static UINT CliprdrServerFormatDataResponse(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_DATA_RESPONSE *response) {
    if (!(response->common.msgFlags & CB_RESPONSE_OK) || !response->requestedFormatData) {
        return CHANNEL_RC_OK;
    }
    // UTF-16LE, usually with a terminating NUL.
    NSUInteger length = response->common.dataLen / 2;
    const unichar *units = (const unichar *)response->requestedFormatData;
    while (length > 0 && units[length - 1] == 0) {
        length--;
    }
    NSString *text = [[NSString alloc] initWithCharacters:units length:length];
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    if (text.length > 0) {
        [(__bridge RDPClient *)cliprdr->custom receivedClipboardText:text];
    }
    return CHANNEL_RC_OK;
}

/// The PC pastes: send the text offered with -setClipboardText:.
static UINT CliprdrServerFormatDataRequest(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_DATA_REQUEST *request) {
    NSData *data = request->requestedFormatId == CF_UNICODETEXT
        ? [(__bridge RDPClient *)cliprdr->custom clipboardTextAsUnicode] : nil;
    CLIPRDR_FORMAT_DATA_RESPONSE response = {0};
    response.common.msgType = CB_FORMAT_DATA_RESPONSE;
    response.common.msgFlags = data ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
    response.common.dataLen = (UINT32)data.length;
    response.requestedFormatData = data.bytes;
    return cliprdr->ClientFormatDataResponse(cliprdr, &response);
}

static void OnChannelConnected(void *context, const ChannelConnectedEventArgs *e) {
    if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) {
        CliprdrClientContext *cliprdr = (CliprdrClientContext *)e->pInterface;
        cliprdr->custom = ((MBContext *)context)->client;
        cliprdr->MonitorReady = CliprdrMonitorReady;
        cliprdr->ServerCapabilities = CliprdrServerCapabilities;
        cliprdr->ServerFormatList = CliprdrServerFormatList;
        cliprdr->ServerFormatListResponse = CliprdrServerFormatListResponse;
        cliprdr->ServerFormatDataResponse = CliprdrServerFormatDataResponse;
        cliprdr->ServerFormatDataRequest = CliprdrServerFormatDataRequest;
        [ClientFor((rdpContext *)context) clipboardConnected:cliprdr];
    }
}

static void OnChannelDisconnected(void *context, const ChannelDisconnectedEventArgs *e) {
    if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) {
        [ClientFor((rdpContext *)context) clipboardConnected:NULL];
    }
}

static BOOL PreConnect(freerdp *instance) {
    rdpContext *context = instance->context;
    return PubSub_SubscribeChannelConnected(context->pubSub, OnChannelConnected) >= 0 &&
           PubSub_SubscribeChannelDisconnected(context->pubSub, OnChannelDisconnected) >= 0;
}

static BOOL PostConnect(freerdp *instance) {
    rdpContext *context = instance->context;
    if (!DesktopSizeIsAllowed(context->settings) || !gdi_init(instance, PIXEL_FORMAT_BGRX32)) {
        return FALSE;
    }
    rdpPointer pointer = {0};
    pointer.size = sizeof(MBPointer);
    pointer.New = PointerNew;
    pointer.Free = PointerFree;
    pointer.Set = PointerSet;
    pointer.SetNull = PointerSetNull;
    pointer.SetDefault = PointerSetDefault;
    pointer.SetPosition = PointerSetPosition;
    graphics_register_pointer(context->graphics, &pointer);

    context->update->BeginPaint = BeginPaint;
    context->update->EndPaint = EndPaint;
    context->update->DesktopResize = DesktopResize;
    return TRUE;
}

static void PostDisconnect(freerdp *instance) {
    gdi_free(instance);
}

static DWORD VerifyCertificate(freerdp *instance, const char *host, UINT16 port, const char *commonName,
                               const char *subject, const char *issuer, const char *fingerprint, DWORD flags) {
    // 2 = accept for this session only. The app keeps its own trusted
    // fingerprints, so FreeRDP's known-hosts file is never written.
    return [ClientFor(instance->context) verifyCertificateWithFingerprint:fingerprint subject:subject issuer:issuer] ? 2 : 0;
}

static DWORD VerifyChangedCertificate(freerdp *instance, const char *host, UINT16 port, const char *commonName,
                                      const char *subject, const char *issuer, const char *fingerprint,
                                      const char *oldSubject, const char *oldIssuer, const char *oldFingerprint, DWORD flags) {
    return VerifyCertificate(instance, host, port, commonName, subject, issuer, fingerprint, flags);
}

static BOOL Authenticate(freerdp *instance, char **username, char **password, char **domain, rdp_auth_reason reason) {
    // The app asks for the login before connecting; there's nobody to ask
    // mid-connect, so go ahead only if a password was given.
    return *password && **password;
}

#pragma mark - RDPClient

@implementation RDPClient {
    NSString *_host;
    uint16_t _port;
    NSString *_username;
    NSString *_password;
    NSString *_domain;
    UINT32 _width;
    UINT32 _height;

    NSLock *_lock; // Guards _instance, _queue and _stopping.
    freerdp *_instance;
    NSMutableArray<dispatch_block_t> *_queue;
    BOOL _stopping;
    HANDLE _wakeEvent;
    BOOL _started;

    dispatch_semaphore_t _certificateSemaphore;
    BOOL _certificateRejected;

    // Guarded by _lock.
    CliprdrClientContext *_cliprdr;
    NSString *_clipboardText;

    // FreeRDP thread only.
    uint8_t _buttons;
    BOOL _framePending;
    atomic_bool _frameInFlight;
}

- (instancetype)initWithHost:(NSString *)host port:(uint16_t)port username:(NSString *)username
                    password:(NSString *)password domain:(NSString *)domain
                       width:(NSInteger)width height:(NSInteger)height {
    if ((self = [super init])) {
        _host = [host copy];
        _port = port;
        _username = [username copy];
        _password = [password copy];
        _domain = [domain copy];
        // Even widths only; some servers want multiples of 4.
        _width = (UINT32)MIN(MAX(width, (NSInteger)kMinWidth), (NSInteger)kMaxWidth) & ~3u;
        _height = (UINT32)MIN(MAX(height, (NSInteger)kMinHeight), (NSInteger)kMaxHeight);
        _lock = [NSLock new];
        _queue = [NSMutableArray array];
        _wakeEvent = CreateEventA(NULL, TRUE, FALSE, NULL);
        _certificateSemaphore = dispatch_semaphore_create(0);
        atomic_init(&_frameInFlight, false);
    }
    return self;
}

- (void)dealloc {
    if (_wakeEvent) {
        (void)CloseHandle(_wakeEvent);
    }
}

- (void)connect {
    NSAssert(NSThread.isMainThread, @"connect on the main thread");
    if (_started) {
        return;
    }
    _started = YES;
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        [self run];
    }];
    thread.name = @"RDP";
    thread.stackSize = 2 * 1024 * 1024;
    [thread start];
}

- (void)disconnect {
    [_lock lock];
    _stopping = YES;
    if (_instance) {
        (void)freerdp_abort_connect_context(_instance->context);
    }
    [_queue removeAllObjects];
    if (_wakeEvent) {
        (void)SetEvent(_wakeEvent);
    }
    [_lock unlock];
    dispatch_semaphore_signal(_certificateSemaphore);
}

- (BOOL)isStopping {
    [_lock lock];
    BOOL stopping = _stopping;
    [_lock unlock];
    return stopping;
}

#pragma mark Input (any thread)

- (void)enqueue:(dispatch_block_t)block {
    [_lock lock];
    if (!_stopping && _wakeEvent) {
        [_queue addObject:block];
        (void)SetEvent(_wakeEvent);
    }
    [_lock unlock];
}

- (void)sendPointerX:(NSInteger)x y:(NSInteger)y buttons:(uint8_t)buttons {
    UINT16 px = (UINT16)MIN(MAX(x, 0), 0xFFFF);
    UINT16 py = (UINT16)MIN(MAX(y, 0), 0xFFFF);
    [self enqueue:^{
        [self sendPointerOnThreadX:px y:py buttons:buttons];
    }];
}

- (void)sendScancode:(uint16_t)scancode extended:(BOOL)extended down:(BOOL)down {
    [self enqueue:^{
        rdpInput *input = self->_instance->context->input;
        (void)freerdp_input_send_keyboard_event_ex(input, down, FALSE, MAKE_RDP_SCANCODE(scancode & 0xFF, extended));
    }];
}

- (void)sendText:(NSString *)text {
    NSString *copy = [text copy];
    [self enqueue:^{
        rdpInput *input = self->_instance->context->input;
        for (NSUInteger i = 0; i < copy.length; i++) {
            unichar unit = [copy characterAtIndex:i];
            if (unit == '\n' || unit == '\r') {
                (void)freerdp_input_send_keyboard_event_ex(input, TRUE, FALSE, RDP_SCANCODE_RETURN);
                (void)freerdp_input_send_keyboard_event_ex(input, FALSE, FALSE, RDP_SCANCODE_RETURN);
                continue;
            }
            (void)freerdp_input_send_unicode_keyboard_event(input, 0, unit);
            (void)freerdp_input_send_unicode_keyboard_event(input, KBD_FLAGS_RELEASE, unit);
        }
    }];
}

- (void)setClipboardText:(NSString *)text {
    [_lock lock];
    _clipboardText = [text copy];
    CliprdrClientContext *cliprdr = _cliprdr;
    [_lock unlock];
    if (cliprdr) {
        [self enqueue:^{
            [self->_lock lock];
            CliprdrClientContext *current = self->_cliprdr;
            [self->_lock unlock];
            if (current) {
                (void)CliprdrSendFormatList(current, TRUE);
            }
        }];
    }
}

#pragma mark Clipboard (FreeRDP threads)

- (void)clipboardConnected:(nullable CliprdrClientContext *)cliprdr {
    [_lock lock];
    _cliprdr = cliprdr;
    [_lock unlock];
}

- (nullable NSData *)clipboardTextAsUnicode {
    [_lock lock];
    NSString *text = _clipboardText;
    [_lock unlock];
    if (text.length == 0) {
        return nil;
    }
    NSString *windowsText = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                             stringByReplacingOccurrencesOfString:@"\n" withString:@"\r\n"];
    NSMutableData *data = [[windowsText dataUsingEncoding:NSUTF16LittleEndianStringEncoding] mutableCopy];
    unichar terminator = 0;
    [data appendBytes:&terminator length:sizeof(terminator)];
    return data;
}

- (void)receivedClipboardText:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        id<RDPClientDelegate> delegate = self.delegate;
        if (!self.isStopping && [delegate respondsToSelector:@selector(rdpClient:didReceiveClipboard:)]) {
            [delegate rdpClient:self didReceiveClipboard:text];
        }
    });
}

#pragma mark FreeRDP thread

- (void)sendPointerOnThreadX:(UINT16)x y:(UINT16)y buttons:(uint8_t)buttons {
    rdpInput *input = _instance->context->input;
    uint8_t changed = buttons ^ _buttons;
    (void)freerdp_input_send_mouse_event(input, PTR_FLAGS_MOVE, x, y);
    static const struct { uint8_t mask; UINT16 flag; } kButtons[] = {
        {1, PTR_FLAGS_BUTTON1}, {4, PTR_FLAGS_BUTTON2}, {2, PTR_FLAGS_BUTTON3},
    };
    for (size_t i = 0; i < sizeof(kButtons) / sizeof(kButtons[0]); i++) {
        if (changed & kButtons[i].mask) {
            UINT16 flags = kButtons[i].flag | ((buttons & kButtons[i].mask) ? PTR_FLAGS_DOWN : 0);
            (void)freerdp_input_send_mouse_event(input, flags, x, y);
        }
    }
    // Wheel "buttons" scroll one notch (120) when pressed. A negative
    // rotation is 9-bit two's complement: -120 = 0x188.
    if ((changed & 8) && (buttons & 8)) {
        (void)freerdp_input_send_mouse_event(input, PTR_FLAGS_WHEEL | 0x0078, x, y);
    }
    if ((changed & 16) && (buttons & 16)) {
        (void)freerdp_input_send_mouse_event(input, PTR_FLAGS_WHEEL | PTR_FLAGS_WHEEL_NEGATIVE | 0x0088, x, y);
    }
    _buttons = buttons;
}

- (void)drainQueue {
    [_lock lock];
    NSArray<dispatch_block_t> *blocks = [_queue copy];
    [_queue removeAllObjects];
    (void)ResetEvent(_wakeEvent);
    [_lock unlock];
    for (dispatch_block_t block in blocks) {
        block();
    }
}

- (void)deliverFrame {
    if (atomic_exchange(&_frameInFlight, true)) {
        // The main queue hasn't taken the last frame yet; send this one after.
        _framePending = YES;
        return;
    }
    rdpGdi *gdi = _instance->context->gdi;
    CGImageRef image = CreateImage(gdi->primary_buffer, (size_t)gdi->width, (size_t)gdi->height, gdi->stride,
                                   (CGBitmapInfo)kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaNoneSkipFirst);
    if (!image) {
        atomic_store(&_frameInFlight, false);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.isStopping) {
            [self.delegate rdpClient:self didUpdateFramebuffer:image];
        }
        CGImageRelease(image);
        atomic_store(&self->_frameInFlight, false);
        [self enqueue:^{
            if (self->_framePending) {
                self->_framePending = NO;
                [self deliverFrame];
            }
        }];
    });
}

- (void)cursorChanged:(CGImageRef)image hotspot:(CGPoint)hotspot hidden:(BOOL)hidden {
    CGImageRef retained = image ? CGImageRetain(image) : NULL;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.isStopping) {
            [self.delegate rdpClient:self didChangeCursor:retained hotspot:hotspot hidden:hidden];
        }
        CGImageRelease(retained);
    });
}

- (BOOL)verifyCertificateWithFingerprint:(const char *)fingerprint subject:(const char *)subject issuer:(const char *)issuer {
    NSString *fingerprintString = fingerprint ? @(fingerprint) : @"";
    NSString *subjectString = subject ? @(subject) : @"";
    NSString *issuerString = issuer ? @(issuer) : @"";
    __block BOOL trusted = NO;
    dispatch_semaphore_t semaphore = _certificateSemaphore;
    dispatch_async(dispatch_get_main_queue(), ^{
        id<RDPClientDelegate> delegate = self.delegate;
        if (self.isStopping || !delegate || fingerprintString.length == 0) {
            dispatch_semaphore_signal(semaphore);
            return;
        }
        __block BOOL answered = NO;
        [delegate rdpClient:self shouldTrustCertificateWithFingerprint:fingerprintString subject:subjectString
                     issuer:issuerString completion:^(BOOL trust) {
            if (answered) {
                return;
            }
            answered = YES;
            trusted = trust;
            dispatch_semaphore_signal(semaphore);
        }];
    });
    dispatch_semaphore_wait(semaphore, DISPATCH_TIME_FOREVER);
    if (self.isStopping) {
        return NO;
    }
    if (!trusted) {
        _certificateRejected = YES;
    }
    return trusted;
}

- (void)configureSettings:(rdpSettings *)settings {
    NSString *username = _username;
    NSString *domain = _domain;
    NSRange slash = [username rangeOfString:@"\\"];
    if (slash.location != NSNotFound) {
        if (domain.length == 0) {
            domain = [username substringToIndex:slash.location];
        }
        username = [username substringFromIndex:slash.location + 1];
    }
    NSString *configPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"freerdp"];

    (void)freerdp_settings_set_string(settings, FreeRDP_ServerHostname, _host.UTF8String);
    (void)freerdp_settings_set_uint32(settings, FreeRDP_ServerPort, _port);
    (void)freerdp_settings_set_string(settings, FreeRDP_Username, username.UTF8String);
    (void)freerdp_settings_set_string(settings, FreeRDP_Password, _password.UTF8String);
    if (domain.length > 0) {
        (void)freerdp_settings_set_string(settings, FreeRDP_Domain, domain.UTF8String);
    }
    (void)freerdp_settings_set_string(settings, FreeRDP_ConfigPath, configPath.UTF8String);
    (void)freerdp_settings_set_uint32(settings, FreeRDP_DesktopWidth, _width);
    (void)freerdp_settings_set_uint32(settings, FreeRDP_DesktopHeight, _height);
    (void)freerdp_settings_set_uint32(settings, FreeRDP_ColorDepth, _lowBandwidth ? 16 : 32);
    if (_lowBandwidth) {
        (void)freerdp_set_connection_type(settings, CONNECTION_TYPE_BROADBAND_LOW);
    }
    if (_desktopScale >= 100 && _desktopScale <= 500) {
        // Windows takes a device scale of 100, 140 or 180 only.
        UINT32 device = _desktopScale < 125 ? 100 : (_desktopScale < 175 ? 140 : 180);
        (void)freerdp_settings_set_uint32(settings, FreeRDP_DesktopScaleFactor, (UINT32)_desktopScale);
        (void)freerdp_settings_set_uint32(settings, FreeRDP_DeviceScaleFactor, device);
    }
    // Here: the sound channel (rdpsnd, iOS backend). On the PC: Windows keeps it.
    (void)freerdp_settings_set_bool(settings, FreeRDP_AudioPlayback, _playsSoundHere);
    (void)freerdp_settings_set_bool(settings, FreeRDP_RemoteConsoleAudio, !_playsSoundHere && _playsSoundOnPC);
    (void)freerdp_settings_set_bool(settings, FreeRDP_RedirectClipboard, _syncsClipboard);
    (void)freerdp_settings_set_uint32(settings, FreeRDP_KeyboardLayout, 0x0409); // US
    (void)freerdp_settings_set_bool(settings, FreeRDP_SoftwareGdi, TRUE);
    (void)freerdp_settings_set_bool(settings, FreeRDP_SupportGraphicsPipeline, FALSE); // No GFX channel in this build.
    (void)freerdp_settings_set_bool(settings, FreeRDP_AutoLogonEnabled, _password.length > 0);
    // TLS or NLA only: legacy RDP security can't authenticate the server.
    (void)freerdp_settings_set_bool(settings, FreeRDP_RdpSecurity, FALSE);
    (void)freerdp_settings_set_bool(settings, FreeRDP_TlsSecurity, TRUE);
    (void)freerdp_settings_set_bool(settings, FreeRDP_NlaSecurity, TRUE);
    (void)freerdp_settings_set_bool(settings, FreeRDP_IgnoreCertificate, FALSE);
}

- (void)run {
    BOOL connected = NO;
    NSError *error = nil;
    freerdp *instance = freerdp_new();
    if (!instance) {
        [self finishWithError:[self errorWithCode:RDPClientErrorConnectionFailed message:@"Couldn't start the RDP client."]];
        return;
    }
    instance->ContextSize = sizeof(MBContext);
    if (!freerdp_context_new(instance)) {
        freerdp_free(instance);
        [self finishWithError:[self errorWithCode:RDPClientErrorConnectionFailed message:@"Couldn't start the RDP client."]];
        return;
    }
    ((MBContext *)instance->context)->client = (__bridge void *)self;
    // Channels are built into the library; without this FreeRDP looks for
    // plugin files (its own client registers it in freerdp_client_context_new).
    (void)freerdp_register_addin_provider(freerdp_channels_load_static_addin_entry, 0);
    instance->PreConnect = PreConnect;
    instance->LoadChannels = freerdp_client_load_channels;
    instance->PostConnect = PostConnect;
    instance->PostDisconnect = PostDisconnect;
    instance->VerifyCertificateEx = VerifyCertificate;
    instance->VerifyChangedCertificateEx = VerifyChangedCertificate;
    instance->AuthenticateEx = Authenticate;
    [self configureSettings:instance->context->settings];

    [_lock lock];
    BOOL stopping = _stopping;
    if (!stopping) {
        _instance = instance;
    }
    [_lock unlock];

    if (!stopping && freerdp_connect(instance)) {
        connected = YES;
        rdpSettings *settings = instance->context->settings;
        NSInteger width = freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth);
        NSInteger height = freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self.isStopping) {
                [self.delegate rdpClient:self didConnectWithWidth:width height:height];
            }
        });
        [self runLoop:instance];
    }
    error = [self errorForInstance:instance connected:connected];

    [_lock lock];
    _instance = NULL;
    [_queue removeAllObjects];
    [_lock unlock];
    if (connected) {
        (void)freerdp_disconnect(instance);
    }
    freerdp_context_free(instance);
    freerdp_free(instance);
    [self finishWithError:error];
}

- (void)runLoop:(freerdp *)instance {
    rdpContext *context = instance->context;
    while (!self.isStopping && !freerdp_shall_disconnect_context(context)) {
        HANDLE handles[MAXIMUM_WAIT_OBJECTS] = {0};
        DWORD count = 0;
        handles[count++] = _wakeEvent;
        DWORD added = freerdp_get_event_handles(context, &handles[count], MAXIMUM_WAIT_OBJECTS - count);
        if (added == 0) {
            break;
        }
        count += added;
        if (WaitForMultipleObjects(count, handles, FALSE, 250) == WAIT_FAILED) {
            break;
        }
        [self drainQueue];
        if (!freerdp_check_event_handles(context)) {
            break;
        }
    }
}

- (nullable NSError *)errorForInstance:(freerdp *)instance connected:(BOOL)connected {
    if (self.isStopping) {
        return [self errorWithCode:RDPClientErrorCancelled message:@"Cancelled."];
    }
    if (_certificateRejected) {
        return [self errorWithCode:RDPClientErrorCertificateRejected message:@"The computer's certificate wasn't trusted."];
    }
    UINT32 code = freerdp_get_last_error(instance->context);
    switch (code) {
        case FREERDP_ERROR_LOGOFF_BY_USER:
        case FREERDP_ERROR_RPC_INITIATED_DISCONNECT_BY_USER:
            return nil; // Signed out or disconnected from the remote side.
        case FREERDP_ERROR_SUCCESS:
            return connected ? nil : [self errorWithCode:RDPClientErrorConnectionFailed message:[NSString stringWithFormat:@"Couldn't connect to %@.", _host]];
        case FREERDP_ERROR_AUTHENTICATION_FAILED:
        case FREERDP_ERROR_CONNECT_LOGON_FAILURE:
        case FREERDP_ERROR_CONNECT_WRONG_PASSWORD:
        case FREERDP_ERROR_CONNECT_NO_OR_MISSING_CREDENTIALS:
            return [self errorWithCode:RDPClientErrorAuthenticationFailed message:@"The user name or password is incorrect."];
        case FREERDP_ERROR_CONNECT_ACCOUNT_LOCKED_OUT:
            return [self errorWithCode:RDPClientErrorAuthenticationFailed message:@"This account is locked."];
        case FREERDP_ERROR_CONNECT_ACCOUNT_DISABLED:
        case FREERDP_ERROR_CONNECT_ACCOUNT_EXPIRED:
            return [self errorWithCode:RDPClientErrorAuthenticationFailed message:@"This account is disabled or expired."];
        case FREERDP_ERROR_CONNECT_PASSWORD_EXPIRED:
        case FREERDP_ERROR_CONNECT_PASSWORD_CERTAINLY_EXPIRED:
        case FREERDP_ERROR_CONNECT_PASSWORD_MUST_CHANGE:
            return [self errorWithCode:RDPClientErrorAuthenticationFailed message:@"The password has expired. Change it on the computer, then try again."];
        case FREERDP_ERROR_CONNECT_ACCOUNT_RESTRICTION:
        case FREERDP_ERROR_CONNECT_LOGON_TYPE_NOT_GRANTED:
            return [self errorWithCode:RDPClientErrorAuthenticationFailed message:@"This account isn't allowed to sign in remotely."];
        case FREERDP_ERROR_CONNECT_TRANSPORT_FAILED:
            if (connected) {
                return [self errorWithCode:RDPClientErrorConnectionLost message:[NSString stringWithFormat:@"The connection to %@ was lost.", _host]];
            }
            __attribute__((fallthrough)); // It never connected.
        case FREERDP_ERROR_DNS_NAME_NOT_FOUND:
        case FREERDP_ERROR_CONNECT_FAILED:
            return [self errorWithCode:RDPClientErrorConnectionFailed message:[NSString stringWithFormat:@"Couldn't reach %@. Check that Remote Desktop is turned on.", _host]];
        default: {
            const char *description = freerdp_get_last_error_string(code);
            NSString *message = description ? @(description) : [NSString stringWithFormat:@"Error 0x%08X.", code];
            return [self errorWithCode:RDPClientErrorConnectionFailed message:message];
        }
    }
}

- (NSError *)errorWithCode:(RDPClientError)code message:(NSString *)message {
    return [NSError errorWithDomain:RDPClientErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}

- (void)finishWithError:(nullable NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate rdpClient:self didDisconnectWithError:error];
    });
}

@end
