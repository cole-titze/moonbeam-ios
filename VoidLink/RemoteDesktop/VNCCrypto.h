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

@end

NS_ASSUME_NONNULL_END
