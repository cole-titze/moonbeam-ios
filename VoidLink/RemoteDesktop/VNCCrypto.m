//
//  VNCCrypto.m
//  Moonbeam
//

#import "VNCCrypto.h"

#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>
#include <openssl/bn.h>
#include <openssl/evp.h>
#include <openssl/rsa.h>
#include <openssl/x509.h>

@implementation VNCCrypto

+ (nullable NSData *)vncAuthResponseForChallenge:(NSData *)challenge password:(NSString *)password {
    if (challenge.length != 16) {
        return nil;
    }
    // The key is the first 8 bytes of the password, zero padded. VNC's DES
    // uses each key byte with its bit order reversed.
    uint8_t key[8] = {0};
    NSData *passwordData = [password dataUsingEncoding:NSISOLatin1StringEncoding allowLossyConversion:YES] ?: [NSData data];
    memcpy(key, passwordData.bytes, MIN(passwordData.length, sizeof(key)));
    for (int i = 0; i < 8; i++) {
        uint8_t b = key[i], reversed = 0;
        for (int bit = 0; bit < 8; bit++) {
            if (b & (1 << bit)) {
                reversed |= (uint8_t)(0x80 >> bit);
            }
        }
        key[i] = reversed;
    }

    uint8_t output[16];
    size_t outputLength = 0;
    CCCryptorStatus status = CCCrypt(kCCEncrypt, kCCAlgorithmDES, kCCOptionECBMode,
                                     key, kCCKeySizeDES, NULL,
                                     challenge.bytes, 16, output, sizeof(output), &outputLength);
    if (status != kCCSuccess || outputLength != 16) {
        return nil;
    }
    return [NSData dataWithBytes:output length:16];
}

// Writes bn as a big-endian number padded to exactly length bytes.
static BOOL writePadded(const BIGNUM *bn, uint8_t *out, int length) {
    return BN_bn2binpad(bn, out, length) == length;
}

