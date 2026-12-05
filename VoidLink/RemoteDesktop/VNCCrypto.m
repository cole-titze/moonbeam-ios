//
//  VNCCrypto.m
//  Moonbeam
//

#import "VNCCrypto.h"

#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>
#include <openssl/bn.h>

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

@end
