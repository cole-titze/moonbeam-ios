//
//  VNCTLS.m
//  Moonbeam
//

#import "VNCTLS.h"

#include <fcntl.h>
#include <poll.h>
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/x509.h>

@implementation VNCTLS {
    int _socket;
    SSL_CTX *_context;
    SSL *_ssl;
    NSLock *_lock;
}

- (instancetype)initWithSocket:(int)socket anonymous:(BOOL)anonymous {
    if ((self = [super init])) {
        _socket = socket;
        _lock = [[NSLock alloc] init];
        _context = SSL_CTX_new(TLS_client_method());
        if (_context) {
            SSL_CTX_set_min_proto_version(_context, TLS1_2_VERSION);
            if (anonymous) {
                // Anonymous key exchange only exists up to TLS 1.2, and
                // OpenSSL only allows it at security level 0.
                SSL_CTX_set_max_proto_version(_context, TLS1_2_VERSION);
                SSL_CTX_set_cipher_list(_context, "aNULL:!eNULL:@SECLEVEL=0");
            }
            // The certificate is checked by fingerprint (trust on first use);
            // VNC servers almost always use self-signed certificates.
            SSL_CTX_set_verify(_context, SSL_VERIFY_NONE, NULL);
            // A write retried after WANT_WRITE may pass a different pointer.
            SSL_CTX_set_mode(_context, SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER);
            _ssl = SSL_new(_context);
            if (_ssl) {
                SSL_set_fd(_ssl, socket);
            }
        }
    }
    return self;
}

- (void)dealloc {
    if (_ssl) {
        SSL_free(_ssl);
    }
    if (_context) {
        SSL_CTX_free(_context);
    }
}

/// Waits for the socket. Returns NO on a timeout or when it's closed/broken.
static BOOL waitForSocket(int fd, short events, int milliseconds) {
    struct pollfd p = { .fd = fd, .events = events, .revents = 0 };
    int result;
    do {
        result = poll(&p, 1, milliseconds);
    } while (result < 0 && errno == EINTR);
    if (result <= 0) {
        return NO;
    }
    // POLLHUP with data still buffered is fine: let OpenSSL read it.
    return (p.revents & (events | POLLHUP)) != 0 && (p.revents & (POLLERR | POLLNVAL)) == 0;
}

static NSString *lastErrorString(void) {
    unsigned long code = ERR_peek_last_error();
    if (code == 0) {
        return @"";
    }
    char buffer[256];
    ERR_error_string_n(code, buffer, sizeof(buffer));
    return @(buffer);
}

- (BOOL)handshakeWithTimeout:(int)seconds error:(NSString **)error {
    if (!_ssl) {
        if (error) *error = @"Couldn't start TLS.";
        return NO;
    }
    int flags = fcntl(_socket, F_GETFL, 0);
    fcntl(_socket, F_SETFL, flags | O_NONBLOCK);

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (YES) {
        [_lock lock];
        ERR_clear_error();
        int result = SSL_connect(_ssl);
        int code = SSL_get_error(_ssl, result);
        NSString *reason = result == 1 ? nil : lastErrorString();
        [_lock unlock];
        if (result == 1) {
            return YES;
        }
        int remaining = (int)([deadline timeIntervalSinceNow] * 1000);
        if ((code == SSL_ERROR_WANT_READ || code == SSL_ERROR_WANT_WRITE) && remaining > 0) {
            if (waitForSocket(_socket, code == SSL_ERROR_WANT_READ ? POLLIN : POLLOUT, remaining)) {
                continue;
            }
            if (error) *error = @"The TLS handshake timed out.";
            return NO;
        }
        NSLog(@"VNC: TLS handshake failed (%d): %@", code, reason);
        if (error) *error = reason.length > 0 ? [NSString stringWithFormat:@"The TLS handshake failed (%@).", reason] : @"The TLS handshake failed.";
        return NO;
    }
}

- (NSString *)certificateFingerprint {
    [_lock lock];
    X509 *certificate = _ssl ? SSL_get1_peer_certificate(_ssl) : NULL;
    [_lock unlock];
    if (!certificate) {
        return nil;
    }
    unsigned char digest[EVP_MAX_MD_SIZE];
    unsigned int length = 0;
    BOOL ok = X509_digest(certificate, EVP_sha256(), digest, &length) == 1;
    X509_free(certificate);
    if (!ok) {
        return nil;
    }
    NSMutableString *hex = [NSMutableString stringWithCapacity:length * 3];
    for (unsigned int i = 0; i < length; i++) {
        [hex appendFormat:i == 0 ? @"%02x" : @":%02x", digest[i]];
    }
    return hex;
}

- (NSString *)sessionDescription {
    [_lock lock];
    NSString *description = _ssl ? [NSString stringWithFormat:@"%s %s", SSL_get_version(_ssl), SSL_get_cipher_name(_ssl)] : @"";
    [_lock unlock];
    return description;
}

- (NSInteger)readInto:(void *)buffer length:(NSInteger)length {
    if (length <= 0) {
        return 0;
    }
    int chunk = (int)MIN(length, (NSInteger)INT_MAX);
    while (YES) {
        [_lock lock];
        ERR_clear_error();
        int result = SSL_read(_ssl, buffer, chunk);
        int code = SSL_get_error(_ssl, result);
        [_lock unlock];
        if (result > 0) {
            return result;
        }
        switch (code) {
            case SSL_ERROR_WANT_READ:
                // Wakes up when disconnect() shuts the socket down.
                if (!waitForSocket(_socket, POLLIN, -1)) return -1;
                break;
            case SSL_ERROR_WANT_WRITE:
                if (!waitForSocket(_socket, POLLOUT, 10000)) return -1;
                break;
            case SSL_ERROR_ZERO_RETURN:
                return 0;
            default:
                return result == 0 ? 0 : -1;
        }
    }
}

- (BOOL)writeBytes:(const void *)bytes length:(NSInteger)length timeout:(int)seconds {
    NSInteger sent = 0;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (sent < length) {
        int chunk = (int)MIN(length - sent, (NSInteger)INT_MAX);
        [_lock lock];
        ERR_clear_error();
        int result = SSL_write(_ssl, (const uint8_t *)bytes + sent, chunk);
        int code = SSL_get_error(_ssl, result);
        [_lock unlock];
        if (result > 0) {
            sent += result;
            deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
            continue;
        }
        if ([deadline timeIntervalSinceNow] <= 0) {
            return NO;
        }
        switch (code) {
            case SSL_ERROR_WANT_WRITE:
                if (!waitForSocket(_socket, POLLOUT, seconds * 1000)) return NO;
                break;
            case SSL_ERROR_WANT_READ:
                // Needs a record from the server; the read thread may take the
                // data first, so retry soon instead of waiting for it.
                waitForSocket(_socket, POLLIN, 50);
                break;
            default:
                return NO;
        }
    }
    return YES;
}

@end
