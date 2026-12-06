//
//  VNCTLS.h
//  Moonbeam
//
//  TLS for the VNC client's VeNCrypt security type, on top of an already
//  connected socket. Uses OpenSSL because Apple's TLS has no anonymous
//  ciphers, which TigerVNC's default (TLSVnc) needs.
//
//  One thread may read while another writes: every OpenSSL call holds a
//  lock, the socket is non-blocking, and waiting for the socket happens
//  outside the lock.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VNCTLS : NSObject

/// `anonymous`: anonymous Diffie-Hellman (VeNCrypt TLS* subtypes), no
/// certificate. Otherwise the server sends a certificate (X509* subtypes);
/// it isn't checked here, the caller compares its fingerprint.
- (instancetype)initWithSocket:(int)socket anonymous:(BOOL)anonymous;
- (instancetype)init NS_UNAVAILABLE;

/// Runs the TLS handshake. Leaves the socket non-blocking.
- (BOOL)handshakeWithTimeout:(int)seconds error:(NSString * _Nullable * _Nullable)error;

/// SHA-256 of the server's certificate as lowercase colon-separated hex
/// (the RDP client's format), or nil for anonymous TLS.
@property (nonatomic, readonly, nullable) NSString *certificateFingerprint;
/// e.g. "TLSv1.2 ECDHE-RSA-AES256-GCM-SHA384", for the log.
@property (nonatomic, readonly) NSString *sessionDescription;

/// Blocks until at least one byte arrives. Returns the byte count, 0 when
/// the connection closed, or -1 on an error.
- (NSInteger)readInto:(void *)buffer length:(NSInteger)length;

/// Blocks until everything is sent. Gives up after `seconds` without progress.
- (BOOL)writeBytes:(const void *)bytes length:(NSInteger)length timeout:(int)seconds;

@end

NS_ASSUME_NONNULL_END