+ (nullable NSData *)ardResponseWithGenerator:(uint16_t)generator
                                        prime:(NSData *)prime
                                    serverKey:(NSData *)serverKey
                                     username:(NSString *)username
                                     password:(NSString *)password {
    int keyLength = (int)prime.length;
    if (keyLength == 0 || keyLength > 1024 || serverKey.length != prime.length) {
        return nil;
    }

    NSMutableData *result = nil;
    BN_CTX *ctx = BN_CTX_new();
    BIGNUM *p = BN_bin2bn(prime.bytes, keyLength, NULL);
    BIGNUM *g = BN_new();
    BIGNUM *serverPublic = BN_bin2bn(serverKey.bytes, keyLength, NULL);
    BIGNUM *privateKey = BN_new();
    BIGNUM *clientPublic = BN_new();
    BIGNUM *shared = BN_new();
    uint8_t *sharedBytes = calloc(1, keyLength);
    uint8_t *clientPublicBytes = calloc(1, keyLength);

    if (!ctx || !p || !g || !serverPublic || !privateKey || !clientPublic || !shared || !sharedBytes || !clientPublicBytes) {
        goto cleanup;
    }
    if (!BN_set_word(g, generator) ||
        !BN_rand_range(privateKey, p) ||
        !BN_mod_exp(clientPublic, g, privateKey, p, ctx) ||
        !BN_mod_exp(shared, serverPublic, privateKey, p, ctx) ||
        !writePadded(shared, sharedBytes, keyLength) ||
        !writePadded(clientPublic, clientPublicBytes, keyLength)) {
        goto cleanup;
    }

    {
        // AES key = MD5 of the shared secret.
        uint8_t aesKey[CC_MD5_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        CC_MD5(sharedBytes, (CC_LONG)keyLength, aesKey);
#pragma clang diagnostic pop

        // 64 bytes of NUL-terminated username then 64 of password; the rest
        // of each half is random filler.
        uint8_t credentials[128];
        if (SecRandomCopyBytes(kSecRandomDefault, sizeof(credentials), credentials) != errSecSuccess) {
            goto cleanup;
        }
        NSData *user = [username dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
        NSData *pass = [password dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
        size_t userLength = MIN(user.length, (size_t)63);
        size_t passLength = MIN(pass.length, (size_t)63);
        memcpy(credentials, user.bytes, userLength);
        credentials[userLength] = 0;
        memcpy(credentials + 64, pass.bytes, passLength);
        credentials[64 + passLength] = 0;

        uint8_t encrypted[128];
        size_t encryptedLength = 0;
        CCCryptorStatus status = CCCrypt(kCCEncrypt, kCCAlgorithmAES128, kCCOptionECBMode,
                                         aesKey, kCCKeySizeAES128, NULL,
                                         credentials, sizeof(credentials),
                                         encrypted, sizeof(encrypted), &encryptedLength);
        memset(credentials, 0, sizeof(credentials));
        if (status != kCCSuccess || encryptedLength != sizeof(encrypted)) {
            goto cleanup;
        }
        result = [NSMutableData dataWithBytes:encrypted length:sizeof(encrypted)];
        [result appendBytes:clientPublicBytes length:keyLength];
    }

cleanup:
    if (sharedBytes) {
        memset(sharedBytes, 0, keyLength);
        free(sharedBytes);
    }
    free(clientPublicBytes);
    BN_clear_free(privateKey);
    BN_clear_free(shared);
    BN_free(clientPublic);
    BN_free(serverPublic);
    BN_free(g);
    BN_free(p);
    BN_CTX_free(ctx);
    return result;
}

// A credential slot: UTF-8, NUL-terminated, random filler up to 64 bytes.
static void fillCredentialSlot(uint8_t *slot, NSString *value) {
    arc4random_buf(slot, 64);
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    size_t length = MIN(data.length, (size_t)63);
    memcpy(slot, data.bytes, length);
    slot[length] = 0;
}

+ (nullable NSData *)macRSALoginWithPublicKey:(NSData *)publicKeyDER
                                       aesKey:(NSData *)aesKey
                                     username:(NSString *)username
                                     password:(NSString *)password {
    if (aesKey.length != kCCKeySizeAES128 || publicKeyDER.length == 0) {
        return nil;
    }
    uint8_t credentials[128];
    fillCredentialSlot(credentials, username);
    fillCredentialSlot(credentials + 64, password);
    uint8_t encryptedCredentials[128];
    size_t encryptedLength = 0;
    CCCryptorStatus status = CCCrypt(kCCEncrypt, kCCAlgorithmAES128, kCCOptionECBMode,
                                     aesKey.bytes, kCCKeySizeAES128, NULL,
                                     credentials, sizeof(credentials),
                                     encryptedCredentials, sizeof(encryptedCredentials), &encryptedLength);
    memset(credentials, 0, sizeof(credentials));
    if (status != kCCSuccess || encryptedLength != sizeof(encryptedCredentials)) {
        return nil;
    }

    NSMutableData *result = nil;
    const unsigned char *der = publicKeyDER.bytes;
    EVP_PKEY *key = d2i_PUBKEY(NULL, &der, (long)publicKeyDER.length);
    EVP_PKEY_CTX *ctx = key ? EVP_PKEY_CTX_new(key, NULL) : NULL;
    size_t keyLength = 0;
    if (ctx && EVP_PKEY_encrypt_init(ctx) == 1 &&
        EVP_PKEY_CTX_set_rsa_padding(ctx, RSA_PKCS1_PADDING) == 1 &&
        EVP_PKEY_encrypt(ctx, NULL, &keyLength, aesKey.bytes, aesKey.length) == 1 &&
        keyLength > 0 && keyLength <= 1024) {
        uint8_t *encryptedKey = malloc(keyLength);
        if (encryptedKey && EVP_PKEY_encrypt(ctx, encryptedKey, &keyLength, aesKey.bytes, aesKey.length) == 1) {
            // u16 version 0x0100, "RSA1", then each blob after a u16 1.
            static const uint8_t header[] = {0x01, 0x00, 'R', 'S', 'A', '1'};
            static const uint8_t one[] = {0x00, 0x01};
            result = [NSMutableData dataWithBytes:header length:sizeof(header)];
            [result appendBytes:one length:2];
            [result appendBytes:encryptedCredentials length:sizeof(encryptedCredentials)];
            [result appendBytes:one length:2];
            [result appendBytes:encryptedKey length:keyLength];
        }
        free(encryptedKey);
    }
    EVP_PKEY_CTX_free(ctx);
    EVP_PKEY_free(key);
    return result;
}

@end

@implementation VNCMacCipher {
    NSLock *_lock;
    uint8_t _wrapKey[kCCKeySizeAES128];
    CCCryptorRef _encryptor;
    CCCryptorRef _decryptor;
    uint32_t _sendSequence;
    uint32_t _receiveSequence;
}

#define trailerLength ((size_t)CC_SHA1_DIGEST_LENGTH)

- (instancetype)initWithWrapKey:(NSData *)wrapKey {
    if ((self = [super init])) {
        _lock = [[NSLock alloc] init];
        memcpy(_wrapKey, wrapKey.bytes, MIN(wrapKey.length, sizeof(_wrapKey)));
    }
    return self;
}

- (void)dealloc {
    if (_encryptor) CCCryptorRelease(_encryptor);
    if (_decryptor) CCCryptorRelease(_decryptor);
    memset(_wrapKey, 0, sizeof(_wrapKey));
}

- (BOOL)installKeyMessage:(NSData *)message {
    if (message.length != 36) {
        return NO;
    }
    const uint8_t *bytes = message.bytes;
    uint8_t keyAndIV[32];
    size_t length = 0;
    [_lock lock];
    // Key and IV are each one ECB block under the current wrap key.
    CCCryptorStatus status = CCCrypt(kCCDecrypt, kCCAlgorithmAES128, kCCOptionECBMode,
                                     _wrapKey, sizeof(_wrapKey), NULL,
                                     bytes + 4, 32, keyAndIV, sizeof(keyAndIV), &length);
    BOOL ok = status == kCCSuccess && length == 32;
    if (ok) {
        CCCryptorRef encryptor = NULL, decryptor = NULL;
        ok = CCCryptorCreate(kCCEncrypt, kCCAlgorithmAES128, 0, keyAndIV, kCCKeySizeAES128, keyAndIV + 16, &encryptor) == kCCSuccess &&
             CCCryptorCreate(kCCDecrypt, kCCAlgorithmAES128, 0, keyAndIV, kCCKeySizeAES128, keyAndIV + 16, &decryptor) == kCCSuccess;
        if (ok) {
            if (_encryptor) CCCryptorRelease(_encryptor);
            if (_decryptor) CCCryptorRelease(_decryptor);
            _encryptor = encryptor;
            _decryptor = decryptor;
            // The new key also unwraps the next key message.
            memcpy(_wrapKey, keyAndIV, sizeof(_wrapKey));
        } else {
            if (encryptor) CCCryptorRelease(encryptor);
            if (decryptor) CCCryptorRelease(decryptor);
        }
    }
    [_lock unlock];
    uint32_t generation = (uint32_t)bytes[0] << 24 | (uint32_t)bytes[1] << 16 | (uint32_t)bytes[2] << 8 | bytes[3];
    NSLog(@"VNC: Mac encryption key %@ (generation %u)", ok ? @"installed" : @"rejected", generation);
    memset(keyAndIV, 0, sizeof(keyAndIV));
    return ok;
}

static void sequenceTrailer(uint32_t sequence, const uint8_t *plaintext, size_t length, uint8_t *out) {
    uint8_t sequenceBytes[4] = {sequence >> 24, sequence >> 16, sequence >> 8, sequence};
    CC_SHA1_CTX ctx;
    CC_SHA1_Init(&ctx);
    CC_SHA1_Update(&ctx, sequenceBytes, 4);
    CC_SHA1_Update(&ctx, plaintext, (CC_LONG)length);
    CC_SHA1_Final(out, &ctx);
}

- (nullable NSData *)encryptRecord:(NSData *)body {
    // u16 body length, body, filler to a whole block, 20-byte trailer.
    size_t used = 2 + body.length + trailerLength;
    size_t total = (used + 15) / 16 * 16;
    if (body.length > 0xFFFF || total > 0xFFFF) {
        return nil;
    }
    NSMutableData *plain = [NSMutableData dataWithLength:total];
    uint8_t *p = plain.mutableBytes;
    p[0] = (uint8_t)(body.length >> 8);
    p[1] = (uint8_t)body.length;
    memcpy(p + 2, body.bytes, body.length);
    arc4random_buf(p + 2 + body.length, total - used);

    NSMutableData *record = [NSMutableData dataWithLength:2 + total];
    uint8_t *out = record.mutableBytes;
    out[0] = (uint8_t)(total >> 8);
    out[1] = (uint8_t)total;
    size_t moved = 0;
    [_lock lock];
    sequenceTrailer(_sendSequence, p, total - trailerLength, p + total - trailerLength);
    BOOL ok = _encryptor && CCCryptorUpdate(_encryptor, p, total, out + 2, total, &moved) == kCCSuccess && moved == total;
    if (ok) {
        _sendSequence++;
    }
    [_lock unlock];
    return ok ? record : nil;
}

- (nullable NSData *)decryptRecord:(NSData *)ciphertext {
    size_t length = ciphertext.length;
    if (length == 0 || length % 16 != 0 || length < 2 + trailerLength) {
        return nil;
    }
    NSMutableData *plain = [NSMutableData dataWithLength:length];
    uint8_t *p = plain.mutableBytes;
    size_t moved = 0;
    [_lock lock];
    // Decrypt even if the trailer turns out wrong: CBC chains every record.
    BOOL ok = _decryptor && CCCryptorUpdate(_decryptor, ciphertext.bytes, length, p, length, &moved) == kCCSuccess && moved == length;
    uint32_t expected = _receiveSequence++;
    [_lock unlock];
    if (!ok) {
        return nil;
    }
    size_t bodyLength = (size_t)p[0] << 8 | p[1];
    if (2 + bodyLength + trailerLength > length) {
        return nil;
    }
    // Apple's own clients accept a sequence number a little off from the
    // expected one (a key message can overtake records), then resync.
    uint8_t trailer[trailerLength];
    for (uint32_t candidate = expected > 0 ? expected - 1 : 0; candidate <= expected + 5; candidate++) {
        sequenceTrailer(candidate, p, length - trailerLength, trailer);
        if (memcmp(trailer, p + length - trailerLength, trailerLength) == 0) {
            if (candidate != expected) {
                NSLog(@"VNC: Mac encryption sequence %u, expected %u", candidate, expected);
                [_lock lock];
                _receiveSequence = candidate + 1;
                [_lock unlock];
            }
            return [NSData dataWithBytes:p + 2 length:bodyLength];
        }
    }
    return nil;
}

@end
