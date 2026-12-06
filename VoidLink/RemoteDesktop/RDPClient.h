//
//  RDPClient.h
//  Moonbeam
//
//  A thin wrapper around FreeRDP: connects with TLS or NLA, draws the desktop
//  with FreeRDP's software GDI and sends mouse and keyboard input. FreeRDP
//  runs on its own thread; delegate callbacks arrive on the main queue.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const RDPClientErrorDomain;

typedef NS_ERROR_ENUM(RDPClientErrorDomain, RDPClientError) {
    RDPClientErrorConnectionFailed = 1,
    RDPClientErrorAuthenticationFailed = 2,
    RDPClientErrorCertificateRejected = 3,
    RDPClientErrorCancelled = 4,
    /// The network dropped after connecting (not a sign-out or a disconnect from the PC).
    RDPClientErrorConnectionLost = 5,
};

@class RDPClient;

@protocol RDPClientDelegate <NSObject>
/// Called for every server certificate the system doesn't already trust
/// (RDP hosts usually have self-signed ones). Called on the main queue.
- (void)rdpClient:(RDPClient *)client
    shouldTrustCertificateWithFingerprint:(NSString *)fingerprint
                                  subject:(NSString *)subject
                                   issuer:(NSString *)issuer
                               completion:(void (^)(BOOL trust))completion;
- (void)rdpClient:(RDPClient *)client didConnectWithWidth:(NSInteger)width height:(NSInteger)height;
- (void)rdpClient:(RDPClient *)client didUpdateFramebuffer:(CGImageRef)image;
/// `image` is nil when the server hides the cursor or wants the default arrow.
- (void)rdpClient:(RDPClient *)client didChangeCursor:(nullable CGImageRef)image hotspot:(CGPoint)hotspot hidden:(BOOL)hidden;
/// `error` is nil when the session ended normally (the user signed out or the server closed it).
- (void)rdpClient:(RDPClient *)client didDisconnectWithError:(nullable NSError *)error;
@optional
/// Text the PC copied (Clipboard on).
- (void)rdpClient:(RDPClient *)client didReceiveClipboard:(NSString *)text;
@end

@interface RDPClient : NSObject

@property (nonatomic, weak, nullable) id<RDPClientDelegate> delegate;
/// Windows' display scale in percent (100–500); 0 leaves it to Windows. Set before -connect.
@property (nonatomic) NSInteger desktopScale;
/// Sound plays on the PC's own speakers instead of not at all.
@property (nonatomic) BOOL playsSoundOnPC;
/// No wallpaper, font smoothing or animations, and 16-bit colour.
@property (nonatomic) BOOL lowBandwidth;
/// Sound plays on this device (takes precedence over playsSoundOnPC).
@property (nonatomic) BOOL playsSoundHere;
/// Shares text both ways over the clipboard channel.
@property (nonatomic) BOOL syncsClipboard;

/// `username` may be "DOMAIN\\user" or "user@domain"; `domain` overrides the parsed one when non-empty.
/// `width`/`height` are the requested desktop size and get clamped to a supported range.
- (instancetype)initWithHost:(NSString *)host
                        port:(uint16_t)port
                    username:(NSString *)username
                    password:(NSString *)password
                      domain:(NSString *)domain
                       width:(NSInteger)width
                      height:(NSInteger)height NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)connect;
- (void)disconnect;

/// Pointer position in desktop pixels and a VNC-style button mask:
/// 1 left, 2 middle, 4 right, 8 wheel up, 16 wheel down.
- (void)sendPointerX:(NSInteger)x y:(NSInteger)y buttons:(uint8_t)buttons NS_SWIFT_NAME(sendPointer(x:y:buttons:));
/// A PC (set 1) scancode; `extended` for the E0-prefixed keys (arrows, right Ctrl/Alt, ...).
- (void)sendScancode:(uint16_t)scancode extended:(BOOL)extended down:(BOOL)down;
/// Types text as Unicode key events (for the on-screen keyboard).
- (void)sendText:(NSString *)text;
/// Offers text to the PC's clipboard (Clipboard on); the PC fetches it on paste.
- (void)setClipboardText:(NSString *)text;

@end

NS_ASSUME_NONNULL_END
