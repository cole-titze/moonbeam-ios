//
//  VNCCrypto.h
//  Moonbeam
//
//  Authentication helpers for the VNC client.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VNCCrypto : NSObject

// VNC Authentication (security type 2): DES-encrypts the 16-byte challenge
// with the password (first 8 bytes, each byte's bits reversed) as the key.
+ (nullable NSData *)vncAuthResponseForChallenge:(NSData *)challenge password:(NSString *)password;

// Apple Remote Desktop authentication (security type 30), used by macOS
// Screen Sharing. Does the Diffie-Hellman exchange with the server's
// generator, prime and public key, then returns the 128-byte AES-encrypted
// credentials followed by the client's public key, ready to send.
+ (nullable NSData *)ardResponseWithGenerator:(uint16_t)generator
                                        prime:(NSData *)prime
                                    serverKey:(NSData *)serverKey
                                     username:(NSString *)username
                                     password:(NSString *)password;

// macOS Screen Sharing's RSA login (security type 33, the non-SRP "RSA1"
// variant). Encrypts the credentials with AES-128 under `aesKey` (16 random
// bytes the caller picks, later the encryption wrap key) and the key with
// the server's RSA public key (DER SubjectPublicKeyInfo). Returns the
// RSA1 packet to send after its u32 length.
+ (nullable NSData *)macRSALoginWithPublicKey:(NSData *)publicKeyDER
                                       aesKey:(NSData *)aesKey
                                     username:(NSString *)username
                                     password:(NSString *)password;

@end

// macOS Screen Sharing's encryption: after the login, every message in each
// direction is one record of AES-128-CBC (one chained context per direction)
// with a SHA-1 trailer over a sequence number and the plaintext. The server
// sends the key and IV wrapped (AES-128-ECB) under the login's key, and may
// send new ones later, each wrapped under the previous key.
@interface VNCMacCipher : NSObject

- (instancetype)initWithWrapKey:(NSData *)wrapKey;
- (instancetype)init NS_UNAVAILABLE;

// The 36-byte key message (u32 generation, wrapped key, wrapped IV). Switches
// both directions to the new key and IV. Returns NO if it's malformed.
- (BOOL)installKeyMessage:(NSData *)message;

// One record ready to send: u16 length, then the ciphertext.
- (nullable NSData *)encryptRecord:(NSData *)body;

// Decrypts one record's ciphertext (without its u16 length) and returns its
// body, or nil if it doesn't decrypt or the trailer doesn't match.
- (nullable NSData *)decryptRecord:(NSData *)ciphertext;

@end

NS_ASSUME_NONNULL_END
